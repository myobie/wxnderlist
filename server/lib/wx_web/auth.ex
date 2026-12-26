defmodule WxWeb.Auth do
  @moduledoc """
  Browser sign-in. The session holds a device token like any app's; signing
  out revokes it. `on_mount :require_user` guards the LiveViews.
  """

  import Plug.Conn
  import Phoenix.Controller

  def pending_mcp_request(conn) do
    with token when is_binary(token) <- get_session(conn, :mcp_request),
         {:ok, request} <- Phoenix.Token.verify(conn, "mcp login", token, max_age: 900) do
      request
    else
      _ -> nil
    end
  end

  @doc """
  Signs the browser in and goes to the app, or to `return_to` inside it (links from emails).
  `new_account: true` (a new account whose name is a guess) asks for a name first, once,
  then goes on to where it would have. `new_user: true` starts a new account where its
  to-dos are (Wx.StartingPlace: the Welcome list) instead of the empty Inbox.
  """
  def sign_in(conn, token, return_to \\ nil, opts \\ []) do
    to = if is_binary(return_to) and String.starts_with?(return_to, "/app") and not String.contains?(return_to, "//"), do: return_to, else: "/app"
    # Opened an invite link before signing in: its page next (it asks before joining).
    join = get_session(conn, :join_token)
    to = if is_binary(join), do: "/join/" <> join, else: to
    # Opened an "add this email" link signed out: its page next (WxWeb.EmailController).
    confirm = get_session(conn, :confirm_to)
    to = if is_binary(confirm) and String.starts_with?(confirm, "/account/emails/"), do: confirm, else: to
    to = if pending_mcp_request(conn), do: "/oauth/resume", else: to
    # Signing in to allow `wx login --agent` (WxWeb.ConnectController).
    to = get_session(conn, :connect_to) || to

    # A new account's first screen: where its to-dos are (the Welcome list; Wx.StartingPlace).
    to = if opts[:new_user] && to == "/app", do: starting_place(token), else: to

    {conn, to} = if opts[:new_account], do: {put_session(conn, :after_name, to), "/welcome"}, else: {delete_session(conn, :after_name), to}

    conn
    |> delete_session(:join_token)
    |> delete_session(:confirm_to)
    |> configure_session(renew: true)
    |> put_session(:token, token)
    # Live pages use the token's socket id: signing this browser out anywhere
    # (Devices, sign out, delete account) disconnects them like the apps' sockets.
    |> put_session(:live_socket_id, "token_socket:" <> WxWeb.UserSocket.token_id(token))
    |> redirect(to: to)
  end

  defp starting_place(token) do
    case Wx.Accounts.user_for_token(token) do
      %Wx.User{} = user -> Wx.StartingPlace.path(user)
      _ -> "/app"
    end
  end

  def fetch_user(conn, _opts) do
    user = conn |> get_session(:token) |> then(&(&1 && Wx.Accounts.user_for_token(&1)))
    assign(conn, :current_user, user)
  end

  @doc """
  The People pages (Wx.People): an admin of a self-hosted server goes on, someone signed out
  signs in first, and for anyone else, and on every other server, there's no such page.
  """
  def server_admin(conn, _opts) do
    user = conn.assigns[:current_user]

    cond do
      Wx.SelfHosted.on?() and is_nil(user) -> conn |> redirect(to: "/sign_in") |> halt()
      Wx.People.admin?(user) -> conn
      true -> raise Phoenix.Router.NoRouteError, conn: conn, router: WxWeb.Router
    end
  end

  # After `:require_user`. The page is open a long time: every event, patch and message looks
  # again whether this browser is still signed in and its person still an admin.
  def on_mount(:require_server_admin, _params, _session, socket) do
    check = &still_server_admin/1

    with {:cont, socket} <- check.(socket) do
      {:cont,
       socket
       |> Phoenix.LiveView.attach_hook(:admin, :handle_event, fn _event, _params, socket -> check.(socket) end)
       |> Phoenix.LiveView.attach_hook(:admin, :handle_params, fn _params, _uri, socket -> check.(socket) end)
       |> Phoenix.LiveView.attach_hook(:admin, :handle_info, fn _message, socket -> check.(socket) end)}
    end
  end

  def on_mount(:require_user, _params, session, socket) do
    case session["token"] && Wx.Accounts.user_for_token(session["token"]) do
      %Wx.User{} = user ->
        # Signed in on the web, not with an app's token (Wx.People).
        Wx.People.put_web_session()
        # This LiveView's process makes its own requests (Wx.Web.api): rate limits count its network.
        if Phoenix.LiveView.connected?(socket), do: Wx.Rates.put_client_ip(live_client_ip(socket))
        {:cont, Phoenix.Component.assign(socket, current_user: user, token: session["token"])}
      _ -> {:halt, Phoenix.LiveView.redirect(socket, to: "/sign_in")}
    end
  end

  @doc """
  Whether this browser is still signed in and its person still an admin of the server: `{:cont, socket}`,
  or `{:halt, socket}` on its way out of there. `on_mount :require_server_admin` asks for the page;
  a component's own events don't pass through the page's, so `WxWeb.PeoplePane` asks for each.
  """
  def still_server_admin(socket) do
    case Wx.Accounts.user_for_token(socket.assigns.token) do
      %Wx.User{} = user -> if Wx.People.admin?(user), do: {:cont, Phoenix.Component.assign(socket, current_user: user)}, else: leave(socket)
      _ -> leave(socket)
    end
  end

  defp leave(socket), do: {:halt, Phoenix.LiveView.redirect(socket, to: "/app/settings")}

  defp live_client_ip(socket) do
    WxWeb.ClientIP.from_connect_info(%{
      peer_data: Phoenix.LiveView.get_connect_info(socket, :peer_data),
      x_headers: Phoenix.LiveView.get_connect_info(socket, :x_headers)
    })
  end
