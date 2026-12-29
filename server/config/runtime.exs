import Config

# Rate limits keep their counts in a RAM-only Mnesia table (Wx.Rates). Nothing is
# written to disk, but Mnesia wants a directory: a temporary one, so a read-only
# release filesystem is fine.
config :mnesia, dir: String.to_charlist(Path.join(System.tmp_dir!(), "wx-mnesia-#{config_env()}"))

# A self-hosted server (Wx.SelfHosted, docs/self-hosting.md): accounts are made by an admin only.
# compose.yaml sets it. Off unless it's "on". Tests turn it on themselves.
if config_env() != :test do
  self_hosted = String.trim(System.get_env("SELF_HOSTED", "")) == "on"
  config :wxnderlist, :self_hosted, self_hosted
  # No Sign in with Apple there, so Apple's keys aren't fetched.
  if self_hosted, do: config(:wxnderlist, :apple_keys_fetch, false)
  # New after each restore from a backup (bin/self-host restore writes it): the apps ask people to sign in again.
  if self_hosted, do: config(:wxnderlist, :restored, System.get_env("WX_RESTORED"))
end

# Sign in with Apple: the bundle IDs whose identity tokens this server accepts
# (comma-separated). Default: app.wxlist and com.myobie.wxnderlist. Set it when the apps use
# your own bundle IDs (Signing.local.xcconfig; docs/developing.md "Your own bundle IDs").
if audiences = System.get_env("APPLE_AUDIENCES") do
  config :wxnderlist, :apple_audiences, audiences |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
end

# Apple's web sign-in, for the web app and the Mac download: the Services ID
# from the Apple developer site. Unset: no web sign-in.
if services_id = System.get_env("APPLE_SERVICES_ID") do
  config :wxnderlist, :apple_services_id, String.trim(services_id)
end

# Push notifications (APNs; docs/push.md): an APNs key (.p8) from the Apple
# developer site, as text (APNS_KEY) or a file (APNS_KEY_PATH), its key id, the
# team id and the apps' bundle id (APNS_TOPIC). Unset: no pushes, email as before.
apns_key =
  case {System.get_env("APNS_KEY"), System.get_env("APNS_KEY_PATH")} do
    {key, _} when is_binary(key) and key != "" -> key
    {_, path} when is_binary(path) and path != "" -> File.read!(path)
    _ -> nil
  end

if apns_key do
  config :wxnderlist, :apns,
    key: apns_key,
    key_id: System.fetch_env!("APNS_KEY_ID"),
    team_id: System.fetch_env!("APNS_TEAM_ID"),
    topic: System.get_env("APNS_TOPIC", "app.wxlist")
end

# Deleting an account revokes its Apple sign-in (Wx.AppleTokens): a key with Sign in with Apple
# turned on, from the Apple developer site, as text (APPLE_SIGN_IN_KEY) or a file
# (APPLE_SIGN_IN_KEY_PATH), its key id, and the team id (APPLE_TEAM_ID, else APNS_TEAM_ID).
# Unset: nothing is revoked.
apple_sign_in_key =
  case {System.get_env("APPLE_SIGN_IN_KEY"), System.get_env("APPLE_SIGN_IN_KEY_PATH")} do
    {key, _} when is_binary(key) and key != "" -> key
    {_, path} when is_binary(path) and path != "" -> File.read!(path)
    _ -> nil
  end

if apple_sign_in_key do
  config :wxnderlist, :apple_sign_in,
    key: apple_sign_in_key,
    key_id: System.fetch_env!("APPLE_SIGN_IN_KEY_ID"),
    team_id: System.get_env("APPLE_TEAM_ID") || System.fetch_env!("APNS_TEAM_ID")
end

# Importing from Microsoft To Do (docs/self-hosting.md): an app registered with Microsoft, its
# Application (client) ID and a client secret. Unset: the option isn't shown.
with id when id not in [nil, ""] <- System.get_env("MICROSOFT_CLIENT_ID"),
     secret when secret not in [nil, ""] <- System.get_env("MICROSOFT_CLIENT_SECRET") do
  config :wxnderlist, :microsoft, client_id: String.trim(id), client_secret: String.trim(secret)
end

# Reports of invitations, comments and people (Wx.Reports, docs/features.md, Report and block) are
# emailed here. Unset: a report is only logged (its kind and ids, never its words).
if support = System.get_env("SUPPORT_EMAIL") do
  config :wxnderlist, :support_email, String.trim(support)
end

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# A release only listens for requests with PHX_SERVER=true (bin/container-entrypoint).
if System.get_env("PHX_SERVER") do
  config :wxnderlist, WxWeb.Endpoint, server: true
