defmodule WxWeb.SettingsAgentsTest do
  @moduledoc """
  Settings ▸ Agents on the web: "Apps acting as you" with Connect App and "Agents" with
  Add Agent in a list, each with a page of its own. No alerts or modals: what's shown once (a token,
  a secret link) stays until you leave; confirmations are buttons in place; errors are words
  under the control.
  """
  use WxWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Wx.SyncHelpers

  defp sign_in(conn, user) do
    conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session(:token, Wx.Accounts.issue_token(user, "Web"))
  end

  defp detail(view), do: view |> element("#agents-detail") |> render()

  defp grant!(owner, actor, name, scopes) do
    %Wx.MCP.Grant{
      id: Wx.UUIDv7.generate(), owner_id: owner.id, actor_id: actor.id, client_id: "https://claude.ai", client_name: name,
      scopes: scopes, resource: Wx.MCP.OAuth.resource(), redirect_uri: "https://claude.ai/cb", challenge: "x",
      pending: %{}, created_at: DateTime.utc_now(), access_until: DateTime.add(DateTime.utc_now(), 3600)
    }
    |> Wx.Repo.insert!()
  end

  test "nothing yet: each group has what adds to it", %{conn: conn} do
    {:ok, view, _} = live(sign_in(conn, user!("ann")), "/app/settings/agents")
    assert has_element?(view, "h3", "Apps acting as you") and render(view) =~ "They act as you, with access to your whole account."
    assert render(view) =~ "Agents work on to-dos you assign to them."
    view |> element("#nav-add", "Add Agent") |> render_click()
    assert has_element?(view, "#add-agent")
    {:ok, view, _} = live(sign_in(build_conn(), user!("bob")), "/app/settings/agents")
    view |> element("#nav-connect", "Connect App") |> render_click()
    assert_patch(view, "/app/settings/agents/connect")
  end

  test "Connect App: the address to copy, and the chosen app's steps and page", %{conn: conn} do
    {:ok, view, _} = live(sign_in(conn, user!("ann")), "/app/settings/agents/connect")
    assert has_element?(view, "#connecting input[value=claude][checked]")

    for app <- WxWeb.ConnectApp.apps() do
      view |> element("#connecting") |> render_change(%{"app" => app.id})
      assert has_element?(view, "#connecting input[value=#{app.id}][checked]")
      assert has_element?(view, "#mcp-url[value='#{Wx.MCP.OAuth.resource()}']")
      html = detail(view)
      for {title, text} <- app.steps, do: assert(html =~ title and html =~ (text || ""))

      case app.open do
        {title, url} -> assert has_element?(view, "#open-app[href='#{url}']", title)
        nil -> refute has_element?(view, "#open-app")
      end
    end
  end

  test "an agent's page says the same as in the apps (fixtures/agent-page.json)" do
    import WxWeb.AgentsPane, only: [words_for: 1, words_for: 2, words_for: 3]
    w = "../fixtures/agent-page.json" |> File.read!() |> Jason.decode!()
    {list, folder} = {%{kind: "list", title: "Trip"}, %{kind: "folder", title: "Work"}}

    assert w == %{
             "title" => words_for(:title, "Claude"), "note" => words_for(:note), "next" => words_for(:next), "copy" => words_for(:copy),
             "waiting" => words_for(:waiting, "Claude"), "connected" => words_for(:connected),
             "places" => words_for(:places), "places_note" => words_for(:places_note), "nowhere" => words_for(:nowhere),
             "add_place" => words_for(:add_place), "nothing_to_add" => words_for(:nothing_to_add),
             "add_to_list" => words_for(:add, "Claude", list), "add_to_folder" => words_for(:add, "Claude", folder),
             "take_off" => words_for(:take_off, "Claude", list)
           }
  end

  test "Add Agent: a name, then its page with the setup prompt first", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app/settings/agents/new")
    view |> form("#add-agent-form", %{"name" => "Garden"}) |> render_submit()
    [agent] = Wx.Agents.list(ann)
    assert agent.name == "Garden"
    assert_patch(view, "/app/settings/agents/#{agent.id}")
    assert has_element?(view, "#agent-copy-#{agent.id}", "Copy Setup Prompt")
    prompt = view |> element("#agent-watch-prompt-#{agent.id}") |> render()
    assert prompt =~ "--agent #{agent.id} --server http://www.example.com`" and not (prompt =~ "--token")
    assert has_element?(view, "#nav-agents.wx-on")
    # It's on nothing yet, and there's nothing to add it to.
    assert has_element?(view, "#agent-nowhere-#{agent.id}") and has_element?(view, "#agent-add-place-#{agent.id} select[disabled]")
  end

  test "both groups list what's there; a connected app can go read only, or be disconnected", %{conn: conn} do
    ann = user!("ann")
    {:ok, helper} = Wx.Agents.create_identity(ann, "Helper", nil)
    me = grant!(ann, ann, "Claude", ~w(wx:read wx:write wx:share offline_access))
    for_helper = grant!(ann, helper, "ChatGPT", ~w(wx:read wx:write))
    {:ok, view, _} = live(sign_in(conn, ann), "/app/settings/agents")

    assert has_element?(view, "#nav-app-#{me.id}", "Read and write") and has_element?(view, "#nav-agent-#{helper.id}", "Helper")
    # What's signed in as the agent is on its page, not under Apps acting as you.
    refute has_element?(view, "#nav-app-#{for_helper.id}")
    view |> element("#nav-agent-#{helper.id}") |> render_click()
    assert has_element?(view, "#agent-connection-#{for_helper.id}", "ChatGPT")

    {:ok, view, _} = live(sign_in(build_conn(), ann), "/app/settings/agents/apps/#{me.id}")
    # Its logo where we have it, else a cube.
    for {name, logo} <- [{"Claude on my laptop", :claude}, {"ChatGPT", :chatgpt}, {"Zed", nil}], do: assert WxWeb.AppLogo.of(name) == logo
    assert has_element?(view, "#app-#{me.id} .wx-app-icon")
    assert has_element?(view, "#app-#{me.id}") and detail(view) =~ "Choose Read only to prevent changes." and detail(view) =~ "Connected app · Added"
    view |> form("#app-write-#{me.id}", %{"write" => "no"}) |> render_change()
    assert Wx.Repo.get!(Wx.MCP.Grant, me.id).scopes |> Enum.member?("wx:write") == false
    assert has_element?(view, "#app-write-#{me.id} option[value=yes][disabled]") and detail(view) =~ "connect it again from the app"

    view |> element("#disconnect-#{me.id}") |> render_click()
    assert Wx.Repo.get(Wx.MCP.Grant, me.id)
    view |> element("#confirm-disconnect-#{me.id} button", "Disconnect App") |> render_click()
    assert Wx.Repo.get(Wx.MCP.Grant, me.id) == nil
    assert_patch(view, "/app/settings/agents")
  end

  test "an agent: rename, whose work, its lists and folders added and taken off, a token, revoke, delete", %{conn: conn} do
    ann = user!("ann")
    conn = sign_in(conn, ann)
    folder = Wx.UUIDv7.generate()
    {:ok, _} = Wx.Web.api(ann, "POST", "shared_folders", %{"id" => folder, "membership_id" => Wx.UUIDv7.generate(), "title" => "Work"})
    {:ok, agent} = Wx.Agents.create_identity(ann, "Claude", nil)
    {:ok, view, _} = live(conn, "/app/settings/agents/#{agent.id}")
    # The list of agents, open in another window.
    {:ok, list, _} = live(conn, "/app/settings/agents")
    assert has_element?(list, "#nav-agent-#{agent.id}", "Not used yet")
    # Its setup prompt is there however old it is.
    assert has_element?(view, "#agent-copy-#{agent.id}")

    # Its lists and folders: one picked asks in place, then it's on it; its × asks too, then it's off.
    trip = Wx.Web.new_id()
    {:ok, _} = Wx.Web.api(ann, "POST", "lists", %{"id" => trip, "membership_id" => Wx.Web.new_id(), "title" => "✈️ Trip"})
    send(view.pid, {:wx_change, %{}})

    for {kind, id, words} <- [{"folder", folder, "every list in this folder"}, {"list", trip, "everything in this list"}] do
      row = "#agent-place-#{agent.id}-#{id}"
      refute has_element?(view, row)
      view |> element("#agent-add-place-#{agent.id}") |> render_change(%{"agent" => agent.id, "place" => "#{kind}:#{id}"})
      assert has_element?(view, "#agent-confirm-place-#{agent.id}", words)
      # Cancel changes nothing.
      view |> element("#agent-confirm-place-#{agent.id} button", "Cancel") |> render_click()
      refute has_element?(view, row) or has_element?(view, "#agent-confirm-place-#{agent.id}")
      view |> element("#agent-add-place-#{agent.id}") |> render_change(%{"agent" => agent.id, "place" => "#{kind}:#{id}"})
      view |> element("#agent-confirm-place-#{agent.id} button", "Add") |> render_click()
      assert has_element?(view, row) and not has_element?(view, "#agent-add-place-#{agent.id} option[value='#{kind}:#{id}']")
    end

    assert Enum.map(Wx.Agents.places(ann, agent.id).on, & &1.title) == ["Work", "✈️ Trip"]

    for id <- [folder, trip] do
      view |> element("#agent-place-#{agent.id}-#{id} button") |> render_click()
      assert has_element?(view, "#agent-confirm-place-#{agent.id}", "It can't see it any more.")
      view |> element("#agent-confirm-place-#{agent.id} button", "Remove") |> render_click()
      refute has_element?(view, "#agent-place-#{agent.id}-#{id}")
    end

    assert Wx.Agents.places(ann, agent.id).on == []

    # It can't sign in? A token, shown in place under the prompt.
    view |> element("#agent-new-token-#{agent.id}") |> render_click()
    [token] = Regex.run(~r{value="([^"]+)"}, view |> element("#agent-token-value-#{agent.id}") |> render(), capture: :all_but_first)
    assert Wx.Accounts.user_for_token(token).id == agent.id
    refute detail(view) =~ "agent-new-url"

    render_submit(pane(view), "rename_agent", %{"agent" => agent.id, "name" => "Garden"})
    render_change(pane(view), "agent_pickup", %{"agent" => agent.id, "pickup_from" => "anyone"})
    for page <- [view, list], do: send(page.pid, {:wx_change, %{}})
    assert detail(view) =~ token and has_element?(list, "#nav-agent-#{agent.id}", "Garden")
    assert Wx.Repo.get!(Wx.User, agent.id).pickup_from == "anyone"

    # Its colour: six hexagons, the chosen one with eyes; choosing another syncs it (and draws it everywhere).
    chosen = Wx.Repo.get!(Wx.User, agent.id).agent_color
    assert has_element?(view, "#agent-color-#{agent.id}-#{chosen} input[checked]")
    assert has_element?(view, "#agent-color-#{agent.id}-#{chosen} .wx-agent-eye")
    view |> element("#agent-colors-#{agent.id}") |> render_change(%{"agent" => agent.id, "agent_color" => "pink"})
    assert Wx.Repo.get!(Wx.User, agent.id).agent_color == "pink"
    assert has_element?(view, "#agent-color-#{agent.id}-pink input[checked]")
    refute has_element?(view, "#agent-color-#{agent.id}-#{chosen} .wx-agent-eye")
    send(list.pid, {:wx_change, %{}})
    assert has_element?(list, "#nav-agent-#{agent.id} .wx-agent-avatar path[style*='--agent-pink']")

    # Leaving and coming back: the token is gone for good; used now, it's under Sign-in methods and can be revoked (asked in place).
    {:ok, view, _} = live(conn, "/app/settings/agents/#{agent.id}")
    refute detail(view) =~ token
    [sign_in] = Wx.Agents.sign_ins(agent)
    view |> element("#agent-sign-in-#{sign_in.id} button", "Revoke…") |> render_click()
    assert Wx.Accounts.user_for_token(token)
    view |> element("#agent-sign-in-#{sign_in.id} .wx-confirm button", "Revoke") |> render_click()
    assert Wx.Accounts.user_for_token(token) == nil

    view |> element("#agent-delete-#{agent.id}") |> render_click()
    assert Wx.Agents.list(ann) != []
    view |> element("#agent-confirm-delete-#{agent.id} button", "Delete") |> render_click()
    assert Wx.Agents.list(ann) == []
    assert has_element?(view, "#nav-add")
    refute has_element?(view, "#nav-agent-#{agent.id}")
  end

  test "allowing wx elsewhere shows on an open page", %{conn: conn} do
    ann = user!("ann")
    {:ok, agent} = Wx.Agents.create_identity(ann, "Claude", nil)
    {:ok, view, _} = live(sign_in(conn, ann), "/app/settings/agents/#{agent.id}")
    assert has_element?(view, "#agent-no-sign-ins-#{agent.id}")
    {:ok, %{code: code}} = Wx.AgentSignIn.start(%{"token" => Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false), "device" => "Ann's Mac"})
    {:ok, _} = Wx.AgentSignIn.allow(ann, code, agent.id)
    assert render(view) =~ "wx on Ann&#39;s Mac"
  end

  test "only the owner: someone else's agent or connection isn't shown or changed", %{conn: conn} do
    ann = user!("ann")
    {:ok, agent} = Wx.Agents.create_identity(ann, "Claude", nil)
    bob = user!("bob")
    {:ok, view, _} = live(sign_in(conn, bob), "/app/settings/agents/#{agent.id}")
    refute has_element?(view, "#agent-#{agent.id}")
    render_click(pane(view), "delete_agent", %{"id" => agent.id, "confirmed" => "true"})
    render_click(pane(view), "agent_token", %{"id" => agent.id})
    assert [_] = Wx.Agents.list(ann)
    refute render(view) =~ "agent-token-value"
  end

  test "errors show in words under the control that failed", %{conn: conn} do
    ann = user!("ann")
    for _ <- 1..Wx.Limits.get(:agents_per_person), do: {:ok, _} = Wx.Agents.create_identity(ann, "Helper", nil)
    {:ok, view, _} = live(sign_in(conn, ann), "/app/settings/agents/new")
    view |> form("#add-agent-form", %{"name" => "One more"}) |> render_submit()
    assert view |> element("#agent-add-error") |> render() =~ "too many agents"

    [agent | _] = Wx.Agents.list(ann)
    {:ok, view, _} = live(sign_in(build_conn(), ann), "/app/settings/agents/#{agent.id}")
    render_submit(pane(view), "rename_agent", %{"agent" => agent.id, "name" => "   "})
    assert has_element?(view, "#agent-#{agent.id} .wx-error")
  end
end
