defmodule Wx.Tasks do
  @moduledoc """
  Writes for to-dos. A move is an update that changes `list_id` (and usually
  `position`); the to-do keeps its id.
  """

  import Ecto.Query
  alias Wx.{FractionalIndex, Lists, Repo, Task, User}
  alias Wx.Sync.{Params, Result, Tree}
  alias Wx.Sync.Tree.Access

  def create(%User{} = user, params) do
    with {:ok, id} <- Params.id(params) do
      Result.transact(fn ->
        case Repo.get(Task, id) do
          nil -> if Wx.DeletedAtSweeper.swept?(id), do: {:error, :not_found}, else: insert(user, id, params)
          # A retry of your own create gets the row back, but only while you can still
          # read it (not after you were removed from its list, or it moved away).
          %Task{created_by_id: creator} = task when creator == user.id ->
            if Wx.Sync.Reads.tasks_by_ids(user, [id]) == [], do: {:error, :not_found}, else: %Result{value: task, changes: [task]}
          _ -> {:error, :id_taken}
        end
      end)
    end
  end

  defp insert(user, id, params) do
    # An importer's completion date: server code only (an atom key, which no request's JSON has).
    {imported_completed_at, params} = Map.pop(params, :completed_at)
    list_id = Map.get(params, "list_id")

    with true <- Wx.UUIDv7.valid?(list_id) || {:error, {:invalid, "list_id is required"}},
         {:ok, list} <- Lists.locked_live_list(list_id),
         access = Tree.lock_access([list]),
         :ok <- authorize_in(access, user, list_id),
         # How many it holds and where its last one is, in one query.
         {live, last} = live_and_last(list_id),
         :ok <- Wx.Limits.tasks_counted(live),
         {:ok, position} <- position(params, last),
         attrs = Map.put(params, "position", position),
         {:ok, changeset} <- task_changeset(%Task{id: id, created_by_id: user.id, created_via: Wx.History.client_name()}, list, attrs, user, access, list_id),
         changeset = completed_on(changeset, imported_completed_at),
         {:ok, task} <- insert_row(changeset) do
      users = Tree.bump_lists([list_id], access)
      %Result{value: task, changes: [task], users: users}
    end
  end

  def update(%User{} = user, id, params), do: update_many(user, [Map.put(params, "id", id)])

  @most_at_once 1_000

  @doc """
  Changes several to-dos in one write: all of them, or none when one can't be. Each is what
  `update/3` takes, with its `id` (each to-do once). The result's value is the first one.
  """
  def update_many(%User{} = user, [first | _] = changes) do
    with :ok <- each_once(changes), {:ok, bases} <- collect(changes, &Params.revision/1) do
      Result.transact(fn ->
        with {:ok, tasks} <- changes |> Enum.map(& &1["id"]) |> Enum.sort() |> collect(&locked_live_task/1),
             by_id = Map.new(tasks, &{&1.id, &1}),
             moves = for({params, base} <- Enum.zip(changes, bases), do: move(by_id[params["id"]], params, base)),
             true <- Enum.all?(moves, &Wx.UUIDv7.valid?(&1.to)) || {:error, {:invalid, "list_id is not a UUID"}},
             in_order = Enum.sort_by(moves, & &1.task.id),
             children = Map.new(in_order, &{&1.task.id, if(&1.moving?, do: Wx.ListItems.lock_children(&1.task.id), else: [])}),
             # Everyone's reminders follow a new due date and are carried to a repeat's next to-do.
             # (Completing a to-do that doesn't repeat needs none: nothing is carried.)
             reminders = Map.new(in_order, &{&1.task.id, if(Map.has_key?(&1.params, "due_date") or &1.carries?, do: Wx.Reminders.lock_for_task(&1.task.id), else: [])}),
             list_ids = moves |> Enum.flat_map(&[&1.task.list_id, &1.to]) |> Enum.uniq(),
             lists = Tree.lock_lists(list_ids),
             :ok <- all_live(lists, list_ids),
             access = Tree.lock_access(lists),
             {:ok, _} <- collect(list_ids, &with(:ok <- authorize_in(access, user, &1), do: {:ok, &1})),
             {:ok, _} <- collect(moves, &with(:ok <- Params.check_revision(&1.task, &1.base), do: {:ok, &1})),
             :ok <- room(moves),
             {:ok, written} <- collect(moves, &write_one(&1, user, access, children, reminders)) do
          case Enum.filter(written, & &1.changed?) do
            # Nothing changed (a field saved as it was): no write, no bumps for every member.
            [] ->
              %Result{value: by_id[first["id"]], changes: [], users: []}

            some ->
              lists = some |> Enum.flat_map(& &1.lists) |> Enum.uniq()
              all = fn key -> Enum.flat_map(some, & &1[key]) end
              users = Tree.bump_lists(lists, access, %{rows: all.(:moved) ++ all.(:followed), users: all.(:owners) ++ Enum.map(all.(:carried), & &1.user_id)})
              rows = &Enum.map(&1, fn {schema, id} -> Repo.get!(schema, id) end)
              # Reminders that followed the due date or were carried to the next to-do: live to their
              # owners only, so an app that applies this change without a walk has them.
              private = rows.(all.(:followed)) ++ all.(:carried)
              %Result{value: hd(written).task, changes: Enum.map(some, & &1.task) ++ rows.(all.(:moved)) ++ all.(:next), users: users, private: private}
          end
        end
      end)
    end
  end

  def update_many(_user, _changes), do: {:error, {:invalid, "Say which to-dos change."}}

  defp each_once(changes) do
    ids = Enum.map(changes, &(is_map(&1) && &1["id"]))

    cond do
      length(ids) > @most_at_once -> {:error, {:invalid, "Change at most #{@most_at_once} to-dos at a time."}}
      not Enum.all?(ids, &is_binary/1) or Enum.uniq(ids) != ids -> {:error, {:invalid, "Each to-do needs its id, once."}}
      true -> :ok
    end
  end

  # Each one's `{:ok, value}`, or the first error.
  defp collect(items, fun) do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, done} ->
      case fun.(item) do
        {:ok, value} -> {:cont, {:ok, [value | done]}}
        error -> {:halt, error}
      end
    end)
    |> then(&with {:ok, done} <- &1, do: {:ok, Enum.reverse(done)})
  end

  # What a change asks of its to-do: where it goes, and whether it makes a repeat's next one.
  defp move(task, params, base) do
    to = Map.get(params, "list_id", task.list_id)
    carries? = params["completed"] in [true, "true"] and not is_nil(Map.get(params, "recurrence_type", task.recurrence_type))
    %{task: task, params: params, base: base, to: to, moving?: to != task.list_id, carries?: carries?}
  end

  # A list needs room for what moves there, and for the next to-do that completing a repeat makes (once).
  defp room(moves) do
    adding =
      for m <- moves, reduce: %{} do
        lists ->
          n = Enum.count([m.moving?, m.carries? and not m.task.completed and is_nil(m.task.next_occurrence_id)], & &1)
          if n == 0, do: lists, else: Map.update(lists, m.to, n, &(&1 + n))
      end

    with {:ok, _} <- collect(Map.to_list(adding), fn {list, n} -> with(:ok <- Wx.Limits.task(list, n), do: {:ok, list}) end), do: :ok
  end

  # One to-do's change and what goes with it; the bump comes after, once for all of them.
  defp write_one(%{task: task, to: to} = move, user, access, children, reminders) do
    fields = Enum.map(Task.editable_fields(), &to_string/1)
    reminders = reminders[task.id]

    with {:ok, changeset} <- task_changeset(task, nil, Map.take(move.params, fields), user, access, to),
         :changed <- if(changeset.valid? and changeset.changes == %{}, do: :unchanged, else: :changed),
         # The change and the to-do's revision in one UPDATE (the row is locked: one more is right).
         {:ok, updated} <- update_row(Ecto.Changeset.change(changeset, revision: task.revision + 1)) do
      Tree.record_written(Task, updated)
      # A to-do's notes, comments and files move with it.
      moved = Wx.ListItems.move_children(children[task.id], to)
      # Relative reminders (anyone's in the list) move with the due date: private rows, bumped for their
      # owners only. Not those of someone who was removed or left: theirs would tell them the new date.
      readers = access |> Access.members_of(to) |> Enum.filter(&is_nil(&1.deleted_at)) |> MapSet.new(& &1.user_id)

      {followed, owners} =
        if Ecto.Changeset.changed?(changeset, :due_date),
          do: reminders |> Enum.filter(&(&1.user_id in readers)) |> Wx.Reminders.follow_due_date(updated.due_date),
          else: {[], []}

      # Completing a repeating to-do creates the next one (once), with each member's reminder carried to it.
      {next, carried} =
        if Ecto.Changeset.get_change(changeset, :completed) == true do
          members = access |> Access.members_of(to) |> Enum.filter(&(&1.status == "accepted" and is_nil(&1.deleted_at))) |> Enum.map(& &1.user_id)
          current = Enum.map(reminders, &Repo.get!(Wx.Reminder, &1.id))
          Wx.Repeat.maybe_create_next(updated, user, current, members)
        else
          {[], []}
        end

      {:ok, %{changed?: true, task: updated, lists: Enum.uniq([task.list_id, to]), moved: moved, followed: followed, owners: owners, next: next, carried: carried}}
    else
      :unchanged -> {:ok, %{changed?: false, task: task}}
      error -> error
    end
  end

  def delete(%User{} = user, id, params) do
    with {:ok, base} <- Params.revision(params) do
      Result.transact(fn ->
        with {:ok, task} <- locked_live_task(id),
             lists = Tree.lock_lists([task.list_id]),
             :ok <- all_live(lists, [task.list_id]),
             access = Tree.lock_access(lists),
             :ok <- authorize_in(access, user, task.list_id),
             :ok <- Params.check_revision(task, base) do
          Repo.update_all(where(Task, id: ^id), set: [deleted_at: DateTime.utc_now(), deleted_by_id: user.id])
          users = Tree.bump_lists([task.list_id], access, %{tasks: [id]})
          task = Repo.get!(Task, id)
          %Result{value: task, changes: [task], users: users}
        end
      end)
    end
  end

  @doc "Undoes a delete: anyone who could delete the to-do can bring it back, with its notes, comments and files."
  def restore(%User{} = user, id) do
    Result.transact(fn ->
      with true <- Wx.UUIDv7.valid?(id) || {:error, :not_found},
           %Task{deleted_at: %DateTime{}} = task <- Tree.lock_task(id) || {:error, :not_found},
           lists = Tree.lock_lists([task.list_id]),
           :ok <- all_live(lists, [task.list_id]),
           access = Tree.lock_access(lists),
           :ok <- authorize_in(access, user, task.list_id),
           # Back in the list, it counts: a full list takes no more (docs/limits.md).
           :ok <- Wx.Limits.task(task.list_id) do
        Repo.update_all(where(Task, id: ^id), set: [deleted_at: nil, deleted_by_id: nil])
        users = Tree.bump_lists([task.list_id], access, %{tasks: [id]})
        task = Repo.get!(Task, id)
        %Result{value: task, changes: [task], users: users}
      else
        # Restored already (the answer to a first try was lost, or someone else did): as it is now.
        %Task{deleted_at: nil} = task ->
          if Wx.Sync.Reads.membership_in_list(user, task.list_id), do: %Result{value: task, changes: [], users: []}, else: {:error, :not_found}

        error -> error
      end
    end)
  end

  # A completed to-do made with the date it was completed elsewhere (never later than now).
  defp completed_on(changeset, %DateTime{} = at) do
    if Ecto.Changeset.get_field(changeset, :completed) do
      at = Enum.min([at, DateTime.utc_now()], DateTime)
      Ecto.Changeset.change(changeset, completed_at: %{at | microsecond: {elem(at.microsecond, 0), 6}})
    else
      changeset
    end
  end

  defp completed_on(changeset, _), do: changeset

  defp task_changeset(task, _list, params, user, access, list_id) do
    {:ok, task |> Task.changeset(params) |> derive(user, access |> Access.members_of(list_id) |> Enum.filter(&(&1.status == "accepted")))}
  end

  defp locked_live_task(id) do
    if Wx.UUIDv7.valid?(id) do
      case Tree.lock_task(id) do
        %Task{deleted_at: nil} = task -> {:ok, task}
        _ -> {:error, :not_found}
      end
    else
      {:error, :not_found}
    end
  end

  defp all_live(lists, ids) do
    if length(lists) == length(ids) and Enum.all?(lists, &is_nil(&1.deleted_at)),
      do: :ok,
      else: {:error, :not_found}
  end

  defp authorize_in(access, user, list_id) do
    Lists.authorize(Access.member(access, list_id, user.id), :write_tasks)
  end

  # Fields the server fills in: who completed it and when, who assigned it and when.
  defp derive(changeset, user, list_memberships) do
    now = DateTime.utc_now()

    changeset
    |> then(fn cs ->
      case Ecto.Changeset.fetch_change(cs, :completed) do
        {:ok, true} -> Ecto.Changeset.change(cs, completed_at: now, completed_by_id: user.id, completed_via: Wx.History.client_name(), agent_claimed: false)
        {:ok, false} -> Ecto.Changeset.change(cs, completed_at: nil, completed_by_id: nil, completed_via: nil)
        :error -> cs
      end
    end)
    |> then(fn cs ->
      assignee = Ecto.Changeset.get_field(cs, :assignee_id)
      member? = is_nil(assignee) or Enum.any?(list_memberships, &(&1.user_id == assignee))

      cond do
        not member? and Ecto.Changeset.changed?(cs, :assignee_id) ->
          Ecto.Changeset.add_error(cs, :assignee_id, "is not a member of the list")

        # Moved to a list the assignee can't see: unassign.
        not member? ->
          Ecto.Changeset.change(cs, assignee_id: nil, assigned_by_id: nil, assigned_at: nil, assigned_via: nil, agent_claimed: false)

        Ecto.Changeset.changed?(cs, :assignee_id) and is_nil(assignee) ->
          Ecto.Changeset.change(cs, assigned_by_id: nil, assigned_at: nil, assigned_via: nil, agent_claimed: false)

        Ecto.Changeset.changed?(cs, :assignee_id) ->
          Ecto.Changeset.change(cs, assigned_by_id: user.id, assigned_at: now, assigned_via: Wx.History.client_name(), agent_claimed: false)

        true ->
          cs
      end
    end)
  end

  @doc """
  A new to-do's position in a list as `user` adds it: nil (the end) when their new to-dos go
  at the bottom, else first or after the starred ones the list begins with (Wx.StarPlacement).
  """
  def new_position(%User{} = user, list_id, starred) do
    if Wx.Web.setting(user, "new_todo_position", "top") == "bottom" do
      nil
    else
      live = where(Task, [t], t.list_id == ^list_id and is_nil(t.deleted_at))
      first = live |> select([t], min(t.position)) |> Repo.one()

      open =
        live
        |> where([t], not t.completed)
        |> order_by([t], [fragment("? COLLATE \"C\"", t.position), t.id])
        |> select([t], %{id: t.id, position: t.position, starred: t.starred})
        |> Repo.all()

      Wx.StarPlacement.new_at_top(starred == true, open, first)
    end
  end

  @doc """
  A position right after the to-do `id` in its list (before whatever follows it, done or not).
  If it's gone from the list, at the end.
  """
  def position_after(list_id, id) do
    case Repo.one(from t in Task, where: t.id == ^id and t.list_id == ^list_id and is_nil(t.deleted_at), select: t.position) do
      nil ->
        FractionalIndex.key_between!(elem(live_and_last(list_id), 1), nil)

      previous ->
        next =
          Task
          |> where([t], t.list_id == ^list_id and is_nil(t.deleted_at) and fragment("? COLLATE \"C\" > ? COLLATE \"C\"", t.position, ^previous))
          |> select([t], fragment("min(? COLLATE \"C\")", t.position))
          |> Repo.one()

        FractionalIndex.key_between!(previous, next)
    end
  end

  defp live_and_last(list_id) do
    Task
    |> where([t], t.list_id == ^list_id and is_nil(t.deleted_at))
    |> select([t], {count(t.id), max(t.position)})
    |> Repo.one()
  end

  defp position(params, last) do
    case Map.get(params, "position") do
      nil ->
        FractionalIndex.key_between(last, nil)

      key ->
        {:ok, key}
    end
  end

  defp insert_row(changeset) do
    case Repo.insert(changeset) do
      {:ok, row} -> {:ok, row}
      {:error, cs} -> {:error, {:invalid, cs}}
    end
  end

  defp update_row(changeset) do
    case Repo.update(changeset) do
      {:ok, row} -> {:ok, row}
      {:error, cs} -> {:error, {:invalid, cs}}
    end
  end
end
