defmodule Wx.Reminders do
  @moduledoc """
  Reminder delivery. Each write of a reminder schedules an Oban job at
  `remind_at` (or when it's snoozed until, `Wx.ReminderRule.rings_at/1`) for the revision that write leaves. A later write (a new time,
  or the same time again after another) schedules its own; an older job sees
  the reminder has moved on and does nothing, so moving A → B → A fires once.
  Delivery: a `"reminder"` event on the user's socket, and an email when none
  of their devices is connected (`Wx.Notify.reminder/1`).

  `follow_due_date/2` moves relative reminders when a to-do's due date changes
  (whoever changed it); `Wx.Repeat` carries reminders to a repeat's next to-do.
  """

  require Logger
  import Ecto.Query
  alias Wx.{Reminder, ReminderRule, Repo, Task}

  @doc "Schedules delivery for a reminder at `revision` (inside the caller's transaction)."
  def schedule(%Reminder{} = reminder, revision) do
    at = ReminderRule.rings_at(reminder)

    %{reminder_id: reminder.id, remind_at: DateTime.to_iso8601(at), revision: revision}
    |> __MODULE__.Job.new(scheduled_at: at)
    |> Oban.insert!()
  end

  @doc """
  Locks a to-do's live reminders (everyone's), in id order: a to-do's
  children come right after it in the lock order (`Wx.Sync.Tree`).
  """
  def lock_for_task(task_id) do
    Reminder
    |> where([r], r.task_id == ^task_id and is_nil(r.deleted_at))
    |> order_by(:id)
    |> lock("FOR NO KEY UPDATE")
    |> Repo.all()
  end

  @doc """
  After a to-do's due date changed to `due`: moves its (locked) relative
  reminders to the new date, or keeps their instant as fixed ones when the
  due date is gone, and schedules each moved one. Returns `{rows, user_ids}`
  to bump: these are private rows, never part of the to-do's shared result.
  """
  def follow_due_date(reminders, due) do
    reminders
    |> Enum.flat_map(fn r ->
      case ReminderRule.follow(r, due) do
        nil ->
          []

        changes ->
          {1, _} = Repo.update_all(where(Reminder, id: ^r.id), set: Map.to_list(changes))
          # Every change bumps the revision, and a job only delivers its own revision: so each one
          # still to come is scheduled again, even when its time stays (the due date removed).
          row = Repo.get!(Reminder, r.id)
          if DateTime.compare(ReminderRule.rings_at(row), DateTime.utc_now()) == :gt, do: schedule(row, r.revision + 1)

          [r]
      end
    end)
    |> then(&{Enum.map(&1, fn r -> {Reminder, r.id} end), &1 |> Enum.map(fn r -> r.user_id end) |> Enum.uniq()})
  end

  @doc "Delivers a reminder if it's still current (the job's revision), live, not done, and readable."
  def deliver(reminder_id, remind_at, revision \\ nil) do
    with %Reminder{deleted_at: nil} = reminder <- Repo.get(Reminder, reminder_id),
         true <- DateTime.to_iso8601(ReminderRule.rings_at(reminder)) == remind_at,
         # Jobs from before revisions were recorded match on the time alone.
         true <- is_nil(revision) or reminder.revision == revision,
         # A completed to-do needs no reminder (as the apps' own, and the email).
         %Task{deleted_at: nil, completed: false} = task <- Repo.get(Task, reminder.task_id),
         %Wx.User{} = user <- Repo.get(Wx.User, reminder.user_id),
         true <- Wx.Sync.Reads.member_of_list?(user, task.list_id) do
      payload = %{reminder_id: reminder.id, task_id: task.id, list_id: task.list_id, title: task.title, remind_at: remind_at}
      # Never who or what: logs aren't for people's data.
      Logger.info("reminder #{reminder.id} delivered")
      Wx.Notify.reminder(reminder)
      Phoenix.PubSub.broadcast(Wx.PubSub, Wx.Api.Broadcast.topic(user.id), {:wx_reminder, payload})
      {:delivered, payload}
    else
      _ -> :skipped
    end
  end

  defmodule Job do
    @moduledoc false
    use Oban.Worker, queue: :reminders, max_attempts: 3

    @impl true
    def perform(%Oban.Job{args: %{"reminder_id" => id, "remind_at" => at} = args}) do
      Wx.Reminders.deliver(id, at, args["revision"])
      :ok
    end
  end
end

