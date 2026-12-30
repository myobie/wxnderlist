defmodule Wx.RemindersTest do
  use Wx.DataCase, async: true
  use Oban.Testing, repo: Wx.Repo

  import Wx.SyncHelpers
  import Ecto.Query, only: [where: 2]
  alias Wx.{Repeat, Reminders, Repo, Tasks, UserItems, UUIDv7}

  test "setting a reminder schedules delivery; moving it makes the old job a no-op" do
    ann = user!("ann")
    list = list!(ann, "Groceries")
    task = task!(ann, list, "Milk")
    at = DateTime.utc_now() |> DateTime.add(3600) |> DateTime.truncate(:second)

    {:ok, %{value: r}} = UserItems.create(ann, :reminder, %{"id" => UUIDv7.generate(), "task_id" => task.id, "remind_at" => DateTime.to_iso8601(at)})
    assert_enqueued(worker: Reminders.Job, args: %{reminder_id: r.id})

    Phoenix.PubSub.subscribe(Wx.PubSub, Wx.Api.Broadcast.topic(ann.id))
    assert {:delivered, %{title: "Milk"}} = Reminders.deliver(r.id, DateTime.to_iso8601(r.remind_at))
    assert_receive {:wx_reminder, %{task_id: task_id}}
    assert task_id == task.id

    later = DateTime.add(at, 600)
    {:ok, %{value: moved}} = UserItems.update(ann, :reminder, r.id, %{"revision" => r.revision, "remind_at" => DateTime.to_iso8601(later)})
    assert Reminders.deliver(r.id, DateTime.to_iso8601(r.remind_at)) == :skipped
    assert {:delivered, _} = Reminders.deliver(r.id, DateTime.to_iso8601(moved.remind_at))
  end

  test "a snoozed reminder rings again then; its own time stays, and a new one ends the snooze" do
    ann = user!("ann")
    task = task!(ann, list!(ann, "Chores"), "Water plants", %{"due_date" => "2026-11-30", "recurrence_type" => "week"})
    r = remind!(ann, task, relative(0, "09:00"))
    until = DateTime.utc_now() |> DateTime.add(600) |> DateTime.truncate(:second)
    snooze = fn r -> {:ok, %{value: r}} = UserItems.update(ann, :reminder, r.id, %{"revision" => r.revision, "snoozed_until" => DateTime.to_iso8601(until)}); r end

    snoozed = snooze.(r)
    assert snoozed.remind_at == r.remind_at and snoozed.mode == "relative" and snoozed.day_offset == 0
    assert Wx.Api.Json.encode(snoozed).snoozed_until == DateTime.to_iso8601(snoozed.snoozed_until)
    assert_enqueued(worker: Reminders.Job, args: %{reminder_id: r.id, revision: snoozed.revision}, scheduled_at: until)
    # The job for its own time is an old one now; the snooze's delivers.
    assert Reminders.deliver(r.id, DateTime.to_iso8601(r.remind_at), r.revision) == :skipped
    assert {:delivered, _} = Reminders.deliver(r.id, DateTime.to_iso8601(snoozed.snoozed_until), snoozed.revision)

    # An app that doesn't know about snoozing sets another time: that's when it rings.
    earlier = DateTime.to_iso8601(DateTime.add(until, -300))
    {:ok, %{value: moved}} = UserItems.update(ann, :reminder, r.id, %{"revision" => snoozed.revision, "remind_at" => earlier})
    assert moved.snoozed_until == nil
    assert_enqueued(worker: Reminders.Job, args: %{reminder_id: r.id, revision: moved.revision}, scheduled_at: DateTime.add(until, -300))
  end

  test "a snooze isn't carried to a repeat's next to-do" do
    ann = user!("ann")
    task = task!(ann, list!(ann, "Chores"), "Water plants", %{"due_date" => "2027-11-29", "recurrence_type" => "week"})
    r = remind!(ann, task, relative(0, "09:00"))
    {:ok, _} = UserItems.update(ann, :reminder, r.id, %{"revision" => r.revision, "snoozed_until" => "2027-11-29T10:12:00Z"})
    {:ok, _} = Tasks.update(ann, task.id, %{"revision" => reload(task).revision, "completed" => true})
    next = Repo.get_by!(Wx.Reminder, task_id: reload(task).next_occurrence_id)
    assert next.snoozed_until == nil and next.mode == "relative"
    assert next.remind_at == ~U[2027-12-06 08:00:00.000000Z]
  end

  test "due later while snoozed, it rings from the new date" do
    ann = user!("ann")
    task = task!(ann, list!(ann, "Chores"), "Water plants", %{"due_date" => "2027-11-29"})
    r = remind!(ann, task, relative(0, "09:00"))
    {:ok, _} = UserItems.update(ann, :reminder, r.id, %{"revision" => r.revision, "snoozed_until" => "2027-11-29T10:12:00Z"})
    update_task!(ann, task, %{"due_date" => "2027-12-01"})
    assert Wx.ReminderRule.rings_at(Repo.get!(Wx.Reminder, r.id)) == ~U[2027-12-01 08:00:00.000000Z]
  end

  test "the editor says it's snoozed, until it isn't" do
    r = %Wx.Reminder{remind_at: ~U[2026-12-17 14:00:00Z]}
    note = &Wx.When.snooze_note(%{r | snoozed_until: &1}, "Europe/Berlin", &2)
    now = ~U[2026-12-17 14:01:00Z]
    assert note.(nil, now) == nil
    assert note.(~U[2026-12-17 14:11:00Z], now) == "Snoozed until 15:11"
    assert note.(~U[2026-12-17 14:11:00Z], ~U[2026-12-17 14:11:00Z]) == nil
    assert note.(~U[2026-12-18 08:00:00Z], now) == "Snoozed until Fri, Dec 18 at 09:00"
  end

  test "a completed to-do's reminder isn't sent; reopened before it's due, it is" do
    ann = user!("ann")
    task = task!(ann, list!(ann, "Groceries"), "Milk")
    {:ok, %{value: r}} = UserItems.create(ann, :reminder, %{"id" => UUIDv7.generate(), "task_id" => task.id, "remind_at" => DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), 3600))})
    complete = fn done -> {:ok, _} = Tasks.update(ann, task.id, %{"revision" => reload(task).revision, "completed" => done}) end

    Phoenix.PubSub.subscribe(Wx.PubSub, Wx.Api.Broadcast.topic(ann.id))
    complete.(true)
    assert Reminders.deliver(r.id, DateTime.to_iso8601(r.remind_at)) == :skipped
    refute_receive {:wx_reminder, _}, 50
    complete.(false)
    assert {:delivered, _} = Reminders.deliver(r.id, DateTime.to_iso8601(r.remind_at))
  end

  test "reminders can only point at to-dos you can see" do
    ann = user!("ann")
    bob = user!("bob")
    task = task!(ann, list!(ann, "Private"), "Secret")

    assert {:error, :not_found} =
             UserItems.create(bob, :reminder, %{"id" => UUIDv7.generate(), "task_id" => task.id, "remind_at" => DateTime.to_iso8601(DateTime.utc_now())})
  end

  test "completing a repeating to-do creates the next one exactly once, with its page's writing (no note rows)" do
    ann = user!("ann")
    list = list!(ann, "Chores")
    task = task!(ann, list, "Water plants", %{"due_date" => "2026-11-30", "recurrence_type" => "week", "recurrence_interval" => 2})
    {:ok, _} = Wx.ListItems.create(ann, :note, %{"id" => UUIDv7.generate(), "task_id" => task.id, "body" => Base.encode64("x"), "plain_text" => "an old note"})
    {:ok, sub} = Wx.Api.Router.call("POST", "subtasks", %{"id" => UUIDv7.generate(), "task_id" => task.id, "title" => "Ferns", "position" => "a0"}, ann)
    {:ok, _} = Wx.Pages.create(ann, task.id, [Wx.PageBlocks.text_block("the ferns too"), Wx.PageBlocks.block("subtask", sub.object.id)])

    {:ok, %{changes: changes}} = Tasks.update(ann, task.id, %{"revision" => task.revision, "completed" => true})
    next = Enum.find(changes, &match?(%Wx.Task{completed: false}, &1))
    assert next.due_date == ~D[2026-12-14]
    assert next.title == "Water plants"
    refute Enum.any?(changes, &match?(%Wx.Note{}, &1))
    assert [%Wx.Page{plain_text: "the ferns too"} = page] = Enum.filter(changes, &match?(%Wx.Page{}, &1))
    assert page.task_id == next.id and page.list_id == list.id
    assert [%{"kind" => "text", "text" => "the ferns too"}] = Wx.Automerge.page_blocks(page.body)
    assert reload(task).next_occurrence_id == next.id

    # Uncomplete and complete again: still one next occurrence.
    t = reload(task)
    {:ok, _} = Tasks.update(ann, t.id, %{"revision" => t.revision, "completed" => false})
    t = reload(task)
    {:ok, %{changes: again}} = Tasks.update(ann, t.id, %{"revision" => t.revision, "completed" => true})
    refute Enum.any?(again, &match?(%Wx.Task{completed: false}, &1))
  end

  test "a repeat on weekdays: the next to-do is on the next of them, with the same days, and a fixed reminder moves as its due date did" do
    ann = user!("ann")
    list = list!(ann, "Chores")
    # Thursday, Dec 24, 2026; Mondays and Thursdays.
    task = task!(ann, list, "Bins out", %{"due_date" => "2026-12-24", "recurrence_type" => "week", "recurrence_interval" => 1, "recurrence_days" => [4, 1, 4]})
    assert task.recurrence_days == [1, 4]
    {:ok, _} = UserItems.create(ann, :reminder, %{"id" => UUIDv7.generate(), "task_id" => task.id, "remind_at" => "2026-12-23T19:00:00Z", "time_zone" => "UTC"})

    {:ok, %{changes: changes, private: mine}} = Tasks.update(ann, task.id, %{"revision" => task.revision, "completed" => true})
    next = Enum.find(changes, &match?(%Wx.Task{completed: false}, &1))
    assert {next.due_date, next.recurrence_type, next.recurrence_interval, next.recurrence_days} == {~D[2026-12-28], "week", 1, [1, 4]}
    # Four days later, as the due date moved (not a week, as a weekly repeat's would).
    assert [%Wx.Reminder{remind_at: at}] = Enum.filter(mine, &match?(%Wx.Reminder{task_id: id} when id == next.id, &1))
    assert DateTime.compare(at, ~U[2026-12-27 19:00:00Z]) == :eq
  end

  test "weekdays are only for weekly repeats: another repeat, or none, drops them; others are refused" do
    ann = user!("ann")
    task = task!(ann, list!(ann, "Chores"), "Bins out", %{"due_date" => "2026-12-24", "recurrence_type" => "week", "recurrence_interval" => 1, "recurrence_days" => [1, 4]})
    # An older app's menu, which doesn't know the days: Monthly.
    {:ok, _} = Tasks.update(ann, task.id, %{"revision" => task.revision, "recurrence_type" => "month", "recurrence_interval" => 1})
    t = reload(task)
    assert {t.recurrence_type, t.recurrence_days} == {"month", nil}
    {:ok, _} = Tasks.update(ann, t.id, %{"revision" => t.revision, "recurrence_type" => "week", "recurrence_days" => []})
    assert reload(task).recurrence_days == nil
    t = reload(task)
    assert {:error, _} = Tasks.update(ann, t.id, %{"revision" => t.revision, "recurrence_days" => [0, 8]})
    {:ok, _} = Tasks.update(ann, t.id, %{"revision" => t.revision, "recurrence_days" => [7]})
    t = reload(task)
    {:ok, _} = Tasks.update(ann, t.id, %{"revision" => t.revision, "recurrence_type" => nil, "recurrence_interval" => nil})
    assert reload(task).recurrence_days == nil
  end

  # --- Counted from the day it's completed (fixtures/when.json next_due has the dates) ---

  defp complete!(user, task) do
    result = update_task!(user, task, %{"completed" => true})
    {Enum.find(result.changes, &match?(%Wx.Task{completed: false}, &1)), result}
  end

  test "a repeat counts from its due date until it's told to count from completion; the next one counts the same way" do
    ann = user!("ann")
    today = Date.utc_today()
    due = Date.add(today, -10)
    task = task!(ann, list!(ann, "Home"), "Water plants", %{"due_date" => Date.to_iso8601(due), "recurrence_type" => "week", "recurrence_interval" => 1})
    assert task.recurrence_from == nil and Wx.Api.Json.encode(task).recurrence_from == nil
    {next, _} = complete!(ann, task)
    assert {next.due_date, next.recurrence_from} == {Date.add(due, 7), nil}

    update_task!(ann, next, %{"recurrence_from" => "completed"})
    assert Wx.Api.Json.encode(reload(next)).recurrence_from == "completed"
    {third, _} = complete!(ann, next)
    assert {third.due_date, third.recurrence_from, third.recurrence_type, third.recurrence_interval} == {Date.add(today, 7), "completed", "week", 1}
    # And back.
    update_task!(ann, third, %{"recurrence_from" => nil})
    {fourth, _} = complete!(ann, third)
    assert fourth.due_date == Date.add(today, 14)
  end

  test "set in the same write that completes it, it counts; completed again after reopening, there's still one next to-do" do
    ann = user!("ann")
    task = task!(ann, list!(ann, "Home"), "Filters", %{"due_date" => "2020-01-31", "recurrence_type" => "month", "recurrence_interval" => 3})
    %{changes: changes} = update_task!(ann, task, %{"completed" => true, "recurrence_from" => "completed"})
    next = Enum.find(changes, &match?(%Wx.Task{completed: false}, &1))
    assert next.due_date == Date.shift(Date.utc_today(), month: 3)
    update_task!(ann, task, %{"completed" => false})
    assert {nil, _} = complete!(ann, task)
    assert Repo.aggregate(where(Wx.Task, list_id: ^task.list_id), :count) == 2
  end

  test "the day it's completed is the day where the person who completes it is" do
    ann = user!("ann")
    bob = user!("bob")
    # Never the same day in both: 25 hours apart.
    for {who, zone} <- [{ann, "Pacific/Pago_Pago"}, {bob, "Pacific/Kiritimati"}], do: {:ok, _} = Wx.Api.Router.call("POST", "settings", %{"id" => UUIDv7.generate(), "key" => "time_zone", "value" => zone}, who)
    {early, late} = {elem(Wx.Web.today(ann), 0), elem(Wx.Web.today(bob), 0)}
    assert Date.compare(early, late) == :lt
    list = list!(ann, "Home")
    share!(ann, list, bob)
    chore = fn -> task!(ann, list, "Sweep", %{"due_date" => "2020-01-06", "recurrence_type" => "day", "recurrence_interval" => 1, "recurrence_from" => "completed"}) end
    assert elem(complete!(ann, chore.()), 0).due_date == Date.add(early, 1)
    assert elem(complete!(bob, chore.()), 0).due_date == Date.add(late, 1)
  end

  test "only a repeat counts from anything: Never drops it, \"due\" is the usual, and nothing else is taken" do
    ann = user!("ann")
    list = list!(ann, "Home")
    assert task!(ann, list, "Once", %{"recurrence_from" => "completed"}).recurrence_from == nil
    task = task!(ann, list, "Weekly", %{"due_date" => "2027-01-04", "recurrence_type" => "week", "recurrence_interval" => 1, "recurrence_from" => "completed"})
    # An app that doesn't know it changes the repeat: it stays.
    update_task!(ann, task, %{"recurrence_type" => "month", "recurrence_interval" => 2})
    assert reload(task).recurrence_from == "completed"
    assert {:error, {:invalid, _}} = Tasks.update(ann, task.id, %{"revision" => reload(task).revision, "recurrence_from" => "creation"})
    update_task!(ann, task, %{"recurrence_from" => "due"})
    assert reload(task).recurrence_from == nil
    update_task!(ann, task, %{"recurrence_from" => "completed"})
    update_task!(ann, task, %{"recurrence_type" => nil, "recurrence_interval" => nil})
    assert reload(task).recurrence_from == nil
  end

  test "counted from completion, reminders move as the due date did" do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Home")
    share!(ann, list, bob)
    today = Date.utc_today()
    due = Date.add(today, -10)
    task = task!(ann, list, "Water plants", %{"due_date" => Date.to_iso8601(due), "recurrence_type" => "week", "recurrence_interval" => 1, "recurrence_from" => "completed"})
    remind!(ann, task, relative(-1, "18:00", "Etc/UTC"))
    remind!(bob, task, %{"remind_at" => "#{Date.add(due, -2)}T08:00:00Z", "time_zone" => "Etc/UTC"})
    {next, _} = complete!(ann, task)
    assert next.due_date == Date.add(today, 7)
    carried = Wx.Reminder |> where(task_id: ^next.id) |> Repo.all() |> Map.new(&{&1.user_id, &1})
    # The day before, and two days before, as they were.
    assert DateTime.compare(carried[ann.id].remind_at, DateTime.new!(Date.add(today, 6), ~T[18:00:00])) == :eq
    assert DateTime.compare(carried[bob.id].remind_at, DateTime.new!(Date.add(today, 5), ~T[08:00:00])) == :eq
    # Both are still to come, so both ring.
    for r <- Map.values(carried), do: assert_enqueued(worker: Reminders.Job, args: %{reminder_id: r.id, revision: r.revision})
  end

  test "several repeats completed at once each count their own way" do
    ann = user!("ann")
    list = list!(ann, "Home")
    today = Date.utc_today()
    [a, b] = for from <- [nil, "completed"], do: task!(ann, list, "Chore", %{"due_date" => Date.to_iso8601(Date.add(today, -3)), "recurrence_type" => "day", "recurrence_interval" => 1, "recurrence_from" => from})
    {:ok, _} = Tasks.update_many(ann, for(t <- [a, b], do: %{"id" => t.id, "revision" => t.revision, "completed" => true}))
    next = fn t -> Repo.get!(Wx.Task, reload(t).next_occurrence_id).due_date end
    assert {next.(a), next.(b)} == {Date.add(today, -2), Date.add(today, 1)}
  end

  # --- Relative and fixed reminders (fixtures/when.json has the arithmetic) ---

  defp remind!(user, task, attrs) do
    {:ok, %{value: r}} = UserItems.create(user, :reminder, Map.merge(%{"id" => UUIDv7.generate(), "task_id" => task.id}, attrs))
    r
  end

  defp relative(offset, time, zone \\ "Europe/Berlin"),
    do: %{"mode" => "relative", "day_offset" => offset, "local_time" => time, "time_zone" => zone}

  defp update_task!(user, task, attrs) do
    t = reload(task)
    {:ok, result} = Tasks.update(user, t.id, Map.put(attrs, "revision", t.revision))
    result
  end

  test "someone removed from the list doesn't learn the new due date from their reminder" do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Shop")
    m = share!(ann, list, bob)
    task = task!(ann, list, "Call the assembler", %{"due_date" => "2027-12-14"})
    his = remind!(bob, task, relative(-1, "18:00"))
    hers = remind!(ann, task, relative(-1, "18:00"))
    {:ok, _} = Wx.Api.Router.call("DELETE", "list_memberships/#{m.id}", %{"revision" => reload(m).revision}, ann)

    result = update_task!(ann, task, %{"due_date" => "2027-12-21"})
    assert reload(his).remind_at == his.remind_at
    refute bob.id in result.users
    assert DateTime.compare(reload(hers).remind_at, ~U[2027-12-20 17:00:00Z]) == :eq
  end

  test "a relative reminder resolves from the due date and follows it, whoever moves it" do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Shop")
    share!(ann, list, bob)
    task = task!(ann, list, "Call the assembler", %{"due_date" => "2027-12-14"})
    r = remind!(ann, task, relative(-1, "18:00"))
    assert r.mode == "relative"
    assert DateTime.compare(r.remind_at, ~U[2027-12-13 17:00:00Z]) == :eq

    # Bob moves the to-do: Ann's reminder moves, privately (not in the shared result).
    %{changes: changes} = update_task!(bob, task, %{"due_date" => "2027-12-21"})
    refute Enum.any?(changes, &match?(%Wx.Reminder{}, &1))
    moved = reload(r)
    assert DateTime.compare(moved.remind_at, ~U[2027-12-20 17:00:00Z]) == :eq
    assert moved.revision == r.revision + 1
    assert_enqueued(worker: Reminders.Job, args: %{reminder_id: r.id, remind_at: DateTime.to_iso8601(moved.remind_at), revision: moved.revision})
    assert Reminders.deliver(r.id, DateTime.to_iso8601(r.remind_at), r.revision) == :skipped

    # No due date left: it keeps its instant, as a fixed one.
    update_task!(bob, task, %{"due_date" => nil})
    fixed = reload(r)
    assert fixed.mode == "fixed" and is_nil(fixed.day_offset)
    assert fixed.remind_at == moved.remind_at
    # It's still delivered: a job for the new revision (the old one's revision no longer matches).
    assert fixed.revision == moved.revision + 1
    assert_enqueued(worker: Reminders.Job, args: %{reminder_id: r.id, remind_at: DateTime.to_iso8601(fixed.remind_at), revision: fixed.revision})
    assert {:delivered, _} = Reminders.deliver(r.id, DateTime.to_iso8601(fixed.remind_at), fixed.revision)
  end

  test "a fixed reminder stays put when the due date moves" do
    ann = user!("ann")
    task = task!(ann, list!(ann), "Pay rent", %{"due_date" => "2026-12-14"})
    r = remind!(ann, task, %{"remind_at" => "2026-12-12T08:00:00Z"})
    assert r.mode == "fixed"
    update_task!(ann, task, %{"due_date" => "2026-12-20"})
    assert reload(r).remind_at == r.remind_at
    assert reload(r).revision == r.revision
  end

  test "relative needs a due date; reminders on undated to-dos are fixed" do
    ann = user!("ann")
    task = task!(ann, list!(ann), "Someday")
    assert {:error, {:invalid, _}} = UserItems.create(ann, :reminder, Map.merge(%{"id" => UUIDv7.generate(), "task_id" => task.id}, relative(0, "09:00")))
    assert %{mode: "fixed"} = remind!(ann, task, %{"remind_at" => "2026-12-13T08:00:00Z", "time_zone" => "Europe/Berlin"})
  end

  test "validation: offsets in range, a known zone, a time" do
    ann = user!("ann")
    task = task!(ann, list!(ann), "x", %{"due_date" => "2026-12-14"})
    for bad <- [relative(-400, "09:00"), relative(0, "09:00", "Mars/Base"), Map.delete(relative(0, "09:00"), "local_time"), %{"mode" => "sometimes", "remind_at" => "2026-12-13T08:00:00Z"}] do
      assert {:error, {:invalid, _}} = UserItems.create(ann, :reminder, Map.merge(%{"id" => UUIDv7.generate(), "task_id" => task.id}, bad)), inspect(bad)
    end
  end

  test "an older client's timestamp-only edit makes a relative reminder fixed; an edit naming neither keeps the rule" do
    ann = user!("ann")
    task = task!(ann, list!(ann), "x", %{"due_date" => "2026-12-14"})
    r = remind!(ann, task, relative(0, "09:00"))
    {:ok, %{value: same}} = UserItems.update(ann, :reminder, r.id, %{"revision" => r.revision})
    assert same.mode == "relative"
    {:ok, %{value: legacy}} = UserItems.update(ann, :reminder, r.id, %{"revision" => same.revision, "remind_at" => "2026-12-14T10:00:00Z"})
    assert legacy.mode == "fixed" and is_nil(legacy.local_time)
    assert DateTime.compare(legacy.remind_at, ~U[2026-12-14 10:00:00Z]) == :eq
    # And back to relative, as a new client writes it.
    {:ok, %{value: back}} = UserItems.update(ann, :reminder, r.id, Map.put(relative(-1, "18:00"), "revision", legacy.revision))
    assert back.mode == "relative"
    assert DateTime.compare(back.remind_at, ~U[2026-12-13 17:00:00Z]) == :eq
  end

  test "moving a reminder A → B → A before it's due delivers once" do
    ann = user!("ann")
    task = task!(ann, list!(ann), "x")
    a = DateTime.utc_now() |> DateTime.add(3600) |> DateTime.truncate(:second)
    b = DateTime.add(a, 600)
    r = remind!(ann, task, %{"remind_at" => DateTime.to_iso8601(a)})
    {:ok, %{value: r2}} = UserItems.update(ann, :reminder, r.id, %{"revision" => r.revision, "remind_at" => DateTime.to_iso8601(b)})
    {:ok, %{value: r3}} = UserItems.update(ann, :reminder, r.id, %{"revision" => r2.revision, "remind_at" => DateTime.to_iso8601(a)})

    jobs = all_enqueued(worker: Reminders.Job) |> Enum.filter(&(&1.args["reminder_id"] == r.id))
    delivered = Enum.count(jobs, &match?({:delivered, _}, Reminders.deliver(&1.args["reminder_id"], &1.args["remind_at"], &1.args["revision"])))
    assert length(jobs) == 3
    assert delivered == 1
    assert r3.revision == 3
  end

  test "a completed to-do's reminder isn't delivered" do
    ann = user!("ann")
    task = task!(ann, list!(ann), "x")
    r = remind!(ann, task, %{"remind_at" => DateTime.utc_now() |> DateTime.add(60) |> DateTime.to_iso8601()})
    update_task!(ann, task, %{"completed" => true})
    assert Reminders.deliver(r.id, DateTime.to_iso8601(r.remind_at), r.revision) == :skipped
  end

  test "completing a weekly to-do carries each member's reminder to the next one, privately, whoever completes it" do
    ann = user!("ann")
    bob = user!("bob")
    cat = user!("cat")
    list = list!(ann, "Team")
    share!(ann, list, bob)
    m = share!(ann, list, cat)
    task = task!(ann, list, "Standup notes", %{"due_date" => "2027-12-13", "recurrence_type" => "week", "recurrence_interval" => 1})
    a = remind!(ann, task, relative(-1, "18:00"))
    b = remind!(bob, task, %{"remind_at" => "2027-12-13T08:00:00Z", "time_zone" => "Europe/Berlin"})
    _c = remind!(cat, task, relative(0, "09:00"))
    # Cat leaves: her reminder isn't carried.
    {:ok, _} = Wx.Api.Router.call("DELETE", "list_memberships/#{m.id}", %{"revision" => reload(m).revision}, ann)

    %{changes: changes} = update_task!(bob, task, %{"completed" => true})
    refute Enum.any?(changes, &match?(%Wx.Reminder{}, &1))
    next = Enum.find(changes, &match?(%Wx.Task{completed: false}, &1))
    assert next.due_date == ~D[2027-12-20]

    carried = Wx.Reminder |> where(task_id: ^next.id) |> Wx.Repo.all() |> Map.new(&{&1.user_id, &1})
    assert Map.keys(carried) |> Enum.sort() == Enum.sort([ann.id, bob.id])
    assert carried[ann.id].mode == "relative" and carried[ann.id].day_offset == -1
    assert DateTime.compare(carried[ann.id].remind_at, ~U[2027-12-19 17:00:00Z]) == :eq
    assert carried[bob.id].mode == "fixed"
    assert DateTime.compare(carried[bob.id].remind_at, ~U[2027-12-20 08:00:00Z]) == :eq
    assert reload(a).task_id == task.id and reload(b).task_id == task.id

    # Uncomplete and complete again: no second set.
    update_task!(ann, task, %{"completed" => false})
    update_task!(ann, task, %{"completed" => true})
    assert Wx.Reminder |> where(task_id: ^next.id) |> Wx.Repo.aggregate(:count) == 2
  end

  test "a reminder carried past its time (completed late) is kept but not delivered" do
    ann = user!("ann")
    task = task!(ann, list!(ann), "Late", %{"due_date" => "2020-01-06", "recurrence_type" => "day", "recurrence_interval" => 1})
    remind!(ann, task, relative(0, "09:00"))
    %{changes: changes} = update_task!(ann, task, %{"completed" => true})
    next = Enum.find(changes, &match?(%Wx.Task{completed: false}, &1))
    [carried] = Wx.Reminder |> where(task_id: ^next.id) |> Wx.Repo.all()
    assert carried.mode == "relative"
    refute Enum.any?(all_enqueued(worker: Reminders.Job), &(&1.args["reminder_id"] == carried.id))
  end

  test "reminders serialize their rule" do
    ann = user!("ann")
    task = task!(ann, list!(ann), "x", %{"due_date" => "2026-12-14"})
    json = ann |> remind!(task, relative(-1, "18:00")) |> Wx.Api.Json.encode()
    assert %{mode: "relative", day_offset: -1, local_time: "18:00", time_zone: "Europe/Berlin"} = json
  end

  test "next dates" do
    assert Repeat.next_date(~D[2026-01-31], "month", 1) == ~D[2026-02-28]
    assert Repeat.next_date(~D[2026-11-30], "day", 3) == ~D[2026-12-03]
    assert Repeat.next_date(~D[2024-02-29], "year", 1) == ~D[2025-02-28]
  end

  test "an email or push still waiting when someone is removed from the list isn't sent" do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Shop")
    m = share!(ann, list, bob)
    task = task!(ann, list, "Call the assembler", %{"due_date" => "2027-12-14"})
    r = remind!(bob, task, relative(-1, "18:00"))
    update_task!(ann, task, %{"assignee_id" => bob.id})
    assigned = %{"kind" => "assigned", "task_id" => task.id, "to" => bob.id}
    reminder = %{"kind" => "reminder", "reminder_id" => r.id}
    assert Wx.Notify.build(assigned) && Wx.Push.note(assigned) && Wx.Notify.build(reminder)

    # Removed, and (as if the job ran between the two) the to-do still says it's theirs.
    {:ok, _} = Wx.Api.Router.call("DELETE", "list_memberships/#{m.id}", %{"revision" => reload(m).revision}, ann)
    Repo.update_all(where(Wx.Task, id: ^task.id), set: [assignee_id: bob.id])
    refute Wx.Notify.build(assigned)
    refute Wx.Push.note(assigned)
    refute Wx.Notify.build(reminder)
  end
end
