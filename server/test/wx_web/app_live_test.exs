defmodule WxWeb.AppLiveTest do
  use WxWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Wx.SyncHelpers
  alias Wx.Repo

  # Live updates are coalesced for a moment before the page reloads; wait up to 2 s.
  defp eventually(check, tries \\ 40) do
    cond do
      check.() -> true
      tries == 0 -> false
      true -> Process.sleep(50) && eventually(check, tries - 1)
    end
  end

  defp sign_in(conn, user) do
    token = Wx.Accounts.issue_token(user, "Web")
    conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session(:token, token)
  end

  # A new account's first screen: its Welcome list (Wx.StartingPlace).
  defp welcome_path(email) do
    user = Repo.get_by!(Wx.User, email: email)
    "/app/lists/" <> Repo.get_by!(Wx.List, created_by_id: user.id, title: Wx.SampleList.title()).id
  end

  defp emailed_code(conn, email) do
    conn = post(conn, "/sign_in", %{"email" => email})
    html = html_response(conn, 200)
    # The dev code is shown on development servers (dev_auth is on in tests).
    [_, code] = Regex.run(~r/the code is (\d{6})/, html)
    {conn, html, code}
  end

  test "signing up with an emailed code: no name at the code step, then asked once, prefilled", %{conn: conn} do
    {conn, html, code} = emailed_code(conn, "pat.lee@example.com")
    assert html =~ "We emailed a code"
    refute html =~ ~s(name="name")
    [request] = Repo.all(Wx.SignIn.Request)
    assert request.email == "pat.lee@example.com"

    conn = post(recycle(conn), "/sign_in/verify", %{"email" => "pat.lee@example.com", "code" => code})
    assert redirected_to(conn) == "/welcome"
    html = conn |> recycle() |> get("/welcome") |> html_response(200)
    assert html =~ "What should we call you?"
    assert html =~ ~s(value="Pat Lee")
    # Skip and Continue go on to the Welcome list, not an empty Inbox.
    assert html =~ ~s(id="skip-name" class="wx-hint wx-skip" href="#{welcome_path("pat.lee@example.com")}")

    conn = post(recycle(conn), "/welcome", %{"name" => " Webby "})
    assert redirected_to(conn) == welcome_path("pat.lee@example.com")
    assert Repo.get_by!(Wx.User, email: "pat.lee@example.com").name == "Webby"
  end

  test "a machine-made address offers no name: the field starts empty, and the account keeps the address's part", %{conn: conn} do
    {conn, _, code} = emailed_code(conn, "ann.iphone.1797185586@example.com")
    conn = post(recycle(conn), "/sign_in/verify", %{"email" => "ann.iphone.1797185586@example.com", "code" => code})
    html = conn |> recycle() |> get("/welcome") |> html_response(200)
    assert html =~ ~s(name="name" value="" placeholder="Your name")
    assert Repo.get_by!(Wx.User, email: "ann.iphone.1797185586@example.com").name == "Ann.iphone.1797185586"
  end

  test "signing up and continuing with the field left blank keeps the guess", %{conn: conn} do
    {conn, _, code} = emailed_code(conn, "kim@example.com")
    conn = post(recycle(conn), "/sign_in/verify", %{"email" => "kim@example.com", "code" => code})
    assert redirected_to(conn) == "/welcome"
    conn = post(recycle(conn), "/welcome", %{"name" => ""})
    assert redirected_to(conn) == welcome_path("kim@example.com")
    assert Repo.get_by!(Wx.User, email: "kim@example.com").name == "Kim"
  end

  test "an existing account goes straight in; so does a new one named by an older form", %{conn: conn} do
    ann = user!("ann")
    {conn, _, code} = emailed_code(conn, ann.email)
    assert redirected_to(post(recycle(conn), "/sign_in/verify", %{"email" => ann.email, "code" => code})) == "/app"

    {conn, _, code} = emailed_code(build_conn(), "old.tab@example.com")
    conn = post(recycle(conn), "/sign_in/verify", %{"email" => "old.tab@example.com", "code" => code, "name" => "Webby"})
    assert redirected_to(conn) == welcome_path("old.tab@example.com")
    assert Repo.get_by!(Wx.User, email: "old.tab@example.com").name == "Webby"
  end

  test "the emailed link: a new account is asked its name, then goes where the link was going", %{conn: conn} do
    {:ok, %{link: link}} = Wx.SignIn.start("linked@example.com")
    # Opening it asks first (WxWeb.ConfirmLinksTest); the button signs in.
    assert get(conn, "/sign_in/#{link}", %{"return_to" => "/app/settings"}) |> html_response(200) =~ ~s(name="return_to")
    conn = post(conn, "/sign_in/#{link}", %{"return_to" => "/app/settings"})
    assert redirected_to(conn) == "/welcome"
    assert conn |> recycle() |> get("/welcome") |> html_response(200) =~ ~s(href="/app/settings")
    assert redirected_to(post(recycle(conn), "/welcome", %{"name" => "Lin"})) == "/app/settings"

    # Signed in already, the link of an existing account goes straight there.
    {:ok, %{link: link}} = Wx.SignIn.start("linked@example.com")
    assert redirected_to(post(build_conn(), "/sign_in/#{link}", %{"return_to" => "/app/settings"})) == "/app/settings"
  end

  test "the name step needs someone signed in", %{conn: conn} do
    assert redirected_to(get(conn, "/welcome")) == "/sign_in"
    assert redirected_to(post(build_conn(), "/welcome", %{"name" => "X"})) == "/sign_in"
  end

  test "the app needs a signed-in user", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/sign_in"}}} = live(conn, "/app")
  end

  test "an empty Inbox and empty smart lists say what shows up there (Wx.EmptyState); an empty list doesn't", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app")
    assert view |> element("#empty-state") |> render() =~ Wx.EmptyState.text(:inbox)
    # Grouped, the empty Inbox says the same.
    render_click(view, "group", %{"by" => "tag"})
    assert view |> element("#empty-state") |> render() =~ Wx.EmptyState.text(:inbox)

    for kind <- ~w(today tomorrow starred assigned agents) do
      {:ok, view, _} = live(sign_in(build_conn(), ann), "/app/smart/#{kind}")
      assert view |> element("#empty-state") |> render() =~ Phoenix.HTML.html_escape(Wx.EmptyState.text(kind)) |> Phoenix.HTML.safe_to_string()
      # Smart lists have their title, as the apps do.
      assert view |> element("#list-title") |> render() =~ Wx.Web.smart_title(kind)
    end

    view |> form("#add-form", %{"title" => "call mom"}) |> render_submit()
    refute has_element?(view, "#empty-state")
    {:ok, view, _} = live(sign_in(build_conn(), ann), "/app")
    refute has_element?(view, "#empty-state")
  end

  test "with a tag pill on, a new to-do gets the tag and stays in view; a link doesn't", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app")
    view |> form("#add-form", %{"title" => "Fix the fence #home"}) |> render_submit()
    view |> form("#add-form", %{"title" => "Buy milk #shop"}) |> render_submit()
    render_click(view, "filter", %{"id" => "tag:home"})
    view |> form("#add-form", %{"title" => "Paint the door"}) |> render_submit()
    view |> form("#add-form", %{"title" => "Sweep #Home"}) |> render_submit()
    view |> form("#add-form", %{"title" => "https://example.com/hinge"}) |> render_submit()
    titles = Wx.Repo.all(Wx.Task) |> Enum.map(& &1.title) |> Enum.sort()
    assert "Paint the door #home" in titles and "Sweep #Home" in titles and "example.com" in titles, inspect(titles)
    assert render(view) =~ "Paint the door"
  end

  test "in a smart list, an address makes a link that shows there; /todo keeps it a to-do", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app/smart/today")
    view |> form("#add-form", %{"title" => "https://example.com/tile"}) |> render_submit()
    view |> form("#add-form", %{"title" => "/todo https://example.com/grout"}) |> render_submit()
    {:ok, view, _} = live(sign_in(build_conn(), ann), "/app/smart/today")
    assert render(view) =~ "example.com"
    tasks = Wx.Repo.all(Wx.Task) |> Map.new(&{&1.title, &1})
    today = Date.to_iso8601(Date.utc_today())
    assert %{kind: "link", url: "https://example.com/tile"} = link = tasks["example.com"]
    assert %{kind: "todo"} = todo = tasks["https://example.com/grout"]
    assert to_string(link.due_date) == today and to_string(todo.due_date) == today
  end

  test "the sidebar says Lists over your lists, as the apps do; with none, it doesn't", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app")
    refute has_element?(view, "#lists-heading")
    view |> form("#new-list-form", %{"title" => "Groceries"}) |> render_submit()
    {:ok, view, _} = live(sign_in(build_conn(), ann), "/app")
    assert view |> element("#lists-heading") |> render() =~ "Lists"
  end

  test "quick add, complete, star, and smart lists", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, html} = live(sign_in(conn, ann), "/app")
    assert html =~ "Inbox"

    # A date typed is taken when it's added (as Reminders does): its chip shows it set, and its words leave the title.
    view |> form("#add-form", %{"title" => "call mom tomorrow at 5pm #family *"}) |> render_change()
    assert view |> element("#add-suggestion.wx-add-on") |> render() =~ "Tomorrow at 5 PM"
    view |> form("#add-form", %{"title" => "call mom tomorrow at 5pm #family *"}) |> render_submit()
    refute has_element?(view, "#add-suggestion")
    task = Repo.get_by!(Wx.Task, title: "call mom #family")
    assert task.starred
    assert task.due_date == Date.add(Date.utc_today(), 1)
    assert Repo.get_by(Wx.Reminder, task_id: task.id)

    render_click(view, "toggle_complete", %{"id" => task.id})
    id = task.id
    assert_push_event(view, "action-motion", %{id: ^id, action: "complete"})
    assert Repo.get!(Wx.Task, task.id).completed

    {:ok, _view, starred} = live(sign_in(build_conn(), ann), "/app/smart/starred")
    refute starred =~ "call mom"  # completed to-dos leave smart lists
  end

  test "a date tapped off stays in the title (no due date); the menu takes it back", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app")
    view |> form("#add-form", %{"title" => "buy milk tomorrow"}) |> render_change()
    view |> element("#add-suggestion") |> render_click()
    refute has_element?(view, "#add-suggestion")
    # Typing on doesn't bring it back.
    view |> form("#add-form", %{"title" => "buy milk tomorrow"}) |> render_change()
    refute has_element?(view, "#add-suggestion")
    view |> form("#add-form", %{"title" => "buy milk tomorrow"}) |> render_submit()
    assert %{due_date: nil} = Repo.get_by!(Wx.Task, title: "buy milk tomorrow")

    view |> form("#add-form", %{"title" => "walk dog tomorrow"}) |> render_change()
    view |> element("#add-suggestion") |> render_click()
    assert view |> element("#add-date-0") |> render() =~ "Tomorrow"
    view |> element("#add-date-0") |> render_click()
    assert_push_event(view, "add_text", %{text: "walk dog"})
    assert view |> element("#add-accepted") |> render() =~ "Tomorrow"
    view |> form("#add-form", %{"title" => "walk dog"}) |> render_submit()
    assert Repo.get_by!(Wx.Task, title: "walk dog").due_date == Date.add(Date.utc_today(), 1)

    # Smart dates off: nothing is offered.
    {:ok, _} = Wx.Api.Router.call("POST", "settings", %{"id" => Wx.UUIDv7.generate(), "key" => "smart_dates", "value" => "false"}, ann)
    view |> form("#add-form", %{"title" => "call tomorrow"}) |> render_change()
    refute has_element?(view, "#add-suggestion")
  end

  test "only what applies is a chip; the … menu has Today, Tomorrow, Star and Assign, each set until added", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app")
    refute has_element?(view, "#add-more")
    view |> form("#add-form", %{"title" => "buy milk"}) |> render_change()
    # Nothing applies yet: no chips, every choice in the … menu.
    refute has_element?(view, "#add-suggestion") or has_element?(view, "#add-starred") or has_element?(view, "#add-accepted")
    assert view |> element("#add-more #add-date-0") |> render() =~ "Today"
    assert view |> element("#add-more #add-date-1") |> render() =~ "Tomorrow"
    assert has_element?(view, "#add-more #add-assign")
    view |> element("#add-date-0") |> render_click()
    refute has_element?(view, "#add-date-0")
    assert view |> element("#add-accepted") |> render() =~ "Today"
    assert view |> element("#add-date-remove") |> render() =~ "Remove Date (Today)"
    view |> element("#add-star") |> render_click()
    assert has_element?(view, "#add-starred")
    assert view |> element("#add-star") |> render() =~ "Unstar"
    view |> form("#add-assign", %{"assignee" => ann.id}) |> render_change()
    # Chosen, who it's for is a chip (out of the menu).
    assert has_element?(view, ".wx-add-dates > #add-assign.wx-add-on")
    view |> form("#add-form", %{"title" => "buy milk"}) |> render_submit()
    task = Repo.get_by!(Wx.Task, title: "buy milk")
    assert {task.due_date, task.starred, task.assignee_id} == {Date.utc_today(), true, ann.id}
    refute has_element?(view, "#add-starred") or has_element?(view, "#add-more")

    # A date typed: a set chip, and the menu offers to take it off (no Today or Tomorrow).
    view |> form("#add-form", %{"title" => "call tomorrow"}) |> render_change()
    assert has_element?(view, "#add-suggestion.wx-add-on")
    assert view |> element("#add-date-remove") |> render() =~ "Remove Date (Tomorrow)"
    refute has_element?(view, "#add-date-0")

    # Dropped, Today and Tomorrow are offered again; Star chosen twice is off.
    view |> form("#add-form", %{"title" => "walk dog"}) |> render_change()
    view |> element("#add-date-1") |> render_click()
    view |> element("#add-accepted button") |> render_click()
    assert has_element?(view, "#add-date-1")
    view |> element("#add-star") |> render_click()
    view |> element("#add-starred") |> render_click()
    refute has_element?(view, "#add-starred")
    view |> form("#add-form", %{"title" => "walk dog"}) |> render_submit()
    assert %{due_date: nil, starred: false, assignee_id: nil} = Repo.get_by!(Wx.Task, title: "walk dog")
  end

  test "a new to-do goes after the starred ones the list begins with (a starred one goes first)", %{conn: conn} do
    ann = user!("ann")
    {:ok, view, _} = live(sign_in(conn, ann), "/app")
    for title <- ["Older", "Star *", "Plain", "Shiny *"], do: view |> form("#add-form", %{"title" => title}) |> render_submit()
    list_id = Repo.get_by!(Wx.Task, title: "Older").list_id
    order = fn -> Wx.Web.tasks_in_list(ann, list_id) |> Enum.reject(& &1.completed) |> Enum.map(& &1.title) end
    assert order.() == ["Shiny", "Star", "Plain", "Older"]
  end

  test "an agent assigned is a hexagon with eyes in the row: its colour, whose it is and its status", %{conn: conn} do
    ann = user!("ann")
    list = list!(ann, "Trip")
    {:ok, %{agent: claude}} = Wx.Agents.create(ann, "Claude")
    {:ok, _} = Wx.Agents.update(ann, claude.id, %{"agent_color" => "teal"})
    {:ok, _} = Wx.Api.Router.call("POST", "list_memberships", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "agent_id" => claude.id, "role" => "editor"}, ann)
    task = task!(ann, list, "Plan the route")
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{task.id}", %{"revision" => Repo.get!(Wx.Task, task.id).revision, "assignee_id" => claude.id}, ann)

    {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}")
    face = view |> element("#agent-#{task.id}") |> render()
    assert face =~ ~s(phx-hook="AgentAvatar")
    assert face =~ ~s(data-status="queued")
    # Its agent and to-do: the hook's phase, so faces side by side move out of step.
    assert face =~ ~s(data-agent="#{claude.id}") and face =~ ~s(data-task="#{task.id}")
    assert face =~ ~s(aria-label="Waiting for #{ann.name}&#39;s Claude")
    # Waiting: nothing to move till.
    refute face =~ "data-live-until"
    assert face =~ Wx.AgentColors.hexagon()
    assert face =~ "var(--agent-teal)"
    # Two eyes, still until the hook moves them: the open strokes.
    assert length(Regex.scan(~r/class="wx-agent-eye"/, face)) == 2
    assert face =~ ~s(x="6.400" y="7.650" width="1.900" height="3.800" rx="0.950")
    # The old status glyph is gone.
    refute render(view) =~ "◷"

    # Handed back to a person: their round avatar, no hook.
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{task.id}", %{"revision" => Repo.get!(Wx.Task, task.id).revision, "assignee_id" => ann.id}, ann)
    {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}")
    refute has_element?(view, "#agent-#{task.id}")
    assert has_element?(view, ".wx-row-assignee .wx-initials")
  end

  test "activity: no agents at work section (the smart list shows them); an agent's comment is past activity, its eyes still", %{conn: conn} do
    ann = user!("ann")
    list = list!(ann, "Trip")
    {:ok, %{agent: claude}} = Wx.Agents.create(ann, "Claude")
    {:ok, _} = Wx.Api.Router.call("POST", "list_memberships", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "agent_id" => claude.id, "role" => "editor"}, ann)
    task = task!(ann, list, "Plan the route")
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{task.id}", %{"revision" => Repo.get!(Wx.Task, task.id).revision, "assignee_id" => claude.id}, ann)
    {:ok, _} = Wx.Api.Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "text" => "On it"}, Repo.get!(Wx.User, claude.id))
    {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}")
    render_click(view, "open_activity", %{})
    refute has_element?(view, "#act-agent-#{claude.id}")
    refute render(view) =~ "working on Plan the route"
    assert has_element?(view, ".wx-act-event .wx-agent-avatar")
    refute has_element?(view, ".wx-act-event .wx-agent-avatar[data-status]")
  end

  test "an agent's name says whose it is, dimmer, wherever it's shown (Wx.MemberName)", %{conn: conn} do
    ann = user!("ann")
    list = list!(ann, "Trip")
    {:ok, %{agent: claude}} = Wx.Agents.create(ann, "Claude for Wx")
    {:ok, _} = Wx.Api.Router.call("POST", "list_memberships", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "agent_id" => claude.id, "role" => "editor"}, ann)
    task = task!(ann, list, "Plan the route")
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{task.id}", %{"revision" => Repo.get!(Wx.Task, task.id).revision, "assignee_id" => claude.id}, ann)
    {:ok, _} = Wx.Api.Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "text" => "On it"}, Repo.get!(Wx.User, claude.id))
    owner = ann.name |> String.split() |> hd()
    drawn = ~s(Claude for Wx<span class="wx-owner" aria-hidden="true"> #{owner}</span>)
    spoken = ~s(<span class="wx-sr">, #{owner}&#39;s agent</span>)

    {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}?task=#{task.id}")
    # The Who chip, the Assign rows, the comment's author line and the newest comment's bubble.
    for selector <- ["#who-chip summary", ".wx-assign-row.wx-on", ".wx-comment-meta", ".wx-latest-who"] do
      html = view |> element(selector) |> render()
      assert html =~ drawn and html =~ spoken, "#{selector}: #{html}"
    end
    # @-mentions: the name offered is the name (what's written), whose it is drawn after it.
    field = view |> element("#comment-text") |> render()
    assert field =~ ~s(data-mentions="[&quot;Claude for Wx&quot;]")
    assert field =~ ~s(&quot;Claude for Wx&quot;:{&quot;owner&quot;:&quot;#{owner}&quot;,&quot;spoken&quot;:&quot;Claude for Wx, #{owner}&#39;s agent&quot;})

    # Activity: the feed.
    render_click(view, "open_activity", %{})
    assert view |> element(".wx-act-event:first-of-type .wx-act-who") |> render() =~ drawn

    # Grouped by agent: its heading.
    render_click(view, "group", %{"by" => "agent"})
    assert view |> element("h2.wx-group", "Claude for Wx") |> render() =~ drawn
  end

  test "group by date added: the menu offers it, and to-dos go under when they were made", %{conn: conn} do
    ann = user!("ann")
    list = list!(ann, "Trip")
    task!(ann, list, "Pack")
    old = task!(ann, list, "Book flights")
    Wx.Repo.update!(Ecto.Changeset.change(old, created_at: DateTime.add(DateTime.utc_now(), -400, :day)))
    {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}")
    assert view |> element("#list-group option", "Date added") |> has_element?()
    render_click(view, "group", %{"by" => "added"})
    assert view |> element(~s(#list-group option[value="added"][selected])) |> has_element?()
    assert view |> element("h2.wx-group", "Today") |> has_element?()
    assert view |> element("h2.wx-group", "#{Date.add(Date.utc_today(), -400).year}") |> has_element?()
  end

  test "detail: no row of #tags under the title (tags live in its text)", %{conn: conn} do
    ann = user!("ann")
    list = list!(ann, "Trip")
    task = task!(ann, list, "Pack socks #travel")
    {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}?task=#{task.id}")
    assert render(view) =~ "Pack socks #travel"
    refute has_element?(view, ".wx-tags")
  end

  test "detail: comments and due dates; changes from another device show up live", %{conn: conn} do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Trip")
    share!(ann, list, bob)
    task = task!(ann, list, "Pack")

    {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}?task=#{task.id}")
    view |> form("#comment-form", %{"text" => "Don't forget socks"}) |> render_submit()
    assert render(view) =~ "Don&#39;t forget socks"

    render_change(view, "set_due", %{"due" => "2026-12-24"})
    assert Repo.get!(Wx.Task, task.id).due_date == ~D[2026-12-24]

    # Bob, from his phone, adds a to-do through the API: Ann's page updates.
    {:ok, _} = Wx.Api.Router.call("POST", "tasks", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "title" => "Sunscreen"}, bob)
    assert eventually(fn -> render(view) =~ "Sunscreen" end)
  end

  # The page's queries: a load is about 50, so none means it didn't load again.
  defp page_queries(view, fun) do
    me = self()
    id = make_ref()
    pid = view.pid
    :telemetry.attach(id, [:wx, :repo, :query], fn _, _, _, _ -> if self() == pid, do: send(me, {:page_query, id}) end, nil)

    try do
      fun.()
      Process.sleep(300)
      render(view)
      Stream.repeatedly(fn -> receive do {:page_query, ^id} -> 1 after 0 -> nil end end) |> Enum.take_while(& &1) |> length()
    after
      :telemetry.detach(id)
    end
  end

  test "my change on the page loads it once; the same change from another device reloads it", %{conn: conn} do
    ann = user!("ann")
    list = list!(ann, "Trip")
    [pack, socks] = for t <- ~w(Pack Socks), do: task!(ann, list, t)
    {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}")

    # The click writes and loads; its own news of the change, arriving after, is already shown.
    loaded_once = page_queries(view, fn -> render_click(view, "toggle_complete", %{"id" => pack.id}) end)
    assert Repo.get!(Wx.Task, pack.id).completed

    # The same kind of change from Ann's phone: a load, and it shows.
    socks = Repo.get!(Wx.Task, socks.id)
    from_phone = fn -> {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{socks.id}", %{"revision" => socks.revision, "completed" => true}, ann) end
    reloaded = page_queries(view, from_phone)
    # The click is its write and one load: less than two loads.
    assert reloaded > 10 and loaded_once >= reloaded and loaded_once < 2 * reloaded
    refute render(view) =~ ~s(id="t-#{socks.id}")
  end

  test "starring moves a to-do to the top; unstarring puts it after the starred ones", %{conn: conn} do
    ann = user!("ann")
    list = list!(ann, "Trip")
    [a, b, c] = for t <- ~w(Alpha Bravo Charlie), do: task!(ann, list, t)
    {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}")

    order = fn ->
      Repo.all_by(Wx.Task, list_id: list.id) |> Enum.sort_by(&{&1.position, &1.id}) |> Enum.map(& &1.title)
    end

    assert order.() == ~w(Alpha Bravo Charlie)
    render_click(view, "toggle_star", %{"id" => c.id})
    assert order.() == ~w(Charlie Alpha Bravo)
    assert has_element?(view, ~s(#t-#{c.id} .wx-star[aria-pressed=true] svg[viewBox="0 0 24 39"] .wx-ribbon-star))
    render_click(view, "toggle_star", %{"id" => b.id})
    assert order.() == ~w(Bravo Charlie Alpha)
    # Unstarring Bravo: just after Charlie, the starred one left at the top.
    render_click(view, "toggle_star", %{"id" => b.id})
    assert order.() == ~w(Charlie Bravo Alpha)
    _ = a
  end

  describe "a row's right-click menu" do
    defp menu_titles(view) do
      html = view |> element(".wx-row-menu") |> render()
      for [_, title] <- Regex.scan(~r{<button[^>]*>([^<]*)</button>}, html), do: String.trim(title)
    end

    test "offers the Mac's items for the row, and each acts on that row", %{conn: conn} do
      ann = user!("ann")
      list = list!(ann, "Trip")
      socks = task!(ann, list, "Pack socks")
      {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}")
      refute has_element?(view, ".wx-row-menu")

      render_hook(view, "row_menu", %{"id" => socks.id, "x" => 120, "y" => 80})
      assert menu_titles(view) == ["Complete", "Star", "Turn Into Page", "Due Today", "Due Tomorrow", "Copy Link", "Delete"]
      assert has_element?(view, ~s(.wx-row-menu[style="left: 120px; top: 80px"]))
      assert has_element?(view, ~s(.wx-row-menu button[data-copy$="/app/tasks/#{socks.id}"]))
      # The row isn't opened: a right-click isn't a click.
      refute has_element?(view, "#copy-task-link")

      view |> element(".wx-row-menu button", "Star") |> render_click()
      assert Repo.get!(Wx.Task, socks.id).starred
      refute has_element?(view, ".wx-row-menu")

      render_hook(view, "row_menu", %{"id" => socks.id, "x" => 0, "y" => 0})
      assert "Unstar" in menu_titles(view)
      view |> element(".wx-row-menu button", "Due Tomorrow") |> render_click()
      task = Repo.get!(Wx.Task, socks.id)
      assert task.due_date != nil

      render_hook(view, "row_menu", %{"id" => socks.id, "x" => 0, "y" => 0})
      assert "Remove Due Date" in menu_titles(view)
      view |> element(".wx-row-menu button", "Remove Due Date") |> render_click()
      assert Repo.get!(Wx.Task, socks.id).due_date == nil

      render_hook(view, "row_menu", %{"id" => socks.id, "x" => 0, "y" => 0})
      view |> element(".wx-row-menu button", "Complete") |> render_click()
      assert Repo.get!(Wx.Task, socks.id).completed

      render_hook(view, "row_menu", %{"id" => socks.id, "x" => 0, "y" => 0})
      view |> element(".wx-row-menu button", "Delete") |> render_click()
      assert Repo.get!(Wx.Task, socks.id).deleted_at
    end

    test "a page's menu turns it into a to-do and has no Complete; Escape closes it", %{conn: conn} do
      ann = user!("ann")
      list = list!(ann, "Trip")
      ideas = task!(ann, list, "Ideas", %{"kind" => "page"})
      {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}")

      render_hook(view, "row_menu", %{"id" => ideas.id, "x" => 10, "y" => 10})
      assert menu_titles(view) == ["Turn Into To-Do", "Star", "Due Today", "Due Tomorrow", "Copy Link", "Delete"]
      view |> element(".wx-row-menu") |> render_keydown(%{"key" => "Escape"})
      refute has_element?(view, ".wx-row-menu")

      render_hook(view, "row_menu", %{"id" => ideas.id, "x" => 10, "y" => 10})
      view |> element(".wx-row-menu button", "Turn Into To-Do") |> render_click()
      assert Repo.get!(Wx.Task, ideas.id).kind == "todo"
    end

    test "a row that isn't on the page opens no menu", %{conn: conn} do
      ann = user!("ann")
      list = list!(ann, "Trip")
      {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}")
      render_hook(view, "row_menu", %{"id" => Wx.UUIDv7.generate(), "x" => 10, "y" => 10})
      refute has_element?(view, ".wx-row-menu")
    end
  end

  test "sharing a list and accepting an invitation", %{conn: conn} do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Groceries")
    milk = task!(ann, list, "Oat milk")

    {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}")
    render_click(view, "open_sharing", %{})
    render_click(view, "open_invite", %{"kind" => "list"})
    render_submit(view, "invite_people", %{"emails" => bob.email, "role" => "editor"})
    membership = Repo.get_by!(Wx.ListMembership, list_id: list.id, user_id: bob.id)
    assert membership.status == "pending"

    # The invitation is a list in Bob's sidebar, with a dot, below his Inbox.
    {:ok, bob_view, html} = live(sign_in(build_conn(), bob), "/app")
    assert html =~ ~s(id="nav-#{list.id}") and html =~ "wx-new-dot"
    refute html =~ "invited you to"

    # Opening it shows who invited him, with Accept and Decline where the to-dos go (no add field).
    html = render_patch(bob_view, "/app/lists/#{list.id}")
    assert html =~ "invited you to this list" and html =~ "Groceries"
    refute html =~ ~s(id="add-form")
    # The server lets him read the list now, but the page shows only the invitation: no to-dos,
    # not even opened directly, and not in his smart lists.
    refute html =~ "Oat milk"
    refute render_patch(bob_view, "/app/lists/#{list.id}?task=#{milk.id}") =~ "Oat milk"
    refute render_patch(bob_view, "/app/smart/all") =~ "Oat milk"

    render_click(bob_view, "accept", %{"kind" => "list", "id" => membership.id})
    assert Repo.get!(Wx.ListMembership, membership.id).status == "accepted"
    html = render_patch(bob_view, "/app/lists/#{list.id}")
    assert html =~ "Groceries" and html =~ ~s(id="add-form") and html =~ "Oat milk"
    refute html =~ "invited you to this list" or html =~ "wx-new-dot"
  end

  test "sharing panel: admins invite and change non-owners' roles; editors only see who's in it", %{conn: conn} do
    ann = user!("ann")
    ada = user!("ada")
    ed = user!("ed")
    list = list!(ann, "Groceries")
    share!(ann, list, ada, "admin")
    share!(ann, list, ed, "editor")
    ed_m = membership!(ed, list)

    {:ok, view, _} = live(sign_in(conn, ada), "/app/lists/#{list.id}")
    html = render_click(view, "open_sharing", %{})
    assert html =~ ~s(id="invite-people-list") and html =~ "Can edit and invite"
    # A ⋯ menu for everyone but her (Report or block…); roles only in Ed's, not the owner's; and nobody can be made owner.
    assert [_, _] = Regex.scan(~r/aria-label="Options for/, html)
    assert html =~ ~s(phx-value-membership="#{ed_m.id}") and html =~ "Owner"
    assert Regex.scan(~r/phx-value-membership="([^"]+)"/, html, capture: :all_but_first) |> List.flatten() |> Enum.uniq() == [ed_m.id]
    refute html =~ ~s(phx-value-role="owner")

    render_click(view, "set_role", %{"membership" => ed_m.id, "role" => "admin"})
    assert Repo.get!(Wx.ListMembership, ed_m.id).role == "admin"
    render_click(view, "open_invite", %{"kind" => "list"})
    render_submit(view, "invite_people", %{"emails" => user!("cy").email, "role" => "admin"})
    assert [%{role: "admin", status: "pending"}] = Repo.all(from m in Wx.ListMembership, where: m.list_id == ^list.id and m.invited_by_id == ^ada.id)

    viewer = user!("vi")
    share!(ann, list, viewer, "viewer")
    {:ok, view, _} = live(sign_in(build_conn(), viewer), "/app/lists/#{list.id}")
    html = render_click(view, "open_sharing", %{})
    # Only Report or block… in the others' ⋯ menus: no roles to change, nobody to remove.
    refute html =~ ~s(id="invite-people-list") or html =~ ~s(phx-value-membership=) or html =~ "Remove "
    assert html =~ "Can edit and invite" and html =~ "Only ann, ada and 1 other can invite people."
  end

  test "declining an invitation removes the list and goes to the Inbox", %{conn: conn} do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Groceries")
    {:ok, view, _} = live(sign_in(conn, ann), "/app/lists/#{list.id}")
    render_click(view, "open_sharing", %{})
    render_click(view, "open_invite", %{"kind" => "list"})
    render_submit(view, "invite_people", %{"emails" => bob.email, "role" => "editor"})
    membership = Repo.get_by!(Wx.ListMembership, list_id: list.id, user_id: bob.id)

    {:ok, bob_view, _} = live(sign_in(build_conn(), bob), "/app/lists/#{list.id}")
    render_click(bob_view, "decline", %{"kind" => "list", "id" => membership.id})
    assert_patch(bob_view, "/app")
    refute render(bob_view) =~ "Groceries"
  end

  test "a row's checkbox and star say which to-do they're for", %{conn: conn} do
    ann = user!("ann")
    task!(ann, inbox!(ann), "Milk")
    task!(ann, inbox!(ann), "Bread", %{"starred" => true})
    {:ok, view, _} = live(sign_in(conn, ann), "/app")
    for title <- ["Milk", "Bread"], do: assert(has_element?(view, "input[type=checkbox][aria-label='#{title}']"))
    assert has_element?(view, "button[aria-label='Star Milk'][aria-pressed=false]")
    assert has_element?(view, "button[aria-label='Star Bread'][aria-pressed=true]")
  end
end
