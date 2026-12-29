defmodule Wx.DeletedAtSweeper do
  @moduledoc """
  deleted_at sweeping (docs/deleted-at-sweeping.md): permanently deletes rows whose `deleted_at` is old enough: 30 days after you delete it,
  or 7 days after everyone who had it deleted their accounts. Until then a to-do
  can be brought back.

  Once a day. Each to-do, list, folder or account is its own transaction, locked
  and checked again first, so something restored meanwhile is left alone. Only ids
  are kept (`swept_ids`, for a year). `SWEEP_DELETED_AT=on` turns it on; otherwise
  it only counts, and logs the counts. `Wx.DeletedAtSweeper.counts/0` says the same.
  """

  use Oban.Worker, queue: :default, max_attempts: 3
  require Logger
  import Ecto.Query
  alias Wx.{Attachment, FolderMembership, ListMembership, PrivateFolder, Repo, SharedFolder, Task, User}

  @days 30
  @account_days 7
  @batch 2_000
  @children [subtask: Wx.Subtask, note: Wx.Note, comment: Wx.Comment, file: Attachment, link: Wx.Link, page: Wx.Page]
  # What can be deleted on its own: a to-do's children, and a list's chat messages.
  @items @children ++ [message: Wx.Message]

  defmodule Swept do
    @moduledoc false
    use Ecto.Schema
    @primary_key {:id, :binary_id, autogenerate: false}
    schema "swept_ids" do
      field :swept_at, :utc_datetime_usec
    end
  end

  def on?, do: Application.get_env(:wxnderlist, :sweep_deleted_at, false)

  @doc "How long something deleted is kept."
  def days, do: @days

  @doc "Whether an id belonged to something swept (it can't be made again)."
  def swept?(id), do: Repo.exists?(from e in Swept, where: e.id == ^id)

  @impl true
  def perform(_job) do
    # Expired connections and unused clients go whether or not sweeping is on: nobody can bring those back.
    Wx.MCP.OAuth.prune_expired()
    Wx.AgentSignIn.prune()
    # Bytes whose row is already gone, that storage didn't delete then.
    Wx.Storage.Deletions.run()
    # History beyond what each thing keeps (docs/limits.md).
    Wx.History.trim()
    # Not inside the log line: that doesn't run when the log is quiet.
    {what, numbers} = if on?(), do: {"deleted_at sweeping swept", run()}, else: {"deleted_at sweeping is off; it would sweep", counts()}
    Logger.info("#{what}: #{inspect(numbers)}")

    :ok
  end

  @doc "How many things are old enough to sweep now."
  def counts do
    %{lists: length(lists()), tasks: length(tasks()), items: Enum.sum(for {_, s} <- @items, do: length(children(s))),
      folders: length(folders()) + length(private_folders()), accounts: length(accounts()), blocks: length(blocks())}
  end

  def run do
    lists = Enum.count(lists(), &sweep_list/1)
    tasks = Enum.count(tasks(), &sweep_task/1)
    items = Enum.sum(for {_, schema} <- @items, do: Enum.count(children(schema), &sweep_child(schema, &1)))
    folders = Enum.count(folders(), &sweep_folder/1) + Enum.count(private_folders(), &sweep_private_folder/1)
    accounts = Enum.count(accounts(), &sweep_account/1)
    blocks = sweep_blocks()
    tidy()
    %{lists: lists, tasks: tasks, items: items, folders: folders, accounts: accounts, blocks: blocks}
  end

  # ── What's old enough ────────────────────────────────────────────────────

  defp ago(days), do: DateTime.add(DateTime.utc_now(), -days * 86_400)

  # A deleted list: 30 days; or 7, once everyone ever in it has deleted their account.
  defp lists do
    Repo.all(from l in gone_lists(), order_by: l.id, limit: @batch, select: l.id)
  end

  defp gone_lists do
    old = ago(@days)
    left = ago(@account_days)

    from l in Wx.List,
      as: :list,
      where: not is_nil(l.deleted_at),
      where:
        l.deleted_at < ^old or
          (l.deleted_at < ^left and
             not exists(
               from m in ListMembership,
                 join: u in User,
                 on: u.id == m.user_id,
                 where: m.list_id == parent_as(:list).id and (is_nil(u.deleted_at) or u.deleted_at >= ^left)
             ) and
             not exists(
               from m in FolderMembership,
                 join: u in User,
                 on: u.id == m.user_id,
                 where: m.shared_folder_id == parent_as(:list).shared_folder_id and (is_nil(u.deleted_at) or u.deleted_at >= ^left)
             ) and
             not exists(from u in User, where: u.id == parent_as(:list).created_by_id and (is_nil(u.deleted_at) or u.deleted_at >= ^left)))
  end

  defp tasks do
    Repo.all(from t in Task, where: t.deleted_at < ^ago(@days), order_by: t.id, limit: @batch, select: t.id)
  end

  # Deleted on their own (the to-do, or a message's list, is still there).
  defp children(schema) do
    Repo.all(from r in schema, where: r.deleted_at < ^ago(@days), order_by: r.id, limit: @batch, select: r.id)
  end

  defp folders do
    Repo.all(
      from f in SharedFolder,
        as: :folder,
        where: f.deleted_at < ^ago(@days) and not exists(from l in Wx.List, where: l.shared_folder_id == parent_as(:folder).id),
        limit: @batch,
        select: f.id
    )
  end

  defp private_folders do
    Repo.all(from f in PrivateFolder, where: f.deleted_at < ^ago(@days), limit: @batch, select: f.id)
  end

  # Unblocked (or the blocked account left) 30 days ago: only two ids, nothing to restore.
  defp blocks do
    Repo.all(from b in Wx.Block, where: b.deleted_at < ^ago(@days), order_by: b.id, limit: @batch, select: b.id)
  end

  defp accounts do
    Repo.all(
      from u in User,
        as: :user,
        where: u.deleted_at < ^ago(@account_days),
        where:
          exists(from s in Wx.Setting, where: s.user_id == parent_as(:user).id) or exists(from f in PrivateFolder, where: f.user_id == parent_as(:user).id) or
            exists(from m in Wx.ReadMarker, where: m.user_id == parent_as(:user).id) or exists(from r in Wx.Reminder, where: r.user_id == parent_as(:user).id) or
            exists(from p in Wx.ListPreference, where: p.user_id == parent_as(:user).id) or exists(from m in Wx.McpUrls.McpUrl, where: m.user_id == parent_as(:user).id),
        limit: @batch,
        select: u.id
    )
  end

  # ── Sweeping ──────────────────────────────────────────────────────────────

  # True when it was swept. Bytes go once the rows are gone for sure; their keys are kept
  # with the rows' deletion until storage has deleted them (Wx.Storage.Deletions).
  defp transact(fun) do
    case Repo.transaction(fn -> with({:swept, keys} = swept <- fun.(), do: (Wx.Storage.Deletions.later(keys); swept)) end) do
      {:ok, {:swept, keys}} ->
        Wx.Storage.Deletions.run(keys)
        true

      {:ok, :left} ->
        false
    end
  end

  # Locks to-dos before lists, like every write (Wx.Sync.Tree).
  defp sweep_list(id) do
    transact(fn ->
      task_ids = Repo.all(from t in Task, where: t.list_id == ^id, order_by: t.id, lock: "FOR UPDATE", select: t.id)

      if Repo.one(from l in gone_lists(), where: l.id == ^id, lock: "FOR UPDATE", select: l.id) do
        {:swept, delete_list(id, task_ids)}
      else
        :left
      end
    end)
  end

  @doc "Deletes a list and everything in it for good; its to-dos (`task_ids`) are locked. The files' keys. Inside a transaction."
  def delete_list(id, task_ids) do
    keys = delete_tasks(task_ids)
    remember(Repo.all(from m in Wx.Message, where: m.list_id == ^id, select: m.id))
    # A to-do's child always has its to-do's list, so nothing in this list is left.
    for schema <- [Wx.Message, ListMembership, Wx.ListPreference, Wx.InviteLink, Wx.History.Entry], do: Repo.delete_all(from r in schema, where: r.list_id == ^id)
    remember([id])
    Repo.delete_all(from l in Wx.List, where: l.id == ^id)
    keys
  end

  @doc "Deletes a shared folder and the lists in it for good. The files' keys. Inside a transaction."
  def delete_folder(id, list_ids, task_ids) do
    keys = delete_tasks(task_ids)
    more = Enum.flat_map(list_ids, &delete_list(&1, []))
    Repo.delete_all(from m in FolderMembership, where: m.shared_folder_id == ^id)
    Repo.delete_all(from l in Wx.InviteLink, where: l.shared_folder_id == ^id)
    remember([id])
    Repo.delete_all(from f in SharedFolder, where: f.id == ^id)
    keys ++ more
  end

  defp sweep_task(id) do
    transact(fn ->
      if Repo.one(from t in Task, where: t.id == ^id and t.deleted_at < ^ago(@days), lock: "FOR UPDATE", select: t.id),
        do: {:swept, delete_tasks([id])},
        else: :left
    end)
  end

  @doc "Deletes to-dos and everything in them for good; the caller has them locked. The files' keys. Inside a transaction."
  def delete_tasks([]), do: []

  def delete_tasks(ids) do
    keys = Repo.all(from f in Attachment, where: f.task_id in ^ids, select: f.storage_key)

    for {_, schema} <- @children do
      remember(Repo.all(from r in schema, where: r.task_id in ^ids, select: r.id))
      Repo.delete_all(from r in schema, where: r.task_id in ^ids)
    end

    Repo.delete_all(from l in Wx.ItemLink, where: l.task_id in ^ids or l.other_task_id in ^ids)
    for schema <- [Wx.Reminder, Wx.ReadMarker, Wx.AgentWork.Claim, Wx.History.Entry], do: Repo.delete_all(from r in schema, where: r.task_id in ^ids)
    remember(ids)
    Repo.delete_all(from t in Task, where: t.id in ^ids)
    keys
  end

  defp sweep_child(schema, id) do
    transact(fn ->
      case Repo.one(from r in schema, where: r.id == ^id and r.deleted_at < ^ago(@days), lock: "FOR UPDATE") do
        nil ->
          :left

        row ->
          Repo.delete_all(from e in Wx.History.Entry, where: e.entity_id == ^id)
          remember([id])
          Repo.delete_all(from r in schema, where: r.id == ^id)
          {:swept, List.wrap(Map.get(row, :storage_key))}
      end
    end)
  end

  defp sweep_folder(id) do
    transact(fn ->
      if Repo.one(from f in SharedFolder, where: f.id == ^id and f.deleted_at < ^ago(@days), lock: "FOR UPDATE", select: f.id) do
        {:swept, delete_folder(id, [], [])}
      else
        :left
      end
    end)
  end

  defp sweep_private_folder(id) do
    transact(fn ->
      if Repo.one(from f in PrivateFolder, where: f.id == ^id and f.deleted_at < ^ago(@days), lock: "FOR UPDATE", select: f.id) do
        Repo.update_all(from(m in ListMembership, where: m.private_folder_id == ^id), set: [private_folder_id: nil])
        remember([id])
        Repo.delete_all(from f in PrivateFolder, where: f.id == ^id)
        {:swept, []}
      else
        :left
      end
    end)
  end

  # What only they had. The row stays, with their name, for what they wrote in lists others still use.
  defp sweep_account(id) do
    transact(fn ->
      if Repo.one(from u in User, where: u.id == ^id and u.deleted_at < ^ago(@account_days), lock: "FOR UPDATE", select: u.id) do
        Repo.update_all(from(m in ListMembership, where: m.user_id == ^id), set: [private_folder_id: nil])
        for schema <- [Wx.Setting, Wx.ReadMarker, Wx.Reminder, Wx.ListPreference, PrivateFolder, Wx.McpUrls.McpUrl, Wx.ApiToken, Wx.Security.Event, Wx.UserEmail, Wx.Block], do: Repo.delete_all(from r in schema, where: r.user_id == ^id)
        Repo.delete_all(from b in Wx.Block, where: b.blocked_user_id == ^id)
        {:swept, []}
      else
        :left
      end
    end)
  end

  # One statement for the batch: a block is a leaf nobody else holds, and an unblocked one is never written again.
  defp sweep_blocks do
    ids = blocks()
    remember(ids)
    {n, _} = Repo.delete_all(from b in Wx.Block, where: b.id in ^ids and b.deleted_at < ^ago(@days))
    n
  end

  # Used-up sign-in codes hold an email address; swept ids are only needed for so long.
  defp tidy do
    Repo.delete_all(from r in Wx.SignIn.Request, where: r.expires_at < ^ago(1))
    Repo.delete_all(from r in Wx.AccountDeletion.Request, where: r.expires_at < ^ago(1))
    # Emailed invitations hold an address and stop working after 30 days (Wx.InviteLinks.or_email/4).
    Repo.delete_all(from l in Wx.InviteLink, where: not is_nil(l.email) and l.created_at < ^ago(@days))
    Repo.delete_all(from e in Swept, where: e.swept_at < ^ago(365))
  end

  defp remember(ids) do
    now = DateTime.utc_now()
    for chunk <- Enum.chunk_every(ids, 5_000), do: Repo.insert_all(Swept, Enum.map(chunk, &%{id: &1, swept_at: now}), on_conflict: :nothing)
  end
end
