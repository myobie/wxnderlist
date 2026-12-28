import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :wxnderlist, Wx.Repo,
  username: System.get_env("PGUSER") || System.get_env("USER"),
  password: System.get_env("PGPASSWORD"),
  hostname: "localhost",
  database: "wx_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2,
  # In shared mode every process waits for the test's one connection: 32 requests at once
  # (socket_test) queued past the default 50 ms target and were dropped on a busy machine.
  queue_target: 5_000,
  queue_interval: 10_000

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :wxnderlist, WxWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "fFG5x5FSRJ+8+Qw5pPj3ssphromfFzM6OVq/inMNfDcb3/ptFiX6mW5Le/rRP9+E",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

config :wxnderlist, dev_auth: true
# Live notes and pages check who's listening every 200 ms, not 5 s (WxWeb.LiveDoc).
config :wxnderlist, live_doc_recheck_ms: 200
config :wxnderlist, try_without_account: true

config :wxnderlist, Wx.Storage, adapter: Wx.Storage.Memory

# No loading at boot (the sandbox isn't open yet): tests fill it from their own writes.
config :wxnderlist, Wx.RootRevisions, load: false

config :wxnderlist, Oban, testing: :manual

config :wxnderlist, Wx.Mailer, adapter: Swoosh.Adapters.Test
config :swoosh, :api_client, false
config :wxnderlist, :mail_from, {"Wxnderlist", "hello@wxnderlist.test"}
config :wxnderlist, :public_url, "http://localhost:4002"

# Link previews never fetch in tests (they put previews in with Wx.LinkPreview.put/2).
config :wxnderlist, :link_preview_fetch, false

# Rate limits (Wx.Rates): every test shares one network (127.0.0.1), some share
# addresses (ann@example.com), and counts outlive each test. Room for the whole
# suite; Wx.RatesTest reads the numbers rather than assuming them.
config :wxnderlist, :rates, %{
  agent_sign_in: %{network: %{seconds: 3600, max: 10_000}},
  guest: %{network: %{seconds: 86_400, max: 100_000}},
  oauth: %{network: %{seconds: 60, max: 1_000}},
  oauth_register: %{network: %{seconds: 3600, max: 1_000}},
  oauth_token: %{network: %{seconds: 60, max: 1_000}},
  sign_in_email: %{email: %{seconds: 600, max: 1_000}, network: %{seconds: 3600, max: 100_000}},
  sign_in_link: %{network: %{seconds: 3600, max: 100_000}},
  task: %{network: %{seconds: 3600, max: 100_000}},
  comment: %{network: %{seconds: 3600, max: 100_000}},
  invitation: %{network: %{seconds: 3600, max: 100_000}},
  invite_link: %{network: %{seconds: 3600, max: 100_000}},
  invite_link_join: %{network: %{seconds: 3600, max: 100_000}},
  report: %{network: %{seconds: 3600, max: 100_000}},
  diagnostic: %{network: %{seconds: 3600, max: 100_000}}
}

# Reports go here (Wx.Reports); a test takes it away to see a server without one.
config :wxnderlist, :support_email, "support@wxnderlist.test"

# Tests give Apple's keys in the app env (:apple_keys); never fetch Apple's (Wx.AppleKeys).
config :wxnderlist, :apple_keys_fetch, false

# Pushes go to Wx.Push.Fake, off unless a test turns it on.
config :wxnderlist, :push_sender, Wx.Push.Fake

# As servers run: old connector links still work, new ones aren't made.
config :wxnderlist, :mcp_legacy, :read
