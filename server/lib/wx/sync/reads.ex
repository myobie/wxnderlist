defmodule Wx.Sync.Reads do
  @moduledoc """
  Read side of the sync walk. Every query returns only live rows the user may
  see, so a row missing from a listing means "deleted, or you lost access".

  A user reads a list's to-dos through a list membership, or, for a list in a
  shared folder, through a membership of that folder. Pending counts:
  an invitation downloads the list, and the apps keep it
  hidden until it's accepted, so accepting shows it at once. Writing still
  needs an accepted membership (`membership_in_list/2`, `Wx.Permissions`),
  and so do emails about the list (`member_pairs/2`).
  """

  import Ecto.Query
  alias Wx.{FolderMembership, ListMembership, PrivateFolder, Repo, Root, SharedFolder, Task, User}

  def root(%User{root_id: root_id}), do: Repo.get!(Root, root_id)

  def user(%User{id: id}), do: Repo.get!(User, id)

  @doc """
  A fingerprint of everything that belongs to the user alone (private folders, list
  preferences, settings, reminders, read markers, blocks): an md5 of each live row's id and
  revision. It changes exactly when what a client fetches of them would (a write bumps the
  revision, a create adds an id, a delete takes one away), and no write has to remember to
  move it. Every change in a shared list bumps the user's root, so without it each walk
  fetched all of them again (docs/load-testing.md).
  """
  def personal(%User{id: user_id}) do
    %{rows: [[digest]]} = Repo.query!(personal_sql("$1"), [Ecto.UUID.dump!(user_id)])
    digest
  end

  defp personal_sql(param) do
    rows =
      ~w(private_folders list_preferences settings reminders read_markers blocks)
      |> Enum.map_join(" UNION ALL ", fn t ->
        "SELECT '#{t}:' || id::text || ':' || revision::text FROM #{t} WHERE user_id = #{param} AND deleted_at IS NULL"
      end)

    # Lists and shared folders of theirs that went to the Trash (Wx.Trash.lists/1), or came back.
    trash =
      for {table, of, key} <- [{"list_memberships", "lists", "list_id"}, {"folder_memberships", "shared_folders", "shared_folder_id"}] do
        " UNION ALL SELECT 'trash:' || o.id::text || ':' || o.revision::text FROM #{table} m JOIN #{of} o ON o.id = m.#{key} AND o.deleted_at = m.deleted_at WHERE m.user_id = #{param} AND m.role = 'owner' AND m.deleted_at IS NOT NULL"
      end

    in_folders = " UNION ALL SELECT 'trash:' || l.id::text || ':' || l.revision::text FROM folder_memberships m JOIN lists l ON l.shared_folder_id = m.shared_folder_id AND l.deleted_at IS NOT NULL WHERE m.user_id = #{param} AND m.role = 'owner' AND m.deleted_at IS NULL"
    rows = Enum.join([rows, trash, in_folders])

    "SELECT md5(coalesce(string_agg(k, ',' ORDER BY k), '')) FROM (#{rows}) AS t(k)"
  end

  @doc """
  The root and `personal/1` in one query: GET /root is every walk's first
  request, and the only one when nothing changed, so a deploy (every app
  connecting again within seconds) is thousands of these at once.
  """
  def root_and_personal(%User{root_id: root_id, id: user_id}) do
    %{columns: columns, rows: [row]} =
      Repo.query!("SELECT r.*, (#{personal_sql("$2")}) AS wx_personal FROM roots r WHERE r.id = $1",
        [Ecto.UUID.dump!(root_id), Ecto.UUID.dump!(user_id)])

    {personal, values} = List.pop_at(row, -1)
    {Repo.load(Root, {List.delete_at(columns, -1), values}), personal}
  end

  @doc "The user's own live list memberships, pending and accepted."
  def memberships_for_user(%User{id: id}) do
    ListMembership |> where([m], m.user_id == ^id and is_nil(m.deleted_at)) |> order_by(:id) |> Repo.all()
  end

  @doc "The user's own live folder memberships, pending and accepted."
  def folder_memberships_for_user(%User{id: id}) do
    FolderMembership |> where([m], m.user_id == ^id and is_nil(m.deleted_at)) |> order_by(:id) |> Repo.all()
  end

  @doc """
  List memberships by id (a client fetching one it holds): the user's own, and
  those of lists they can read. Others, and deleted ones, aren't returned.
  """
  def memberships_by_ids(%User{id: user_id}, ids) do
    ListMembership
    |> where([m], m.id in ^ids and is_nil(m.deleted_at))
    |> order_by(:id)
    |> where([m], m.user_id == ^user_id or m.list_id in subquery(readable_list_ids(user_id)))
    |> Repo.all()
  end

  @doc "Folder memberships by id: the user's own, and those of folders they're in."
  def folder_memberships_by_ids(%User{id: user_id}, ids) do
    FolderMembership
    |> where([m], m.id in ^ids and is_nil(m.deleted_at))
    |> order_by(:id)
    |> where([m], m.user_id == ^user_id or m.shared_folder_id in subquery(my_folder_ids(user_id)))
    |> Repo.all()
  end

  def private_folders(%User{id: id}) do
    PrivateFolder |> where([f], f.user_id == ^id and is_nil(f.deleted_at)) |> order_by(:id) |> Repo.all()
  end

  @doc """
  The user's accepted, live membership that gives them a live list: the list's
  own, or its shared folder's. Nil when they can't open it. Doesn't lock (for
  checks outside a write, like the live note and page channels).
  """
  def membership_in_list(%User{id: user_id}, list_id) do
    case Repo.one(from l in Wx.List, where: l.id == ^list_id and is_nil(l.deleted_at)) do
      nil ->
        nil

      %{shared_folder_id: nil} ->
        ListMembership
        |> where([m], m.list_id == ^list_id and m.user_id == ^user_id and m.status == "accepted" and is_nil(m.deleted_at))
        |> Repo.one()

      %{shared_folder_id: folder_id} ->
        FolderMembership
        |> join(:inner, [m], f in Wx.SharedFolder, on: f.id == m.shared_folder_id and is_nil(f.deleted_at))
        |> where([m], m.shared_folder_id == ^folder_id and m.user_id == ^user_id and m.status == "accepted" and is_nil(m.deleted_at))
        |> Repo.one()
    end
  end

  @doc "Every live membership of a list the user can read (none for lists in shared folders)."
  def memberships_for_list(%User{id: user_id}, list_id) do
    ListMembership
    |> where([m], m.list_id == ^list_id and is_nil(m.deleted_at))
    |> where([m], m.list_id in subquery(readable_list_ids(user_id)))
    |> order_by(:id)
    |> Repo.all()
  end

  @doc "Every live membership of a shared folder the user is in (accepted or invited)."
  def memberships_for_folder(%User{id: user_id}, folder_id) do
    FolderMembership
    |> where([m], m.shared_folder_id == ^folder_id and is_nil(m.deleted_at))
    |> where([m], m.shared_folder_id in subquery(my_folder_ids(user_id)))
    |> order_by(:id)
    |> Repo.all()
  end

  @doc "Shared folders by id. Pending invitees can see the folder itself."
  def shared_folders_by_ids(%User{id: user_id}, ids) do
    SharedFolder
    |> join(:inner, [f], m in FolderMembership,
      on: m.shared_folder_id == f.id and m.user_id == ^user_id and is_nil(m.deleted_at)
    )
    |> where([f], f.id in ^ids and is_nil(f.deleted_at))
    |> order_by(:id)
    |> Repo.all()
  end

  @doc "The live lists in a shared folder the user is in (accepted or invited)."
  def lists_in_folder(%User{id: user_id}, folder_id) do
    if in_folder?(user_id, folder_id) do
      Wx.List |> where([l], l.shared_folder_id == ^folder_id and is_nil(l.deleted_at)) |> order_by(:id) |> Repo.all()
    else
      []
    end
  end

  @doc "`lists_in_folder/2` for several folders, in one query."
  def lists_in_folders(%User{id: user_id}, folder_ids) do
    mine = from m in FolderMembership, where: m.user_id == ^user_id and is_nil(m.deleted_at), select: m.shared_folder_id

    Wx.List
    |> where([l], l.shared_folder_id in ^folder_ids and l.shared_folder_id in subquery(mine) and is_nil(l.deleted_at))
    |> order_by([l], [l.shared_folder_id, l.id])
    |> Repo.all()
  end

  @doc """
  Lists by id: those with a membership of the user's and those in folders
  they're in (accepted or invited).
  """
  def lists_by_ids(%User{id: user_id}, ids) do
    direct =
      from m in ListMembership,
        where: m.user_id == ^user_id and is_nil(m.deleted_at),
        select: m.list_id

    folders =
      from m in FolderMembership,
        where: m.user_id == ^user_id and is_nil(m.deleted_at),
        select: m.shared_folder_id

    Wx.List
    |> where([l], l.id in ^ids and is_nil(l.deleted_at))
    |> where([l], l.id in subquery(direct) or l.shared_folder_id in subquery(folders))
    |> order_by(:id)
    |> Repo.all()
  end

  def task_revisions(%User{} = user, list_id) do
    user |> tasks_query() |> where([t], t.list_id == ^list_id) |> select([t], %{id: t.id, revision: t.revision}) |> Repo.all()
  end

  def tasks_for_list(%User{} = user, list_id) do
    user |> tasks_query() |> where([t], t.list_id == ^list_id) |> Repo.all()
  end

  def tasks_by_ids(%User{} = user, ids, opts \\ []) do
    user |> tasks_query(opts[:trash] == true) |> where([t], t.id in ^ids) |> Repo.all()
  end

  @doc """
  Public profiles of the user and anyone sharing a list or folder with them (an invitation
  shows who's in it). Someone who hasn't accepted yet has the email that was invited, not
  their main one (`Wx.UserEmails.as_seen_by/2`).
  """
  def users_by_ids(%User{id: user_id}, ids) do
    my_lists = from m in ListMembership, where: m.user_id == ^user_id and is_nil(m.deleted_at), select: m.list_id
    my_folders = from m in FolderMembership, where: m.user_id == ^user_id and is_nil(m.deleted_at), select: m.shared_folder_id
    list_co = from m in ListMembership, where: m.list_id in subquery(my_lists) and is_nil(m.deleted_at), select: m.user_id
    folder_co = from m in FolderMembership, where: m.shared_folder_id in subquery(my_folders) and is_nil(m.deleted_at), select: m.user_id

    # Accepted somewhere we share: nothing to hide, so most reads stay this one query.
    list_in = where(list_co, [m], m.status == "accepted")
    folder_in = where(folder_co, [m], m.status == "accepted")

    rows =
      User
      |> where([u], u.id in ^ids)
      |> where([u], u.id == ^user_id or u.id in subquery(list_co) or u.id in subquery(folder_co))
      |> order_by(:id)
      |> select([u], {u, u.id == ^user_id or u.id in subquery(list_in) or u.id in subquery(folder_in)})
      |> Repo.all()

    invited = for({u, false} <- rows, do: u) |> Wx.UserEmails.as_seen_by(user_id) |> Map.new(&{&1.id, &1})
    Enum.map(rows, fn {u, _} -> Map.get(invited, u.id, u) end)
  end

  @doc "The ids of lists (from `list_ids`) each user can read, accepted or invited: `{user_id, list_id}` pairs."
  def readable_pairs(user_ids, list_ids), do: pairs(user_ids, list_ids, ["accepted", "pending"])

  @doc "Like `readable_pairs/2`, accepted members only: for emails and keys, never invitations."
  def member_pairs(user_ids, list_ids), do: pairs(user_ids, list_ids, ["accepted"])

  @doc "True when the user has accepted the list (or its shared folder)."
  def member_of_list?(%User{id: user_id}, list_id) do
    MapSet.member?(member_pairs([user_id], [list_id]), {user_id, list_id})
  end

  defp pairs(user_ids, list_ids, statuses) do
    direct =
      from m in ListMembership,
        where: m.user_id in ^user_ids and m.list_id in ^list_ids and m.status in ^statuses and is_nil(m.deleted_at),
        select: {m.user_id, m.list_id}

    # Through a folder: only a live list in a live folder (deleting a list in a
    # shared folder leaves the folder's memberships alone).
    via_folder =
      from m in FolderMembership,
        join: l in Wx.List,
        on: l.shared_folder_id == m.shared_folder_id and is_nil(l.deleted_at),
        join: f in Wx.SharedFolder,
        on: f.id == m.shared_folder_id and is_nil(f.deleted_at),
        where: m.user_id in ^user_ids and l.id in ^list_ids and m.status in ^statuses and is_nil(m.deleted_at),
        select: {m.user_id, l.id}

    # One round trip: both ways in, in one query.
    MapSet.new(Repo.all(union_all(direct, ^via_folder)))
  end

  @doc """
  The ids of every list the user can read (accepted or invited), as a query to put inside
  another (`list_id in subquery(...)`), so a read checks access in the same query as it
  fetches: the same rule as `readable_pairs/2`, one round trip instead of three.
  """
  def readable_list_ids(user_id) do
    direct =
      from m in ListMembership,
        where: m.user_id == ^user_id and m.status in ["accepted", "pending"] and is_nil(m.deleted_at),
        select: m.list_id

    via_folder =
      from m in FolderMembership,
        join: l in Wx.List,
        on: l.shared_folder_id == m.shared_folder_id and is_nil(l.deleted_at),
        join: f in Wx.SharedFolder,
        on: f.id == m.shared_folder_id and is_nil(f.deleted_at),
        where: m.user_id == ^user_id and m.status in ["accepted", "pending"] and is_nil(m.deleted_at),
        select: l.id

    union_all(direct, ^via_folder)
  end

  @doc "True when the user can read the list's to-dos (accepted or invited)."
  def readable_list?(%User{id: user_id}, list_id) do
    MapSet.member?(readable_pairs([user_id], [list_id]), {user_id, list_id})
  end

  defp tasks_query(%User{id: user_id}, trash? \\ false) do
    direct =
      from m in ListMembership,
        where: m.user_id == ^user_id and is_nil(m.deleted_at),
        select: m.list_id

    folders =
      from m in FolderMembership,
        where: m.user_id == ^user_id and is_nil(m.deleted_at),
        select: m.shared_folder_id

    from t in Task,
      join: l in Wx.List,
      on: l.id == t.list_id and is_nil(l.deleted_at),
      where: is_nil(t.deleted_at) or ^trash?,
      where: l.id in subquery(direct) or l.shared_folder_id in subquery(folders),
      order_by: t.id
  end

  # The folders the user is in (accepted or invited), for a subquery.
  defp my_folder_ids(user_id) do
    from m in FolderMembership, where: m.user_id == ^user_id and is_nil(m.deleted_at), select: m.shared_folder_id
  end

  defp in_folder?(user_id, folder_id) do
    FolderMembership
    |> where([m], m.shared_folder_id == ^folder_id and m.user_id == ^user_id and is_nil(m.deleted_at))
    |> Repo.exists?()
  end
end
