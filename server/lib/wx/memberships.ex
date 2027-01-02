defmodule Wx.Memberships do
  @moduledoc """
  Sharing lists: invite, accept, change role, leave, remove.

  Membership changes bump the list, because every member sees who's in it.
  A change to only your own `sidebar_position` bumps just your membership.
  """

  import Ecto.Query
  alias Wx.{Accounts, ListMembership, Lists, Permissions, Repo, User}
  alias Wx.Sync.{Params, Result, Tree}

  def invite(%User{} = inviter, params) do
    with {:ok, id} <- Params.id(params) do
      Result.transact(fn ->
        case Repo.get(ListMembership, id) do
          nil -> insert_invite(inviter, id, params)
          %ListMembership{invited_by_id: by} = m when by == inviter.id -> %Result{value: m, changes: [m]}
          _ -> {:error, :id_taken}
        end
      end)
      |> Wx.InviteLinks.or_email(inviter, :list_id, params)
    end
  end


  @doc """
  The most members a list (or shared folder) can have, invitations waiting
  included. Every write to a list bumps each member's user and root in the same
  transaction, so this keeps that work bounded (docs/architecture.md, "Fan-out").
  """
  def max_members, do: Wx.Limits.get(:members_per_list)

  @doc "`:ok` while there's room for one more member, given the list's (or folder's) memberships."
  def under_member_cap(memberships) do
    live = Enum.count(memberships, &(is_nil(&1.deleted_at) and &1.status in ["pending", "accepted"]))
    if live < max_members(), do: :ok, else: {:error, {:invalid, "A list can have at most #{max_members()} members."}}
  end

  # Inviting people takes the invite right. Adding your own agent (your
  # Claude, say) takes only the right to edit to-dos, and it can't be made owner.
  defp authorize_invite(me, %{"agent_id" => _}, role) do
    with :ok <- Lists.authorize(me, :write_tasks),
         do: if(role in ~w(editor commenter viewer), do: :ok, else: {:error, :forbidden})
  end

  defp authorize_invite(me, _params, _role), do: Lists.authorize(me, :invite)

  # Agents join as editor or less (checked above), never above the one adding them; people
  # as whatever the inviter may grant.
  defp grantable(me, %{"agent_id" => _}, role), do: if(Permissions.at_most?(role, me.role), do: :ok, else: {:error, :forbidden})
  defp grantable(me, _params, role), do: if(Permissions.can_grant?(me, role), do: :ok, else: {:error, :forbidden})

  # By email, or one of your agents by id.
  defp invitee(inviter, %{"agent_id" => agent_id}) do
    case Wx.Agents.owned(inviter, agent_id) do
      {:ok, agent} -> agent
      error -> error
    end
  end

  defp invitee(inviter, params), do: Accounts.get_user_by_email(Map.get(params, "email", "")) || Wx.SelfHosted.nobody(inviter)

  defp insert_invite(inviter, id, params) do
    list_id = Map.get(params, "list_id")
    role = Map.get(params, "role", "editor")

    with true <- Wx.UUIDv7.valid?(list_id) || {:error, {:invalid, "list_id is required"}},
         # A guest can't share, not even through an agent (`Wx.Guests.full_account/1` checks its owner).
         :ok <- Wx.Guests.full_account(inviter),
         {:ok, list} <- Lists.locked_live_list(list_id),
         :ok <- not_in_shared_folder(list, inviter),
         memberships = Tree.lock_access([list], statuses: ListMembership.statuses()).list_memberships,
         me = Permissions.membership_for(memberships, inviter.id),
         :ok <- authorize_invite(me, params, role),
         # The Inbox can't be shared, except with your own agent (your Claude works for you there too).
         :ok <- if((list.is_inbox and not Map.has_key?(params, "agent_id")) or list.shared_folder_id, do: {:error, :forbidden}, else: :ok),
         :ok <- grantable(me, params, role),
         %User{} = invitee <- invitee(inviter, params),
         :ok <- if(Permissions.membership_for(memberships, invitee.id), do: {:error, :already_member}, else: :ok),
         :ok <- Wx.Agents.may_join(invitee, role, memberships),
         # Someone who blocked the inviter: answered as an address with no account (Wx.Blocks).
         :ok <- Wx.Blocks.may_invite(inviter, invitee),
         :ok <- under_member_cap(memberships),
         :ok <- if(invitee.kind == "agent", do: :ok, else: Wx.Limits.invitation(invitee)),
         {:ok, sidebar_position} <- Lists.sidebar_position(invitee, %{}),
         {:ok, membership} <-
           %ListMembership{
             id: id,
             user_id: invitee.id,
             list_id: list_id,
             invited_by_id: inviter.id,
             invited_email: Wx.UserEmails.invited(params),
             created_by_id: inviter.id
           }
           |> ListMembership.changeset(%{
             "role" => role,
             "can_invite" => invitee.kind != "agent" and Permissions.may_set_can_invite?(me, params),
             # Your own agents join right away; people accept.
             "status" => if(invitee.kind == "agent", do: "accepted", else: "pending"),
             "sidebar_position" => sidebar_position
           })
           |> insert_row() do
      accepted = Enum.filter(memberships, &(&1.status == "accepted"))
      users = Tree.bump(%{lists: [list_id], memberships: accepted, users: [invitee.id]})
      %Result{value: membership, changes: [membership], users: users}
    end
  end

  @doc """
  Updates a membership. Who may change what:

    * `status` to "accepted": the invited user, from pending
    * `role`, `can_invite`: an owner or admin, on someone else's membership
      (`Permissions.can_manage?/2`: an admin not on an owner's), to a role
      they may grant (`Permissions.can_grant?/2`: an admin never to owner)
    * `sidebar_position`: the membership's own user

  An agent never has more access than its person: giving it more is refused, and when
  they get less, it does too.
  """
  def update(%User{} = user, id, params) do
    with {:ok, base} <- Params.revision(params),
         {:ok, list_id} <- list_id_for(id) do
      Result.transact(fn ->
        with {:ok, list} <- Lists.locked_live_list(list_id),
             memberships =
               Tree.lock_access([list], statuses: ListMembership.statuses(), extra_list_membership_ids: [id]).list_memberships,
             {:ok, target} <- find_live(memberships, id),
             me = Permissions.membership_for(memberships, user.id),
             :ok <- visible(target, me, user),
             :ok <- Params.check_revision(target, base),
             changes = changed_fields(target, personal_fields(target, user, Map.take(params, ["status", "role", "can_invite", "sidebar_position", "private_folder_id"]))),
             :ok <- allowed_changes(changes, target, me, user),
             # Saved as it was: nothing to write, and nobody to tell.
             :changed <- if(changes == %{}, do: {:unchanged, target}, else: :changed),
             :ok <- Wx.Agents.may_change(target, changes, memberships),
             {:ok, capped} <- agents_to_cap(memberships, target, changes, me),
             :ok <- if(changes["status"] == "accepted", do: Wx.Limits.list(user), else: :ok),
             {:ok, _} <- target |> ListMembership.changeset(changes) |> Wx.UserEmails.forget_invited() |> update_row() do
          if no_longer_manages?(target, changes), do: Wx.InviteLinks.turn_off_after(user, :list_id, target)
          for {agent, access} <- capped, do: Repo.update_all(where(ListMembership, id: ^agent.id), set: Map.to_list(access))
          capped = Enum.map(capped, &elem(&1, 0))

          personal_only? = Map.keys(changes) -- ["sidebar_position", "private_folder_id"] == []

          users =
            if personal_only? do
              Tree.bump(%{memberships: [target]})
            else
              accepted = Enum.filter(memberships, &(&1.status == "accepted"))
              Tree.bump(%{lists: [list_id], memberships: [target | capped] ++ accepted})
            end

          membership = Repo.get!(ListMembership, id)
          %Result{value: membership, changes: [membership | Enum.map(capped, &Repo.get!(ListMembership, &1.id))], users: users}
        else
          {:unchanged, row} -> %Result{value: row}
          error -> error
        end
      end)
    end
  end

  @doc """
  Leave or decline (your own membership), or remove someone (owner, or admin for anyone
  but an owner). Their agents go with them, in the same write.
  """
  def delete(%User{} = user, id, params) do
    with {:ok, base} <- Params.revision(params),
         {:ok, list_id} <- list_id_for(id) do
      Result.transact(fn ->
        with {:ok, list} <- Lists.locked_live_list(list_id),
             memberships =
               Tree.lock_access([list], statuses: ListMembership.statuses(), extra_list_membership_ids: [id]).list_memberships,
             {:ok, target} <- find_live(memberships, id),
             me = Permissions.membership_for(memberships, user.id),
             :ok <- visible(target, me, user),
             :ok <- if(list.is_inbox, do: {:error, :forbidden}, else: :ok),
             :ok <- may_delete(target, me, user),
             {:ok, gone} <- with_agents(memberships, target, me),
             :ok <- Params.check_revision(target, base) do
          # Out with them: they're on it only with their person (`Wx.Agents.memberships_of/2`).
          ids = Enum.map(gone, & &1.id)
          Repo.update_all(where(ListMembership, [m], m.id in ^ids), set: [deleted_at: DateTime.utc_now()])
          heirs = keep_an_owner(memberships, gone)
          # Leaving is your own doing: the link stays.
          if target.user_id != user.id, do: Wx.InviteLinks.turn_off_after(user, :list_id, target)
          accepted = Enum.filter(memberships, &(&1.status == "accepted"))
          users = Tree.bump(%{lists: [list_id], memberships: gone ++ accepted})
          membership = Repo.get!(ListMembership, id)
          %Result{value: membership, changes: [membership | Enum.map(tl(gone) ++ heirs, &Repo.get!(ListMembership, &1.id))], users: users}
        end
      end)
    end
  end

  @role_rank Wx.Permissions.roles() |> Enum.with_index() |> Map.new()

  # For lists and folders alike (`Wx.Folders` uses these too).

  @doc """
  Everyone who goes when `target` does: they, then their agents. Whoever removes them
  must be allowed to remove each (only an owner removes an owner).
  """
  def with_agents(memberships, target, me) do
    agents = Wx.Agents.memberships_of(memberships, target.user_id)
    manageable(agents, target, me, [target | agents])
  end

  @doc "The agents who'd have more access than `target`, their person, after `changes`: each with what it gets instead."
  def agents_to_cap(memberships, target, changes, me) do
    if Map.has_key?(changes, "role") or Map.has_key?(changes, "can_invite") do
      person = %{target | role: changes["role"] || target.role, can_invite: Map.get(changes, "can_invite", target.can_invite)}

      capped =
        for agent <- Wx.Agents.memberships_of(memberships, target.user_id),
            access = Permissions.agent_access(agent, person),
            access != Map.take(agent, [:role, :can_invite]),
            do: {agent, access}

      manageable(Enum.map(capped, &elem(&1, 0)), target, me, capped)
    else
      {:ok, []}
    end
  end

  defp manageable(agents, target, me, result) do
    if (me && me.user_id == target.user_id) or agents == [] or Enum.all?(agents, &Permissions.can_manage?(me, &1)),
      do: {:ok, result},
      else: {:error, :forbidden}
  end

  @doc """
  An owner among those gone (an agent that was one, from before an agent couldn't have
  more access than its person) leaves no owner: the heir is one now. Returns them.
  """
  def keep_an_owner(memberships, gone) do
    left = memberships -- gone
    owner? = &(&1.role == "owner" and &1.status == "accepted" and is_nil(&1.deleted_at))

    with true <- Enum.any?(gone, owner?) and not Enum.any?(left, owner?),
         {:ok, %schema{} = heir} <- heir(left, nil) do
      Repo.update_all(where(schema, id: ^heir.id), set: [role: "owner", can_invite: true])
      [heir]
    else
      _ -> []
    end
  end

  @doc "Who inherits ownership: the longest-standing accepted person, admins first, then editors. Never an agent."
  def heir(memberships, leaving_user_id) do
    ids = Enum.map(memberships, & &1.user_id)
    people = Repo.all(from u in User, where: u.id in ^ids and u.kind == "person", select: u.id)

    memberships
    |> Enum.filter(&(&1.status == "accepted" and is_nil(&1.deleted_at) and &1.user_id != leaving_user_id and &1.user_id in people))
    |> Enum.sort_by(&{Map.get(@role_rank, &1.role, 9), &1.id})
    |> case do
      [heir | _] -> {:ok, heir}
      [] -> {:error, :no_heir}
    end
  end

  @doc "Account deletion: hands a list the user owns to its heir and removes the user's membership."
  def hand_off(%User{} = user, list_id) do
    Result.transact(fn ->
      with {:ok, list} <- Lists.locked_live_list(list_id),
           access = Tree.lock_access([list], statuses: ListMembership.statuses()),
           %ListMembership{} = mine <- Permissions.membership_for(access.list_memberships, user.id),
           {:ok, heir} <- heir(access.list_memberships, user.id) do
        Repo.update_all(where(ListMembership, id: ^heir.id), set: [role: "owner", can_invite: true])
        Repo.update_all(where(ListMembership, id: ^mine.id), set: [deleted_at: DateTime.utc_now()])
        users = Tree.bump_lists([list_id], access, %{memberships: [mine]})
        changes = Enum.map([heir, mine], &Repo.get!(ListMembership, &1.id))
        %Result{value: hd(changes), changes: changes, users: users}
      else
        nil -> {:error, :not_found}
        error -> error
      end
    end)
  end

  # Sidebar placement is personal: other people see a placeholder and send it
  # back with whole-object updates. Ignore it on memberships that aren't yours.
  defp personal_fields(%{user_id: owner}, %{id: me}, params) when owner == me, do: params
  defp personal_fields(_target, _user, params), do: Map.drop(params, ["sidebar_position", "private_folder_id"])

  # Clients send whole objects; only fields whose value differs count as changes.
  defp changed_fields(target, params) do
    params
    |> Enum.reject(fn {key, value} -> Map.get(target, String.to_existing_atom(key)) == value end)
    |> Map.new()
  end

  # Lists in a shared folder are shared through the folder, never directly.
  defp not_in_shared_folder(%{shared_folder_id: nil}, _user), do: :ok

  defp not_in_shared_folder(list, user) do
    if Wx.Sync.Reads.readable_list?(user, list.id), do: {:error, :forbidden}, else: {:error, :not_found}
  end

  defp list_id_for(id) do
    with true <- Wx.UUIDv7.valid?(id),
         list_id when not is_nil(list_id) <-
           ListMembership |> where(id: ^id) |> select([m], m.list_id) |> Repo.one() do
      {:ok, list_id}
    else
      _ -> {:error, :not_found}
    end
  end

  defp find_live(memberships, id) do
    case Enum.find(memberships, &(&1.id == id)) do
      %ListMembership{deleted_at: nil} = m -> {:ok, m}
      _ -> {:error, :not_found}
    end
  end

  # You can see your own membership, and any membership of a list you can read.
  defp visible(target, me, user) do
    if target.user_id == user.id or Permissions.can?(me, :read), do: :ok, else: {:error, :not_found}
  end

  defp allowed_changes(changes, target, me, user) do
    own? = target.user_id == user.id

    ok? =
      Enum.all?(changes, fn
        {"status", "accepted"} -> own? and target.status == "pending"
        {"status", same} -> same == target.status
        {"sidebar_position", _} -> own?
        {"private_folder_id", nil} -> own?
        {"private_folder_id", folder_id} -> own? and own_private_folder?(folder_id, user)
        {"role", role} -> not own? and Permissions.can_manage?(me, target) and Permissions.can_grant?(me, role)
        {"can_invite", _} -> not own? and Permissions.can_manage?(me, target)
      end)

    if ok?, do: :ok, else: {:error, :forbidden}
  end

  defp own_private_folder?(folder_id, user) do
    case Wx.UUIDv7.valid?(folder_id) && Repo.get(Wx.PrivateFolder, folder_id) do
      %Wx.PrivateFolder{user_id: owner, deleted_at: nil} -> owner == user.id
      _ -> false
    end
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
