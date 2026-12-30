defmodule WxWeb.AppLiveMoreTest do
  use WxWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Wx.SyncHelpers
  alias Wx.Repo

  defp sign_in(conn, user) do
    conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session(:token, Wx.Accounts.issue_token(user, "Web"))
  end

  setup %{conn: conn} do
    ann = user!("ann")
    list = list!(ann, "Trip")
    tasks = for title <- ~w(alpha bravo charlie delta), do: task!(ann, list, title)
    %{conn: sign_in(conn, ann), ann: ann, list: list, tasks: tasks}
  end

  test "an address with a to-do or smart list that can't be one opens the app all the same", %{conn: conn} do
    assert {:ok, _, html} = live(conn, "/app?task=abc")
    assert html =~ "Trip"
    assert {:ok, _, html} = live(conn, "/app/smart/anything")
    assert html =~ "Trip"
  end

  test "click the list's name to rename it in place; Esc cancels, an empty name keeps the old one", %{conn: conn, ann: ann, list: list} do
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    view |> element("#list-title") |> render_click()
    assert has_element?(view, "#rename-list input[name=title][value=Trip]")

    view |> element("#rename-list input") |> render_keydown(%{"key" => "Escape"})
    refute has_element?(view, "#rename-list")

    view |> element("#list-title") |> render_click()
    view |> element("#rename-list input") |> render_blur(%{"value" => "  "})
    assert Repo.get!(Wx.List, list.id).title == "Trip"

    view |> element("#list-title") |> render_click()
    view |> element("#rename-list") |> render_submit(%{"title" => "Holiday"})
    assert Repo.get!(Wx.List, list.id).title == "Holiday"
    assert view |> element("#list-title") |> render() =~ "Holiday"

    # The Inbox has a fixed name.
    {:ok, view, _} = live(conn, "/app/lists/#{inbox!(ann).id}")
    refute has_element?(view, "#list-title.wx-renamable")
  end

  test "a list's row says who else is in it; agents don't count", %{conn: conn, ann: ann, list: list} do
    [helped, crowd] = for title <- ["Helped", "Crowd"], do: list!(ann, title)
    {:ok, agent} = Wx.Agents.create_identity(ann, "Helper", nil)
    bob = user!("bob")
    for l <- [list, crowd], do: share!(ann, l, bob)
    for name <- ["cat", "dan"], do: share!(ann, crowd, user!(name))
    for l <- [helped, crowd], do: {:ok, _} = Wx.Memberships.invite(ann, %{"id" => Wx.UUIDv7.generate(), "list_id" => l.id, "agent_id" => agent.id, "role" => "editor"})
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    assert has_element?(view, "#nav-#{list.id} .wx-mark[title='Shared with bob']")
    assert has_element?(view, "#nav-#{crowd.id} .wx-mark[title='Shared with bob, cat and dan']")
    refute has_element?(view, "#nav-#{helped.id} .wx-shared-mark")
  end

  test "a click opens a to-do's detail; a click on the open one closes it", %{conn: conn, list: list, tasks: [a, b | _]} do
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    render_click(view, "row_click", %{"id" => a.id})
    assert_patch(view, "/app/lists/#{list.id}?task=#{a.id}")
    render_click(view, "row_click", %{"id" => b.id})
    assert_patch(view, "/app/lists/#{list.id}?task=#{b.id}")
    render_click(view, "row_click", %{"id" => b.id})
    assert_patch(view, "/app/lists/#{list.id}")
  end

  test "⌘-click selects several; bulk complete, star, move and delete with undo", %{conn: conn, ann: ann, list: list, tasks: [a, b, c, _d]} do
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    render_click(view, "row_click", %{"id" => a.id, "meta" => true})
    render_click(view, "row_click", %{"id" => b.id, "meta" => true})
    assert render(view) =~ "2 selected"

    render_click(view, "bulk", %{"action" => "star"})
    assert Repo.get!(Wx.Task, a.id).starred and Repo.get!(Wx.Task, b.id).starred

    # ⇧-click selects a range.
    render_click(view, "row_click", %{"id" => a.id})
    render_click(view, "row_click", %{"id" => c.id, "shift" => true})
    assert render(view) =~ "3 selected"

    other = list!(ann, "Elsewhere")
    render_change(view, "bulk_move", %{"list_id" => other.id})
    assert Repo.get!(Wx.Task, c.id).list_id == other.id

    {:ok, view, _} = live(sign_in(build_conn(), ann), "/app/lists/#{other.id}")
    render_click(view, "row_click", %{"id" => a.id, "meta" => true})
    render_click(view, "row_click", %{"id" => b.id, "meta" => true})
    render_click(view, "bulk", %{"action" => "delete"})
    assert Repo.get!(Wx.Task, a.id).deleted_at
    assert render(view) =~ "Deleted 2 to-dos"
    render_click(view, "undo", %{})
    assert is_nil(Repo.get!(Wx.Task, a.id).deleted_at) and is_nil(Repo.get!(Wx.Task, b.id).deleted_at)
  end

  test "after completing, Undo opens the to-dos again: one, or the selection's", %{conn: conn, list: list, tasks: [a, b, c | _]} do
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    render_click(view, "toggle_complete", %{"id" => a.id})
    assert Repo.get!(Wx.Task, a.id).completed
    assert render(view) =~ "Completed “#{a.title}”"
    render_click(view, "undo_complete", %{})
    refute Repo.get!(Wx.Task, a.id).completed
    refute has_element?(view, "#undo-complete")

    # Reopening by hand takes the message away.
    render_click(view, "toggle_complete", %{"id" => a.id})
    render_click(view, "toggle_complete", %{"id" => a.id})
    refute Repo.get!(Wx.Task, a.id).completed
    refute has_element?(view, "#undo-complete")

    # Several soon after each other: one Undo for all, the selection's too (only what it completed).
    render_click(view, "toggle_complete", %{"id" => c.id})
    render_click(view, "row_click", %{"id" => a.id, "meta" => true})
    render_click(view, "row_click", %{"id" => b.id, "meta" => true})
    render_click(view, "row_click", %{"id" => c.id, "meta" => true})
    render_click(view, "bulk", %{"action" => "complete"})
    assert view |> element("#undo-complete") |> render() =~ "Completed 3 to-dos"
    view |> element("#undo-complete") |> render_click()
    for t <- [a, b, c], do: refute(Repo.get!(Wx.Task, t.id).completed)
  end

  test "Undo goes when its time is up, a newer one's own time", %{conn: conn, list: list, tasks: [a, b | _]} do
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    timer = fn -> :sys.get_state(view.pid).socket.assigns.undo_timer end
    render_click(view, "toggle_complete", %{"id" => a.id})
    first = timer.()
    render_click(view, "toggle_complete", %{"id" => b.id})
    send(view.pid, {:undo_over, first})
    assert view |> element("#undo-complete") |> render() =~ "Undo 2"
    send(view.pid, {:undo_over, timer.()})
    refute has_element?(view, "#undo-complete")
    assert Repo.get!(Wx.Task, a.id).completed and Repo.get!(Wx.Task, b.id).completed
  end

  test "a reminder stays until it's opened or closed, the next one after it", %{conn: conn, list: list, tasks: [a, b | _]} do
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    for t <- [a, b], do: send(view.pid, {:wx_reminder, %{list_id: list.id, task_id: t.id, title: t.title}})
    assert view |> element("#reminder") |> render() =~ a.title
    view |> element("#reminder button", "Open") |> render_click()
    assert_patch(view, "/app/lists/#{list.id}?task=#{a.id}")
    assert view |> element("#reminder") |> render() =~ b.title
    view |> element("#reminder button[aria-label=Close]") |> render_click()
    refute has_element?(view, "#reminder")
  end

  test "drag between two to-dos with one position: they're spaced apart, and it lands between them", %{conn: conn, ann: ann, list: list, tasks: [a, b, c, d]} do
    # Two devices adding at the end at once give two to-dos one position; nothing fits between
    # equal keys, so the drop went after both.
    Repo.get!(Wx.Task, c.id) |> Ecto.Changeset.change(position: Repo.get!(Wx.Task, b.id).position) |> Repo.update!()
    # Equal positions are ordered by id; ids made in the same millisecond are in random order.
    [first, second] = Enum.sort_by([b, c], & &1.id)
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    render_hook(view, "reorder", %{"id" => d.id, "before" => second.id})
    assert Wx.Web.tasks(ann, {:list, list.id}) |> Enum.map(& &1.title) == ["alpha", first.title, "delta", second.title]
    positions = Enum.map([a, first, d, second], &Repo.get!(Wx.Task, &1.id).position)
    assert positions == Enum.sort(positions) and Enum.uniq(positions) == positions
  end

  test "placing: only what has to move moves" do
    assert {_, []} = Wx.Web.placing([{"a", "a0"}, {"b", "a1"}], "b")
    {key, respaced} = Wx.Web.placing([{"a", "a0"}, {"b", "a1"}, {"c", "a1"}, {"d", "a1"}, {"e", "a2"}], "d")
    # b stays; c and d get keys between a1 and a2, in order; the move lands between c and d.
    assert [{"c", kc}, {"d", kd}] = respaced
    assert "a1" < kc and kc < key and key < kd and kd < "a2"
  end

  test "drag to reorder, and drop onto another list", %{conn: conn, ann: ann, list: list, tasks: [a, b, c, d]} do
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    render_hook(view, "reorder", %{"id" => d.id, "before" => b.id})
    order = Wx.Web.tasks(ann, {:list, list.id}) |> Enum.map(& &1.title)
    assert order == ~w(alpha delta bravo charlie)

    render_hook(view, "reorder", %{"id" => a.id})
    assert Wx.Web.tasks(ann, {:list, list.id}) |> List.last() |> Map.get(:title) == "alpha"

    inbox = Repo.get_by!(Wx.List, is_inbox: true, created_by_id: ann.id)
    render_hook(view, "drop_on_list", %{"id" => c.id, "list_id" => inbox.id})
    assert Repo.get!(Wx.Task, c.id).list_id == inbox.id
  end

  test "a to-do that moved says where it went, and a click goes there", %{conn: conn, ann: ann, list: list, tasks: [a, b, c, _]} do
    inbox = Repo.get_by!(Wx.List, is_inbox: true, created_by_id: ann.id)
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{a.id}")
    render_hook(view, "move_task", %{"list_id" => inbox.id})
    assert has_element?(view, ~s(#moved[aria-label="Moved “alpha” to Inbox"]), "Moved to Inbox")
    view |> element("#moved") |> render_click()
    assert_patch(view, "/app/lists/#{inbox.id}?task=#{a.id}")
    refute has_element?(view, "#moved")

    # Several: the list. Something else to say takes its place.
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    render_hook(view, "drop_on_list", %{"ids" => [b.id, c.id], "list_id" => inbox.id})
    assert has_element?(view, ~s(#moved[aria-label="Moved 2 to-dos to Inbox"]), "Moved to Inbox")
    view |> element("#moved") |> render_click()
    assert_patch(view, "/app/lists/#{inbox.id}")

    # Where it already is: nothing moved.
    render_hook(view, "drop_on_list", %{"ids" => [b.id], "list_id" => inbox.id})
    refute has_element?(view, "#moved")
  end

  test "keyboard: j/k move, x completes, s stars, ⌘⌫ deletes after asking, with undo, ? shows help", %{conn: conn, list: list, tasks: [a, b | _]} do
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    render_hook(view, "key", %{"key" => "j"})
    assert_patch(view, "/app/lists/#{list.id}?task=#{a.id}")
    render_hook(view, "key", %{"key" => "j"})
    assert_patch(view, "/app/lists/#{list.id}?task=#{b.id}")
    render_hook(view, "key", %{"key" => "s"})
    assert Repo.get!(Wx.Task, b.id).starred
    render_hook(view, "key", %{"key" => "x"})
    assert Repo.get!(Wx.Task, b.id).completed
    render_hook(view, "key", %{"key" => "k"})
    # Plain ⌫ and Delete do nothing (the Keys hook doesn't even send them; if one came, nothing goes).
    render_hook(view, "key", %{"key" => "Backspace"})
    render_hook(view, "key", %{"key" => "Delete"})
    refute Repo.get!(Wx.Task, a.id).deleted_at
    refute has_element?(view, "#confirm-delete")
    # ⌘⌫ asks in place, naming it; Esc takes the question away and deletes nothing.
    render_hook(view, "key", %{"key" => "delete"})
    assert has_element?(view, "#confirm-delete[role=alertdialog]", "Delete “#{a.title}”?")
    assert has_element?(view, "#confirm-delete-yes[phx-mounted]", "Delete")
    render_hook(view, "key", %{"key" => "Escape"})
    refute has_element?(view, "#confirm-delete")
    refute Repo.get!(Wx.Task, a.id).deleted_at
    assert_patch(view, "/app/lists/#{list.id}?task=#{a.id}")
    # Cancel deletes nothing either; Delete does.
    render_hook(view, "key", %{"key" => "delete"})
    view |> element("#confirm-delete-no") |> render_click()
    refute Repo.get!(Wx.Task, a.id).deleted_at
    render_hook(view, "key", %{"key" => "delete"})
    view |> element("#confirm-delete-yes") |> render_click()
    assert Repo.get!(Wx.Task, a.id).deleted_at
    refute has_element?(view, "#confirm-delete")
    render_click(view, "undo", %{})
    assert is_nil(Repo.get!(Wx.Task, a.id).deleted_at)
    assert render_hook(view, "key", %{"key" => "?"}) =~ "Keyboard shortcuts"
  end

  test "⌘⌫ with several selected asks about all of them; one deleted elsewhere drops out of the question", %{conn: conn, ann: ann, list: list, tasks: [a, b, c | _]} do
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{a.id}")
    render_click(view, "row_click", %{"id" => b.id, "meta" => true})
    render_click(view, "row_click", %{"id" => c.id, "meta" => true})
    render_hook(view, "key", %{"key" => "delete"})
    assert has_element?(view, "#confirm-delete", "Delete 3 to-dos?")
    {:ok, _} = Wx.Tasks.delete(ann, c.id, %{"revision" => Repo.get!(Wx.Task, c.id).revision})
    send(view.pid, :refresh)
    assert has_element?(view, "#confirm-delete", "Delete 2 to-dos?")
    view |> element("#confirm-delete-yes") |> render_click()
    assert Repo.get!(Wx.Task, a.id).deleted_at && Repo.get!(Wx.Task, b.id).deleted_at
  end

  test "folders: create, put a list in, rename, delete", %{conn: conn, ann: ann, list: list} do
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    render_submit(view, "new_folder", %{"title" => "Home"})
    folder = Repo.get_by!(Wx.PrivateFolder, user_id: ann.id, title: "Home")
    render_change(view, "place_list", %{"folder" => folder.id})
    assert Repo.get_by!(Wx.ListMembership, list_id: list.id, user_id: ann.id).private_folder_id == folder.id
    render_submit(view, "rename_folder", %{"folder_id" => folder.id, "kind" => "private", "title" => "House"})
    assert Repo.get!(Wx.PrivateFolder, folder.id).title == "House"
    render_click(view, "delete_folder", %{"id" => folder.id, "kind" => "private"})
    assert Repo.get!(Wx.PrivateFolder, folder.id).deleted_at
    render_submit(view, "new_folder", %{"title" => "Team", "shared" => "true"})
    assert Repo.get_by!(Wx.SharedFolder, title: "Team")
  end

  test "no Week smart list; Starred groups by list; #tags link to a tag search", %{conn: conn, ann: ann, list: list} do
    task!(ann, list, "call mom #family", %{"due_date" => Date.to_iso8601(Date.utc_today()), "starred" => true})
    task!(ann, list, "plan trip", %{"due_date" => Date.to_iso8601(Date.add(Date.utc_today(), 3))})
    {:ok, _view, html} = live(conn, "/app")
    refute html =~ "/app/smart/week"

    {:ok, _view, html} = live(sign_in(build_conn(), ann), "/app/smart/starred")
    assert html =~ ~s(<span class="wx-fold-name">Trip</span>)

    {:ok, _view, html} = live(sign_in(build_conn(), ann), "/app?q=%23family")
    assert html =~ "call mom"
    refute html =~ "plan trip"
  end

  test "activity panel shows what others did; opening marks it read", %{conn: conn, ann: ann, list: list} do
    bob = user!("bob")
    share!(ann, list, bob)
    {:ok, _} = Wx.Api.Router.call("POST", "tasks", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "title" => "from bob"}, bob)
    {:ok, view, html} = live(conn, "/app/lists/#{list.id}")
    assert html =~ "wx-bell-count"
    html = render_click(view, "open_activity", %{})
    # One event: who, what and where, then the to-do on its own line; no Conversations tab.
    assert has_element?(view, ".wx-act-event .wx-act-who", "bob")
    assert has_element?(view, ".wx-act-event .wx-act-verb", "added to")
    assert has_element?(view, ".wx-act-line .wx-act-text", "from bob")
    # No unread dot in the panel: the bell's count says what's new.
    refute has_element?(view, ".wx-act-dot")
    refute html =~ "Conversations"
    assert Wx.Web.unread_activity(ann) > 0

    # Mark All as Read: everything is read, the popover stays.
    render_click(view, "mark_activity_read", %{})
    assert Wx.Web.unread_activity(ann) == 0
    assert has_element?(view, "#activity")
    render_click(view, "close_activity", %{})
    refute render(view) =~ "wx-bell-count"
  end

  test "activity: Show N more opens the rest of an event; a comment shows its to-do, done or not, and its count", %{conn: conn, ann: ann, list: list} do
    bob = user!("bob")
    share!(ann, list, bob)
    post = fn title -> {:ok, %{object: t}} = Wx.Api.Router.call("POST", "tasks", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "title" => title}, bob); t end
    [_, _, _, eggs] = Enum.map(["milk", "bread", "butter", "eggs"], post)
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{eggs.id}", %{"revision" => Repo.get!(Wx.Task, eggs.id).revision, "completed" => true}, ann)
    {:ok, _} = Wx.Api.Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => eggs.id, "text" => "free range"}, bob)
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    render_click(view, "open_activity", %{})

    # The comment names no place in its sentence: its to-do is under it, checked (Ann completed it), then the count.
    assert has_element?(view, ".wx-act-event .wx-act-verb", "commented")
    assert has_element?(view, ".wx-act-comment .wx-act-ref-title", "eggs")
    assert has_element?(view, ".wx-act-comment .wx-act-box.wx-done")
    assert has_element?(view, ".wx-act-comment .wx-act-bubble", "free range")
    assert has_element?(view, ".wx-act-comment .wx-act-link", "1 comment")

    # Four added: three cards and "Show 1 more", which opens the fourth; "Show less" closes it.
    assert has_element?(view, ".wx-act-verb", "added 4 in")
    assert view |> element(".wx-act-cards") |> render() |> then(&length(String.split(&1, ~s(class="wx-act-text"))) - 1) == 3
    view |> element(".wx-act-more") |> render_click()
    assert has_element?(view, ".wx-act-more", "Show less")
    assert view |> element(".wx-act-cards") |> render() |> then(&length(String.split(&1, ~s(class="wx-act-text"))) - 1) == 4
    assert has_element?(view, ".wx-act-line.wx-done .wx-act-text", "eggs")
    view |> element(".wx-act-more") |> render_click()
    assert has_element?(view, ".wx-act-more", "Show 1 more")
  end

  test "activity: a comment seen there isn't unread on its to-do", %{conn: conn, ann: ann} do
    bob = user!("bob")
    trip = list!(bob, "Trip")
    share!(bob, trip, ann)
    tent = task!(bob, trip, "tent")
    comment = fn text -> {:ok, _} = Wx.Api.Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => tent.id, "text" => text}, bob) end
    comment.("big one")
    {:ok, view, _} = live(conn, "/app/lists/#{trip.id}")
    assert has_element?(view, ".wx-count.wx-unread[title=Comments]")
    render_click(view, "open_activity")
    render_click(view, "close_activity")
    assert has_element?(view, ".wx-count[title=Comments]")
    refute has_element?(view, ".wx-count.wx-unread[title=Comments]")
    Process.sleep(2)
    comment.("and pegs")
    assert Wx.Web.unread_comments(ann, [tent.id]) == %{tent.id => 1}
  end

  test "activity: what was there before you joined isn't news; opening a to-do marks everything about it seen", %{conn: conn, ann: ann} do
    bob = user!("bob")
    trip = list!(bob, "Trip")
    # Bob's to-do from before Ann joined: not news to her.
    task!(bob, trip, "tickets")
    share!(bob, trip, ann)
    {:ok, _} = Wx.Api.Router.call("POST", "tasks", %{"id" => tent_id = Wx.UUIDv7.generate(), "list_id" => trip.id, "title" => "tent"}, bob)
    {:ok, _} = Wx.Api.Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => tent_id, "text" => "big one"}, bob)
    unread = for i <- Wx.Web.activity(ann), i.unread, do: {i.kind, i.text}
    assert Enum.sort(unread) == [{:commented, "big one"}, {:created, "tent"}]

    # Opening the to-do on the web marks both seen (a read marker through now).
    {:ok, _view, _} = live(conn, "/app/lists/#{trip.id}?task=#{tent_id}")
    assert Wx.Web.unread_activity(ann) == 0
    [marker] = Wx.UserItems.list(ann, :read_marker)
    assert marker.task_id == tent_id

    # Something new on it is news again; opening once more writes the marker again, and
    # Ann's other devices are told (as for any write of hers).
    {:ok, _} = Wx.Api.Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => tent_id, "text" => "two of them"}, bob)
    assert Wx.Web.unread_activity(ann) > 0
    Phoenix.PubSub.subscribe(Wx.PubSub, Wx.Api.Broadcast.topic(ann.id))
    assert {:ok, _} = Wx.Web.mark_seen(ann, tent_id)
    assert_receive {:wx_change, %{objects: objects}}
    assert Enum.any?(objects, &(&1.type == "read_marker" and &1.task_id == tent_id))
    assert Wx.Web.unread_activity(ann) == 0
    # Nothing new: no write.
    [again] = Wx.UserItems.list(ann, :read_marker)
    assert :ok = Wx.Web.mark_seen(ann, tent_id)
    assert hd(Wx.UserItems.list(ann, :read_marker)).revision == again.revision
  end

  test "comments: edit and delete your own", %{conn: conn, ann: ann, list: list, tasks: [a | _]} do
    {:ok, %{object: c}} = Wx.Api.Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => a.id, "text" => "typo"}, ann)
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{a.id}")
    render_submit(view, "edit_comment", %{"comment_id" => c.id, "text" => "fixed"})
    assert Repo.get!(Wx.Comment, c.id).text == "fixed"
    render_click(view, "delete_comment", %{"id" => c.id})
    assert Repo.get!(Wx.Comment, c.id).deleted_at
  end

  test "settings: smart lists, general, export", %{conn: conn, ann: ann} do
    {:ok, view, html} = live(conn, "/app/settings/lists")
    render_change(pane(view), "set", %{"key" => "smart_list.all", "value" => "show"})
    assert Wx.Web.setting(ann, "smart_list.all", nil) == "show"
    # Tomorrow, right after Today, starts as Automatic.
    assert Regex.scan(~r/name="key" value="(smart_list\.[a-z]+)"/, html, capture: :all_but_first) |> List.flatten() |> Enum.take(4) ==
             ~w(smart_list.assigned smart_list.starred smart_list.today smart_list.tomorrow)
    assert has_element?(view, ~s([id="setting-smart_list.tomorrow"] option[value=auto][selected]))
    render_change(pane(view), "set", %{"key" => "smart_list.tomorrow", "value" => "hide"})
    assert Wx.Web.setting(ann, "smart_list.tomorrow", nil) == "hide"
    # A switch, as the browser sends it.
    {:ok, view, _} = live(conn, "/app/settings/appearance")
    assert has_element?(view, "#setting-sounds[checked]")
    view |> form("#set-sounds", %{"value" => "false"}) |> render_change()
    refute has_element?(view, "#setting-sounds[checked]")
    assert Wx.Web.setting(ann, "sounds", nil) == "false"

    conn = get(sign_in(build_conn(), ann), "/export.json")
    assert %{"lists" => _, "tasks" => _} = json_response(conn, 200)
  end

  test "agents: the share panel adds one of yours; a new one is made, and its page asks to add it to that list", %{ann: ann, list: list} do
    {:ok, agent} = Wx.Agents.create_identity(ann, "Helper", nil)
    {:ok, view, _} = live(sign_in(build_conn(), ann), "/app/lists/#{list.id}")
    render_click(view, "open_sharing", %{})
    view |> element("#add-agent-list button", "Helper") |> render_click()
    assert Repo.get_by!(Wx.ListMembership, list_id: list.id, user_id: agent.id).status == "accepted"
    # None left to choose: the row goes straight to a new one.
    refute has_element?(view, "#add-agent-list")
    view |> element("#new-agent-list", "Add an agent") |> render_click()
    assert_patch(view, "/app/settings/agents/new?to=list:#{list.id}")
    view |> form("#add-agent-form", %{"name" => "Garden"}) |> render_submit()
    [garden] = Enum.filter(Wx.Agents.list(ann), &(&1.name == "Garden"))
    assert_patch(view, "/app/settings/agents/#{garden.id}")
    refute Repo.get_by(Wx.ListMembership, list_id: list.id, user_id: garden.id)
    view |> element("#agent-confirm-place-#{garden.id} button", "Add") |> render_click()
    assert Repo.get_by!(Wx.ListMembership, list_id: list.id, user_id: garden.id).status == "accepted"

    # With one to choose, the menu ends with a new one. (Last: every open page hears of an agent made.)
    {:ok, _} = Wx.Agents.create_identity(ann, "Second", nil)
    {:ok, other, _} = live(sign_in(build_conn(), ann), "/app/lists/#{list.id}")
    render_click(other, "open_sharing", %{})
    assert has_element?(other, "#add-agent-list button", "Second") and has_element?(other, "#add-agent-list a", "New agent…")
  end

  test "agents: an agent made in settings can be added to a list from the share panel", %{conn: conn, ann: ann, list: list} do
    _ = conn
    {:ok, agent} = Wx.Agents.create_identity(ann, "Helper", nil)
    {:ok, view, _} = live(sign_in(build_conn(), ann), "/app/lists/#{list.id}")
    render_click(view, "open_sharing", %{})
    assert render_click(view, "open_invite", %{"kind" => "list"}) =~ ~s(name="agents[]" value="#{agent.id}")
    render_submit(view, "invite_people", %{"agents" => [agent.id], "role" => "editor"})
    assert Repo.get_by!(Wx.ListMembership, list_id: list.id, user_id: agent.id).status == "accepted"
    html = render(view)
    assert html =~ "Helper" and html =~ "Your agent · Can edit"
    refute html =~ ~s(name="agents[]")
  end

  test "history: a to-do's changes in the detail panel, restoring a version, and the list going back", %{conn: conn, ann: ann, list: list, tasks: [a | _]} do
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{a.id}", %{"revision" => reload(a).revision, "title" => "alpha two"}, ann)
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{a.id}")
    html = render_click(view, "show_history", %{"kind" => "task"})
    assert html =~ "renamed the to-do from “alpha” to “alpha two”"
    {:ok, entries} = Wx.History.for_task(ann, a.id)
    created = List.last(entries)
    render_click(view, "restore_entry", %{"id" => created.id})
    assert Repo.get!(Wx.Task, a.id).title == "alpha"

    html = render_click(view, "show_history", %{"kind" => "list"})
    assert html =~ "List history"
    render_click(view, "close_history", %{})
    refute render(view) =~ "List history"
  end

  test "a list's history draws as the activity does: days, who did what with avatars, cards, Show N more; lines go back", %{conn: conn, ann: ann, list: list, tasks: [a, b | _]} do
    bob = user!("bob")
    share!(ann, list, bob)
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{a.id}", %{"revision" => reload(a).revision, "title" => "alpha two"}, bob)
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{b.id}", %{"revision" => reload(b).revision, "completed" => true}, bob)

    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    render_click(view, "show_history", %{"kind" => "list"})
    assert has_element?(view, "#history.wx-activity h3.wx-act-day-head", "Today")
    # Bob's completion, then his rename (what changed beside the to-do), then Ann's four to-dos: three and Show 1 more.
    events = view |> element("#history") |> render() |> LazyHTML.from_fragment() |> LazyHTML.query(".wx-act-event")
    sentences = for e <- events, do: e |> LazyHTML.query(".wx-act-sentence > span") |> Enum.map_join(" ", &LazyHTML.text/1)
    # (The test helpers write as nobody: "Someone".)
    assert ["bob completed in Trip", "bob made a change in Trip", "Someone added 4 in Trip", "Someone made a change in Trip"] = sentences
    assert has_element?(view, "#history .wx-act-event .wx-avatar")
    assert has_element?(view, "#history .wx-act-line.wx-done .wx-act-text", "bravo")
    assert has_element?(view, "#history .wx-act-detail", "renamed the to-do from “alpha” to “alpha two”")
    assert has_element?(view, "#history .wx-act-more", "Show 1 more")
    render_click(view, "toggle_activity_more", %{"id" => view |> element("#history .wx-act-more") |> render() |> then(&Regex.run(~r/phx-value-id="([^"]+)"/, &1)) |> List.last()})
    assert has_element?(view, "#history .wx-act-more", "Show less")

    # The newest entry is how things are now: no going back from it. The rename can be undone from its line.
    {:ok, [newest | _] = entries} = Wx.History.for_list(ann, list.id)
    refute has_element?(view, ~s(#history button[phx-value-id="#{newest.id}"]))
    renamed = Enum.find(entries, &(&1.entity == "task" and &1.task_id == a.id and &1.action == "updated"))
    created = Enum.find(entries, &(&1.task_id == a.id and &1.action == "created"))
    assert has_element?(view, ~s(#history button[phx-click="restore_list_to"][phx-value-at="#{DateTime.to_iso8601(renamed.at)}"]), "List to here")
    view |> element(~s(#history button[phx-value-id="#{created.id}"]), "Restore") |> render_click()
    assert Repo.get!(Wx.Task, a.id).title == "alpha"
    # It follows the list: the restore is the newest change now.
    assert has_element?(view, "#history .wx-act-detail", "renamed the to-do from “alpha two” to “alpha”")

    # A line opens its to-do (and the history closes).
    assert has_element?(view, ~s(#history .wx-act-line[phx-click="open_from_activity"][phx-value-task="#{b.id}"][phx-value-list="#{list.id}"]))
    render_click(view, "open_from_activity", %{"task" => b.id, "list" => list.id})
    refute has_element?(view, "#history")
    assert_patch(view, "/app/lists/#{list.id}?task=#{b.id}")
    # Bob completed it: it opens though Completed is folded.
    assert Repo.reload!(b).completed
    assert has_element?(view, "#detail-title", "bravo")
  end

  test "the detail's ⋯ has Copy Page as Markdown when the page has something: what was written comes back", %{conn: conn, ann: ann, list: list, tasks: [a, b | _]} do
    text = "# Trip\n\nPack **light**\n\n[ ] Book flights\nhttps://example.com/hotel\n\n- Socks\n- Shirts"
    {:ok, _} = Wx.Pages.write_at_end(ann, a.id, text)
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{a.id}")
    # (Nothing in it needs escaping in HTML.)
    assert view |> element("#copy-page-markdown") |> render() =~ ~s(data-copy="#{text}")

    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{b.id}")
    refute has_element?(view, "#copy-page-markdown")
  end

  test "the detail's ⋯ has Copy Link: this server's address for the to-do, which opens it in its list", %{conn: conn, list: list, tasks: [a | _]} do
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{a.id}")
    button = view |> element("#copy-task-link") |> render()
    assert button =~ ~s(data-copy="http://www.example.com/app/tasks/#{a.id}") and button =~ "Copy Link"

    # The address opens it: in its list, with its detail.
    assert {:error, {:live_redirect, %{to: to}}} = live(conn, "/app/tasks/#{a.id}")
    assert to == "/app/lists/#{list.id}?task=#{a.id}"
    {:ok, view, _} = live(conn, to)
    assert has_element?(view, "#copy-task-link")

    # Someone else's to-do (or no to-do) opens nothing, and says so.
    bob = user!("bob")
    secret = task!(bob, list!(bob, "Bob's"), "surprise")
    for id <- [secret.id, "nope"] do
      assert {:error, {:live_redirect, %{to: "/app", flash: flash}}} = live(conn, "/app/tasks/#{id}")
      assert flash
    end

    # Followed in the page (a patch), the note shows there.
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    assert view |> render_patch("/app/tasks/#{secret.id}") =~ "That to-do isn&#39;t in your lists."
  end
end
