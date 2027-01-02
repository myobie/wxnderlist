defmodule WxWeb.StateOracleTest do
  @moduledoc """
  Pages are a function of state: after live changes (on the page, or from
  another device through the API), an open page shows exactly what a fresh
  load shows. Each test is one finding from the UI audit; see WxWeb.StateOracle.
  """
  use WxWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Ecto.Query
  import Wx.SyncHelpers
  import WxWeb.StateOracle
  alias Wx.Api.Router
  alias Wx.Repo

  defp sign_in(conn, user) do
    token = Wx.Accounts.issue_token(user, "Web")

    conn
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session(:token, token)
    |> Plug.Conn.put_session(:live_socket_id, "token_socket:" <> WxWeb.UserSocket.token_id(token))
  end

  # Another device of `user` (or another person) writes through the API, like the apps.
  # "[ ] title" and Return in the page's end field, as the browser sends it
  # (with the subtask's id and the next field's, which it drew already): the subtask's id.
  defp page_subtask!(view, title) do
    [_, block] = Regex.run(~r/data-block="([^"]+)" data-end="1"/, render(view))
    row = Wx.UUIDv7.generate()
    render_hook(view, "page_line", %{"block" => block, "end" => true, "text" => "[ ] " <> title, "line" => 0, "to" => "subtask", "row" => row, "after_id" => Wx.UUIDv7.generate()})
    row
  end

  defp api!(user, method, path, params) do
    {:ok, _} = Router.call(method, path, params, user)
  end

  setup %{conn: conn} do
    ann = user!("ann")
    list = list!(ann, "Trip")
    milk = task!(ann, list, "Milk")
    %{conn: sign_in(conn, ann), ann: ann, list: list, milk: milk, path: "/app/lists/#{list.id}"}
  end

  test "new to-dos go to the top (the add field is there); the setting can say bottom", %{conn: conn, ann: ann, list: list, path: path} do
    {:ok, view, _} = live(conn, path)
    render_submit(view, "add", %{"title" => "Bread"})
    render_submit(view, "add", %{"title" => "Eggs"})
    order = fn -> Repo.all(from t in Wx.Task, where: t.list_id == ^list.id, order_by: [t.position, t.id], select: t.title) end
    assert order.() == ["Eggs", "Bread", "Milk"]
    api!(ann, "POST", "settings", %{"id" => Wx.UUIDv7.generate(), "key" => "new_todo_position", "value" => "bottom"})
    render_submit(view, "add", %{"title" => "Jam"})
    assert List.last(order.()) == "Jam"
    assert_fresh(view, conn, path, [])
  end

  test "a comment from another device shows in the row and the open to-do", %{conn: conn, ann: ann, milk: milk, path: path} do
    {:ok, view, _} = live(conn, path)
    ui = [{"select", %{"id" => milk.id}}]
    replay(view, ui)
    api!(ann, "POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => milk.id, "text" => "from the phone"})
    html = assert_fresh(view, conn, path <> "?task=#{milk.id}", [])
    assert html =~ ~s(aria-label="1 comment") and html =~ "from the phone"
  end

  test "subtasks from another device show in the row's chip and the open to-do", %{conn: conn, ann: ann, milk: milk, path: path} do
    {:ok, view, _} = live(conn, path)
    replay(view, [{"select", %{"id" => milk.id}}])
    oat = Wx.UUIDv7.generate()
    api!(ann, "POST", "subtasks", %{"id" => oat, "task_id" => milk.id, "title" => "oat", "position" => "a0"})
    api!(ann, "POST", "subtasks", %{"id" => Wx.UUIDv7.generate(), "task_id" => milk.id, "title" => "whole", "position" => "a1", "completed" => true})
    html = assert_fresh(view, conn, path <> "?task=#{milk.id}", [])
    assert html =~ ~s(class="wx-sub-chip") and html =~ "1/2" and html =~ ~s(value="oat")

    # Ticked elsewhere while open.
    s = Repo.get!(Wx.Subtask, oat)
    api!(ann, "PUT", "subtasks/#{oat}", %{"revision" => s.revision, "completed" => true})
    assert assert_fresh(view, conn, path <> "?task=#{milk.id}", []) =~ "2/2"
  end

  describe "mixed lists" do
    defp item!(user, list, title, kind, extra \\ %{}) do
      id = Wx.UUIDv7.generate()
      api!(user, "POST", "tasks", Map.merge(%{"id" => id, "list_id" => list.id, "title" => title, "position" => "a#{rem(System.unique_integer([:positive]), 9) + 1}", "kind" => kind}, extra))
      id
    end

    test "made mixed elsewhere: kinds, pills, a link between items, the open note", %{conn: conn, ann: ann, list: list, path: path} do
      {:ok, view, _} = live(conn, path)
      l = Repo.get!(Wx.List, list.id)
      api!(ann, "PUT", "lists/#{list.id}", %{"revision" => l.revision, "mixed" => true})
      link = item!(ann, list, "Grout colours", "link", %{"url" => "https://www.example.com/grout"})
      note = item!(ann, list, "Measurements", "page")
      api!(ann, "POST", "item_links", %{"id" => Wx.UUIDv7.generate(), "task_id" => note, "other_task_id" => link})
      ui = [{"filter", %{"id" => "pages"}}, {"select", %{"id" => note}}]
      replay(view, ui)
      html = assert_fresh(view, conn, path, ui)
      assert html =~ ~s(phx-click="filter") and html =~ "Pages" and html =~ "aria-label=\"Related items\"" and html =~ "Grout colours"
      refute html =~ ~s(id="t-#{link}")
      html = assert_fresh(view |> tap(&replay(&1, [{"filter", %{"id" => "all"}}])), conn, path, [{"filter", %{"id" => "all"}}, {"select", %{"id" => note}}])
      assert html =~ "example.com" and html =~ ~s(id="t-#{link}")
    end

    test "no pills when every item is the same kind; a chosen filter whose pill went away hides nothing", %{conn: conn, ann: ann, list: list, path: path} do
      {:ok, view, _} = live(conn, path)
      # Only to-dos (Milk): nothing to filter.
      refute assert_fresh(view, conn, path) =~ ~s(phx-click="filter")

      note = item!(ann, list, "Measurements", "page")
      ui = [{"filter", %{"id" => "pages"}}]
      replay(view, ui)
      html = assert_fresh(view, conn, path, ui)
      assert html =~ ~s(phx-click="filter") and html =~ "Measurements"
      refute html =~ ">Milk<"

      # The last note goes, elsewhere: the pills go too, and the to-dos show again.
      api!(ann, "DELETE", "tasks/#{note}", %{"revision" => Repo.get!(Wx.Task, note).revision})
      html = assert_fresh(view, conn, path, ui)
      refute html =~ ~s(phx-click="filter")
      assert html =~ ">Milk<"
    end

    test "smart add on the page: a URL is a link, long text a note (its text is its page), ! stars", %{conn: conn, ann: ann, list: list, path: path} do
      {:ok, view, _} = live(conn, path)
      render_submit(view, "add", %{"title" => "Grout colours https://example.com/grout"})
      render_submit(view, "add", %{"title" => "Measurements\nWall: 3.2 m"})
      render_submit(view, "add", %{"title" => "! Call the tiler"})
      items = Repo.all(from t in Wx.Task, where: t.list_id == ^list.id and t.title != "Milk", order_by: t.id, select: {t.title, t.kind, t.url, t.starred})
      assert items == [{"Grout colours", "link", "https://example.com/grout", false}, {"Measurements", "page", nil, false}, {"Call the tiler", "todo", nil, true}]
      [{_, _, _, _}, _, _] = items
      note = Repo.one!(from t in Wx.Task, where: t.title == "Measurements" and t.list_id == ^list.id)
      assert [%{"kind" => "text", "text" => "Wall: 3.2 m"}] = Wx.Pages.blocks(Wx.Pages.for_task(ann, note.id))
      assert [] = Repo.all(from n in Wx.Note, where: n.task_id == ^note.id)
      assert_fresh(view, conn, path)
    end

    # The row as drawn: "×" first while something's picked, a picked pill marked "*".
    defp pills(html) do
      html |> LazyHTML.from_fragment() |> LazyHTML.query("#pills [data-pill]") |> Enum.map(fn p ->
        case {LazyHTML.attribute(p, "id"), LazyHTML.attribute(p, "aria-pressed")} do
          {["filter-clear"], _} -> "×"
          {_, ["true"]} -> String.trim(LazyHTML.text(p)) <> "*"
          _ -> String.trim(LazyHTML.text(p))
        end
      end)
    end

    test "tags as pills, then the kinds; a picked one alone after a ×, narrowed once more by the other sort", %{conn: conn, ann: ann, list: list, path: path} do
      {:ok, view, _} = live(conn, path)
      # Milk only: nothing to filter. Tagged to-dos: their tags.
      refute assert_fresh(view, conn, path) =~ ~s(phx-click="filter")
      bread = task!(ann, list, "Bread #shop")
      fence = task!(ann, list, "Fence #home")
      ui = [{"filter", %{"id" => "tag:shop"}}]
      replay(view, ui)
      html = assert_fresh(view, conn, path, ui)
      assert pills(html) == ["×", "#shop*"] and html =~ ~s(id="t-#{bread.id}")
      refute html =~ ">Milk<" or html =~ ~s(id="t-#{fence.id}")

      # A page and a link too, one of them tagged: tags, then kinds. #shop's own kinds narrow it once more.
      item!(ann, list, "Measurements", "page")
      link = item!(ann, list, "Tiles #shop", "link", %{"url" => "https://www.example.com/tiles"})
      html = assert_fresh(view, conn, path, ui)
      assert pills(html) == ["×", "#shop*", "To-dos", "Links"]
      # A tag and a kind.
      ui = ui ++ [{"filter", %{"id" => "tag:shop|links"}}]
      view |> element("#pills button", "Links") |> render_click()
      html = assert_fresh(view, conn, path, ui)
      assert pills(html) == ["×", "#shop*", "Links*"] and html =~ ~s(id="t-#{link}")
      refute html =~ ~s(id="t-#{bread.id}")
      # A click on one half leaves the other.
      ui = ui ++ [{"filter", %{"id" => "links"}}]
      view |> element("#pills button", "#shop") |> render_click()
      assert pills(assert_fresh(view, conn, path, ui)) == ["×", "Links*", "#shop"]
      # The × shows everything.
      ui = ui ++ [{"filter", %{"id" => "all"}}]
      view |> element("#filter-clear") |> render_click()
      html = assert_fresh(view, conn, path, ui)
      assert pills(html) == ["#home", "#shop", "To-dos", "Pages", "Links"]
      assert html =~ ">Milk<" and html =~ ~s(id="t-#{fence.id}")
    end

    test "pills count only open items: a completed to-do beside pages isn't a second kind", %{conn: conn, ann: ann, list: list, milk: milk, path: path} do
      item!(ann, list, "Measurements", "page")
      {:ok, view, _} = live(conn, path)
      # Milk (a to-do) and a note: two kinds.
      assert assert_fresh(view, conn, path) =~ ~s(phx-click="filter")
      # Milk completed: only the note is open, so nothing to filter.
      api!(ann, "PUT", "tasks/#{milk.id}", %{"revision" => Repo.get!(Wx.Task, milk.id).revision, "completed" => true})
      refute assert_fresh(view, conn, path) =~ ~s(phx-click="filter")
      # And no "To-dos only" in the list's menu any more.
      refute render(view) =~ "To-dos only"
    end

    test "an open item's list pill follows a rename", %{conn: conn, ann: ann, list: list, milk: milk} do
      path = "/app/smart/all?task=#{milk.id}"
      {:ok, view, _} = live(conn, path)
      api!(ann, "PUT", "lists/#{list.id}", %{"revision" => Repo.get!(Wx.List, list.id).revision, "title" => "Summer trip"})
      assert assert_fresh(view, conn, path) =~ "Open the list Summer trip"
    end

    test "Today has the pills too: its to-dos' tags, a pick narrows the rows, none without tags", %{conn: conn, ann: ann, list: list, milk: milk} do
      path = "/app/smart/today"
      due = %{"due_date" => Date.to_iso8601(Date.utc_today())}
      api!(ann, "PUT", "tasks/#{milk.id}", %{"revision" => Repo.get!(Wx.Task, milk.id).revision} |> Map.merge(due))
      {:ok, view, _} = live(conn, path)
      # Only Milk, no tags: nothing to filter.
      refute assert_fresh(view, conn, path) =~ ~s(phx-click="filter")
      bread = task!(ann, list, "Bread #shop", due)
      fence = task!(ann, list, "Fence #home", due)
      ui = [{"filter", %{"id" => "tag:shop"}}]
      replay(view, ui)
      html = assert_fresh(view, conn, path, ui)
      assert pills(html) == ["×", "#shop*"] and html =~ ~s(id="t-#{bread.id}") and html =~ ~s(id="group-by")
      refute html =~ ">Milk<" or html =~ ~s(id="t-#{fence.id}")
    end
  end

  # The pick is saved: a fresh page shows it without picking it again.
  describe "Group by" do
    # What the ⋯'s Group By shows.
    defp picked_grouping(html) do
      [_, by] = Regex.run(~r{<select name="by" id="list-group">.*?<option value="(\w+)" selected}s, html)
      by
    end

    test "in the ⋯, and a button beside the filters; picked, the rows sit under headings; changes from another device redraw them as a fresh load does",
         %{conn: conn, ann: ann, list: list, milk: milk, path: path} do
      {:ok, view, _} = live(conn, path)
      # Only Milk: nothing to filter, so no row of pills; the ⋯ has Group By.
      html = assert_fresh(view, conn, path)
      assert picked_grouping(html) == "none"
      refute html =~ ~s(id="group-by") or html =~ ~s(phx-click="filter") or html =~ ~s(class="wx-group")
      today = Date.utc_today()
      api!(ann, "PUT", "tasks/#{milk.id}", %{"revision" => Repo.get!(Wx.Task, milk.id).revision, "due_date" => Date.to_iso8601(today)})
      replay(view, [{"group", %{"by" => "date"}}])
      html = assert_fresh(view, conn, path)
      assert picked_grouping(html) == "date" and html =~ ~s(<span class="wx-fold-name">Today</span>)
      # Another device adds one with no date, and one tagged: a No date section, as a fresh load grouped by date shows.
      task!(ann, list, "Bread #shop")
      html = assert_fresh(view, conn, path)
      assert html =~ ~s(<span class="wx-fold-name">No date</span>)
      # A tag to filter by: the row of pills, with what it's grouped by at its end.
      assert html =~ ~s(id="group-by") and html =~ ~s(aria-label="Grouped by date") and html =~ ~s(phx-click="filter")
      # By tag: #shop, then No tag.
      replay(view, [{"group", %{"by" => "tag"}}])
      html = assert_fresh(view, conn, path)
      assert html =~ ~s(aria-label="Grouped by tag") and html =~ ~s(<span class="wx-fold-name">#shop</span>) and html =~ ~s(<span class="wx-fold-name">No tag</span>)
      # Grouped, rows don't reorder by dragging (it would mean another section).
      assert html =~ ~s(data-reorder="false")
    end

    test "by tag, a to-do with two tags is under both (unique row ids); j walks the rows as drawn; completed, it leaves both, as a fresh load draws it",
         %{conn: conn, ann: ann, list: list, milk: milk, path: path} do
      eggs = task!(ann, list, "Eggs #shop #weekend")
      bread = task!(ann, list, "Bread #shop")
      {:ok, view, _} = live(conn, path)
      replay(view, [{"group", %{"by" => "tag"}}])
      html = assert_fresh(view, conn, path)
      heads = Regex.scan(~r{<span class="wx-fold-name">([^<]+)</span>}, html, capture: :all_but_first) |> List.flatten()
      assert heads == ["#shop", "#weekend", "No tag"]
      # Eggs twice (under #shop and #weekend), each row and its checkbox and avatar ids its own.
      assert length(Regex.scan(~r{data-id="#{eggs.id}"}, html)) == 2
      ids = Regex.scan(~r{\sid="((?:t|done|agent)-[^"]+)"}, html, capture: :all_but_first) |> List.flatten()
      assert length(ids) >= 8
      assert ids -- Enum.uniq(ids) == [], "duplicate ids: #{inspect(ids -- Enum.uniq(ids))}"
      # On another page grouped the same: j from nothing goes down the rows as drawn (#shop's, then
      # No tag's Milk; #weekend's Eggs is one already passed), and a selected Eggs shows in both rows.
      drawn = Regex.scan(~r{<li[^>]* data-id="([^"]+)"}, html, capture: :all_but_first) |> List.flatten() |> Enum.uniq()
      assert Enum.sort(Enum.take(drawn, 2)) == Enum.sort([eggs.id, bread.id]) and List.last(drawn) == milk.id
      {:ok, other, _} = live(conn, path)
      for id <- drawn do
        render_hook(other, "key", %{"key" => "j"})
        assert assert_patch(other) =~ id
      end
      render_hook(other, "row_click", %{"id" => eggs.id, "meta" => true, "shift" => false})
      multi = Regex.scan(~r{<li[^>]*class="[^"]*wx-multi[^"]*"[^>]*>}, render(other)) |> List.flatten()
      assert Enum.count(multi, &(&1 =~ ~s(data-id="#{eggs.id}"))) == 2
      # Completed (another device): gone from both sections, and #weekend with it.
      api!(ann, "PUT", "tasks/#{eggs.id}", %{"revision" => Repo.get!(Wx.Task, eggs.id).revision, "completed" => true})
      html = assert_fresh(view, conn, path)
      refute html =~ ~s(<span class="wx-fold-name">#weekend</span>)
      refute html =~ ~s(<li id="t-) <> "0-#{eggs.id}"
    end

    test "Starred groups by list until None is picked; each view keeps its own pick", %{conn: conn, ann: ann, list: list, milk: milk} do
      api!(ann, "PUT", "tasks/#{milk.id}", %{"revision" => Repo.get!(Wx.Task, milk.id).revision, "starred" => true})
      starred = "/app/smart/starred"
      {:ok, view, _} = live(conn, starred)
      html = assert_fresh(view, conn, starred)
      assert picked_grouping(html) == "list" and html =~ ~s(<span class="wx-fold-name">#{list.title}</span>)
      replay(view, [{"group", %{"by" => "none"}}])
      html = assert_fresh(view, conn, starred)
      assert picked_grouping(html) == "none"
      refute html =~ ~s(class="wx-group")
    end

    test "picked on another device, an open page shows it, a list's and a smart list's; another member's page doesn't change",
         %{conn: conn, ann: ann, list: list, milk: milk, path: path} do
      bob = user!("bob")
      share!(ann, list, bob)
      {:ok, bobs, _} = live(sign_in(build_conn(), bob), path)
      {:ok, view, _} = live(conn, path)

      api!(ann, "POST", "list_preferences", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "sort" => "shared", "group_by" => "date"})
      assert picked_grouping(assert_fresh(view, conn, path)) == "date"
      assert picked_grouping(settle(bobs)) == "none"
      # Bob's own pick leaves Ann's.
      replay(bobs, [{"group", %{"by" => "person"}}])
      assert picked_grouping(settle(bobs)) == "person"
      assert picked_grouping(assert_fresh(view, conn, path)) == "date"

      api!(ann, "PUT", "tasks/#{milk.id}", %{"revision" => Repo.get!(Wx.Task, milk.id).revision, "starred" => true})
      starred = "/app/smart/starred"
      {:ok, view, _} = live(conn, starred)
      api!(ann, "POST", "settings", %{"id" => Wx.UUIDv7.generate(), "key" => "group_by.starred", "value" => "none"})
      refute assert_fresh(view, conn, starred) =~ ~s(class="wx-group")
    end

    test "Completed: not grouped at first; its to-dos' tags as pills; by the day they were completed; opened again, one leaves the view",
         %{conn: conn, ann: ann, list: list, milk: milk} do
      path = "/app/smart/completed"
      done = fn task, days_ago ->
        api!(ann, "PUT", "tasks/#{task.id}", %{"revision" => Repo.get!(Wx.Task, task.id).revision, "completed" => true})
        at = DateTime.add(DateTime.utc_now(), -days_ago, :day)
        Repo.update_all(from(t in Wx.Task, where: t.id == ^task.id), set: [completed_at: at])
      end

      heads = fn html -> Regex.scan(~r{<span class="wx-fold-name">([^<]+)</span>}, html, capture: :all_but_first) |> List.flatten() end
      rows = fn html -> Regex.scan(~r{<li[^>]* data-id="([^"]+)"}, html, capture: :all_but_first) |> List.flatten() end

      done.(milk, 0)
      {:ok, view, _} = live(conn, path)
      # No tags: no row of pills; the ⋯ has Group By, on None.
      html = assert_fresh(view, conn, path)
      assert pills(html) == [] and picked_grouping(html) == "none" and heads.(html) == []

      [bread, fence, old] = for {title, days} <- [{"Bread #shop", 1}, {"Fence #home", 3}, {"Eggs #shop", 4}], do: list |> then(&task!(ann, &1, title)) |> tap(&done.(&1, days))
      # An open to-do's tag makes no pill here.
      task!(ann, list, "Soap #bathroom")
      replay(view, [{"group", %{"by" => "completed"}}])
      html = assert_fresh(view, conn, path)
      assert pills(html) == ["#home", "#shop"] and html =~ ~s(aria-label="Grouped by date completed")
      assert heads.(html) == ["Today", "Yesterday", "Previous 7 days"]
      # Newest first, each once, drawn as completed; nothing to drag, and no group takes a drop.
      assert rows.(html) == [milk.id, bread.id, fence.id, old.id]
      assert length(Regex.scan(~r{class="wx-task wx-done}, html)) == 4
      refute has_element?(view, "#rows [draggable=true]") or has_element?(view, "#rows [data-drops=true]") or has_element?(view, "#rows[data-reorder-in-group=true]")
      # A drop sent anyway changes nothing.
      replay(view, [{"group", %{"by" => "tag"}}, {"drop_in_group", %{"items" => [%{"id" => bread.id, "from" => "tag:shop"}], "to" => "tag:home"}}])
      assert Repo.get!(Wx.Task, bread.id).title == "Bread #shop"
      assert heads.(assert_fresh(view, conn, path)) == ["#home", "#shop", "No tag"]
      replay(view, [{"group", %{"by" => "completed"}}])

      # A tag picked narrows it; what's added doesn't get the tag.
      ui = [{"filter", %{"id" => "tag:shop"}}]
      replay(view, ui)
      html = assert_fresh(view, conn, path, ui)
      assert pills(html) == ["×", "#shop*"] and rows.(html) == [bread.id, old.id]
      view |> element("form.wx-add") |> render_submit(%{"title" => "Mop"})
      assert Repo.get_by!(Wx.Task, title: "Mop")

      # Opened again: gone, with its group; the last one with the tag takes the pick with it.
      replay(view, [{"toggle_complete", %{"id" => bread.id}}])
      html = settle(view)
      assert rows.(html) == [old.id] and heads.(html) == ["Previous 7 days"]
      api!(ann, "PUT", "tasks/#{old.id}", %{"revision" => Repo.get!(Wx.Task, old.id).revision, "completed" => false})
      html = settle(view)
      assert pills(html) == ["#home"] and rows.(html) == [milk.id, fence.id]
    end

    test "Completed with a changed search: its pills and groups are of what it finds, and nothing found is empty",
         %{conn: conn, ann: ann, list: list} do
      path = "/app/smart/completed"
      for title <- ["Fence #home", "Paint #home #shop", "Bread #shop"] do
        task = task!(ann, list, title)
        api!(ann, "PUT", "tasks/#{task.id}", %{"revision" => Repo.get!(Wx.Task, task.id).revision, "completed" => true})
      end

      change = &({:ok, _} = Wx.Web.set_setting(ann, "smart_query.completed", &1))
      {:ok, view, _} = live(conn, path)
      change.("?is:completed tag:home")
      replay(view, [{"group", %{"by" => "tag"}}])
      html = assert_fresh(view, conn, path)
      assert html =~ "Fence" and html =~ "Paint" and not (html =~ "Bread")
      assert pills(html) == ["#home", "#shop"]

      ui = [{"filter", %{"id" => "tag:shop"}}]
      replay(view, ui)
      html = assert_fresh(view, conn, path, ui)
      assert pills(html) == ["×", "#shop*"] and html =~ "Paint" and not (html =~ "Fence")

      change.("?is:completed tag:garden")
      html = settle(view)
      assert pills(html) == [] and not (html =~ "Paint")
      assert_fresh(view, conn, path)
    end

    test "a click on a group's heading folds it, another opens it; the list's other groupings stay open",
         %{conn: conn, ann: ann, milk: milk, path: path} do
      {:ok, view, _} = live(conn, path)
      row = ~s(#rows section li[data-id="#{milk.id}"])
      replay(view, [{"group", %{"by" => "date"}}])
      assert has_element?(view, row)
      [section] = Regex.run(~r/<section[^>]*data-section="([^"]+)"(?:(?!<\/section>).)*data-id="#{milk.id}"/s, render(view), capture: :all_but_first)
      heading = ~s(#rows section[data-section="#{section}"] .wx-fold)

      view |> element(heading) |> render_click()
      refute has_element?(view, row)
      assert has_element?(view, heading <> "[aria-expanded=false]")
      # Another grouping of the same list isn't folded, and back in this one it still is.
      replay(view, [{"group", %{"by" => "person"}}])
      assert has_element?(view, row)
      replay(view, [{"group", %{"by" => "date"}}])
      refute has_element?(view, row)
      # A change from another device leaves it folded.
      api!(ann, "PUT", "tasks/#{milk.id}", %{"revision" => Repo.get!(Wx.Task, milk.id).revision, "title" => "Oat milk"})
      settle(view)
      refute has_element?(view, row)

      view |> element(heading) |> render_click()
      assert has_element?(view, row, "Oat milk")
      # Only a section that's drawn folds.
      replay(view, [{"fold_section", %{"section" => "made-up"}}])
      assert has_element?(view, row)
    end

    test "a value the view doesn't offer changes nothing", %{conn: conn, ann: ann, list: list, path: path} do
      {:ok, view, _} = live(conn, path)
      replay(view, [{"group", %{"by" => "list"}}, {"group", %{"by" => "sideways"}}])
      assert Wx.Web.list_preference(ann, list.id) == nil
    end
  end

  describe "the Agents smart list" do
    test "my agents' to-dos by status (Working, Queued); Everyone's adds others' agents; changes from another device redraw it as a fresh load does",
         %{conn: conn, ann: ann, list: list, milk: milk} do
      {:ok, %{agent: claude}} = Wx.Agents.create(ann, "Claude")
      bob = user!("bob")
      share!(ann, list, bob)
      {:ok, %{agent: helper}} = Wx.Agents.create(bob, "Helper")
      for {owner, agent} <- [{ann, claude}, {bob, helper}],
          do: api!(owner, "POST", "list_memberships", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "agent_id" => agent.id, "role" => "editor"})
      assign = fn by, task, to -> api!(by, "PUT", "tasks/#{task.id}", %{"revision" => Repo.get!(Wx.Task, task.id).revision, "assignee_id" => to.id}) end
      assign.(ann, milk, claude)
      bread = task!(ann, list, "Bread")
      assign.(bob, bread, helper)
      path = "/app/smart/agents"
      {:ok, view, _} = live(conn, path)
      html = assert_fresh(view, conn, path)
      assert html =~ ~s(id="agents-mine") and html =~ ~s(aria-label="Grouped by agent status") and html =~ ~s(<span class="wx-fold-name">Queued</span>) and html =~ ">Milk<"
      refute html =~ ">Bread<"
      # Claude answers on Milk (another device): Working.
      api!(claude, "POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => milk.id, "text" => "On it"})
      html = assert_fresh(view, conn, path)
      assert html =~ ~s(<span class="wx-fold-name">Working</span>)
      refute html =~ ~s(<span class="wx-fold-name">Queued</span>)
      # Everyone's: Bob's Helper's Bread too, still waiting.
      ui = [{"agents_scope", %{"scope" => "everyone"}}]
      replay(view, ui)
      html = assert_fresh(view, conn, path, ui)
      assert html =~ ">Bread<" and html =~ ~s(<span class="wx-fold-name">Queued</span>) and html =~ ~s(<span class="wx-fold-name">Working</span>)
      # Handed back to a person: not an agent's any more, so not here.
      assign.(ann, milk, ann)
      html = assert_fresh(view, conn, path, ui)
      refute html =~ ">Milk<"
      # By agent instead.
      ui = ui ++ [{"group", %{"by" => "agent"}}]
      replay(view, ui)
      # Its heading: the agent's name, then whose it is (dimmer; said as "Helper, bob's agent").
      assert assert_fresh(view, conn, path, ui) =~
               ~r(<span class="wx-fold-name">\s*<span class="wx-member">Helper<span class="wx-owner" aria-hidden="true"> bob</span>\s*<span class="wx-sr">, bob&#39;s agent</span>\s*</span>\s*</span>)
    end
  end

  test "the comment box grows with what's typed (a textarea with the GrowingField hook)", %{conn: conn, milk: milk, path: path} do
    {:ok, _view, html} = live(conn, path <> "?task=#{milk.id}")
    assert html =~ ~s(<textarea name="text" id="comment-text") and html =~ ~s(phx-hook="GrowingField")
  end

  test "the command bar: ⌘K, type, ↩ runs the top match on the selection", %{conn: conn, ann: ann, milk: milk, path: path} do
    errands = list!(ann, "Errands")
    {:ok, view, _} = live(conn, path <> "?task=#{milk.id}")
    html = render_hook(view, "key", %{"key" => "command_bar"})
    assert html =~ ~s(aria-label="Command bar") and html =~ "Complete “Milk”"
    html = render_change(view, "cmd_query", %{"q" => "due tom"})
    assert html =~ "Due tomorrow"
    render_submit(view, "cmd_run", %{})
    # The test browser's zone is UTC (tz_offset 0).
    assert Repo.get!(Wx.Task, milk.id).due_date == Date.add(Date.utc_today(), 1)
    refute render(view) =~ ~s(aria-label="Command bar")

    # Move to… drills in: its choices are the lists, filtered by what's typed; ⌫ in
    # the empty field (or Esc) goes back out.
    render_hook(view, "key", %{"key" => "command_bar"})
    html = render_click(view, "cmd_run", %{"id" => "command:drill:move"})
    assert html =~ ~s(aria-label="Command bar") and html =~ ~s(phx-value-id="command:move:#{errands.id}")
    refute html =~ "Complete “Milk”"
    assert render_click(view, "cmd_key", %{"key" => "Backspace"}) =~ "Complete “Milk”"
    render_click(view, "cmd_run", %{"id" => "command:drill:move"})
    render_change(view, "cmd_query", %{"q" => "err"})
    render_submit(view, "cmd_run", %{})
    assert Repo.get!(Wx.Task, milk.id).list_id == errands.id

    # "Moved to Errands" is only here, for a few seconds: followed, it's gone.
    view |> element("#moved") |> render_click()
    assert_patch(view, "/app/lists/#{errands.id}?task=#{milk.id}")

    render_hook(view, "key", %{"key" => "command_bar"})
    render_click(view, "cmd_run", %{"id" => "command:theme:Everforest"})
    html = assert_fresh(view, conn, "/app/lists/#{errands.id}?task=#{milk.id}")
    assert html =~ "--bg-base: #{Wx.ColorSystem.resolve(Wx.Theme.get("Everforest").light)["bg.base"]}"
    # Classic's font (rounded) stays: choosing a theme doesn't change it (Everforest's is serif).
    assert html =~ "--font: #{Wx.Theme.fonts()["rounded"]};"

    # Appearance… and Font… drill in (the current one marked ✓); a choice writes the setting.
    render_hook(view, "key", %{"key" => "command_bar"})
    html = render_click(view, "cmd_run", %{"id" => "command:drill:appearance"})
    assert html =~ ~s(phx-value-id="command:appearance:dark")
    render_click(view, "cmd_run", %{"id" => "command:appearance:dark"})
    render_hook(view, "key", %{"key" => "command_bar"})
    render_change(view, "cmd_query", %{"q" => "font mono"})
    render_submit(view, "cmd_run", %{})
    html = assert_fresh(view, conn, "/app/lists/#{errands.id}?task=#{milk.id}")
    assert html =~ "--font: #{Wx.Theme.fonts()["mono"]};"
    assert Wx.Web.setting(ann, "appearance", nil) == "dark"
  end

  test "⌘K searches too: lists and items after the commands; ↩ opens them", %{conn: conn, ann: ann, list: list, path: path} do
    errands = list!(ann, "Errands")
    stamps = task!(ann, errands, "Buy stamps")
    {:ok, view, _} = live(conn, path)
    render_hook(view, "key", %{"key" => "command_bar"})
    html = render_change(view, "cmd_query", %{"q" => "errands"})
    assert html =~ ~s(phx-value-id="list:#{errands.id}")
    render_submit(view, "cmd_run", %{})
    assert_patch(view, "/app/lists/#{errands.id}")

    render_hook(view, "key", %{"key" => "command_bar"})
    html = render_change(view, "cmd_query", %{"q" => "stamps"})
    assert html =~ ~s(phx-value-id="item:#{stamps.id}") and html =~ "Show all results"
    render_click(view, "cmd_run", %{"id" => "item:#{stamps.id}"})
    assert_patch(view, "/app/lists/#{errands.id}?task=#{stamps.id}")
    _ = list
  end

  test "⌘K's empty bar: Add to the open list, Go to; the last row adds what's typed, ⌥↩ to another list", %{conn: conn, ann: ann, list: list, path: path} do
    errands = list!(ann, "Errands")
    {:ok, view, _} = live(conn, path)
    html = render_hook(view, "key", %{"key" => "command_bar"})
    assert html =~ "Add to #{list.title}" and html =~ ">Go to<" and html =~ ~s(phx-value-id="command:add-file")

    # Typed, the last row adds it as a to-do, its dates read from the words.
    html = render_change(view, "cmd_query", %{"q" => "Buy stamps tomorrow"})
    assert html =~ ~s(phx-value-id="add:Buy stamps tomorrow")
    render_click(view, "cmd_run", %{"id" => "add:Buy stamps tomorrow"})
    stamps = Repo.get_by!(Wx.Task, title: "Buy stamps")
    assert stamps.list_id == list.id and stamps.due_date == Date.add(Date.utc_today(), 1)

    # ⌥↩ on it picks the list instead.
    render_hook(view, "key", %{"key" => "command_bar"})
    html = render_change(view, "cmd_query", %{"q" => "Post the letter"})
    last = length(Regex.scan(~r/role="option"/, html)) - 1
    for _ <- 1..last//1, do: render_click(view, "cmd_key", %{"key" => "ArrowDown"})
    html = render_click(view, "cmd_key", %{"key" => "Enter", "altKey" => true})
    assert html =~ ~s(phx-value-id="command:addto:#{errands.id}")
    render_click(view, "cmd_run", %{"id" => "command:addto:#{errands.id}"})
    assert Repo.get_by!(Wx.Task, title: "Post the letter").list_id == errands.id
  end

  test "the web's own commands: new to-do and list, go to, completed, settings; / opens the bar", %{conn: conn, ann: ann, milk: milk, path: path} do
    {:ok, view, _} = live(conn, path)
    # "/" opens the bar (search lives there, as on the Mac).
    html = render_hook(view, "key", %{"key" => "/"})
    assert html =~ ~s(aria-label="Command bar")
    assert html =~ ~s(phx-value-id="command:new-todo") and html =~ ~s(phx-value-id="command:new-list") and html =~ "Go to Today"

    # Typing filters; ↩ runs the top match.
    html = render_change(view, "cmd_query", %{"q" => "go tod"})
    assert html =~ "Go to Today"
    refute html =~ "Go to Starred"
    render_submit(view, "cmd_run", %{})
    assert_patch(view, "/app/smart/today")
    refute render(view) =~ ~s(aria-label="Command bar")

    # "Go to Inbox" only shows away from the Inbox.
    render_hook(view, "key", %{"key" => "command_bar"})
    assert render_change(view, "cmd_query", %{"q" => "go to"}) =~ "Go to Inbox"

    # New list: focus the field in the sidebar's New List menu.
    render_click(view, "cmd_run", %{"id" => "command:new-list"})
    assert_push_event(view, "focus", %{selector: "#new-list-form input"})

    # Show completed to-dos, from the bar: an open page equals a fresh one with the same step.
    api!(ann, "PUT", "tasks/#{milk.id}", %{"revision" => Repo.get!(Wx.Task, milk.id).revision, "completed" => true})
    {:ok, view, _} = live(conn, path)
    ui = [{"cmd_run", %{"id" => "command:completed"}}]
    replay(view, ui)
    html = assert_fresh(view, conn, path, ui)
    assert html =~ ~r/class="wx-show-completed"[^>]*aria-expanded="true"/ and html =~ ~s(id="t-#{milk.id}")

    render_click(view, "cmd_run", %{"id" => "command:settings"})
    assert_patch(view, "/app/settings")
  end

  test "the Mac's layout: sidebar foot, the add field's + menu, the detail card", %{conn: conn, ann: ann, list: list, milk: milk, path: path} do
    {:ok, view, html} = live(conn, path)
    # No search field in the sidebar; + New List (a list or a folder), ⌘K (Ctrl+K elsewhere) and ? at its foot.
    refute html =~ ~s(class="wx-search")
    assert html =~ ~s(class="wx-side-foot") and html =~ ~s(id="new-list-form") and html =~ ~s(id="new-folder-form")
    assert has_element?(view, ".wx-side-foot .wx-mod-mac .icon-command-16")
    assert html =~ ~s(<span class="wx-mod-other">Ctrl+</span>K)
    # Every list: the + opens a menu (Photo, Take Photo, Choose File) over the hidden file input.
    assert html =~ ~s(class="wx-add-menu-button") and html =~ ~s(id="add-menu") and html =~ "data-page" and html =~ "wx-file-input"
    assert html =~ "Add a to-do, page, link, or file"

    # An older app asking for "to-dos only" changes nothing: the menu stays.
    l = Repo.get!(Wx.List, list.id)
    api!(ann, "PUT", "lists/#{list.id}", %{"revision" => l.revision, "mixed" => false})
    html = assert_fresh(view, conn, path)
    assert html =~ ~s(class="wx-add-menu-button") and html =~ "wx-file-input"

    # The open to-do: a card, its comment box and ⋯ menu at the bottom.
    ui = [{"select", %{"id" => milk.id}}]
    replay(view, ui)
    html = assert_fresh(view, conn, path <> "?task=#{milk.id}")
    assert html =~ ~s(class="wx-card") and html =~ ~s(class="wx-card-foot")
    assert html =~ "Write something here" and html =~ "Created by"

    # A folder made from the New List menu still works.
    render_submit(view, "new_folder", %{"title" => "Home"})
    assert Repo.exists?(from f in Wx.PrivateFolder, where: f.title == "Home")
  end

  test "presence: someone else opens the list and an item; the header and the row show it", %{conn: conn, ann: ann, list: list, milk: milk, path: path} do
    bob = user!("bob")
    share!(ann, list, bob)
    {:ok, view, _} = live(conn, path)
    # Bob's copy of the list (an app's channel would track the same way).
    topic = Wx.Presence.topic(list.id)
    # Before: bob is on the list, without a ring.
    html = assert_fresh(view, conn, path)
    assert html =~ ~s(aria-label="People on this list") and html =~ ~s(class="wx-here" title="bob")

    {:ok, _} = Wx.Presence.track(self(), topic, bob.id, %{open: nil, idle: false})
    html = assert_fresh(view, conn, path)
    assert html =~ ~s(class="wx-here wx-active") and html =~ "bob is here"
    refute html =~ "wx-here-capsule"

    # Idle: a yellow ring instead.
    {:ok, _} = Wx.Presence.update(self(), topic, bob.id, %{open: nil, idle: true})
    html = assert_fresh(view, conn, path)
    assert html =~ ~s(class="wx-here wx-idle") and html =~ "bob is here (idle)"

    {:ok, _} = Wx.Presence.update(self(), topic, bob.id, %{open: milk.id, idle: false})
    html = assert_fresh(view, conn, path)
    assert html =~ "wx-here-capsule" and html =~ "bob has it open"

    # Leaving, the capsule fades away for a moment (Wx.PresenceTimeline); then it's gone, as on a fresh load.
    Wx.Presence.untrack(self(), topic, bob.id)
    Process.sleep(500)
    html = assert_fresh(view, conn, path)
    refute html =~ "wx-here-capsule"
    refute html =~ "bob is here"
    assert html =~ ~s(class="wx-here" title="bob")
  end

  test "presence: a page opened on a list that isn't yours never shows you there", %{list: list} do
    eve = user!("eve")
    {:ok, view, _} = live(sign_in(Phoenix.ConnTest.build_conn(), eve), "/app/lists/#{list.id}")
    render(view)
    assert Wx.Presence.list(Wx.Presence.topic(list.id)) == %{}
  end

  test "invite links: Make link, then anyone with it can join, as a role; reset; turned off; the page equals a fresh load", %{conn: conn, list: list, path: path} do
    {:ok, view, _} = live(conn, path)
    ui = [{"open_sharing", %{}}]
    assert render_click(view, "open_sharing", %{}) =~ "Only people you invite can join."
    html = view |> element("#make-link-#{list.id}") |> render_click()
    assert html =~ "Anyone with the link can join." and html =~ "Copy link"
    link = Wx.InviteLinks.json(Repo.one!(from l in Wx.InviteLink, where: l.list_id == ^list.id and is_nil(l.revoked_at)))
    assert link.role == "viewer" and html =~ "/join/" <> link.token
    render_change(view, "link_role", %{"link" => link.id, "role" => "commenter"})
    assert assert_fresh(view, conn, path, ui) =~ ~s(value="commenter" selected)
    render_click(view, "make_link", %{"key" => "list_id", "id" => list.id, "role" => "commenter"})
    reset = Wx.InviteLinks.json(Repo.one!(from l in Wx.InviteLink, where: l.list_id == ^list.id and is_nil(l.revoked_at)))
    assert reset.token != link.token and reset.role == "commenter"
    html = assert_fresh(view, conn, path, ui)
    assert html =~ reset.token and not (html =~ link.token)
    view |> element("#turn-off-link-#{list.id}") |> render_click()
    html = assert_fresh(view, conn, path, ui)
    assert html =~ "Only people you invite can join." and not (html =~ "/join/")
  end

  test "a link's preview: arriving while it's open draws what a fresh load draws", %{conn: conn, ann: ann, list: list, path: path} do
    l = Repo.get!(Wx.List, list.id)
    api!(ann, "PUT", "lists/#{list.id}", %{"revision" => l.revision, "mixed" => true})
    url = "https://example.com/preview-#{System.unique_integer([:positive])}"
    link = item!(ann, list, "Grout colours", "link", %{"url" => url})
    {:ok, view, _} = live(conn, path)
    ui = [{"select", %{"id" => link}}]
    refute view |> replay(ui) |> render() =~ "wx-link-preview"
    Wx.LinkPreview.put(url, %{title: "Grout & tile colours", image: "https://cdn.example.com/g.jpg"})
    send(view.pid, {:link_preview, url})
    html = assert_fresh(view, conn, path, ui)
    assert html =~ ~s(src="https://cdn.example.com/g.jpg")
    assert html =~ "Grout &amp; tile colours"
  end

  test "Invite People suggests people from your other lists; inviting them moves them to the people", %{conn: conn, ann: ann, list: list, path: path} do
    bob = user!("bob")
    home = list!(ann, "Home")
    share!(ann, home, bob)
    {:ok, view, _} = live(conn, path)
    ui = [{"open_sharing", %{}}, {"open_invite", %{"kind" => "list"}}]
    html = view |> replay(ui) |> render()
    assert html =~ ~s(aria-label="Add bob") and html =~ "in Home"
    render_submit(view, "invite_people", %{"emails" => "", "people" => [bob.email], "role" => "editor"})
    assert [%{status: "pending"}] = Repo.all(from m in Wx.ListMembership, where: m.list_id == ^list.id and m.user_id == ^bob.id)
    html = assert_fresh(view, conn, path, [{"open_sharing", %{}}])
    assert html =~ "Invitation sent · Can edit"
    refute view |> replay([{"open_invite", %{"kind" => "list"}}]) |> render() =~ ~s(aria-label="Add bob")
  end

  test "Invite People: an address nobody uses is emailed a link of its own; the others are invited", %{conn: conn, list: list, path: path} do
    cy = user!("cy")
    {:ok, view, _} = live(conn, path)
    replay(view, [{"open_sharing", %{}}, {"open_invite", %{"kind" => "list"}}])
    html = render_submit(view, "invite_people", %{"emails" => "nobody@example.com, #{cy.email}", "role" => "viewer"})
    assert html =~ "Emailed an invitation to nobody@example.com."
    refute html =~ "Nobody uses"
    assert [%{role: "viewer", email: "nobody@example.com", used_at: nil}] = Repo.all(from l in Wx.InviteLink, where: l.list_id == ^list.id and not is_nil(l.email))
    assert [%{role: "viewer", status: "pending"}] = Repo.all(from m in Wx.ListMembership, where: m.list_id == ^list.id and m.user_id == ^cy.id)
  end

  test "invite links changed on another device redraw an open sharing panel", %{conn: conn, ann: ann, list: list, path: path} do
    {:ok, view, _} = live(conn, path)
    render_click(view, "open_sharing", %{})
    {:ok, %{link: link}} = Router.call("POST", "invite_links", %{"list_id" => list.id}, ann)
    assert assert_fresh(view, conn, path, [{"open_sharing", %{}}]) =~ link.token
    {:ok, _} = Router.call("PUT", "invite_links/#{link.id}", %{"role" => "commenter"}, ann)
    assert assert_fresh(view, conn, path, [{"open_sharing", %{}}]) =~ ~s(value="commenter" selected)
    {:ok, _} = Router.call("DELETE", "invite_links/#{link.id}", %{}, ann)
    assert assert_fresh(view, conn, path, [{"open_sharing", %{}}]) =~ "Only people you invite can join."
  end

  test "opening an invite link: signed out, sign in first; signed in, asked, then join and land in the list", %{ann: ann, list: list} do
    {:ok, %{link: link}} = Router.call("POST", "invite_links", %{"list_id" => list.id}, ann)
    bob = user!("bob")
    # Signed out: to sign-in, remembering the link.
    out = get(Phoenix.ConnTest.build_conn(), "/join/#{link.token}")
    assert redirected_to(out) == "/sign_in"
    assert get_session(out, :join_token) == link.token
    # Signed in: asked first (WxWeb.ConfirmLinksTest); the button joins, and lands in the list.
    asked = sign_in(Phoenix.ConnTest.build_conn(), bob) |> get("/join/#{link.token}")
    assert html_response(asked, 200) =~ ~s(id="join")
    signed_in = sign_in(Phoenix.ConnTest.build_conn(), bob) |> post("/join/#{link.token}")
    assert redirected_to(signed_in) == "/app/lists/#{list.id}"
    assert [%{status: "accepted", role: "editor"}] = Repo.all(from m in Wx.ListMembership, where: m.list_id == ^list.id and m.user_id == ^bob.id)
    # A link that's been turned off.
    {:ok, _} = Router.call("DELETE", "invite_links/#{link.id}", %{}, ann)
    stale = sign_in(Phoenix.ConnTest.build_conn(), user!("cat")) |> get("/join/#{link.token}")
    assert redirected_to(stale) == "/app"
  end

  test "a note checklist is Markdown, not subtasks: the row shows no chip", %{conn: conn, ann: ann, milk: milk, path: path} do
    {:ok, view, _} = live(conn, path)
    {:ok, _} = Wx.Notes.add(ann, milk.id, "- [ ] oat\n- [x] whole")
    refute assert_fresh(view, conn, path) =~ "wx-sub-chip"
  end

  test "an old note row never draws on the open page, even when another device edits it", %{conn: conn, ann: ann, milk: milk, path: path} do
    {:ok, note} = Wx.Notes.add(ann, milk.id, "# Kinds\n- [ ] oat")
    {:ok, view, _} = live(conn, path <> "?task=#{milk.id}")
    {:ok, _} = Wx.Notes.set_text(ann, note.id, "# Kinds\n- [x] oat\nsee the shop")
    html = assert_fresh(view, conn, path <> "?task=#{milk.id}", [])
    refute html =~ "Kinds" or html =~ "see the shop" or html =~ "page-note-"
  end

  test "adding and ticking subtasks on the page equals a fresh load", %{conn: conn, milk: milk, path: path} do
    {:ok, view, _} = live(conn, path <> "?task=#{milk.id}")
    # As the browser makes them (assets/js/page.js), drawn there first with the ids it sends:
    # "[ ] oat" and Return in the end field, Return after "whole", then leaving the empty next one.
    oat_id = page_subtask!(view, "oat")
    next = Wx.UUIDv7.generate()
    render_hook(view, "page_subtask_return", %{"id" => oat_id, "title" => "oat", "next" => next})
    after_whole = Wx.UUIDv7.generate()
    render_hook(view, "page_subtask_return", %{"id" => next, "title" => "whole", "next" => after_whole})
    assert has_element?(view, "#page-sub-title-#{after_whole}")
    render_blur(element(view, "#page-sub-title-#{after_whole}"), %{"id" => after_whole, "value" => ""})
    refute has_element?(view, "#page-sub-title-#{after_whole}")
    [oat, whole] = Repo.all(from s in Wx.Subtask, where: s.task_id == ^milk.id, order_by: [s.position, s.id])
    assert {oat.title, whole.title} == {"oat", "whole"}
    render_click(view, "toggle_subtask", %{"id" => oat.id})
    html = assert_fresh(view, conn, path <> "?task=#{milk.id}", [])
    assert html =~ "1/2"
  end

  test "adding and removing links on the page equals a fresh load; one from elsewhere shows too", %{conn: conn, ann: ann, milk: milk, path: path} do
    {:ok, view, _} = live(conn, path <> "?task=#{milk.id}")
    render_submit(view, "add_link", %{"url" => "mailto:juno@example.com"})
    {:ok, _} = Wx.Api.Router.call("POST", "links", %{"id" => Wx.UUIDv7.generate(), "task_id" => milk.id, "url" => "message://%3Cicons@example.com%3E", "title" => "Juno: Icons", "position" => Wx.FractionalIndex.key_between!(nil, nil)}, ann)
    [mail, icons] = Repo.all(from l in Wx.Link, where: l.task_id == ^milk.id, order_by: [l.position, l.id])
    assert {mail.url, icons.title} == {"mailto:juno@example.com", "Juno: Icons"}
    html = assert_fresh(view, conn, path <> "?task=#{milk.id}", [])
    assert html =~ "Juno: Icons" and html =~ "juno@example.com" and html =~ ~s(aria-label="2 links")
    render_click(view, "remove_link", %{"id" => mail.id})
    html = assert_fresh(view, conn, path <> "?task=#{milk.id}", [])
    refute html =~ "juno@example.com"
    assert html =~ ~s(aria-label="1 link")
  end

  test "Tab nests the selected to-do under the one above", %{conn: conn, ann: ann, list: list, milk: milk, path: path} do
    bread = task!(ann, list, "Bread")
    {:ok, view, _} = live(conn, path <> "?task=#{bread.id}")
    render_hook(view, "key", %{"key" => "Tab"})
    assert Repo.get!(Wx.Task, bread.id).deleted_at
    assert [%{title: "Bread", id: sub}] = Repo.all(from s in Wx.Subtask, where: s.task_id == ^milk.id)
    # On Milk's page, where one typed there would be.
    assert [%{"kind" => "subtask", "ref" => ^sub}] = Wx.Pages.blocks(Wx.Pages.for_task(ann, milk.id))
    assert assert_fresh(view, conn, path <> "?task=#{bread.id}") =~ "0/1"
    # A to-do with subtasks can't be nested.
    _eggs = task!(ann, list, "Eggs")
    {:ok, view, _} = live(conn, path <> "?task=#{milk.id}")
    render_hook(view, "key", %{"key" => "Tab"})
    refute Repo.get!(Wx.Task, milk.id).deleted_at
  end

  test "a rename of yourself elsewhere shows in the sidebar", %{conn: conn, ann: ann, path: path} do
    {:ok, view, _} = live(conn, path)
    user = Repo.get!(Wx.User, ann.id)
    api!(user, "PUT", "users/#{ann.id}", %{"revision" => user.revision, "name" => "Annie"})
    assert assert_fresh(view, conn, path) =~ "Annie"
  end

  test "the sharing panel follows invitations and acceptances", %{conn: conn, ann: ann, list: list, path: path} do
    bob = user!("bob")
    {:ok, view, _} = live(conn, path)
    ui = [{"open_sharing", %{}}]
    replay(view, ui)
    {:ok, %{value: m}} = Wx.Memberships.invite(ann, %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "email" => bob.email})
    Wx.Api.Broadcast.changes(%Wx.Sync.Result{changes: [], users: [ann.id]})
    assert assert_fresh(view, conn, path, ui) =~ "Invitation sent"
    api!(bob, "PUT", "list_memberships/#{m.id}", %{"revision" => Repo.get!(Wx.ListMembership, m.id).revision, "status" => "accepted"})
    refute assert_fresh(view, conn, path, ui) =~ "Invitation sent"
  end

  test "an agent added to the list leaves Invite People's suggestions", %{conn: conn, ann: ann, path: path} do
    {:ok, %{agent: agent}} = Wx.Agents.create(ann, "Helper")
    {:ok, view, _} = live(conn, path)
    sheet = [{"open_sharing", %{}}]
    invite = sheet ++ [{"open_invite", %{"kind" => "list"}}]
    replay(view, invite)
    assert render(view) =~ ~s(name="agents[]" value="#{agent.id}")
    # Inviting closes Invite People: the sheet shows Helper, and opening it again no longer offers them.
    render_submit(view, "invite_people", %{"agents" => [agent.id], "role" => "editor"})
    assert assert_fresh(view, conn, path, sheet) =~ "Helper"
    render_click(view, "open_invite", %{"kind" => "list"})
    refute assert_fresh(view, conn, path, invite) =~ ~s(name="agents[]")
  end

  test "the activity panel follows what others do while it's open", %{conn: conn, ann: ann, list: list, milk: milk, path: path} do
    bob = user!("bob")
    share!(ann, list, bob)
    {:ok, view, _} = live(conn, path)
    ui = [{"open_activity", %{}}]
    replay(view, ui)
    api!(bob, "POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => milk.id, "text" => "on my way"})
    assert assert_fresh(view, conn, path, ui) =~ "on my way"
  end

  test "the title field writes only a change from where editing began", %{conn: conn, ann: ann, milk: milk, path: path} do
    {:ok, view, _} = live(conn, path <> "?task=#{milk.id}")
    revision = fn -> Repo.get!(Wx.Task, milk.id).revision end
    before = revision.()

    # Focus and leave without typing: nothing is written.
    render_focus(view, "begin_title", %{})
    render_blur(element(view, "textarea.wx-title-input"), %{"value" => "Milk"})
    assert revision.() == before

    # Renamed on another device while the field has focus: leaving it doesn't put the old title back.
    render_focus(view, "begin_title", %{})
    api!(ann, "PUT", "tasks/#{milk.id}", %{"revision" => revision.(), "title" => "Oat milk"})
    render_blur(element(view, "textarea.wx-title-input"), %{"value" => "Milk"})
    assert Repo.get!(Wx.Task, milk.id).title == "Oat milk"

    # A real edit is written.
    render_focus(view, "begin_title", %{})
    render_blur(element(view, "textarea.wx-title-input"), %{"value" => "Almond milk"})
    assert Repo.get!(Wx.Task, milk.id).title == "Almond milk"
    assert_fresh(view, conn, path <> "?task=#{milk.id}", [])
  end

  test "a subtask field writes only a change from where editing began", %{conn: conn, ann: ann, milk: milk, path: path} do
    {:ok, view, _} = live(conn, path <> "?task=#{milk.id}")
    page_subtask!(view, "oat")
    sub = Repo.one!(from s in Wx.Subtask, where: s.task_id == ^milk.id)
    field = fn -> element(view, ~s(input[aria-label="Subtask"][phx-value-id="#{sub.id}"])) end

    # Renamed on another device while the field has focus: leaving it doesn't put the old title back.
    render_focus(field.(), %{"id" => sub.id})
    api!(ann, "PUT", "subtasks/#{sub.id}", %{"revision" => Repo.get!(Wx.Subtask, sub.id).revision, "title" => "oat (2 l)"})
    render_blur(field.(), %{"id" => sub.id, "value" => "oat"})
    assert Repo.get!(Wx.Subtask, sub.id).title == "oat (2 l)"

    # A real edit is written.
    render_focus(field.(), %{"id" => sub.id})
    render_blur(field.(), %{"id" => sub.id, "value" => "whole"})
    assert Repo.get!(Wx.Subtask, sub.id).title == "whole"
    assert_fresh(view, conn, path <> "?task=#{milk.id}", [])
  end

  test "an open history follows its to-do", %{conn: conn, ann: ann, milk: milk, path: path} do
    {:ok, view, _} = live(conn, path <> "?task=#{milk.id}")
    ui = [{"show_history", %{"kind" => "task"}}]
    replay(view, ui)
    api!(ann, "PUT", "tasks/#{milk.id}", %{"revision" => Repo.get!(Wx.Task, milk.id).revision, "title" => "Oat milk"})
    assert assert_fresh(view, conn, path <> "?task=#{milk.id}", ui) =~ "Oat milk"
  end

  test "selected to-dos deleted elsewhere drop out of the selection", %{conn: conn, ann: ann, list: list, milk: milk, path: path} do
    eggs = task!(ann, list, "Eggs")
    {:ok, view, _} = live(conn, path)
    ui = [{"row_click", %{"id" => milk.id, "meta" => true}}, {"row_click", %{"id" => eggs.id, "meta" => true}}]
    replay(view, ui)
    assert render(view) =~ "2 selected"
    api!(ann, "DELETE", "tasks/#{eggs.id}", %{"revision" => Repo.get!(Wx.Task, eggs.id).revision})
    html = assert_fresh(view, conn, path, ui)
    # One left: the bulk bar (two or more) goes away.
    refute html =~ "2 selected"
  end

  test "a selection doesn't follow you to another list", %{conn: conn, ann: ann, list: list, milk: milk, path: path} do
    other = list!(ann, "Elsewhere")
    eggs = task!(ann, list, "Eggs")
    {:ok, view, _} = live(conn, path)
    render_click(view, "row_click", %{"id" => milk.id, "meta" => true})
    render_click(view, "row_click", %{"id" => eggs.id, "meta" => true})
    assert render(view) =~ "2 selected"
    render_patch(view, "/app/lists/#{other.id}")
    refute has_element?(view, ".wx-bulk")
  end

  test "the sharing panel closes when its list is deleted elsewhere", %{conn: conn, ann: ann, list: list, path: path} do
    {:ok, view, _} = live(conn, path)
    render_click(view, "open_sharing", %{})
    assert render(view) =~ ~s(<p class="wx-share-subject">Trip</p>)
    api!(ann, "DELETE", "lists/#{list.id}", %{"revision" => Repo.get!(Wx.List, list.id).revision})
    refute settle(view) =~ "wx-share-sheet"
  end

  test "the When popover after a collaborator moves the due date draws what a fresh load does", %{conn: conn, ann: ann, list: list, milk: milk} do
    bob = user!("bob")
    share!(ann, list, bob)
    due = Date.add(Date.utc_today(), 10)
    api!(ann, "PUT", "tasks/#{milk.id}", %{"revision" => Repo.get!(Wx.Task, milk.id).revision, "due_date" => Date.to_iso8601(due)})
    path = "/app/lists/#{list.id}?task=#{milk.id}"
    {:ok, view, _} = live(conn, path)
    ui = []
    render_click(view, "when_remind_switch", %{})
    render_click(view, "when_offset", %{"offset" => "-1"})
    render_click(view, "when_time", %{"time" => "18:00"})
    moved = Date.add(due, 7)
    api!(bob, "PUT", "tasks/#{milk.id}", %{"revision" => Repo.get!(Wx.Task, milk.id).revision, "due_date" => Date.to_iso8601(moved)})
    html = assert_fresh(view, conn, path, ui)
    assert html =~ "1 day before at 18:00"
    assert html =~ ~s(data-day="#{moved}")
  end

  test "a failed write redraws the control from state", %{ann: ann, list: list, milk: milk} do
    viewer = user!("vic")
    share!(ann, list, viewer, "viewer")
    conn = sign_in(build_conn(), viewer)
    path = "/app/lists/#{list.id}"
    {:ok, view, _} = live(conn, path)
    ui = [{"toggle_complete", %{"id" => milk.id}}]
    html = render_click(view, "toggle_complete", %{"id" => milk.id})
    refute Repo.get!(Wx.Task, milk.id).completed
    # The checkbox is drawn anew (a new id), unchecked, so the browser's click doesn't stick.
    assert html =~ ~s(id="done-#{milk.id}-1")
    refute html =~ ~r/id="done-#{milk.id}-1"[^>]*checked/
    # The same click on a fresh page: the same error, the same unchecked box.
    assert_fresh(view, conn, path, ui)
  end

  test "due labels use the browser's day, not the server's", %{ann: ann, list: list} do
    offset = 14 * 60
    local = DateTime.utc_now() |> DateTime.add(offset * 60) |> DateTime.to_date()
    task!(ann, list, "Local today", %{"due_date" => Date.to_iso8601(local)})
    conn = build_conn() |> sign_in(ann) |> put_connect_params(%{"tz_offset" => offset})
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    html = render(view)
    assert html =~ "Today"
    refute html =~ "wx-overdue"
  end

  test "the sidebar's smart lists follow the settings", %{conn: conn, ann: ann, list: list, path: path} do
    task!(ann, list, "Starred one", %{"starred" => true})
    {:ok, view, _} = live(conn, path)
    assert render(view) =~ "/app/smart/starred"
    api!(ann, "POST", "settings", %{"id" => Wx.UUIDv7.generate(), "key" => "smart_list.starred", "value" => "hide"})
    refute assert_fresh(view, conn, path) =~ "/app/smart/starred"
  end

  test "Tomorrow (auto) is the browser's tomorrow, and goes when its last to-do is done", %{ann: ann, list: list, path: path} do
    offset = 14 * 60
    local = DateTime.utc_now() |> DateTime.add(offset * 60) |> DateTime.to_date()
    soon = task!(ann, list, "Local tomorrow", %{"due_date" => Date.to_iso8601(Date.add(local, 1))})
    conn = build_conn() |> sign_in(ann) |> put_connect_params(%{"tz_offset" => offset})
    {:ok, view, _} = live(conn, path)
    assert view |> element("#smart-tomorrow .wx-count") |> render() =~ "1"
    api!(ann, "PUT", "tasks/#{soon.id}", %{"revision" => Repo.get!(Wx.Task, soon.id).revision, "completed" => true})
    refute assert_fresh(view, conn, path) =~ ~s(id="smart-tomorrow")
  end

  test "every section of Settings follows devices, agents, settings and renames made elsewhere", %{conn: conn, ann: ann} do
    sections = for {_, path} <- WxWeb.SettingsPage.routes(), do: path
    paths = ["/app/settings", "/app/settings/agents", "/app/settings/agents/connect", "/app/settings/agents/new" | sections]
    open = for path <- paths, do: {path, live(conn, path) |> elem(1)}
    _ = Wx.Accounts.issue_token(ann, "New iPad")
    Wx.Security.record(ann, :signed_in, device: "New iPad")
    {:ok, _} = Wx.Agents.create(ann, nil, "claude")
    api!(ann, "PUT", "users/#{ann.id}", %{"revision" => Repo.get!(Wx.User, ann.id).revision, "name" => "Annie Avery"})
    for {key, value} <- [{"theme", "Notes"}, {"sounds", "false"}, {"notify_comments", "false"}, {"start_week", "sunday"}, {"smart_list.all", "show"}],
        do: api!(ann, "POST", "settings", %{"id" => Wx.UUIDv7.generate(), "key" => key, "value" => value})

    html = Map.new(open, fn {path, view} -> {path, assert_fresh(view, conn, path)} end)
    assert html["/app/settings/account"] =~ "Annie Avery"
    assert html["/app/settings/account"] =~ "New iPad"
    assert html["/app/settings/agents"] =~ "Claude"
  end

  test "renaming in Settings works after other changes bumped the user", %{conn: conn, ann: ann, milk: milk} do
    {:ok, view, _} = live(conn, "/app/settings")
    api!(ann, "PUT", "tasks/#{milk.id}", %{"revision" => Repo.get!(Wx.Task, milk.id).revision, "completed" => true})
    html = render_submit(pane(view), "rename", %{"name" => "Annie"})
    assert Repo.get!(Wx.User, ann.id).name == "Annie"
    refute html =~ "try again"
  end

  # LiveViewTest has no socket transport to close, so this checks the mechanism:
  # the browser's live socket id is the token's socket topic (next test), and
  # revoking the device broadcasts "disconnect" there, which Phoenix answers by
  # closing every socket with that id (live pages included).
  test "signing this browser out elsewhere disconnects its live socket", %{ann: ann} do
    token = Wx.Accounts.issue_token(ann, "Browser")
    WxWeb.Endpoint.subscribe("token_socket:" <> WxWeb.UserSocket.token_id(token))
    [device | _] = Wx.Security.devices(ann) |> Enum.filter(&(&1.name == "Browser"))
    :ok = Wx.Security.revoke_device(ann, device.id)
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 1000
  end

  test "an invitation follows a rename of its list", %{ann: ann, list: list} do
    bob = user!("bob")
    {:ok, _} = Wx.Memberships.invite(ann, %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "email" => bob.email})
    conn = sign_in(build_conn(), bob)
    {:ok, view, _} = live(conn, "/app")
    # The invitation is a row in the sidebar, named after its list.
    assert render(view) =~ ~r/id="nav-#{list.id}"[^>]*>.*?Trip/s
    api!(ann, "PUT", "lists/#{list.id}", %{"revision" => Repo.get!(Wx.List, list.id).revision, "title" => "Holiday"})
    assert assert_fresh(view, conn, "/app") =~ ~r/id="nav-#{list.id}"[^>]*>.*?Holiday/s
  end

  test "a theme chosen on another device restyles the open page", %{conn: conn, ann: ann, path: path} do
    {:ok, view, html} = live(conn, path)
    assert html =~ "--bg-base: #{Wx.ColorSystem.resolve(Wx.Theme.get("Classic").light)["bg.base"]}"
    api!(ann, "POST", "settings", %{"id" => Wx.UUIDv7.generate(), "key" => "theme", "value" => "Rosé Pine"})
    api!(ann, "POST", "settings", %{"id" => Wx.UUIDv7.generate(), "key" => "appearance", "value" => "dark"})
    html = assert_fresh(view, conn, path)
    assert html =~ "--bg-base: #{Wx.ColorSystem.resolve(Wx.Theme.get("Rosé Pine").dark)["bg.base"]}" and html =~ "color-scheme: dark"
    refute html =~ "prefers-color-scheme"
    assert html =~ ~s(data-sound="chime")
  end

  test "signing in gives the browser's live pages its token's socket id" do
    conn = build_conn() |> Plug.Test.init_test_session(%{}) |> Phoenix.ConnTest.bypass_through(WxWeb.Router, [:browser]) |> get("/")
    conn = WxWeb.Auth.sign_in(conn, "a-token")
    assert Plug.Conn.get_session(conn, :live_socket_id) == "token_socket:" <> WxWeb.UserSocket.token_id("a-token")
  end

  describe "the detail page" do
    setup %{list: list, milk: milk} do
      %{task: milk, page_path: "/app/lists/#{list.id}?task=#{milk.id}"}
    end

    test "the page written, a subtask placed and ticked, on another device while it's open", %{conn: conn, ann: ann, task: task, page_path: path} do
      {:ok, view, _} = live(conn, path)
      {:ok, %{object: s}} = Router.call("POST", "subtasks", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "title" => "Book flights", "position" => "a0"}, ann)
      blocks = [%{"id" => "b1", "kind" => "text", "text" => "Plan"}, %{"id" => "b2", "kind" => "subtask", "ref" => s.id}, %{"id" => "b3", "kind" => "text", "text" => "Pack"}]
      {:ok, page} = Wx.Pages.create(ann, task.id, blocks)
      html = assert_fresh(view, conn, path)
      assert html =~ "Plan" and html =~ ~s(id="page-sub-#{s.id}")

      api!(ann, "PUT", "subtasks/#{s.id}", %{"revision" => Repo.get!(Wx.Subtask, s.id).revision, "completed" => true})
      {:ok, _} = Wx.Pages.edit(ann, page.id, [%{"op" => "set_text", "block" => "b1", "text" => "Plan, again"}, %{"op" => "insert", "after" => "b2", "block" => %{"id" => "b4", "kind" => "divider"}}])
      html = assert_fresh(view, conn, path)
      assert html =~ "Plan, again" and html =~ "wx-subtask wx-done" and html =~ ~s(id="page-divider-b4")
    end

    test "typed here, then edited elsewhere: the page shows what's stored", %{conn: conn, ann: ann, task: task, page_path: path} do
      {:ok, view, _} = live(conn, path)
      [_, id] = Regex.run(~r/data-block="([^"]+)" data-end="1"/, render(view))
      render_hook(view, "begin_page", %{"block" => id})
      render_hook(view, "save_page", %{"block" => id, "end" => true, "text" => "From the web"})
      render_hook(view, "end_page", %{})
      {:ok, _} = Wx.Pages.edit(ann, Wx.Pages.for_task(ann, task.id).id, [%{"op" => "set_text", "block" => id, "text" => "From the web\nFrom the phone"}])
      assert assert_fresh(view, conn, path) =~ "From the phone"
    end

    test "a line made a subtask, a heading and a divider, then a block deleted, equals a fresh load", %{conn: conn, ann: ann, task: task, page_path: path} do
      {:ok, _} = Wx.Pages.create(ann, task.id, [%{"id" => "b1", "kind" => "text", "text" => "Tiles\n[ ] Order samples\nMatte\n---\nEnd"}])
      {:ok, view, _} = live(conn, path)
      render_hook(view, "page_line", %{"block" => "b1", "text" => "# Tiles\n[ ] Order samples\nMatte\n---\nEnd", "line" => 1, "to" => "subtask"})
      html = assert_fresh(view, conn, path)
      assert html =~ "Order samples"

      [_, after_id] = Regex.run(~r/id="page-text-([^"]+)"[^>]*data-prev-kind="subtask"/, html)
      render_hook(view, "page_line", %{"block" => after_id, "text" => "Matte\n---\nEnd", "line" => 1, "to" => "divider"})
      render_hook(view, "page_line", %{"block" => "b1", "text" => "# Tiles", "line" => 0, "to" => "heading"})
      html = assert_fresh(view, conn, path)
      assert html =~ "wx-style-heading" and html =~ "page-divider-"

      s = Repo.get_by!(Wx.Subtask, title: "Order samples")
      render_hook(view, "page_delete", %{"kind" => "subtask", "id" => s.id})
      refute assert_fresh(view, conn, path) =~ "Order samples"
    end

    test "a selection across blocks typed over, then the rest cut, equals a fresh load", %{conn: conn, ann: ann, task: task, page_path: path} do
      {:ok, %{object: s}} = Router.call("POST", "subtasks", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "title" => "Book flights", "position" => "a0"}, ann)
      blocks = [
        %{"id" => "b1", "kind" => "text", "text" => "Plan it"},
        %{"id" => "b2", "kind" => "subtask", "ref" => s.id},
        %{"id" => "b3", "kind" => "divider"},
        %{"id" => "b4", "kind" => "text", "text" => "Pack\nLock up"}
      ]
      {:ok, _} = Wx.Pages.create(ann, task.id, blocks)
      {:ok, view, _} = live(conn, path)
      at = &%{"kind" => "text", "id" => &1, "offset" => &2}

      render_hook(view, "page_delete_range", %{"from" => at.("b1", 5), "to" => at.("b4", 2), "text" => "x"})
      html = assert_fresh(view, conn, path)
      assert html =~ "Plan xck" and html =~ "Lock up"
      refute html =~ "Book flights" or html =~ "page-divider-"

      render_hook(view, "page_delete_range", %{"from" => at.("b1", 0), "to" => at.("b1", 16), "copy" => true})
      refute assert_fresh(view, conn, path) =~ "Lock up"
    end
  end

  # What a phone shows (data-screen: "home", "list" or "detail"; app.css draws that one alone):
  # from the address and the data, so a reload, a link and the browser's back all show the same.
  describe "on a phone" do
    defp screen(html), do: Regex.run(~r/data-screen="(\w+)"/, html) |> List.last()
    defp back(view, id), do: view |> element("##{id}") |> render() |> then(&Regex.run(~r/href="([^"]+)"/, &1)) |> List.last() |> String.replace("&amp;", "&")

    test "the address says which: the lists, a list, a to-do; Back goes up one", %{conn: conn, list: list, milk: milk, path: path} do
      for {address, shows, up} <- [
            {"/app", "home", nil},
            {path, "list", "/app"},
            {"/app/smart/starred", "list", "/app"},
            {"/app?q=milk", "list", "/app"},
            {"/app/lists/#{Wx.UUIDv7.generate()}", "list", "/app"},
            {"#{path}?task=#{milk.id}", "detail", path},
            {"/app/smart/today?task=#{milk.id}", "detail", "/app/smart/today"},
            {"/app?q=milk&task=#{milk.id}", "detail", "/app/search?q=milk"},
            # A to-do that isn't there: its list.
            {"#{path}?task=#{Wx.UUIDv7.generate()}", "list", "/app"}
          ] do
        {:ok, view, _} = live(conn, address)
        assert {address, screen(render(view))} == {address, shows}
        if up, do: assert(back(view, if(shows == "detail", do: "back-to-list", else: "back-to-lists")) == up)
      end

      {:ok, view, _} = live(conn, "/app")
      view |> element("#nav-#{list.id}") |> render_click()
      assert screen(render(view)) == "list"
      render_hook(view, "row_click", %{"id" => milk.id})
      assert screen(render(view)) == "detail"
      view |> element("#back-to-list") |> render_click()
      assert_patch(view, path)
      assert screen(render(view)) == "list"
      view |> element("#back-to-lists") |> render_click()
      assert_patch(view, "/app")
      assert screen(assert_fresh(view, conn, "/app")) == "home"
    end

    test "the open to-do deleted elsewhere: its list; a list renamed and added to: the same as a fresh load", %{conn: conn, ann: ann, list: list, milk: milk, path: path} do
      {:ok, lists, _} = live(conn, "/app")
      {:ok, open, _} = live(conn, path)
      {:ok, detail, _} = live(conn, "#{path}?task=#{milk.id}")

      api!(ann, "POST", "tasks", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "title" => "Bread", "position" => "a5"})
      api!(ann, "PUT", "lists/#{list.id}", %{"revision" => Repo.get!(Wx.List, list.id).revision, "title" => "Day trip"})
      for {view, address, shows} <- [{lists, "/app", "home"}, {open, path, "list"}, {detail, "#{path}?task=#{milk.id}", "detail"}] do
        html = assert_fresh(view, conn, address)
        assert screen(html) == shows and html =~ "Day trip"
      end

      api!(ann, "DELETE", "tasks/#{milk.id}", %{"revision" => Repo.get!(Wx.Task, milk.id).revision})
      assert screen(assert_fresh(detail, conn, "#{path}?task=#{milk.id}")) == "list"
    end

    test "Go to Inbox shows the Inbox, not the lists", %{conn: conn, ann: ann} do
      {:ok, view, _} = live(conn, "/app/smart/starred")
      render_hook(view, "cmd_run", %{"id" => "command:go:inbox"})
      inbox = Repo.get_by!(Wx.List, created_by_id: ann.id, is_inbox: true)
      assert_patch(view, "/app/lists/#{inbox.id}")
      assert screen(assert_fresh(view, conn, "/app/lists/#{inbox.id}")) == "list"
    end

    test "Settings ▸ Agents: the groups, or the agent the address names; deleted elsewhere, the groups", %{conn: conn, ann: ann} do
      {:ok, %{agent: agent}} = Wx.Agents.create(ann, "Helper")
      {:ok, view, html} = live(conn, "/app/settings/agents")
      assert html =~ ~s(id="agents-list")
      view |> element("#nav-agent-#{agent.id}") |> render_click()
      assert has_element?(view, "#agent-#{agent.id}") and not has_element?(view, "#agents-list")
      view |> element("#back-to-section") |> render_click()
      assert has_element?(view, "#agents-list")
      view |> element("#nav-add") |> render_click()
      assert has_element?(view, "#add-agent")

      {:ok, view, _} = live(conn, "/app/settings/agents/#{agent.id}")
      assert has_element?(view, "#agent-#{agent.id}")
      :ok = Wx.Agents.delete(ann, agent.id)
      assert assert_fresh(view, conn, "/app/settings/agents/#{agent.id}") =~ ~s(id="agents-list")
    end
  end

  test "the Trash: what's deleted, put back and deleted for good on another device shows here", %{conn: conn, ann: ann, list: list, milk: milk, path: path} do
    trash = "/app/smart/trash"
    {:ok, on_list, html} = live(conn, path)
    refute html =~ ~s(id="smart-trash")
    api!(ann, "POST", "subtasks", %{"id" => Wx.UUIDv7.generate(), "task_id" => milk.id, "title" => "Oat", "position" => "a0"})
    api!(ann, "DELETE", "tasks/#{milk.id}", %{"revision" => Repo.reload!(milk).revision})
    html = assert_fresh(on_list, conn, path)
    # After the smart lists and searches, above your lists.
    order = for id <- ~w(nav-search smart-trash lists-heading), do: elem(:binary.match(html, ~s(id="#{id}")), 0)
    assert order == Enum.sort(order)

    {:ok, view, _} = live(conn, trash)
    render_click(view, "trash_open", %{"id" => milk.id})
    assert_patch(view, trash <> "?task=#{milk.id}")
    # Beside the list, as a to-do opens; a phone shows it alone.
    assert_fresh(view, conn, trash <> "?task=#{milk.id}")
    assert has_element?(view, "aside.wx-detail", "Trip · Deleted by you") and has_element?(view, "aside.wx-detail", "Oat")
    assert has_element?(view, ~s(#wx-app[data-screen="detail"]))
    # Nothing of a to-do's own detail: it's only read.
    refute has_element?(view, "#detail-title")

    # Put back elsewhere, it closes.
    api!(ann, "POST", "tasks/#{milk.id}/restore", %{})
    render(view)
    assert_patch(view, trash)
    html = assert_fresh(view, conn, trash)
    refute has_element?(view, "aside.wx-detail")
    refute html =~ "Milk"
    refute html =~ ~s(id="smart-trash")

    bread = task!(ann, list, "Bread")
    api!(ann, "DELETE", "tasks/#{bread.id}", %{"revision" => Repo.reload!(bread).revision})
    assert assert_fresh(view, conn, trash) =~ "Bread"
    api!(ann, "DELETE", "trash/tasks/#{bread.id}", %{})
    refute assert_fresh(view, conn, trash) =~ "Bread"

    api!(ann, "DELETE", "lists/#{list.id}", %{"revision" => Repo.reload!(list).revision})
    assert assert_fresh(view, conn, trash) =~ "trash-#{list.id}"
    # It unfolds to what's in it, whether it's open or not.
    refute has_element?(view, "#trash-list", "Milk")
    view |> element("#trash-fold-#{list.id}") |> render_click()
    assert has_element?(view, "#trash-in-#{milk.id}", "Milk")
    assert has_element?(view, ~s(#trash-fold-#{list.id}[aria-expanded="true"]))
    refute has_element?(view, "aside.wx-detail")
    view |> element("#trash-fold-#{list.id}") |> render_click()
    refute has_element?(view, "#trash-in-#{milk.id}")
    render_click(view, "trash_open", %{"id" => list.id})
    html = assert_fresh(view, conn, trash <> "?task=#{list.id}")
    assert html =~ "List with 1 to-do · Deleted by you"
    refute html =~ "Nothing else in it."
    assert has_element?(view, "aside.wx-detail", "Milk")
  end

  test "the Trash: Put Back, Delete Now and Empty Trash, which ask first", %{conn: conn, ann: ann, list: list, milk: milk} do
    trash = "/app/smart/trash"
    [bread, eggs] = for t <- ~w(Bread Eggs), do: task!(ann, list, t)
    for t <- [milk, bread, eggs], do: api!(ann, "DELETE", "tasks/#{t.id}", %{"revision" => Repo.reload!(t).revision})
    {:ok, view, _} = live(conn, trash)
    # The keys go through the rows, and change nothing in them.
    render_click(view, "key", %{"key" => "j"})
    assert has_element?(view, "aside.wx-trashed")
    for key <- ~w(delete x s complete Tab), do: render_click(view, "key", %{"key" => key})
    refute has_element?(view, "#confirm-delete")
    render_click(view, "key", %{"key" => "Escape"})
    refute has_element?(view, "aside.wx-trashed")
    # The line about what the Trash is shows only when it's empty.
    refute render(view) =~ "What you delete shows up here"
    assert has_element?(view, "header #empty-trash")
    # A row is one line; right-clicked, its menu has what an open one has as buttons.
    refute has_element?(view, "#trash-#{milk.id}", "Put Back")
    menu = "#trash-menu-#{milk.id} button"
    render_click(view, "trash_menu", %{"id" => milk.id, "x" => 40, "y" => 60})
    assert has_element?(view, menu, "Open") and has_element?(view, menu, "Delete Now…")
    render_click(view, "trash_menu_close")
    refute has_element?(view, menu)
    render_click(view, "trash_menu", %{"id" => milk.id, "x" => 40, "y" => 60})
    view |> element(menu, "Put Back") |> render_click()
    refute has_element?(view, menu)
    assert Repo.reload!(milk).deleted_at == nil

    render_click(view, "trash_open", %{"id" => bread.id})
    view |> element("#delete-now-#{bread.id}") |> render_click()
    assert render(view) =~ "Delete “Bread” for good?"
    render_click(view, "trash_cancel")
    assert Repo.reload(bread)
    view |> element("#delete-now-#{bread.id}") |> render_click()
    view |> element("#trash-confirm") |> render_click()
    refute Repo.reload(bread)

    view |> element("#empty-trash") |> render_click()
    assert render(view) =~ "1 thing is deleted for good."
    view |> element("#trash-confirm") |> render_click()
    refute Repo.reload(eggs)
    assert assert_fresh(view, conn, trash) =~ "and you can put it back."
    refute has_element?(view, "#empty-trash")
    assert Repo.reload!(milk).deleted_at == nil
  end

  test "the Trash: Settings can always show it, or never", %{conn: conn, ann: ann, milk: milk} do
    {:ok, view, html} = live(conn, "/app")
    refute html =~ ~s(id="smart-trash")
    id = Wx.UUIDv7.generate()
    api!(ann, "POST", "settings", %{"id" => id, "key" => "smart_list.trash", "value" => "show"})
    assert assert_fresh(view, conn, "/app") =~ ~s(id="smart-trash")
    api!(ann, "DELETE", "tasks/#{milk.id}", %{"revision" => Repo.reload!(milk).revision})
    api!(ann, "PUT", "settings/#{id}", %{"value" => "hide", "revision" => Repo.get!(Wx.Setting, id).revision})
    refute assert_fresh(view, conn, "/app") =~ ~s(id="smart-trash")
  end
end
