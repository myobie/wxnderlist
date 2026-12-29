defmodule Wx.Trash do
  @moduledoc """
  The Trash: what was deleted and can still be put back.

  `deleted_at` is the mark. Everything that hides deleted rows keeps hiding them,
  and only an app that asks (`trash: true`) is sent them, so an app that doesn't
  know the Trash sees them as deleted. `deleted_by_id` says who did it.

    * A to-do (page, link, file) is in the Trash of everyone who can read its list.
      It syncs under the list, with what's in it. Editors put it back (`Wx.Tasks.restore/2`).
    * A list or shared folder is in its owners' Trash, as one row (`lists/1`). It comes
      back whole, with the people who were in it when it was deleted: their memberships
      have the same `deleted_at`.
    * Deleting for good before the 30 days are over (`delete_task/2`, `delete_list/2`,
      `delete_folder/2`, `empty/1`) is only for an owner. It does what
      `Wx.DeletedAtSweeper` does.

  The apps show at most `limit/0` items of a list, the newest.
  """

  import Ecto.Query
  alias Wx.{Block, DeletedAtSweeper, FolderMembership, ListMembership, Lists, Repo, SharedFolder, Task, User}
  alias Wx.Sync.{Reads, Result, Tree}
  alias Wx.Sync.Tree.Access

  defmodule Gone do
    @moduledoc "Something deleted for good, as live updates say it: `%{type, id, gone: true}`."
    defstruct [:type, :id]
  end

  @doc "How many of a list's items the Trash holds (docs/limits.md)."
  def limit, do: Wx.Limits.get(:trash_per_list)

  @doc "How many days something stays, or nil when nothing is ever deleted for good (sweeping is off)."
  def days, do: if(DeletedAtSweeper.on?(), do: DeletedAtSweeper.days())

  @doc "The ids of a list's items in the Trash, as a query. Who may read the list is the caller's to check."
  def task_ids(list_id) do
    from(t in Task, where: t.list_id == ^list_id and not is_nil(t.deleted_at), order_by: [desc: t.deleted_at, desc: t.id], limit: ^limit(), select: t.id)
    |> kept()
  end

  @doc "Only what hasn't been there too long: the sweeper deletes the rest any night now."
  def kept(query) do
    case days() do
      nil -> query
      days -> where(query, [r], r.deleted_at > ^DateTime.add(DateTime.utc_now(), -days, :day))
    end
  end

  @doc "How many things in a deleted list or shared folder the Trash lists under it."
  def inside_limit, do: Wx.Limits.get(:trash_inside)

  # ── Lists and shared folders ─────────────────────────────────────────────

  @doc "The user's deleted lists and shared folders, newest first: only those they own, each with how much it held (`count`) and the first of it (`items`), to read."
  def lists(%User{} = user) do
    lists =
      for {l, n} <- Repo.all(from l in owned_lists(user), left_lateral_join: c in subquery(open_items()), on: true, select: {l, c.n}) do
        %{type: "list", id: l.id, title: l.title, count: n, deleted_at: l.deleted_at, deleted_by_id: l.deleted_by_id}
      end

    folders =
      for {f, n} <- Repo.all(from f in owned_folders(user), left_lateral_join: c in subquery(held_lists()), on: true, select: {f, c.n}) do
        %{type: "shared_folder", id: f.id, title: f.title, count: n, deleted_at: f.deleted_at, deleted_by_id: f.deleted_by_id}
      end

    items = Map.merge(first_tasks(Enum.map(lists, & &1.id)), first_lists(Enum.map(folders, & &1.id)))
    (lists ++ folders) |> Enum.map(&Map.put(&1, :items, items[&1.id] || [])) |> Enum.sort_by(& &1.deleted_at, {:desc, DateTime})
  end

  # The first to-dos of each list, as the list shows them: its order, the completed ones last.
  defp first_tasks([]), do: %{}

  defp first_tasks(ids) do
    first = from t in Task, where: t.list_id == parent_as(:thing).id and is_nil(t.deleted_at), order_by: [t.completed, t.position, t.id], limit: ^inside_limit()

    from(l in Wx.List, as: :thing, where: l.id in ^ids, inner_lateral_join: t in subquery(first), on: true, order_by: [l.id, t.completed, t.position, t.id], select: {l.id, %{id: t.id, title: t.title, kind: t.kind, done: t.completed}})
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # The lists of each shared folder that went with it.
  defp first_lists([]), do: %{}

  defp first_lists(ids) do
    first = from l in Wx.List, where: l.shared_folder_id == parent_as(:thing).id and l.deleted_at == parent_as(:thing).deleted_at, order_by: [l.position, l.id], limit: ^inside_limit()

    from(f in SharedFolder, as: :thing, where: f.id in ^ids, inner_lateral_join: l in subquery(first), on: true, order_by: [f.id, l.position, l.id], select: {f.id, %{id: l.id, title: l.title, kind: "list", done: false}})
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp open_items, do: from(t in Task, where: t.list_id == parent_as(:thing).id and is_nil(t.deleted_at), select: %{n: count()})
  defp held_lists, do: from(l in Wx.List, where: l.shared_folder_id == parent_as(:thing).id and l.deleted_at == parent_as(:thing).deleted_at, select: %{n: count()})

  # Theirs directly (the membership went with the list), or in a shared folder of theirs that's still there.
  defp owned_lists(%User{id: id}) do
    from(l in Wx.List,
      as: :thing,
      where: not is_nil(l.deleted_at) and not l.is_inbox,
      where:
        (is_nil(l.shared_folder_id) and
           exists(from m in ListMembership, where: m.list_id == parent_as(:thing).id and m.user_id == ^id and m.role == "owner" and m.status == "accepted" and not is_nil(m.deleted_at) and m.deleted_at == parent_as(:thing).deleted_at)) or
          exists(from m in FolderMembership, where: m.shared_folder_id == parent_as(:thing).shared_folder_id and m.user_id == ^id and m.role == "owner" and m.status == "accepted" and is_nil(m.deleted_at))
    )
    |> kept()
  end

  defp owned_folders(%User{id: id}) do
    from(f in SharedFolder,
      as: :thing,
      where: not is_nil(f.deleted_at),
      where: exists(from m in FolderMembership, where: m.shared_folder_id == parent_as(:thing).id and m.user_id == ^id and m.role == "owner" and m.status == "accepted" and not is_nil(m.deleted_at) and m.deleted_at == parent_as(:thing).deleted_at)
    )
    |> kept()
  end

  @doc "Puts a deleted list back, with the people who were in it."
  def restore_list(%User{} = user, id) do
    Result.transact(fn ->
      with {:ok, list} <- owned(user, Wx.List, id, owned_lists(user)),
           memberships = lock_returning(ListMembership, :list_id, list),
           access = Tree.lock_access([list]),
           :ok <- room_for(list, user) do
        ids = Enum.map(memberships, & &1.id)
        Repo.update_all(where(Wx.List, id: ^id), set: [deleted_at: nil, deleted_by_id: nil])
        Repo.update_all(from(m in ListMembership, where: m.id in ^ids), set: [deleted_at: nil])
        leave_deleted_folders(ids)
        rows = Repo.all(from m in ListMembership, where: m.id in ^ids, order_by: m.id)
        users = Tree.bump(%{lists: [id], shared_folders: List.wrap(list.shared_folder_id), memberships: rows ++ Access.seeing(access)})
        list = Repo.get!(Wx.List, id)
        %Result{value: list, changes: [list | rows], users: users}
      end
    end)
  end

  @doc "Puts a deleted shared folder back, with the people and the lists that were in it when it was deleted."
  def restore_folder(%User{} = user, id) do
    Result.transact(fn ->
      list_ids = if Wx.UUIDv7.valid?(id), do: Repo.all(from l in Wx.List, join: f in SharedFolder, on: f.id == l.shared_folder_id and f.deleted_at == l.deleted_at, where: f.id == ^id, select: l.id), else: []
      Tree.lock_lists(list_ids)

      with {:ok, folder} <- owned(user, SharedFolder, id, owned_folders(user)),
           memberships = lock_returning(FolderMembership, :shared_folder_id, folder),
           :ok <- Wx.Limits.folder(user) do
        ids = Enum.map(memberships, & &1.id)
        Repo.update_all(where(SharedFolder, id: ^id), set: [deleted_at: nil, deleted_by_id: nil])
        Repo.update_all(from(l in Wx.List, where: l.id in ^list_ids and l.deleted_at == ^folder.deleted_at), set: [deleted_at: nil, deleted_by_id: nil])
        Repo.update_all(from(m in FolderMembership, where: m.id in ^ids), set: [deleted_at: nil])
        rows = Repo.all(from m in FolderMembership, where: m.id in ^ids, order_by: m.id)
        users = Tree.bump(%{lists: list_ids, shared_folders: [id], memberships: rows})
        lists = Repo.all(from l in Wx.List, where: l.id in ^list_ids, order_by: l.id)
        folder = Repo.get!(SharedFolder, id)
        %Result{value: folder, changes: [folder | lists] ++ rows, users: users}
      end
    end)
  end

  # Locked, deleted, and this person's to put back or delete for good.
  defp owned(_user, schema, id, mine) do
    with true <- Wx.UUIDv7.valid?(id),
         %{deleted_at: %DateTime{}} = row <- Repo.one(from r in schema, where: r.id == ^id, lock: "FOR NO KEY UPDATE"),
         true <- Repo.exists?(from r in mine, where: r.id == ^id) do
      {:ok, row}
    else
      _ -> {:error, :not_found}
    end
  end

  # Whoever was in it when it was deleted, but for accounts deleted since and people who blocked the
  # owner since. A membership made meanwhile (nothing makes one for a deleted list) would win.
  defp lock_returning(schema, key, row) do
    gone = from u in User, where: not is_nil(u.deleted_at), select: u.id
    owners = from m in schema, where: field(m, ^key) == ^row.id and m.role == "owner" and m.deleted_at == ^row.deleted_at, select: m.user_id
    blocking = from b in Block, where: is_nil(b.deleted_at) and b.blocked_user_id in subquery(owners), select: b.user_id

    Repo.all(
      from m in schema,
        where: field(m, ^key) == ^row.id and m.deleted_at == ^row.deleted_at,
        where: m.user_id not in subquery(gone) and m.user_id not in subquery(blocking),
        order_by: m.id,
        lock: "FOR NO KEY UPDATE"
    )
  end

  # A private folder deleted meanwhile: the list comes back outside it.
  defp leave_deleted_folders(ids) do
    live = from f in Wx.PrivateFolder, where: is_nil(f.deleted_at), select: f.id
    Repo.update_all(from(m in ListMembership, where: m.id in ^ids and not is_nil(m.private_folder_id) and m.private_folder_id not in subquery(live)), set: [private_folder_id: nil])
  end

  defp room_for(%{shared_folder_id: nil}, user), do: Wx.Limits.list(user)
  defp room_for(%{shared_folder_id: folder_id}, _user), do: Wx.Limits.list_in_folder(folder_id)

  # ── Deleting for good ────────────────────────────────────────────────────

  @doc "Deletes an item in the Trash for good. Only an owner of its list (or its shared folder)."
  def delete_task(%User{} = user, id) do
    for_good(fn ->
      with true <- Wx.UUIDv7.valid?(id) || {:error, :not_found},
           %Task{deleted_at: %DateTime{}} = task <- Tree.lock_task(id) || {:error, :not_found},
           do: tasks_for_good(user, task.list_id, [id]),
           else: (%Task{} -> {:error, {:invalid, "It isn't in the Trash."}}; error -> error)
    end)
  end

  # The to-dos are locked already.
  defp tasks_for_good(user, list_id, ids) do
    with {:ok, list} <- Lists.locked_live_list(list_id),
         access = Tree.lock_access([list]),
         :ok <- Lists.authorize(Access.member(access, list_id, user.id), :delete) do
      keys = DeletedAtSweeper.delete_tasks(ids)
      users = Tree.bump_lists([list_id], access)
      {%Result{value: list, changes: Enum.map(ids, &%Gone{type: "task", id: &1}), users: users}, keys}
    end
  end

  @doc "Deletes a list in the Trash for good."
  def delete_list(%User{} = user, id) do
    for_good(fn ->
      task_ids = lock_tasks([id])

      with {:ok, list} <- owned(user, Wx.List, id, owned_lists(user)) do
        owners = owners(ListMembership, :list_id, id) ++ owners(FolderMembership, :shared_folder_id, list.shared_folder_id)
        keys = DeletedAtSweeper.delete_list(id, task_ids)
        {%Result{value: list, changes: [%Gone{type: "list", id: id}], users: Tree.bump(%{users: owners})}, keys}
      end
    end)
  end

  @doc "Deletes a shared folder in the Trash for good, with every list in it."
  def delete_folder(%User{} = user, id) do
    for_good(fn ->
      list_ids = if Wx.UUIDv7.valid?(id), do: Repo.all(from l in Wx.List, where: l.shared_folder_id == ^id, order_by: l.id, select: l.id), else: []
      task_ids = lock_tasks(list_ids)
      Tree.lock_lists(list_ids)

      with {:ok, folder} <- owned(user, SharedFolder, id, owned_folders(user)) do
        owners = owners(FolderMembership, :shared_folder_id, id)
        keys = DeletedAtSweeper.delete_folder(id, list_ids, task_ids)
        {%Result{value: folder, changes: [%Gone{type: "shared_folder", id: id}], users: Tree.bump(%{users: owners})}, keys}
      end
    end)
  end

  defp owners(_schema, _key, nil), do: []
  defp owners(schema, key, id), do: Repo.all(from m in schema, where: field(m, ^key) == ^id and m.role == "owner" and m.status == "accepted", distinct: true, select: m.user_id)

  defp lock_tasks(list_ids) do
    ids = Enum.filter(list_ids, &Wx.UUIDv7.valid?/1)
    Repo.all(from t in Task, where: t.list_id in ^ids, order_by: t.id, lock: "FOR UPDATE", select: t.id)
  end

  @doc """
  Empties the Trash of everything the user may delete for good: their deleted lists and
  folders, and what was deleted from lists they own. `{results, count}`; each result is
  a write of its own, so a long one never holds locks for long.
  """
  def empty(%User{} = user) do
    things = for %{type: type, id: id} <- lists(user), do: if(type == "list", do: delete_list(user, id), else: delete_folder(user, id))
    items = Enum.flat_map(owned_live_list_ids(user), &empty_list(user, &1, []))
    results = for {:ok, result} <- things ++ items, do: result
    {results, results |> Enum.map(&length(&1.changes)) |> Enum.sum()}
  end

  @batch 200
  defp empty_list(user, list_id, done) do
    result =
      for_good(fn ->
        case Repo.all(from t in Task, where: t.list_id == ^list_id and not is_nil(t.deleted_at), order_by: t.id, limit: @batch, lock: "FOR UPDATE", select: t.id) do
          [] -> {:error, :not_found}
          ids -> tasks_for_good(user, list_id, ids)
        end
      end)

    case result do
      {:ok, _} -> empty_list(user, list_id, [result | done])
      _ -> done
    end
  end

  defp owned_live_list_ids(%User{id: id}) do
    folders = from m in FolderMembership, where: m.user_id == ^id and m.role == "owner" and m.status == "accepted" and is_nil(m.deleted_at), select: m.shared_folder_id
    direct = from m in ListMembership, where: m.user_id == ^id and m.role == "owner" and m.status == "accepted" and is_nil(m.deleted_at), select: m.list_id
    Repo.all(from l in Wx.List, where: is_nil(l.deleted_at) and (l.id in subquery(direct) or l.shared_folder_id in subquery(folders)), order_by: l.id, select: l.id)
  end

  # Files' bytes go once the rows are gone for sure (Wx.Storage.Deletions).
  defp for_good(fun) do
    written =
      Result.transact(fn ->
        case fun.() do
          {%Result{} = result, keys} ->
            Wx.Storage.Deletions.later(keys)
            Process.put(:wx_trash_keys, keys)
            result

          error ->
            error
        end
      end)

    keys = Process.delete(:wx_trash_keys)
    if match?({:ok, _}, written) and keys not in [nil, []], do: Wx.Storage.Deletions.run(keys)
    written
  end

  @doc "Whether the user may read the list's Trash: whoever reads the list."
  def readable?(user, list_id), do: Reads.readable_list?(user, list_id)
end
