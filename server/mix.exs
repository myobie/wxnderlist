defmodule Wx.MixProject do
  use Mix.Project

  def project do
    [
      app: :wxnderlist,
      version: "0.1.0",
      elixir: "~> 1.15",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Wx.Application, []},
      # :tools for tprof (bin/production-profile: where production's CPU goes).
      extra_applications: [:logger, :runtime_tools, :mnesia, :tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:phoenix, "~> 1.8.7"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, ">= 0.0.0"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.1.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.3", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      # Prometheus metrics (Wx.Metrics), served only when METRICS_PORT is set.
      {:telemetry_metrics_prometheus_core, "~> 1.2"},
      {:jason, "~> 1.2"},
      {:dns_cluster, "~> 0.2.0"},
      {:bandit, "~> 1.5"},
      {:ex_aws, "~> 2.5"},
      {:ex_aws_s3, "~> 2.5"},
      {:sweet_xml, "~> 0.7"},
      {:req, "~> 0.5"},
      {:oban, "~> 2.19"},
      # Signing in with OIDC on a self-hosted server (Wx.OIDC). jose signs and checks its tokens.
      {:oidcc, "~> 3.9 and >= 3.9.2"},
      {:jose, "~> 1.11 and >= 1.11.13"},
      {:swoosh, "~> 1.19"},
      # Email over SMTP (Wx.Mailer.SMTP).
      {:gen_smtp, "~> 1.3"},
      {:tz, "~> 0.28"},
      {:rustler, "~> 0.36"},
      # The QR code in Settings ▸ Account ▸ Add a Device (MIT, no dependencies of its own).
      {:eqrcode, "~> 0.2"},
      {:mint_web_socket, "~> 1.0", only: :test}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["compile", "tailwind wxnderlist", "esbuild wxnderlist"],
      "assets.deploy": [
        "tailwind wxnderlist --minify",
        "esbuild wxnderlist --minify",
        "phx.digest"
      ],
      precommit: ["compile --warnings-as-errors", "deps.unlock --unused", "test"]
    ]
  end
end
