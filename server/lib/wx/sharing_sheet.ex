defmodule Wx.SharingSheet do
  @moduledoc """
  What the sharing sheet shows, on every client (WxCore's `SharingSheet` is the
  same rule; both pass `fixtures/sharing_sheet.json`). The web draws this and
  nothing else.

  Two groups: the people (everyone on it, agents and waiting invitations too,
  then Invite People) and the link (owners and admins only). The bottom bar has
  Stop sharing… for an owner, Leave… for anyone else.

  A member is a map: `id`, `user_id`, `name`, `role`, `can_invite`, `accepted`,
  `is_agent`, and for an agent `agent_owner_id` and `agent_owner_name`.
  """

  alias Wx.Permissions

  @link_roles ~w(editor commenter viewer)
  @choosable ~w(admin editor commenter viewer)
  @for_agents ~w(editor commenter viewer)

  @doc "The roles an invite link can join with (never admin: a leaked link shouldn't hand out managing people)."
  def link_roles, do: @link_roles

  @doc """
  The sheet for `me` (a user id). Options: `has_link` (a live invite link), `through_folder` (a list in a
  shared folder: `members` are the folder's, shown read-only).
  """
  def make(me, subject, members, opts \\ []) when subject in [:list, :folder] do
    through_folder = Keyword.get(opts, :through_folder, false)
    mine = Enum.find(members, &(&1.user_id == me))
    my = if mine && mine.accepted, do: as_membership(mine), else: nil
    can_invite = not through_folder and Permissions.can?(my, :invite)
    can_manage = not through_folder and Permissions.can?(my, :manage_members)
    can_add_agent = not through_folder and Permissions.can?(my, :write_tasks)
    grantable = if my, do: Enum.filter(@choosable, &Permissions.can_grant?(my, &1)), else: []

    rows =
      members
      |> sorted()
      |> Enum.map(fn m ->
        me? = m.user_id == me
        may_manage = can_manage and not me? and Permissions.can_manage?(my, as_membership(m))
        roles = if may_manage, do: grantable, else: []
        roles = if m.is_agent, do: Enum.filter(roles, &(&1 in @for_agents)), else: roles
        # A role I can't give (an admin's agent seen by an admin) still shows checked.
        roles = if roles != [] and m.role not in roles, do: [m.role | roles], else: roles

        %{id: m.id, user_id: m.user_id, name: m.name, detail: detail(m, me), role: m.role, is_me: me?,
          is_agent: m.is_agent, is_pending: not m.accepted, roles: roles,
          # Your own agent is yours to take off, whatever your role.
          removable: may_manage or (my != nil and not through_folder and m.is_agent and Map.get(m, :agent_owner_id) == me)}
      end)

    others = Enum.any?(members, &(&1.user_id != me))

    ending =
      cond do
        through_folder or is_nil(mine) or not mine.accepted -> nil
        mine.role == "owner" -> if(others or Keyword.get(opts, :has_link, false), do: :stop_sharing, else: nil)
        true -> {:leave, mine.id}
      end

    adding =
      cond do
        can_invite -> :people
        true -> :none
      end

    %{
      subject: subject,
      title: if(can_invite or can_manage, do: "Share", else: "Sharing"),
      heading: heading(rows),
      rows: rows,
      adding: adding,
      # Anyone who can edit may add an agent of their own.
      agents: can_add_agent,
      note: if(can_invite or through_folder or is_nil(my), do: nil, else: who_invites(members, me)),
      grantable: if(can_invite, do: grantable, else: []),
      manages_link: can_manage,
      ending: ending,
      through_folder: through_folder
    }
  end

  defp heading([]), do: "Only You"
  defp heading([%{is_me: true}]), do: "Only You"
  defp heading(rows), do: "#{length(rows)} People"

  defp as_membership(m), do: %{role: m.role, can_invite: m.can_invite, status: if(m.accepted, do: "accepted", else: "pending"), deleted_at: nil}

  @doc "Owner first, then people by name, then agents, then invitations waiting."
  def sorted(members) do
    Enum.sort_by(members, fn m ->
      rank = cond do
        m.role == "owner" -> 0
        not m.accepted -> 3
        m.is_agent -> 2
        true -> 1
      end

      {rank, String.downcase(m.name), m.id}
    end)
  end

  defp detail(m, me) do
    role = role_title(m.role)

    cond do
      not m.accepted -> "Invitation sent · #{role}"
      m.is_agent -> "#{whose(m, me)} · #{role}"
      true -> role
    end
  end

  defp whose(%{agent_owner_id: me}, me), do: "Your agent"

  defp whose(m, _me) do
    case (Map.get(m, :agent_owner_name) || "") |> String.split(" ", trim: true) do
      [first | _] -> "#{first}'s agent"
      [] -> "Agent"
    end
  end

  defp who_invites(members, me) do
    names =
      members
      |> sorted()
      |> Enum.filter(&(not &1.is_agent and &1.user_id != me and Permissions.can?(as_membership(&1), :invite)))
      |> Enum.map(& &1.name)

    case names do
      [] -> nil
      [a] -> "Only #{a} can invite people."
      [a, b] -> "Only #{a} and #{b} can invite people."
      [a, b | rest] -> "Only #{a}, #{b} and #{length(rest)} #{if length(rest) == 1, do: "other", else: "others"} can invite people."
    end
  end

  @doc "What a role says beside a name: \"Can edit and invite\", \"Can view\"."
  def role_title("owner"), do: "Owner"
  def role_title("admin"), do: "Can edit and invite"
  def role_title("editor"), do: "Can edit"
  def role_title("commenter"), do: "Can comment"
  def role_title("viewer"), do: "Can view"
  def role_title(other), do: other

  @doc "A role as a menu item says it."
  def menu_title("admin"), do: "Can edit and invite"
  def menu_title(role), do: role_title(role)

  @doc "A role as \"People who join can\" and \"They can\" say it: \"Edit\", \"View\"."
  def verb("admin"), do: "Edit and invite"
  def verb("editor"), do: "Edit"
  def verb("commenter"), do: "Comment"
  def verb("viewer"), do: "View"
  def verb(other), do: other

  @doc "Stop sharing's confirmation: who loses access, the link, and that what they added stays."
  def stop_sharing_message(sheet, has_link) do
    names = for r <- sheet.rows, not r.is_me, do: r.name

    who =
      case names do
        [] -> ""
        [a] -> "#{a} loses access"
        [a, b] -> "#{a} and #{b} lose access"
        list when length(list) <= 4 -> Enum.join(Enum.drop(list, -1), ", ") <> " and #{List.last(list)} lose access"
        list -> "#{Enum.join(Enum.take(list, 3), ", ")} and #{length(list) - 3} others lose access"
      end

    link =
      cond do
        has_link and who == "" -> "The invite link stops working."
        has_link -> ", and the invite link stops working."
        who == "" -> ""
        true -> "."
      end

    kept = if sheet.subject == :folder, do: " What they added stays in its lists.", else: " What they added stays in the list."
    who <> link <> kept
  end

  @doc "A sheet member from a list or folder membership and the users by id (with agents' owners)."
  def member(m, users) do
    user = users[m.user_id]
    agent? = match?(%{kind: "agent"}, user)
    owner_id = agent? && user.owner_id

    %{
      id: m.id,
      user_id: m.user_id,
      name: (user && user.name) || "Someone",
      role: m.role,
      can_invite: m.can_invite,
      accepted: m.status == "accepted",
      is_agent: agent?,
      agent_owner_id: owner_id || nil,
      agent_owner_name: (owner_id && users[owner_id] && users[owner_id].name) || nil
    }
  end
end
