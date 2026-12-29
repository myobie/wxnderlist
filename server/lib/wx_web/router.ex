defmodule WxWeb.Router do
  use WxWeb, :router
  import WxWeb.Auth, only: [fetch_user: 2, server_admin: 2]

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {WxWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_user
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  # MCP clients ask for a server stream (GET, Accept: text/event-stream): they must get 405
  # (there's none), not the 406 `accepts` raises.
  pipeline :mcp do
  end

  scope "/", WxWeb do
    pipe_through :browser

    get "/", PageController, :home
    get "/oauth/authorize", OAuthController, :authorize
    get "/oauth/resume", OAuthController, :resume
    post "/oauth/consent", OAuthController, :consent
    # Allowing `wx login --agent` (Wx.AgentSignIn).
    get "/connect", ConnectController, :enter
    get "/connect/:code", ConnectController, :show
    post "/connect/:code", ConnectController, :answer
    get "/sign_in", SessionController, :new
    post "/sign_in", SessionController, :create
    post "/sign_in/verify", SessionController, :verify
    get "/sign_in/:token", SessionController, :link
    post "/sign_in/:token", SessionController, :use_link
    # A new account's name, asked once after signing in (WxWeb.SessionController.name/2).
    get "/welcome", SessionController, :name
    post "/welcome", SessionController, :save_name
    get "/join/:token", JoinController, :show
    post "/join/:token", JoinController, :join
    get "/account/emails/:token", EmailController, :show
    post "/account/emails/:token", EmailController, :confirm
    delete "/sign_out", SessionController, :delete
    get "/files/:id", FileController, :show
    get "/avatars/:id", FileController, :avatar
    get "/export.json", FileController, :export
    get "/export.wxbackup", FileController, :backup

    live_session :app, on_mount: {WxWeb.Auth, :require_user} do
      live "/app", AppLive
      live "/app/lists/:list_id", AppLive
      # A to-do's own address (Copy Link): opens it in whichever list it's in.
      live "/app/tasks/:task_id", AppLive
      live "/app/smart/:kind", AppLive
      # A search (?q=, as Wx.ItemQuery writes it), and one the person saved.
      live "/app/search", AppLive, :search
      live "/app/saved/:saved_id", AppLive
      # Settings, a dialog over the lists: WxWeb.SettingsPage.at/2 reads which page of it.
      for path <- WxWeb.SettingsPage.addresses(), do: live(path, AppLive, :settings)
    end
  end

  # Importing from Microsoft To Do (Wx.Import.MicrosoftRun): only where it's set up.
  pipeline :microsoft_import do
    plug :browser
    plug :microsoft_on
  end

  defp microsoft_on(conn, opts), do: WxWeb.MicrosoftImportController.on(conn, opts)

  scope "/import/microsoft", WxWeb do
    pipe_through :microsoft_import
    get "/start", MicrosoftImportController, :start
    get "/callback", MicrosoftImportController, :callback

    live_session :microsoft_import, on_mount: {WxWeb.Auth, :require_user} do
      live "/", MicrosoftImportLive
    end
  end

  # A self-hosted server's people, for its admins (Wx.People). A 404 everywhere else.
  # A live session of its own, so getting here always goes through `server_admin`.
  scope "/app/settings/people", WxWeb do
    pipe_through [:browser, :server_admin]

    live_session :people, on_mount: [{WxWeb.Auth, :require_user}, {WxWeb.Auth, :require_server_admin}] do
      live "/", AppLive, :settings
      live "/new", AppLive, :settings
      live "/server", AppLive, :settings
      live "/:person", AppLive, :settings
    end
  end

  if Application.compile_env(:wxnderlist, :dev_routes) do
    scope "/dev" do
      pipe_through :browser
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  # Mail to Wxnderlist: an email (raw, or a webhook's JSON) becomes a to-do.
  scope "/mail", WxWeb do
    pipe_through :api
    post "/:secret", MailController, :create
  end

  # A read-only calendar of your to-dos with due dates (secret URL).
  scope "/calendar", WxWeb do
    get "/:secret", CalendarController, :show
  end

  # Apple's web sign-in. The web app starts and finishes in the browser (its session holds the secret);
  # the Mac app starts with a challenge and finishes at /api/sign_in/apple/web.
  scope "/auth/apple", WxWeb do
    pipe_through :browser
    get "/", AppleWebController, :start
    get "/finish", AppleWebController, :finish
  end

  # A self-hosted server's own sign-in provider (Wx.OIDC): a 404 unless it's set up.
  scope "/auth/oidc", WxWeb do
    pipe_through :browser
    get "/", OIDCController, :start
    get "/callback", OIDCController, :callback
    post "/link", OIDCController, :link
  end

  # Apple posts the result here from its own page: no session or forgery check.
  # The signed state carries what's needed.
  scope "/auth/apple", WxWeb do
    post "/callback", AppleWebController, :callback
  end

  scope "/", WxWeb do
    get "/.well-known/oauth-protected-resource", OAuthController, :protected
    get "/.well-known/oauth-protected-resource/mcp", OAuthController, :protected
    get "/.well-known/oauth-authorization-server", OAuthController, :metadata
    post "/oauth/register", OAuthController, :register
    post "/oauth/token", OAuthController, :token
    post "/oauth/revoke", OAuthController, :revoke
  end

  scope "/mcp", WxWeb do
    pipe_through [:mcp, WxWeb.Plugs.BearerAuth]
    post "/", MCPController, :post
    post "/:secret", MCPController, :post_secret
    get "/:secret", MCPController, :get
    get "/", MCPController, :get
    # Ending a session (MCP Apps clients get a session id): there's nothing to end.
    delete "/:secret", MCPController, :get
    delete "/", MCPController, :get
  end

  scope "/api", WxWeb do
    pipe_through [:api, WxWeb.Plugs.BearerAuth]

    post "/dev/session", ApiController, :dev_session
    get "/sign_in/options", ApiController, :sign_in_options
    post "/try", ApiController, :try_without_account
    post "/sign_in", ApiController, :start_sign_in
    post "/sign_in/verify", ApiController, :finish_sign_in
    # A sign-in link, from the app it opened or `wx login --link`: whose it is, then the sign-in.
    post "/sign_in/link/check", ApiController, :check_sign_in_link
    post "/sign_in/link", ApiController, :sign_in_with_link
    post "/sign_in/apple", ApiController, :apple_sign_in
    post "/sign_in/apple/web", ApiController, :apple_web_sign_in
    post "/sign_in/agent", ApiController, :start_agent_sign_in
    post "/sign_in/agent/wait", ApiController, :wait_agent_sign_in
    delete "/session", ApiController, :sign_out
    # A whole-account backup (a zip), to move to another server: download and restore.
    get "/backup", ApiController, :backup
    post "/backup", ApiController, :restore
    match :*, "/*path", ApiController, :dispatch
  end
end
