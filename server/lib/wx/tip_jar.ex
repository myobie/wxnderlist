defmodule Wx.TipJar do
  @moduledoc """
  The tip jar (docs/tip-jar.md): whether it's on, and the Stripe link for each
  tier on the web. Read from the environment; nothing about tips is stored.
  The apps pay with Apple's in-app purchase and only ask this whether to show it.
  """

  # Tiers come from the shared fixtures/tip_jar.json (read at compile time).
  @fixture_path Path.expand("../../../fixtures/tip_jar.json", __DIR__)
  @external_resource @fixture_path
  @fixture @fixture_path |> File.read!() |> Jason.decode!()
  @tiers @fixture["tiers"]

  @words @fixture["words"]

  def tiers, do: @tiers

  @doc "What the page says (`words` in the fixture)."
  def words(key), do: Map.fetch!(@words, key)

  @doc "Whether the web has tips to show: it's on, with at least one Stripe link."
  def web?(config \\ config()), do: config.enabled and config.web != []

  @doc "The tip jar for `env` (the system environment by default)."
  def config(env \\ System.get_env()) do
    enabled = env["TIP_JAR"] == "on"

    web =
      for tier <- @tiers, enabled, url = stripe_url(env, tier["id"]), url != nil do
        %{id: tier["id"], label: tier["label"], symbol: tier["symbol"], usd: tier["usd"], url: url}
      end

    %{enabled: enabled, tiers: Enum.map(@tiers, &%{id: &1["id"], label: &1["label"], symbol: &1["symbol"], usd: &1["usd"]}), web: web}
  end

  # Only Stripe's own https pages.
  defp stripe_url(env, id) do
    case env["TIP_JAR_STRIPE_" <> String.upcase(id)] do
      "https://buy.stripe.com/" <> _ = url -> url
      "https://checkout.stripe.com/" <> _ = url -> url
      _ -> nil
    end
  end
end