end

config :wxnderlist, WxWeb.Endpoint, http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# Prometheus metrics on their own port (Wx.Metrics); off unless set.
config :wxnderlist, :metrics_port, (port = System.get_env("METRICS_PORT")) && String.to_integer(port)
# GET /_status answers only with this as its bearer token (Wx.Status); off unless set.
config :wxnderlist, :status_token, System.get_env("STATUS_TOKEN")

# A chat for each list (Wx.Messages); off unless set.
config :wxnderlist, :list_chat, System.get_env("LIST_CHAT") == "on"

if config_env() == :prod do
  # Email: Cloudflare Email Service when CLOUDFLARE_EMAIL_TOKEN is set (with
  # CLOUDFLARE_ACCOUNT_ID), Postmark when POSTMARK_API_KEY is set, or any mail server
  # over SMTP when SMTP_HOST is set (Wx.Mailer.SMTP). Without one of them (a private
  # server on your own machine), emails go to the log.
  # A blank setting counts as unset (Docker Compose passes "" for ones you leave out).
  present = fn name -> with value when is_binary(value) <- System.get_env(name), v when v != "" <- String.trim(value), do: v, else: (_ -> nil) end

  cond do
    token = present.("CLOUDFLARE_EMAIL_TOKEN") ->
      config :wxnderlist, Wx.Mailer,
        adapter: Wx.Mailer.Cloudflare,
        api_token: token,
        account_id: System.fetch_env!("CLOUDFLARE_ACCOUNT_ID")

    key = present.("POSTMARK_API_KEY") ->
      config :wxnderlist, Wx.Mailer, adapter: Swoosh.Adapters.Postmark, api_key: key

    present.("SMTP_HOST") ->
      config :wxnderlist, Wx.Mailer, Wx.Mailer.SMTP.config(present)

    true ->
      config :wxnderlist, Wx.Mailer, adapter: Swoosh.Adapters.Logger, level: :info
  end

  # deleted_at sweeping: permanently deleting what was deleted long enough ago (Wx.DeletedAtSweeper). Off: it only counts, in the log.
  config :wxnderlist, :sweep_deleted_at, System.get_env("SWEEP_DELETED_AT") == "on"

  # Trying it without an account (Wx.Guests), and the header a trusted proxy puts
  # the visitor's address in (on Fly: fly-client-ip). Without it, the connection's.
  config :wxnderlist, :try_without_account, System.get_env("TRY_WITHOUT_ACCOUNT") == "on"
  config :wxnderlist, :client_ip_header, System.get_env("CLIENT_IP_HEADER")


  config :swoosh, local: false
  # Who hears when a machine starts or stops (Wx.ClusterWatch): an account id. Off unless set.
  config :wxnderlist, Wx.ClusterWatch, to: System.get_env("ALERT_USER_ID")

  # Who emails come from: MAIL_FROM, or hello@ this server's own host (never our domain:
  # a self-hosted server sending as wxnderlist.app would bounce or look like spoofing).
  # Ours set it in fly.toml and fly.production.toml.
  config :wxnderlist, :mail_from, {"Wxnderlist", present.("MAIL_FROM") || "hello@#{present.("PHX_HOST") || "localhost"}"}

  # Files in a folder on this machine (Wx.Storage.Folder), when FILES_DIR names one.
  files_dir = present.("FILES_DIR")

  if files_dir do
    config :wxnderlist, Wx.Storage, adapter: Wx.Storage.Folder
    config :wxnderlist, Wx.Storage.Folder, folder: files_dir
  else
    # File storage: any S3-compatible service (Tigris or R2 on Fly).
    # `fly storage create` sets BUCKET_NAME and AWS_* instead; those work too.
    storage_env = fn name, fly_name -> System.get_env(name) || System.fetch_env!(fly_name) end

    config :wxnderlist, Wx.Storage, adapter: Wx.Storage.S3, bucket: storage_env.("STORAGE_BUCKET", "BUCKET_NAME")

    config :ex_aws,
      access_key_id: storage_env.("STORAGE_ACCESS_KEY_ID", "AWS_ACCESS_KEY_ID"),
      secret_access_key: storage_env.("STORAGE_SECRET_ACCESS_KEY", "AWS_SECRET_ACCESS_KEY")

    # Where storage is, as clients reach it (they upload to it straight): STORAGE_PUBLIC_URL
    # (https://files.example.com, http://my-mac.ts.net:9000) says it all at once; otherwise
    # https at STORAGE_HOST and STORAGE_PORT.
    storage_endpoint =
      case System.get_env("STORAGE_PUBLIC_URL") do
        url when url not in [nil, ""] ->
          %URI{scheme: scheme, host: host, port: port} = URI.parse(String.trim(url))

          if scheme not in ["http", "https"] or host in [nil, ""],
            do: raise("STORAGE_PUBLIC_URL must be an http or https address, like https://files.example.com")

          [scheme: scheme <> "://", host: host, port: port]

        _ ->
          [
            scheme: "https://",
            host: System.fetch_env!("STORAGE_HOST"),
            port: String.to_integer(System.get_env("STORAGE_PORT", "443"))
          ]
      end

    storage_region = [region: System.get_env("STORAGE_REGION", "auto")]

    # STORAGE_INTERNAL_URL: where the server itself reaches storage, when that isn't where
    # clients do (compose.yaml: http://storage:3900 on its own network, so the server never
    # has to reach WX_HOST from inside a container). Upload and download URLs still name
    # the public address.
    case System.get_env("STORAGE_INTERNAL_URL") do
      url when url not in [nil, ""] ->
        %URI{scheme: scheme, host: host, port: port} = URI.parse(String.trim(url))

        if scheme not in ["http", "https"] or host in [nil, ""],
          do: raise("STORAGE_INTERNAL_URL must be an http or https address, like http://storage:3900")

        config :ex_aws, :s3, [scheme: scheme <> "://", host: host, port: port] ++ storage_region
        config :wxnderlist, Wx.Storage.S3, public_endpoint: storage_endpoint

      _ ->
        config :ex_aws, :s3, storage_endpoint ++ storage_region
    end
  end

  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  # A database reached over the internet (production on DigitalOcean) needs TLS.
  # DATABASE_CA_CERT names its certificate authority in priv/certs; Postgrex
  # then checks the certificate and the host name. Unset: no TLS (Fly's own
  # network for staging; a database on the same machine for self-hosting).
  maybe_ssl =
    case System.get_env("DATABASE_CA_CERT") do
      nil -> []
      "" -> []
      name -> [ssl: [cacertfile: Application.app_dir(:wxnderlist, Path.join("priv/certs", name))]]
    end

  config :wxnderlist, Wx.Repo,
    maybe_ssl ++
      [
        url: database_url,
        pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
        # How long a query may wait for a connection before it's dropped (a 500), docs/load-testing.md.
        queue_target: String.to_integer(System.get_env("DB_QUEUE_TARGET_MS") || "50"),
        queue_interval: String.to_integer(System.get_env("DB_QUEUE_INTERVAL_MS") || "1000"),
        socket_options: maybe_ipv6
      ]

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :wxnderlist, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  scheme = System.get_env("PHX_SCHEME", "https")

  url_port = String.to_integer(System.get_env("PHX_URL_PORT", if(scheme == "https", do: "443", else: "4100")))

  # Links in emails (sign-in links, notifications) point back at this server.
  default_public_url =
    if {scheme, url_port} in [{"https", 443}, {"http", 80}],
      do: "#{scheme}://#{host}",
      else: "#{scheme}://#{host}:#{url_port}"

  config :wxnderlist, :public_url, System.get_env("PUBLIC_URL", default_public_url)

  # More names this server answers to (comma-separated), besides PHX_HOST: browsers and sockets
  # from them are let in, and Apple's web sign-in returns to the name it began on. Links in
  # emails and invites still use PHX_HOST (PUBLIC_URL).
  hosts = [host | System.get_env("PHX_OTHER_HOSTS", "") |> String.split(",", trim: true) |> Enum.map(&String.trim/1)]
  config :wxnderlist, :hosts, hosts

  config :wxnderlist, WxWeb.Endpoint,
    url: [host: host, port: url_port, scheme: scheme],
    # Browsers and sockets are let in from PHX_HOST and PHX_OTHER_HOSTS (a server reached by
    # several names lists them there).
    check_origin: Enum.map(hosts, &("//" <> &1)),
    # Every interface, IPv6 and IPv4.
    http: [ip: {0, 0, 0, 0, 0, 0, 0, 0}],
    secret_key_base: secret_key_base
end

if config_env() != :test do
  config :wxnderlist, :mcp_client_documents, System.get_env("MCP_CLIENT_DOCUMENTS") == "on"

  # Off unless MCP_LEGACY=read (docs/mcp-oauth.md).
  config :wxnderlist, :mcp_legacy, (if System.get_env("MCP_LEGACY") == "read", do: :read, else: :off)
end
