defmodule Wx.Storage do
  @moduledoc """
  Where file bytes live. Clients upload and download directly with signed
  URLs; the server only signs them and checks an upload arrived.

  Adapters: `Wx.Storage.S3` (Garage in development and when
  self-hosting, Tigris or R2 in production), `Wx.Storage.Folder` (a folder on the server's
  own disk, with `FILES_DIR`) and `Wx.Storage.Memory` (tests).
  """

  @doc "The header that saves a download under its name: as it is (RFC 6266), and in plain letters for what doesn't read that."
  def disposition(filename) do
    plain = String.replace(filename, ~r/[^A-Za-z0-9 ._()-]/u, "_")
    ~s(attachment; filename="#{plain}"; filename*=UTF-8''#{URI.encode(filename, &URI.char_unreserved?/1)})
  end

  @callback upload_url(key :: String.t(), content_type :: String.t(), byte_size :: non_neg_integer) :: {:ok, String.t()} | {:error, term}
  @callback download_url(key :: String.t(), filename :: String.t()) :: {:ok, String.t()} | {:error, term}
  @callback exists?(key :: String.t()) :: boolean
  @callback size(key :: String.t()) :: {:ok, non_neg_integer} | {:error, term}
  @callback delete(key :: String.t()) :: :ok | {:error, term}

  def adapter, do: Application.get_env(:wxnderlist, __MODULE__, [])[:adapter] || Wx.Storage.Memory
  def bucket, do: Application.get_env(:wxnderlist, __MODULE__, [])[:bucket] || "wxnderlist-dev"

  @callback download_to(key :: String.t(), path :: Path.t()) :: :ok | {:error, term}
  @callback upload_from(key :: String.t(), path :: Path.t(), content_type :: String.t()) :: :ok | {:error, term}

  @doc """
  Copies the bytes at a key into a file on disk, a piece at a time (backups
  read files on the server; a file can be 1 GB, so never into memory).
  """
  def download_to(key, path), do: adapter().download_to(key, path)
  @doc "Stores a file on disk at a key, a piece at a time (a backup's files, restored on the server)."
  def upload_from(key, path, content_type), do: adapter().upload_from(key, path, content_type)

  @doc """
  A URL to PUT exactly `byte_size` bytes to, for 15 minutes. The size is signed into it
  (Content-Length), so it can't take more (or other-sized) bytes than were declared and
  checked against the limits, and it stops working soon after.
  """
  def upload_url(key, content_type, byte_size) when is_integer(byte_size) and byte_size >= 0,
    do: adapter().upload_url(key, content_type, byte_size)
  def download_url(key, filename), do: adapter().download_url(key, filename)
  def exists?(key), do: adapter().exists?(key)
  @doc "How many bytes are really at a key."
  def size(key), do: adapter().size(key)
  @doc "Removes the bytes at a key (a file's old bytes, once new ones replace them)."
  def delete(key), do: adapter().delete(key)

  @doc "Whether storage answers and has our bucket."
  def working? do
    case adapter() do
      Wx.Storage.S3 -> match?({:ok, _}, bucket() |> ExAws.S3.head_bucket() |> ExAws.request())
      Wx.Storage.Folder -> Wx.Storage.Folder.working?()
      _ -> true
    end
  end

  @doc """
  `{:error, :storage_not_running}` when nothing answers where storage is. Only looked at with
  `check_running: true` (development), so attaching a file says so instead of never arriving.
  """
  def check_running do
    if Application.get_env(:wxnderlist, __MODULE__, [])[:check_running] do
      s3 = Application.fetch_env!(:ex_aws, :s3)

      case :gen_tcp.connect(String.to_charlist(s3[:host]), s3[:port], [], 1_000) do
        {:ok, socket} -> :gen_tcp.close(socket)
        {:error, _} -> {:error, :storage_not_running}
      end
    else
      :ok
    end
  end
end

defmodule Wx.Storage.S3 do
  @moduledoc "S3-compatible storage through ex_aws."
  @behaviour Wx.Storage

  @expires_in 3600
  # An upload URL is for one upload, now: 15 minutes.
  @upload_expires_in 900

  @doc """
  The config URLs are signed with: the address clients reach storage at. It's where the
  server reaches it too, unless STORAGE_INTERNAL_URL says otherwise (`public_endpoint`).
  """
  def url_config do
    overrides = Application.get_env(:wxnderlist, __MODULE__, [])[:public_endpoint] || []
    ExAws.Config.new(:s3, overrides)
  end

  @impl true
  def upload_url(key, _content_type, byte_size) do
    url_config()
    |> ExAws.S3.presigned_url(:put, Wx.Storage.bucket(), key,
      expires_in: @upload_expires_in,
      headers: [{"content-length", Integer.to_string(byte_size)}]
    )
  end

  @impl true
  def download_url(key, filename) do
    url_config()
    |> ExAws.S3.presigned_url(:get, Wx.Storage.bucket(), key,
      expires_in: @expires_in,
      query_params: [{"response-content-disposition", Wx.Storage.disposition(filename)}]
    )
  end

  @impl true
  def exists?(key) do
    match?({:ok, _}, ExAws.S3.head_object(Wx.Storage.bucket(), key) |> ExAws.request())
  end

  @impl true
  def size(key) do
    with {:ok, %{headers: headers}} <- ExAws.S3.head_object(Wx.Storage.bucket(), key) |> ExAws.request(),
         {_, length} <- Enum.find(headers, fn {name, _} -> String.downcase(name) == "content-length" end) do
      {:ok, length |> List.wrap() |> hd() |> String.to_integer()}
    else
      {:error, {:http_error, 404, _}} -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
      nil -> {:error, :no_length}
    end
  end

  @impl true
  def delete(key) do
    case ExAws.S3.delete_object(Wx.Storage.bucket(), key) |> ExAws.request() do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  # Ranged GETs of 8 MB, written to the file as they come.
  @impl true
  def download_to(key, path) do
    case ExAws.S3.download_file(Wx.Storage.bucket(), key, path, chunk_size: 8 * 1024 * 1024, max_concurrency: 2) |> ExAws.request() do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  # A multipart upload of 8 MB parts read from the file.
  @impl true
  def upload_from(key, path, content_type) do
    case path
         |> ExAws.S3.Upload.stream_file(chunk_size: 8 * 1024 * 1024)
         |> ExAws.S3.upload(Wx.Storage.bucket(), key, content_type: content_type, max_concurrency: 2)
         |> ExAws.request() do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end

defmodule Wx.Storage.Memory do
  @moduledoc """
  In-memory storage for tests. "Uploading" is `put/2`; URLs are fake.
  `should_fail/0` makes the next existence check fail.
  """
  @behaviour Wx.Storage
  use Agent

  def start_link(_ \\ []), do: Agent.start_link(fn -> %{objects: %{}, fail: 0} end, name: __MODULE__)

  def put(key, bytes), do: ensure() && Agent.update(__MODULE__, &put_in(&1.objects[key], bytes))
  def get(key), do: ensure() && Agent.get(__MODULE__, & &1.objects[key])
  def should_fail, do: ensure() && Agent.update(__MODULE__, &%{&1 | fail: &1.fail + 1})

  def read(key) do
    case get(key) do
      nil -> {:error, :not_found}
      bytes -> {:ok, bytes}
    end
  end

  @impl true
  def size(key), do: with({:ok, bytes} <- read(key), do: {:ok, byte_size(bytes)})

  @impl true
  def download_to(key, path), do: with({:ok, bytes} <- read(key), do: File.write(path, bytes))

  @impl true
  def upload_from(key, path, _content_type), do: with({:ok, bytes} <- File.read(path), do: put(key, bytes) && :ok)

  @impl true
  def delete(key) do
    ensure()
    Agent.update(__MODULE__, &%{&1 | objects: Map.delete(&1.objects, key)})
  end

  @impl true
  def upload_url(key, _content_type, byte_size), do: {:ok, "memory://upload/#{key}?content-length=#{byte_size}"}

  @impl true
  def download_url(key, _filename), do: {:ok, "memory://download/#{key}"}

  @impl true
  def exists?(key) do
    ensure()

    Agent.get_and_update(__MODULE__, fn
      %{fail: n} = state when n > 0 -> {false, %{state | fail: n - 1}}
      state -> {Map.has_key?(state.objects, key), state}
    end)
  end

  # Started on first use, and not linked to whoever used it first: that test ending must not take
  # every other test's stored bytes with it (tests run at once).
  defp ensure do
    Process.whereis(__MODULE__) != nil or
      match?({:ok, _}, Agent.start(fn -> %{objects: %{}, fail: 0} end, name: __MODULE__)) or
      Process.whereis(__MODULE__) != nil
  end
end

defmodule Wx.Storage.ReqClient do
  @moduledoc "ex_aws HTTP client on Req."
  @behaviour ExAws.Request.HttpClient

  @impl true
  def request(method, url, body, headers, _opts) do
    case Req.request(method: method, url: url, body: body, headers: headers, decode_body: false, retry: false) do
      {:ok, resp} -> {:ok, %{status_code: resp.status, body: resp.body, headers: Enum.map(resp.headers, fn {k, v} -> {k, Enum.join(List.wrap(v), ",")} end)}}
      {:error, reason} -> {:error, %{reason: reason}}
    end
  end
end

defmodule Wx.Files do
  @moduledoc """
  Files attached to to-dos. Creating one returns a signed upload URL; the
  client uploads the bytes straight to storage, then marks the file `ready`,
  which the server only accepts once the object exists.
  """

  import Ecto.Query
  alias Wx.{ListItems, User}

  def max_file, do: Wx.Limits.get(:file_bytes)
  def max_account, do: Wx.Limits.get(:person_bytes)

  @doc "Bytes of files this person has added (deleted ones don't count)."
  def used(%User{id: id}) do
    Wx.Repo.one(from f in Wx.Attachment, where: f.uploader_id == ^id and is_nil(f.deleted_at), select: coalesce(sum(f.byte_size), 0))
    |> Decimal.new()
    |> Decimal.to_integer()
  end

  # A new file has to fit. (A retry of a file that's already here isn't new.) The size is a
  # whole number of bytes, nothing else: a string or a float would be cast past these checks
  # and the upload-bytes rate (Wx.Api.Router), so it's refused.
  defp fits(user, id, %{"byte_size" => size}) when is_integer(size) and size >= 0 do
    cond do
      size > max_file() -> {:error, {:invalid, "Files can be up to #{div(max_file(), 1_000_000)} MB."}}
      Wx.Repo.get(Wx.Attachment, id) -> :ok
      used(user) + size > max_account() -> {:error, {:invalid, "Your files are over the limit (#{div(max_account(), 1_000_000_000)} GB)."}}
      true -> :ok
    end
  end

  defp fits(_user, _id, _params), do: {:error, {:invalid, "byte_size is the file's size in bytes (a whole number)"}}

  # What was really uploaded: there, and no bigger than the file said it would be.
  defp arrived(key, declared) do
    case Wx.Storage.size(key) do
      {:ok, size} when size <= declared -> :ok
      {:ok, _} -> {:error, {:invalid, "the upload is bigger than the file said"}}
      _ -> {:error, {:invalid, "the upload hasn't arrived"}}
    end
  end

  def create(%User{} = user, params) do
    with {:ok, id} <- Wx.Sync.Params.id(params),
         :ok <- fits(user, id, params),
         :ok <- Wx.Storage.check_running() do
      key = "files/#{id}"

      with {:ok, result} <- ListItems.create(user, :file, Map.put(params, "id", id), %{storage_key: key}) do
        # A retried create of a file that's already uploaded gets no upload URL:
        # its bytes can only change through a revisioned update (replace/2).
        if result.value.state == "ready" do
          {:ok, result, %{}}
        else
          with {:ok, url} <- Wx.Storage.upload_url(result.value.storage_key, result.value.content_type, result.value.byte_size),
               do: {:ok, result, %{upload_url: url}}
        end
      end
    end
  end

  def update(%User{} = user, id, params) do
    with :ok <- check_ready(id, params), do: ListItems.update(user, :file, id, params)
  end

  def download(%User{} = user, id) do
    case ListItems.by_ids(user, :file, [id]) do
      [%{state: "ready"} = file] ->
        {:ok, url} = Wx.Storage.download_url(file.storage_key, file.name)
        {:ok, %{url: url}}

      [_pending] ->
        {:error, 409, %{error: "not_uploaded"}}

      [] ->
        {:error, 404, %{error: "not_found"}}
    end
  end

  # Marking a file ready needs the bytes to be in storage.
  defp check_ready(id, %{"state" => "ready"}) do
    case Wx.Repo.get(Wx.Attachment, id) do
      %{state: "ready"} -> :ok
      %{storage_key: key, byte_size: size} -> arrived(key, size)
      nil -> {:error, :not_found}
    end
  end

  defp check_ready(_id, _params), do: :ok
end
