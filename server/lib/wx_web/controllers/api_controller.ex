defmodule WxWeb.ApiController do
  @moduledoc """
  The HTTP door to `Wx.Api.Router`, for curl, scripts and remote MCP.
  Clients sync over the socket; this exists so the same calls work over HTTP.
  """

  use WxWeb, :controller

  def dispatch(conn, %{"path" => segments} = params) do
    case conn.assigns[:current_user] do
      nil ->
        conn |> put_status(401) |> json(%{error: "unauthorized"})

      user ->
        params = Map.drop(params, ["path"])
        Wx.Rates.put_client_ip(WxWeb.ClientIP.from_conn(conn))

        case Wx.Api.Router.request(conn.method, Enum.join(segments, "/"), params, user) do
          {:ok, body} -> json(conn, body)
          {:error, status, body} -> conn |> put_status(status) |> json(body)
        end
    end
  end

  @doc "The account as a backup (a zip; Wx.Backup), for `wx backup export`."
  def backup(conn, _params) do
    case conn.assigns[:current_user] do
      nil ->
        conn |> put_status(401) |> json(%{error: "unauthorized"})

      user ->
        Wx.Security.record(user, :exported)
        case Wx.Backup.export(user) do
          {:ok, zip, missing} ->
            try do
              # Files storage has lost, by name in account.json's missing_files.
              conn |> put_resp_content_type("application/zip") |> put_resp_header("x-wx-missing-files", to_string(length(missing))) |> send_file(200, zip)
            after
              File.rm(zip)
            end

          {:error, status, body} ->
            conn |> put_status(status) |> json(body)
        end
    end
  end

  @doc """
  Restores a backup sent as the request body (application/zip), for `wx
  backup import`. The body goes to a temporary file a piece at a time.
  """
  def restore(conn, _params) do
    zip = Path.join(System.tmp_dir!(), "wx-upload-#{Wx.UUIDv7.generate()}.wxbackup")

    try do
      # One at a time for a person, the reading too: it can be gigabytes.
      with %{} = user <- conn.assigns[:current_user] || :unauthorized,
           {:ok, counts, conn} <- Wx.Backup.alone(user, fn -> receive_backup(conn, user, zip) end) do
        json(conn, %{restored: counts})
      else
        :unauthorized -> conn |> put_status(401) |> json(%{error: "unauthorized"})
        {:too_large, conn} -> conn |> put_status(413) |> json(%{error: "too_large", message: "That backup is over #{Wx.Backup.size_text(Wx.Backup.max_upload())}."})
        {:error, status, body} -> conn |> put_status(status) |> json(body)
        {:error, _} -> conn |> put_status(500) |> json(%{error: "server_error"})
      end
    after
      File.rm(zip)
    end
  end

  defp receive_backup(conn, user, zip) do
    with {:ok, file} <- File.open(zip, [:write, :binary]),
         {:ok, conn} <- read_all(conn, file, 0) |> tap(fn _ -> File.close(file) end),
         {:ok, counts} <- Wx.Backup.unpack(user, zip),
         do: {:ok, counts, conn}
  end

  defp read_all(conn, file, so_far) do
    case Plug.Conn.read_body(conn, length: 8_000_000) do
      {status, part, conn} when status in [:ok, :more] ->
        so_far = so_far + byte_size(part)

        cond do
          so_far > Wx.Backup.max_upload() -> {:too_large, conn}
          IO.binwrite(file, part) != :ok -> {:error, :write}
          status == :ok -> {:ok, conn}
          true -> read_all(conn, file, so_far)
        end

      {:error, _} ->
        {:too_large, conn}
    end
  end

  @doc "Development-only sign-in. Finds or creates the user by email and returns a token."
  def dev_session(conn, %{"email" => email} = params) do
    if Application.get_env(:wxnderlist, :dev_auth, false) do
      case Wx.Accounts.dev_sign_in(email, params["name"]) do
        {:ok, user, token} -> json(conn, %{token: token, user_id: user.id})
        {:error, :closed} -> closed(conn)
      end
    else
      conn |> put_status(404) |> json(%{error: "not_found"})
    end
  end

  def dev_session(conn, _params), do: conn |> put_status(422) |> json(%{error: "email is required"})

  @doc """
  Step one of signing in: emails a code and a link. In development (`dev_auth`)
  the reply includes the code, so scripts and tests can finish without email.
  """
  def start_sign_in(conn, %{"email" => email}) when is_binary(email) do
    case Wx.SignIn.start(email, ip: WxWeb.ClientIP.from_conn(conn)) do
      {:ok, %{sent: false}} ->
        json(conn, %{sent: false, message: Wx.SignIn.no_email_message()})

      {:ok, %{link_only: true}} ->
        json(conn, %{sent: true, message: Wx.SignIn.link_only_message()})

      {:ok, %{code: code}} ->
        reply = if Wx.SignIn.show_codes?(), do: %{sent: true, dev_code: code}, else: %{sent: true}
        json(conn, if(Wx.SelfHosted.on?(), do: Map.put(reply, :message, Wx.SelfHosted.code_sent()), else: reply))

      {:error, :rate_limited} ->
        conn |> put_status(429) |> json(%{error: "rate_limited", message: "Too many codes; try again in an hour."})

      {:error, {:rate_limited, action, retry_after}} ->
        conn |> put_status(429) |> json(Wx.Rates.reply(action, retry_after))

      {:error, {:invalid, message}} ->
        conn |> put_status(422) |> json(%{error: "invalid", message: message})
    end
  end

  def start_sign_in(conn, _), do: conn |> put_status(422) |> json(%{error: "email is required"})

  @doc """
  Step two: the code for a token. `device` names this token; `device_id` is the random id the
  app keeps, so signing in again there replaces its last sign-in (every way in takes both). `new_account: true` in the reply:
  a new account whose `name` is a guess, so the app asks "What should we call you?" once.
  (`name` in the request still names a new account: older app builds send one.)
  """
  def finish_sign_in(conn, %{"email" => email, "code" => code} = params) when is_binary(email) and is_binary(code) do
    case Wx.SignIn.finish(email, code, name: params["name"], device: params["device"], ip: WxWeb.ClientIP.from_conn(conn)) do
      {:ok, %{user: user, token: token, new_user: new?, new_account: guessed?}} ->
        Wx.Accounts.put_device(token, params["device_id"])
        json(conn, %{token: token, user_id: user.id, new_user: new?, new_account: guessed?, name: user.name})

      {:error, {:wrong_code, left}} ->
        conn |> put_status(401) |> json(%{error: "wrong_code", attempts_left: left})

      {:error, {:rate_limited, action, wait}} ->
        conn |> put_status(429) |> json(Wx.Rates.reply(action, wait))

      {:error, :expired} ->
        conn |> put_status(401) |> json(%{error: "expired", message: "That code has expired; ask for a new one."})

      {:error, :closed} ->
        closed(conn)
    end
  end

  def finish_sign_in(conn, _), do: conn |> put_status(422) |> json(%{error: "email and code are required"})

  @link_expired "That sign-in link has expired or was already used. Open the link again, or ask for a new one."

  @doc """
  Whose sign-in link this is, so an app can ask before signing in. `token` is the link's own,
  or the ticket its page gives the app (`Wx.SignIn.app_link/1`). Says only the email, and
  doesn't use the link up.
  """
  def check_sign_in_link(conn, %{"token" => token}) when is_binary(token) do
    with :ok <- Wx.Rates.check(:sign_in_link, network: WxWeb.ClientIP.from_conn(conn)),
         {:ok, email} <- Wx.SignIn.peek(token) do
      json(conn, %{email: email})
    else
      error -> sign_in_link_error(conn, error)
    end
  end

  def check_sign_in_link(conn, _), do: conn |> put_status(422) |> json(%{error: "token is required"})

  @doc "Trades a sign-in link's token, or the app's ticket, for a device token. The reply is `finish_sign_in/2`'s, with the account's `email`."
  def sign_in_with_link(conn, %{"token" => token} = params) when is_binary(token) do
    with :ok <- Wx.Rates.check(:sign_in_link, network: WxWeb.ClientIP.from_conn(conn)),
         {:ok, %{user: user, token: token, new_user: new?, new_account: guessed?}} <- Wx.SignIn.finish_link(token, device: params["device"]) do
      Wx.Accounts.put_device(token, params["device_id"])
      json(conn, %{token: token, user_id: user.id, email: user.email, new_user: new?, new_account: guessed?, name: user.name})
    else
      error -> sign_in_link_error(conn, error)
    end
  end

  def sign_in_with_link(conn, _), do: conn |> put_status(422) |> json(%{error: "token is required"})

  defp sign_in_link_error(conn, {:error, {:rate_limited, action, wait}}), do: conn |> put_status(429) |> json(Wx.Rates.reply(action, wait))
  defp sign_in_link_error(conn, {:error, :expired}), do: conn |> put_status(401) |> json(%{error: "expired", message: @link_expired})
  defp sign_in_link_error(conn, {:error, :closed}), do: closed(conn)

  # A self-hosted server, and nobody on it has this address.
  defp closed(conn), do: conn |> put_status(403) |> json(%{error: "closed", message: Wx.SelfHosted.ask()})

  @doc "Sign in with Apple: trades an Apple identity token for a device token."
  def apple_sign_in(conn, %{"identity_token" => token} = params) do
    case Wx.AppleAuth.sign_in(token, name: params["name"], device: params["device"], secret: params["nonce_secret"], code: params["authorization_code"]) do
      {:ok, %{user: user, token: token, new_user: new?, new_account: guessed?}} ->
        Wx.Accounts.put_device(token, params["device_id"])
        json(conn, %{token: token, user_id: user.id, email: user.email, new_user: new?, new_account: guessed?, name: user.name})

      {:error, :no_email} ->
        conn |> put_status(422) |> json(%{error: "no_email", message: "Apple didn't share an email for this account; sign in with your email once to link it."})

      {:error, :off} ->
        apple_off(conn)

      {:error, reason} = error ->
        conn |> put_status(401) |> json(%{error: "invalid_token", reason: to_string(reason), message: Wx.AppleAuth.unchecked_message(error)})
    end
  end

  def apple_sign_in(conn, _), do: conn |> put_status(422) |> json(%{error: "identity_token is required"})

  defp apple_off(conn), do: conn |> put_status(404) |> json(%{error: "not_found", message: Wx.AppleAuth.off_message()})

  @doc """
  The Mac app's last step of Apple's web sign-in: it trades the one-time code
  (from `WxWeb.AppleWebController.callback/2`) and its secret verifier for a device token.
  """
  def apple_web_sign_in(conn, %{"code" => code, "verifier" => verifier} = params) when is_binary(code) and is_binary(verifier) do
    case Wx.AppleAuth.on?() && WxWeb.AppleWebController.redeem(code, verifier) do
      false -> apple_off(conn)

      {:ok, reply} ->
        Wx.Accounts.put_device(reply["token"], params["device_id"])
        json(conn, reply)

      :error -> conn |> put_status(401) |> json(%{error: "invalid_code", message: "That sign-in took too long. Try again."})
    end
  end

  def apple_web_sign_in(conn, _), do: conn |> put_status(422) |> json(%{error: "code and verifier are required"})

  @doc "`wx login --agent`: asks to sign in as an agent. The reply has the code and the page where its owner allows it (Wx.AgentSignIn)."
  def start_agent_sign_in(conn, params) do
    with :ok <- Wx.Rates.check(:agent_sign_in, network: WxWeb.ClientIP.from_conn(conn)),
         {:ok, started} <- Wx.AgentSignIn.start(params, WxWeb.ClientIP.from_conn(conn)) do
      json(conn, started)
    else
      {:error, {:rate_limited, action, wait}} -> conn |> put_status(429) |> json(Wx.Rates.reply(action, wait))
      {:error, :invalid} -> conn |> put_status(422) |> json(%{error: "invalid", message: "token is 43 random characters or more, a new one each time"})
    end
  end

  @doc "Answers once the owner has (or after 25 seconds, with \"waiting\": ask again)."
  def wait_agent_sign_in(conn, params) do
    case Wx.Rates.check(:agent_sign_in_wait, network: WxWeb.ClientIP.from_conn(conn)) do
      :ok -> json(conn, %{status: Wx.AgentSignIn.wait(params["token"])})
      {:error, {:rate_limited, action, wait}} -> conn |> put_status(429) |> json(Wx.Rates.reply(action, wait))
    end
  end

  @doc """
  The ways to sign in here, asked before anyone has. All true or false:

  - `apple`: Sign in with Apple (the sign-in button, and linking an Apple ID in Settings).
  - `apple_web`: Apple's web sign-in, for the Mac download.
  - `email_codes`: asking for a code emails one. Without it, codes come from a device that's
    signed in, and links from whoever runs the server.
  - `new_accounts`: signing in with a new email makes an account. Without it, an admin adds people.
  - `try_without_account`: guests.

  A server from before `apple`, `email_codes` and `new_accounts` has them all: an app reads a missing one as true.
  """
  def sign_in_options(conn, _params) do
    json(conn, %{
      apple: Wx.AppleAuth.on?(),
      apple_web: Wx.AppleAuth.web_on?(),
      email_codes: Wx.SignIn.email_codes?(),
      new_accounts: not Wx.SelfHosted.on?(),
      try_without_account: Wx.Guests.on?()
    })
  end

  @doc "A new account with no email (Wx.Guests)."
  def try_without_account(conn, params) do
    case Wx.Guests.create(WxWeb.ClientIP.from_conn(conn), device: params["device"]) do
      {:ok, %{user: user, token: token}} ->
        Wx.Accounts.put_device(token, params["device_id"])
        json(conn, %{token: token, user_id: user.id, email: user.email})

      {:error, :off} ->
        conn |> put_status(404) |> json(%{error: "not_found", message: if(Wx.SelfHosted.on?(), do: Wx.SelfHosted.ask(), else: "This server doesn't offer that. Sign in with your email.")})

      {:error, :rate_limited} ->
        conn |> put_status(429) |> json(%{error: "rate_limited", message: "Too many new accounts from your network today. Sign in with your email, or try tomorrow."})
    end
  end

  @doc "Signs this device out (revokes the bearer token)."
  def sign_out(conn, _params) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization") do
      Wx.Accounts.revoke_token(token)
    end

    json(conn, %{signed_out: true})
  end
end

defmodule WxWeb.Plugs.BearerAuth do
  @moduledoc "Assigns `current_user` from an `Authorization: Bearer <token>` header."
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         %Wx.User{} = user <- Wx.Accounts.user_for_token(token) do
      assign(conn, :current_user, user)
    else
      _ -> assign(conn, :current_user, nil)
    end
  end
end
