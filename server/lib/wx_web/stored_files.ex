defmodule WxWeb.StoredFiles do
  @moduledoc """
  `/stored/<token>`: the addresses `Wx.Storage.Folder` signs, for servers that keep files in a
  folder. Not there (a 404) on every other server.

  The token is the permission, so it runs before logging (the address would be in the log) and
  needs no session. Files come from people, and this address is the app's own: they're always
  downloaded, never opened as a page.
  """
  import Plug.Conn
  alias Wx.Storage.Folder

  # How much of an upload is held in memory at once, and how long a piece may take.
  @piece 1_000_000
  @piece_timeout 60_000

  def init(opts), do: opts

  def call(%Plug.Conn{path_info: ["stored", token]} = conn, _opts) do
    if Wx.Storage.adapter() == Folder, do: conn |> cors() |> answer(conn.method, token) |> halt(), else: conn
  end

  def call(conn, _opts), do: conn

  # The web app at one of the server's other names (PHX_OTHER_HOSTS) uploads here too.
  defp cors(conn) do
    with [origin] <- get_req_header(conn, "origin"), true <- origin in Wx.Release.storage_cors_origins() do
      merge_resp_headers(conn, [
        {"access-control-allow-origin", origin},
        {"access-control-allow-methods", "GET, PUT"},
        {"access-control-allow-headers", "content-type"},
        {"access-control-max-age", "3600"},
        {"vary", "origin"}
      ])
    else
      _ -> conn
    end
  end

  defp answer(conn, "OPTIONS", _token), do: send_resp(conn, 204, "")

  defp answer(conn, "PUT", token) do
    with {:ok, {:put, key, bytes}} <- Folder.allowed(token), do: put(conn, key, bytes), else: (_ -> refuse(conn))
  end

  defp answer(conn, method, token) when method in ["GET", "HEAD"] do
    with {:ok, {:get, key, filename}} <- Folder.allowed(token),
         {:ok, path} <- Folder.path(key) do
      if Folder.exists?(key), do: give(conn, path, filename), else: send_resp(conn, 404, "Not Found")
    else
      _ -> refuse(conn)
    end
  end

  defp answer(conn, _method, _token), do: send_resp(conn, 405, "Method Not Allowed")

  defp refuse(conn), do: send_resp(conn, 403, "This address doesn't work, or not any more.")

  defp put(conn, key, bytes) do
    if get_req_header(conn, "content-length") == [Integer.to_string(bytes)] do
      # What's left of the connection is kept for the answer.
      Process.put(:stored_files_conn, conn)
      result = Folder.store(key, fn io -> copy(conn, io, bytes) end)
      conn = Process.delete(:stored_files_conn)

      case result do
        :ok -> send_resp(conn, 200, "")
        {:error, :enospc} -> send_resp(conn, 507, "The server's disk is full.")
        {:error, :wrong_size} -> send_resp(conn, 400, "That isn't as many bytes as the address is for.")
        {:error, _} -> send_resp(conn, 500, "The file couldn't be stored.")
      end
    else
      send_resp(conn, 400, "This address takes exactly #{bytes} bytes.")
    end
  end

  defp copy(conn, io, left) do
    {more, data, conn} =
      case read_body(conn, length: @piece, read_length: @piece, read_timeout: @piece_timeout) do
        {:more, data, conn} -> {true, data, conn}
        {:ok, data, conn} -> {false, data, conn}
        {:error, reason} -> {:error, reason, conn}
      end

    Process.put(:stored_files_conn, conn)
    left = if more == :error, do: left, else: left - byte_size(data)

    cond do
      more == :error -> {:error, data}
      left < 0 or (not more and left > 0) -> {:error, :wrong_size}
      true -> with(:ok <- :file.write(io, data), do: if(more, do: copy(conn, io, left), else: :ok))
    end
  end

  defp give(conn, path, filename) do
    conn
    |> merge_resp_headers([
      {"content-type", type(path)},
      {"content-disposition", Wx.Storage.disposition(filename)},
      {"x-content-type-options", "nosniff"},
      {"content-security-policy", "sandbox; default-src 'none'"},
      {"cache-control", "private, max-age=3000"}
    ])
    |> send_file(200, path)
  end

  # Pictures say what they are, from their first bytes (profile pictures are drawn from here).
  defp type(path) do
    head = with({:ok, io} <- File.open(path, [:read, :raw, :binary]), do: tap(:file.read(io, 12), fn _ -> File.close(io) end))

    case head do
      {:ok, <<0x89, "PNG", _::binary>>} -> "image/png"
      {:ok, <<0xFF, 0xD8, 0xFF, _::binary>>} -> "image/jpeg"
      {:ok, <<"GIF8", _::binary>>} -> "image/gif"
      {:ok, <<"RIFF", _::32, "WEBP", _::binary>>} -> "image/webp"
      _ -> "application/octet-stream"
    end
  end
end