end

defmodule WxWeb.SessionController do
  use WxWeb, :controller

  def new(conn, _params) do
    if conn.assigns[:current_user], do: redirect(conn, to: "/app"), else: render_form(conn, %{step: :email})
  end

  def create(conn, %{"email" => email}) when is_binary(email) do
    case Wx.SignIn.start(email, ip: WxWeb.ClientIP.from_conn(conn)) do
      {:ok, %{link_only: true}} ->
        render_form(conn, %{step: :link_sent})

      {:ok, %{code: code, sent: sent}} ->
        render_form(conn, %{step: :code, email: Wx.SignIn.normalize(email), dev_code: Wx.SignIn.show_codes?() && code, sent: sent})

      {:error, :rate_limited} ->
        render_form(conn, %{step: :email, error: "Too many codes for that address. Try again in an hour."})

      {:error, {:rate_limited, action, retry_after}} ->
        render_form(conn, %{step: :email, error: Wx.Rates.message(action, retry_after)})

      {:error, {:invalid, message}} ->
        render_form(conn, %{step: :email, error: message})
    end
  end

  def create(conn, _params), do: render_form(conn, %{step: :email, error: "Enter your email."})

  def verify(conn, %{"email" => email, "code" => code} = params) when is_binary(email) and is_binary(code) do
    # `name`: a form from before the name step moved after (an open tab across a deploy).
    case Wx.SignIn.finish(email, code, name: blank_to_nil(params["name"]), device: WxWeb.Browser.name(conn), ip: WxWeb.ClientIP.from_conn(conn)) do
      {:ok, %{token: token, new_account: new?, new_user: new_user?}} -> WxWeb.Auth.sign_in(conn, token, nil, new_account: new?, new_user: new_user?)
      {:error, {:rate_limited, action, wait}} -> render_form(conn, %{step: :code, email: email, error: Wx.Rates.message(action, wait)})
      {:error, {:wrong_code, _}} -> render_form(conn, %{step: :code, email: email, error: "That code isn't right."})
      {:error, :expired} -> render_form(conn, %{step: :email, error: "That code expired. Ask for a new one."})
      {:error, :closed} -> render_form(conn, %{step: :email, error: Wx.SelfHosted.ask()})
    end
  end

  def verify(conn, _params), do: create(conn, %{})

  @doc """
  The emailed sign-in link. Opening it (a GET: mail scanners open links to check them,
  and another site can send a browser to one) only shows a button; the button signs in
  (a POST with this page's forgery token), so the link isn't used up unseen and nobody
  can sign a browser in to their own account behind its person's back.

  Where the app runs, the first button opens it and signs in there (`Wx.SignIn.app_link/1`).
  """
  def link(conn, %{"token" => link} = params) do
    case with(:ok <- link_rate(conn), do: Wx.SignIn.peek(link)) do
      {:ok, email} ->
        app = if open_in_app?(conn), do: Wx.SignIn.app_link(link)

        conn
        |> WxWeb.ConfirmPage.call([])
        |> WxWeb.ConfirmPage.render(
          id: "sign-in-link",
          title: "Sign in to Wxnderlist",
          text: "Sign in to #{host()} as #{who(email)}.",
          app: app,
          # The app's ticket lasts a few minutes: a page left open gets a new one.
          refresh: app && Wx.SignIn.ticket_seconds() - 60,
          action: "/sign_in/" <> link,
          button: if(app, do: "Sign In in This Browser", else: "Sign In"),
          fields: if(is_binary(params["return_to"]), do: [{"return_to", params["return_to"]}], else: [])
        )

      {:error, {:rate_limited, action, wait}} ->
        render_form(conn, %{step: :email, error: Wx.Rates.message(action, wait)})

      {:error, :expired} ->
        render_form(conn, %{step: :email, error: "That link has expired or was already used."})
    end
  end

  # As for the apps (WxWeb.ApiController): one count for both, so nobody tries links by the thousand.
  defp link_rate(conn), do: Wx.Rates.check(:sign_in_link, network: WxWeb.ClientIP.from_conn(conn))

  # On an iPhone, iPad or Mac, unless this browser is in the middle of something that signing in
  # here finishes (connecting an assistant, allowing `wx`, joining a list, adding an email).
  defp open_in_app?(conn) do
    Wx.SignInLink.app_for?(conn |> get_req_header("user-agent") |> List.first()) and
      is_nil(WxWeb.Auth.pending_mcp_request(conn)) and
      Enum.all?([:connect_to, :join_token, :confirm_to], &is_nil(get_session(conn, &1)))
  end

  defp host do
    uri = URI.parse(Wx.Emails.url(""))
    if uri.port in [nil, URI.default_port(uri.scheme || "https")], do: uri.host, else: "#{uri.host}:#{uri.port}"
  end

  # A guest's stand-in address means nothing to anyone.
  defp who(email), do: if(String.ends_with?(email, ".invalid"), do: "the account it was made in", else: email)

  def use_link(conn, %{"token" => link} = params) do
    case with(:ok <- link_rate(conn), do: Wx.SignIn.finish_link(link, device: WxWeb.Browser.name(conn))) do
      {:ok, %{token: token, new_account: new?, new_user: new_user?}} -> WxWeb.Auth.sign_in(conn, token, params["return_to"], new_account: new?, new_user: new_user?)
      {:error, :closed} -> render_form(conn, %{step: :email, error: Wx.SelfHosted.ask()})
      {:error, {:rate_limited, action, wait}} -> render_form(conn, %{step: :email, error: Wx.Rates.message(action, wait)})
      {:error, _} -> render_form(conn, %{step: :email, error: "That link has expired or was already used."})
    end
  end

  @doc """
  A new account's one question, after signing in: what should we call you? Prefilled only
  with a plausible name (Wx.SignInName); otherwise empty, with a placeholder.
  """
  def name(conn, _params) do
    case conn.assigns[:current_user] do
      nil -> redirect(conn, to: "/sign_in")
      user -> render_form(conn, %{step: :name, name: Wx.SignInName.guess(user.name) || "", next: after_name(conn)})
    end
  end

  @doc "Continue: saves the name (blank keeps the guess) and goes on to where signing in was going."
  def save_name(conn, params) do
    case conn.assigns[:current_user] do
      nil ->
        redirect(conn, to: "/sign_in")

      %{id: id} ->
        # The current revision: the user row is bumped by every change to their lists.
        user = Wx.Repo.get!(Wx.User, id)
        name = String.trim(params["name"] || "")

        result =
          if name == "" or name == user.name,
            do: {:ok, nil},
            else: Wx.Web.api(user, "PUT", "users/#{user.id}", %{"revision" => user.revision, "name" => name})

        case result do
          {:ok, _} -> conn |> delete_session(:after_name) |> redirect(to: after_name(conn))
          {:error, message} -> render_form(conn, %{step: :name, name: name, next: after_name(conn), error: message})
        end
    end
  end

  defp after_name(conn), do: get_session(conn, :after_name) || "/app"

  def delete(conn, _params) do
    if token = get_session(conn, :token), do: Wx.Accounts.revoke_token(token)
    conn |> configure_session(drop: true) |> redirect(to: "/sign_in")
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(v), do: v

  def render_form(conn, assigns) do
    importing = WxWeb.MicrosoftImportController.signing_in?(conn)
    conn = if importing, do: assign(conn, :preview, WxWeb.MicrosoftImportController.preview()), else: conn

    conn
    |> assign(:page_title, if(importing, do: conn.assigns.preview.title))
    |> put_layout(false)
    |> put_root_layout(html: {WxWeb.Layouts, :root})
    |> put_view(html: WxWeb.SessionHTML)
    |> render(:new, Map.merge(%{connecting: WxWeb.Auth.pending_mcp_request(conn), importing: importing, allowing: not importing and get_session(conn, :connect_to) != nil, error: nil, email: "", dev_code: nil, sent: true, name: "", next: "/app"}, assigns))
  end
