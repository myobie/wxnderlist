defmodule WxWeb.MCPTest do
  use WxWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Wx.SyncHelpers
  alias Wx.Repo

  defp rpc(conn, token, method, params \\ %{}, id \\ 1) do
    conn
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("content-type", "application/json")
    |> post("/mcp", Jason.encode!(%{jsonrpc: "2.0", id: id, method: method, params: params}))
  end

  defp tool(conn, token, name, args) do
    body = conn |> rpc(token, "tools/call", %{name: name, arguments: args}) |> json_response(200)
    %{"result" => %{"content" => [%{"text" => text}], "isError" => error?}} = body
    {error?, if(error?, do: text, else: Jason.decode!(text))}
  end

  setup do
    ann = user!("ann")
    %{ann: ann, token: Wx.Accounts.issue_token(ann, "agent")}
  end

  test "initialize, list tools, and auth", %{conn: conn, token: token} do
    assert %{"result" => %{"serverInfo" => %{"name" => "wxnderlist"}, "capabilities" => %{"tools" => _}}} =
             conn |> rpc(token, "initialize", %{protocolVersion: "2025-06-18"}) |> json_response(200)

    names = conn |> rpc(token, "tools/list") |> json_response(200) |> get_in(["result", "tools"]) |> Enum.map(& &1["name"])
    assert "add_task" in names and "search" in names
    # A person's URL has no agent work queue ("check my inbox" means their Inbox list).
    refute "work_queue" in names or "claim" in names

    assert build_conn() |> post("/mcp", %{jsonrpc: "2.0", id: 1, method: "ping"}) |> response(401)
    assert build_conn() |> get("/mcp") |> response(405)
    # How Claude Code asks for a server stream: 405 (there's none), never 406, which it took as
    # "can't connect". Its posts accept both JSON and a stream.
    assert build_conn() |> put_req_header("authorization", "Bearer #{token}") |> put_req_header("accept", "text/event-stream") |> get("/mcp") |> response(405)

    assert %{"result" => %{}} =
             build_conn()
             |> put_req_header("authorization", "Bearer #{token}")
             |> put_req_header("accept", "application/json, text/event-stream")
             |> put_req_header("content-type", "application/json")
             |> post("/mcp", Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "ping"}))
             |> json_response(200)

    # Notifications get 202 with no body.
    assert build_conn() |> put_req_header("authorization", "Bearer #{token}") |> post("/mcp", %{jsonrpc: "2.0", method: "notifications/initialized"}) |> response(202)
  end

  test "every tool answers with structured content that's an object (a list of to-dos too)", %{conn: conn, ann: ann, token: token} do
    task!(ann, inbox!(ann), "Oat milk")

    for {name, args} <- [{"tasks", %{list: "Inbox"}}, {"search", %{query: "oat"}}, {"lists", %{}}] do
      result = conn |> rpc(token, "tools/call", %{name: name, arguments: args}) |> json_response(200) |> Map.fetch!("result")
      assert %{"isError" => false, "structuredContent" => structured} = result
      assert is_map(structured), "#{name} answered with #{inspect(structured)}"
    end

    result = conn |> rpc(token, "tools/call", %{name: "tasks", arguments: %{list: "Inbox"}}) |> json_response(200) |> Map.fetch!("result")
    assert [%{"title" => "Oat milk"}] = result["structuredContent"]["results"]
  end

  test "an agent adds, updates, comments on and finds to-dos; others see the writes", %{conn: conn, ann: ann, token: token} do
    bob = user!("bob")
    list = list!(ann, "Trip")
    share!(ann, list, bob)
    Phoenix.PubSub.subscribe(Wx.PubSub, Wx.Api.Broadcast.topic(bob.id))

    {false, %{"added" => added, }} = tool(conn, token, "add_task", %{list: "Trip", title: "book hotel tomorrow *"})
    assert added["starred"] and added["due_date"] == Date.to_iso8601(Date.add(Date.utc_today(), 1))
    assert_receive {:wx_change, _}

    {false, %{"updated" => updated}} = tool(conn, token, "update_task", %{task: "book hotel", completed: true, repeat: "week:2"})
    assert updated["completed"] and updated["repeats"] == "every 2 week"
    # Weekly on days, and a plain repeat after it takes the days off.
    {false, %{"updated" => updated}} = tool(conn, token, "update_task", %{task: added["id"], repeat: "week:mon,thu"})
    assert updated["repeats"] == "every 1 week on Mon, Thu"
    {false, %{"updated" => updated}} = tool(conn, token, "update_task", %{task: added["id"], repeat_from: "completion"})
    assert updated["repeats"] == "every 1 week on Mon, Thu from completion"
    assert {true, "repeat_from must be due or completion" <> _} = tool(conn, token, "update_task", %{task: added["id"], repeat_from: "creation"})
    {false, %{"updated" => updated}} = tool(conn, token, "update_task", %{task: added["id"], repeat_from: "due"})
    assert updated["repeats"] == "every 1 week on Mon, Thu"
    {false, %{"updated" => updated}} = tool(conn, token, "update_task", %{task: added["id"], repeat: "week:2"})
    assert updated["repeats"] == "every 2 week"
    for bad <- ["week:abc", "week:0", "week:1:2", "month:mon", "often", 3] do
      assert {true, message} = tool(conn, token, "update_task", %{task: added["id"], repeat: bad})
      assert inspect(message) =~ "repeat must be"
    end

    {false, %{"added_comment" => _}} = tool(conn, token, "comment", %{task: added["id"], text: "Booked the one by the beach"})
    {false, detail} = tool(conn, token, "task", %{task: added["id"]})
    assert [%{"text" => "Booked the one by the beach", "author" => "ann"}] = detail["comments"]

    # It was completed: search finds open to-dos unless asked.
    {false, []} = tool(conn, token, "search", %{query: "beach"})
    {false, found} = tool(conn, token, "search", %{query: "beach", status: "all"})
    assert Enum.any?(found, &(&1["id"] == added["id"]))

    {false, %{"lists" => lists}} = tool(conn, token, "lists", %{})
    assert Enum.any?(lists, &(&1["title"] == "Trip"))

    {true, message} = tool(conn, token, "tasks", %{list: "Nope"})
    assert message =~ "No list"

    {false, %{"deleted" => "book hotel"}} = tool(conn, token, "delete_task", %{task: added["id"]})
    assert Repo.get!(Wx.Task, added["id"]).deleted_at
  end

  # What a page's blocks are now: kind and text (a row's id for a subtask).
  defp page_blocks(task_id) do
    page = Repo.one(from p in Wx.Page, where: p.task_id == ^task_id and is_nil(p.deleted_at))
    for b <- Wx.Pages.blocks(page), do: {b["kind"], b["text"] || b["ref"]}
  end

  # A subtask row with no block on the page, as an older app or the sync API makes it.
  defp subtask_row!(user, task_id, title) do
    last = Repo.one(from s in Wx.Subtask, where: s.task_id == ^task_id and is_nil(s.deleted_at), select: max(s.position))
    params = %{"id" => Wx.UUIDv7.generate(), "task_id" => task_id, "title" => title, "position" => Wx.FractionalIndex.key_between!(last, nil)}
    {:ok, %{object: s}} = Wx.Api.Router.call("POST", "subtasks", params, user)
    s.id
  end

  defp notes?(task_id), do: Repo.exists?(from n in Wx.Note, where: n.task_id == ^task_id)

  test "write_page with no page yet makes one: its subtasks placed first, then the writing (never a note)", %{conn: conn, ann: ann, token: token} do
    task = task!(ann, list!(ann, "Trip"), "Pack")
    sub = subtask_row!(ann, task.id, "passport")

    {false, page} = tool(conn, token, "write_page", %{task: task.id, text: "Bring:\nthe charger"})
    assert keys(page) == shape("page")
    assert %{"text" => "[ ] passport\nBring:\nthe charger", "created_by" => "ann", "created_by_id" => ann_id} = page
    assert ann_id == ann.id and utc!(page["created_at"])
    assert page_blocks(task.id) == [{"subtask", sub}, {"text", "Bring:\nthe charger"}]

    # The task tool shows the same page.
    {false, detail} = tool(conn, token, "task", %{task: task.id})
    assert detail["page"] == page and not Map.has_key?(detail, "notes")
    refute notes?(task.id)

    {true, message} = tool(conn, token, "write_page", %{task: task.id, text: ""})
    assert message =~ "Nothing to write"
    {true, message} = tool(conn, token, "write_page", %{task: task.id})
    assert message =~ "Missing arguments"
  end

  test "write_page on a page that ends with writing adds a line to that block", %{conn: conn, ann: ann, token: token} do
    task = task!(ann, list!(ann, "Trip"), "Pack")
    {:ok, _} = Wx.Pages.create(ann, task.id, [%{"id" => "b1", "kind" => "text", "text" => "Plan", "style" => "heading"}, %{"id" => "b2", "kind" => "text", "text" => "Light bags"}])

    {false, page} = tool(conn, token, "write_page", %{task: task.id, text: "Bring a book"})
    assert page["text"] == "# Plan\nLight bags\nBring a book"
    assert page_blocks(task.id) == [{"text", "Plan"}, {"text", "Light bags\nBring a book"}]
    refute notes?(task.id)
  end

  test "write_page on a page that ends with a subtask writes after everything, placing what no block places first", %{conn: conn, ann: ann, token: token} do
    task = task!(ann, list!(ann, "Trip"), "Pack")
    a = subtask_row!(ann, task.id, "passport")
    {:ok, _} = Wx.Pages.create(ann, task.id, [%{"id" => "b1", "kind" => "text", "text" => "Plan"}, %{"id" => "b2", "kind" => "subtask", "ref" => a}])
    b = subtask_row!(ann, task.id, "charger")

    {false, page} = tool(conn, token, "write_page", %{task: task.id, text: "Then lunch"})
    assert page["text"] == "Plan\n[ ] passport\n[ ] charger\nThen lunch"
    assert page_blocks(task.id) == [{"text", "Plan"}, {"subtask", a}, {"subtask", b}, {"text", "Then lunch"}]
    refute notes?(task.id)
  end

  test "write_page turns what typing would into blocks: subtasks and links made and placed where they were written", %{conn: conn, ann: ann, token: token} do
    task = task!(ann, list!(ann, "Trip"), "Pack")

    {false, page} = tool(conn, token, "write_page", %{task: task.id, text: "## Bring\n[ ] passport\n[x] charger\nexample.com/map\n---\n- light bags\n- a book"})
    assert page["text"] == "## Bring\n[ ] passport\n[x] charger\nhttps://example.com/map\n---\n- light bags\n- a book"

    [passport, charger] = Repo.all(from s in Wx.Subtask, where: s.task_id == ^task.id, order_by: s.position)
    assert {passport.title, passport.completed, charger.title, charger.completed} == {"passport", false, "charger", true}
    [link] = Repo.all(from l in Wx.Link, where: l.task_id == ^task.id)
    assert link.url == "https://example.com/map"
    assert [{"text", "Bring"}, {"subtask", passport.id}, {"subtask", charger.id}, {"link", link.id}, {"divider", nil}, {"text", "light bags\na book"}] == page_blocks(task.id)
  end

  test "write_page reads Markdown: bold, italic and code become marks on the stored blocks, the markers taken out", %{conn: conn, ann: ann, token: token} do
    task = task!(ann, list!(ann, "Trip"), "Pack")

    {false, page} = tool(conn, token, "write_page", %{task: task.id, text: "Take **one** bag and `wx page write`\n### Then\n- *light* shoes"})
    assert page["text"] == "Take one bag and wx page write\n## Then\n- light shoes"

    page = Repo.one(from p in Wx.Page, where: p.task_id == ^task.id and is_nil(p.deleted_at))
    assert [
             %{"text" => "Take one bag and wx page write", "marks" => [%{"name" => "bold", "start" => 5, "end" => 8}, %{"name" => "code", "start" => 17, "end" => 30}]},
             %{"text" => "Then", "style" => "subheading"},
             %{"text" => "light shoes", "style" => "bullet", "marks" => [%{"name" => "italic", "start" => 0, "end" => 5}]}
           ] = Wx.Pages.blocks(page)
  end

  test "add_item's text is written as write_page writes it: Markdown, with its subtasks made", %{conn: conn, ann: ann, token: token} do
    list!(ann, "Trip")

    {false, %{"added" => item}} = tool(conn, token, "add_item", %{list: "Trip", kind: "page", title: "Plan", text: "## Steps\n- [ ] Book **flights**\nPack *light*"})
    [sub] = Repo.all(from s in Wx.Subtask, where: s.task_id == ^item["id"])
    assert sub.title == "Book flights"
    assert page_blocks(item["id"]) == [{"text", "Steps"}, {"subtask", sub.id}, {"text", "Pack light"}]
  end

  test "replace_in_page replaces words found once, keeps the block's style, and refuses (writing nothing) when they're there 0 or several times", %{conn: conn, ann: ann, token: token} do
    task = task!(ann, list!(ann, "Trip"), "Pack")
    {:ok, _} = Wx.Pages.create(ann, task.id, [%{"id" => "b1", "kind" => "text", "text" => "Trip to Rome", "style" => "heading"}, %{"id" => "b2", "kind" => "text", "text" => "Rome in May, then Rome again"}])

    {false, page} = tool(conn, token, "replace_in_page", %{task: task.id, old: "Trip to Rome", new: "Trip to Paris"})
    assert keys(page) == shape("page")
    assert page["text"] == "# Trip to Paris\nRome in May, then Rome again"

    {true, message} = tool(conn, token, "replace_in_page", %{task: task.id, old: "Rome", new: "Paris"})
    assert message =~ "on the page 2 times"
    {true, message} = tool(conn, token, "replace_in_page", %{task: task.id, old: "Lisbon", new: "Paris"})
    assert message =~ "matched 0 times"
    {true, message} = tool(conn, token, "replace_in_page", %{task: task.id, old: "Paris\nRome", new: "x"})
    assert message =~ "one block of the page into the next"

    # An empty new deletes the words.
    {false, page} = tool(conn, token, "replace_in_page", %{task: task.id, old: ", then Rome again", new: ""})
    assert page["text"] == "# Trip to Paris\nRome in May"
    assert page_blocks(task.id) == [{"text", "Trip to Paris"}, {"text", "Rome in May"}]

    # No page: nothing to find.
    other = task!(ann, list!(ann, "Home"), "Paint")
    {true, message} = tool(conn, token, "replace_in_page", %{task: other.id, old: "wall", new: "door"})
    assert message =~ "matched 0 times"
  end

  test "add_subtask places the subtask on the page, at its end, after what no block placed yet", %{conn: conn, ann: ann, token: token} do
    task = task!(ann, list!(ann, "Trip"), "Pack")
    # No page yet: it makes one.
    {false, %{"added_subtask" => %{"id" => a}}} = tool(conn, token, "add_subtask", %{task: task.id, title: "passport"})
    assert page_blocks(task.id) == [{"subtask", a}]

    {false, _} = tool(conn, token, "write_page", %{task: task.id, text: "Then lunch"})
    old = subtask_row!(ann, task.id, "charger")
    {false, %{"added_subtask" => %{"id" => b}}} = tool(conn, token, "add_subtask", %{task: task.id, title: "tickets"})
    # The one an older app added is placed first, so nothing moves.
    assert page_blocks(task.id) == [{"subtask", a}, {"text", "Then lunch"}, {"subtask", old}, {"subtask", b}]
    assert Enum.all?(Wx.Pages.draw(ann, task.id), &(&1["placed"] != false))
  end

  test "an agent adds, ticks, renames and deletes subtasks", %{conn: conn, ann: ann, token: token} do
    task = task!(ann, list!(ann, "Trip"), "Pack")
    {false, %{"added_subtask" => %{"id" => a}}} = tool(conn, token, "add_subtask", %{task: task.id, title: "passport"})
    {false, %{"added_subtask" => %{"id" => _b}}} = tool(conn, token, "add_subtask", %{task: task.id, title: "charger"})
    {false, %{"updated_subtask" => updated}} = tool(conn, token, "update_subtask", %{subtask: a, completed: true, title: "Passport"})
    assert %{"id" => ^a, "title" => "Passport", "completed" => true, "created_by" => "ann", "position" => _} = updated
    assert {:ok, _, 0} = DateTime.from_iso8601(updated["created_at"])
    assert {:ok, _, 0} = DateTime.from_iso8601(updated["updated_at"])

    {false, detail} = tool(conn, token, "task", %{task: task.id})
    assert Enum.map(detail["subtasks"], &{&1["title"], &1["completed"]}) == [{"Passport", true}, {"charger", false}]

    {false, _} = tool(conn, token, "delete_subtask", %{subtask: a})
    {false, detail} = tool(conn, token, "task", %{task: task.id})
    assert Enum.map(detail["subtasks"], & &1["title"]) == ["charger"]
    {true, _} = tool(conn, token, "update_subtask", %{subtask: Wx.UUIDv7.generate(), completed: true})
  end

  test "an agent's old connector URL works without a header; asking for one gives the public URL", %{conn: conn, ann: ann} do
    {:ok, %{agent: agent, mcp_url: url}} = Wx.Api.Router.call("POST", "agents", %{"assistant" => "claude"}, ann)
    assert url == Wx.MCP.OAuth.resource()
    # A link made before OAuth (servers no longer make them).
    {:ok, %{url: "http://localhost:4002/mcp/" <> secret}} = Wx.McpUrls.create(Wx.Repo.get!(Wx.User, agent.id), "connector")
    assert String.length(secret) >= 40

    call = fn secret, method, params ->
      build_conn() |> put_req_header("content-type", "application/json") |> post("/mcp/#{secret}", Jason.encode!(%{jsonrpc: "2.0", id: 1, method: method, params: params}))
    end

    assert %{"result" => %{"serverInfo" => _}} = call.(secret, "initialize", %{}) |> json_response(200)
    assert %{"result" => %{"isError" => false}} = call.(secret, "tools/call", %{name: "lists", arguments: %{}}) |> json_response(200)

    {:ok, %{agents: [listed]}} = Wx.Api.Router.call("GET", "agents", %{}, ann)
    assert listed.connector.last_used_at
    refute Map.has_key?(listed, :mcp_url)

    # Only the owner asks for its URL: the public one.
    bob = user!("bob")
    assert {:error, 404, _} = Wx.Api.Router.call("POST", "agents/#{agent.id}/mcp_url", %{}, bob)
    assert {:ok, %{mcp_url: %{url: public}}} = Wx.Api.Router.call("POST", "agents/#{agent.id}/mcp_url", %{}, ann)
    assert public == Wx.MCP.OAuth.resource()
    assert build_conn() |> post("/mcp/not-a-real-secret", %{jsonrpc: "2.0", id: 1, method: "ping"}) |> json_response(404)
    _ = conn
  end

  test "a URL that acts as a person doesn't work (only agents have them)", %{ann: ann} do
    secret = "a-persons-#{System.unique_integer([:positive])}"
    Wx.Repo.insert!(%Wx.McpUrls.McpUrl{id: Wx.UUIDv7.generate(), user_id: ann.id, name: "old", secret_hash: :crypto.hash(:sha256, secret)})
    assert Wx.McpUrls.lookup(secret) == nil
    assert {:error, 404, _} = Wx.Api.Router.call("POST", "mcp_urls", %{"name" => "Claude"}, ann)
  end

  defp utc!(text) do
    assert {:ok, at, 0} = DateTime.from_iso8601(text)
    assert String.ends_with?(text, "Z")
    at
  end

  # wx mcp offers the same tools and answers with the same shapes (core/Tests/WxCoreTests/MCPAnswersTests.swift).
  @fixture "../../../fixtures/mcp_tools.json" |> Path.expand(__DIR__) |> File.read!() |> Jason.decode!()
  defp shape(name), do: Enum.sort(@fixture["shapes"][name])
  defp keys(map), do: map |> Map.keys() |> Enum.sort()

  # Except open, which is only its view: wx mcp draws none.
  test "the tools are wx mcp's (fixtures/mcp_tools.json)" do
    mine = Wx.MCP.tools() |> Enum.reject(&(&1.name == "open")) |> Enum.map(&Map.delete(&1, :_meta)) |> Jason.encode!() |> Jason.decode!()
    assert Enum.map(mine, & &1["name"]) == Enum.map(@fixture["tools"], & &1["name"])
    for {m, f} <- Enum.zip(mine, @fixture["tools"]), do: assert(m == f, m["name"])
  end

  test "to-dos come with who and when: created, updated, completed, assigned, and counts", %{conn: conn, ann: ann, token: token} do
    bob = user!("bob")
    list = list!(ann, "Trip")
    share!(ann, list, bob)
    task = task!(ann, list, "Book hotel", %{"due_date" => "2026-12-24", "starred" => true})
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{task.id}", %{"revision" => reload(task).revision, "assignee_id" => bob.id}, ann)
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{task.id}", %{"revision" => reload(task).revision, "completed" => true}, bob)

    {false, [t]} = tool(conn, token, "tasks", %{list: "Trip", include_completed: true})
    assert %{"id" => id, "title" => "Book hotel", "kind" => "todo", "list" => "Trip", "list_id" => list_id, "starred" => true, "due_date" => "2026-12-24",
             "completed" => true, "completed_by" => "bob", "assigned_to" => "bob", "assigned_by" => "ann", "created_by" => "ann", "repeats" => nil, "reminder" => nil} = t
    assert id == task.id and list_id == list.id
    assert t["completed_by_id"] == bob.id and t["assignee_id"] == bob.id and t["created_by_id"] == ann.id
    assert is_binary(t["position"])
    created = utc!(t["created_at"])
    assert DateTime.compare(utc!(t["updated_at"]), created) != :lt
    assert DateTime.compare(utc!(t["completed_at"]), created) != :lt
    utc!(t["assigned_at"])
    assert t["counts"] == %{"subtasks" => 0, "subtasks_done" => 0, "comments" => 0, "links" => 0, "files" => 0}
    assert keys(t) == shape("task")

    # Not completed, nothing assigned: nil, not made up.
    open = task!(ann, list, "Pack")
    {false, %{"updated" => u}} = tool(conn, token, "update_task", %{task: open.id, title: "Pack bags"})
    assert %{"completed" => false, "completed_at" => nil, "completed_by" => nil, "assigned_to" => nil, "assignee_id" => nil, "due_date" => nil, "starred" => false} = u

    # Paging.
    {false, [first]} = tool(conn, token, "tasks", %{list: "Trip", include_completed: true, limit: 1})
    {false, [second]} = tool(conn, token, "tasks", %{list: "Trip", include_completed: true, limit: 1, offset: 1})
    assert first["id"] != second["id"]
  end

  test "the task tool shows every part of a to-do with authors and times", %{conn: conn, ann: ann, token: token} do
    bob = user!("bob")
    list = list!(ann, "Trip")
    share!(ann, list, bob)
    task = task!(ann, list, "Pack")
    other = task!(ann, list, "Tickets")
    {:ok, _} = Wx.Api.Router.call("POST", "pages", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "body" => Base.encode64(Wx.Automerge.page_new([%{"id" => "b1", "kind" => "text", "text" => "Plan"}])), "plain_text" => "Plan"}, ann)

    {false, %{"added_subtask" => %{"id" => sub}}} = tool(conn, token, "add_subtask", %{task: task.id, title: "passport"})
    {false, _} = tool(conn, token, "update_subtask", %{subtask: sub, completed: true})
    {false, _} = tool(conn, token, "add_subtask", %{task: task.id, title: "charger"})
    # A note row from before pages (nothing makes them now): notes are gone, so the task tool doesn't show or count it.
    {:ok, _note} = Wx.Notes.add(ann, task.id, "- [ ] socks")
    {:ok, _} = Wx.Api.Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "text" => "Don't forget the adapter"}, bob)
    {false, %{"added_comment" => cid, "comment" => c}} = tool(conn, token, "comment", %{task: task.id, text: "Packed it"})
    assert c["id"] == cid and c["author"] == "ann" and c["author_id"] == ann.id and c["edited_at"] == nil and utc!(c["created_at"])
    {false, %{"link" => link}} = tool(conn, token, "add_link", %{task: task.id, url: "https://example.com/list", title: "Packing list"})
    assert link["created_by"] == "ann" and link["url"] == "https://example.com/list" and utc!(link["created_at"])
    {:ok, _} = Wx.Api.Router.call("POST", "files", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "name" => "plan.pdf", "content_type" => "application/pdf", "byte_size" => 5}, bob)
    {:ok, _} = Wx.Api.Router.call("POST", "item_links", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "other_task_id" => other.id}, ann)

    {false, d} = tool(conn, token, "task", %{task: task.id})
    # The same shapes as wx mcp (fixtures/mcp_tools.json).
    assert keys(d) == shape("task") ++ shape("task_detail") |> Enum.sort()
    assert keys(d["counts"]) == shape("counts") and keys(d["page"]) == shape("page") and keys(link) == shape("link")

    for {key, name} <- [{"subtasks", "subtask"}, {"comments", "comment"}, {"files", "file"}, {"links", "link"}, {"related", "related"}],
        item <- d[key],
        do: assert(keys(item) == shape(name), key)

    assert d["counts"] == %{"subtasks" => 2, "subtasks_done" => 1, "comments" => 2, "links" => 1, "files" => 1}
    assert [%{"title" => "passport", "completed" => true, "created_by" => "ann"}, %{"title" => "charger", "completed" => false}] = d["subtasks"]
    assert Enum.all?(d["subtasks"], &(utc!(&1["created_at"]) && utc!(&1["updated_at"])))
    refute Map.has_key?(d, "notes")
    assert [%{"author" => "bob", "author_id" => bob_id, "text" => "Don't forget the adapter"}, %{"author" => "ann", "text" => "Packed it"}] = d["comments"]
    assert bob_id == bob.id and Enum.all?(d["comments"], &utc!(&1["created_at"]))
    refute Map.has_key?(d, "comments_truncated")
    assert [%{"name" => "plan.pdf", "bytes" => 5, "type" => "application/pdf", "uploaded_by" => "bob", "state" => "pending"} = f] = d["files"]
    utc!(f["created_at"])
    assert [%{"title" => "Packing list", "created_by" => "ann"}] = d["links"]
    assert [%{"id" => other_id, "title" => "Tickets", "kind" => "todo"}] = d["related"]
    assert other_id == other.id
    # The subtasks the tool added are on the page, after its writing.
    assert %{"text" => "Plan\n[x] passport\n[ ] charger", "created_by" => "ann"} = d["page"]
    utc!(d["created_at"])

    # What happened, newest first, with who and when.
    {false, %{"activity" => activity}} = tool(conn, token, "activity", %{task: task.id})
    assert [_ | _] = activity
    assert Enum.all?(activity, &(keys(&1) == shape("activity") and Enum.all?(&1["changes"], fn c -> keys(c) == shape("change") end)))
    assert Enum.all?(activity, &(utc!(&1["at"]) && is_binary(&1["actor"]) && &1["action"] in ~w(created updated deleted restored)))
    assert Enum.any?(activity, &(&1["entity"] == "comment" and String.starts_with?(&1["actor"], "bob")))
    times = Enum.map(activity, &utc!(&1["at"]))
    assert times == Enum.sort(times, {:desc, DateTime})
    {false, %{"activity" => [_]}} = tool(conn, token, "activity", %{list: "Trip", limit: 1})
    {true, _} = tool(conn, token, "activity", %{})
  end

  test "a to-do shows the latest comments, not all of them", %{conn: conn, ann: ann, token: token} do
    task = task!(ann, list!(ann, "Chat"), "Talk")
    now = DateTime.utc_now()

    rows =
      for i <- 1..105 do
        %{id: Wx.UUIDv7.generate(), task_id: task.id, list_id: task.list_id, author_id: ann.id, text: "c#{i}", revision: 1, created_at: now, updated_at: now}
      end

    Repo.insert_all(Wx.Comment, rows)
    {false, d} = tool(conn, token, "task", %{task: task.id})
    assert length(d["comments"]) == 100 and d["comments_truncated"] and d["counts"]["comments"] == 105
    # Ids are UUIDv7, so in time order (several in one millisecond may come in any order).
    newest = rows |> Enum.sort_by(& &1.id) |> Enum.take(-100) |> Enum.map(& &1.text)
    assert Enum.map(d["comments"], & &1["text"]) == newest
  end

  test "lists come with owner, members, folder, counts and times", %{conn: conn, ann: ann, token: token} do
    bob = user!("bob")
    list = list!(ann, "Trip")
    share!(ann, list, bob, "viewer")
    task!(ann, list, "Pack")
    done = task!(ann, list, "Book")
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{done.id}", %{"revision" => reload(done).revision, "completed" => true}, ann)

    {false, %{"lists" => lists}} = tool(conn, token, "lists", %{})
    assert [%{"inbox" => true, "title" => "Inbox", "shared" => false, "member_count" => 1, "my_role" => "owner"} | _] = lists
    trip = Enum.find(lists, &(&1["id"] == list.id))
    assert %{"title" => "Trip", "open" => 1, "completed" => 1, "shared" => true, "member_count" => 2, "my_role" => "owner", "created_by" => "ann", "folder" => nil} = trip
    assert trip["owner"] == %{"id" => ann.id, "name" => "ann"}
    utc!(trip["created_at"]) && utc!(trip["updated_at"])
    assert Enum.all?(lists, &(keys(&1) == shape("list")))

    {false, one} = tool(conn, token, "list", %{list: "Trip"})
    assert Map.delete(one, "members") == trip
    assert Enum.all?(one["members"], &(keys(&1) == shape("member")))
    assert Enum.sort_by(one["members"], & &1["name"]) == [
             %{"id" => ann.id, "name" => "ann", "kind" => "person", "role" => "owner", "via" => "list"},
             %{"id" => bob.id, "name" => "bob", "kind" => "person", "role" => "viewer", "via" => "list"}
           ]

    {false, %{"created" => created}} = tool(conn, token, "create_list", %{title: "Groceries"})
    assert %{"title" => "Groceries", "open" => 0, "my_role" => "owner", "created_by" => "ann"} = created
    utc!(created["created_at"])
  end

  test "a list's link names it, as its id does; nobody else's", %{conn: conn, token: token} do
    {false, %{"created" => list}} = tool(conn, token, "create_list", %{title: "Trip"})

    for ref <- [list["id"], "wx://list/" <> list["id"], "https://wx.example.com/app/lists/" <> list["id"]] do
      assert {false, %{"id" => id}} = tool(conn, token, "list", %{list: ref})
      assert id == list["id"]
    end

    cat = user!("cat")
    assert {true, _} = tool(conn, token, "list", %{list: "wx://list/" <> inbox!(cat).id})
  end

  test "a list in a shared folder is shared with the folder's members, not with only my own agent", %{conn: conn, ann: ann, token: token} do
    bob = user!("bob")
    {:ok, %{agent: agent}} = Wx.Agents.create(ann, "Helper")

    folder = fn title, invite, accept ->
      id = Wx.UUIDv7.generate()
      {:ok, _} = Wx.Api.Router.call("POST", "shared_folders", %{"id" => id, "membership_id" => Wx.UUIDv7.generate(), "title" => title}, ann)
      {:ok, %{object: m}} = Wx.Api.Router.call("POST", "folder_memberships", Map.merge(%{"id" => Wx.UUIDv7.generate(), "shared_folder_id" => id}, invite), ann)
      if accept && m.status != "accepted", do: {:ok, _} = Wx.Api.Router.call("PUT", "folder_memberships/#{m.id}", %{"revision" => m.revision, "status" => "accepted"}, accept)
      {false, %{"created" => list}} = tool(conn, token, "create_list", %{title: title <> " list"})
      {false, _} = tool(conn, token, "update_list", %{list: list["id"], folder: id})
      {false, one} = tool(conn, token, "list", %{list: list["id"]})
      one
    end

    assert %{"shared" => true, "member_count" => 2, "folder" => %{"shared" => true}} = folder.("Family", %{"email" => bob.email}, bob)
    assert %{"shared" => false, "member_count" => 2} = folder.("Mine", %{"agent_id" => agent.id}, nil)
  end

  test "due today and overdue: open to-dos only, in the zone each to-do names", %{conn: conn, ann: ann, token: token} do
    list = list!(ann, "Bills")
    {today, zone} = Wx.MCP.day(ann)
    task!(ann, list, "Rent", %{"due_date" => Date.to_iso8601(Date.add(today, -1))})
    task!(ann, list, "Phone", %{"due_date" => Date.to_iso8601(today)})
    task!(ann, list, "Water", %{"due_date" => Date.to_iso8601(Date.add(today, 1))})
    task!(ann, list, "Someday")
    paid = task!(ann, list, "Gas", %{"due_date" => Date.to_iso8601(Date.add(today, -2))})
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{paid.id}", %{"revision" => reload(paid).revision, "completed" => true}, ann)

    {false, tasks} = tool(conn, token, "tasks", %{list: "Bills", include_completed: true})
    flags = Map.new(tasks, &{&1["title"], {&1["due_today"], &1["overdue"]}})
    assert flags == %{"Rent" => {false, true}, "Phone" => {true, false}, "Water" => {false, false}, "Someday" => {false, false}, "Gas" => {false, false}}
    assert Enum.all?(tasks, &(&1["time_zone"] == zone and keys(&1) == shape("task")))
  end

  test "search by words, filters or both", %{conn: conn, ann: ann, token: token} do
    bob = user!("bob")
    trip = list!(ann, "Trip")
    share!(ann, trip, bob)
    hotel = task!(ann, trip, "Book hotel", %{"due_date" => "2026-12-24", "starred" => true})
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{hotel.id}", %{"revision" => reload(hotel).revision, "assignee_id" => bob.id}, ann)
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{hotel.id}", %{"revision" => reload(hotel).revision, "completed" => true}, ann)
    tickets = task!(ann, trip, "Tickets", %{"due_date" => "2026-12-10"})
    rent = task!(ann, inbox!(ann), "Pay rent", %{"due_date" => "2026-12-01"})
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{rent.id}", %{"revision" => reload(rent).revision, "assignee_id" => ann.id}, ann)
    {false, %{"added" => idea}} = tool(conn, token, "add_item", %{list: "Trip", kind: "page", title: "Hotel ideas"})

    ids = fn args -> {false, found} = tool(conn, token, "search", args); MapSet.new(found, & &1["id"]) end
    set = &MapSet.new/1

    {true, message} = tool(conn, token, "search", %{})
    assert message =~ "Give query"
    {true, _} = tool(conn, token, "search", %{status: "done"})
    {true, _} = tool(conn, token, "search", %{due_before: "next week"})
    {true, _} = tool(conn, token, "search", %{kind: "task"})
    {true, _} = tool(conn, token, "search", %{assigned_to: "bob"})

    # Open only unless asked.
    assert ids.(%{status: "open"}) == set.([tickets.id, rent.id, idea["id"]])
    assert ids.(%{status: "completed"}) == set.([hotel.id])
    assert ids.(%{status: "all"}) == set.([hotel.id, tickets.id, rent.id, idea["id"]])
    assert ids.(%{starred: true, status: "all"}) == set.([hotel.id])
    assert ids.(%{assigned_to: "me"}) == set.([rent.id])
    assert ids.(%{assigned_to: bob.id, status: "all"}) == set.([hotel.id])
    assert ids.(%{due_before: "2026-12-01"}) == set.([rent.id])
    assert ids.(%{due_after: "2026-12-01", due_before: "2026-12-31"}) == set.([rent.id, tickets.id])
    assert ids.(%{kind: "page"}) == set.([idea["id"]])
    assert ids.(%{kind: "note"}) == set.([idea["id"]])
    assert ids.(%{kind: "todo"}) == set.([tickets.id, rent.id])
    assert ids.(%{list_id: trip.id}) == set.([tickets.id, idea["id"]])
    assert ids.(%{list_id: "Trip", status: "all"}) == set.([hotel.id, tickets.id, idea["id"]])

    # Words and filters together.
    assert ids.(%{query: "hotel"}) == set.([idea["id"]])
    assert ids.(%{query: "hotel", status: "all", starred: true}) == set.([hotel.id])
    {false, [open | _] = all} = tool(conn, token, "search", %{query: "hotel", status: "all"})
    # Open first, then completed.
    assert open["id"] == idea["id"] and length(all) == 2
  end

  test "search by hashtag, in titles, pages and comments; tags lists them", %{conn: conn, ann: ann, token: token} do
    home = list!(ann, "Home")
    milk = task!(ann, home, "Oat milk #Groceries")
    soap = task!(ann, home, "Soap")
    paint = task!(ann, home, "Paint the hall")
    other = task!(ann, home, "Not a tag: x#groceries, #groceries-list")
    {false, _} = tool(conn, token, "write_page", %{task: soap.id, text: "From the shop\n#groceries #home"})
    {false, found} = tool(conn, token, "search", %{query: "shop"})
    assert Enum.map(found, & &1["id"]) == [soap.id]
    {false, _} = tool(conn, token, "comment", %{task: paint.id, text: "Needs a weekend #diy"})

    ids = fn args -> {false, found} = tool(conn, token, "search", args); MapSet.new(found, & &1["id"]) end

    assert ids.(%{tag: "#groceries"}) == MapSet.new([milk.id, soap.id])
    assert ids.(%{tag: "GROCERIES"}) == MapSet.new([milk.id, soap.id])
    assert ids.(%{tag: "diy"}) == MapSet.new([paint.id])
    assert ids.(%{tag: "groceries", query: "milk"}) == MapSet.new([milk.id])
    assert ids.(%{tag: "groceries-list"}) == MapSet.new([other.id])
    assert ids.(%{tag: "nope"}) == MapSet.new()
    {true, message} = tool(conn, token, "search", %{tag: "two words"})
    assert message =~ "hashtag"

    {false, %{"tags" => tags}} = tool(conn, token, "tags", %{})
    assert tags == ~w(diy groceries groceries-list home)
  end

  test "invitations: list them, accept one, decline one", %{conn: conn, ann: ann, token: token} do
    bob = user!("bob")
    groceries = list!(bob, "Groceries")
    {:ok, %{value: lm}} = Wx.Memberships.invite(bob, %{"id" => Wx.UUIDv7.generate(), "list_id" => groceries.id, "email" => ann.email, "role" => "editor"})
    party = list!(bob, "Party")
    {:ok, %{value: pm}} = Wx.Memberships.invite(bob, %{"id" => Wx.UUIDv7.generate(), "list_id" => party.id, "email" => ann.email, "role" => "viewer"})

    {false, %{"invitations" => invitations}} = tool(conn, token, "invitations", %{})
    assert Enum.all?(invitations, &(keys(&1) == shape("invitation")))
    assert [%{"id" => lm_id, "kind" => "list", "title" => "Groceries", "role" => "editor", "invited_by" => "bob", "folder_id" => nil} = first, %{"title" => "Party"}] = invitations
    assert lm_id == lm.id and first["list_id"] == groceries.id and first["invited_by_id"] == bob.id
    utc!(first["invited_at"])
    {false, %{"invitations" => 2}} = tool(conn, token, "lists", %{})

    {false, %{"accepted" => %{"title" => "Groceries"}}} = tool(conn, token, "accept_invitation", %{invitation: lm.id})
    assert Repo.get!(Wx.ListMembership, lm.id).status == "accepted"
    {false, _} = tool(conn, token, "tasks", %{list: "Groceries"})

    {false, %{"declined" => %{"title" => "Party"}}} = tool(conn, token, "decline_invitation", %{invitation: pm.id})
    assert Repo.get!(Wx.ListMembership, pm.id).deleted_at
    {false, %{"invitations" => []}} = tool(conn, token, "invitations", %{})
    {true, message} = tool(conn, token, "accept_invitation", %{invitation: pm.id})
    assert message =~ "No invitation"
  end

  test "the Trash: what's in it, and putting it back; never deleting for good", %{conn: conn, ann: ann, token: token} do
    list = list!(ann, "Trip")
    task = task!(ann, list, "Pack")
    {false, _} = tool(conn, token, "delete_task", %{task: task.id})
    {false, _} = tool(conn, token, "delete_list", %{list: list!(ann, "Home").id})
    {false, %{"trash" => [home, pack] = trash}} = tool(conn, token, "trash", %{})
    for t <- trash, do: assert(keys(t) == shape("trashed"))
    assert %{"kind" => "list", "title" => "Home"} = home
    assert %{"kind" => "todo", "title" => "Pack", "about" => "Trip · Deleted by you" <> _, "can_put_back" => true} = pack
    {false, %{"put_back" => %{"title" => "Pack"}}} = tool(conn, token, "put_back", %{item: task.id})
    {false, %{"put_back" => %{"title" => "Home"}}} = tool(conn, token, "put_back", %{item: home["id"]})
    assert reload(task).deleted_at == nil
    {false, %{"trash" => []}} = tool(conn, token, "trash", %{})
    {true, message} = tool(conn, token, "put_back", %{item: task.id})
    assert message =~ "Nothing in the Trash"
  end

  test "agents only see what their user can see", %{conn: conn, token: token} do
    bob = user!("bob")
    secret = task!(bob, list!(bob, "Bob's secrets"), "surprise party")
    {true, message} = tool(conn, token, "task", %{task: secret.id})
    assert message =~ "No to-do"
    # Nor by its link.
    {true, message} = tool(conn, token, "task", %{task: "wx://task/#{secret.id}"})
    assert message =~ "No to-do"
  end

  test "a to-do's link names it (Copy Link): wx://, wxnderlist://, its web address", %{conn: conn, ann: ann, token: token} do
    task = task!(ann, inbox!(ann), "Oat milk")

    for ref <- ["wx://task/#{task.id}", "wxnderlist://task/#{String.upcase(task.id)}/", "https://app.wxnderlist.app/app/tasks/#{task.id}", "<wx://task/#{task.id}>"] do
      {false, detail} = tool(conn, token, "task", %{task: ref})
      assert detail["id"] == task.id, ref
    end

    {false, %{"added_comment" => _}} = tool(conn, token, "comment", %{task: "wx://task/#{task.id}", text: "On it"})
    {false, %{"updated" => %{"completed" => true}}} = tool(conn, token, "update_task", %{task: "wx://task/#{task.id}", completed: true})
  end

  # A file of the user's, its bytes stored and marked uploaded (as a client's upload finishing does).
  defp stored_file!(user, task, name, type, bytes) do
    id = Wx.UUIDv7.generate()
    {:ok, _} = Wx.Api.Router.call("POST", "files", %{"id" => id, "task_id" => task.id, "name" => name, "content_type" => type, "byte_size" => byte_size(bytes)}, user)
    f = Repo.get!(Wx.Attachment, id)
    Wx.Storage.Memory.put(f.storage_key, bytes)
    f |> Ecto.Changeset.change(state: "ready") |> Repo.update!()
  end

  defp file_call(conn, token, id) do
    conn |> rpc(token, "tools/call", %{name: "file", arguments: %{file: id}}) |> json_response(200) |> Map.fetch!("result")
  end

  test "file: a picture as an image, text inline, other files embedded, a big one as a link", %{conn: conn, ann: ann, token: token} do
    task = task!(ann, inbox!(ann), "Kitchen")
    png = <<137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3>>

    pic = stored_file!(ann, task, "tiles.png", "image/png", png)
    assert %{"isError" => false, "content" => [%{"type" => "text", "text" => about}, %{"type" => "image", "data" => data, "mimeType" => "image/png"}]} = file_call(conn, token, pic.id)
    assert Base.decode64!(data) == png
    assert %{"name" => "tiles.png", "bytes" => 11, "task_id" => task_id} = Jason.decode!(about)
    assert task_id == task.id

    notes = stored_file!(ann, task, "notes.md", "text/markdown", "# Grout\nwarm grey")
    assert %{"content" => [_, %{"type" => "text", "text" => "# Grout\nwarm grey"}]} = file_call(conn, token, notes.id)

    pdf = stored_file!(ann, task, "plan.pdf", "application/pdf", "%PDF!")
    assert %{"content" => [_, %{"type" => "resource", "resource" => %{"uri" => uri, "mimeType" => "application/pdf", "blob" => blob}}]} = file_call(conn, token, pdf.id)
    assert uri == "wx://file/#{pdf.id}" and Base.decode64!(blob) == "%PDF!"

    # Bigger than what's sent in an answer: a download address that works for an hour (the bytes aren't read).
    big = stored_file!(ann, task, "film.mov", "video/quicktime", "x")
    big = big |> Ecto.Changeset.change(byte_size: 50_000_000) |> Repo.update!()
    assert %{"isError" => false, "content" => [%{"text" => text}]} = file_call(conn, token, big.id)
    assert %{"download_url" => "memory://download/" <> _, "download_url_expires_in_seconds" => 3600} = Jason.decode!(text)
  end

  test "file: not one still uploading, nor one in a list you aren't in", %{conn: conn, ann: ann, token: token} do
    bob = user!("bob")
    pending = Wx.UUIDv7.generate()
    {:ok, _} = Wx.Api.Router.call("POST", "files", %{"id" => pending, "task_id" => task!(ann, inbox!(ann), "Kitchen").id, "name" => "a.txt", "content_type" => "text/plain", "byte_size" => 1}, ann)
    assert %{"isError" => true, "content" => [%{"text" => "\"a.txt\" hasn't finished uploading yet."}]} = file_call(conn, token, pending)

    theirs = stored_file!(bob, task!(bob, inbox!(bob), "Secret"), "b.txt", "text/plain", "hi")
    assert %{"isError" => true, "content" => [%{"text" => "No file " <> _}]} = file_call(conn, token, theirs.id)
    assert %{"isError" => true} = file_call(conn, token, "not-an-id")
  end
end
