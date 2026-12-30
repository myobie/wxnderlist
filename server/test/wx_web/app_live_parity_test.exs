defmodule WxWeb.AppLiveParityTest do
  @moduledoc "What the Mac and iPhone apps had and the web didn't: sort, copy as text, Make a To-Do, link and file actions, unread comments, notes in activity, Completed by."
  use WxWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Wx.SyncHelpers
  import Ecto.Query, only: [from: 2]
  alias Wx.Repo

  defp sign_in(conn, user) do
    conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session(:token, Wx.Accounts.issue_token(user, "Web"))
  end

  # What a copy button copies: its data-copy text.
  defp copied(view, selector) do
    [_, text] = Regex.run(~r/data-copy="([^"]*)"/, render(element(view, selector)))
    text |> String.replace("&amp;", "&") |> String.replace("&quot;", "\"") |> String.replace("&#39;", "'") |> String.replace("&lt;", "<") |> String.replace("&gt;", ">")
  end

  defp titles(view), do: Regex.scan(~r/<span class="wx-task-title">([^<]*)</, render(element(view, "#rows")), capture: :all_but_first) |> List.flatten()

  setup %{conn: conn} do
    ann = user!("ann")
    list = list!(ann, "Trip")
    # Shared order: charlie, alpha, bravo (each added at the end).
    tasks = for title <- ~w(charlie alpha bravo), do: task!(ann, list, title)
    %{conn: sign_in(conn, ann), ann: ann, list: list, tasks: tasks}
  end

  describe "sort" do
    test "the ⋯ menu's Sort changes how I see the list, and only for me", %{conn: conn, ann: ann, list: list} do
      bob = user!("bob")
      share!(ann, list, bob)
      {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
      assert titles(view) == ~w(charlie alpha bravo)
      assert has_element?(view, "#list-sort option[value=shared][selected]", "Shared order")
      assert has_element?(view, "#list-sort option[value=manual]", "My own order")

      view |> element("form[id^=list-sort]") |> render_change(%{"sort" => "alpha"})
      assert titles(view) == ~w(alpha bravo charlie)
      assert %{sort: "alpha"} = Wx.Web.list_preference(ann, list.id)
      assert has_element?(view, "#list-sort option[value=alpha][selected]")

      view |> element("form[id^=list-sort]") |> render_change(%{"sort" => "recent"})
      assert titles(view) == ~w(bravo alpha charlie)

      # By due date: the earliest first, no date last (Wx.ListSort).
      for {title, due} <- [{"alpha", ~D[2027-01-05]}, {"bravo", ~D[2027-01-02]}],
          do: Wx.Repo.get_by!(Wx.Task, title: title) |> Ecto.Changeset.change(due_date: due) |> Wx.Repo.update!()
      view |> element("form[id^=list-sort]") |> render_change(%{"sort" => "due"})
      assert titles(view) == ~w(bravo alpha charlie)
      assert has_element?(view, "#list-sort option[value=due][selected]", "Due date")

      # Bob still sees the shared order.
      {:ok, bobs, _} = live(sign_in(build_conn(), bob), "/app/lists/#{list.id}")
      assert titles(bobs) == ~w(charlie alpha bravo)
    end

    test "Today is ordered by position across lists; a drag there moves it in its own list too", %{conn: conn, ann: ann, list: _list, tasks: [c, a, _b]} do
      today = Date.utc_today() |> Date.to_iso8601()
      home = list!(ann, "Home")
      dishes = task!(ann, home, "dishes", %{"due_date" => today})
      for t <- [c, a], do: Repo.update!(Ecto.Changeset.change(Repo.get!(Wx.Task, t.id), due_date: Date.utc_today()))
      {:ok, view, _} = live(conn, "/app/smart/today")
      assert has_element?(view, "#rows[data-reorder=true]")
      by_position = [c, a, dishes] |> Enum.map(&Repo.get!(Wx.Task, &1.id)) |> Enum.sort_by(&{&1.position, &1.id}) |> Enum.map(& &1.title)
      assert titles(view) == by_position

      # dishes to the top of Today: first there, and its position is before charlie's (Trip's first).
      render_hook(view, "reorder", %{"id" => dishes.id, "before" => hd(Enum.filter([c, a, dishes], &(&1.title == hd(by_position)))).id})
      assert hd(titles(view)) == "dishes"
      # alpha before charlie: Trip's order changes too.
      render_hook(view, "reorder", %{"id" => a.id, "before" => c.id})
      assert titles(view) == ~w(dishes alpha charlie)
      assert Repo.get!(Wx.Task, a.id).position < Repo.get!(Wx.Task, c.id).position
    end

    test "dragging to another section changes the to-do so it belongs there", %{conn: conn, list: list, tasks: [c, a, _]} do
      {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
      drop = fn items, to -> render_hook(view, "drop_in_group", %{"items" => items, "to" => to}) end

      render_click(view, "group", %{"by" => "date"})
      assert has_element?(view, "section[data-section='date:none'][data-drops=true]")
      today = Date.to_iso8601(Date.utc_today())
      drop.([%{"id" => c.id, "from" => "date:none"}, %{"id" => a.id, "from" => "date:none"}], "date:today")
      assert has_element?(view, "section[data-section='date:today'] li[data-id='#{c.id}']")
      assert has_element?(view, "section[data-section='date:today'] li[data-id='#{a.id}']")
      assert abs(Date.diff(Repo.get!(Wx.Task, c.id).due_date, Date.from_iso8601!(today))) <= 1
      drop.([%{"id" => c.id, "from" => "date:today"}], "date:none")
      assert Repo.get!(Wx.Task, c.id).due_date == nil

      # Someone who isn't on the list is never assigned, whatever the page sends.
      render_click(view, "group", %{"by" => "person"})
      drop.([%{"id" => c.id, "from" => "person"}], "person:" <> user!("stranger").id)
      assert Repo.get!(Wx.Task, c.id).assignee_id == nil

      render_click(view, "group", %{"by" => "tag"})
      drop.([%{"id" => c.id, "from" => "tag"}], "tag:home")
      assert Repo.get!(Wx.Task, c.id).title == c.title <> " #home"
      assert has_element?(view, "section[data-section='tag:home'] li[data-id='#{c.id}']")

      # Starred on top; dropped there it gets a star, dropped below the star goes.
      render_click(view, "group", %{"by" => "starred"})
      drop.([%{"id" => a.id, "from" => "starred:no"}], "starred:yes")
      assert Repo.get!(Wx.Task, a.id).starred
      assert has_element?(view, "section[data-section='starred:yes'][data-drops=true]:first-of-type li[data-id='#{a.id}']")
      assert has_element?(view, "section[data-section='starred:no'] li[data-id='#{c.id}']")
      drop.([%{"id" => a.id, "from" => "starred:yes"}], "starred:no")
      refute Repo.get!(Wx.Task, a.id).starred
    end

    test "dragging within a group moves it there, in the shared order or mine; not where the order isn't by position", %{conn: conn, ann: ann, list: list, tasks: [c, a, b]} do
      {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
      within = fn id, before -> render_hook(view, "reorder_in_group", Map.merge(%{"id" => id, "section" => "date:none"}, if(before, do: %{"before" => before}, else: %{}))) end
      shared = fn -> Repo.all(from t in Wx.Task, where: t.list_id == ^list.id, order_by: [t.position, t.id], select: t.title) end

      render_click(view, "group", %{"by" => "date"})
      assert has_element?(view, "#rows[data-reorder-in-group=true]")
      # To the section's end: after its last.
      within.(c.id, nil)
      assert shared.() == ~w(alpha bravo charlie)
      within.(b.id, a.id)
      assert shared.() == ~w(bravo alpha charlie)
      assert titles(view) == ~w(bravo alpha charlie)

      # Sorted by me: my own order, and the shared one stays.
      view |> element("form[id^=list-sort]") |> render_change(%{"sort" => "manual"})
      within.(c.id, b.id)
      assert titles(view) == ~w(charlie bravo alpha)
      assert shared.() == ~w(bravo alpha charlie)
      assert %{manual_order: [_, _, _] = order} = Wx.Web.list_preference(ann, list.id)
      assert order == [c.id, b.id, a.id]

      # A–Z has no order to change: nothing moves, whatever the page sends.
      view |> element("form[id^=list-sort]") |> render_change(%{"sort" => "alpha"})
      refute has_element?(view, "#rows[data-reorder-in-group=true]")
      within.(c.id, a.id)
      assert Wx.Web.list_preference(ann, list.id).manual_order == order
      assert shared.() == ~w(bravo alpha charlie)

    end

    test "Starred and All go list by list in my sidebar's order, then each list's shared order, and a drag within a list moves it there", %{conn: conn, ann: ann, list: trip, tasks: [c, a, b]} do
      abc = list!(ann, "Abc")
      soon = task!(ann, abc, "soon", %{"due_date" => Date.to_iso8601(Date.utc_today()), "starred" => true})
      # My own order of Trip and due dates don't matter here: the apps use the shared order.
      {:ok, _} = Wx.Web.set_sort(ann, trip.id, "alpha")
      for {t, due} <- [{c, nil}, {a, ~D[2030-01-02]}, {b, ~D[2030-01-01]}], do: Repo.update!(Ecto.Changeset.change(Repo.get!(Wx.Task, t.id), starred: true, due_date: due))

      place = fn list, key -> Repo.update_all(from(m in Wx.ListMembership, where: m.list_id == ^list.id and m.user_id == ^ann.id), set: [sidebar_position: key]) end
      place.(trip, "b1")
      place.(abc, "b2")

      for kind <- ~w(starred all) do
        {:ok, view, _} = live(conn, "/app/smart/#{kind}")
        assert titles(view) == ~w(charlie alpha bravo soon)
        # Not grouped: the same order, and nothing to drag.
        render_click(view, "group", %{"by" => "none"})
        assert titles(view) == ~w(charlie alpha bravo soon)
        refute has_element?(view, "#rows[data-reorder-in-group=true]")
      end

      # None is kept, so by list is picked again.
      {:ok, view, _} = live(conn, "/app/smart/starred")
      refute has_element?(view, "#rows[data-reorder-in-group=true]")
      render_click(view, "group", %{"by" => "list"})
      assert has_element?(view, "#rows[data-reorder-in-group=true]")
      render_hook(view, "reorder_in_group", %{"id" => c.id, "section" => "list:" <> trip.id, "before" => b.id})
      assert titles(view) == ~w(alpha charlie bravo soon)
      render_hook(view, "reorder_in_group", %{"id" => a.id, "section" => "list:" <> trip.id})
      assert titles(view) == ~w(charlie bravo alpha soon)
      assert Repo.all(from t in Wx.Task, where: t.list_id == ^trip.id, order_by: [t.position, t.id], select: t.title) == ~w(charlie bravo alpha)
      assert Repo.get!(Wx.Task, soon.id).position == soon.position

      # The lists trade places in the sidebar: their to-dos do too.
      place.(abc, "b0")
      {:ok, view, _} = live(conn, "/app/smart/starred")
      assert titles(view) == ~w(soon charlie bravo alpha)
    end

    test "Completed has the 200 finished last, newest first", %{conn: conn, ann: ann, tasks: [c, a, b]} do
      at = fn s -> DateTime.add(~U[2026-01-01 00:00:00.000000Z], s) end
      for {t, s} <- [{c, 2}, {a, 3}, {b, 1}], do: Repo.update!(Ecto.Changeset.change(Repo.get!(Wx.Task, t.id), completed: true, completed_at: at.(s)))
      assert Enum.map(Wx.Web.tasks(ann, {:smart, "completed"}), & &1.title) == ~w(alpha charlie bravo)
      {:ok, view, _} = live(conn, "/app/smart/completed")
      assert titles(view) == ~w(alpha charlie bravo)
    end

    test "dragging writes the shared position, or my own order; A–Z and newest first can't be dragged", %{conn: conn, ann: ann, list: list, tasks: [c, a, b]} do
      {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
      assert has_element?(view, "#rows[data-reorder=true]")

      # Shared order: the position changes for everyone.
      render_hook(view, "reorder", %{"id" => b.id, "before" => c.id})
      assert titles(view) == ~w(bravo charlie alpha)
      refute Repo.get!(Wx.Task, b.id).position == b.position

      # A–Z: no dragging, and a stray drop changes nothing.
      view |> element("form[id^=list-sort]") |> render_change(%{"sort" => "alpha"})
      assert has_element?(view, "#rows[data-reorder=false]")
      before = Repo.get!(Wx.Task, a.id)
      render_hook(view, "reorder", %{"id" => a.id})
      assert Repo.get!(Wx.Task, a.id).position == before.position

      # My own order starts from what's shown (A–Z), and a drag moves it there only.
      view |> element("form[id^=list-sort]") |> render_change(%{"sort" => "manual"})
      assert has_element?(view, "#rows[data-reorder=true]")
      assert Wx.Web.list_preference(ann, list.id).manual_order == [a.id, b.id, c.id]
      positions = for t <- [a, b, c], into: %{}, do: {t.id, Repo.get!(Wx.Task, t.id).position}

      render_hook(view, "reorder", %{"id" => c.id, "before" => a.id})
      assert titles(view) == ~w(charlie alpha bravo)
      assert Wx.Web.list_preference(ann, list.id).manual_order == [c.id, a.id, b.id]
      assert positions == (for t <- [a, b, c], into: %{}, do: {t.id, Repo.get!(Wx.Task, t.id).position})

      # Back to the shared order: what everyone sees.
      view |> element("form[id^=list-sort]") |> render_change(%{"sort" => "shared"})
      assert titles(view) == ~w(bravo charlie alpha)
    end

    test "the Inbox has a manual order, not my own order", %{conn: conn, ann: ann} do
      {:ok, view, _} = live(conn, "/app/lists/#{inbox!(ann).id}")
      assert has_element?(view, "#list-sort option[value=shared]", "Manual order")
      refute has_element?(view, "#list-sort option[value=manual]")
    end
  end

  test "a list's ⋯ has Copy Link: this server's address for the list; smart lists have none", %{conn: conn, list: list} do
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    assert copied(view, "#copy-list-link") == "http://www.example.com/app/lists/#{list.id}"
    {:ok, view, _} = live(conn, "/app/smart/all")
    refute has_element?(view, "#copy-list-link")
  end

  test "Copy List as Text carries the list as plain text, in my sort", %{conn: conn, ann: ann, list: list, tasks: [_c, a, _b]} do
    {:ok, _} = Wx.Tasks.update(ann, a.id, %{"revision" => a.revision, "starred" => true, "due_date" => "2026-12-24"})
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    assert copied(view, "#copy-list-text") == "Trip\n☐ charlie\n☐ alpha (due 2026-12-24) ★\n☐ bravo"

    view |> element("form[id^=list-sort]") |> render_change(%{"sort" => "alpha"})
    assert copied(view, "#copy-list-text") == "Trip\n☐ alpha (due 2026-12-24) ★\n☐ bravo\n☐ charlie"
  end

  test "Make a To-Do turns a subtask into a to-do right below its parent", %{conn: conn, ann: ann, list: list, tasks: [c, _a, _b]} do
    for {title, position} <- [{"call the airline", "a0"}, {"pick seats", "a1"}],
        do: {:ok, _} = Wx.Api.Router.call("POST", "subtasks", %{"id" => Wx.UUIDv7.generate(), "task_id" => c.id, "title" => title, "position" => position}, ann)

    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{c.id}")
    [call, seats] = Repo.all(from s in Wx.Subtask, where: s.task_id == ^c.id, order_by: s.position)
    render_click(view, "toggle_subtask", %{"id" => seats.id})
    seat_id = seats.id
    assert_push_event(view, "action-motion", %{id: ^seat_id, action: "subtask"})

    view |> element("#page-sub-#{call.id} button[title='Make a To-Do']") |> render_click()
    refute has_element?(view, "#page-sub-#{call.id}")
    assert reload(call).deleted_at
    assert titles(view) == ["charlie", "call the airline", "alpha", "bravo"]

    # A ticked one becomes a completed to-do.
    view |> element("#page-sub-#{seats.id} button[title='Make a To-Do']") |> render_click()
    assert %Wx.Task{completed: true, list_id: list_id} = Repo.one!(from t in Wx.Task, where: t.title == "pick seats")
    assert list_id == list.id
  end

  test "a link can be renamed (empty goes back to its address) and its address copied", %{conn: conn, list: list, tasks: [c | _]} do
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{c.id}")
    view |> element("#add-link-#{c.id}") |> render_submit(%{"url" => "mailto:desk@example.com"})
    link = Repo.one!(from l in Wx.Link, where: l.task_id == ^c.id)
    assert has_element?(view, "#copy-link-#{link.id}", "Copy Address")
    assert copied(view, "#copy-link-#{link.id}") == "mailto:desk@example.com"

    view |> element("form[id^=rename-link-#{link.id}]") |> render_submit(%{"link_id" => link.id, "base" => "", "title" => "  Front desk "})
    assert reload(link).title == "Front desk"
    assert view |> element("#page-link-#{link.id}") |> render() =~ "Front desk"

    # Unchanged from where it started: nothing written.
    revision = reload(link).revision
    view |> element("form[id^=rename-link-#{link.id}]") |> render_submit(%{"link_id" => link.id, "base" => "Front desk", "title" => "Front desk"})
    assert reload(link).revision == revision

    view |> element("form[id^=rename-link-#{link.id}]") |> render_submit(%{"link_id" => link.id, "base" => "Front desk", "title" => ""})
    assert reload(link).title == nil
    assert view |> element("#page-link-#{link.id}") |> render() =~ "desk@example.com"
  end

  test "a link's address can be edited: read as on a page, the old page's name goes; not an address changes nothing",
       %{conn: conn, list: list, tasks: [c | _]} do
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{c.id}")
    view |> element("#add-link-#{c.id}") |> render_submit(%{"url" => "https://example.invalid/old"})
    link = Repo.one!(from l in Wx.Link, where: l.task_id == ^c.id)
    view |> element("form[id^=rename-link-#{link.id}]") |> render_submit(%{"link_id" => link.id, "base" => "", "title" => "Old hotel"})
    assert has_element?(view, "#page-link-#{link.id} button", "Edit Address…")

    view |> element("form[id^=edit-address-#{link.id}]") |> render_submit(%{"link_id" => link.id, "base" => link.url, "url" => " example.invalid/new "})
    assert %{url: "https://example.invalid/new", title: nil} = reload(link)
    assert view |> element("#page-link-#{link.id}") |> render() =~ "example.invalid/new"

    # Unchanged: nothing written. Not an address: refused, the link as it was.
    revision = reload(link).revision
    view |> element("form[id^=edit-address-#{link.id}]") |> render_submit(%{"link_id" => link.id, "base" => "https://example.invalid/new", "url" => "https://example.invalid/new"})
    view |> element("form[id^=edit-address-#{link.id}]") |> render_submit(%{"link_id" => link.id, "base" => "https://example.invalid/new", "url" => "javascript:alert(1)"})
    assert %{url: "https://example.invalid/new", revision: ^revision} = reload(link)
  end

  test "an attached file can be removed from the to-do", %{conn: conn, ann: ann, list: list, tasks: [c | _]} do
    {:ok, %{object: file}} = Wx.Api.Router.call("POST", "files", %{"id" => Wx.UUIDv7.generate(), "task_id" => c.id, "name" => "plan.pdf", "content_type" => "application/pdf", "byte_size" => 5}, ann)
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{c.id}")
    assert has_element?(view, "#page-file-#{file.id}", "plan.pdf")

    view |> element("#page-file-#{file.id} button[aria-label='Remove plan.pdf']") |> render_click()
    refute has_element?(view, "#page-file-#{file.id}")
    assert Repo.get!(Wx.Attachment, file.id).deleted_at
  end

  test "someone else's new comments make the comment count unread until you open the to-do", %{conn: conn, ann: ann, list: list, tasks: [c | _]} do
    bob = user!("bob")
    share!(ann, list, bob)
    {:ok, _} = Wx.Api.Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => c.id, "text" => "mine"}, ann)
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    assert has_element?(view, "#t-#{c.id} .wx-count[title=Comments]", "1")
    # A line icon, as the apps draw, not a colour emoji.
    assert has_element?(view, "#t-#{c.id} .wx-count[title=Comments] .icon-bubble-left-16")
    refute render(view) =~ "💬"
    refute has_element?(view, "#t-#{c.id} .wx-count.wx-unread")

    {:ok, _} = Wx.Api.Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => c.id, "text" => "from bob"}, bob)
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    assert has_element?(view, "#t-#{c.id} .wx-count.wx-unread[aria-label='2 comments, 1 new']")
    assert has_element?(view, "#t-#{c.id} .wx-unread .icon-bubble-left-fill-16")

    # Opening it reads them.
    {:ok, _opened, _} = live(conn, "/app/lists/#{list.id}?task=#{c.id}")
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    refute has_element?(view, "#t-#{c.id} .wx-count.wx-unread")
    assert has_element?(view, "#t-#{c.id} .wx-count[aria-label='2 comments']")
  end

  test "a note row someone else added (from an old app) isn't in the activity: notes are gone", %{conn: conn, ann: ann, list: list, tasks: [c | _]} do
    bob = user!("bob")
    share!(ann, list, bob)
    # Bob joining is activity of its own: read it first, so only the note could make the bell unread.
    {:ok, joined, _} = live(conn, "/app/lists/#{list.id}")
    assert has_element?(joined, ".wx-bell.wx-unread")
    render_click(joined, "open_activity", %{})
    render_click(joined, "close_activity", %{})
    {:ok, _} = Wx.Notes.add(bob, c.id, "Gate 12, boarding at 9")
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    refute has_element?(view, ".wx-bell.wx-unread")
    render_click(view, "open_activity", %{})
    refute render(view) =~ "Gate 12"
  end

  test "a completed to-do says who completed it, beside who created it", %{conn: conn, ann: ann, list: list, tasks: [c | _]} do
    bob = user!("bob")
    share!(ann, list, bob)
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{c.id}")
    refute has_element?(view, "#completed-by")

    {:ok, _} = Wx.Tasks.update(bob, c.id, %{"revision" => reload(c).revision, "completed" => true})
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{c.id}")
    assert has_element?(view, ".wx-menu-note", "Created by ann")
    assert has_element?(view, "#completed-by", "Completed by bob")
  end
end
