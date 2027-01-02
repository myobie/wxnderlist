defmodule Wx.Folders do
  @moduledoc """
  Private folders (per-person sidebar grouping), shared folders (containers
  that grant access to every list in them), folder memberships, and moving
  lists between them.

  Rules (see architecture.md, "Sharing rules"):

    * A list in a shared folder has no list memberships; its folder's members
      have access.
    * Moving a list into a shared folder needs ownership of the list (it
      changes who can see it) and editor rights in the folder. Its list
      memberships are deleted.
    * Moving a list out of a shared folder needs owner or editor rights in
      the folder; the list becomes private to the person who moved it.
    * Sharing a private folder turns it into a shared folder. Lists the user
      owns move in; lists owned by others are left out (and reported).
    * Shared never becomes private.
  """

  import Ecto.Query

  alias Wx.{Accounts, FolderMembership, FractionalIndex, ListMembership, Lists, Permissions, PrivateFolder, Repo, SharedFolder, User}
  alias Wx.Sync.{Params, Result, Tree}

  # ── Private folders ──────────────────────────────────────────────────────

  def create_private(%User{} = user, params) do
    with {:ok, id} <- Params.id(params) do
      Result.transact(fn ->
        case Repo.get(PrivateFolder, id) do
          nil ->
            with :ok <- Wx.Limits.folder(user),
                 {:ok, position} <- Lists.sidebar_position(user, params),
                 {:ok, folder} <-
                   %PrivateFolder{id: id, user_id: user.id}
                   |> PrivateFolder.changeset(Map.put(params, "sidebar_position", position))
                   |> insert_row() do
              %Result{value: folder, changes: [folder], users: Tree.bump(%{users: [user.id]})}
            end

          %PrivateFolder{user_id: owner} = folder when owner == user.id ->
            %Result{value: folder, changes: [folder]}

          _ ->
            {:error, :id_taken}
        end
      end)
    end
  end

  def update_private(%User{} = user, id, params) do
    with {:ok, base} <- Params.revision(params) do
      Result.transact(fn ->
        with {:ok, folder} <- locked_own_private(user, id),
             :ok <- Params.check_revision(folder, base),
             {:ok, _} <- folder |> PrivateFolder.changeset(Map.take(params, ["title", "sidebar_position"])) |> update_row() do
          users = Tree.bump(%{private_folders: [id], users: [user.id]})
          folder = Repo.get!(PrivateFolder, id)
          %Result{value: folder, changes: [folder], users: users}
        end
      end)
    end
  end

  @doc "Deletes a private folder. Its lists stay, back at the top of the sidebar."
  def delete_private(%User{} = user, id, params) do
    with {:ok, base} <- Params.revision(params) do
      Result.transact(fn ->
        with {:ok, folder} <- locked_own_private(user, id),
             :ok <- Params.check_revision(folder, base) do
          placed = ungroup(user, id)
          Repo.update_all(where(PrivateFolder, id: ^id), set: [deleted_at: DateTime.utc_now()])
          users = Tree.bump(%{private_folders: [id], memberships: placed, users: [user.id]})
          folder = Repo.get!(PrivateFolder, id)
          %Result{value: folder, changes: [folder | reload(placed)], users: users}
        end
      end)
    end
  end

  @doc """
  Turns a private folder into a shared one: creates the shared folder and an
  owner membership, moves in the lists the user owns, deletes the private
  folder. Lists owned by others stay out; their ids come back as `skipped`.
  """
  def share_private(%User{} = user, id, params) do
    with {:ok, shared_id} <- Params.id(params, "shared_folder_id"),
         {:ok, membership_id} <- Params.id(params, "membership_id") do
      Result.transact(fn ->
        with {:ok, private} <- own_private(user, id),
             nil <- Repo.get(SharedFolder, shared_id),
             :ok <- Params.free(FolderMembership, membership_id) do
          mine =
            ListMembership
            |> where([m], m.user_id == ^user.id and m.private_folder_id == ^id and is_nil(m.deleted_at))
            |> Repo.all()

          lists = Tree.lock_lists(Enum.map(mine, & &1.list_id)) |> Enum.filter(&is_nil(&1.deleted_at))
          # Shared by another request while this one waited: it's gone.
          with {:error, reason} <- locked_own_private(user, id), do: Repo.rollback(reason)
          access = Tree.lock_access(lists, statuses: ListMembership.statuses())

          {owned, skipped} =
            Enum.split_with(lists, fn list ->
              m = Tree.Access.member(access, list.id, user.id)
              m && m.role == "owner" && m.status == "accepted" && not list.is_inbox
            end)

          with {:error, reason} <- Wx.Limits.list_in_folder(shared_id, length(owned)), do: Repo.rollback(reason)

          {:ok, folder} =
            %SharedFolder{id: shared_id, created_by_id: user.id}
            |> SharedFolder.changeset(%{"title" => Map.get(params, "title", private.title)})
            |> Repo.insert()

          {:ok, rows} = insert_makers(%FolderMembership{shared_folder_id: folder.id}, user, membership_id, private.sidebar_position)

          now = DateTime.utc_now()
          owned_ids = Enum.map(owned, & &1.id)
          removed = Enum.filter(access.list_memberships, &(&1.list_id in owned_ids))
          removed_ids = Enum.map(removed, & &1.id)
          Repo.update_all(where(ListMembership, [m], m.id in ^removed_ids), set: [deleted_at: now])

          Enum.reduce(owned, nil, fn list, previous ->
            position = FractionalIndex.key_between!(previous, nil)
            Repo.update_all(where(Wx.List, id: ^list.id), set: [shared_folder_id: folder.id, position: position])
            position
          end)

          skipped_memberships = Enum.filter(mine, &(&1.list_id not in owned_ids))
          skipped_ids = Enum.map(skipped_memberships, & &1.id)
          Repo.update_all(where(ListMembership, [m], m.id in ^skipped_ids), set: [private_folder_id: nil])
          Repo.update_all(where(PrivateFolder, id: ^id), set: [deleted_at: now])

          users =
            Tree.bump(%{
              lists: owned_ids,
              private_folders: [id],
              memberships: removed ++ skipped_memberships,
              users: Enum.map(rows, & &1.user_id)
            })

          moved = Repo.all(where(Wx.List, [l], l.id in ^owned_ids))

          changes =
            [folder, Repo.get!(PrivateFolder, id)] ++ rows ++
              moved ++ reload(removed) ++ reload(skipped_memberships)

          %Result{value: %{shared_folder: folder, skipped: Enum.map(skipped, & &1.id)}, changes: changes, users: users}
        else
          %SharedFolder{} -> {:error, :id_taken}
          other -> other
        end
      end)
    end
  end

  # ── Shared folders ───────────────────────────────────────────────────────

  def create_shared(%User{} = user, params) do
    with {:ok, id} <- Params.id(params),
         {:ok, membership_id} <- Params.id(params, "membership_id") do
      Result.transact(fn ->
        case Repo.get(SharedFolder, id) do
          nil ->
            with :ok <- Params.free(FolderMembership, membership_id),
                 :ok <- Wx.Limits.folder(Wx.Agents.person(user) || user),
                 {:ok, folder} <- %SharedFolder{id: id, created_by_id: user.id} |> SharedFolder.changeset(params) |> insert_row(),
                 {:ok, position} <- Lists.sidebar_position(user, params),
                 {:ok, rows} <- insert_makers(%FolderMembership{shared_folder_id: id}, user, membership_id, position) do
              %Result{value: folder, changes: [folder | rows], users: Tree.bump(%{users: Enum.map(rows, & &1.user_id)})}
            end

          # A retry of your own create, only while you're still in the folder.
          %SharedFolder{created_by_id: creator} = folder when creator == user.id ->
            if member_of_folder?(user, folder.id), do: %Result{value: folder, changes: [folder]}, else: {:error, :not_found}

          _ ->
            {:error, :id_taken}
        end
      end)
    end
  end

  def update_shared(%User{} = user, id, params) do
    with {:ok, base} <- Params.revision(params) do
      Result.transact(fn ->
        with {:ok, folder} <- locked_live_shared(id),
             memberships = Tree.lock_access([], folder_ids: [id]).folder_memberships,
             :ok <- Lists.authorize(Permissions.membership_for(memberships, user.id), :rename),
             :ok <- Params.check_revision(folder, base),
             {:ok, _} <- folder |> SharedFolder.changeset(Map.take(params, ["title"])) |> update_row() do
          users = Tree.bump(%{shared_folders: [id], memberships: memberships})
          folder = Repo.get!(SharedFolder, id)
          %Result{value: folder, changes: [folder], users: users}
        end
      end)
    end
  end

  @doc "Deletes a shared folder and every list in it. Owner only."
  def delete_shared(%User{} = user, id, params) do
    with {:ok, base} <- Params.revision(params) do
      Result.transact(fn ->
        lists = Wx.List |> where([l], l.shared_folder_id == ^id and is_nil(l.deleted_at)) |> select([l], l.id) |> Repo.all() |> Tree.lock_lists()

        with {:ok, folder} <- locked_live_shared(id),
             access = Tree.lock_access(lists, folder_ids: [id], statuses: ListMembership.statuses()),
             :ok <- Lists.authorize(Permissions.membership_for(access.folder_memberships, user.id), :delete),
             :ok <- Params.check_revision(folder, base) do
          now = DateTime.utc_now()
          list_ids = Enum.map(lists, & &1.id)
          fm_ids = Enum.map(access.folder_memberships, & &1.id)
          Repo.update_all(where(Wx.List, [l], l.id in ^list_ids), set: [deleted_at: now, deleted_by_id: user.id])
          Repo.update_all(where(FolderMembership, [m], m.id in ^fm_ids), set: [deleted_at: now])
          Repo.update_all(where(SharedFolder, id: ^id), set: [deleted_at: now, deleted_by_id: user.id])

          users = Tree.bump(%{lists: list_ids, shared_folders: [id], memberships: access.folder_memberships})
          changes = [Repo.get!(SharedFolder, id)] ++ Repo.all(where(Wx.List, [l], l.id in ^list_ids)) ++ reload(access.folder_memberships)
          %Result{value: hd(changes), changes: changes, users: users}
        end
      end)
    end
  end

  @doc """
  Used when an owner deletes their account: the longest-standing accepted
  member (admins, then editors, commenters, viewers) becomes the owner, and the
  leaving owner's membership is removed. `{:error, :no_heir}` when nobody's left.
  """
  def hand_off(%User{} = user, id) do
    Result.transact(fn ->
      lists = Wx.List |> where([l], l.shared_folder_id == ^id and is_nil(l.deleted_at)) |> select([l], l.id) |> Repo.all() |> Tree.lock_lists()

      with {:ok, _folder} <- locked_live_shared(id),
           access = Tree.lock_access(lists, folder_ids: [id], statuses: ListMembership.statuses()),
           %FolderMembership{} = mine <- Permissions.membership_for(access.folder_memberships, user.id),
           {:ok, heir} <- Wx.Memberships.heir(access.folder_memberships, user.id) do
        now = DateTime.utc_now()
        Repo.update_all(where(FolderMembership, id: ^heir.id), set: [role: "owner", can_invite: true])
        Repo.update_all(where(FolderMembership, id: ^mine.id), set: [deleted_at: now])
        users = Tree.bump(%{lists: Enum.map(lists, & &1.id), shared_folders: [id], memberships: access.folder_memberships})
        changes = reload([heir, mine])
        %Result{value: hd(changes), changes: changes, users: users}
      else
        nil -> {:error, :not_found}
        error -> error
      end
    end)
  end

  # ── Folder memberships ───────────────────────────────────────────────────

  def invite(%User{} = inviter, params) do
    with {:ok, id} <- Params.id(params) do
      Result.transact(fn ->
        case Repo.get(FolderMembership, id) do
          nil -> insert_invite(inviter, id, params)
          %FolderMembership{invited_by_id: by} = m when by == inviter.id -> %Result{value: m, changes: [m]}
          _ -> {:error, :id_taken}
        end
      end)
      |> Wx.InviteLinks.or_email(inviter, :shared_folder_id, params)
    end
  end

  @doc "Add an owned agent inside a caller's Result transaction, with the usual access and capacity checks."
  def add_agent_in_transaction(inviter, agent_id, folder_id) do
    insert_invite(inviter, Wx.UUIDv7.generate(), %{"agent_id" => agent_id, "shared_folder_id" => folder_id})
  end

  defp insert_invite(inviter, id, params) do
    folder_id = Map.get(params, "shared_folder_id")
    role = Map.get(params, "role", "editor")

    agent? = Map.has_key?(params, "agent_id")

    with true <- Wx.UUIDv7.valid?(folder_id) || {:error, {:invalid, "shared_folder_id is required"}},
         # A guest can't share, not even through an agent (`Wx.Guests.full_account/1` checks its owner).
         :ok <- Wx.Guests.full_account(inviter),
         {:ok, _folder} <- locked_live_shared(folder_id),
         memberships = Tree.lock_access([], folder_ids: [folder_id], statuses: ListMembership.statuses()).folder_memberships,
         me = Permissions.membership_for(memberships, inviter.id),
         # Adding your own agent takes the right to edit to-dos (as on a list), and it joins as editor or less.
         :ok <- if(agent?, do: Lists.authorize(me, :write_tasks), else: Lists.authorize(me, :invite)),
         # An agent never above the one adding it.
         :ok <- if((agent? and role in ~w(editor commenter viewer) and Permissions.at_most?(role, me.role)) or (not agent? and Permissions.can_grant?(me, role)), do: :ok, else: {:error, :forbidden}),
         %User{} = invitee <- folder_invitee(inviter, params),
         :ok <- if(Permissions.membership_for(memberships, invitee.id), do: {:error, :already_member}, else: :ok),
         :ok <- Wx.Agents.may_join(invitee, role, memberships),
         # Someone who blocked the inviter: answered as an address with no account (Wx.Blocks).
         :ok <- Wx.Blocks.may_invite(inviter, invitee),
         # A shared folder's members fan out to every list in it: the same cap as a list.
         :ok <- Wx.Memberships.under_member_cap(memberships),
         :ok <- if(invitee.kind == "agent", do: :ok, else: Wx.Limits.invitation(invitee)),
         {:ok, position} <- Lists.sidebar_position(invitee, %{}),
         {:ok, membership} <-
           %FolderMembership{id: id, user_id: invitee.id, shared_folder_id: folder_id, invited_by_id: inviter.id, invited_email: Wx.UserEmails.invited(params), created_by_id: inviter.id}
           |> FolderMembership.changeset(%{
             "role" => role,
             "can_invite" => invitee.kind != "agent" and Permissions.may_set_can_invite?(me, params),
             # Your own agents join right away; people accept.
             "status" => if(invitee.kind == "agent", do: "accepted", else: "pending"),
             "sidebar_position" => position
           })
           |> insert_row() do
      accepted = Enum.filter(memberships, &(&1.status == "accepted"))
      users = Tree.bump(%{shared_folders: [folder_id], memberships: accepted, users: [invitee.id]})
      %Result{value: membership, changes: [membership], users: users}
    end
  end

  # By email, or one of your agents by id.
  defp folder_invitee(inviter, %{"agent_id" => agent_id}) do
    case Wx.Agents.owned(inviter, agent_id) do
      {:ok, agent} -> agent
      error -> error
    end
  end

  defp folder_invitee(inviter, params), do: Accounts.get_user_by_email(Map.get(params, "email", "")) || Wx.SelfHosted.nobody(inviter)

  def update_membership(%User{} = user, id, params) do
    with {:ok, base} <- Params.revision(params),
         {:ok, folder_id} <- folder_id_for(id) do
      Result.transact(fn ->
        with {:ok, _folder} <- locked_live_shared(folder_id),
             memberships =
               Tree.lock_access([], folder_ids: [folder_id], statuses: ListMembership.statuses(), extra_folder_membership_ids: [id]).folder_memberships,
             {:ok, target} <- find_live(memberships, id),
             me = Permissions.membership_for(memberships, user.id),
             :ok <- visible(target, me, user),
             :ok <- Params.check_revision(target, base),
             changes = changed_fields(target, personal_fields(target, user, Map.take(params, ["status", "role", "can_invite", "sidebar_position"]))),
             :ok <- allowed_changes(changes, target, me, user),
             # Saved as it was: nothing to write, and nobody to tell.
             :changed <- if(changes == %{}, do: {:unchanged, target}, else: :changed),
             :ok <- Wx.Agents.may_change(target, changes, memberships),
             {:ok, capped} <- Wx.Memberships.agents_to_cap(memberships, target, changes, me),
             :ok <- if(changes["status"] == "accepted", do: Wx.Limits.folder(user), else: :ok),
             {:ok, _} <- target |> FolderMembership.changeset(changes) |> Wx.UserEmails.forget_invited() |> update_row() do
          if no_longer_manages?(target, changes), do: Wx.InviteLinks.turn_off_after(user, :shared_folder_id, target)
          for {agent, access} <- capped, do: Repo.update_all(where(FolderMembership, id: ^agent.id), set: Map.to_list(access))
          capped = Enum.map(capped, &elem(&1, 0))

          users =
            if Map.keys(changes) -- ["sidebar_position"] == [] do
              Tree.bump(%{memberships: [target]})
            else
              accepted = Enum.filter(memberships, &(&1.status == "accepted"))
              Tree.bump(%{shared_folders: [folder_id], memberships: [target | capped] ++ accepted})
            end

          membership = Repo.get!(FolderMembership, id)
          %Result{value: membership, changes: [membership | Enum.map(capped, &Repo.get!(FolderMembership, &1.id))], users: users}
        else
          {:unchanged, row} -> %Result{value: row}
          error -> error
        end
      end)
    end
  end

  def delete_membership(%User{} = user, id, params) do
    with {:ok, base} <- Params.revision(params),
         {:ok, folder_id} <- folder_id_for(id) do
      Result.transact(fn ->
        with {:ok, _folder} <- locked_live_shared(folder_id),
             memberships =
               Tree.lock_access([], folder_ids: [folder_id], statuses: ListMembership.statuses(), extra_folder_membership_ids: [id]).folder_memberships,
             {:ok, target} <- find_live(memberships, id),
             me = Permissions.membership_for(memberships, user.id),
             :ok <- visible(target, me, user),
             :ok <- may_delete(target, me, user),
             {:ok, gone} <- Wx.Memberships.with_agents(memberships, target, me),
             :ok <- Params.check_revision(target, base) do
          # Out with them: they're on it only with their person (`Wx.Agents.memberships_of/2`).
          ids = Enum.map(gone, & &1.id)
          Repo.update_all(where(FolderMembership, [m], m.id in ^ids), set: [deleted_at: DateTime.utc_now()])
          heirs = Wx.Memberships.keep_an_owner(memberships, gone)
          # Leaving is your own doing: the link stays.
          if target.user_id != user.id, do: Wx.InviteLinks.turn_off_after(user, :shared_folder_id, target)
          accepted = Enum.filter(memberships, &(&1.status == "accepted"))
          users = Tree.bump(%{shared_folders: [folder_id], memberships: gone ++ accepted})
          membership = Repo.get!(FolderMembership, id)
          %Result{value: membership, changes: [membership | Enum.map(tl(gone) ++ heirs, &Repo.get!(FolderMembership, &1.id))], users: users}
        end
      end)
    end
  end

  # ── Moving lists ─────────────────────────────────────────────────────────

  @doc """
  Moves a list into a shared folder (`shared_folder_id`), out of one
  (`shared_folder_id: nil`), or between two.
  """
  def move_list(%User{} = user, list_id, params) do
    dest_id = Map.get(params, "shared_folder_id")

    with {:ok, membership_id} <- Params.id(params, "membership_id"),
         true <- is_nil(dest_id) or Wx.UUIDv7.valid?(dest_id) || {:error, {:invalid, "shared_folder_id is not a UUID"}} do
      Result.transact(fn ->
        with {:ok, list} <- Lists.locked_live_list(list_id),
             source_id = list.shared_folder_id,
             :ok <- if(source_id == dest_id, do: {:error, {:invalid, "the list is already there"}}, else: :ok),
             :ok <- if(list.is_inbox, do: {:error, :forbidden}, else: :ok),
             folders = Tree.lock_shared_folders(Enum.reject([source_id, dest_id], &is_nil/1)),
             :ok <- all_live_folders(folders, Enum.reject([source_id, dest_id], &is_nil/1)),
             access = Tree.lock_access([list], folder_ids: Enum.reject([dest_id], &is_nil/1), statuses: ListMembership.statuses()),
             :ok <- may_move(access, list, dest_id, user),
             :ok <- if(dest_id, do: :ok, else: Params.free(ListMembership, membership_id)),
             :ok <- if(dest_id, do: Wx.Limits.list_in_folder(dest_id), else: Wx.Limits.list(Wx.Agents.person(user) || user)) do
          do_move(user, list, access, dest_id, membership_id)
        end
      end)
    end
  end

  defp may_move(access, list, dest_id, user) do
    source_ok =
      case list.shared_folder_id do
        nil ->
          m = Tree.Access.member(access, list.id, user.id)
          # Changes who can see the list: the owner's call (an admin can't move it away from them).
          Lists.authorize(m, :delete)

        folder_id ->
          m = Enum.find(access.folder_memberships, &(&1.shared_folder_id == folder_id and &1.user_id == user.id and is_nil(&1.deleted_at)))
          Lists.authorize(m, :write_tasks)
      end

    dest_ok =
      case dest_id do
        nil ->
          :ok

        folder_id ->
          m = Enum.find(access.folder_memberships, &(&1.shared_folder_id == folder_id and &1.user_id == user.id and is_nil(&1.deleted_at)))
          Lists.authorize(m, :write_tasks)
      end

    with :ok <- source_ok, do: dest_ok
  end

  defp do_move(user, list, access, dest_id, membership_id) do
    now = DateTime.utc_now()
    removed = access.list_memberships
    removed_ids = Enum.map(removed, & &1.id)
    Repo.update_all(where(ListMembership, [m], m.id in ^removed_ids), set: [deleted_at: now])

    position =
      case dest_id do
        nil ->
          list.position

        folder_id ->
          Wx.List
          |> where([l], l.shared_folder_id == ^folder_id and is_nil(l.deleted_at))
          |> select([l], max(l.position))
          |> Repo.one()
          |> FractionalIndex.key_between!(nil)
      end

    Repo.update_all(where(Wx.List, id: ^list.id), set: [shared_folder_id: dest_id, position: position])

    # Moving out of a shared folder: the mover becomes the owner of a private list.
    makers =
      if is_nil(dest_id) do
        {:ok, position} = Lists.sidebar_position(user, %{})
        {:ok, rows} = insert_makers(%ListMembership{list_id: list.id}, user, membership_id, position)
        rows
      else
        []
      end

    folder_members = access.folder_memberships |> Enum.filter(&(&1.status == "accepted"))

    users =
      Tree.bump(%{
        lists: [list.id],
        shared_folders: Enum.reject([list.shared_folder_id, dest_id], &is_nil/1),
        memberships: removed ++ folder_members,
        users: [user.id | Enum.map(makers, & &1.user_id)]
      })

    moved = Repo.get!(Wx.List, list.id)
    %Result{value: moved, changes: [moved | reload(removed)] ++ makers, users: users}
  end

  @doc """
  Who would gain and lose access if the list moved to `shared_folder_id`
  (nil: out of its folder, private to the user). For confirmation dialogs.
  """
  def access_change(%User{} = user, list_id, dest_id) do
    with {:ok, list} <- live_list(list_id),
         true <- Wx.Sync.Reads.readable_list?(user, list_id) || {:error, :not_found},
         # Only a folder you're in: otherwise this would list strangers' members.
         true <- is_nil(dest_id) or member_of_folder?(user, dest_id) || {:error, :not_found} do
      before = readers(list.id, list.shared_folder_id)
      after_ = if dest_id, do: readers(nil, dest_id), else: MapSet.new(for %{id: id} <- [user, Wx.Agents.person(user)], do: id)
      gains = MapSet.difference(after_, before) |> MapSet.to_list()
      loses = MapSet.difference(before, after_) |> MapSet.to_list()
      {:ok, %{gains: Repo.all(where(User, [u], u.id in ^gains)), loses: Repo.all(where(User, [u], u.id in ^loses))}}
    end
  end

  defp member_of_folder?(user, folder_id) do
    Wx.UUIDv7.valid?(folder_id) and
      Repo.exists?(
        from m in FolderMembership,
          join: f in Wx.SharedFolder,
          on: f.id == m.shared_folder_id and is_nil(f.deleted_at),
          where: m.shared_folder_id == ^folder_id and m.user_id == ^user.id and m.status == "accepted" and is_nil(m.deleted_at)
      )
  end

  defp readers(list_id, nil) do
    ListMembership
    |> where([m], m.list_id == ^list_id and m.status == "accepted" and is_nil(m.deleted_at))
    |> select([m], m.user_id)
    |> Repo.all()
    |> MapSet.new()
  end

  defp readers(_list_id, folder_id) do
    FolderMembership
    |> where([m], m.shared_folder_id == ^folder_id and m.status == "accepted" and is_nil(m.deleted_at))
    |> select([m], m.user_id)
    |> Repo.all()
    |> MapSet.new()
  end

  # ── Helpers ──────────────────────────────────────────────────────────────

  # The first memberships of a folder, or of a list taken out of one: whoever made it owns it.
  # An agent's is its person's, and the agent is an editor there, as with its lists (`Wx.Lists.create/3`).
  defp insert_makers(%schema{} = row, user, membership_id, position) do
    insert = fn id, user_id, role, position ->
      %{row | id: id, user_id: user_id, created_by_id: user.id}
      |> schema.changeset(%{"role" => role, "status" => "accepted", "sidebar_position" => position})
      |> insert_row()
    end

    case Wx.Agents.person(user) do
      nil ->
        with {:ok, mine} <- insert.(membership_id, user.id, "owner", position), do: {:ok, [mine]}

      person ->
        with {:ok, theirs} <- Lists.sidebar_position(person, %{}),
             {:ok, owner} <- insert.(Wx.UUIDv7.generate(), person.id, "owner", theirs),
             {:ok, mine} <- insert.(membership_id, user.id, "editor", position),
             do: {:ok, [mine, owner]}
    end
  end

  # Clears this user's placement of lists in the private folder.
  defp ungroup(user, folder_id) do
    placed =
      ListMembership
      |> where([m], m.user_id == ^user.id and m.private_folder_id == ^folder_id and is_nil(m.deleted_at))
      |> order_by(:id)
      |> lock("FOR NO KEY UPDATE")
      |> Repo.all()

    ids = Enum.map(placed, & &1.id)
    Repo.update_all(where(ListMembership, [m], m.id in ^ids), set: [private_folder_id: nil])
    placed
  end

  defp reload(rows), do: Enum.map(rows, &Repo.get!(&1.__struct__, &1.id))

  defp own_private(user, id) do
    case Wx.UUIDv7.valid?(id) && Repo.get(PrivateFolder, id) do
      %PrivateFolder{user_id: owner, deleted_at: nil} = f when owner == user.id -> {:ok, f}
      _ -> {:error, :not_found}
    end
  end

  defp locked_own_private(user, id) do
    with {:ok, _} <- own_private(user, id) do
      case PrivateFolder |> where(id: ^id) |> lock("FOR NO KEY UPDATE") |> Repo.one!() do
        %{deleted_at: nil} = folder -> {:ok, folder}
        _ -> {:error, :not_found}
      end
    end
  end

  defp locked_live_shared(id) do
    with true <- Wx.UUIDv7.valid?(id),
         [%SharedFolder{deleted_at: nil} = folder] <- Tree.lock_shared_folders([id]) do
      {:ok, folder}
    else
      _ -> {:error, :not_found}
    end
  end

  defp live_list(id) do
    case Wx.UUIDv7.valid?(id) && Repo.get(Wx.List, id) do
      %Wx.List{deleted_at: nil} = list -> {:ok, list}
      _ -> {:error, :not_found}
    end
  end

  defp all_live_folders(folders, ids) do
    if length(folders) == length(ids) and Enum.all?(folders, &is_nil(&1.deleted_at)), do: :ok, else: {:error, :not_found}
  end

  defp folder_id_for(id) do
    with true <- Wx.UUIDv7.valid?(id),
         folder_id when not is_nil(folder_id) <-
           FolderMembership |> where(id: ^id) |> select([m], m.shared_folder_id) |> Repo.one() do
      {:ok, folder_id}
    else
      _ -> {:error, :not_found}
    end
  end

  defp find_live(memberships, id) do
    case Enum.find(memberships, &(&1.id == id)) do
      %FolderMembership{deleted_at: nil} = m -> {:ok, m}
      _ -> {:error, :not_found}
    end
  end

  defp visible(target, me, user) do
    if target.user_id == user.id or Permissions.can?(me, :read), do: :ok, else: {:error, :not_found}
  end

  # Sidebar placement is personal (see Wx.Memberships).
  defp personal_fields(%{user_id: owner}, %{id: me}, params) when owner == me, do: params
  defp personal_fields(_target, _user, params), do: Map.drop(params, ["sidebar_position"])

  defp changed_fields(target, params) do
    params
    |> Enum.reject(fn {key, value} -> Map.get(target, String.to_existing_atom(key)) == value end)
    |> Map.new()
  end

  defp allowed_changes(changes, target, me, user) do
    own? = target.user_id == user.id

    ok? =
      Enum.all?(changes, fn
        {"status", "accepted"} -> own? and target.status == "pending"
        {"status", same} -> same == target.status
        {"sidebar_position", _} -> own?
        {"role", role} -> not own? and Permissions.can_manage?(me, target) and Permissions.can_grant?(me, role)
        {"can_invite", _} -> not own? and Permissions.can_manage?(me, target)
      end)

    if ok?, do: :ok, else: {:error, :forbidden}
  end

  defp no_longer_manages?(target, changes) do
    Permissions.can?(target, :manage_members) and not Permissions.can?(%{target | role: changes["role"] || target.role}, :manage_members)
  end

  defp may_delete(target, me, user) do
    cond do
      # Declining an invitation is always yours to do, even one to join as an owner.
      target.user_id == user.id and (target.role != "owner" or target.status == "pending") -> :ok
      target.user_id != user.id and Permissions.can_manage?(me, target) -> :ok
      # Your own agent is yours to take off, whatever your role.
      target.user_id != user.id and match?({:ok, _}, Wx.Agents.owned(user, target.user_id)) -> :ok
      true -> {:error, :forbidden}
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
