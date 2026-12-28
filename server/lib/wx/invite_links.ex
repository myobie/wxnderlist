defmodule Wx.InviteLink do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: false}
  @timestamps_opts [type: :utc_datetime_usec, inserted_at: :created_at]
  schema "invite_links" do
    # Looked up by the token's SHA-256; kept encrypted only to show its owner again (Wx.Secrets).
    field :token_hash, :binary
    field :token_secret, :binary
    field :list_id, :binary_id
    field :shared_folder_id, :binary_id
    field :role, :string, default: "editor"
    field :created_by_id, :binary_id
    field :revoked_at, :utc_datetime_usec
    # An invitation emailed to an address with no account: for that address, used once (Wx.InviteLinks.or_email/4).
    field :email, :string
    field :used_at, :utc_datetime_usec
    timestamps()
  end
end

defmodule Wx.InviteLinks do
  @moduledoc """
  Invite links for lists and shared folders, the same for both. An owner or
  admin (`Wx.Permissions`) makes one (editor by default, or commenter or
  viewer), can change its role, turn it off, or replace it (which kills
  the old token). Anyone who opens it signs in, then joins with the link's
  role: the join goes through the normal invite and accept, so sync, history
  and notifications are the usual ones. The link's maker is told by email
  (when offline) and the join is in both people's security logs. No approval
  step, no expiry; a link stops working when its maker no longer manages the
  list or folder (removed, left, or made editor), and is turned off when
  someone who may have a copy loses that access (`turn_off_after/3`).
  """

  import Ecto.Query
  alias Wx.{InviteLink, Repo, User}
  alias Wx.Api.Router

  # How long an emailed invitation works.
  @email_days 30

  # Never admin: a link that leaks shouldn't hand out the right to manage people
  # (WxCore's SharingSheet.linkRoles). Older admin links still join as admin.
  @roles ~w(editor commenter viewer)
  @roles_error "role must be editor, commenter or viewer"

  @doc "The live link for `%{\"list_id\" => id}` or `%{\"shared_folder_id\" => id}` (owners and admins only), or nil."
  def get(%User{} = user, target) do
    with {:ok, kind, id} <- target(target), :ok <- manager(user, kind, id) do
      {:ok, live(kind, id)}
    end
  end

  @doc "Makes a new link for the target, turning off the old one."
  def create(%User{} = user, params) do
    role = Map.get(params, "role", "editor")

    with :ok <- Wx.Guests.full_account(user),
         {:ok, kind, id} <- target(params),
         :ok <- manager(user, kind, id),
         :ok <- shareable(kind, id),
         true <- role in @roles || {:error, {:invalid, @roles_error}} do
      Repo.transaction(fn ->
        revoke_live(kind, id)

        secret = token()

        %InviteLink{id: Wx.UUIDv7.generate(), token_hash: Wx.Secrets.hash(secret), token_secret: Wx.Secrets.encrypt(secret, "invite link"), role: role, created_by_id: user.id}
        |> Map.put(kind, id)
        |> Repo.insert!()
      end)
      |> tap(fn _ -> Wx.Security.record(user, "invite_link_created", %{"title" => title(kind, id)}); tell_managers(kind, id) end)
    end
  end

  @doc "Changes what the shared link gives. An emailed invitation isn't one: its link is for the person emailed only."
  def update_role(%User{} = user, link_id, role) do
    with %InviteLink{revoked_at: nil, email: nil} = link <- Repo.get(InviteLink, link_id) || {:error, :not_found},
         {kind, id} = target_of(link),
         :ok <- manager(user, kind, id),
         true <- role in @roles || {:error, {:invalid, @roles_error}} do
      link |> Ecto.Changeset.change(role: role) |> Repo.update() |> tap(fn _ -> tell_managers(kind, id) end)
    else
      %InviteLink{} -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  Turns the list's or folder's link off in the write that removes `member` (as it was
  before), or makes them less than a manager: they could open it again and be back in.
  Managers are shown the link; anyone else may have joined by it. An agent that isn't
  a manager never had it, and an invitation that was waiting is no reason either.

  Off, not replaced: the copy people were sent stops working either way, and the
  sharing sheet then says so ("People You Invite") until a manager makes a new one.
  Call it inside the write's transaction; the write tells everyone's devices, which
  ask for the link again.
  """
  def turn_off_after(%User{} = by, kind, %{status: "accepted"} = member) do
    id = Map.fetch!(member, kind)

    if Wx.Permissions.can?(member, :manage_members) or match?(%User{kind: "person"}, Repo.get(User, member.user_id)) do
      {off, _} = revoke_live(kind, id)
      if off > 0, do: Wx.Security.record(by, "invite_link_turned_off", %{"title" => title(kind, id)})
    end

    :ok
  end

  def turn_off_after(_by, _kind, _member), do: :ok

  @doc """
  The invitations emailed for a list or folder that nobody has used yet, oldest first, for
  those who can invite (Wx.Permissions :invite): `{:ok, [%{id, email, can_cancel}]}`.
  The one who sent it, owners and admins can cancel it (`revoke/2`).
  """
  def emailed(%User{} = user, target) do
    since = DateTime.add(DateTime.utc_now(), -@email_days * 24 * 60 * 60)

    with {:ok, kind, id} <- target(target),
         true <- user.id in inviters(kind, id) || {:error, :forbidden} do
      manages = user.id in managers(kind, id)

      links =
        Repo.all(
          from l in InviteLink,
            where: field(l, ^kind) == ^id and not is_nil(l.email) and is_nil(l.used_at) and l.created_at > ^since and
                     (is_nil(l.revoked_at) or l.revoked_at == l.created_at),
            order_by: [l.created_at, l.id]
        )

      {:ok, for(l <- links, maker_manages(l, kind, id) == :ok, do: %{id: l.id, email: l.email, can_cancel: manages or l.created_by_id == user.id})}
    end
  end

  @doc "Turns a link off: its token stops working. One that's already off stays off."
  def revoke(%User{} = user, link_id) do
    with %InviteLink{} = link <- Repo.get(InviteLink, link_id) || {:error, :not_found},
         {kind, id} = target_of(link),
         :ok <- if(link.email && link.created_by_id == user.id, do: :ok, else: manager(user, kind, id)),
         {:off, nil} <- {:off, if(link.email && link.revoked_at == link.created_at, do: nil, else: link.revoked_at)} do
      Wx.Security.record(user, "invite_link_turned_off", %{"title" => title(kind, id)})
      link |> Ecto.Changeset.change(revoked_at: DateTime.utc_now()) |> Repo.update() |> tap(fn _ -> if(link.email, do: tell_inviters(kind, id, user), else: tell_managers(kind, id)) end)
    else
      {:off, _at} -> {:ok, nil}
      error -> error
    end
  end

  @doc """
  What a live link is for, without joining: `{:ok, %{kind: "list" | "folder", title}}`
  (the join page asks first), or `{:error, :not_found}`.
  """
  def peek(token) when is_binary(token) do
    hash = Wx.Secrets.hash(token)

    with %InviteLink{} = link <- working(hash) || {:error, :not_found},
         {kind, id} = target_of(link),
         :ok <- maker_manages(link, kind, id) do
      {:ok, %{kind: if(kind == :list_id, do: "list", else: "folder"), title: title(kind, id)}}
    end
  end

  def peek(_token), do: {:error, :not_found}

  @doc """
  An emailed invitation opened by someone signed out: `{:ok, email}` when opening it can make
  the account for the address it went to (it works, nobody has that address yet, and accounts
  are open here: never on a self-hosted server), else `{:error, :not_found}`. Opening the
  email shows the address is theirs, as a sign-in link does.
  """
  def newcomer(token) when is_binary(token) do
    with false <- Wx.SelfHosted.on?(),
         %InviteLink{email: email} = link when is_binary(email) <- working(Wx.Secrets.hash(token)),
         {kind, id} = target_of(link),
         :ok <- maker_manages(link, kind, id),
         nil <- Wx.Accounts.get_user_by_email(email) do
      {:ok, email}
    else
      _ -> {:error, :not_found}
    end
  end

  def newcomer(_token), do: {:error, :not_found}

  @doc """
  Makes that account, signs it in (`device`) and joins, all or nothing:
  `{:ok, %{session: what Wx.SignIn.sign_up/2 gives, joined: %{list_id: id} | %{shared_folder_id: id}}}`.
  The link is locked first, so two clicks make one account.
  """
  def join_as_newcomer(token, opts \\ []) when is_binary(token) do
    Repo.transaction(fn ->
      Repo.one(from l in InviteLink, where: l.token_hash == ^Wx.Secrets.hash(token), lock: "FOR UPDATE")

      with {:ok, email} <- newcomer(token),
           %{user: user} = session <- Wx.SignIn.sign_up(email, device: opts[:device]),
           {:ok, joined} <- join(user, token) do
        %{session: session, joined: joined}
      else
        {:error, reason} -> Repo.rollback(reason)
        _ -> Repo.rollback(:not_found)
      end
    end)
  end

  @doc "Joins by link: `{:ok, %{list_id: id}}` or `{:ok, %{shared_folder_id: id}}` (also when already in)."
  def join(%User{} = user, token) when is_binary(token) do
    hash = Wx.Secrets.hash(token)

    with :ok <- Wx.Guests.full_account(user) do
      with %InviteLink{} = link <- working(hash) || {:error, :not_found},
           {kind, id} = target_of(link),
           :ok <- maker_manages(link, kind, id) do
        if link.email, do: join_once(user, hash), else: join_link(user, link)
      end
    end
  end

  def join(_user, _token), do: {:error, :not_found}

  # An emailed invitation works once: its row is locked, and looked at again, so of two people at
  # the same moment one joins.
  defp join_once(user, hash) do
    Repo.transaction(fn ->
      Repo.one(from l in InviteLink, where: l.token_hash == ^hash, lock: "FOR UPDATE", select: l.id)

      with %InviteLink{} = link <- working(hash) || {:error, :not_found},
           {:ok, joined} <- join_link(user, link) do
        joined
      else
        {:error, status, body} -> Repo.rollback({status, body})
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:error, {status, body}} when is_integer(status) -> {:error, status, body}
      result -> result
    end
  end

  defp join_link(user, link) do
    {kind, id} = target_of(link)
    {schema, path, field} = if kind == :list_id, do: {Wx.ListMembership, "list_memberships", :list_id}, else: {Wx.FolderMembership, "folder_memberships", :shared_folder_id}
    existing = Repo.one(from m in schema, where: field(m, ^field) == ^id and m.user_id == ^user.id and is_nil(m.deleted_at))

    result =
      case existing do
        %{status: "accepted"} -> :ok
        %{status: "pending"} = m -> accept(user, path, m)
        nil ->
          # The invite comes from the link's maker (who still manages it: `maker_manages/3`).
          with %User{} = owner <- Repo.get(User, link.created_by_id) || {:error, :not_found},
               {:ok, %{object: m}} <- Router.call("POST", path, %{"id" => Wx.UUIDv7.generate(), Atom.to_string(kind) => id, "email" => user.email, "role" => link.role}, owner) do
            accept(user, path, m)
          end
      end

    with :ok <- result do
      # An emailed invitation works once (and leaves the sharing sheet's Waiting to Join).
      if link.email do
        link |> Ecto.Changeset.change(used_at: DateTime.utc_now()) |> Repo.update!()
        tell_inviters(kind, id, link.created_by_id)
      end

      if existing == nil or existing.status != "accepted" do
        Wx.Security.record(user, "joined_by_link", %{"title" => title(kind, id)})
        Wx.Security.record(link.created_by_id, "someone_joined_by_link", %{"title" => title(kind, id), "name" => user.name})
        Wx.Notify.joined_by_link(link, user)
      end

      {:ok, %{kind => id}}
    end
  end

  defp accept(user, path, m) do
    case Router.call("PUT", "#{path}/#{m.id}", %{"revision" => m.revision, "status" => "accepted"}, user) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  # ── Helpers ──────────────────────────────────────────────────────────────

  defp target(%{"list_id" => id}) when is_binary(id), do: if(Wx.UUIDv7.valid?(id), do: {:ok, :list_id, id}, else: {:error, :not_found})
  defp target(%{"shared_folder_id" => id}) when is_binary(id), do: if(Wx.UUIDv7.valid?(id), do: {:ok, :shared_folder_id, id}, else: {:error, :not_found})
  defp target(_), do: {:error, {:invalid, "list_id or shared_folder_id is required"}}

  defp target_of(%InviteLink{list_id: nil, shared_folder_id: f}), do: {:shared_folder_id, f}
  defp target_of(%InviteLink{list_id: l}), do: {:list_id, l}

  # A link whose maker no longer manages it doesn't work, so it isn't shown either (make a new one).
  # The list's shared link only: emailed invitations are each someone's own.
  defp live(kind, id) do
    with %InviteLink{} = link <- Repo.one(from l in InviteLink, where: field(l, ^kind) == ^id and is_nil(l.revoked_at) and is_nil(l.email)),
         :ok <- maker_manages(link, kind, id),
         do: link,
         else: (_ -> nil)
  end

  defp revoke_live(kind, id),
    do: Repo.update_all(from(l in InviteLink, where: field(l, ^kind) == ^id and is_nil(l.revoked_at) and is_nil(l.email)), set: [revoked_at: DateTime.utc_now()])

  # The link a token opens: the shared one, or an emailed invitation not used yet and under 30 days old.
  defp working(hash) do
    since = DateTime.add(DateTime.utc_now(), -@email_days * 24 * 60 * 60)

    Repo.one(
      from l in InviteLink,
        where: l.token_hash == ^hash and is_nil(l.revoked_at) and (is_nil(l.email) or (is_nil(l.used_at) and l.created_at > ^since))
    )
  end

  # Who manages the list or folder's members (owners and admins).
  defp managers(kind, id, roles \\ ~w(owner admin))

  defp managers(:list_id, id, roles),
    do: Repo.all(from m in Wx.ListMembership, where: m.list_id == ^id and m.role in ^roles and m.status == "accepted" and is_nil(m.deleted_at), select: m.user_id)

  defp managers(:shared_folder_id, id, roles),
    do: Repo.all(from m in Wx.FolderMembership, where: m.shared_folder_id == ^id and m.role in ^roles and m.status == "accepted" and is_nil(m.deleted_at), select: m.user_id)

  # Who can invite there (Wx.Permissions :invite: owners, admins, and editors allowed to).
  defp inviters(kind, id) do
    schema = if kind == :list_id, do: Wx.ListMembership, else: Wx.FolderMembership
    members = Repo.all(from m in schema, where: field(m, ^kind) == ^id and m.status == "accepted" and is_nil(m.deleted_at))
    for m <- members, Wx.Permissions.can?(m, :invite), do: m.user_id
  end

  # Managers' open pages show the link: a change redraws them (links aren't synced).
  defp tell_managers(kind, id), do: Enum.each(managers(kind, id), &Wx.Api.Broadcast.user_changed/1)

  # Emailed invitations are shown to everyone who can invite: their devices ask again.
  defp tell_inviters(kind, id, also), do: Enum.each(Enum.uniq([user_id(also) | inviters(kind, id)]), &Wx.Api.Broadcast.user_changed/1)
  defp user_id(%User{id: id}), do: id
  defp user_id(id), do: id

  defp manager(user, kind, id), do: if(user.id in managers(kind, id), do: :ok, else: {:error, :forbidden})

  # A link works only while its maker still manages the list or folder: removed, or no
  # longer an owner or admin, their links stop working (they may have kept a copy). (An older
  # link may join as admin.)
  defp maker_manages(%InviteLink{email: nil} = link, kind, id), do: if(link.created_by_id in managers(kind, id), do: :ok, else: {:error, :not_found})
  # An emailed invitation: its inviter may still invite people there (an editor may, as by email).
  defp maker_manages(link, kind, id), do: if(link.created_by_id in managers(kind, id, ~w(owner admin editor)), do: :ok, else: {:error, :not_found})

  # A list in a shared folder is shared through the folder; the Inbox isn't shared.
  defp shareable(:list_id, id) do
    case Repo.get(Wx.List, id) do
      %Wx.List{deleted_at: nil, is_inbox: false, shared_folder_id: nil} -> :ok
      %Wx.List{deleted_at: nil} -> {:error, :forbidden}
      _ -> {:error, :not_found}
    end
  end

  defp shareable(:shared_folder_id, id), do: if(Repo.exists?(from f in Wx.SharedFolder, where: f.id == ^id and is_nil(f.deleted_at)), do: :ok, else: {:error, :not_found})

  defp title(:list_id, id), do: (Repo.get(Wx.List, id) || %{title: "a list"}).title
  defp title(:shared_folder_id, id), do: (Repo.get(Wx.SharedFolder, id) || %{title: "a folder"}).title

  defp token, do: :crypto.strong_rand_bytes(18) |> Base.url_encode64(padding: false)

  @doc """
  An invite to an address with no account (`{:error, {:no_account, why}}` from the invite,
  `Wx.SelfHosted.nobody/2`) becomes an invitation emailed to it: a link of its own, used once,
  for #{@email_days} days, with the role asked for. Anything else passes through. At most
  `emailed_invitations_per_day` from one person and `emailed_invitations_per_address_per_day`
  to one address (docs/limits.md). Someone who blocked the inviter (`why` is `:blocked`) gets the
  same answer and no email. `{:ok, {:emailed, email}}`.
  """
  def or_email({:error, {:no_account, why}}, %User{} = inviter, kind, params) do
    email = Wx.UserEmails.invited(params) || ""
    id = Map.get(params, Atom.to_string(kind))
    role = Map.get(params, "role", "editor")
    since = DateTime.add(DateTime.utc_now(), -24 * 60 * 60)
    sent_by = Repo.aggregate(from(l in InviteLink, where: l.created_by_id == ^inviter.id and not is_nil(l.email) and l.created_at > ^since), :count)
    sent_to = Repo.aggregate(from(l in InviteLink, where: l.email == ^email and l.created_at > ^since), :count)

    with true <- Regex.match?(~r/^[^@\s]+@[^@\s]+\.[^@\s]+$/, email) || {:error, {:invalid, "That isn't an email address."}},
         :ok <- Wx.Limits.check(:emailed_invitations_per_day, sent_by, "You've emailed many invitations today; try again tomorrow, or send the invite link"),
         :ok <- Wx.Limits.check(:emailed_invitations_per_address_per_day, sent_to, "#{email} was invited several times today; try again tomorrow") do
      secret = token()
      now = DateTime.utc_now()

      # Blocked: off from the start and never sent, but listed as waiting like any other (a
      # revoked_at the same as created_at), so the inviter can't tell (`emailed/2`).
      link =
        %InviteLink{id: Wx.UUIDv7.generate(), token_hash: Wx.Secrets.hash(secret), token_secret: Wx.Secrets.encrypt(secret, "invite link"), role: role,
                    created_by_id: inviter.id, email: email, created_at: now, updated_at: now, revoked_at: if(why == :blocked, do: now)}
        |> Map.put(kind, id)
        |> Repo.insert!()

      tell_inviters(kind, id, inviter)

      if why != :blocked do
        Wx.Security.record(inviter, "invitation_emailed", %{"title" => title(kind, id), "email" => email})
        Wx.Notify.emailed_invitation(link)
      end

      {:ok, {:emailed, email}}
    end
  end

  def or_email(result, _inviter, _kind, _params), do: result

  @doc "An emailed invitation's link, for its email (nil once it's used, off or its secret unreadable)."
  def emailed_url(%InviteLink{used_at: nil, revoked_at: nil, token_secret: secret}) do
    case Wx.Secrets.decrypt(secret, "invite link") do
      {:ok, token} -> Wx.Emails.url("/join/" <> token)
      _ -> nil
    end
  end

  def emailed_url(_link), do: nil

  def json(nil), do: nil

  # An emailed invitation's link proves the address is theirs, so nobody is shown it.
  def json(%InviteLink{email: email} = l) when is_binary(email),
    do: %{id: l.id, role: l.role, list_id: l.list_id, shared_folder_id: l.shared_folder_id, token: nil, url: nil}

  def json(%InviteLink{} = l) do
    # Only owners and admins are shown a link (get/2 checks); if the server's secret changed, the link can't be shown.
    token = case Wx.Secrets.decrypt(l.token_secret, "invite link") do
      {:ok, token} -> token
      {:error, _} -> nil
    end

    %{id: l.id, role: l.role, list_id: l.list_id, shared_folder_id: l.shared_folder_id, token: token, url: token && Wx.Emails.url("/join/" <> token)}
  end
end
