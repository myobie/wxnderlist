defmodule Wx.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    Wx.Rates.configure()

    Wx.Backup.sweep_leftovers()

    # A self-hosted server's own sign-in provider (OIDC_ISSUER and the rest; docs/self-hosting.md).
    Wx.OIDC.configure()

    children = [
      # Recent errors in memory (GET /_status), first so it hears everything after.
      Wx.Errors,
      # Sign-in emails and errors per minute, for GET /_alerts (Wx.Alerts).
      Wx.Alerts,
      WxWeb.Telemetry,
      Wx.Repo,
      # Database queue and query times over the last minute, and the rest of GET /_status.
      Wx.Status,
      {DNSCluster, query: Application.get_env(:wxnderlist, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Wx.PubSub},
      # Every root's latest revision, so GET /root answers "unchanged" without the database.
      {Wx.RootRevisions, Application.get_env(:wxnderlist, Wx.RootRevisions, [])},
      Wx.LinkPreview,
      # Apple's Sign in with Apple keys, fetched hourly so a sign-in never waits on Apple.
      Wx.AppleKeys,
      # Rate limits against abuse: counts in Mnesia, old windows swept (Wx.Rates).
      Wx.Rates,
      # Who has a list open, and which item (Wx.Presence).
      Wx.Presence,
      {Task.Supervisor, name: Wx.RequestSupervisor},
      # Imports from Microsoft To Do under way, one a person (Wx.Import.MicrosoftRun).
      {DynamicSupervisor, name: Wx.Import.Runs, strategy: :one_for_one},
      # Who has a socket open right now, on any machine of the cluster (for "email only when offline").
      %{id: Wx.Online, start: {:pg, :start_link, [Wx.Online]}},
      # App copies in front and being used (Wx.Push).
      {Oban, Application.fetch_env!(:wxnderlist, Oban)},
      # Tells ALERT_USER_ID when a machine starts or stops (off unless set).
      Wx.ClusterWatch
    ] ++
      # A self-hosted server's own sign-in provider: its addresses and keys (off unless set).
      Wx.OIDC.children() ++
      Wx.Metrics.children() ++
      [
      # Start to serve requests, typically the last entry
      WxWeb.Endpoint
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Wx.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    WxWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
