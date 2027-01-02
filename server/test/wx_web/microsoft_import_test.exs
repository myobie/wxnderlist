defmodule WxWeb.MicrosoftImportTest do
  @moduledoc "Importing from Microsoft To Do, from the button to the summary, against a pretend Microsoft."
  use WxWeb.ConnCase, async: false
  import Ecto.Query
  import Phoenix.LiveViewTest
  import Wx.{SelfHostedHelpers, SyncHelpers}
  alias Wx.Import.MicrosoftRun
  alias Wx.Repo

  # What went wrong is logged, and here it's meant to go wrong.
  @moduletag :capture_log
  @dir Path.expand("../../../fixtures/imports/microsoft", __DIR__)
  @page "/import/microsoft"

  setup do
    before = Application.get_env(:wxnderlist, :microsoft)
    on_exit(fn -> if before, do: Application.put_env(:wxnderlist, :microsoft, before), else: Application.delete_env(:wxnderlist, :microsoft) end)
    ann = user!("ann")
    on_exit(fn -> MicrosoftRun.forget(ann.id) end)
    %{ann: ann, conn: signed_in(ann)}
  end

  defp signed_in(user), do: build_conn() |> Plug.Test.init_test_session(%{token: Wx.Accounts.issue_token(user)})

  # Microsoft: `answers` go before the usual ones ("METHOD /path" => fun or JSON). Everything asked is sent here.
  defp microsoft(answers \\ %{}) do
    test = self()

    usual = %{
      "POST /common/oauth2/v2.0/token" => %{"access_token" => "ACCESS", "expires_in" => 3600},
      "GET /v1.0/me/todo/lists" => json("lists.json"),
      "GET /v1.0/me/todo/lists/L-tasks/tasks" => %{"value" => []},
      "GET /v1.0/me/todo/lists/L-trip%3D/tasks" => json("trip.json"),
      "GET /v1.0/me/todo/lists/L-trip%3D/tasks/T1/attachments" => %{"value" => [%{"id" => "A1", "name" => "Ticket.txt", "contentType" => "text/plain", "size" => 11}]},
      "GET /v1.0/me/todo/lists/L-trip%3D/tasks/T1/attachments/A1/$value" => fn conn -> Plug.Conn.send_resp(conn, 200, "seat 12, ok") end
    }

    plug = fn conn ->
      key = "#{conn.method} #{conn.request_path}"
      conn = Plug.Conn.fetch_query_params(conn)
      send(test, {:asked, key, conn.query_params, Plug.Conn.get_req_header(conn, "authorization")})

      case Map.merge(usual, answers)[key] do
        nil -> Plug.Conn.send_resp(conn, 404, "")
        fun when is_function(fun) -> fun.(conn)
        body -> Req.Test.json(conn, body)
      end
    end

    Application.put_env(:wxnderlist, :microsoft, client_id: "CLIENT", client_secret: "SECRET", req_options: [plug: plug, retry_delay: 1])
  end

  defp json(name), do: @dir |> Path.join(name) |> File.read!() |> Jason.decode!()
  defp status(n), do: fn conn -> Plug.Conn.send_resp(conn, n, "") end

  # Off to Microsoft and back, as the browser does it.
  defp sign_in(conn, answer \\ %{"code" => "CODE"}) do
    away = get(conn, @page <> "/start?moved=1")
    query = away |> redirected_to() |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    {query, away |> recycle() |> get(@page <> "/callback?" <> URI.encode_query(Map.put(answer, "state", query["state"])))}
  end

  defp at(user, phase) do
    Enum.reduce_while(1..400, nil, fn _, _ ->
      case MicrosoftRun.state(user.id) do
        %{phase: ^phase} = run -> {:halt, run}
        run -> Process.sleep(10) && {:cont, run}
      end
    end)
    |> tap(&assert %{phase: ^phase} = &1)
  end

  test "sign in, choose, import: everything arrives, a reload shows the same, and what changed is said", %{conn: conn, ann: ann} do
    microsoft()
    {:ok, view, html} = live(conn, @page)
    assert html =~ "Sign in with Microsoft" and html =~ "only read"

    {query, back} = sign_in(conn)
    assert %{"client_id" => "CLIENT", "scope" => "https://graph.microsoft.com/Tasks.Read", "code_challenge_method" => "S256", "response_type" => "code"} = query
    assert query["redirect_uri"] == WxWeb.Endpoint.url() <> @page <> "/callback"
    assert redirected_to(back) == @page

    # Flagged emails aren't offered, and aren't read.
    assert %{lists: [%{title: "Tasks", inbox: true}, %{title: "Trip", open: 2, completed: 1}]} = at(ann, :ready)
    refute_received {:asked, "GET /v1.0/me/todo/lists/L-mail/tasks", _, _}
    assert render(view) =~ "2 to do, 1 completed"
    {:ok, fresh, _} = live(conn, @page)
    assert render(view |> element("#choose")) == render(fresh |> element("#choose"))

    view |> form("#choose", %{"lists" => ["L-trip="]}) |> render_submit()
    assert %{counts: %{lists: 1, tasks: 3, files: 1, links: 1, skipped: 0}} = at(ann, :done)
    html = render(view)
    assert html =~ "Imported 1 new list, 3 to-dos and 1 file." and html =~ "second Tuesday" and html =~ "1 repeat had an end"
    {:ok, fresh, _} = live(conn, @page)
    assert render(view |> element("#microsoft-import")) == render(fresh |> element("#microsoft-import"))

    list = Repo.get_by!(Wx.List, created_by_id: ann.id, title: "Trip")
    [bags, train, club] = Repo.all(from t in Wx.Task, where: t.list_id == ^list.id, order_by: fragment("? COLLATE \"C\"", t.position))
    assert bags.starred and bags.due_date == ~D[2099-06-02] and bags.recurrence_days == [1, 5] and bags.recurrence_interval == 2
    assert train.completed and train.completed_at == ~U[2026-11-02 09:30:00.000000Z] and train.recurrence_type == nil
    assert club.recurrence_type == "month"
    assert Repo.one(from l in Wx.Link, where: l.task_id == ^bags.id, select: {l.url, l.title}) == {"https://example.com/hotel", "The hotel"}
    file = Repo.one!(from f in Wx.Attachment, where: f.task_id == ^bags.id)
    assert {file.name, file.state, file.byte_size} == {"Ticket.txt", "ready", 11}
    assert Wx.Storage.Memory.get(file.storage_key) == "seat 12, ok"
  end

  test "only the browser and person that started it, once; declining says so", %{conn: conn, ann: ann} do
    microsoft()
    assert conn |> get(@page <> "/callback?code=CODE&state=guess") |> redirected_to() == @page <> "?problem=expired"
    away = get(conn, @page <> "/start?moved=1")
    state = get_session(away, :microsoft_import)["state"]
    # Someone else signed in there meanwhile.
    other = away |> recycle() |> Plug.Test.init_test_session(%{token: Wx.Accounts.issue_token(user!("ben"))})
    assert other |> get(@page <> "/callback?code=CODE&state=" <> state) |> redirected_to() == @page <> "?problem=expired"
    assert MicrosoftRun.state(ann.id) == nil

    {_, back} = sign_in(conn, %{"error" => "access_denied"})
    assert redirected_to(back) == @page <> "?problem=cancelled"
    # The state worked once.
    again = back |> recycle() |> get(@page <> "/callback?code=CODE&state=" <> state)
    assert redirected_to(again) == @page <> "?problem=expired"
    refute_received {:asked, "POST /common/oauth2/v2.0/token", _, _}
    {:ok, _, html} = live(conn, @page <> "?problem=cancelled")
    assert html =~ "nothing was imported"
  end

  test "asked to slow down, it waits and goes on; steps that don't come with the to-dos are read on their own", %{conn: conn, ann: ann} do
    asked = :counters.new(1, [])

    slow = fn conn ->
      :counters.add(asked, 1, 1)
      if :counters.get(asked, 1) == 1, do: Plug.Conn.send_resp(conn, 429, ""), else: Req.Test.json(conn, json("lists.json"))
    end

    bare = fn conn ->
      if conn.query_params["$expand"], do: Plug.Conn.send_resp(conn, 400, ""), else: Req.Test.json(conn, %{"value" => [%{"id" => "T9", "title" => "Bare", "status" => "notStarted"}]})
    end

    microsoft(%{"GET /v1.0/me/todo/lists" => slow, "GET /v1.0/me/todo/lists/L-tasks/tasks" => bare,
                "GET /v1.0/me/todo/lists/L-tasks/tasks/T9/checklistItems" => %{"value" => [%{"displayName" => "First step", "isChecked" => true}]},
                "GET /v1.0/me/todo/lists/L-tasks/tasks/T9/linkedResources" => %{"value" => []}})

    sign_in(conn)
    at(ann, :ready)
    assert :ok = MicrosoftRun.import(ann.id, ["L-tasks"], true)
    # The built-in list goes into the Inbox: no new list.
    assert %{counts: %{lists: 0, tasks: 1}} = at(ann, :done)
    assert Repo.one(from s in Wx.Subtask, join: t in Wx.Task, on: t.id == s.task_id, where: t.title == "Bare", select: {s.title, s.completed}) == {"First step", true}
  end

  test "every page of a list is read, and the next page's address only at Microsoft", %{conn: conn, ann: ann} do
    page = fn next -> fn conn ->
      if conn.query_params["$skip"], do: Req.Test.json(conn, %{"value" => [%{"id" => "B", "title" => "Two", "checklistItems" => [], "linkedResources" => []}]}),
        else: Req.Test.json(conn, %{"value" => [%{"id" => "A", "title" => "One", "checklistItems" => [], "linkedResources" => []}], "@odata.nextLink" => next})
    end end

    path = "GET /v1.0/me/todo/lists/L-tasks/tasks"
    microsoft(%{path => page.("https://graph.microsoft.com/v1.0/me/todo/lists/L-tasks/tasks?$skip=1")})
    sign_in(conn)
    assert %{lists: [%{open: 2} | _]} = at(ann, :ready)

    microsoft(%{path => page.("https://graph.microsoft.com.example.com/v1.0/me/todo/lists?$skip=1")})
    sign_in(conn)
    assert %{message: "Microsoft To Do isn't answering" <> _} = at(ann, :failed)
  end

  test "a file bigger than one may be stops coming in" do
    microsoft()
    path = Path.join(System.tmp_dir!(), "wx-test-#{Wx.UUIDv7.generate()}")
    on_exit(fn -> File.rm(path) end)
    assert Wx.Import.MicrosoftAPI.file_to("T", "L-trip=", "T1", "A1", path, 11) == :ok
    assert File.read!(path) == "seat 12, ok"
    assert Wx.Import.MicrosoftAPI.file_to("T", "L-trip=", "T1", "A1", path, 10) == {:error, :too_big}
    assert File.stat!(path).size <= 10
  end

  test "a file that can't be read is left out by name, and leaves nothing behind; the rest comes over", %{conn: conn, ann: ann} do
    microsoft(%{"GET /v1.0/me/todo/lists/L-trip%3D/tasks/T1/attachments/A1/$value" => status(404)})
    sign_in(conn)
    at(ann, :ready)
    MicrosoftRun.import(ann.id, ["L-trip="], false)
    assert %{counts: %{tasks: 2, files: 0, files_skipped: ["Ticket.txt"]}} = at(ann, :done)
    refute Repo.exists?(Wx.Attachment)
    {:ok, view, _} = live(conn, @page)
    assert render(view) =~ "Files left out: Ticket.txt."
  end

  test "a list Microsoft won't give us is named, and the others come over; with none at all, it says why", %{conn: conn, ann: ann} do
    microsoft(%{"GET /v1.0/me/todo/lists/L-tasks/tasks" => status(403)})
    sign_in(conn)
    assert %{lists: [%{title: "Trip"}], unread: ["Tasks"]} = at(ann, :ready)
    {:ok, view, _} = live(conn, @page)
    assert render(view) =~ "let us read: Tasks."
    assert :ok = MicrosoftRun.import(ann.id, ["L-trip="], true)
    assert %{counts: %{tasks: 3}} = at(ann, :done)

    microsoft(%{"GET /v1.0/me/todo/lists/L-tasks/tasks" => status(403), "GET /v1.0/me/todo/lists/L-trip%3D/tasks" => status(403)})
    sign_in(conn)
    assert at(ann, :failed).message =~ "administrator"
  end

  test "many to-dos whose steps are read on their own keep their order, steps past the first page too", %{conn: conn, ann: ann} do
    steps = fn names -> %{"value" => for(n <- names, do: %{"displayName" => n, "isChecked" => false})} end
    todos = for n <- 1..40, do: %{"id" => "N#{n}", "title" => "To-do #{n}", "linkedResources" => []}
    # The first came with some of its steps, and says there are more.
    [first | rest] = todos
    first = Map.merge(first, %{"checklistItems" => [%{"displayName" => "a"}], "checklistItems@odata.nextLink" => "https://graph.microsoft.com/v1.0/more"})
    # The last is gone by the time its steps are asked for.
    answers = for n <- 2..39, into: %{}, do: {"GET /v1.0/me/todo/lists/L-tasks/tasks/N#{n}/checklistItems", steps.(["step #{n}"])}

    microsoft(Map.merge(answers, %{"GET /v1.0/me/todo/lists/L-tasks/tasks" => %{"value" => [first | rest]},
                                   "GET /v1.0/me/todo/lists/L-tasks/tasks/N1/checklistItems" => steps.(["a", "b"])}))

    sign_in(conn)
    at(ann, :ready)
    MicrosoftRun.import(ann.id, ["L-tasks"], true)
    assert %{counts: %{tasks: 40, skipped: 0}} = at(ann, :done)
    inbox = Repo.get_by!(Wx.List, created_by_id: ann.id, is_inbox: true)
    titles = Repo.all(from t in Wx.Task, where: t.list_id == ^inbox.id, order_by: fragment("? COLLATE \"C\"", t.position), select: t.title)
    assert titles == for(n <- 1..40, do: "To-do #{n}")
    step = fn title -> Repo.all(from s in Wx.Subtask, join: t in Wx.Task, on: t.id == s.task_id, where: t.title == ^title, order_by: fragment("? COLLATE \"C\"", s.position), select: s.title) end
    assert {step.("To-do 1"), step.("To-do 7"), step.("To-do 40")} == {["a", "b"], ["step 7"], []}
  end

  test "a to-do that can't be added is counted, and the rest come over; a zero character goes", %{conn: conn, ann: ann} do
    parts = %{"checklistItems" => [], "linkedResources" => []}
    odd = Map.merge(parts, %{"id" => "O", "title" => "Odd", "recurrence" => %{"pattern" => %{"type" => "daily", "interval" => 99_999_999_999}}})
    zero = Map.merge(parts, %{"id" => "Z", "title" => "Ze\0ro", "body" => %{"content" => "no\0te", "contentType" => "text"}, "checklistItems" => [%{"displayName" => "st\0ep"}]})
    microsoft(%{"GET /v1.0/me/todo/lists/L-tasks/tasks" => %{"value" => [odd, zero, Map.merge(parts, %{"id" => "P", "title" => "Plain"})]}})
    sign_in(conn)
    at(ann, :ready)
    MicrosoftRun.import(ann.id, ["L-tasks"], true)
    assert %{counts: %{tasks: 2, notes: 1, skipped: 1}} = at(ann, :done)
    assert Enum.sort(Repo.all(from t in Wx.Task, where: t.created_by_id == ^ann.id and t.title in ["Odd", "Zero", "Plain"], select: t.title)) == ["Plain", "Zero"]
    assert Repo.exists?(from s in Wx.Subtask, where: s.title == "step")
  end

  test "what goes wrong is said, and the access isn't kept or shown", %{conn: conn, ann: ann} do
    for {answers, said} <- [{%{"POST /common/oauth2/v2.0/token" => status(400)}, "didn't accept the sign-in"},
                            {%{"GET /v1.0/me/todo/lists" => status(403)}, "administrator"}, {%{"GET /v1.0/me/todo/lists" => status(401)}, "ran out"}] do
      microsoft(answers)
      sign_in(conn)
      assert at(ann, :failed).message =~ said
      {:ok, view, _} = live(conn, @page)
      assert render(view) =~ "Sign in with Microsoft"
    end

    microsoft()
    sign_in(conn)
    at(ann, :ready)
    pid = :global.whereis_name({MicrosoftRun, ann.id})
    refute inspect(:sys.get_state(pid), limit: :infinity) =~ "ACCESS"
    {:ok, view, _} = live(conn, @page)
    view |> element("#stop") |> render_click()
    assert render(view) =~ "Sign in with Microsoft"
    refute Process.alive?(pid)
  end

  test "without Microsoft set up there's no such page and no button; signed out, signing in comes back here", %{conn: conn, ann: ann} do
    Application.delete_env(:wxnderlist, :microsoft)
    # The apps ask before offering it.
    assert {:ok, %{microsoft: false}} = Wx.Api.Router.call("GET", "import", %{}, ann)
    for path <- ["", "/start", "/callback"], do: assert(conn |> get(@page <> path) |> response(404))
    refute conn |> get("/app/settings/account") |> html_response(200) =~ "import-microsoft"

    microsoft()
    assert {:ok, %{microsoft: true}} = Wx.Api.Router.call("GET", "import", %{}, ann)
    assert conn |> get("/app/settings/account") |> html_response(200) =~ "import-microsoft"
    out = get(build_conn(), @page)
    assert redirected_to(out) == "/sign_in?for=microsoft-import" and get_session(out, :connect_to) == @page
    assert out |> get("/sign_in") |> html_response(200) =~ "Sign in to import from Microsoft To Do."
  end

  test "before signing in with Microsoft, it says what comes over and what doesn't", %{conn: conn} do
    microsoft()
    {:ok, view, _} = live(conn, @page)
    assert view |> element("#comes-over") |> render() =~ "Categories become #tags"
    for left <- ["flagged emails", "My Day", "list groups", "your own order", "formatting", "shared with", "assigned to"], do: assert(view |> element("#stays-behind") |> render() =~ left)
  end

  test "a shared link says what it's for: its title and picture, without a session", _ do
    page = &(build_conn() |> get(&1) |> html_response(200))
    refute page.("/sign_in?for=microsoft-import") =~ "Microsoft"

    microsoft()
    html = page.(build_conn() |> get(@page) |> redirected_to())
    assert html =~ "Sign in to import from Microsoft To Do."
    refute html =~ "one of your agents"
    assert html =~ ~s(<meta property="og:title" content="Import from Microsoft To Do")
    assert [_, image] = Regex.run(~r{<meta property="og:image" content="(http[^"]+)"}, html)
    assert %URI{host: host, path: "/images/import-microsoft" <> _ = path} = URI.parse(image)
    assert is_binary(host)
    assert <<0x89, "PNG", _::binary-size(12), 1200::32, 630::32, _::binary>> = build_conn() |> get(path) |> response(200)

    refute page.("/sign_in") =~ "og:title"
  end

  test "on a self-hosted server it makes no account: a stranger is sent to sign in", _ do
    self_host()
    microsoft()
    people = Repo.aggregate(Wx.User, :count)
    for path <- ["", "/start", "/callback?code=CODE&state=x"], do: assert(build_conn() |> get(@page <> path) |> redirected_to() == "/sign_in?for=microsoft-import")
    assert Repo.aggregate(Wx.User, :count) == people
    refute_received {:asked, _, _, _}
  end

  test "a client can't name a file on the server: files come only from an importer", %{ann: ann} do
    task = %{"title" => "Sneaky", "files" => [%{"name" => "passwd", "path" => "/etc/passwd"}], ":files" => ["x"]}
    assert {:ok, %{tasks: 1, files: 0}} = Wx.Api.Router.call("POST", "import/generic", %{"lists" => [%{"title" => "Odd", "tasks" => [task]}]}, ann)
  end
end