end

defmodule WxWeb.SessionHTML do
  use WxWeb, :html

  def new(assigns) do
    ~H"""
    <%!-- The app's colours (the Classic theme, light or dark as the system is), as the apps draw it. Built from the built-in themes only: safe unescaped. --%>
    <style><%= Phoenix.HTML.raw(Wx.Theme.stylesheet("html:has(#wx-signin), #wx-signin", Wx.Theme.default_name())) %></style>
    <main class="wx-signin wx-signin-themed" id="wx-signin">
      <div class="wx-signin-card">
        <h1>Wxnderlist</h1>
        <p :if={@step == :email} class="wx-tagline">{Wx.SignInText.text("tagline")}</p>
        <p :if={@importing}>Sign in to import from Microsoft To Do.</p>
        <p :if={@allowing}>Sign in to let wx sign in as one of your agents.</p>
        <p :if={@connecting}>Sign in to connect <bdi>{@connecting.client_name}</bdi> to Wxnderlist.</p>
        <p :if={@error} class="wx-error">{@error}</p>
        <a :if={@step == :email and Wx.OIDC.on?()} id="oidc-sign-in" class="wx-button wx-oidc" href="/auth/oidc">Sign in with {Wx.OIDC.name()}</a>
        <p :if={@step == :email and Wx.OIDC.instead_of_email?() and is_nil(@error)} class="wx-hint">No account? {Wx.SelfHosted.ask()}</p>
        <form :if={@step == :email and not Wx.OIDC.instead_of_email?()} action="/sign_in" method="post">
          <input type="hidden" name="_csrf_token" value={Phoenix.Controller.get_csrf_token()} />
          <label>Email <input type="email" name="email" value={@email} required autofocus={not Wx.OIDC.on?()} /></label>
          <button type="submit">{Wx.SignInText.text("email_button")}</button>
          <p :if={@error != Wx.SelfHosted.ask()} class="wx-hint">{if Wx.SelfHosted.on?(), do: "No account? " <> Wx.SelfHosted.ask(), else: Wx.SignInText.text("new_here")}</p>
        </form>
        <a :if={@step == :email and Wx.AppleAuth.web_on?()} id="apple-sign-in" class="wx-apple" href="/auth/apple">
          <svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><path fill="currentColor" d="M12.152 6.896c-.948 0-2.415-1.078-3.96-1.04-2.04.027-3.91 1.183-4.961 3.014-2.117 3.675-.546 9.103 1.519 12.09 1.013 1.454 2.208 3.09 3.792 3.039 1.52-.065 2.09-.987 3.935-.987 1.831 0 2.35.987 3.96.948 1.637-.026 2.676-1.48 3.676-2.948 1.156-1.688 1.636-3.325 1.662-3.415-.039-.013-3.182-1.221-3.22-4.857-.026-3.04 2.48-4.494 2.597-4.559-1.429-2.09-3.623-2.324-4.39-2.376-2-.156-3.675 1.09-4.61 1.09zM15.53 3.83c.843-1.012 1.4-2.427 1.245-3.83-1.207.052-2.662.805-3.532 1.818-.78.896-1.454 2.338-1.273 3.714 1.338.104 2.715-.688 3.559-1.701"/></svg>
          {Wx.SignInText.text("apple_button")}
        </a>
        <%!-- Its spaces are the fixture's own, so nothing is added between the pieces. --%>
        <p :if={@step == :email and Wx.SignInText.agreement()} id="agree" class="wx-hint"><%= for piece <- Wx.SignInText.agreement() do %><%= case piece do %><% {title, url} -> %><a href={url} target="_blank" rel="noopener">{title}</a><% words -> %>{words}<% end %><% end %></p>
        <p :if={@step == :link_sent} id="link-sent">{Wx.SignIn.link_only_message()}</p>
        <form :if={@step == :code} action="/sign_in/verify" method="post">
          <input type="hidden" name="_csrf_token" value={Phoenix.Controller.get_csrf_token()} />
          <input type="hidden" name="email" value={@email} />
          <p :if={@sent and Wx.SelfHosted.on?()}>{Wx.SelfHosted.code_sent()}</p>
          <p :if={@sent and not Wx.SelfHosted.on?()}>We emailed a code to <strong>{@email}</strong>.</p>
          <p :if={!@sent} id="no-email">{Wx.SignIn.no_email_message()}</p>
          <p :if={@dev_code} class="wx-hint">Development server: the code is {@dev_code}.</p>
          <label>Code <input name="code" inputmode="numeric" autocomplete="one-time-code" value={@dev_code} required autofocus /></label>
          <button type="submit">{Wx.SignInText.text("code_button")}</button>
        </form>
        <form :if={@step == :name} id="name-step" action="/welcome" method="post">
          <input type="hidden" name="_csrf_token" value={Phoenix.Controller.get_csrf_token()} />
          <p>Welcome to Wxnderlist.</p>
          <label>What should we call you? <input name="name" value={@name} placeholder="Your name" autocomplete="name" autofocus /></label>
          <button type="submit">Continue</button>
          <a id="skip-name" class="wx-hint wx-skip" href={@next}>Skip</a>
        </form>
      </div>
    </main>
    """
  end
