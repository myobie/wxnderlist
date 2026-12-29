defmodule WxWeb.AgentOffersTest do
  @moduledoc """
  In a list with no agents, Assign and typing @ offer one of yours, or making one (fixtures/agent_offers.json,
  the cases WxCore passes too), and ask before it's added. An agent's page says when it's connected.
  """
  use WxWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Wx.SyncHelpers

  @cases Path.expand("../../../fixtures/agent_offers.json", __DIR__) |> File.read!() |> Jason.decode!() |> Map.fetch!("cases")

  defp open(user, path), do: live(Plug.Test.init_test_session(build_conn(), %{token: Wx.Accounts.issue_token(user, "Web")}), path)

  test "the fixture's cases" do
    for %{"typed" => nil} = c <- @cases do
      offers = Wx.AgentOffers.offers(Enum.map(c["mine"], &%{id: &1, name: &1}), c["list_has_agents"], c["can_add"])
      assert Enum.map(offers, & &1.title) == c["offers"], c["name"]
    end
  end

  test "Assign: picking one asks, Cancel adds nothing, Add puts it on the list and assigns it" do
    ann = user!("ann")
    {:ok, robin} = Wx.Agents.create_identity(ann, "Robin", nil)
    list = list!(ann, "Garden")
    task = task!(ann, list, "Water the roses")
    {:ok, view, _} = open(ann, "/app/lists/#{task.list_id}?task=#{task.id}")

    view |> element("#assign-offer-#{robin.id}", "Add Robin…") |> render_click()
    assert view |> element("#agent-ask") |> render() =~ "Add Robin to “Garden”? It can see and edit everything in this list."
    view |> element("#agent-ask button", "Cancel") |> render_click()
    refute has_element?(view, "#agent-ask")
    assert Wx.Agents.places(ann, robin.id).on == [] and reload(task).assignee_id == nil

    view |> element("#assign-offer-#{robin.id}") |> render_click()
    view |> element("#agent-ask button", "Add") |> render_click()
    assert [%{title: "Garden"}] = Wx.Agents.places(ann, robin.id).on
    assert reload(task).assignee_id == robin.id
    refute has_element?(view, "[id^=assign-offer-]")
    refute has_element?(view, "#agent-ask")
  end

  test "an @ in a comment: Add puts it on the list, assigns nothing, and the browser writes its name" do
    ann = user!("ann")
    {:ok, robin} = Wx.Agents.create_identity(ann, "Robin", nil)
    task = task!(ann, list!(ann, "Garden"), "Water the roses")
    {:ok, view, _} = open(ann, "/app/lists/#{task.list_id}?task=#{task.id}")
    assert view |> element("#comment-text") |> render() =~ "Add Robin…"

    view |> element("#comment-text") |> render_hook("ask_agent", %{"agent" => robin.id, "for" => "mention"})
    view |> element("#comment-bar #agent-ask button", "Add") |> render_click()
    assert_push_event(view, "mention", %{name: "Robin"})
    assert [%{title: "Garden"}] = Wx.Agents.places(ann, robin.id).on
    assert reload(task).assignee_id == nil
  end

  test "none of your own yet: making one, for this list; and nothing in the Inbox, where you only look, or with an agent there" do
    ann = user!("ann")
    ben = user!("ben")
    list = list!(ann, "Garden")
    task = task!(ann, list, "Water the roses")
    {:ok, view, _} = open(ann, "/app/lists/#{task.list_id}?task=#{task.id}")
    view |> element("#assign-offer-new", "Add an Agent…") |> render_click()
    assert_patch(view, "/app/settings/agents/new?to=list:#{list.id}")

    in_inbox = task!(ann, inbox!(ann), "Call mom")
    {:ok, view, _} = open(ann, "/app/lists/#{in_inbox.list_id}?task=#{in_inbox.id}")
    refute has_element?(view, "[id^=assign-offer-]")

    share!(ann, list, ben, "viewer")
    {:ok, view, _} = open(ben, "/app/lists/#{task.list_id}?task=#{task.id}")
    refute has_element?(view, "[id^=assign-offer-]")

    {:ok, robin} = Wx.Agents.create_identity(ann, "Robin", nil)
    {:ok, _} = Wx.Agents.add_to(ann, robin.id, %{kind: "list", id: list.id})
    {:ok, view, _} = open(ann, "/app/lists/#{task.list_id}?task=#{task.id}")
    refute has_element?(view, "[id^=assign-offer-]")
  end

  test "an agent that isn't yours, or isn't offered, can't be added by asking for it" do
    ann = user!("ann")
    {:ok, _} = Wx.Agents.create_identity(ann, "Robin", nil)
    {:ok, bens} = Wx.Agents.create_identity(user!("ben"), "Ben's", nil)
    task = task!(ann, list!(ann, "Garden"), "Water the roses")
    {:ok, view, _} = open(ann, "/app/lists/#{task.list_id}?task=#{task.id}")
    render_hook(view, "ask_agent", %{"agent" => bens.id, "for" => "assign"})
    refute has_element?(view, "#agent-ask")
    render_hook(view, "agent_ask_add", %{})
    assert reload(task).assignee_id == nil
  end

  test "an agent's page waits for it to connect, and says so the moment wx signs in" do
    ann = user!("ann")
    {:ok, robin} = Wx.Agents.create_identity(ann, "Robin", nil)
    {:ok, view, _} = open(ann, "/app/settings/agents/#{robin.id}")
    assert has_element?(view, "#agent-status-#{robin.id}", "Waiting for Robin to connect…")

    {:ok, %{code: code}} = Wx.AgentSignIn.start(%{"token" => String.duplicate("a", 43), "device" => "Ann's Mac", "agent" => robin.id})
    {:ok, _} = Wx.AgentSignIn.allow(ann, code, robin.id)
    assert eventually(fn -> has_element?(view, "#agent-status-#{robin.id}", "Connected") end)
  end

  defp eventually(check, tries \\ 100) do
    cond do
      check.() -> true
      tries == 0 -> false
      true -> Process.sleep(20) && eventually(check, tries - 1)
    end
  end
end
