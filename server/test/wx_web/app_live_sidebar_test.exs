defmodule WxWeb.AppLiveSidebarTest do
  @moduledoc """
  The web sidebar does what the Mac's does: every smart list by its setting,
  Leave instead of Delete for what you don't own, sharing a private folder, a
  shared folder's members, moving lists into and out of shared folders,
  dragging lists and folders, and dropping to-dos on smart lists.
  """
  use WxWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Wx.SyncHelpers
  import WxWeb.StateOracle
  alias Wx.Api.Router
  alias Wx.Repo

  defp sign_in(conn, user) do
    conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session(:token, Wx.Accounts.issue_token(user, "Web"))
  end

  defp api!(user, method, path, params) do
    {:ok, body} = Router.call(method, path, params, user)
    body
  end

  defp setting!(user, key, value), do: api!(user, "POST", "settings", %{"id" => Wx.UUIDv7.generate(), "key" => key, "value" => value})

  # A shared folder `owner` made, with `member` in it (accepted).
  defp shared_folder!(owner, title, member \\ nil) do
    id = Wx.UUIDv7.generate()
    api!(owner, "POST", "shared_folders", %{"id" => id, "title" => title, "membership_id" => Wx.UUIDv7.generate()})

    if member do
      fm = Wx.UUIDv7.generate()
      api!(owner, "POST", "folder_memberships", %{"id" => fm, "shared_folder_id" => id, "email" => member.email, "role" => "editor"})
      api!(member, "PUT", "folder_memberships/#{fm}", %{"revision" => Repo.get!(Wx.FolderMembership, fm).revision, "status" => "accepted"})
    end

    Repo.get!(Wx.SharedFolder, id)
  end

  defp private_folder!(user, title) do
    id = Wx.UUIDv7.generate()
    api!(user, "POST", "private_folders", %{"id" => id, "title" => title})
    Repo.get!(Wx.PrivateFolder, id)
  end

  defp file!(user, list, folder) do
    m = membership!(user, list)
    api!(user, "PUT", "list_memberships/#{m.id}", %{"revision" => m.revision, "private_folder_id" => folder.id})
  end

  # The sidebar's rows, as titles: the top level, and each folder's lists.
  defp top(user), do: Enum.map(Wx.Web.sidebar(user).items, fn {:list, l, _} -> l.title; {_, f, _} -> f.title end)
  defp inside(user, folder_id), do: Enum.find_value(Wx.Web.sidebar(user).items, fn {_, %{id: ^folder_id}, ls} -> Enum.map(ls, &elem(&1, 0).title); _ -> nil end)

  setup %{conn: conn} do
    ann = user!("ann")
    list = list!(ann, "Trip")
    %{conn: sign_in(conn, ann), ann: ann, list: list, path: "/app/lists/#{list.id}"}
  end

  test "every smart list shows by its setting: show, auto (when not empty), hide", %{conn: conn, ann: ann, list: list, path: path} do
    {:ok, view, _} = live(conn, path)
    # By default: Today shows; Assigned and Starred when not empty; All and Completed are hidden.
    assert has_element?(view, "#smart-today")
    refute has_element?(view, "#smart-starred")
    refute has_element?(view, "#smart-all")
    refute has_element?(view, "#smart-completed")

    setting!(ann, "smart_list.all", "show")
    setting!(ann, "smart_list.completed", "auto")
    setting!(ann, "smart_list.today", "hide")
    task!(ann, list, "Starred", %{"starred" => true})
    html = assert_fresh(view, conn, path)
    assert html =~ ~s(id="smart-all") and html =~ ~s(id="smart-starred")
    refute html =~ ~s(id="smart-completed")
    refute html =~ ~s(id="smart-today")
    assert view |> element("#smart-all .wx-count") |> render() =~ "1"

    # Completed shows once something is done (with no count, as on the Mac).
    done = task!(ann, list, "Done")
    api!(ann, "PUT", "tasks/#{done.id}", %{"revision" => reload(done).revision, "completed" => true})
    assert assert_fresh(view, conn, path) =~ ~s(id="smart-completed")
    refute view |> element("#smart-completed .wx-count") |> render() =~ "1"
  end

  test "a list titled with an emoji first shows it as its icon, and the rest as its name", %{conn: conn, ann: ann, path: path} do
    home = list!(ann, "🏡 Home")
    plain = list!(ann, "Groceries 🛒")
    {:ok, view, _} = live(conn, path)

    assert view |> element("#nav-#{home.id} .wx-nav-emoji") |> render() =~ "🏡"
    assert view |> element("#nav-#{home.id} .wx-grow") |> render() =~ ~r/>Home</
    refute has_element?(view, "#nav-#{home.id} svg.wx-nav-icon, #nav-#{home.id} span.icon-list-bullet")
    assert has_element?(view, "#nav-#{plain.id} span.icon-list-bullet")
    refute has_element?(view, "#nav-#{plain.id} .wx-nav-emoji")
    assert view |> element("#nav-#{plain.id} .wx-grow") |> render() =~ "Groceries 🛒"
  end

  test "offline is an icon by your name, not a toast", %{conn: conn, path: path} do
    {:ok, view, _} = live(conn, path)
    html = render(view)
    # Hidden while connected; LiveView's disconnect binding shows it (the words are its tooltip).
    assert has_element?(view, "#wx-offline[hidden][aria-label=Offline] .icon-cloud-slash")
    assert html =~ ~s(phx-disconnected=)
    refute html =~ "We can&#39;t find the internet"
    refute has_element?(view, "#client-error")
  end

  test "Go to All and Go to Completed in the command bar", %{conn: conn, path: path} do
    {:ok, view, _} = live(conn, path)
    render_hook(view, "key", %{"key" => "command_bar"})
    render_change(view, "cmd_query", %{"q" => ">go to"})
    assert render(view) =~ "Go to All" and render(view) =~ "Go to Completed"
    render_click(view, "cmd_run", %{"id" => "command:go:all"})
    assert_patch(view, "/app/smart/all")
    render_click(view, "cmd_run", %{"id" => "command:go:completed"})
    assert_patch(view, "/app/smart/completed")
  end

  test "Move to has the lists in their folders, as the sidebar does", %{conn: conn, ann: ann, list: list, path: path} do
    home = private_folder!(ann, "Home")
    garden = list!(ann, "Garden")
    file!(ann, garden, home)
    [a, b] = for title <- ["Tent", "Map"], do: task!(ann, list, title)

    {:ok, view, _} = live(conn, path)
    render_click(view, "row_click", %{"id" => a.id})
    render_click(view, "key", %{"key" => "command_bar"})
    render_click(view, "cmd_run", %{"id" => "command:drill:move"})
    assert has_element?(view, ".wx-command-bar .wx-cmd-in-folder .wx-cmd-folder", "Home")
    assert has_element?(view, ".wx-command-bar .wx-cmd-in-folder .wx-cmd", "Garden")
    refute has_element?(view, ".wx-command-bar .wx-cmd-in-folder .wx-cmd", "Inbox")
    # ↓ and ↩ go by the order drawn: the Inbox, then Home's Garden.
    render_keydown(view, "cmd_key", %{"key" => "ArrowDown"})
    render_submit(view, "cmd_run", %{})
    assert Repo.get!(Wx.Task, a.id).list_id == garden.id

    c = task!(ann, list, "Rope")
    {:ok, view, _} = live(conn, path)
    for t <- [b, c], do: render_click(view, "row_click", %{"id" => t.id, "meta" => true})
    assert has_element?(view, ~s(.wx-bulk optgroup[label="Home"] option), "Garden")
    assert has_element?(view, ".wx-bulk select > option", "Trip")
  end

  test "someone else's list: Leave List (your membership goes) instead of Delete", %{ann: ann, list: list, path: path} do
    bob = user!("bob")
    share!(ann, list, bob)

    {:ok, mine, _} = live(sign_in(build_conn(), ann), path)
    assert has_element?(mine, "button[phx-click=delete_list]")
    refute has_element?(mine, "#leave-list")

    {:ok, view, _} = live(sign_in(build_conn(), bob), path)
    refute has_element?(view, "button[phx-click=delete_list]")
    assert view |> element("#leave-list") |> render() =~ "Leave “Trip”?"
    view |> element("#leave-list") |> render_click()
    assert_patch(view, "/app")
    assert Repo.get_by!(Wx.ListMembership, list_id: list.id, user_id: bob.id).deleted_at
    assert is_nil(Repo.get!(Wx.List, list.id).deleted_at)
    refute has_element?(view, "#nav-#{list.id}")
  end

  test "a folder's row is its name and a ⋯ menu; rename, new list, share and delete are in the menu, not inline", %{conn: conn, ann: ann} do
    home = private_folder!(ann, "Home")
    team = shared_folder!(ann, "Team")
    {:ok, view, _} = live(conn, "/app")

    for {f, share} <- [{home, "Share Folder…"}, {team, "Share…"}] do
      menu = "#folder-#{f.id} details.wx-folder-more#folder-more-#{f.id}"
      assert has_element?(view, "#folder-#{f.id} > .wx-folder[draggable=true]", f.title)
      assert has_element?(view, "#{menu} > summary[aria-label='Options for #{f.title}']")
      # Everything you can do to it is inside the menu: nothing else in the row.
      assert has_element?(view, "#{menu} .wx-menu form#rename-folder-#{f.id} input[name=title][aria-label='Folder name']")
      assert has_element?(view, "#{menu} .wx-menu form#new-list-in-#{f.id}")
      assert has_element?(view, "#{menu} .wx-menu button", share)
      assert has_element?(view, "#{menu} .wx-menu button.wx-menu-danger", "Delete Folder…")
      refute has_element?(view, "#folder-#{f.id} > form")
      refute has_element?(view, "#folder-#{f.id} > .wx-folder form")
    end

    view |> form("#rename-folder-#{home.id}", %{"title" => "House"}) |> render_submit()
    assert Repo.get!(Wx.PrivateFolder, home.id).title == "House"
    assert has_element?(view, "#folder-more-#{home.id} > summary[aria-label='Options for House']")
  end

  test "a new list in a folder, private or shared, from the folder's own form", %{conn: conn, ann: ann} do
    home = private_folder!(ann, "Home")
    team = shared_folder!(ann, "Team")
    {:ok, view, _} = live(conn, "/app")

    view |> form("#new-list-in-#{home.id}", %{"title" => "Groceries"}) |> render_submit()
    assert inside(ann, home.id) == ["Groceries"]

    view |> form("#new-list-in-#{team.id}", %{"title" => "Plans"}) |> render_submit()
    assert inside(ann, team.id) == ["Plans"]
    assert Repo.get_by!(Wx.List, title: "Plans").shared_folder_id == team.id
  end

  test "someone else's shared folder: Leave Folder instead of Delete", %{ann: ann} do
    bob = user!("bob")
    folder = shared_folder!(ann, "Team", bob)

    {:ok, mine, _} = live(sign_in(build_conn(), ann), "/app")
    assert has_element?(mine, "#folder-#{folder.id} button[phx-click=delete_folder]")
    refute has_element?(mine, "#folder-#{folder.id} button[phx-click=leave_folder]")

    {:ok, view, _} = live(sign_in(build_conn(), bob), "/app")
    refute has_element?(view, "#folder-#{folder.id} button[phx-click=delete_folder]")
    view |> element("#folder-#{folder.id} button[phx-click=leave_folder]") |> render_click()
    assert Repo.get_by!(Wx.FolderMembership, shared_folder_id: folder.id, user_id: bob.id).deleted_at
    assert is_nil(Repo.get!(Wx.SharedFolder, folder.id).deleted_at)
    refute has_element?(view, "#folder-#{folder.id}")
  end

  test "a list in someone else's shared folder: Leave Folder, since the list comes through the folder", %{ann: ann} do
    bob = user!("bob")
    folder = shared_folder!(ann, "Team", bob)
    {:ok, mine, _} = live(sign_in(build_conn(), ann), "/app")
    mine |> form("#new-list-in-#{folder.id}", %{"title" => "Plans"}) |> render_submit()
    plans = Repo.get_by!(Wx.List, title: "Plans")
    refute Repo.get_by(Wx.ListMembership, list_id: plans.id, user_id: bob.id)

    {:ok, view, _} = live(sign_in(build_conn(), bob), "/app/lists/#{plans.id}")
    # Bob has no membership on the list to leave ("Leave List" did nothing in the apps).
    refute has_element?(view, "#leave-list")
    assert view |> element("#leave-list-folder") |> render() =~ "Leave the folder?"
    view |> element("#leave-list-folder") |> render_click()
    assert Repo.get_by!(Wx.FolderMembership, shared_folder_id: folder.id, user_id: bob.id).deleted_at
    assert is_nil(Repo.get!(Wx.List, plans.id).deleted_at)

    # Ann, the folder's owner, deletes rather than leaves.
    {:ok, mine, _} = live(sign_in(build_conn(), ann), "/app/lists/#{plans.id}")
    refute has_element?(mine, "#leave-list-folder")
  end

  test "Share Folder turns a private folder into a shared one and opens its members", %{conn: conn, ann: ann, list: list, path: path} do
    home = private_folder!(ann, "Home")
    file!(ann, list, home)
    {:ok, view, _} = live(conn, path)
    view |> element("#folder-#{home.id} button[phx-click=share_folder]") |> render_click()

    shared = Repo.get_by!(Wx.SharedFolder, title: "Home")
    assert Repo.get!(Wx.PrivateFolder, home.id).deleted_at
    assert Repo.get!(Wx.List, list.id).shared_folder_id == shared.id
    assert view |> element("#folder-members") |> render() =~ "Owner"
    assert render(view) =~ "Only You"
    assert_fresh(view, conn, path, [{"open_folder_sharing", %{"id" => shared.id}}])
  end

  test "a shared folder's sharing sheet: invite people, change a role, remove; members who don't manage it only see", %{conn: conn, ann: ann} do
    bob = user!("bob")
    folder = shared_folder!(ann, "Team")
    {:ok, view, _} = live(conn, "/app")
    view |> element("#folder-#{folder.id} button[phx-click=open_folder_sharing]") |> render_click()

    view |> element("#invite-people-folder") |> render_click()
    view |> element("#invite-people") |> render_submit(%{"emails" => bob.email, "role" => "viewer"})
    m = Repo.get_by!(Wx.FolderMembership, shared_folder_id: folder.id, user_id: bob.id)
    assert m.status == "pending" and m.role == "viewer"
    assert view |> element("#folder-member-#{m.id}") |> render() =~ "Invitation sent · Can view"

    view |> element(~s(#folder-member-#{m.id} button[phx-value-role="editor"])) |> render_click()
    assert Repo.get!(Wx.FolderMembership, m.id).role == "editor"
    assert_fresh(view, conn, "/app", [{"open_folder_sharing", %{"id" => folder.id}}])

    # Bob, once in, sees who's there but can't change it.
    api!(bob, "PUT", "folder_memberships/#{m.id}", %{"revision" => Repo.get!(Wx.FolderMembership, m.id).revision, "status" => "accepted"})
    {:ok, bobs, _} = live(sign_in(build_conn(), bob), "/app")
    render_click(bobs, "open_folder_sharing", %{"id" => folder.id})
    assert bobs |> element("#folder-members") |> render() =~ "ann"
    refute has_element?(bobs, "#folder-members button[phx-click=folder_remove_member]")
    refute has_element?(bobs, "#invite-people-folder")
    assert render(bobs) =~ "2 People" and has_element?(bobs, "#share-leave-folder")

    view |> element("#folder-member-#{m.id} button[phx-click=folder_remove_member]") |> render_click()
    assert Repo.get!(Wx.FolderMembership, m.id).deleted_at
    refute has_element?(view, "#folder-member-#{m.id}")

    view |> element("#invite-people-folder") |> render_click()
    view |> element("#invite-people") |> render_submit(%{"emails" => "nobody@example.com", "role" => "editor"})
    assert render(view) =~ "Emailed an invitation to nobody@example.com."
    refute has_element?(view, "#invite-problems")
  end

  test "move a list into a shared folder and out again, confirming who gains and loses access", %{conn: conn, ann: ann, list: list, path: path} do
    bob = user!("bob")
    team = shared_folder!(ann, "Team", bob)
    {:ok, view, _} = live(conn, path)

    view |> element("form[phx-change=propose_move]") |> render_change(%{"folder" => team.id})
    assert view |> element("#move-list") |> render() =~ "Gains access: bob"
    render_click(view, "cancel_move", %{})
    refute has_element?(view, "#move-list")
    assert is_nil(Repo.get!(Wx.List, list.id).shared_folder_id)

    view |> element("form[phx-change=propose_move]") |> render_change(%{"folder" => team.id})
    view |> element("#confirm-move") |> render_click()
    assert Repo.get!(Wx.List, list.id).shared_folder_id == team.id
    assert inside(ann, team.id) == ["Trip"]
    assert inside(bob, team.id) == ["Trip"]

    view |> element("form[phx-change=propose_move]") |> render_change(%{"folder" => ""})
    assert view |> element("#move-list") |> render() =~ "Loses access: bob"
    view |> element("#confirm-move") |> render_click()
    assert is_nil(Repo.get!(Wx.List, list.id).shared_folder_id)
    assert membership!(ann, list).role == "owner"
    assert "Trip" in top(ann)
    assert_fresh(view, conn, path)
  end

  test "drag lists and folders in the sidebar: reorder each group, into and out of a private folder", %{conn: conn, ann: ann, list: trip, path: path} do
    a = list!(ann, "A")
    b = list!(ann, "B")
    home = private_folder!(ann, "Home")
    assert top(ann) == ["Trip", "A", "B", "Home"]
    {:ok, view, _} = live(conn, path)
    move = fn {kind, id}, {target_kind, target}, edge ->
      render_hook(view, "sidebar_move", %{"kind" => kind, "id" => id, "target_kind" => target_kind, "target" => target, "edge" => edge})
    end

    move.({"list", trip.id}, {"list", b.id}, "after")
    assert top(ann) == ["A", "B", "Trip", "Home"]
    move.({"private_folder", home.id}, {"list", a.id}, "before")
    assert top(ann) == ["Home", "A", "B", "Trip"]

    # Onto a private folder: filed there. Within it: its own order.
    render_hook(view, "sidebar_into_folder", %{"id" => a.id, "folder" => home.id})
    render_hook(view, "sidebar_into_folder", %{"id" => b.id, "folder" => home.id})
    assert inside(ann, home.id) == ["A", "B"]
    move.({"list", b.id}, {"list", a.id}, "before")
    assert inside(ann, home.id) == ["B", "A"]

    # Out of the folder, among the top level.
    move.({"list", a.id}, {"list", trip.id}, "after")
    assert top(ann) == ["Home", "Trip", "A"]
    assert inside(ann, home.id) == ["B"]

    # Lists are draggable rows; the Inbox isn't.
    assert has_element?(view, ~s(#nav-#{a.id}[draggable=true][data-sidebar-group=top]))
    assert has_element?(view, ~s(#nav-#{b.id}[data-sidebar-group="folder:#{home.id}"]))
    refute has_element?(view, ~s(#nav-#{inbox!(ann).id}[draggable]))
    assert_fresh(view, conn, path)

    # Into another folder's lists isn't a place it can go.
    move.({"list", a.id}, {"list", b.id}, "before")
    assert render(view) =~ "It can&#39;t go there."
    assert top(ann) == ["Home", "Trip", "A"]
  end

  test "a shared folder's lists drag in the folder's shared order (everyone's)", %{conn: conn, ann: ann} do
    bob = user!("bob")
    team = shared_folder!(ann, "Team", bob)
    ids = for t <- ~w(One Two Three), do: (l = list!(ann, t); api!(ann, "POST", "lists/#{l.id}/move", %{"membership_id" => Wx.UUIDv7.generate(), "shared_folder_id" => team.id}); l.id)
    assert inside(bob, team.id) == ~w(One Two Three)
    {:ok, view, _} = live(conn, "/app")
    [one, _two, three] = ids
    render_hook(view, "sidebar_move", %{"kind" => "list", "id" => three, "target_kind" => "list", "target" => one, "edge" => "before"})
    assert inside(ann, team.id) == ~w(Three One Two)
    assert inside(bob, team.id) == ~w(Three One Two)
  end

  test "to-dos dropped on Starred, Today or Assigned to me are starred, due today or yours", %{conn: conn, ann: ann, list: list, path: path} do
    [x, y, z] = for t <- ~w(x y z), do: task!(ann, list, t)
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#smart-today[data-smart=today]")

    render_hook(view, "drop_on_smart", %{"id" => x.id, "kind" => "starred"})
    assert reload(x).starred

    # The selection goes together.
    render_click(view, "row_click", %{"id" => y.id, "meta" => true})
    render_click(view, "row_click", %{"id" => z.id, "meta" => true})
    render_hook(view, "drop_on_smart", %{"id" => y.id, "kind" => "today"})
    assert reload(y).due_date == Date.utc_today() and reload(z).due_date == Date.utc_today()

    render_hook(view, "drop_on_smart", %{"id" => z.id, "kind" => "assigned"})
    assert reload(z).assignee_id == ann.id
    assert_fresh(view, conn, path)
  end

  test "Tomorrow (auto) shows after Today only while something open is due tomorrow", %{conn: conn, ann: ann, list: list, path: path} do
    today = Date.utc_today()
    {:ok, view, _} = live(conn, path)
    refute has_element?(view, "#smart-tomorrow")

    # Overdue and today's to-dos stay in Today.
    task!(ann, list, "Late", %{"due_date" => Date.to_iso8601(Date.add(today, -1))})
    task!(ann, list, "Now", %{"due_date" => Date.to_iso8601(today)})
    refute assert_fresh(view, conn, path) =~ ~s(id="smart-tomorrow")

    soon = task!(ann, list, "Soon", %{"due_date" => Date.to_iso8601(Date.add(today, 1))})
    html = assert_fresh(view, conn, path)
    assert html =~ ~s(id="smart-tomorrow")
    # Right after Today, with its count and the calendar-days icon.
    [_, after_today] = String.split(html, ~s(id="smart-today"), parts: 2)
    assert after_today =~ ~r/^[^>]*>.*?<\/a>\s*<a[^>]*id="smart-tomorrow"/s
    assert view |> element("#smart-tomorrow") |> render() =~ "Tomorrow"
    assert view |> element("#smart-tomorrow .wx-count") |> render() =~ "1"
    assert has_element?(view, "#smart-tomorrow .icon-calendar-tomorrow")

    {:ok, tview, _} = live(conn, "/app/smart/tomorrow")
    assert has_element?(tview, "#t-#{soon.id}")
    refute render(tview) =~ "Late"
    refute render(tview) =~ ">Now<"

    # Completed: Tomorrow goes (live equals fresh).
    api!(ann, "PUT", "tasks/#{soon.id}", %{"revision" => reload(soon).revision, "completed" => true})
    refute assert_fresh(view, conn, path) =~ ~s(id="smart-tomorrow")

    # Not done after all, then moved to the day after: it comes back, then goes again.
    api!(ann, "PUT", "tasks/#{soon.id}", %{"revision" => reload(soon).revision, "completed" => false})
    assert assert_fresh(view, conn, path) =~ ~s(id="smart-tomorrow")
    api!(ann, "PUT", "tasks/#{soon.id}", %{"revision" => reload(soon).revision, "due_date" => Date.to_iso8601(Date.add(today, 2))})
    refute assert_fresh(view, conn, path) =~ ~s(id="smart-tomorrow")

    # Show keeps it, empty.
    setting!(ann, "smart_list.tomorrow", "show")
    assert assert_fresh(view, conn, path) =~ ~s(id="smart-tomorrow")
  end

  test "to-dos dropped on Tomorrow are due tomorrow; added in Tomorrow, due tomorrow", %{conn: conn, ann: ann, list: list, path: path} do
    tomorrow = Date.add(Date.utc_today(), 1)
    setting!(ann, "smart_list.tomorrow", "show")
    [x, y] = for t <- ~w(x y), do: task!(ann, list, t)
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#smart-tomorrow[data-smart=tomorrow]")

    render_click(view, "row_click", %{"id" => x.id, "meta" => true})
    render_click(view, "row_click", %{"id" => y.id, "meta" => true})
    render_hook(view, "drop_on_smart", %{"id" => x.id, "kind" => "tomorrow"})
    assert reload(x).due_date == tomorrow and reload(y).due_date == tomorrow
    assert view |> element("#smart-tomorrow .wx-count") |> render() =~ "2"
    assert_fresh(view, conn, path)

    {:ok, tview, _} = live(conn, "/app/smart/tomorrow")
    tview |> form("#add-form", %{"title" => "Pack the car"}) |> render_submit()
    added = Repo.get_by!(Wx.Task, title: "Pack the car")
    assert added.due_date == tomorrow
    assert has_element?(tview, "#t-#{added.id}")
  end
end
