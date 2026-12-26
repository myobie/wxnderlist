defmodule WxWeb.OIDCController do
  @moduledoc """
  Signing in with a self-hosted server's own OIDC provider, in the browser (`Wx.OIDC`).

  `start` keeps a state, a nonce and a PKCE verifier in the browser's session and sends it to the
  provider, which sends it back to `callback`. Only the browser that started can finish, within
  ten minutes, once.

  `link` is the same for someone who's signed in and links it in Settings. It's a POST with the
  page's forgery token: another site can't start it, and so can't link its own person's provider
  account to someone here.
  """
  use WxWeb, :controller
  alias Wx.OIDC

  plug :only_when_on

  defp only_when_on(conn, _opts), do: if(OIDC.on?(), do: conn, else: conn |> put_status(404) |> text("This server doesn't offer this.") |> halt())

  def start(conn, params) do
    # The provider returns to the server's own name, and the session cookie has to be there too.
    # `moved` so that a proxy that changes the name can't send it round forever.
    if elsewhere?(conn) and params["moved"] == nil,
      do: redirect(conn, external: WxWeb.Endpoint.url() <> "/auth/oidc?moved=1"),
      else: to_provider(conn, %{}, &failed(&1, :unreachable))
  end

  def link(conn, _params) do
    case conn.assigns.current_user do
      nil -> redirect(conn, to: "/sign_in")
      user -> to_provider(conn, %{"link" => user.id}, &back_to_settings(&1, OIDC.message(:unreachable)))
    end
  end

  defp to_provider(conn, more, otherwise) do
    case OIDC.start(redirect_uri()) do
      {:ok, url, flow} -> conn |> put_session(:oidc, Map.merge(flow, more)) |> redirect(external: url)
      {:error, _} -> otherwise.(conn)
    end
  end

  def callback(conn, params) do
    flow = get_session(conn, :oidc)
    conn = delete_session(conn, :oidc)

    # Every try asks the provider something, so they're counted, as sign-in links are.
    result =
      with :ok <- Wx.Rates.check(:sign_in_link, network: WxWeb.ClientIP.from_conn(conn)),
           do: OIDC.finish(params, flow, redirect_uri())

    if is_map(flow) and flow["link"], do: finish_link(conn, flow["link"], result), else: finish_sign_in(conn, result)
  end

  defp finish_sign_in(conn, result) do
    with {:ok, who} <- result, {:ok, %{token: token} = reply} <- OIDC.sign_in(who, WxWeb.Browser.name(conn)) do
      WxWeb.Auth.sign_in(conn, token, nil, new_account: reply.new_account, new_user: reply.new_user)
    else
      {:error, reason} -> failed(conn, reason)
    end
  end

  defp finish_link(conn, user_id, result) do
    user = conn.assigns.current_user

    with true <- (user != nil and user.id == user_id) || {:error, :expired},
         {:ok, who} <- result,
         :ok <- OIDC.link(user, who) do
      back_to_settings(conn, "#{OIDC.name()} is linked.")
    else
      {:error, message} when is_binary(message) -> back_to_settings(conn, message)
      {:error, reason} -> back_to_settings(conn, said(reason))
    end
  end

  # Settings shows it above the emails (WxWeb.SettingsPane), once.
  defp back_to_settings(conn, nil), do: redirect(conn, to: "/app/settings/account")
  defp back_to_settings(conn, message), do: conn |> put_flash(:info, message) |> redirect(to: "/app/settings/account")

  defp failed(conn, reason), do: WxWeb.SessionController.render_form(conn, %{step: :email, error: said(reason)})

  defp said({:rate_limited, action, wait}), do: Wx.Rates.message(action, wait)
  defp said(reason), do: OIDC.message(reason)

  defp redirect_uri, do: WxWeb.Endpoint.url() <> "/auth/oidc/callback"
  defp elsewhere?(conn), do: conn.host != WxWeb.Endpoint.host()
end
