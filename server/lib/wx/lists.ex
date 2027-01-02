defmodule Wx.Lists do
  @moduledoc "Writes for lists. Reads live in `Wx.Sync.Reads`; moving lists between folders lives in `Wx.Folders`."

  import Ecto.Query
  alias Wx.{FolderMembership, FractionalIndex, ListMembership, Permissions, Repo, User}
  alias Wx.Sync.{Params, Result, Tree}
  alias Wx.Sync.Tree.Access

  @doc """
  Creates a list. Outside a shared folder the creator gets an owner
  membership; inside one (`shared_folder_id`), access comes from the folder
  and the creator needs to be an editor there.

  An agent's list is never its own: it belongs to the person the agent works
  for (`for:`, else the agent's owner), who gets the owner membership, in their
  sidebar (someone other than the agent's owner gets it as an invitation to
  accept); the agent is an editor. Otherwise it would make lists no person can
  see.
  """
  def create(%User{} = user, params, opts \\ []) do
    with {:ok, id} <- Params.id(params),
         {:ok, membership_id} <- Params.id(params, "membership_id") do
      Result.transact(fn ->
        case Repo.get(Wx.List, id) do
          nil ->
            case {Wx.DeletedAtSweeper.swept?(id), Map.get(params, "shared_folder_id")} do
              {true, _} -> {:error, :not_found}
              {_, nil} -> insert(user, id, membership_id, params, person_for(user, opts))
              {_, folder_id} -> insert_in_folder(user, id, folder_id, params)
            end

          %Wx.List{created_by_id: creator} = list when creator == user.id ->
            retried_create(user, list)

          _ ->
            {:error, :id_taken}
        end
      end)
    end
  end

  defp person_for(%User{kind: "agent"} = agent, opts) do
    case Keyword.get(opts, :for) do
      %User{kind: "person"} = person -> person
      nil -> Wx.Agents.person(agent)
    end
  end

  defp person_for(_user, _opts), do: nil

  defp insert(user, id, membership_id, params, nil) do
    attrs = Map.put_new(params, "position", "a0")

    with :ok <- Params.free(ListMembership, membership_id),
         :ok <- Wx.Limits.list(user),
         {:ok, list} <- %Wx.List{id: id, created_by_id: user.id} |> Wx.List.changeset(attrs) |> insert_row(),
         {:ok, sidebar_position} <- sidebar_position(user, params),
         {:ok, membership} <-
           %ListMembership{id: membership_id, user_id: user.id, list_id: list.id, created_by_id: user.id}
           |> ListMembership.changeset(%{
             "role" => "owner",
             "status" => "accepted",
             "sidebar_position" => sidebar_position,
             "private_folder_id" => private_folder_id(user, params)
           })
           |> insert_row() do
      users = Tree.bump(%{users: [user.id]})
      %Result{value: list, changes: [list, membership], users: users}
    end
  end

  # Only the agent's own person gets it straight in their sidebar. Anyone else it shares a
  # list with is invited to own it (pending, like any invitation: they accept or decline,
  # and accepting checks their list limit), so no agent fills someone's sidebar unasked.
  defp insert(agent, id, membership_id, params, person) do
    attrs = Map.put_new(params, "position", "a0")
    own? = person.id == agent.owner_id

    with :ok <- Params.free(ListMembership, membership_id),
         :ok <- Wx.Limits.list(person),
         :ok <- if(own?, do: :ok, else: Wx.Limits.invitation(person)),
         {:ok, list} <- %Wx.List{id: id, created_by_id: agent.id} |> Wx.List.changeset(attrs) |> insert_row(),
         {:ok, theirs} <- sidebar_position(person, %{}),
         {:ok, owner} <-
           %ListMembership{id: Wx.UUIDv7.generate(), user_id: person.id, list_id: list.id, created_by_id: agent.id, invited_by_id: agent.id}
           |> ListMembership.changeset(%{"role" => "owner", "status" => if(own?, do: "accepted", else: "pending"), "sidebar_position" => theirs})
           |> insert_row(),
         {:ok, mine} <- sidebar_position(agent, params),
         {:ok, helper} <-
           %ListMembership{id: membership_id, user_id: agent.id, list_id: list.id, created_by_id: agent.id, invited_by_id: agent.id}
           |> ListMembership.changeset(%{
             "role" => "editor",
             "status" => "accepted",
             "sidebar_position" => mine,
             "private_folder_id" => private_folder_id(agent, params)
           })
           |> insert_row() do
      users = Tree.bump(%{users: Enum.sort([agent.id, person.id])})
      %Result{value: list, changes: [list, owner, helper], users: users}
    end
  end

  defp insert_in_folder(user, id, folder_id, params) do
    with true <- Wx.UUIDv7.valid?(folder_id) || {:error, {:invalid, "shared_folder_id is not a UUID"}},
         [%Wx.SharedFolder{deleted_at: nil}] <- Tree.lock_shared_folders([folder_id]) || {:error, :not_found},
         access = Tree.lock_access([], folder_ids: [folder_id]),
         me = Permissions.membership_for(access.folder_memberships, user.id),
         :ok <- authorize(me, :write_tasks),
         :ok <- Wx.Limits.list_in_folder(folder_id),
         {:ok, position} <- next_position_in_folder(folder_id, params),
         {:ok, list} <-
           %Wx.List{id: id, created_by_id: user.id, shared_folder_id: folder_id}
           |> Wx.List.changeset(Map.put(params, "position", position))
           |> insert_row() do
      users = Tree.bump(%{shared_folders: [folder_id], memberships: Access.seeing(access)})
      %Result{value: list, changes: [list], users: users}
    else
      [] -> {:error, :not_found}
      [_deleted] -> {:error, :not_found}
      other -> other
    end
  end

  # A create retried after a dropped response: return what's there, change nothing.
  defp retried_create(user, list) do
    membership =
      ListMembership
      |> where([m], m.list_id == ^list.id and m.user_id == ^user.id and is_nil(m.deleted_at))
      |> Repo.one()

    # Only while you can still open it (not after you left it or it was deleted).
    if Wx.Sync.Reads.readable_list?(user, list.id) and is_nil(list.deleted_at) do
      %Result{value: list, changes: Enum.reject([list, membership], &is_nil/1), users: []}
    else
      {:error, :not_found}
    end
  end

  @doc "Renames or repositions a list."
  def update(%User{} = user, id, params) do
    id |> do_update(user, params) |> tell_invitees(id)
  end

  defp do_update(id, %User{} = user, params) do
    with {:ok, base} <- Params.revision(params) do
      Result.transact(fn ->
        with {:ok, list} <- locked_live_list(id),
             access = Tree.lock_access([list]),
             :ok <- authorize(Access.member(access, id, user.id), :rename),
             :ok <- Params.check_revision(list, base),
             :ok <- if(list.is_inbox and Map.get(params, "title", list.title) != list.title, do: {:error, :forbidden}, else: :ok),
             {:ok, changeset} <- list_changeset(list, Map.take(params, ["title", "position"])),
             # Nothing changed: no write, no bumps for every member.
             :changed <- if(changeset.valid? and changeset.changes == %{}, do: {:unchanged, list}, else: :changed),
             {:ok, _} <- update_row(changeset) do
          users = Tree.bump_lists([id], access)
          list = Repo.get!(Wx.List, id)
          %Result{value: list, changes: [list], users: users}
        else
          {:unchanged, list} -> %Result{value: list, changes: [], users: []}
          error -> error
        end
      end)
    end
  end

  defp list_changeset(list, params), do: {:ok, Wx.List.changeset(list, params)}

  @doc "Soft-deletes a list and every membership of it. Owner only (of the list, or of its shared folder); not the Inbox."
  def delete(%User{} = user, id, params) do
    invitees = pending_invitees(id)
    result = do_delete(id, user, params)
    if match?({:ok, _}, result), do: Enum.each(invitees, &Wx.Api.Broadcast.user_changed/1)
    result
  end

  # People invited but not yet in see the list's name in their invitation: a
  # rename or deletion reloads their open pages too.
  defp tell_invitees({:ok, _} = result, id) do
    Enum.each(pending_invitees(id), &Wx.Api.Broadcast.user_changed/1)
    result
  end

  defp tell_invitees(result, _id), do: result

  defp pending_invitees(id) do
    Repo.all(from m in ListMembership, where: m.list_id == ^id and m.status == "pending" and is_nil(m.deleted_at), select: m.user_id)
  end

  defp do_delete(id, %User{} = user, params) do
    with {:ok, base} <- Params.revision(params) do
      Result.transact(fn ->
        with {:ok, list} <- locked_live_list(id),
             access = Tree.lock_access([list], statuses: ListMembership.statuses()),
             :ok <- authorize(Access.member(access, id, user.id), :delete),
             :ok <- if(list.is_inbox, do: {:error, :forbidden}, else: :ok),
             :ok <- Params.check_revision(list, base) do
          now = DateTime.utc_now()
          Repo.update_all(where(Wx.List, id: ^id), set: [deleted_at: now, deleted_by_id: user.id])
          direct_ids = Enum.map(access.list_memberships, & &1.id)
          Repo.update_all(where(ListMembership, [m], m.id in ^direct_ids), set: [deleted_at: now])

          users =
            Tree.bump_lists([id], access, %{
              memberships: access.list_memberships ++ access.folder_memberships
            })

          list = Repo.get!(Wx.List, id)
          deleted = Repo.all(where(ListMembership, [m], m.id in ^direct_ids))
          %Result{value: list, changes: [list | deleted], users: users}
        end
      end)
    end
  end

  @doc false
  def locked_live_list(id) do
    with true <- Wx.UUIDv7.valid?(id),
         [%Wx.List{deleted_at: nil} = list] <- Tree.lock_lists([id]) do
      {:ok, list}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc false
  # Not a member at all: the list doesn't exist as far as they're concerned.
  def authorize(me, action) do
    cond do
      Permissions.can?(me, action) -> :ok
      Permissions.can?(me, :read) -> {:error, :forbidden}
      true -> {:error, :not_found}
    end
  end

  @doc false
  # Sidebar order is per person across both kinds of membership.
  def sidebar_position(user, params) do
    case Map.get(params, "sidebar_position") do
      nil ->
        last_list = ListMembership |> where([m], m.user_id == ^user.id and is_nil(m.deleted_at)) |> select([m], max(m.sidebar_position)) |> Repo.one()
        last_folder = FolderMembership |> where([m], m.user_id == ^user.id and is_nil(m.deleted_at)) |> select([m], max(m.sidebar_position)) |> Repo.one()
        last_private = Wx.PrivateFolder |> where([f], f.user_id == ^user.id and is_nil(f.deleted_at)) |> select([f], max(f.sidebar_position)) |> Repo.one()
        last = [last_list, last_folder, last_private] |> Enum.reject(&is_nil/1) |> Enum.max(fn -> nil end)
        FractionalIndex.key_between(last, nil)

      key ->
        if FractionalIndex.valid?(key), do: {:ok, key}, else: {:error, {:invalid, "sidebar_position is not a valid key"}}
    end
  end

  # A private folder named on create must belong to the creator.
  defp private_folder_id(user, params) do
    with id when is_binary(id) <- Map.get(params, "private_folder_id"),
         %Wx.PrivateFolder{user_id: owner, deleted_at: nil} <- Repo.get(Wx.PrivateFolder, id),
         true <- owner == user.id do
      id
    else
      _ -> nil
    end
  end

  defp next_position_in_folder(folder_id, params) do
    case Map.get(params, "position") do
      nil ->
        last =
          Wx.List
          |> where([l], l.shared_folder_id == ^folder_id and is_nil(l.deleted_at))
          |> select([l], max(l.position))
          |> Repo.one()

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
