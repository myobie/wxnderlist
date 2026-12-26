defmodule WxWeb.MicrosoftImportController do
  @moduledoc """
  Signing in with Microsoft to import from Microsoft To Do: `start` sends the browser there, and
  Microsoft sends it back to `callback`, which hands the code to `Wx.Import.MicrosoftRun` and
  goes on to the import's page (`WxWeb.MicrosoftImportLive`).

  It's only ever for the person signed in here: it never signs anyone in or makes an account,
  on a self-hosted server too.
  """
  use WxWeb, :controller
  alias Wx.Import.{MicrosoftAPI, MicrosoftRun}

  @page "/import/microsoft"

  @doc """
  A plug for these pages: none of them exist without Microsoft set up. Someone signed out (or trying
  Wxnderlist in another browser: the apps open this page) signs in first, then comes back.
  """
  def on(conn, _) do
    cond do
      not MicrosoftAPI.on?() -> raise Phoenix.Router.NoRouteError, conn: conn, router: WxWeb.Router
      conn.assigns[:current_user] -> delete_session(conn, :connect_to)
      true -> conn |> put_session(:connect_to, @page) |> redirect(to: "/sign_in?for=microsoft-import") |> halt()
    end
  end

  @doc """
  Whether this sign-in is on the way to the import: this browser was sent from there, or the address
  says so (`for`, for whatever makes a link's preview: it follows the redirect without the session).
  """
  def signing_in?(conn), do: MicrosoftAPI.on?() and (get_session(conn, :connect_to) == @page or conn.params["for"] == "microsoft-import")

  @doc "What a link to the import looks like where it's shared."
  def preview do
    %{
      title: "Import from Microsoft To Do",
      description: "Bring your lists, to-dos and files from Microsoft To Do into Wxnderlist.",
      image: WxWeb.Endpoint.url() <> WxWeb.Endpoint.static_path("/images/import-microsoft.png"),
      image_alt: "Bring your lists from Microsoft To Do. An arrow goes from a plain list to the same list in Wxnderlist."
    }
  end

  def start(conn, params) do
    here = URI.parse(WxWeb.Endpoint.url())

    # Microsoft returns to the server's own name, and this session has to be there too. `moved`
    # so that a proxy that changes the name can't send it round forever.
    if conn.host != here.host and params["moved"] == nil do
      redirect(conn, external: WxWeb.Endpoint.url() <> @page <> "/start?moved=1")
    else
      {state, verifier} = {random(), random()}

      conn
      |> put_session(:microsoft_import, %{"state" => state, "verifier" => verifier, "user" => conn.assigns.current_user.id})
      |> redirect(external: MicrosoftAPI.sign_in_url(return_address(), state, verifier))
    end
  end

  # Only for the browser, and the person, that started it: the state is in their session, once.
  def callback(conn, params) do
    started = get_session(conn, :microsoft_import) || %{}
    conn = conn |> delete_session(:microsoft_import) |> put_resp_header("referrer-policy", "no-referrer")
    user = conn.assigns.current_user
    ours = is_binary(params["state"]) and is_binary(started["state"]) and Plug.Crypto.secure_compare(params["state"], started["state"]) and started["user"] == user.id

    problem =
      cond do
        not ours -> "expired"
        params["error"] == "access_denied" -> "cancelled"
        not is_binary(params["code"]) -> "refused"
        MicrosoftRun.start(user, params["code"], return_address(), started["verifier"]) == :ok -> nil
        true -> "busy"
      end

    redirect(conn, to: if(problem, do: @page <> "?problem=" <> problem, else: @page))
  end

  defp return_address, do: WxWeb.Endpoint.url() <> @page <> "/callback"
  defp random, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
end
