defmodule WxWeb.SideBySideTest do
  @moduledoc "Lists open next to each other on the web: `WxWeb.AppLive` and a `WxWeb.PaneLive` for each one beside the first."
  use WxWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Wx.SyncHelpers
  import WxWeb.StateOracle
  alias Wx.{Repo, Task, Web}

  setup %{conn: conn} do
    ann = user!("ann")
    token = Wx.Accounts.issue_token(ann, "Web")

    conn =
      conn
      |> Plug.Test.init_test_session(%{})
      |> Plug.Conn.put_session(:token, token)
      |> Plug.Conn.put_session(:live_socket_id, "token_socket:" <> WxWeb.UserSocket.token_id(token))

    [garden, trip, books] = for title <- ["Garden", "Trip", "Books"], do: list!(ann, title)
    [seeds, soil] = for title <- ["Seeds", "Soil"], do: add(ann, garden, title)
    [tent, maps] = for title <- ["Tent", "Maps"], do: add(ann, trip, title)
    %{conn: conn, ann: ann, garden: garden, trip: trip, books: books, seeds: seeds, soil: soil, tent: tent, maps: maps}
  end

  defp add(user, list, title), do: task!(user, list, title)

  defp open(conn, path) do
    {:ok, view, _} = live(conn, path)
    settled(view)
  end

  defp pane(view, %{id: id}), do: pane(view, id)
  defp pane(view, place), do: find_live_child(view, "pane-#{place}")

  # Every message has been taken: the panes' to the page, and its to them.
  defp settled(view) do
    for _ <- 1..3 do
      settle(view)
      for child <- live_children(view), do: settle(child)
    end

    view
  end

  defp click(view, task, how \\ %{}), do: render_hook(view, "row_click", Map.merge(%{"id" => task.id, "meta" => false, "shift" => false}, how))
  defp titles(user, list), do: for(t <- Web.tasks_in_list(user, list.id), do: t.title)
  defp task(t), do: Repo.get!(Task, t.id)

  test "a Shift-click opens a list beside, and closes it; a plain one goes back to one", c do
    view = open(c.conn, "/app/lists/#{c.garden.id}")
    render_hook(view, "toggle_beside", %{"place" => c.trip.id})
    assert_patch(view, "/app/lists/#{c.garden.id}?beside=#{c.trip.id}")
    assert render(pane(view, c.trip)) =~ "Tent"
    assert has_element?(view, "#nav-#{c.garden.id}.wx-active")
    assert has_element?(view, "#nav-#{c.trip.id}.wx-active")

    render_hook(view, "toggle_beside", %{"place" => "today"})
    assert_patch(view, "/app/lists/#{c.garden.id}?beside=#{c.trip.id},today")
    render_hook(view, "toggle_beside", %{"place" => c.books.id})
    assert_patch(view, "/app/lists/#{c.garden.id}?beside=#{c.trip.id},today,#{c.books.id}")
    render_hook(view, "toggle_beside", %{"place" => c.garden.id})
    assert_patch(view, "/app/lists/#{c.trip.id}?beside=today,#{c.books.id}")

    view |> element("#nav-#{c.garden.id}") |> render_click()
    assert_patch(view, "/app/lists/#{c.garden.id}")
    assert live_children(view) == []
  end

  test "an Option-click on a folder opens its lists, in the sidebar's order, instead of what's open", c do
    folder = Ecto.UUID.generate()
    assert {:ok, _} = Web.api(c.ann, "POST", "private_folders", %{"id" => folder, "title" => "Out"})
    view = open(c.conn, "/app/lists/#{c.garden.id}")
    # Empty: nothing happens.
    render_hook(view, "open_folder", %{"id" => folder})
    assert live_children(view) == []

    for list <- [c.trip, c.books] do
      m = Repo.get_by!(Wx.ListMembership, list_id: list.id, user_id: c.ann.id)
      assert {:ok, _} = Web.update(c.ann, Wx.ListMembership, "list_memberships", m.id, %{"private_folder_id" => folder})
    end

    settled(view)
    view |> element("#folder-#{folder} button", "Open Lists Side by Side") |> render_click()
    [first, second] = for id <- Regex.scan(~r/id="nav-([0-9a-f-]{36})"/, view |> element(".wx-sidebar") |> render(), capture: :all_but_first) |> List.flatten(), id in [c.trip.id, c.books.id], do: id
    assert_patch(view, "/app/lists/#{first}?beside=#{second}")
    assert has_element?(view, "#pages[data-active='#{first}']")
    # Someone else's folder, or one that's gone: nothing.
    render_hook(view, "open_folder", %{"id" => Ecto.UUID.generate()})
    assert has_element?(view, "#pages[data-lists='2']")
  end

  test "⌥Return in the command bar opens a list, or an item with its list, beside what's open", c do
    view = open(c.conn, "/app/lists/#{c.garden.id}")

    choose = fn query ->
      render_hook(view, "key", %{"key" => "command_bar"})
      view |> form("#cmd-form", %{q: query}) |> render_change()
      render_hook(view, "cmd_key", %{"key" => "Enter", "altKey" => true})
      settled(view)
      refute has_element?(view, "#cmd-form")
    end

    choose.("Trip")
    assert_patch(view, "/app/lists/#{c.garden.id}?beside=#{c.trip.id}")
    # Open already: it stays open, and is the one in use.
    choose.("Garden")
    assert_patch(view, "/app/lists/#{c.garden.id}?beside=#{c.trip.id}")
    assert has_element?(view, "#pages[data-active='#{c.garden.id}']")
    choose.("Tent")
    assert_patch(view, "/app/lists/#{c.garden.id}?beside=#{c.trip.id}&task=#{c.tent.id}&in=1")
    choose.("Go to Today")
    assert_patch(view, "/app/lists/#{c.garden.id}?beside=#{c.trip.id},today&task=#{c.tent.id}&in=1")
  end

  test "a list closes from its own menu", c do
    view = open(c.conn, "/app/lists/#{c.garden.id}?beside=#{c.trip.id},#{c.books.id}")
    view |> pane(c.trip) |> element("button[phx-click=close_list]") |> render_click()
    assert_patch(view, "/app/lists/#{c.garden.id}?beside=#{c.books.id}")
    view |> element("main button[phx-click=close_list]") |> render_click()
    assert_patch(view, "/app/lists/#{c.books.id}")
    refute has_element?(view, "button[phx-click=close_list]")
  end

  test "a to-do opens after the list it was clicked in, and is lit only there", c do
    path = "/app/lists/#{c.garden.id}?beside=#{c.trip.id}"
    view = open(c.conn, path)
    click(pane(view, c.trip), c.tent)
    assert_patch(view, path <> "&task=#{c.tent.id}&in=1")
    settled(view)
    assert has_element?(view, "#pages[data-at='1'] .wx-detail")
    assert has_element?(pane(view, c.trip), "li.wx-selected[data-id='#{c.tent.id}']")

    click(view, c.seeds)
    assert_patch(view, path <> "&task=#{c.seeds.id}")
    settled(view)
    assert has_element?(view, "#pages[data-at='0']")
    refute has_element?(pane(view, c.trip), "li.wx-selected")

    # Another list opens: it stays. Its own closes: so does it.
    render_hook(view, "toggle_beside", %{"place" => c.books.id})
    assert_patch(view, "/app/lists/#{c.garden.id}?beside=#{c.trip.id},#{c.books.id}&task=#{c.seeds.id}")
    render_hook(view, "toggle_beside", %{"place" => c.garden.id})
    assert_patch(view, "/app/lists/#{c.trip.id}?beside=#{c.books.id}")
  end

  test "to-dos dragged to another list go to the place they're dropped at, in one write", c do
    path = "/app/lists/#{c.garden.id}?beside=#{c.trip.id}"
    view = open(c.conn, path)
    [first, second] = Web.tasks_in_list(c.ann, c.trip.id)
    revision = Repo.get!(Wx.Root, c.ann.root_id).revision
    render_hook(pane(view, c.trip), "take", %{"ids" => [c.seeds.id, c.soil.id], "before" => second.id})
    assert titles(c.ann, c.trip) == [first.title, "Seeds", "Soil", second.title]
    assert titles(c.ann, c.garden) == []
    assert Repo.get!(Wx.Root, c.ann.root_id).revision == revision + 1
    settled(view)
    assert render(view) =~ "Moved 2 to-dos"
    render_hook(view, "lv:clear-flash", %{})
    assert_same_as_fresh(view, c.conn, path)
  end

  test "a to-do moved from a list says where it went only when that list isn't open", c do
    view = open(c.conn, "/app/lists/#{c.garden.id}?beside=#{c.trip.id}")
    render_hook(view, "drop_on_list", %{"ids" => [c.seeds.id], "list_id" => c.trip.id})
    settled(view)
    refute has_element?(view, "#moved")
    render_hook(pane(view, c.trip), "drop_on_list", %{"ids" => [c.seeds.id], "list_id" => c.books.id})
    settled(view)
    assert has_element?(view, "#moved")
    # And not when the list it went to is another one that's open.
    render_hook(pane(view, c.trip), "drop_on_list", %{"ids" => [c.tent.id], "list_id" => c.garden.id})
    settled(view)
    refute has_element?(view, "#moved")
  end

  test "a list I order by hand takes them where they're dropped in my order", c do
    [first, second] = Web.tasks_in_list(c.ann, c.trip.id)
    {:ok, _} = Web.reorder_privately(c.ann, c.trip.id, second.id, first.id)
    view = open(c.conn, "/app/lists/#{c.garden.id}?beside=#{c.trip.id}")
    render_hook(pane(view, c.trip), "take", %{"ids" => [c.seeds.id], "before" => first.id})
    assert titles(c.ann, c.trip) == [second.title, "Seeds", first.title]
  end

  test "a to-do dragged to Today is due today, and stays where it is in its list", c do
    view = open(c.conn, "/app/lists/#{c.garden.id}?beside=today")
    render_hook(pane(view, "today"), "take", %{"ids" => [c.seeds.id]})
    now = task(c.seeds)
    assert %Date{} = now.due_date
    assert {now.list_id, now.position} == {c.garden.id, c.seeds.position}
  end

  test "all of a move happens, or none of it", c do
    bob = user!("bob")
    theirs = add(bob, list!(bob, "Theirs"), "Private")
    view = open(c.conn, "/app/lists/#{c.garden.id}?beside=#{c.trip.id}")
    render_hook(pane(view, c.trip), "take", %{"ids" => [c.seeds.id, theirs.id]})
    assert task(c.seeds).list_id == c.garden.id
    assert task(theirs).list_id == theirs.list_id
  end

  test "keys are for the list in use; Esc closes the details, then the last list", c do
    path = "/app/lists/#{c.garden.id}?beside=#{c.trip.id}"
    view = open(c.conn, path)
    render_hook(view, "use_list", %{"place" => c.trip.id})
    render_hook(view, "key", %{"key" => "j"})
    settled(view)
    [first | _] = Web.tasks_in_list(c.ann, c.trip.id)
    assert_patch(view, path <> "&task=#{first.id}&in=1")

    render_hook(view, "key", %{"key" => "s"})
    settled(view)
    assert task(first).starred

    render_hook(view, "key", %{"key" => "Escape"})
    assert_patch(view, path)
    settled(view)
    render_hook(view, "key", %{"key" => "Escape"})
    assert_patch(view, "/app/lists/#{c.garden.id}")
  end

  test "Esc lets go of a selection before it closes a list", c do
    view = open(c.conn, "/app/lists/#{c.garden.id}?beside=#{c.trip.id}")
    pane = pane(view, c.trip)
    for t <- [c.tent, c.maps], do: click(pane, t, %{"meta" => true})
    settled(view)
    assert has_element?(pane, "li.wx-multi")
    render_hook(view, "key", %{"key" => "Escape"})
    settled(view)
    refute has_element?(pane, "li.wx-multi")
    assert pane(view, c.trip)
  end

  test "Undo brings back what was deleted in a list beside the first", c do
    view = open(c.conn, "/app/lists/#{c.garden.id}?beside=#{c.trip.id}")
    pane = pane(view, c.trip)
    for t <- [c.tent, c.maps], do: click(pane, t, %{"meta" => true})
    render_hook(pane, "bulk", %{"action" => "delete"})
    settled(view)
    assert titles(c.ann, c.trip) == []
    render_hook(view, "undo", %{})
    assert Enum.sort(titles(c.ann, c.trip)) == ["Maps", "Tent"]
  end

  test "a list that's deleted closes; the others stay", c do
    view = open(c.conn, "/app/lists/#{c.garden.id}?beside=#{c.trip.id},#{c.books.id}")
    Web.delete(c.ann, Wx.List, "lists", c.trip.id)
    settle(view)
    assert_patch(view, "/app/lists/#{c.garden.id}?beside=#{c.books.id}")
    Web.delete(c.ann, Wx.List, "lists", c.garden.id)
    settle(view)
    assert_patch(view, "/app/lists/#{c.books.id}")
  end

  test "the list that takes the first place goes on as it was", c do
    view = open(c.conn, "/app/lists/#{c.garden.id}?beside=#{c.trip.id}")
    click(pane(view, c.trip), c.tent, %{"meta" => true})
    settled(view)
    render_hook(view, "toggle_beside", %{"place" => c.garden.id})
    assert has_element?(view, "main li.wx-multi[data-id='#{c.tent.id}']")
  end

  test "an address with lists that aren't there, or twice, opens what it can", c do
    path = "/app/lists/#{c.garden.id}?beside=#{c.garden.id},nonsense,#{c.trip.id},#{Wx.UUIDv7.generate()}"
    assert {:error, {:live_redirect, %{to: to}}} = live(c.conn, path)
    assert to == "/app/lists/#{c.garden.id}?beside=#{c.trip.id}"
  end

  test "changes elsewhere show in every list: live equals fresh", c do
    path = "/app/lists/#{c.garden.id}?beside=#{c.trip.id},today"
    view = open(c.conn, path)
    {:ok, _} = Web.update(c.ann, Task, "tasks", c.tent.id, %{"title" => "Big tent", "starred" => true})
    {:ok, _} = Web.update(c.ann, Task, "tasks", c.seeds.id, %{"completed" => true})
    add(c.ann, c.trip, "Stove")
    assert_same_as_fresh(view, c.conn, path)
  end

  # The first list and each one beside it, as a fresh load draws them.
  defp assert_same_as_fresh(view, conn, path) do
    settled(view)
    fresh = open(conn, path)
    assert drawn(element(view, "main")) == drawn(element(fresh, "main"))
    for child <- live_children(fresh), do: assert(drawn(find_live_child(view, child.id)) == drawn(child))
  end

  defp drawn(part), do: part |> render() |> normalize()
end
