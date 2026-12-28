defmodule Wx.MCP.Client do
  @moduledoc "OAuth client registration and bounded, pinned HTTPS metadata discovery."
  use Ecto.Schema
  import Ecto.Query, only: [from: 2]
  alias Wx.Repo
  @primary_key {:id, :string, autogenerate: false}
  schema "mcp_clients" do
    field :name, :string
    field :redirects, {:array, :string}
    field :method, :string
    field :secret_hash, :binary
    field :expires_at, :utc_datetime_usec
    field :used_at, :utc_datetime_usec
    # Someone allowed it once (see prune/1).
    field :connected, :boolean, default: false
  end

  @methods ~w(none client_secret_post client_secret_basic)
  def methods, do: @methods
  def random, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  def hash(s), do: :crypto.hash(:sha256, s)

  def register(data) do
    method = data["token_endpoint_auth_method"] || "none"

    with true <- method in @methods,
         {:ok, name, urls} <- metadata(data) do
      secret = if method != "none", do: random()
      id = "wx_" <> random()

      Repo.insert!(%__MODULE__{
        id: id,
        name: name,
        redirects: urls,
        method: method,
        secret_hash: secret && hash(secret),
        used_at: DateTime.utc_now()
      })

      make_room()

      result = %{
        client_id: id,
        client_name: name,
        redirect_uris: urls,
        token_endpoint_auth_method: method,
        grant_types: ["authorization_code", "refresh_token"],
        response_types: ["code"]
      }

      {:ok,
       if(secret,
         do: Map.merge(result, %{client_secret: secret, client_secret_expires_at: 0}),
         else: result
       )}
    else
      _ -> :error
    end
  end

  def authenticate(id, method, secret) when is_binary(id) and byte_size(id) <= 1024 do
    case Repo.get(__MODULE__, id) do
      %__MODULE__{method: "none"} ->
        method == "none"

      %__MODULE__{method: ^method, secret_hash: digest} when is_binary(secret) ->
        Plug.Crypto.secure_compare(hash(secret), digest)

      _ ->
        false
    end
  end

  def authenticate(_, _, _), do: false

  @doc "Whether this server takes a client's published document as its registration (`MCP_CLIENT_DOCUMENTS=on`)."
  def documents?, do: Application.get_env(:wxnderlist, :mcp_client_documents, false)

  # Starting a sign-in counts as using the client (see prune/1).
  def lookup("wx_" <> _ = id) when byte_size(id) <= 64 do
    with %__MODULE__{} = client <- Repo.get(__MODULE__, id) do
      now = DateTime.utc_now()

      if DateTime.diff(now, client.used_at, :hour) >= 24,
        do: Repo.update_all(from(c in __MODULE__, where: c.id == ^id), set: [used_at: now])

      client
    end
  end

  # Only when this server says it takes them: anyone can make it fetch an address this way.
  def lookup("https://" <> _ = id) when byte_size(id) <= 1024 do
    if documents?() do
      case Repo.get(__MODULE__, id) do
        %{expires_at: %DateTime{} = until} = client ->
          if DateTime.after?(until, DateTime.utc_now()), do: client, else: fetch(id)

        _ ->
          fetch(id)
      end
    end
  end

  def lookup(_), do: nil

  defp fetch(id) do
    with {:ok,
          %URI{userinfo: nil, fragment: nil, query: nil, host: host, path: "/" <> path} = uri} <-
           URI.new(id),
         true <- path != "" and is_binary(host) and host =~ ~r/\A[A-Za-z0-9.-]+\z/,
         {:ok, %{"client_id" => ^id, "client_name" => _} = data, headers} <-
           Wx.LinkPreview.client_document(uri),
         {:ok, name, urls} <- public_metadata(data) do
      ttl = lifetime(headers)

      client = %__MODULE__{
        id: id,
        name: name,
        redirects: urls,
        method: "none",
        expires_at: DateTime.add(DateTime.utc_now(), ttl),
        used_at: DateTime.utc_now()
      }

      Repo.insert!(client,
        on_conflict: {:replace, [:name, :redirects, :expires_at, :used_at]},
        conflict_target: [:id]
      )
    else
      _ -> nil
    end
  end

  # Everyone on Claude.ai registers from the same few addresses, so nobody is refused here: past
  # the limit, the oldest that nobody ever connected go.
  defp make_room do
    waiting = from c in __MODULE__, where: not c.connected
    over = Repo.aggregate(waiting, :count) - Wx.Limits.get(:assistants_not_connected)

    if over > 0 do
      oldest = from c in waiting, order_by: [c.used_at, c.id], limit: ^over, lock: "FOR UPDATE SKIP LOCKED", select: c.id
      Repo.delete_all(from c in __MODULE__, where: c.id in subquery(oldest))
    end
  end

  @doc "How many registered in the last day that nobody connected (Wx.Alerts)."
  def waiting do
    day = DateTime.add(DateTime.utc_now(), -1, :day)
    Repo.aggregate(from(c in __MODULE__, where: not c.connected and c.used_at > ^day), :count, timeout: 2_000)
  end

  @doc "Someone allowed this client: it's kept longer."
  def connected(id), do: Repo.update_all(from(c in __MODULE__, where: c.id == ^id and not c.connected), set: [connected: true])

  @doc """
  Deletes clients with no connection that nobody has signed in with: for 90 days, or for a week
  when nobody ever allowed it. Anyone may register one.
  """
  def prune(now) do
    {week, cutoff} = {DateTime.add(now, -7, :day), DateTime.add(now, -90, :day)}

    connected = from g in Wx.MCP.Grant, select: g.client_id
    Repo.delete_all(
      from c in __MODULE__,
        where: c.used_at < ^cutoff or (c.used_at < ^week and not c.connected),
        where: c.id not in subquery(connected)
    )
  end

  # A published list declares the supported methods. The singular field can be
  # merely a preference (for example ChatGPT prefers a signed assertion).
  # Only accept a public client when the document permits that method.
  def public_metadata(data) do
    methods =
      Map.get(data, "token_endpoint_auth_methods_supported", [
        Map.get(data, "token_endpoint_auth_method", "none")
      ])

    if is_list(methods) and Enum.all?(methods, &is_binary/1) and "none" in methods,
      do: metadata(data),
      else: :error
  end

  defp lifetime(headers) do
    control = for {"cache-control", value} <- headers, do: String.downcase(value)
    control = Enum.join(control, ",")

    case {String.contains?(control, ["no-cache", "no-store", "private"]),
          Regex.run(~r/max-age=(\d{1,9})\b/, control)} do
      {false, [_, n]} -> min(3600, String.to_integer(n))
      _ -> 0
    end
  end

  defp metadata(%{"redirect_uris" => [_ | _] = urls} = data) when length(urls) <= 12 do
    name = Map.get(data, "client_name", "MCP client")

    if is_binary(name) and byte_size(name) in 1..96 and String.trim(name) != "" and
         not Regex.match?(~r/[\p{C}\p{Zl}\p{Zp}]/u, name) and Enum.all?(urls, &valid_redirect?/1),
       do: {:ok, String.trim(name), urls},
       else: :error
  end

  defp metadata(_), do: :error

  def loopback?(host), do: host in ["localhost", "127.0.0.1", "::1"]
  # Native clients choose a free port at runtime (RFC 8252 §7.3).
  # Only the port may vary. The code itself binds the entire original URI.
  def redirect?(client, url) do
    valid_redirect?(url) and
      (url in client.redirects or loopback_redirect?(client.redirects, url))
  end

  defp loopback_redirect?(registered, url) do
    uri = URI.parse(url)

    loopback?(uri.host) and uri.scheme == "http" and
      Regex.replace(
        ~r/\A(http:\/\/(?:localhost|127\.0\.0\.1|\[::1\])):[0-9]+(?=\/|\?|$)/,
        url,
        "\\1"
      ) in registered
  end

  defp valid_redirect?(url) when is_binary(url) and byte_size(url) <= 1024 do
    with {:ok, %URI{host: h, scheme: s, userinfo: nil, fragment: nil, port: p} = uri}
         when is_binary(h) and p in 1..65535 <- URI.new(url) do
      h != "" and (s == "https" or (s == "http" and loopback?(h))) and
        not String.contains?(url, "\\") and
        not Enum.any?(URI.query_decoder(uri.query || ""), fn {k, _} ->
          k in ~w(code state error iss)
        end)
    else
      _ -> false
    end
  end

  defp valid_redirect?(_), do: false
end
