defmodule Wx.ImportSourcesTest do
  use Wx.DataCase, async: true

  import Ecto.Query
  import Wx.SyncHelpers
  alias Wx.Api.Router

  @dir Path.expand("../../../fixtures/imports", __DIR__)
  defp file(name), do: %{"name" => name, "content" => File.read!(Path.join(@dir, name))}

  defp list_tasks(user, title) do
    list = Wx.Repo.get_by!(Wx.List, created_by_id: user.id, title: title)
    Wx.Repo.all(from t in Wx.Task, where: t.list_id == ^list.id and is_nil(t.deleted_at), order_by: [fragment("? COLLATE \"C\"", t.position)])
  end

  # A source's note is the writing on the to-do's page (never a note row).
  defp note(task) do
    refute Wx.Repo.exists?(from n in Wx.Note, where: n.task_id == ^task.id)
    Wx.Repo.one(from p in Wx.Page, where: p.task_id == ^task.id, select: p.plain_text) || ""
  end

  defp subtasks(task),
    do: Wx.Repo.all(from s in Wx.Subtask, where: s.task_id == ^task.id, order_by: [s.position, s.id], select: {s.title, s.completed})

  test "the CSV reader handles quotes, doubled quotes, commas and newlines inside fields" do
    assert Wx.Import.Common.csv(~s(a,"b, c","say ""hi"""\n"two\nlines",x\n)) == [["a", "b, c", ~s(say "hi")], ["two\nlines", "x"]]
  end

  test "Todoist: the file is the list; p1 stars, dates and repeats are read, indented tasks and notes join the task above" do
    ann = user!("ann")
    garden = %{file("Home_Projects.csv") | "name" => "Garden.csv"}
    assert {:ok, %{lists: 2, tasks: 4}} = Router.call("POST", "import/todoist", %{"files" => [file("Home_Projects.csv"), garden]}, ann)
    assert length(list_tasks(ann, "Garden")) == 2
    [flowers, plumber] = list_tasks(ann, "Home Projects")
    assert flowers.title == "Buy flowers" and flowers.starred
    assert flowers.recurrence_type == "week" and flowers.due_date
    assert note(flowers) == "For the table, the nice ones\n\nAsk about delivery"
    assert subtasks(flowers) == [{"Tulips", false}, {"Roses", false}]
    assert plumber.title == ~s(Call the "good" plumber) and plumber.due_date == ~D[2030-05-01]
  end

  test "TickTick: lists, order, checklists from content and subtasks, priority, repeat, completion" do
    ann = user!("ann")
    assert {:ok, %{lists: 1, tasks: 3}} = Router.call("POST", "import/ticktick", file("ticktick.csv"), ann)
    [groceries, returned, cleaning] = list_tasks(ann, "Errands")
    assert groceries.title == "Groceries" and groceries.starred and groceries.due_date == ~D[2030-06-01]
    assert groceries.recurrence_type == "week" and groceries.recurrence_interval == 2
    assert note(groceries) == "Before the weekend"
    assert subtasks(groceries) == [{"Eggs", false}, {"Bread", true}]
    # Completed and repeating: completed on its day, with no repeat and no next one made.
    assert returned.completed and returned.completed_at == ~U[2026-01-03 10:00:00.000000Z]
    assert returned.recurrence_type == nil
    assert note(cleaning) == "" and subtasks(cleaning) == [{"Ticket 4417", false}]
  end

  test "Things: loose to-dos go to the Inbox with tags; projects become lists with checklists, deadlines, completion" do
    ann = user!("ann")
    assert {:ok, %{lists: 1, tasks: 3}} = Router.call("POST", "import/things", file("things.json"), ann)
    [passport] = list_tasks(ann, "Inbox")
    assert passport.title == "Renew passport #errand" and passport.due_date == Date.utc_today()
    assert note(passport) == "Photos first"
    [colour, brushes] = list_tasks(ann, "Kitchen")
    assert colour.due_date == ~D[2030-03-01] and subtasks(colour) == [{"Sage", true}, {"Ochre", false}]
    assert brushes.completed
  end

  test "a completed to-do that repeats comes in completed on its day, without its repeat; an open one keeps it" do
    ann = user!("ann")
    tasks = [
      %{"title" => "Water plants", "completed" => true, "completed_at" => "2026-11-02T09:30:00Z", "recurrence_type" => "week", "recurrence_interval" => 1, "due_date" => "2026-11-02"},
      %{"title" => "Pay rent", "recurrence_type" => "month", "recurrence_interval" => 1, "due_date" => "2030-01-01"},
      %{"title" => "Call the bank", "completed" => true}
    ]
    assert {:ok, %{tasks: 3}} = Router.call("POST", "import/generic", %{"lists" => [%{"title" => "Home", "tasks" => tasks}]}, ann)
    [water, rent, bank] = list_tasks(ann, "Home")
    assert water.completed and water.completed_at == ~U[2026-11-02 09:30:00.000000Z] and water.recurrence_type == nil
    assert rent.recurrence_type == "month" and not rent.completed
    # No date from the source: completed now.
    assert bank.completed and DateTime.diff(DateTime.utc_now(), bank.completed_at) < 60
  end

  test "a source's completion time: ISO 8601 (an offset like +0000 too) or a day; a time to come is now" do
    alias Wx.Import.Common
    assert Common.completed_at("2026-01-03T10:00:00+0000") == ~U[2026-01-03 10:00:00Z]
    assert Common.completed_at("2026-01-03T11:00:00+01:00") == ~U[2026-01-03 10:00:00Z]
    assert Common.completed_at("2026-01-03") == ~U[2026-01-03 12:00:00Z]
    assert Common.completed_at("soon") == nil and Common.completed_at("") == nil and Common.completed_at(nil) == nil

    ann = user!("ann")
    later = %{"title" => "Later", "completed" => true, "completed_at" => "2099-01-01T00:00:00Z"}
    assert {:ok, _} = Router.call("POST", "import/generic", %{"lists" => [%{"title" => "Odd", "tasks" => [later]}]}, ann)
    [task] = list_tasks(ann, "Odd")
    assert DateTime.compare(task.completed_at, DateTime.utc_now()) != :gt
  end

  test "a completion time can't come from a request, only from an importer" do
    ann = user!("ann")
    list = Wx.Repo.get_by!(Wx.List, created_by_id: ann.id, is_inbox: true)
    id = Wx.UUIDv7.generate()
    params = %{"id" => id, "list_id" => list.id, "title" => "Sneaky", "completed" => true, "completed_at" => "2001-01-01T00:00:00Z"}
    assert {:ok, _} = Router.call("POST", "tasks", params, ann)
    assert DateTime.diff(DateTime.utc_now(), Wx.Repo.get!(Wx.Task, id).completed_at) < 60
  end

  test "generic (what the Mac sends for Apple Reminders), and refusing what isn't an export" do
    ann = user!("ann")
    data = %{"lists" => [%{"title" => "Reminders", "tasks" => [%{"title" => "Dentist", "due_date" => "2030-01-02", "remind_at" => "2030-01-02T08:00:00Z", "note" => "Bring forms"}]}]}
    assert {:ok, %{lists: 1, tasks: 1, reminders: 1}} = Router.call("POST", "import/generic", data, ann)
    assert {:error, 422, %{message: "That doesn't look like Things JSON."}} = Router.call("POST", "import/things", %{"content" => "{}"}, ann)
    assert {:error, 422, %{message: "That doesn't look like a TickTick backup."}} = Router.call("POST", "import/ticktick", %{"content" => "a,b\n1,2"}, ann)
    assert {:error, 422, _} = Router.call("POST", "import/evernote", %{"content" => "x"}, ann)
  end
end