end

defmodule WxWeb.JoinController do
  @moduledoc """
  Opening an invite link: sign in (or make an account) first, then a page asks; its
  button joins (a POST with the page's forgery token) and goes to the list. Opening the
  link alone joins nothing and tells nobody who opened it: another site can send a
  signed-in browser to a link.

  An invitation emailed to an address with no account, opened signed out, asks too, and its
  button makes that account, signs this browser in and joins (Wx.InviteLinks.join_as_newcomer/2):
  the email it came in shows the address is theirs, as a sign-in link does.
  """
  use WxWeb, :controller

  plug WxWeb.ConfirmPage

  def show(conn, %{"token" => token}) do
    case conn.assigns.current_user do
      nil ->
        with :ok <- Wx.Rates.check(:invite_link_join, network: WxWeb.ClientIP.from_conn(conn)),
             {:ok, email} <- Wx.InviteLinks.newcomer(token),
             {:ok, %{title: title, kind: kind}} <- Wx.InviteLinks.peek(token) do
          WxWeb.ConfirmPage.render(conn,
            id: "join",
            title: "Join “#{title}”?",
            text: "You'll make a Wxnderlist account for #{email} and join this #{kind}. The people in it see that you did.",
            action: "/join/" <> token,
            button: "Join"
          )
        else
          _ -> conn |> put_session(:join_token, token) |> put_flash(:info, "Sign in to join.") |> redirect(to: "/sign_in")
        end

      user ->
        # A wrong token counts too: guessing links is what this limits (docs/limits.md).
        with :ok <- Wx.Rates.check(:invite_link_join, person: user.id, network: WxWeb.ClientIP.from_conn(conn)),
             {:ok, %{title: title, kind: kind}} <- Wx.InviteLinks.peek(token) do
          WxWeb.ConfirmPage.render(conn,
            id: "join",
            title: "Join “#{title}”?",
            text: "You'll join this #{kind} as #{user.name} (#{user.email}), and the people in it see that you did.",
            action: "/join/" <> token,
            button: "Join"
          )
        end
        |> case do
          %Plug.Conn{} = conn -> conn
          {:error, {:rate_limited, action, wait}} -> conn |> put_flash(:error, Wx.Rates.message(action, wait)) |> redirect(to: "/app")
          _ -> conn |> put_flash(:error, "That invite link doesn't work any more. Ask for a new one.") |> redirect(to: "/app")
        end
    end
  end

  def join(conn, %{"token" => token}) do
    case conn.assigns.current_user do
      nil ->
        with :ok <- Wx.Rates.check(:invite_link_join, network: WxWeb.ClientIP.from_conn(conn)),
             {:ok, %{session: session, joined: joined}} <- Wx.InviteLinks.join_as_newcomer(token, device: WxWeb.Browser.name(conn)) do
          to = case joined do
            %{list_id: id} -> "/app/lists/#{id}"
            %{shared_folder_id: id} -> first_list(id)
          end
          WxWeb.Auth.sign_in(conn, session.token, to, new_account: session.new_account, new_user: true)
        else
          _ -> conn |> put_session(:join_token, token) |> put_flash(:info, "Sign in to join.") |> redirect(to: "/sign_in")
        end

      user ->
        with :ok <- Wx.Rates.check(:invite_link_join, person: user.id, network: WxWeb.ClientIP.from_conn(conn)) do
          Wx.InviteLinks.join(user, token)
        end
        |> case do
          {:error, {:rate_limited, action, wait}} -> conn |> put_flash(:error, Wx.Rates.message(action, wait)) |> redirect(to: "/app")
          {:ok, %{list_id: id}} -> redirect(conn, to: "/app/lists/#{id}")
          {:ok, %{shared_folder_id: id}} -> redirect(conn, to: first_list(id))
          _ -> conn |> put_flash(:error, "That invite link doesn't work any more. Ask for a new one.") |> redirect(to: "/app")
        end
    end
  end

  defp first_list(folder_id) do
    import Ecto.Query
    case Wx.Repo.one(from l in Wx.List, where: l.shared_folder_id == ^folder_id and is_nil(l.deleted_at), order_by: l.position, limit: 1, select: l.id) do
      nil -> "/app"
      id -> "/app/lists/#{id}"
    end
  end
end