defmodule Wx.Repeat do
  @moduledoc """
  Repeating to-dos. Completing one creates the next occurrence on the
  server, in the same transaction, once: the completed to-do records it in
  `next_occurrence_id`, so completing, uncompleting and completing again
  doesn't make a second one. The page's writing (its text blocks and
  dividers, not the rows it places) is copied to the new occurrence's page;
  old note rows aren't (notes are gone).
  """

  import Ecto.Query
  alias Wx.{Repo, Task}

  @doc """
  The next due date after `date` for a recurrence (fixtures/when.json next_dates). With `days`
  (a weekly repeat's ISO weekdays), the next of them later in `date`'s week (weeks start on
  Monday), else the first of them `n` weeks on.
  """
  def next_date(date, type, n, days \\ nil)

  def next_date(%Date{} = date, "week", n, [_ | _] = days) do
    today = Date.day_of_week(date)
    days = Enum.sort(days)

    case Enum.find(days, &(&1 > today)) do
      nil -> Date.add(date, 7 * n - today + hd(days))
      later -> Date.add(date, later - today)
    end
  end

  def next_date(%Date{} = date, type, n, _days), do: step(date, type, n)

  defp step(%Date{} = date, "day", n), do: Date.add(date, n)
  defp step(%Date{} = date, "week", n), do: Date.add(date, 7 * n)
  defp step(%Date{} = date, "month", n), do: Date.shift(date, month: n)
  defp step(%Date{} = date, "year", n), do: Date.shift(date, year: n)

  @doc """
  When a repeating to-do completed on `completed_on` (the completer's day) is next due
  (fixtures/when.json next_due). It counts from its due date, however late or early it was done; with
  none, or with `recurrence_from` "completed", from the day it was completed.
  """
  def next_due(%{recurrence_type: type} = task, %Date{} = completed_on) do
    from = if task.recurrence_from == "completed", do: completed_on, else: task.due_date || completed_on
    next_date(from, type, task.recurrence_interval || 1, task.recurrence_days)
  end

  @doc """
  Creates the next occurrence if `task` was just completed and repeats.
  Returns `{shared_rows, reminder_rows}`: the new to-do (and its page) for
  everyone on the list, and the reminders carried to it, each private to its
  owner (never part of the shared result). `reminders` are the completed
  to-do's live reminders, locked by the caller; `members` the ids of people
  who can still see the list: someone who lost access keeps no reminder.
  """
  def maybe_create_next(task, user, reminders \\ [], members \\ [])

  def maybe_create_next(%Task{completed: true, recurrence_type: type, next_occurrence_id: nil} = task, user, reminders, members)
      when is_binary(type) do
    # The completer's today, in their time zone.
    {today, _zone} = Wx.Web.today(user)
    next_id = Wx.UUIDv7.generate()

    next =
      Repo.insert!(%Task{
        id: next_id,
        list_id: task.list_id,
        title: task.title,
        position: task.position,
        starred: task.starred,
        due_date: next_due(task, today),
        recurrence_type: type,
        recurrence_interval: task.recurrence_interval,
        recurrence_days: task.recurrence_days,
        recurrence_from: task.recurrence_from,
        assignee_id: task.assignee_id,
        assigned_by_id: task.assigned_by_id,
        assigned_at: task.assigned_at,
        created_by_id: user.id
      })

    Repo.update_all(where(Task, id: ^task.id), set: [next_occurrence_id: next_id])

    {[next | copy_writing(task, next_id, user)], carry_reminders(reminders, members, next, Date.diff(next.due_date, task.due_date || today))}
  end

  def maybe_create_next(_task, _user, _reminders, _members), do: {[], []}

  # Each owner's reminder, onto the next to-do: a relative one from its due
  # date, a fixed one advanced by the interval (or as many days as the due date moved). One whose time has already
  # passed (the to-do was completed late) is kept for the occurrences after
  # it, but not delivered.
  defp carry_reminders(reminders, members, next, moved) do
    now = DateTime.utc_now()

    for %Wx.Reminder{deleted_at: nil} = r <- reminders, r.user_id in members do
      fallback = Wx.Web.time_zone(Repo.get!(Wx.User, r.user_id))
      attrs =
        if next.recurrence_days || next.recurrence_from,
          # On weekdays, or counted from the day it's completed, the gap between to-dos changes, so a fixed reminder moves as the due date did.
          do: Wx.ReminderRule.carry(r, next.due_date, "day", moved, fallback),
          else: Wx.ReminderRule.carry(r, next.due_date, next.recurrence_type, next.recurrence_interval, fallback)
      row = Repo.insert!(struct(Wx.Reminder, Map.merge(attrs, %{id: Wx.UUIDv7.generate(), user_id: r.user_id, task_id: next.id})))
      if DateTime.compare(row.remind_at, now) == :gt, do: Wx.Reminders.schedule(row, row.revision)
      row
    end
  end

  # The page's writing, as a fresh document on the next occurrence (nothing to copy: no page).
  defp copy_writing(task, next_id, user) do
    page = Repo.one(from p in Wx.Page, where: p.task_id == ^task.id and is_nil(p.deleted_at), order_by: [desc: p.id], limit: 1)
    writing = if page, do: Enum.filter(Wx.Automerge.page_blocks(page.body), &(&1["kind"] in ["text", "divider"])), else: []

    if Enum.all?(writing, &(&1["kind"] == "text" and String.trim(&1["text"] || "") == "")) do
      []
    else
      [Repo.insert!(%Wx.Page{id: Wx.UUIDv7.generate(), task_id: next_id, list_id: task.list_id, body: Wx.Automerge.page_new(writing),
         plain_text: Wx.PageBlocks.plain_text(writing, %{}), created_by_id: user.id})]
    end
  end
end
