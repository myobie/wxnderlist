defmodule Wx.TipJarTest do
  @moduledoc "The tip jar's config (fixtures/tip_jar.json), and its API route."
  use Wx.DataCase, async: true

  import Wx.SyncHelpers
  alias Wx.Api.Router

  @fixture Path.expand("../../../fixtures/tip_jar.json", __DIR__) |> File.read!() |> Jason.decode!()

  for {c, i} <- Enum.with_index(@fixture["config_cases"]) do
    @case c
    test "config case #{i}: #{inspect(c["env"])}" do
      config = Wx.TipJar.config(@case["env"])
      assert config.enabled == @case["enabled"]
      assert Enum.map(config.web, & &1.id) == @case["web_tiers"]
      assert Enum.map(config.tiers, & &1.id) == Enum.map(@fixture["tiers"], & &1["id"])
    end
  end

  test "GET tip_jar answers signed-in people (off unless the server turns it on)" do
    ann = user!("ann")
    assert {:ok, %{enabled: false, tiers: tiers, web: []}} = Router.call("GET", "tip_jar", %{}, ann)
    assert Enum.map(tiers, & &1.id) == ~w(cookie coffee lunch thanks)
  end

  describe "web settings" do
    import Phoenix.ConnTest
    import Phoenix.LiveViewTest
    @endpoint WxWeb.Endpoint

    defp sign_in(user) do
      token = Wx.Accounts.issue_token(user, "Web")
      build_conn() |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session(:token, token)
    end

    test "hidden unless the server turns it on" do
      {:ok, _view, html} = live(sign_in(user!("ann")), "/app/settings")
      refute html =~ "Support Us"
    end
  end
end
