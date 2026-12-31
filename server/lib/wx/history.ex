defmodule Wx.History do
  @moduledoc """
  History for people: what happened to a to-do or a list, who did it, when,
  and a way to go back. It is **not** sync; nothing in the sync walk reads it.

  - `record/2` runs inside every write's transaction (`Wx.Sync.Result`): for
    each changed to-do, list, note, comment or file it stores a snapshot of
    the fields people see, from the rows the write returns (what it wrote:
    the same rows go out as live updates), skipping it if nothing visible
    changed.
  - Each thing keeps its newest 500 entries (`max_entries/0`, docs/limits.md): every night
    `trim/0` (from `Wx.DeletedAtSweeper`) deletes the older ones. Writes pay nothing for it.
  - Reading works out the differences between consecutive snapshots.
  - Restoring writes old values back through the API router, as the person
    restoring, so it's an ordinary edit: permissions apply, it syncs
    everywhere, and it shows up in history too.
  """

  import Ecto.Query
  alias Wx.{Repo, Task, User}
  alias Wx.Api.Router

  defmodule Entry do
    @moduledoc false
    use Ecto.Schema
    @primary_key {:id, :binary_id, autogenerate: false}
    schema "history" do
      field :entity, :string
      field :entity_id, :binary_id
      field :list_id, :binary_id
      field :task_id, :binary_id
      field :actor_id, :binary_id
      field :via, :string
      field :data, :map
      timestamps(type: :utc_datetime_usec, inserted_at: :created_at, updated_at: false)
    end
  end

  @fields %{
    "task" => ~w(title kind url starred due_date recurrence_type recurrence_interval recurrence_days recurrence_from completed assignee_id list_id deleted_at),
    "list" => ~w(title mixed deleted_at),
    "note" => ~w(plain_text deleted_at),
    "comment" => ~w(text author_id deleted_at),
    "file" => ~w(name deleted_at),
    "subtask" => ~w(title completed deleted_at),
    "link" => ~w(url title deleted_at),
    "page" => ~w(plain_text deleted_at)
  }

  @schemas %{Task => "task", Wx.List => "list", Wx.Note => "note", Wx.Comment => "comment", Wx.Attachment => "file", Wx.Subtask => "subtask", Wx.Link => "link", Wx.Page => "page"}

  # ── Recording ────────────────────────────────────────────────────────────

  @doc "Stores snapshots of the changed rows (inside the write's transaction)."
  def record(changes, actor) do
    actor_id = actor && actor.id

    # The last of each row's versions in the write (a row can appear twice).
    for row <- List.wrap(changes), entity = @schemas[row.__struct__], entity != nil do
      {{row.__struct__, row.id}, {row, entity}}
    end
    |> Map.new()
    |> Enum.each(fn {{_schema, id}, {fresh, entity}} ->
      data = snapshot(entity, fresh)
      {latest, previous} = latest_two(id)

      cond do
        latest && latest.data == data ->
          :ok

        # Typing saves often: the same person editing the same thing within
        # a couple of minutes updates one snapshot instead of adding many
        # (unless it was just created or deleted, which stay their own entries).
        coalesce?(latest, previous, actor_id, data) ->
          Repo.update_all(where(Entry, id: ^latest.id), set: [data: data, created_at: DateTime.utc_now()])

        true ->
        Repo.insert!(%Entry{
          id: Wx.UUIDv7.generate(),
          entity: entity,
          entity_id: id,
          list_id: Map.get(fresh, :list_id) || (entity == "list" && id) || nil,
          task_id: Map.get(fresh, :task_id) || (entity == "task" && id) || nil,
          actor_id: actor_id,
          via: Process.get(:wx_via),
          data: data
        })
      end
    end)

    :ok
  end

  @doc "How many entries each thing keeps (docs/limits.md). A test sets a smaller one for its own process."
  def max_entries, do: Process.get(:wx_history_max_entries) || 500

  @doc """
  Deletes every thing's entries older than its newest `max` (nightly, `Wx.DeletedAtSweeper`).
  `only:` limits it to these things' ids (tests). Returns how many were deleted.
  """
  def trim(max \\ max_entries(), opts \\ []) do
    {filter, params} =
      case opts[:only] do
        nil -> {"", [max]}
        ids -> {" AND entity_id = ANY($2)", [max, Enum.map(ids, &Ecto.UUID.dump!/1)]}
      end

    %{num_rows: n} =
      Repo.query!(
        """
        DELETE FROM history WHERE id IN (
          SELECT id FROM (
            SELECT id, row_number() OVER (PARTITION BY entity_id ORDER BY id DESC) AS n FROM history
            WHERE entity_id IN (SELECT entity_id FROM history GROUP BY entity_id HAVING count(*) > $1)#{filter}
          ) newest WHERE n > $1)
        """,
        params
      )

    n
  end

  defp snapshot(entity, row) do
    json = Wx.Api.Json.encode(row)
    Map.new(@fields[entity], fn f -> {f, Map.get(json, String.to_atom(f))} end)
  end

  # The entity's latest entry and the data of the one before it (for coalescing), in one query.
  defp latest_two(entity_id) do
    case Repo.all(from e in Entry, where: e.entity_id == ^entity_id, order_by: [desc: e.id], limit: 2) do
      [latest, before | _] -> {latest, before.data}
      [latest] -> {latest, nil}
      [] -> {nil, nil}
    end
  end

  @window 120
  defp coalesce?(nil, _previous, _actor, _data), do: false

  # Only typing collapses: the same person changing the same one text field
  # again within a couple of minutes. Anything else (a restore, a star, a
  # completion) stays its own entry.
  @typed ~w(title plain_text text)
  defp coalesce?(%Entry{} = latest, previous, actor_id, data) do
    with true <- latest.actor_id == actor_id and not is_nil(actor_id),
         true <- latest.via == Process.get(:wx_via),
         true <- DateTime.diff(DateTime.utc_now(), latest.created_at) < @window,
         %{} <- previous,
         [field] <- changed_fields(previous, latest.data),
         true <- field in @typed,
         [^field] <- changed_fields(latest.data, data),
         true <- data[field] != previous[field] do
      true
    else
      _ -> false
    end
  end

  defp changed_fields(a, b), do: for({k, v} <- b, Map.get(a, k) != v, do: k)

  @doc "Removes history with the data it describes (a deleted account or list)."
  def forget_list(list_id), do: Repo.delete_all(from e in Entry, where: e.list_id == ^list_id)

  # ── Reading ──────────────────────────────────────────────────────────────

  @doc """
  A to-do's history (the to-do, its notes, comments and files), newest first: the newest `limit`.
  What was done while it was in a list `user` can't see is left out, unless they did it.
  """
  def for_task(%User{} = user, task_id, limit \\ 1000) do
    with {:ok, task} <- readable_task(user, task_id) do
      lists = Repo.all(from e in Entry, where: e.task_id == ^task.id and not is_nil(e.list_id), distinct: true, select: e.list_id)
      seen = for {_, list_id} <- Wx.Sync.Reads.readable_pairs([user.id], lists), do: list_id

      entries =
        Repo.all(from e in Entry, where: e.task_id == ^task.id and (e.list_id in ^seen or e.actor_id == ^user.id), order_by: [desc: e.id], limit: ^limit)
        |> Enum.reverse()

      {:ok, describe(entries, user)}
    end
  end

  @doc "A list's history (the list and everything in it), newest first."
  def for_list(%User{} = user, list_id, limit \\ 300) do
    if Wx.UUIDv7.valid?(list_id) and Wx.Sync.Reads.readable_list?(user, list_id) do
      entries =
        Repo.all(from e in Entry, where: e.list_id == ^list_id, order_by: [desc: e.id], limit: ^limit)
        |> Enum.reverse()

      {:ok, describe(entries, user)}
    else
      {:error, :not_found}
    end
  end

  defp readable_task(user, task_id) do
    with true <- is_binary(task_id) and Wx.UUIDv7.valid?(task_id) || {:error, :not_found},
         %Task{} = task <- Repo.get(Task, task_id) || {:error, :not_found},
         true <- Wx.Sync.Reads.readable_list?(user, task.list_id) || {:error, :not_found} do
      {:ok, task}
    end
  end

  def client_name do
    case Process.get(:wx_via) do
      "oauth:" <> client -> client
      _ -> nil
    end
  end

  defp via_label(nil), do: ""
  defp via_label("oauth:" <> client), do: " via " <> client
  defp via_label(other), do: " [#{other}]"

  # Compare each entry with its previous snapshot, even outside the requested window.
  defp describe(entries, user) do
    names = Wx.Web.users_by_id(user)

    {described, _} =
      Enum.map_reduce(entries, %{}, fn e, previous ->
        before = Map.get_lazy(previous, e.entity_id, fn -> previous_data(e) end)
        changes = diff(e.entity, before, e.data)

        item = %{
          id: e.id,
          entity: e.entity,
          entity_id: e.entity_id,
          task_id: e.task_id,
          list_id: e.list_id,
          at: e.created_at,
          actor_id: e.actor_id,
          actor: ((e.actor_id && get_in(names, [e.actor_id, Access.key(:name)])) || "Someone") <> via_label(e.via),
          via: e.via,
          action: action(before, e.data),
          changes: changes,
          text: text(e.entity, action(before, e.data), changes, e.data),
          # What it is by name (a to-do's or subtask's title, a file's name, a comment), and the
          # change without the to-do's or list's own name, for a line that already names it.
          title: name(e.entity, e.data),
          change: text(e.entity, action(before, e.data), changes, if(e.entity in ~w(task list), do: %{}, else: e.data))
        }

        {item, Map.put(previous, e.entity_id, e.data)}
      end)

    # Newest first by when, not by id: typing again updates an entry's time where it stands
    # (coalesce?/4), so it can be newer than entries made after it (two subtasks placed on a page).
    described
    |> Enum.reject(&(&1.changes == [] and &1.action == "updated"))
    |> Enum.reverse()
    |> Enum.sort_by(& &1.at, {:desc, DateTime})
    |> with_places(user)
  end

  # The to-do and list each entry is in, as they are now (titles, done, comments), so
  # `Wx.ActivityFeed.from_history/1` can draw history the way the activity draws events.
  # A to-do that has moved to a list `user` can't read keeps the title it had in the entry.
  defp with_places(entries, user) do
    task_ids = entries |> Enum.map(& &1.task_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    list_ids = entries |> Enum.map(& &1.list_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    found = Repo.all(from t in Task, where: t.id in ^task_ids, select: {t.id, t.list_id, {t.title, t.completed}})
    readable = Wx.Sync.Reads.readable_pairs([user.id], found |> Enum.map(&elem(&1, 1)) |> Enum.uniq())
    tasks = for {id, list_id, now} <- found, {user.id, list_id} in readable, into: %{}, do: {id, now}
    lists = Repo.all(from l in Wx.List, where: l.id in ^list_ids, select: {l.id, {l.title, l.is_inbox}}) |> Map.new()

    comments =
      Repo.all(from c in Wx.Comment, where: c.task_id in ^Map.keys(tasks) and is_nil(c.deleted_at), group_by: c.task_id, select: {c.task_id, count(c.id)})
      |> Map.new()

    Enum.map(entries, fn e ->
      {task_title, done} = Map.get(tasks, e.task_id, {if(e.entity == "task", do: e.title), false})

      list_title =
        case lists[e.list_id] do
          {_, true} -> "Inbox"
          {title, _} -> title
          nil -> nil
        end

      Map.merge(e, %{task_title: task_title, task_done: done, task_comments: Map.get(comments, e.task_id, 0), list_title: list_title})
    end)
  end

  defp name("task", data), do: data["title"]
  defp name("list", data), do: data["title"]
  defp name("subtask", data), do: data["title"]
  defp name("comment", data), do: data["text"]
  defp name("file", data), do: data["name"]
  defp name("link", %{"title" => t}) when is_binary(t) and t != "", do: t
  defp name("link", data), do: data["url"]
  defp name(_, _), do: nil

  # The snapshot before `e`. None: `e` is the creation, unless the thing has as many entries as
  # it keeps, when older ones were trimmed: `e` is then only what the next one is compared with.
  defp previous_data(%Entry{} = e) do
    Repo.one(from p in Entry, where: p.entity_id == ^e.entity_id and p.id < ^e.id, order_by: [desc: p.id], limit: 1, select: p.data) ||
      if Repo.aggregate(from(p in Entry, where: p.entity_id == ^e.entity_id), :count) >= max_entries(), do: e.data
  end

  defp action(nil, _), do: "created"
  defp action(%{"deleted_at" => nil}, %{"deleted_at" => d}) when not is_nil(d), do: "deleted"
  defp action(%{"deleted_at" => d}, %{"deleted_at" => nil}) when not is_nil(d), do: "restored"
  defp action(_, _), do: "updated"

  defp diff(_entity, nil, _data), do: []

  defp diff(_entity, before, data) do
    for({field, value} <- data, field != "deleted_at", Map.get(before, field) != value, do: %{field: field, from: Map.get(before, field), to: value})
    |> Enum.sort_by(&Enum.find_index(~w(title plain_text text completed starred due_date recurrence_type recurrence_interval recurrence_days recurrence_from assignee_id list_id), fn f -> f == &1.field end))
  end

  defp text(entity, "created", _changes, data), do: "created#{thing(entity, data)}"
  defp text(entity, "deleted", _changes, data), do: "deleted#{thing(entity, data)}"
  defp text(entity, "restored", _changes, data), do: "brought back#{thing(entity, data)}"

  defp text(entity, "updated", changes, data) do
    changes
    |> Enum.map(fn
      %{field: "title", from: f, to: t} -> "renamed #{noun(entity)} from “#{f}” to “#{t}”"
      %{field: "completed", to: true} -> "completed#{quoted(entity, data)}"
      %{field: "completed", to: false} -> "reopened#{quoted(entity, data)}"
      %{field: "starred", to: true} -> "starred#{quoted(entity, data)}"
      %{field: "starred", to: false} -> "unstarred#{quoted(entity, data)}"
      %{field: "due_date", to: nil} -> "removed the due date"
      %{field: "due_date", to: d} -> "set the due date to #{d}"
      %{field: "recurrence_type", to: nil} -> "stopped it repeating"
      %{field: "recurrence_type", to: t} -> "made it repeat every #{t}"
      %{field: "recurrence_interval"} -> nil
      %{field: "recurrence_days"} -> nil
      # (With the repeat itself gone, that's what's said.)
      %{field: "recurrence_from", to: "completed"} -> "made it repeat from the day it's completed"
      %{field: "recurrence_from"} -> if(data["recurrence_type"], do: "made it repeat from its due date")
      %{field: "assignee_id", to: nil} -> "unassigned it"
      %{field: "assignee_id"} -> "assigned it"
      %{field: "list_id"} -> "moved it to another list"
      %{field: "kind", to: "todo"} -> "turned it into a to-do"
      # Entries from before page items were called pages say "note".
      %{field: "kind", to: k} when k in ["page", "note"] -> "turned it into a page"
      %{field: "kind", to: k} -> "turned it into a #{k}"
      %{field: "url"} -> "changed the link"
      %{field: "mixed", to: true} -> "made it a mixed list"
      %{field: "mixed", to: false} -> "made it a to-do list"
      %{field: "plain_text"} -> if(entity == "page", do: "edited the page", else: "edited a note")
      %{field: "text"} -> "edited a comment"
      %{field: f} -> "changed #{f}"
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.join(", ")
  end

  # " the subtask “milk”" names its kind already; " a file “plan.pdf”", " the to-do “pack”".
  defp thing(entity, data) when entity in ~w(subtask link) do
    case quoted(entity, data) do
      "" -> " " <> noun(entity)
      q -> q
    end
  end

  defp thing(entity, data), do: " #{noun(entity)}#{quoted(entity, data)}"

  defp noun("task"), do: "the to-do"
  defp noun("list"), do: "the list"
  defp noun("note"), do: "a note"
  defp noun("comment"), do: "a comment"
  defp noun("file"), do: "a file"
  defp noun("subtask"), do: "a subtask"
  defp noun("link"), do: "a link"
  defp noun("page"), do: "the page"

  defp quoted("task", %{"title" => t}), do: " “#{t}”"
  defp quoted("list", %{"title" => t}), do: " “#{t}”"
  defp quoted("file", %{"name" => n}), do: " “#{n}”"
  defp quoted("subtask", %{"title" => t}), do: " the subtask “#{t}”"
  defp quoted("link", %{"title" => t}) when is_binary(t) and t != "", do: " the link “#{t}”"
  defp quoted("link", %{"url" => u}), do: " the link #{u}"
  defp quoted(_, _), do: ""

  # ── Restoring ────────────────────────────────────────────────────────────

  @doc "Puts a to-do, list, note or comment back the way it was in an entry."
  def restore(%User{} = user, entry_id) do
    with true <- is_binary(entry_id) and Wx.UUIDv7.valid?(entry_id) || {:error, :not_found},
         %Entry{} = e <- Repo.get(Entry, entry_id) || {:error, :not_found},
         true <- (e.list_id && Wx.Sync.Reads.readable_list?(user, e.list_id)) || {:error, :not_found} do
      apply_snapshot(user, e.entity, e.entity_id, e.data)
    end
  end

  @doc """
  Puts a list back the way it was at a moment: to-dos made since are deleted, deleted ones come
  back, ones that moved away since come back too, changes are undone. A to-do that wasn't in the
  list then and isn't now is another list's: it's left as it is. Only for someone who has joined the list.
  """
  def restore_list(%User{} = user, list_id, %DateTime{} = at) do
    if Wx.UUIDv7.valid?(list_id) and Wx.Sync.Reads.member_of_list?(user, list_id) do
      # The latest snapshot of each thing at or before the moment, and the things made after it.
      entities = Repo.all(from e in Entry, where: e.list_id == ^list_id, distinct: e.entity_id, select: {e.entity_id, e.entity})

      # To-dos made since go first: a full list has room for the ones coming back.
      results =
        for {id, entity} <- Enum.sort_by(entities, fn {id, _} -> made_before?(id, at) end), entity in ["task", "list", "note"] do
          then = Repo.one(from e in Entry, where: e.entity_id == ^id and e.created_at <= ^at, order_by: [desc: e.id], limit: 1)

          cond do
            entity != "list" and (is_nil(then) or then.list_id != list_id) and list_now(entity, id) != list_id -> :ok
            then -> apply_snapshot(user, entity, id, then.data)
            entity == "task" -> delete_task(user, id)
            true -> :ok
          end
        end

      if Enum.all?(results, &(&1 == :ok or match?({:ok, _}, &1))), do: :ok, else: {:error, :partial}
    else
      {:error, :not_found}
    end
  end

  defp list_now("task", id), do: Repo.one(from t in Task, where: t.id == ^id, select: t.list_id)
  defp list_now("note", id), do: Repo.one(from n in Wx.Note, where: n.id == ^id, select: n.list_id)

  defp made_before?(id, at), do: Repo.exists?(from e in Entry, where: e.entity_id == ^id and e.created_at <= ^at)

  defp delete_task(user, id) do
    case Repo.get(Task, id) do
      %Task{deleted_at: nil} = t -> result(Router.call("DELETE", "tasks/#{id}", %{"revision" => t.revision}, user))
      _ -> :ok
    end
  end

  defp apply_snapshot(user, "task", id, data) do
    case Repo.get(Task, id) do
      nil ->
        {:error, :not_found}

      task ->
        if task.deleted_at && is_nil(data["deleted_at"]), do: result(Router.call("POST", "tasks/#{id}/restore", %{}, user))
        task = Repo.get(Task, id)

        cond do
          data["deleted_at"] && is_nil(task.deleted_at) ->
            result(Router.call("DELETE", "tasks/#{id}", %{"revision" => task.revision}, user))

          true ->
            fields = Map.take(data, ~w(title starred due_date recurrence_type recurrence_interval recurrence_days recurrence_from completed assignee_id list_id))
            current = Wx.Api.Json.encode(task) |> Map.new(fn {k, v} -> {to_string(k), v} end)
            changed = for {k, v} <- fields, current[k] != v, into: %{}, do: {k, v}
            if changed == %{}, do: :ok, else: result(Router.call("PUT", "tasks/#{id}", Map.put(changed, "revision", task.revision), user))
        end
    end
  end

  defp apply_snapshot(user, "list", id, %{"title" => title}) when is_binary(title) do
    case Repo.get(Wx.List, id) do
      %Wx.List{title: current} = l when current != title ->
        result(Router.call("PUT", "lists/#{id}", %{"revision" => l.revision, "title" => title}, user))

      _ ->
        :ok
    end
  end

  defp apply_snapshot(user, "note", id, %{"plain_text" => text}) when is_binary(text) do
    case Repo.get(Wx.Note, id) do
      %Wx.Note{plain_text: current} when current != text ->
        case Wx.Notes.set_text(user, id, text) do
          {:ok, _} -> :ok
          error -> error
        end

      _ ->
        :ok
    end
  end

  defp apply_snapshot(user, "comment", id, %{"text" => text}) when is_binary(text) do
    case Repo.get(Wx.Comment, id) do
      %Wx.Comment{text: current} = c when current != text ->
        result(Router.call("PUT", "comments/#{id}", %{"revision" => c.revision, "text" => text}, user))

      _ ->
        :ok
    end
  end

  defp apply_snapshot(_user, _entity, _id, _data), do: {:error, {:invalid, "That can't be restored."}}

  defp result({:ok, _}), do: :ok
  defp result({:error, _status, body}), do: {:error, {:invalid, body[:message] || "That couldn't be restored."}}
end
