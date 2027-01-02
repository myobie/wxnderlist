defmodule WxWeb.DetailPageTest do
  @moduledoc """
  The detail page on the web (how every to-do opens): the to-do's page as
  blocks (docs/architecture.md, ### page): text blocks to write in, its
  subtasks, files, links and dividers in place (never old notes), When and Who as chips.
  Saved as page ops on the page's Automerge document so concurrent edits merge.
  The hooks' events (assets/js/page.js) are sent as the browser sends them.
  """
  use WxWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Wx.SyncHelpers
  alias Wx.{Pages, Repo}
  alias Wx.Api.Router

  defp sign_in(conn, user) do
    token = Wx.Accounts.issue_token(user, "Web")
    conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session(:token, token)
  end

  defp api!(user, method, path, params) do
    {:ok, result} = Router.call(method, path, params, user)
    result
  end

  defp subtask!(user, task, title, position) do
    api!(user, "POST", "subtasks", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "title" => title, "position" => position}).object
  end

  defp blocks(user, task), do: Pages.blocks(Pages.for_task(user, task.id))
  defp text(id, text), do: %{"id" => id, "kind" => "text", "text" => text}
  defp ref(kind, row), do: %{"id" => Wx.UUIDv7.generate(), "kind" => kind, "ref" => row.id}

  # The end field's block id, as drawn.
  defp end_id(view) do
    [_, id] = Regex.run(~r/data-block="([^"]+)" data-end="1"/, render(view))
    id
  end

  setup %{conn: conn} do
    ann = user!("ann")
    list = list!(ann, "Trip")
    task = task!(ann, list, "Lisbon")
    %{conn: sign_in(conn, ann), ann: ann, list: list, task: task, path: "/app/lists/#{list.id}?task=#{task.id}"}
  end

  test "a subtask of a deleted to-do doesn't become a to-do", c do
    gone = task!(c.ann, c.list, "Old plan")
    sub = subtask!(c.ann, gone, "Cancel the hotel", "a0")
    api!(c.ann, "DELETE", "tasks/#{gone.id}", %{"revision" => reload(gone).revision})
    {:ok, view, _} = live(c.conn, c.path)
    render_hook(view, "promote_subtask", %{"id" => sub.id})
    refute Repo.exists?(from t in Wx.Task, where: t.title == "Cancel the hotel")
  end

  test "someone removed from the list, or only invited, gets nothing of its to-dos by asking for a selection", %{ann: ann, list: list, task: task} do
    bob = user!("bob")
    share!(ann, list, bob)
    passports = subtask!(ann, task, "Passports", "a0")
    m = Repo.get_by!(Wx.ListMembership, list_id: list.id, user_id: bob.id)
    from = %{"kind" => "subtask", "id" => passports.id, "offset" => 0}
    copy = fn conn ->
      {:ok, view, _} = live(conn, "/app?task=#{task.id}")
      render_hook(view, "page_copy_range", %{"from" => from, "to" => %{}})
      assert_reply(view, %{markdown: markdown})
      markdown
    end

    assert copy.(sign_in(build_conn(), bob)) =~ "Passports"

    api!(ann, "DELETE", "list_memberships/#{m.id}", %{"revision" => m.revision})
    subtask!(ann, task, "Surprise party", "a1")
    assert copy.(sign_in(build_conn(), bob)) == ""

    cy = user!("cy")
    api!(ann, "POST", "list_memberships", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "email" => cy.email, "role" => "editor"})
    assert copy.(sign_in(build_conn(), cy)) == ""
  end

  test "a to-do opens as its page", %{conn: conn, path: path} do
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#page-chips summary", "When")
    assert has_element?(view, "textarea.wx-page-text[data-end='1'][placeholder='Write something here']")
    # Due date, repeat and reminder are in the When chip's popover.
    assert has_element?(view, "#when-chip #when-popover #when-grid")
  end

  test "a link turned into a to-do or a page keeps its preview", %{conn: conn, ann: ann, list: list} do
    url = "https://example.com/lisbon-guide"
    Wx.LinkPreview.put(url, %{title: "Lisbon guide", image: "https://cdn.example.com/lisbon.jpg", description: nil, icon: nil})
    link = api!(ann, "POST", "tasks", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "title" => "Guide", "kind" => "link", "url" => url}).object
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{link.id}")
    assert has_element?(view, ~s(a.wx-link-preview img[src="https://cdn.example.com/lisbon.jpg"]))

    for kind <- ["todo", "page"] do
      render_hook(view, "turn_into_#{kind}", %{"id" => link.id})
      {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{link.id}")
      assert has_element?(view, ~s(a.wx-link-preview img[src="https://cdn.example.com/lisbon.jpg"]))
      assert has_element?(view, ".wx-prop-link a", "Open example.com")
    end
  end

  test "⋯ has Download All once several files have finished uploading", %{conn: conn, ann: ann, list: list, task: task, path: path} do
    file = fn name, state ->
      Repo.insert!(%Wx.Attachment{id: Wx.UUIDv7.generate(), task_id: task.id, list_id: list.id, uploader_id: ann.id, name: name, content_type: "application/pdf", byte_size: 3, storage_key: "files/#{name}", state: state})
    end

    a = file.("a.pdf", "ready")
    file.("b.pdf", "pending")
    {:ok, view, _} = live(conn, path)
    refute has_element?(view, "#download-all")

    c = file.("c.pdf", "ready")
    {:ok, view, _} = live(conn, path)
    html = view |> element("#download-all", "Download All") |> render()
    [_, addresses] = Regex.run(~r/data-files="([^"]+)"/, html)
    assert addresses |> String.split(" ") |> Enum.sort() == Enum.sort(["/files/#{a.id}", "/files/#{c.id}"])
  end

  test "the page has no Add Subtask field: subtasks are made on the page with [ ]", %{conn: conn, path: path} do
    {:ok, view, html} = live(conn, path)
    refute has_element?(view, ".wx-add-subtask")
    refute html =~ "Add subtask"
  end

  test "the page draws its blocks in order, then the children it doesn't place, then the end", %{conn: conn, ann: ann, task: task, path: path} do
    flights = subtask!(ann, task, "Book flights", "a0")
    taxi = subtask!(ann, task, "Taxi", "a1")
    {:ok, _} = Pages.create(ann, task.id, [text("b1", "Plan"), ref("subtask", flights), text("b3", "Then pack"), %{"id" => "b4", "kind" => "divider"}])
    api!(ann, "PUT", "tasks/#{task.id}", %{"revision" => Repo.get!(Wx.Task, task.id).revision, "due_date" => Date.to_iso8601(Date.utc_today())})

    {:ok, view, html} = live(conn, path)
    assert has_element?(view, "#page-chips summary", "Today")
    assert has_element?(view, "#page-text-b1", "Plan")
    assert has_element?(view, "#page-sub-#{flights.id} input[value='Book flights']")
    assert has_element?(view, "#page-text-b3[data-prev-dom='page-sub-#{flights.id}']", "Then pack")
    assert has_element?(view, "#page-divider-b4 hr")
    assert has_element?(view, "#page-sub-#{taxi.id}")
    # In order: the writing, the placed subtask, more writing, the divider, the leftover, the end.
    [plan, placed, pack, divider, rest, ending] =
      for s <- ["page-text-b1", "page-sub-#{flights.id}", "page-text-b3", "page-divider-b4", "page-sub-#{taxi.id}", ~s(data-end="1")],
          do: :binary.match(html, s) |> elem(0)

    assert plan < placed and placed < pack and pack < divider and divider < rest and rest < ending
    # The classic sections aren't drawn.
    refute has_element?(view, "#subtasks-#{task.id}")
  end

  test "styles draw as classes, lists with a marker a line", %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, _} = Pages.create(ann, task.id, [Map.put(text("b1", "Tiles"), "style", "heading"), Map.put(text("b2", "One\nTwo"), "style", "number")])
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, ".wx-style-heading #page-text-b1", "Tiles")
    assert has_element?(view, ".wx-style-number .wx-page-gutter li", "2.")
  end

  test "an item under another is set in by its level, each level counting by itself", %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, _} =
      Pages.create(ann, task.id, [
        Map.put(text("b1", "Fruit\n\tApples\n\t\tRed"), "style", "bullet"),
        Map.put(text("b2", "Pack\n\tCoat\n\tHat\nGo"), "style", "number")
      ])

    {:ok, _, html} = live(conn, path)

    gutter = fn style ->
      for li <- html |> LazyHTML.from_document() |> LazyHTML.query(".wx-style-#{style} .wx-page-gutter li") do
        level = li |> LazyHTML.attribute("style") |> Enum.join() |> then(&Regex.run(~r/--level:\s*(\d+)/, &1))
        {li |> LazyHTML.text() |> String.trim(), level |> List.last() |> String.to_integer()}
      end
    end

    assert gutter.("bullet") == [{"•", 0}, {"◦", 1}, {"▪\uFE0E", 2}]
    assert gutter.("number") == [{"1.", 0}, {"1.", 1}, {"2.", 1}, {"2.", 0}]
  end

  test "typing saves only what changed since editing began: an edit from another device stays", %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, page} = Pages.create(ann, task.id, [text("b1", "Pack light\nBring a book")])
    {:ok, view, _} = live(conn, path)

    render_hook(view, "begin_page", %{"block" => "b1"})
    # Meanwhile, the phone adds a line.
    {:ok, _} = Pages.edit(ann, page.id, [%{"op" => "set_text", "block" => "b1", "text" => "Pack light\nBring a book\nPassport!"}])
    render_hook(view, "save_page", %{"block" => "b1", "text" => "Pack very light\nBring a book"})
    assert blocks(ann, task) == [text("b1", "Pack very light\nBring a book\nPassport!")]

    # Typing on: each save adds only what's new.
    render_hook(view, "save_page", %{"block" => "b1", "text" => "Pack very light\nBring two books"})
    assert blocks(ann, task) == [text("b1", "Pack very light\nBring two books\nPassport!")]
    render_hook(view, "end_page", %{})
    assert has_element?(view, "#page-text-b1", "Passport!")
  end

  test "opening a to-do, or leaving its page untouched, writes nothing; writing in the end makes the page", %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, view, _} = live(conn, path)
    id = end_id(view)
    render_hook(view, "begin_page", %{})
    render_hook(view, "save_page", %{"block" => id, "end" => true, "text" => ""})
    render_hook(view, "end_page", %{})
    assert Pages.for_task(ann, task.id) == nil

    # A block that isn't there (and isn't the end field) writes nothing either.
    render_hook(view, "save_page", %{"block" => "nope", "text" => "Lost"})
    assert Pages.for_task(ann, task.id) == nil

    render_hook(view, "save_page", %{"block" => id, "end" => true, "text" => "First words"})
    assert blocks(ann, task) == [text(id, "First words")]
    # The field is that text block now (the same element, so typing carries on), and no end follows it.
    assert has_element?(view, "#page-text-#{id}", "First words")
    refute has_element?(view, "textarea[data-end='1']")
  end

  test "writing in the end places what was drawn above it first", %{conn: conn, ann: ann, task: task, path: path} do
    s = subtask!(ann, task, "Book flights", "a0")
    {:ok, page} = Pages.create(ann, task.id, [text("b1", "Plan"), %{"id" => "b2", "kind" => "divider"}])
    link = api!(ann, "POST", "links", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "url" => "https://example.com/gate", "position" => "a0"}).object
    # An old note row: it never draws, so nothing places it.
    {:ok, note} = Wx.Notes.add(ann, task.id, "Gate 12")
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "textarea[data-end='1'][data-prev-dom='page-link-#{link.id}']")
    refute render(view) =~ "Gate 12"

    id = end_id(view)
    render_hook(view, "save_page", %{"block" => id, "end" => true, "text" => "After all that"})

    assert [%{"id" => "b1"}, %{"id" => "b2"}, %{"kind" => "subtask", "ref" => sid}, %{"kind" => "link", "ref" => lid}, %{"id" => ^id, "text" => "After all that"}] =
             blocks(ann, task)

    assert sid == s.id and lid == link.id
    refute Enum.any?(blocks(ann, task), &(&1["ref"] == note.id))
    assert Repo.get!(Wx.Page, page.id).plain_text == "Plan\n---\n[ ] Book flights\nhttps://example.com/gate\nAfter all that"
  end

  test "\"[ ] title\" and Return splits the text block around a new subtask", %{conn: conn, ann: ann, task: task, path: path} do
    first = subtask!(ann, task, "Book flights", "a0")
    last = subtask!(ann, task, "Taxi", "a5")
    {:ok, _} = Pages.create(ann, task.id, [text("b1", "Plan"), ref("subtask", first), text("b3", "Packing"), ref("subtask", last)])
    {:ok, view, _} = live(conn, path)

    render_hook(view, "begin_page", %{"block" => "b3"})
    render_hook(view, "page_line", %{"block" => "b3", "text" => "Packing\n[ ] Passport\nSocks", "line" => 1, "to" => "subtask"})

    new = Repo.get_by!(Wx.Subtask, task_id: task.id, title: "Passport")

    assert [_, _, %{"id" => "b3", "text" => "Packing"}, %{"kind" => "subtask", "ref" => ref}, %{"kind" => "text", "text" => "Socks", "id" => after_id}, %{"ref" => last_ref}] =
             blocks(ann, task)

    assert ref == new.id and last_ref == last.id
    # Among the subtasks where the page puts it: between the two.
    assert first.position < new.position and new.position < last.position
    assert has_element?(view, "#page-sub-#{new.id}")
    assert has_element?(view, "#page-text-#{after_id}[data-prev-dom='page-sub-#{new.id}']", "Socks")
  end

  test "Markdown pasted at the end of an empty page is its blocks, with their rows; the caret after them", %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, view, _} = live(conn, path)
    id = end_id(view)
    pasted = "# Trip\n\nPack **light** now\n\n[ ] Book flights\n[x] Pack\nhttps://example.com/hotel\n\n- Socks\n- Shirts"
    render_hook(view, "begin_page", %{"block" => id})
    render_hook(view, "page_paste", %{"block" => id, "end" => true, "before" => "", "after" => "", "pasted" => pasted})

    assert [
             %{"kind" => "text", "style" => "heading", "text" => "Trip"},
             %{"kind" => "text", "text" => "Pack light now", "marks" => [%{"name" => "bold", "start" => 5, "end" => 10}]} = para,
             %{"kind" => "subtask", "ref" => flights},
             %{"kind" => "subtask", "ref" => pack},
             %{"kind" => "link", "ref" => link},
             %{"kind" => "text", "style" => "bullet", "text" => "Socks\nShirts", "id" => bullets}
           ] = blocks(ann, task)

    refute para["style"]
    assert %{title: "Book flights", completed: false} = flight = Repo.get!(Wx.Subtask, flights)
    assert %{title: "Pack", completed: true} = packed = Repo.get!(Wx.Subtask, pack)
    assert flight.position < packed.position
    assert Repo.get!(Wx.Link, link).url == "https://example.com/hotel"
    # Copied as Markdown, it's what was pasted.
    assert Wx.PageBlocks.markdown(blocks(ann, task), Wx.Pages.children(task.id)) == pasted
    assert_reply(view, reply)
    assert reply == %{focus: "page-text-" <> bullets, caret: "end", text: ""}
  end

  test "Markdown pasted among a block's words: the words before stay, those after go below; subtasks where the page puts them",
       %{conn: conn, ann: ann, task: task, path: path} do
    last = subtask!(ann, task, "Taxi", "a5")
    {:ok, _} = Pages.create(ann, task.id, [text("b1", "See here"), ref("subtask", last)])
    {:ok, view, _} = live(conn, path)

    render_hook(view, "begin_page", %{"block" => "b1"})
    render_hook(view, "page_paste", %{"block" => "b1", "before" => "See ", "after" => "here", "pasted" => "[ ] One\n[ ] Two"})

    assert [%{"id" => "b1", "text" => "See "}, %{"kind" => "subtask", "ref" => one}, %{"kind" => "subtask", "ref" => two}, %{"kind" => "text", "text" => "here"}, %{"ref" => taxi}] =
             blocks(ann, task)

    assert taxi == last.id
    [a, b] = [Repo.get!(Wx.Subtask, one), Repo.get!(Wx.Subtask, two)]
    assert {a.title, b.title} == {"One", "Two"}
    assert a.position < b.position and b.position < last.position
    assert_reply(view, reply)
    assert reply == %{focus: "page-sub-title-" <> two, caret: "end", text: "See "}
  end

  test "Markdown pasted at a block's start goes above its words; a divider last leaves the caret on the line after it",
       %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, _} = Pages.create(ann, task.id, [text("b0", "Intro"), text("b1", "")])
    {:ok, view, _} = live(conn, path)

    render_hook(view, "begin_page", %{"block" => "b1"})
    render_hook(view, "page_paste", %{"block" => "b1", "before" => "", "after" => "", "pasted" => "Notes\n\n---"})

    assert [%{"id" => "b0", "text" => "Intro"}, %{"kind" => "text", "text" => "Notes"}, %{"kind" => "divider"}, %{"id" => "b1", "text" => ""}] = blocks(ann, task)
    assert_reply(view, reply)
    assert reply == %{focus: "page-text-b1", caret: 0, text: ""}
  end

  test "plain lines pasted are left to the field", %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, _} = Pages.create(ann, task.id, [text("b1", "See ")])
    {:ok, view, _} = live(conn, path)

    render_hook(view, "begin_page", %{"block" => "b1"})
    render_hook(view, "page_paste", %{"block" => "b1", "before" => "See ", "after" => "", "pasted" => "one\ntwo"})
    assert_reply(view, %{plain: true})
    assert [%{"id" => "b1", "text" => "See "}] = blocks(ann, task)
  end

  # The detail card's epoch: a new one redraws the whole card (its id changes).
  defp epoch(view), do: Regex.run(~r/<aside class="wx-detail" id="detail-(\d+)"/, render(view)) |> List.last()

  test "a subtask the browser drew first (\"[ ] \" and Return) is made with the ids it sent, and the card isn't redrawn", %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, _} = Pages.create(ann, task.id, [text("b1", "Packing\n[ ] Passport\nSocks")])
    {:ok, view, _} = live(conn, path)
    before = epoch(view)
    row = Wx.UUIDv7.generate()
    after_id = Wx.UUIDv7.generate()
    reply = render_hook(view, "page_line", %{"block" => "b1", "text" => "Packing\n[ ] Passport\nSocks", "line" => 1, "to" => "subtask", "row" => row, "after_id" => after_id})
    assert reply =~ "page-sub-title-#{row}"

    assert %Wx.Subtask{title: "Passport"} = Repo.get!(Wx.Subtask, row)
    assert [%{"id" => "b1", "text" => "Packing"}, %{"kind" => "subtask", "ref" => ^row}, %{"id" => ^after_id, "text" => "Socks"}] = blocks(ann, task)
    # Patched in place: the fields the browser drew (and is typing in) stay where they are.
    assert epoch(view) == before
    assert has_element?(view, "#page-text-#{after_id}", "Socks")

    # "[] " on an empty line: an untitled subtask with the id sent, its row made once it has a title.
    pending = Wx.UUIDv7.generate()
    render_hook(view, "page_line", %{"block" => after_id, "text" => "Socks\n[] ", "line" => 1, "to" => "subtask", "focus" => "row", "row" => pending, "after_id" => Wx.UUIDv7.generate()})
    assert has_element?(view, "#page-sub-title-#{pending}[value='']")
    refute Repo.get(Wx.Subtask, pending)
    assert epoch(view) == before
  end

  test "Return after a subtask's title: the next one has the id the browser drew it with; ids that aren't UUIDs are ignored", %{conn: conn, ann: ann, task: task, path: path} do
    passport = subtask!(ann, task, "Passport", "a0")
    {:ok, _} = Pages.create(ann, task.id, [text("b1", "Packing"), ref("subtask", passport)])
    {:ok, view, _} = live(conn, path)
    before = epoch(view)
    next = Wx.UUIDv7.generate()
    view_reply = render_hook(view, "page_subtask_return", %{"id" => passport.id, "title" => "Passport", "next" => next})
    assert view_reply =~ "page-sub-title-#{next}"
    assert epoch(view) == before
    # Typed into it and Return: made with that id and title, and the next one drawn after it.
    third = Wx.UUIDv7.generate()
    render_hook(view, "page_subtask_return", %{"id" => next, "title" => "Socks", "next" => third})
    assert %Wx.Subtask{title: "Socks"} = Repo.get!(Wx.Subtask, next)
    assert has_element?(view, "#page-sub-title-#{third}")

    # Not a UUID: the server makes its own id, and the card redraws (the browser's drawing doesn't match).
    render_hook(view, "page_subtask_return", %{"id" => third, "title" => "Hat", "next" => "not-an-id"})
    assert Repo.get!(Wx.Subtask, third).title == "Hat"
    refute has_element?(view, "#page-sub-title-not-an-id")
    assert epoch(view) != before
  end

  test "\"[x] \" typed before a line makes it a (completed) subtask at once, in the end field too", %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, view, _} = live(conn, path)
    id = end_id(view)
    render_hook(view, "page_line", %{"block" => id, "end" => true, "text" => "Intro\n[x] Pack", "line" => 1, "to" => "subtask", "focus" => "row"})
    s = Repo.get_by!(Wx.Subtask, task_id: task.id, title: "Pack")
    assert s.completed
    assert [%{"id" => ^id, "text" => "Intro"}, %{"kind" => "subtask"}, %{"kind" => "text", "text" => ""}] = blocks(ann, task)
  end

  test "markdown at the start of a line sets a style; --- makes a divider; an address makes a link", %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, page} = Pages.create(ann, task.id, [text("b1", "Title")])
    {:ok, view, _} = live(conn, path)

    render_hook(view, "page_line", %{"block" => "b1", "text" => "# Title", "line" => 0, "to" => "heading"})
    assert blocks(ann, task) == [%{"id" => "b1", "kind" => "text", "text" => "Title", "style" => "heading"}]

    {:ok, _} = Pages.edit(ann, page.id, [%{"op" => "append", "blocks" => [text("b2", "Above\n---\nexample.com/x")]}])
    {:ok, view, _} = live(conn, path)
    render_hook(view, "page_line", %{"block" => "b2", "text" => "Above\n---\nexample.com/x", "line" => 1, "to" => "divider"})
    [_, %{"id" => "b2", "text" => "Above"}, %{"kind" => "divider"}, %{"id" => after_id, "text" => "example.com/x"}] = blocks(ann, task)

    render_hook(view, "page_line", %{"block" => after_id, "text" => "example.com/x", "line" => 0, "to" => "link"})
    link = Repo.get_by!(Wx.Link, task_id: task.id)
    assert link.url == "https://example.com/x"
    assert [_, _, %{"kind" => "divider"}, %{"id" => ^after_id, "text" => ""}, %{"kind" => "link", "ref" => lid}, %{"kind" => "text", "text" => ""}] = blocks(ann, task)
    assert lid == link.id
    assert Pages.for_task(ann, task.id).plain_text == "# Title\nAbove\n---\nhttps://example.com/x"
  end

  test "Backspace at the start of a heading makes it a paragraph", %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, _} = Pages.create(ann, task.id, [Map.put(text("b1", "Tiles"), "style", "heading")])
    {:ok, view, _} = live(conn, path)
    render_hook(view, "page_style", %{"block" => "b1", "style" => nil})
    assert blocks(ann, task) == [text("b1", "Tiles")]
  end

  test "Return on an empty last list item ends the list", %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, _} = Pages.create(ann, task.id, [Map.put(text("b1", "One"), "style", "bullet")])
    {:ok, view, _} = live(conn, path)
    render_hook(view, "page_end_list", %{"block" => "b1", "text" => "One\nTwo\n"})
    assert [%{"id" => "b1", "text" => "One\nTwo", "style" => "bullet"}, %{"kind" => "text", "text" => ""} = after_block] = blocks(ann, task)
    refute Map.has_key?(after_block, "style")
  end

  test "Return at the end of a subtask's title starts the next; Backspace at its start makes it text again", %{conn: conn, ann: ann, task: task, path: path} do
    s = subtask!(ann, task, "Book flights", "a0")
    {:ok, _} = Pages.create(ann, task.id, [text("b1", "Plan"), ref("subtask", s), text("b3", "End")])
    {:ok, view, _} = live(conn, path)

    # The next subtask follows at once, untitled, the caret in its title (no "[ ]" in the writing).
    render_hook(view, "page_subtask_return", %{"id" => s.id, "title" => "Book flights!"})
    assert_reply(view, %{focus: "page-sub-title-" <> next})
    assert Repo.get!(Wx.Subtask, s.id).title == "Book flights!"
    assert [_, %{"kind" => "subtask"}, %{"kind" => "subtask", "ref" => ^next}, %{"id" => "b3"}] = blocks(ann, task)
    assert has_element?(view, "#page-sub-title-#{next}[value='']")
    # Return on it, still untitled: back to writing, and nothing was made.
    render_hook(view, "page_subtask_return", %{"id" => next, "title" => ""})
    refute Repo.get(Wx.Subtask, next)

    render_hook(view, "page_subtask_unwrap", %{"id" => s.id, "title" => "Book flights!"})
    assert Repo.get!(Wx.Subtask, s.id).deleted_at
    assert [%{"id" => "b1", "kind" => "text", "text" => "Plan\nBook flights!\nEnd"}] = blocks(ann, task)
  end

  test "\"[] \" on an empty line, or / ▸ Subtask, makes the subtask's block at once; its row when it gets a title",
       %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, _} = Pages.create(ann, task.id, [text("b1", "Plan\n[] \nEnd")])
    {:ok, view, _} = live(conn, path)

    render_hook(view, "page_line", %{"block" => "b1", "text" => "Plan\n[] \nEnd", "line" => 1, "to" => "subtask", "focus" => "row"})
    assert_reply(view, %{focus: "page-sub-title-" <> id})

    assert [%{"id" => "b1", "text" => "Plan"}, %{"kind" => "subtask", "ref" => ^id}, %{"kind" => "text", "text" => "End"}] = blocks(ann, task)
    # Its box and an empty title field draw at once; there's no row yet (a subtask needs a title).
    assert has_element?(view, "#page-sub-#{id} input[type=checkbox]")
    assert has_element?(view, "#page-sub-title-#{id}[value='']")
    refute Repo.get(Wx.Subtask, id)

    render_hook(view, "rename_subtask_blur", %{"id" => id, "value" => " Taxi "})
    assert %Wx.Subtask{title: "Taxi", task_id: task_id} = Repo.get!(Wx.Subtask, id)
    assert task_id == task.id
    assert has_element?(view, "#page-sub-title-#{id}[value='Taxi']")

    # / ▸ Subtask on an empty line: the same (the "/" is gone first); left untitled, it goes.
    [_, _, %{"id" => end_block}] = blocks(ann, task)
    render_hook(view, "page_line", %{"block" => end_block, "text" => "End\n", "line" => 1, "to" => "subtask", "focus" => "row"})
    assert_reply(view, %{focus: "page-sub-title-" <> other})

    assert has_element?(view, "#page-sub-title-#{other}")
    render_hook(view, "rename_subtask_blur", %{"id" => other, "value" => ""})
    refute has_element?(view, "#page-sub-#{other}")
    refute Repo.get(Wx.Subtask, other)
    assert [%{"text" => "Plan"}, %{"kind" => "subtask", "ref" => ^id}, %{"kind" => "text"}] = blocks(ann, task)
  end

  test "Backspace after a block selects it (in the browser); the second Backspace deletes it, row and block", %{conn: conn, ann: ann, task: task, path: path} do
    link = api!(ann, "POST", "links", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "url" => "https://example.com", "position" => "a0"}).object
    {:ok, _} = Pages.create(ann, task.id, [text("b1", "Top"), %{"id" => "b2", "kind" => "link", "ref" => link.id}, text("b3", "Bottom")])
    {:ok, view, _} = live(conn, path)

    # What the field knows about the block before it: what PageText selects, then sends.
    assert has_element?(view, "#page-text-b3[data-prev-dom='page-link-#{link.id}'][data-prev-kind=link][data-prev-id='#{link.id}']")
    render_hook(view, "page_delete", %{"kind" => "link", "id" => link.id})

    assert Repo.get!(Wx.Link, link.id).deleted_at
    assert blocks(ann, task) == [text("b1", "Top\nBottom")]
    refute has_element?(view, "#page-link-#{link.id}")
  end

  defp file!(user, task) do
    api!(user, "POST", "files", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "name" => "map.pdf", "content_type" => "application/pdf", "byte_size" => 1}).object
  end

  test "a file added first: the hint and the place to write are below it, and Write Above makes a line above it", %{conn: conn, ann: ann, task: task, path: path} do
    file = file!(ann, task)
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "textarea[data-end='1'][data-prev-dom='page-file-#{file.id}'][placeholder='Write something here']")
    assert has_element?(view, "#page-file-#{file.id}-menu button", "Write Above")

    # Return with the file selected (and Write Above) send this.
    render_hook(view, "page_write_above", %{"kind" => "file", "id" => file.id})
    assert [%{"id" => line, "kind" => "text", "text" => ""}, %{"kind" => "file", "ref" => ref}] = blocks(ann, task)
    assert ref == file.id
    assert_reply(view, %{focus: "page-text-" <> ^line, caret: 0})

    # Written above and below: the hint goes.
    render_hook(view, "save_page", %{"block" => line, "text" => "Above"})
    refute render(view) =~ "Write something here"
    below = end_id(view)
    render_hook(view, "save_page", %{"block" => below, "end" => true, "text" => "Below"})
    assert [%{"text" => "Above"}, %{"kind" => "file"}, %{"text" => "Below"}] = blocks(ann, task)
  end

  test "a file added to a page that ends with writing: there's a place to write below it", %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, _} = Pages.create(ann, task.id, [text("b1", "Tickets")])
    file = file!(ann, task)
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "textarea[data-end='1'][data-prev-dom='page-file-#{file.id}']")
    render_hook(view, "save_page", %{"block" => end_id(view), "end" => true, "text" => "Print them"})
    assert [%{"text" => "Tickets"}, %{"kind" => "file"}, %{"text" => "Print them"}] = blocks(ann, task)
  end

  test "Write Above a divider under writing: another line of that writing", %{conn: conn, ann: ann, task: task, path: path} do
    {:ok, _} = Pages.create(ann, task.id, [text("b1", "Top"), %{"id" => "b2", "kind" => "divider"}])
    {:ok, view, _} = live(conn, path)
    render_hook(view, "page_write_above", %{"kind" => "divider", "id" => "b2"})
    assert blocks(ann, task) == [text("b1", "Top\n"), %{"id" => "b2", "kind" => "divider"}]
    assert_reply(view, %{focus: "page-text-b1", caret: "end"})
  end

  test "right-click Delete removes the row and its block; dividers too", %{conn: conn, ann: ann, task: task, path: path} do
    s = subtask!(ann, task, "Book flights", "a0")
    {:ok, _} = Pages.create(ann, task.id, [text("b1", "Top"), ref("subtask", s), %{"id" => "b3", "kind" => "divider"}, text("b4", "Bottom")])
    {:ok, view, _} = live(conn, path)

    assert has_element?(view, "#page-sub-#{s.id}[phx-hook=PageBlock] #page-sub-#{s.id}-menu[hidden]")
    view |> element("#page-sub-#{s.id}-menu button", "Delete") |> render_click()
    assert Repo.get!(Wx.Subtask, s.id).deleted_at
    assert [%{"id" => "b1"}, %{"id" => "b3", "kind" => "divider"}, %{"id" => "b4"}] = blocks(ann, task)

    view |> element("#page-divider-b3-menu button", "Delete") |> render_click()
    assert blocks(ann, task) == [text("b1", "Top\nBottom")]
  end

  test "blocks tick and go like subtasks anywhere; the ✕ removes the block too", %{conn: conn, ann: ann, task: task, path: path} do
    s = subtask!(ann, task, "Book flights", "a0")
    {:ok, _} = Pages.create(ann, task.id, [ref("subtask", s)])
    {:ok, view, _} = live(conn, path)

    view |> element("#page-sub-#{s.id} input[type=checkbox]") |> render_click()
    assert Repo.get!(Wx.Subtask, s.id).completed
    view |> element("#page-sub-#{s.id} button[aria-label='Remove Book flights']") |> render_click()
    refute has_element?(view, "#page-sub-#{s.id}")
    assert blocks(ann, task) == []
  end

  test "links side by side draw as a grid", %{conn: conn, ann: ann, task: task, path: path} do
    for {url, pos} <- [{"https://a.example", "a0"}, {"https://b.example", "a1"}],
        do: api!(ann, "POST", "links", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "url" => url, "position" => pos})

    {:ok, view, _} = live(conn, path)
    assert has_element?(view, ".wx-page-grid-links .wx-page-link", "a.example")
  end

  defp item!(user, list, title, kind, extra \\ %{}) do
    id = Wx.UUIDv7.generate()
    api!(user, "POST", "tasks", Map.merge(%{"id" => id, "list_id" => list.id, "title" => title, "kind" => kind}, extra)).object
  end

  defp file!(user, task, name, type) do
    api!(user, "POST", "files", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "name" => name, "content_type" => type, "byte_size" => 5}).object
  end

  test "a page item's row mark: four lines in the checkbox's colour where the box is, no tile", %{conn: conn, ann: ann, list: list} do
    item!(ann, list, "Packing list", "page")
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    assert has_element?(view, ".wx-task .wx-kind-page svg.wx-page-lines")
    mark = view |> element(".wx-task .wx-kind-page svg.wx-page-lines") |> render()
    assert Regex.scan(~r/<rect x=/, mark) |> length() == 4
    # With no page yet, the title's bar is all that's drawn over them.
    assert Regex.scan(~r/<rect class="wx-page-ink"/, mark) |> length() == 1
    assert Regex.scan(~r/<rect /, mark) |> length() == 5
    refute render(view) =~ "▤"
  end

  test "a page item's mark shows how much is on its page: the title's line, then the lines fill", %{conn: conn, ann: ann, list: list} do
    item = item!(ann, list, "Framer", "page")
    {:ok, _} = Wx.Pages.create(ann, item.id, [Wx.PageBlocks.text_block("Call the framer about the big print")])
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}")
    mark = view |> element(".wx-task .wx-kind-page svg.wx-page-lines") |> render()
    # The title's line whole (y 0); 35 characters of 50 fill 12/18 of the second (y 5/18 of 20); the rest bare.
    assert mark =~ ~r/class="wx-page-ink" x="0.0" y="0.0" width="20.0"/
    assert mark =~ ~r/class="wx-page-ink" x="0.0" y="5.56" width="13.33"/
    assert Regex.scan(~r/class="wx-page-ink"/, mark) |> length() == 2
  end

  test "a note item opens as its page: no checkbox or tile, When and Who, and writing on it makes its page", %{conn: conn, ann: ann, list: list} do
    note = item!(ann, list, "Packing list", "page")
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{note.id}")
    assert has_element?(view, ".wx-page")
    assert has_element?(view, "#page-chips summary", "When")
    # Only a to-do has a checkbox: the title and When/Who take its room.
    refute has_element?(view, ".wx-detail-head .wx-kind")
    refute has_element?(view, ".wx-detail-head input[type=checkbox]")
    assert has_element?(view, ".wx-detail-head.wx-item textarea.wx-title-input")
    assert has_element?(view, "#page-chips.wx-item")
    # The classic note box is gone.
    refute render(view) =~ "Add a note…"

    id = end_id(view)
    render_hook(view, "begin_page", %{})
    render_hook(view, "save_page", %{"block" => id, "end" => true, "text" => "Socks, hat"})
    assert blocks(ann, note) == [text(id, "Socks, hat")]
  end

  test "a link item: its preview, description and Open <host> under the pills, above the page", %{conn: conn, ann: ann, list: list} do
    url = "https://example.com/grout"
    Wx.LinkPreview.put(url, %{title: "Grout colours", image: "https://cdn.example.com/g.jpg", description: "Twelve greys"})
    link = item!(ann, list, "Grout", "link", %{"url" => url})
    {:ok, view, html} = live(conn, "/app/lists/#{list.id}?task=#{link.id}")
    assert has_element?(view, ".wx-link-preview.wx-preview img")
    assert has_element?(view, ".wx-link-title", "Twelve greys")
    assert has_element?(view, ".wx-prop-link a", "Open example.com")
    assert has_element?(view, ".wx-page")
    # In order: title, pills, then the preview, then the page.
    [chips, preview, open, page] = for s <- [~s(id="page-chips"), "wx-link-preview", "wx-prop-link", ~s(class="wx-page")], do: :binary.match(html, s) |> elem(0)
    assert chips < preview and preview < open and open < page
  end

  test "a file item: its file above the page, which doesn't draw it again; another file draws on the page", %{conn: conn, ann: ann, list: list} do
    item = item!(ann, list, "Floor plan", "file")
    plan = file!(ann, item, "plan.pdf", "application/pdf")
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{item.id}")
    # A 170-tall preview (a sheet with its type), then its name and size; both open it.
    assert has_element?(view, "#own-file a.wx-preview-file[href='/files/#{plan.id}'] .wx-doc-type", "PDF")
    assert has_element?(view, "#own-file .wx-preview-meta a[href='/files/#{plan.id}']", "plan.pdf")
    assert has_element?(view, ".wx-page")
    refute has_element?(view, "#page-file-#{plan.id}")

    extra = file!(ann, item, "quote.pdf", "application/pdf")
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{item.id}")
    assert has_element?(view, "#page-file-#{extra.id}")
    refute has_element?(view, "#page-file-#{plan.id}")

    # Writing at the end places what's drawn above it, not the item's own file.
    id = end_id(view)
    render_hook(view, "begin_page", %{})
    render_hook(view, "save_page", %{"block" => id, "end" => true, "text" => "Measured twice"})
    assert [%{"kind" => "file", "ref" => ref}, %{"id" => ^id}] = blocks(ann, item)
    assert ref == extra.id
  end

  test "only to-dos complete: x, the checkbox event and Complete on a selection leave pages, links and files open", %{conn: conn, ann: ann, list: list, task: task} do
    note = item!(ann, list, "Ideas", "page")
    {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{note.id}")
    render_click(view, "toggle_complete", %{"id" => note.id})
    render_hook(view, "key", %{"key" => "x"})
    refute Repo.get!(Wx.Task, note.id).completed

    render_click(view, "row_click", %{"id" => note.id, "meta" => true})
    render_click(view, "row_click", %{"id" => task.id, "meta" => true})
    render_click(view, "bulk", %{"action" => "complete"})
    refute Repo.get!(Wx.Task, note.id).completed
    assert Repo.get!(Wx.Task, task.id).completed
  end

  describe "the detail card" do
    test "one scroll view: the star, then title and pills (sticky), then the page and comments; the controls row outside it", %{conn: conn, ann: ann, task: task, path: path} do
      api!(ann, "POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "text" => "Window please"})
      {:ok, view, html} = live(conn, path)

      assert has_element?(view, "#detail-card #detail-scroll > #detail-star")
      assert has_element?(view, "#detail-scroll > .wx-detail-sticky > .wx-detail-head textarea.wx-title-input", "Lisbon")
      assert has_element?(view, "#detail-scroll > .wx-detail-sticky > #page-chips #when-chip")
      assert has_element?(view, "#detail-scroll .wx-detail-above .wx-page")
      assert has_element?(view, "#detail-scroll > #detail-comments .wx-comment")
      # The controls row is pinned under the scroll view: + · comment field · ⋯, in that order.
      refute has_element?(view, "#detail-scroll #comment-bar")
      assert has_element?(view, "#detail-card > #comment-bar")
      [plus, field, more] = for s <- [~s(class="wx-plus"), ~s(id="comment-form"), ~s(class="wx-more wx-up")], do: :binary.match(html, s) |> elem(0)
      assert plus < field and field < more
      assert has_element?(view, "#comment-bar .wx-plus .wx-plus-menu #file-upload input[type=file]")
      assert has_element?(view, "#comment-bar .wx-plus .wx-plus-menu", "Link an item")
      assert has_element?(view, "#comment-bar .wx-plus .wx-plus-menu #add-link-#{task.id}")
      assert has_element?(view, "#comment-bar .wx-more .wx-menu #detail-list")
    end

    test "the star: a plain star, or the ribbon when starred", %{conn: conn, task: task, path: path} do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#detail-star[aria-pressed=false] svg.wx-star-plain")
      refute has_element?(view, "#detail-star .wx-ribbon")

      render_click(view, "toggle_star", %{"id" => task.id})
      id = task.id
      assert_push_event(view, "action-motion", %{id: ^id, action: "star"})
      assert has_element?(view, "#detail-star.wx-on[aria-pressed=true] svg.wx-ribbon .wx-ribbon-star")
      refute has_element?(view, "#detail-star .wx-star-plain")
      assert Repo.get!(Wx.Task, task.id).starred
    end

    @shared Path.expand("../../../fixtures/detail_design.json", __DIR__) |> File.read!() |> Jason.decode!()
    @css Path.expand("../../assets/css/app.css", __DIR__) |> File.read!()

    # One rule's declarations in app.css, as a map ("padding" => "0 6px 0 7px").
    defp rule(selector) do
      [_, body] = Regex.run(~r/(?:^|\n)#{Regex.escape(selector)} \{([^}]*)\}/, @css) || flunk("no rule for #{selector}")
      for decl <- String.split(body, ";"), [k, v] <- [String.split(decl, ":", parts: 2)], into: %{}, do: {String.trim(k), String.trim(v)}
    end

    defp px(value), do: value |> String.trim_trailing("px") |> String.to_integer()
    defp box(value), do: value |> String.split() |> Enum.map(&px/1)

    test "the ribbon is the design's shape, as the Mac and the iPhone draw it (fixtures/detail_design.json)", %{conn: conn, task: task, path: path} do
      {:ok, view, _} = live(conn, path)
      render_click(view, "toggle_star", %{"id" => task.id})
      ribbon = @shared["ribbon"]
      assert has_element?(view, ~s(#detail-star svg.wx-ribbon[viewBox="0 0 26 51"] path.wx-ribbon-cloth[d="#{ribbon["path"]}"]))
      assert has_element?(view, ~s(#detail-star svg.wx-ribbon path.wx-ribbon-star[d="#{ribbon["star"]}"]))
      # 26 wide, its right edge on the 24 button's, which is 16 from the card's right edge (4 inside the 12 padding).
      %{"left" => left, "width" => "26px"} = rule(".wx-app .wx-ribbon")
      %{"width" => "24px", "margin" => margin} = rule(".wx-app .wx-detail-star")
      [_, right, _, _] = box(margin)
      assert 12 + right == ribbon["right"] and px(left) + 26 == 24
    end

    test "a page's divider is as thick as on the Mac and the iPhone, in the colour system's pageRule (fixtures/detail_design.json)" do
      d = @shared["divider"]
      assert rule(".wx-app .wx-page-divider hr")["border-top"] == "#{d["weight"]}px solid var(--page-rule)"
      assert d["colour"] == "pageRule"
      [top, _, bottom, _] = box(rule(".wx-app .wx-page-divider")["margin"])
      assert top == d["margin"] and bottom == d["margin"]
      assert Wx.Theme.stylesheet("#wx-app", "Purple", "theme", "light") =~ "--page-rule: "
    end

    test "every block starts at the content's edge; marks share one column, words another; related rows are subtask rows" do
      c = @shared["columns"]
      # Rows and blocks: no margin past the content on either side.
      for {selector, margin} <- [{".wx-app .wx-related", "0 0 8px"}, {".wx-app .wx-page .wx-subtask", "0"}, {".wx-app .wx-page-block", "8px 0"},
                                 {".wx-app .wx-preview", "0"}] do
        assert rule(selector)["margin"] == margin, "#{selector}: #{rule(selector)["margin"]}"
      end
      assert rule(".wx-app .wx-page-grid")["padding"] == "4px 0"
      assert %{"left" => "0", "right" => "0"} = rule(".wx-app .wx-latest-comment")

      related = rule(".wx-app .wx-related li")
      [_, _, _, related_left] = box(related["padding"])
      mark = rule(".wx-app .wx-related-mark")
      subtask = rule(".wx-app .wx-page .wx-subtask")
      sub_box = rule(".wx-app .wx-subtask input[type=checkbox]")
      block = rule(".wx-app .wx-page-block")
      [_, _, _, block_left] = box(block["padding"])
      # Marks: a related item's, a subtask's and a link's or file's icon, 18 at 7 (the title's 20 box at 6: the same centre).
      assert related_left == c["row_mark_inset"] and px(sub_box["left"]) == c["row_mark_inset"] and block_left == c["row_mark_inset"]
      assert px(mark["width"]) == c["row_mark"] and px(sub_box["width"]) == c["row_mark"]
      assert px(rule(".wx-app .wx-page-block > .wx-kind:first-child")["width"]) == c["row_mark"]
      assert 6 + 20 / 2 == c["mark_centre"] and c["row_mark_inset"] + c["row_mark"] / 2 == c["mark_centre"]
      # A page's, link's or file's title and When/Who: no checkbox, so they start at its left edge (6).
      assert px(rule(".wx-app .wx-detail-head input[type=checkbox]")["left"]) == c["item_text"]
      assert px(rule(".wx-app .wx-detail-head.wx-item")["padding-left"]) == c["item_text"]
      assert px(rule(".wx-app .wx-chips.wx-item")["margin-left"]) == c["item_text"]
      # Words at 38: a related row's label, a subtask's title, a block's name.
      assert related_left + c["row_mark"] + px(related["gap"]) == c["text"]
      assert Enum.at(box(subtask["padding"]), 3) == c["text"]
      assert block_left + c["row_mark"] + px(block["gap"]) == c["text"]
      # The same height and size of words.
      assert px(related["height"]) == c["row_height"]
      # A subtask is set like a list item (no background): its 22 line, 2 above and below.
      assert px(subtask["min-height"]) == 26 and box(subtask["padding"]) |> Enum.take(1) == [2]
      assert subtask["background"] in [nil, "none"]
      assert px(rule(".wx-app .wx-related-label")["font-size"]) == c["row_text_size"]
      assert px(rule(".wx-app .wx-subtask input[name=title]")["font-size"]) == c["row_text_size"]
      # Writing at 7, the boxes' left.
      assert Enum.at(box(rule(".wx-app .wx-page-text")["padding"]), 3) == c["writing"]
    end

    test "a title is one line: a pasted line break is a space", %{conn: conn, task: task, path: path} do
      {:ok, view, _} = live(conn, path)
      render_focus(view, "begin_title", %{})
      view |> element("textarea.wx-title-input") |> render_blur(%{"value" => "Lisbon\nin March "})
      assert Repo.get!(Wx.Task, task.id).title == "Lisbon in March"
    end

    test "comments: text and who · when, the newest one's bubble with the count, a right-click menu", %{conn: conn, ann: ann, list: list, task: task, path: path} do
      bob = user!("bob")
      share!(ann, list, bob)
      mine = api!(ann, "POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "text" => "Morning flights?"}).object
      api!(bob, "POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "text" => "After noon.\nWindow seat"})
      {:ok, view, _} = live(conn, path)

      assert has_element?(view, "#comment-#{mine.id} .wx-comment-text", "Morning flights?")
      time = Calendar.strftime(Repo.get!(Wx.Comment, mine.id).created_at, "%H:%M")
      assert has_element?(view, "#comment-#{mine.id} .wx-comment-meta", "ann · #{time}")
      assert has_element?(view, "#comment-#{mine.id} .wx-page-menu button[data-copy='Morning flights?']", "Copy Text")
      assert has_element?(view, "#comment-#{mine.id} .wx-page-menu button.wx-menu-danger", "Delete Comment")
      # Someone else's: copy, not delete.
      [theirs] = for c <- Repo.all(Wx.Comment), c.author_id == bob.id, do: c
      assert has_element?(view, "#comment-#{theirs.id} .wx-page-menu", "Copy Text")
      refute has_element?(view, "#comment-#{theirs.id} .wx-page-menu", "Delete Comment")

      assert has_element?(view, "#latest-comment .wx-latest-text", "After noon.")
      assert has_element?(view, "#latest-comment .wx-latest-who", "bob")
      assert has_element?(view, "#latest-comment .wx-latest-count", "2")
    end

    test "comments: addresses are links and inline Markdown is drawn, never the comment's HTML", %{conn: conn, ann: ann, task: task, path: path} do
      text = "**Read** https://example.com/a_(b). and [the _spec_](https://example.com/spec) <b>x</b> `y*z`\nthen _snake_case_"
      c = api!(ann, "POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "text" => text}).object
      {:ok, view, _} = live(conn, path)

      p = "#comment-#{c.id} .wx-comment-text"
      assert has_element?(view, "#{p} strong", "Read")
      assert has_element?(view, ~s|#{p} a[href="https://example.com/a_(b)"][target="_blank"][rel="noopener noreferrer"]|, "https://example.com/a_(b)")
      assert has_element?(view, ~s|#{p} a[href="https://example.com/spec"] em|, "spec")
      assert has_element?(view, "#{p} code", "y*z")
      assert has_element?(view, "#{p} em", "snake_case")
      refute has_element?(view, "#{p} b")
      # What shows is the text without its marks, new lines and all (the paragraph keeps white space).
      # What shows is the text without its marks, new lines and all (the paragraph keeps white
      # space). The component's own HTML: the test's DOM drops text that's only spaces.
      html = %{spans: Wx.LinkedText.spans(text, %{}), __changed__: nil} |> WxWeb.AppLive.comment_text() |> Phoenix.HTML.Safe.to_iodata() |> IO.iodata_to_binary()
      shown = html |> String.replace(~r/<[^>]+>/, "") |> String.replace("&lt;", "<") |> String.replace("&gt;", ">")
      assert shown == Wx.CommentText.plain(text)
      assert shown == "Read https://example.com/a_(b). and the spec <b>x</b> y*z\nthen snake_case"
      # Copy Text copies what was typed; the bubble shows the text without its marks.
      assert has_element?(view, "#comment-#{c.id} .wx-page-menu button[data-copy]", "Copy Text")
      assert has_element?(view, "#latest-comment .wx-latest-text", "Read https://example.com/a_(b). and the spec")
    end

    test "no comments: no comments list and no bubble", %{conn: conn, path: path} do
      {:ok, view, _} = live(conn, path)
      refute has_element?(view, "#detail-comments")
      refute has_element?(view, "#latest-comment")
    end

    test "When, first time: a day saves at once and the popover stays open on it", %{conn: conn, task: task, path: path} do
      {:ok, view, _} = live(conn, path)
      today = Date.utc_today()
      tomorrow = Date.add(today, 1)
      assert has_element?(view, "#when-heading", "When")
      assert has_element?(view, "#when-chip .icon-calendar-16")
      refute has_element?(view, "#when-popover .wx-when-clear")
      refute has_element?(view, "#when-grid [aria-pressed=true]")
      # No shortcuts (the design): the calendar picks the day.
      refute has_element?(view, "#when-popover .wx-when-shortcut")

      view |> element("#when-grid button[data-day='#{tomorrow}']") |> render_click()
      assert Repo.get!(Wx.Task, task.id).due_date == tomorrow
      assert has_element?(view, "#when-heading", "Due " <> Wx.When.short_date(tomorrow, today))
      assert has_element?(view, "#when-grid button.wx-when-due[data-day='#{tomorrow}'][aria-pressed=true]")
      assert has_element?(view, "#when-grid button.wx-when-today[aria-current=date][data-day='#{today}']")
      assert has_element?(view, "#when-repeat-select option[selected]", "Never")
      assert has_element?(view, "#when-remind-switch[role=switch][aria-checked=false]")
      refute has_element?(view, "#when-remind-menu")
      assert has_element?(view, "#when-chip.wx-chip-set summary", "Tomorrow")
      assert has_element?(view, "#when-chip .icon-calendar-fill-16")

      view |> element("#when-grid button[data-day='#{today}']") |> render_click()
      assert has_element?(view, "#when-heading", "Due Today")
      view |> element("#when-grid button[data-day='#{tomorrow}']") |> render_click()

      # Its day picked again takes the due date off (and a repeat with it).
      view |> element("#when-grid button[data-day='#{tomorrow}']") |> render_click()
      assert Repo.get!(Wx.Task, task.id).due_date == nil
      assert has_element?(view, "#when-heading", "When")
    end

    test "When: the calendar browses without writing", %{conn: conn, task: task, path: path} do
      {:ok, view, _} = live(conn, path)
      today = Date.utc_today()

      revision = Repo.get!(Wx.Task, task.id).revision
      next = today |> Date.beginning_of_month() |> Date.shift(month: 1)
      view |> element("#when-popover button[aria-label='Next month']") |> render_click()
      assert has_element?(view, "#when-month-title", Calendar.strftime(next, "%B %Y"))
      assert Repo.get!(Wx.Task, task.id).revision == revision

      view |> element("#when-grid button[data-day='#{next}']") |> render_click()
      assert Repo.get!(Wx.Task, task.id).due_date == next
    end

    test "When: the week starts on the account's day", %{conn: conn, ann: ann, path: path} do
      api!(ann, "POST", "settings", %{"id" => Wx.UUIDv7.generate(), "key" => "start_week", "value" => "sunday"})
      {:ok, view, _} = live(conn, path)
      assert render(view) =~ ~r/<div class="wx-when-weekdays" role="row">\s*<span role="columnheader" title="Sunday"/
    end

    test "When: Repeat is a menu at the row's right; picking saves", %{conn: conn, task: task, path: path} do
      {:ok, view, _} = live(conn, path)
      today = Date.utc_today()
      assert has_element?(view, "#when-repeat label[for=when-repeat-select]", "Repeat")
      assert has_element?(view, "#when-repeat-select option[selected]", "Never")

      view |> form("#when-repeat", %{"repeat" => "week:2"}) |> render_change()
      task = Repo.get!(Wx.Task, task.id)
      # Nothing repeats without a date: an undated to-do becomes due today.
      assert {task.recurrence_type, task.recurrence_interval, task.due_date} == {"week", 2, today}
      assert has_element?(view, "#when-repeat-select option[selected]", "Every 2 weeks")
      assert has_element?(view, "#when-chip summary .wx-chip-repeat")

      view |> form("#when-repeat", %{"repeat" => ""}) |> render_change()
      assert Repo.get!(Wx.Task, task.id).recurrence_type == nil
      assert Repo.get!(Wx.Task, task.id).due_date == today

      # Taking the date off stops the repeat.
      view |> form("#when-repeat", %{"repeat" => "day:1"}) |> render_change()
      view |> element("#when-grid button[data-day='#{today}']") |> render_click()
      task = Repo.get!(Wx.Task, task.id)
      assert {task.recurrence_type, task.due_date} == {nil, nil}
    end

    test "When: Repeat's Custom… sets every n units, and weekdays for weeks", %{conn: conn, task: task, path: path} do
      {:ok, view, _} = live(conn, path)
      today = Date.utc_today()
      refute has_element?(view, "#when-custom")

      # Custom… on an undated to-do: due today, every week on today's weekday.
      view |> form("#when-repeat", %{"repeat" => "custom"}) |> render_change()
      t = Repo.get!(Wx.Task, task.id)
      assert {t.recurrence_type, t.recurrence_interval, t.recurrence_days, t.due_date} == {"week", 1, [Date.day_of_week(today)], today}
      assert has_element?(view, "#when-repeat-select option[value=custom][selected]", "Custom…")
      assert has_element?(view, "#when-unit option[value=week][selected]", "week")
      assert has_element?(view, "#when-repeat-days button[aria-pressed=true]", Enum.at(~w(M T W T F S S), Date.day_of_week(today) - 1))

      # Another day on, then off again; the last one stays on.
      other = rem(Date.day_of_week(today), 7) + 1
      view |> element("#when-repeat-days button[phx-value-day='#{other}']") |> render_click()
      assert Repo.get!(Wx.Task, task.id).recurrence_days == Enum.sort([Date.day_of_week(today), other])
      assert has_element?(view, "#when-repeat-result", "Every week on ")
      view |> element("#when-repeat-days button[phx-value-day='#{other}']") |> render_click()
      view |> element("#when-repeat-days button[phx-value-day='#{Date.day_of_week(today)}']") |> render_click()
      assert Repo.get!(Wx.Task, task.id).recurrence_days == [Date.day_of_week(today)]

      # Every 3 months: the days go, and the result reads it.
      view |> form("#when-custom-every", %{"every" => "3", "unit" => "week"}) |> render_change()
      assert Repo.get!(Wx.Task, task.id).recurrence_interval == 3
      view |> form("#when-custom-every", %{"every" => "3", "unit" => "month"}) |> render_change()
      t = Repo.get!(Wx.Task, task.id)
      assert {t.recurrence_type, t.recurrence_interval, t.recurrence_days} == {"month", 3, nil}
      refute has_element?(view, "#when-repeat-days")
      assert has_element?(view, "#when-repeat-result", "Every 3 months")
      assert has_element?(view, "#when-unit option[value=month][selected]", "months")

      # A menu choice closes it.
      view |> form("#when-repeat", %{"repeat" => "week:1"}) |> render_change()
      refute has_element?(view, "#when-custom")
      assert has_element?(view, "#when-repeat-select option[selected]", "Weekly")

      # Opened again on a to-do with weekdays: the editor shows them.
      t = Repo.get!(Wx.Task, task.id)
      {:ok, _} = Wx.Tasks.update(Repo.get!(Wx.User, t.created_by_id), t.id, %{"revision" => t.revision, "recurrence_days" => [1, 4]})
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#when-repeat-select option[value=custom][selected]")
      assert has_element?(view, "#when-repeat-days button[phx-value-day='1'][aria-pressed=true]")
      assert has_element?(view, "#when-repeat-result", "Every week on Mon, Thu")
    end

    test "When: a repeat counts from its due date, or the day it's completed", %{conn: conn, task: task, path: path} do
      {:ok, view, _} = live(conn, path)
      refute has_element?(view, "#when-repeat-from")
      view |> form("#when-repeat", %{"repeat" => "week:1"}) |> render_change()
      assert has_element?(view, "#when-repeat-from option[value=due][selected]", "Due date")
      view |> form("#when-repeat-from", %{"from" => "completed"}) |> render_change()
      assert Repo.get!(Wx.Task, task.id).recurrence_from == "completed"
      assert has_element?(view, "#when-repeat-from option[value=completed][selected]", "Completion date")
      # Another repeat keeps it; Never takes it, and the line, away.
      view |> form("#when-repeat", %{"repeat" => "month:1"}) |> render_change()
      assert has_element?(view, "#when-repeat-from option[value=completed][selected]")
      view |> form("#when-repeat", %{"repeat" => ""}) |> render_change()
      refute has_element?(view, "#when-repeat-from")
      assert Repo.get!(Wx.Task, task.id).recurrence_from == nil
    end

    test "When: Remind me's switch, its day menu and time field", %{conn: conn, ann: ann, task: task, path: path} do
      due = Date.add(Date.utc_today(), 10)
      api!(ann, "PUT", "tasks/#{task.id}", %{"revision" => Repo.get!(Wx.Task, task.id).revision, "due_date" => Date.to_iso8601(due)})
      {:ok, view, _} = live(conn, path)

      # On: on due date at 09:00, with the day menu and the time beside it.
      view |> element("#when-remind-switch") |> render_click()
      [r] = Repo.all(Wx.Reminder)
      assert {r.mode, r.day_offset, r.local_time, r.time_zone} == {"relative", 0, ~T[09:00:00], "Etc/UTC"}
      assert has_element?(view, "#when-remind-switch[aria-checked=true]")
      assert has_element?(view, "#when-offset option[value='0'][selected]", "Same day")
      assert has_element?(view, "#when-offset option[value='-1'][title='#{Wx.When.short_date(Date.add(due, -1), Date.utc_today())}']", "1 day before")
      assert has_element?(view, "#when-offset option[value='custom']", "Custom…")
      assert has_element?(view, "#when-clock input[type=time][value='09:00']")
      # The day it fires on at the line's right.
      assert has_element?(view, "#when-remind-day", Wx.When.short_date(due, Date.utc_today()))
      refute has_element?(view, "#when-fixed")

      view |> form("#when-offset", %{"offset" => "-1"}) |> render_change()
      assert Repo.get!(Wx.Reminder, r.id).remind_at == DateTime.new!(Date.add(due, -1), ~T[09:00:00.000000], "Etc/UTC")
      assert has_element?(view, "#when-remind-summary", "1 day before at 09:00")

      view |> form("#when-clock", %{"time" => "18:00"}) |> render_change()
      assert Repo.get!(Wx.Reminder, r.id).local_time == ~T[18:00:00]
      assert has_element?(view, "#when-remind-summary", "1 day before at 18:00")

      # Weekly reads as the weekday.
      api!(ann, "PUT", "tasks/#{task.id}", %{"revision" => Repo.get!(Wx.Task, task.id).revision, "recurrence_type" => "week", "recurrence_interval" => 1})
      # The write from elsewhere reaches the page (its refresh, without waiting out the coalescing).
      send(view.pid, :refresh)
      weekday = Calendar.strftime(Date.add(due, -1), "%A")
      assert has_element?(view, "#when-remind-summary", "Every #{weekday} at 18:00")

      # Custom: fixed where it is now, and a day field shows.
      view |> form("#when-offset", %{"offset" => "custom"}) |> render_change()
      r = Repo.get!(Wx.Reminder, r.id)
      assert {r.mode, r.remind_at} == {"fixed", DateTime.new!(Date.add(due, -1), ~T[18:00:00.000000], "Etc/UTC")}
      assert has_element?(view, "#when-offset option[value='custom'][selected]")
      assert has_element?(view, "#when-fixed input[type=date][value='#{Date.add(due, -1)}']")
      # The menu takes the row; the date and the time sit side by side under it.
      # The menu stays at the left; the day at its right becomes a button that opens a calendar.
      assert has_element?(view, "#when-remind-menu .wx-when-line > #when-offset + #when-fixed.wx-when-custom")
      refute has_element?(view, "#when-remind-day")

      # Off removes it.
      view |> element("#when-remind-switch") |> render_click()
      assert Repo.get!(Wx.Reminder, r.id).deleted_at
      assert has_element?(view, "#when-remind-switch[aria-checked=false]")
      refute has_element?(view, "#when-remind-menu")
    end

    test "When: changing the day keeps the zone the reminder was set in", %{conn: conn, ann: ann, task: task, path: path} do
      due = Date.add(Date.utc_today(), 10)
      api!(ann, "PUT", "tasks/#{task.id}", %{"revision" => Repo.get!(Wx.Task, task.id).revision, "due_date" => Date.to_iso8601(due)})
      api!(ann, "POST", "reminders", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "mode" => "relative", "day_offset" => -1,
                                       "local_time" => "18:00", "time_zone" => "America/New_York"})
      {:ok, view, _} = live(conn, path)
      view |> form("#when-offset", %{"offset" => "0"}) |> render_change()
      [r] = Repo.all(Wx.Reminder)
      assert {r.day_offset, r.time_zone} == {0, "America/New_York"}
      assert DateTime.compare(r.remind_at, Wx.ReminderRule.at(due, ~T[18:00:00], "America/New_York")) == :eq
    end

    test "When: an undated to-do's reminder is a day and a time", %{conn: conn, task: task, path: path} do
      {:ok, view, _} = live(conn, path)
      view |> element("#when-remind-switch") |> render_click()
      [r] = Repo.all(Wx.Reminder)
      tomorrow = Date.add(Date.utc_today(), 1)
      assert {r.mode, r.day_offset, r.remind_at} == {"fixed", nil, DateTime.new!(tomorrow, ~T[09:00:00.000000], "Etc/UTC")}
      refute has_element?(view, "#when-offset")
      # Reminder with no due date: the heading says so, and the line reads Date with its button.
      assert has_element?(view, "#when-heading", "Reminder")
      assert has_element?(view, "#when-remind-menu .wx-when-line-label", "Date")

      day = Date.add(Date.utc_today(), 3)
      view |> form("#when-fixed", %{"date" => Date.to_iso8601(day)}) |> render_change()
      view |> form("#when-clock", %{"time" => "12:00"}) |> render_change()
      assert Repo.get!(Wx.Reminder, r.id).remind_at == DateTime.new!(day, ~T[12:00:00.000000], "Etc/UTC")
      assert Repo.get!(Wx.Task, task.id).due_date == nil
      assert has_element?(view, "#when-chip.wx-chip-set summary", "12:00")
    end

    test "When: a time that has passed isn't set", %{conn: conn, path: path} do
      {:ok, view, _} = live(conn, path)
      view |> element("#when-remind-switch") |> render_click()
      [r] = Repo.all(Wx.Reminder)
      view |> form("#when-fixed", %{"date" => Date.to_iso8601(Date.add(Date.utc_today(), -1))}) |> render_change()
      assert Repo.get!(Wx.Reminder, r.id).remind_at == r.remind_at
      # Said in the popover, under the fields, until the next reminder change.
      assert has_element?(view, "#when-remind-menu .wx-when-problem[role=alert]", "That time has already passed.")
      view |> form("#when-clock", %{"time" => "12:00"}) |> render_change()
      refute has_element?(view, ".wx-when-problem")
    end

    test "When: Clear all takes the due date, repeat and only my reminder", %{conn: conn, ann: ann, list: list, task: task, path: path} do
      bob = user!("bob")
      share!(ann, list, bob)
      due = Date.add(Date.utc_today(), 10)
      api!(ann, "PUT", "tasks/#{task.id}", %{"revision" => Repo.get!(Wx.Task, task.id).revision, "due_date" => Date.to_iso8601(due), "recurrence_type" => "day", "recurrence_interval" => 1})
      at = DateTime.new!(due, ~T[08:00:00], "Etc/UTC") |> DateTime.to_iso8601()
      mine = api!(ann, "POST", "reminders", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "remind_at" => at}).object
      theirs = api!(bob, "POST", "reminders", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "remind_at" => at}).object

      {:ok, view, _} = live(conn, path)
      # At once, with no question (the design), even on a shared list.
      refute has_element?(view, "#when-popover .wx-when-clear[data-confirm]")
      view |> element("#when-popover .wx-when-clear") |> render_click()
      task = Repo.get!(Wx.Task, task.id)
      assert {task.due_date, task.recurrence_type} == {nil, nil}
      assert Repo.get!(Wx.Reminder, mine.id).deleted_at
      refute Repo.get!(Wx.Reminder, theirs.id).deleted_at
      refute has_element?(view, "#when-popover .wx-when-clear")
    end

    test "the comment field offers the list's other members to @mention", %{conn: conn, ann: ann, list: list, path: path} do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#comment-text[data-mentions='[]']")
      assert has_element?(view, "#comment-form #comment-mentions[phx-update=ignore][hidden]")

      bob = user!("bob")
      share!(ann, list, bob)
      {:ok, view, _} = live(conn, path)
      # The others, not me: what auto-complete offers (assets/js/mentions.js).
      assert has_element?(view, ~s(#comment-text[data-mentions='["#{bob.name}"]']))
    end

    test "the Who popover: everyone it can be assigned to, a check by who has it; alone it says to share", %{conn: conn, ann: ann, list: list, task: task, path: path} do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#who-chip .wx-menu-note", "Share the list to assign others")

      bob = user!("bob")
      share!(ann, list, bob)
      {:ok, view, _} = live(conn, path)
      refute has_element?(view, "#who-chip .wx-menu-note")
      view |> element("#who-chip .wx-assign-row[phx-value-assignee='#{bob.id}']") |> render_click()
      assert Repo.get!(Wx.Task, task.id).assignee_id == bob.id
      assert has_element?(view, "#who-chip.wx-chip-set summary", "bob")
      assert has_element?(view, "#who-chip .wx-assign-row.wx-on .wx-assign-check")

      # Picked again: nobody has it.
      view |> element("#who-chip .wx-assign-row.wx-on") |> render_click()
      assert Repo.get!(Wx.Task, task.id).assignee_id == nil
      assert has_element?(view, "#who-chip summary", "Who")
    end

    test "an address with a to-do of someone else's says nothing about it, asked to delete it beside other lists too", %{conn: conn, ann: ann, list: list} do
      bob = user!("bob")
      secret = task!(bob, list!(bob, "Private"), "Surprise for Ann")
      mine = task!(ann, list, "Water the plants")
      other = list!(ann, "Garden")

      asked = fn task ->
        {:ok, view, _} = live(conn, "/app/lists/#{other.id}?beside=#{list.id}&task=#{task.id}&in=1")
        render_hook(view, "key", %{"key" => "delete"})
        render(view)
      end

      # (Mine is asked about: the test does what it says.)
      assert asked.(mine) =~ "Delete “Water the plants”?"
      refute asked.(secret) =~ "Surprise"
    end

    test "opened from elsewhere, a pill after Who names its list and goes there", %{conn: conn, ann: ann, list: list, task: task, path: path} do
      {:ok, view, _} = live(conn, path)
      refute has_element?(view, ".wx-chip-list")

      {:ok, view, _} = live(conn, "/app/smart/all?task=#{task.id}")
      assert has_element?(view, "#who-chip ~ #list-chip", list.title)
      assert has_element?(view, "#list-chip[aria-label='Open the list #{list.title}']")
      # Where the list and the item are beside each other, the item stays open; on a phone it's only the list.
      view |> element("#list-chip-phone") |> render_click()
      assert_patch(view, "/app/lists/#{list.id}")
      {:ok, view, _} = live(conn, "/app/smart/all?task=#{task.id}")
      view |> element("#list-chip") |> render_click()
      assert_patch(view, "/app/lists/#{list.id}?task=#{task.id}")
      assert has_element?(view, "#detail-title", task.title)
      refute has_element?(view, ".wx-chip-list")

      # Beside other lists: in place of the one it's open from, or to its list when that's open too.
      other = list!(ann, "Garden")
      {:ok, view, _} = live(conn, "/app/lists/#{other.id}?beside=all&task=#{task.id}&in=1")
      view |> element("#list-chip") |> render_click()
      assert_patch(view, "/app/lists/#{other.id}?beside=#{list.id}&task=#{task.id}&in=1")
      {:ok, view, _} = live(conn, "/app/lists/#{list.id}?beside=all&task=#{task.id}&in=1")
      view |> element("#list-chip") |> render_click()
      assert_patch(view, "/app/lists/#{list.id}?beside=all&task=#{task.id}")
    end

    test "the Who popover offers an agent once it's on the list, drawn as its hexagon", %{conn: conn, ann: ann, list: list, path: path} do
      {:ok, %{agent: claude}} = Wx.Agents.create(ann, "Claude")
      claude = Repo.update!(Ecto.Changeset.change(claude, agent_color: "teal"))
      row = "#who-chip .wx-assign-row[phx-value-assignee='#{claude.id}']"
      # Not on the list: not offered (nothing is shared with it by accident).
      {:ok, view, _} = live(conn, path)
      refute has_element?(view, row)
      {:ok, _} = Wx.Api.Router.call("POST", "list_memberships", %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "agent_id" => claude.id}, ann)
      {:ok, view, _} = live(conn, path)
      # Its hexagon in its colour, not "C" in a circle.
      assert has_element?(view, "#{row} svg.wx-agent-avatar path[style='fill:var(--agent-teal)']")
      assert has_element?(view, "#{row} svg.wx-agent-avatar rect.wx-agent-eye")
      refute has_element?(view, "#{row} .wx-initials")
      # A person stays round.
      refute has_element?(view, "#who-chip .wx-assign-row[phx-value-assignee='#{ann.id}'] svg.wx-agent-avatar")
    end

    test "related items: their mark and label, and an unlink button", %{conn: conn, ann: ann, list: list, task: task, path: path} do
      note = item!(ann, list, "Packing", "page")
      link = api!(ann, "POST", "item_links", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "other_task_id" => note.id}).object
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#related-#{link.id} svg.wx-related-mark.wx-related-page")
      assert has_element?(view, "#related-#{link.id} .wx-related-label", "Packing")
      view |> element("#related-#{link.id} button.wx-unlink") |> render_click()
      refute has_element?(view, "#related-#{link.id}")
    end

    test "a page or link item: Turn into to-do is in the ⋯ menu", %{conn: conn, ann: ann, list: list} do
      note = item!(ann, list, "Ideas", "page")
      {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{note.id}")
      view |> element("#comment-bar .wx-more .wx-menu button.wx-turn") |> render_click()
      assert Repo.get!(Wx.Task, note.id).kind == "todo"
      assert has_element?(view, ".wx-detail-head input[type=checkbox]")
    end

    test "an open to-do: Turn into page is in the ⋯ menu; a completed one has none", %{conn: conn, ann: ann, list: list} do
      todo = item!(ann, list, "Ideas", "todo")
      {:ok, view, _} = live(conn, "/app/lists/#{list.id}?task=#{todo.id}")
      turn = "#comment-bar .wx-more .wx-menu button.wx-turn"
      view |> element(".wx-detail-head input[type=checkbox]") |> render_click()
      refute has_element?(view, turn)
      # Asked for anyway (an old page), it's refused and stays completed.
      render_click(view, "turn_into_page", %{"id" => todo.id})
      assert %{kind: "todo", completed: true} = Repo.get!(Wx.Task, todo.id)
      view |> element(".wx-detail-head input[type=checkbox]") |> render_click()
      view |> element(turn, "Turn into page") |> render_click()
      assert Repo.get!(Wx.Task, todo.id).kind == "page"
      refute has_element?(view, ".wx-detail-head input[type=checkbox]")
      assert has_element?(view, turn, "Turn into to-do")
    end
  end

  test "Settings has no choice of detail style", %{conn: conn} do
    {:ok, view, _} = live(conn, "/app/settings/appearance")
    refute render(view) =~ "To-do details"
  end
end
