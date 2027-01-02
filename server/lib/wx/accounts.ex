defmodule Wx.Accounts do
  @moduledoc """
  Users, their roots and inboxes, and API tokens.

  Signing in is `Wx.SignIn` (email codes) and `Wx.AppleAuth`; `dev_sign_in/2`
  is for development and tests only.
  """

  import Ecto.Query
  import Wx.Sync.Reads, only: [folder_memberships_for_user: 1, memberships_for_user: 1, private_folders: 1]
  alias Wx.{ApiToken, ListMembership, Repo, Root, User, UUIDv7}
  alias Wx.Sync.{Params, Result, Tree}

  @doc """
  Creates a user with their root, Inbox, and owner membership of the Inbox. Every account is
  made here. On a self-hosted server only `by: :admin` (`Wx.People.add/4`), `by: :provider` (its own
  OIDC provider, for someone in the allowed group: `Wx.OIDC`) and `by: :agent` (someone's agent) are
  let in; anything else is `{:error, :closed}`.
  """
  def create_user(attrs, opts \\ []) do
    with :ok <- if(Wx.SelfHosted.on?() and opts[:by] not in [:admin, :provider, :agent], do: {:error, :closed}, else: :ok),
         {:ok, user} = ok <- insert_user(attrs) do
      :telemetry.execute([:wx, :accounts, :created], %{count: 1}, %{kind: account_kind(user)})
      ok
    end
  end

  @doc """
  What an account is, for metrics: `"agent"`, `"guest"` (Wx.Guests) or `"person"`. Agents are made
  as ordinary users and marked afterwards, so their stand-in address says it too.
  """
  def account_kind(%User{kind: "agent"}), do: "agent"

  def account_kind(%User{email: email} = user) do
    cond do
      Wx.Guests.guest?(user) -> "guest"
      is_binary(email) and String.ends_with?(email, "@agents.wxnderlist.invalid") -> "agent"
      true -> "person"
    end
  end

  @doc "Accounts not deleted, by `account_kind/1`: `%{\"person\" => n, \"agent\" => n, \"guest\" => n}` (one query)."
  def counts do
    guests = "%" <> Wx.Guests.domain()

    from(u in User,
      where: is_nil(u.deleted_at),
      group_by: 1,
      select:
        {fragment("CASE WHEN ? = 'agent' OR ? LIKE '%@agents.wxnderlist.invalid' THEN 'agent' WHEN ? LIKE ? THEN 'guest' ELSE 'person' END", u.kind, u.email, u.email, ^guests),
         count()}
    )
    |> Repo.all()
    |> Map.new()
    |> then(&Map.merge(%{"person" => 0, "agent" => 0, "guest" => 0}, &1))
  end

  defp insert_user(attrs) do
    Repo.transaction(fn ->
      root = Repo.insert!(%Root{id: UUIDv7.generate()})
      user_id = UUIDv7.generate()

      user =
        %User{id: user_id, root_id: root.id}
        |> User.changeset(attrs)
        |> Repo.insert()
        |> case do
          {:ok, user} -> user
          {:error, changeset} -> Repo.rollback(changeset)
        end

      inbox =
        Repo.insert!(%Wx.List{
          id: UUIDv7.generate(),
          title: "Inbox",
          position: "a0",
          is_inbox: true,
          created_by_id: user.id
        })

      Repo.insert!(%ListMembership{
        id: UUIDv7.generate(),
        user_id: user.id,
        list_id: inbox.id,
        role: "owner",
        status: "accepted",
        sidebar_position: "a0",
        created_by_id: user.id
      })

      user
    end)
  end

  @doc """
  Renames the user, or one of the user's agents. Co-members show the name
  too, so this bumps every list and shared folder the user belongs to, which
  reaches every co-member's root.
  """
  def update_profile(%User{} = me, id, params, owner_only \\ []) do
    with {:ok, user} <- if(id == me.id, do: {:ok, me}, else: Wx.Agents.owned(me, id)),
         {:ok, base} <- Params.revision(params) do
      Result.transact(fn ->
        # Invited counts: whoever invited them shows their name too.
        list_ids =
          ListMembership
          |> where([m], m.user_id == ^user.id and is_nil(m.deleted_at))
          |> select([m], m.list_id)
          |> Repo.all()

        folder_ids =
          Wx.FolderMembership
          |> where([m], m.user_id == ^user.id and is_nil(m.deleted_at))
          |> select([m], m.shared_folder_id)
          |> Repo.all()

        lists = Tree.lock_lists(list_ids) |> Enum.filter(&is_nil(&1.deleted_at))
        access = Tree.lock_access(lists, folder_ids: folder_ids)
        current = Repo.get!(User, user.id)

        with :ok <- Params.check_revision(current, base),
             :ok <- avatar_uploaded(params),
             :ok <- agent_color_allowed(current, params),
             changeset = current |> User.changeset(Map.take(params, ["name", "avatar_key"])) |> agent_color(params) |> Ecto.Changeset.change(owner_only),
             # Nothing changed: no write, no bumps for everyone they share with.
             :changed <- if(changeset.valid? and changeset.changes == %{}, do: {:unchanged, current}, else: :changed),
             {:ok, _} <- update_row(changeset) do
          old_avatar(current, params)
          if key = params["avatar_key"], do: Wx.Storage.Deletions.keep(key)

          users =
            Tree.bump_lists(Enum.map(lists, & &1.id), access, %{shared_folders: folder_ids, users: [user.id]})

          user = Repo.get!(User, user.id)
          %Result{value: user, changes: [user], users: users}
        else
          {:unchanged, user} -> %Result{value: user, changes: [], users: []}
          error -> error
        end
      end)
      |> tap(fn _ -> Wx.People.changed() end)
    end
  end

  # An agent's colour (Wx.AgentColors): one of the keys, on agents only.
  defp agent_color_allowed(_user, params) when not is_map_key(params, "agent_color"), do: :ok
  defp agent_color_allowed(%User{kind: "agent"}, %{"agent_color" => key}) when is_binary(key) or is_nil(key),
    do: if(is_nil(key) or Wx.AgentColors.valid?(key), do: :ok, else: {:error, {:invalid, "agent_color is one of #{Enum.join(Wx.AgentColors.order(), ", ")}"}})
  defp agent_color_allowed(_user, _params), do: {:error, {:invalid, "Only an agent has a colour."}}

  defp agent_color(changeset, %{"agent_color" => key}), do: Ecto.Changeset.put_change(changeset, :agent_color, key)
  defp agent_color(changeset, _params), do: changeset

  @doc """
  Deletes an account. Rules:

    * shared folders and lists the user owns go to their heir (the
      longest-standing accepted member, editors first); with nobody else on
      them they're deleted
    * every other membership is removed (the user leaves), private folders
      and the Inbox are deleted
    * the user is soft-deleted (their name stays on what they wrote), the
      email is freed for a new account, and every token is revoked

  Each step is its own transaction through the normal write paths, so
  co-members get the usual live updates and a failure part-way can simply be
  retried (finished steps don't repeat).
  """
  def delete_account(%User{} = user) do
    # A self-hosted server's only admin stays (Wx.People).
    with :ok <- Wx.People.step_down(user), do: delete_everything(user)
  end

  defp delete_everything(user) do
    # An agent that couldn't be deleted (something changed meanwhile) stops it here: asked again, it carries on.
    with nil <- Wx.Agents.list(user) |> Enum.map(&delete_account/1) |> Enum.find(&match?({:error, _}, &1)), do: delete_person(user)
  end

  defp delete_person(user) do
    # Apple's rule: the Apple sign-in is revoked with the account (Wx.AppleTokens).
    Wx.AppleTokens.revoke(user)

    # History records who did each step (Wx.Sync.Result reads the acting user from the
    # process): it's the person leaving, not whoever this process last acted for.
    previous_actor = Process.put(:wx_actor, user)

    try do
      delete_account_steps(user)
    after
      if previous_actor, do: Process.put(:wx_actor, previous_actor), else: Process.delete(:wx_actor)
    end
  end

  defp delete_account_steps(user) do
    steps =
      Enum.map(folder_memberships_for_user(user), fn m ->
        cond do
          m.role == "owner" and m.status == "accepted" ->
            with {:error, :no_heir} <- Wx.Folders.hand_off(user, m.shared_folder_id) do
              folder = Repo.get!(Wx.SharedFolder, m.shared_folder_id)
              Wx.Folders.delete_shared(user, folder.id, %{"revision" => folder.revision})
            end

          true ->
            Wx.Folders.delete_membership(user, m.id, %{"revision" => m.revision})
        end
      end) ++
        Enum.map(memberships_for_user(user), fn m ->
          list = Repo.get!(Wx.List, m.list_id)

          cond do
            not is_nil(list.deleted_at) -> :ok
            list.is_inbox ->
              result = delete_inbox(list)
              Wx.History.forget_list(list.id)
              result

            m.role == "owner" and m.status == "accepted" ->
              with {:error, :no_heir} <- Wx.Memberships.hand_off(user, list.id) do
                # Nobody to hand it to: the list goes, and so does its history.
                result = Wx.Lists.delete(user, list.id, %{"revision" => list.revision})
                Wx.History.forget_list(list.id)
                result
              end

            true ->
              Wx.Memberships.delete(user, m.id, %{"revision" => m.revision})
          end
        end) ++
        Enum.map(private_folders(user), &Wx.Folders.delete_private(user, &1.id, %{"revision" => &1.revision}))

    # Blocks: the account's own, and other people's of it (Wx.Blocks).
    steps = steps ++ [Wx.Blocks.forget_account(user.id)]
    for {:ok, %Result{} = result} <- steps, do: Wx.Api.Broadcast.changes(result)

    case Enum.find(steps, &match?({:error, _}, &1)) do
      nil ->
        {:ok, hashes} =
          Repo.transaction(fn ->
            now = DateTime.utc_now()
            for schema <- [ListMembership, Wx.FolderMembership], do: Repo.update_all(from(m in schema, where: m.user_id == ^user.id and not is_nil(m.invited_email)), set: [invited_email: nil])
            # The name stays, so shared lists' history still says who did what; the
            # email, picture and Apple sign-in go (signing in with Apple again starts fresh).
            Repo.update_all(where(User, id: ^user.id),
              set: [deleted_at: now, email: "deleted-#{user.id}@deleted.invalid", avatar_key: nil, apple_sub: nil, oidc_issuer: nil, oidc_sub: nil]
            )
            hashes = Repo.all(from t in Wx.ApiToken, where: t.user_id == ^user.id, select: t.token_hash)
            Repo.delete_all(where(Wx.ApiToken, user_id: ^user.id))
            # Revoke pending codes and complete refresh families at account deletion.
            Repo.delete_all(from g in Wx.MCP.Grant, where: g.owner_id == ^user.id or g.actor_id == ^user.id)
            Wx.UserEmails.delete_all(user.id)
            Repo.delete_all(where(Wx.Security.Event, user_id: ^user.id))
            Tree.bump(%{users: [user.id]})
            Wx.Storage.Deletions.later([user.avatar_key])
            hashes
          end)

        # Devices are cut off once the deletion is saved (not from inside the transaction),
        # half a second later, so the device that asked hears "deleted" before its socket
        # closes. The tokens are already gone: nothing new can connect in the meantime.
        if user.avatar_key, do: Wx.Storage.Deletions.run([user.avatar_key])

        Task.start(fn ->
          Process.sleep(500)
          Enum.each(hashes, &WxWeb.UserSocket.disconnect_token_hash/1)
        end)
        :ok

      error ->
        error
    end
  end

  # The Inbox is private and can't be deleted through Lists.delete.
  defp delete_inbox(list) do
    Result.transact(fn ->
      [list] = Tree.lock_lists([list.id])
      access = Tree.lock_access([list], statuses: ListMembership.statuses())
      now = DateTime.utc_now()
      Repo.update_all(where(Wx.List, id: ^list.id), set: [deleted_at: now])
      ids = Enum.map(access.list_memberships, & &1.id)
      Repo.update_all(where(ListMembership, [m], m.id in ^ids), set: [deleted_at: now])
      users = Tree.bump_lists([list.id], access, %{memberships: access.list_memberships})
      %Result{value: Repo.get!(Wx.List, list.id), changes: [], users: users}
    end)
  end

  @avatar_bytes 10_000_000
  @doc "The biggest profile picture, in bytes."
  def avatar_bytes, do: @avatar_bytes
  defp too_big, do: "A picture can be up to #{div(@avatar_bytes, 1_000_000)} MB."

  # The picture is there, and no bigger than a picture can be.
  defp avatar_uploaded(%{"avatar_key" => key}) when is_binary(key) do
    case Wx.Storage.size(key) do
      {:ok, size} when size <= @avatar_bytes -> :ok
      {:ok, _} -> {:error, {:invalid, too_big()}}
      _ -> {:error, {:invalid, "the picture hasn't finished uploading"}}
    end
  end

  defp avatar_uploaded(_), do: :ok

  # A new picture (or none) replaces the old one: its bytes go, written down in this
  # transaction and deleted by the nightly sweep (Wx.Storage.Deletions, Wx.DeletedAtSweeper).
  defp old_avatar(%User{avatar_key: old}, %{"avatar_key" => new}) when is_binary(old) and old != new, do: Wx.Storage.Deletions.later([old])
  defp old_avatar(_user, _params), do: :ok

  @doc """
  A signed URL to upload a new profile picture to; set `avatar_key` on the profile after.
  `byte_size` is the picture's size: the URL takes exactly that many bytes, for 15 minutes
  (`Wx.Storage.upload_url/3`), and they count toward the day's uploads (Wx.Rates).
  An upload that isn't a picture within two days is deleted (`Wx.Storage.Deletions`).
  """
  def avatar_upload(%User{} = user, id, content_type, byte_size) do
    cond do
      id != user.id -> {:error, :not_found}
      not (is_binary(content_type) and String.starts_with?(content_type, "image/")) -> {:error, {:invalid, "a picture must be an image"}}
      not (is_integer(byte_size) and byte_size > 0) -> {:error, {:invalid, "byte_size is the picture's size in bytes (a whole number)"}}
      byte_size > @avatar_bytes -> {:error, {:invalid, too_big()}}
      true ->
        with :ok <- Wx.Storage.check_running() do
          key = "avatars/#{user.id}/#{UUIDv7.generate()}"
          :ok = Wx.Storage.Deletions.later([key], DateTime.add(DateTime.utc_now(), 2, :day))
          {:ok, url} = Wx.Storage.upload_url(key, content_type, byte_size)
          {:ok, %{key: key, upload_url: url}}
        end
    end
  end

  @doc "A signed URL for someone's picture, if you can see them."
  def avatar_url(%User{} = viewer, id) do
    with true <- Wx.UUIDv7.valid?(id) || {:error, :not_found},
         [%User{avatar_key: key, name: name}] when is_binary(key) <- Wx.Sync.Reads.users_by_ids(viewer, [id]) do
      {:ok, url} = Wx.Storage.download_url(key, "#{name}.jpg")
      {:ok, %{url: url}}
    else
      _ -> {:error, :not_found}
    end
  end

  defp update_row(changeset) do
    case Repo.update(changeset) do
      {:ok, row} -> {:ok, row}
      {:error, cs} -> {:error, {:invalid, cs}}
    end
  end

  @doc "The account with this email: its main one, or one of its others (Wx.UserEmails)."
  def get_user_by_email(email) when is_binary(email) do
    User |> where([u], fragment("lower(?)", u.email) == ^String.downcase(email)) |> Repo.one() || Wx.UserEmails.owner(email)
  end

  @doc "Development sign-in: find or create the user, then issue a token."
  def dev_sign_in(email, name \\ nil) do
    found =
      case get_user_by_email(email) do
        nil -> create_user(%{email: email, name: name || default_name(email)})
        user -> {:ok, user}
      end

    with {:ok, user} <- found, do: {:ok, user, issue_token(user)}
  end

  @doc "Issues a new random token for the user. Only its hash is stored."
  def issue_token(%User{id: user_id}, device_name \\ nil) do
    token = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

    Repo.insert!(%ApiToken{
      id: UUIDv7.generate(),
      user_id: user_id,
      token_hash: hash(token),
      name: Wx.Security.device_name(device_name)
    })

    token
  end

  @doc """
  Says which device a new token is on: `device_id` is the random id the app keeps
  (a UUID; anything else is ignored). The same person's last sign-in there ends, so a device
  is in their list once. Called once the sign-in is made: the old one ends only when there's
  a new one. A sign-in with no id (a browser, an older app, `wx`, an agent) stays as it is.
  """
  def put_device(token, device_id) when is_binary(token) and is_binary(device_id) do
    with {:ok, device_id} <- Ecto.UUID.cast(device_id),
         %ApiToken{user_id: user_id} <- Repo.one(from t in ApiToken, where: t.token_hash == ^hash(token)) do
      {:ok, replaced} =
        Repo.transaction(fn ->
          # One at a time for a person: two sign-ins from one device at once leave one.
          Repo.one(from u in User, where: u.id == ^user_id, select: u.id, lock: "FOR NO KEY UPDATE")
          last = from t in ApiToken, where: t.user_id == ^user_id and t.device_id == ^device_id and t.token_hash != ^hash(token), select: t.token_hash
          {_, replaced} = Repo.delete_all(last)
          Repo.update_all(where(ApiToken, token_hash: ^hash(token)), set: [device_id: device_id])
          replaced
        end)

      Enum.each(replaced, &WxWeb.UserSocket.disconnect_token_hash/1)
      # Open Settings pages ask for the devices again.
      if replaced != [], do: Wx.Api.Broadcast.user_changed(user_id)
      if replaced != [], do: Wx.People.changed()
    end

    :ok
  end

  def put_device(_token, _device_id), do: :ok

  @doc "Signs a device out: its token stops working."
  def revoke_token(token) when is_binary(token) do
    row = Repo.one(from t in ApiToken, where: t.token_hash == ^hash(token))
    Repo.delete_all(where(ApiToken, token_hash: ^hash(token)))
    # Recorded once it's gone: open Settings pages ask for the devices again at this.
    if row, do: Wx.Security.record(row.user_id, :signed_out, device: row.name)
    WxWeb.UserSocket.disconnect_token(token)
    :ok
  end

  @doc "Records that a token was used (on socket connect, not every request)."
  def touch_token(token) when is_binary(token) do
    Repo.update_all(where(ApiToken, token_hash: ^hash(token)), set: [last_used_at: DateTime.utc_now()])
    :ok
  end

  @doc "The same, by the token's hash (as its socket closes: when it was last here)."
  def touch_token_hash(hash) when is_binary(hash) do
    Repo.update_all(where(ApiToken, token_hash: ^hash), set: [last_used_at: DateTime.utc_now()])
    :ok
  end

  @doc "The user a token belongs to, or nil."
  def user_for_token(token) when is_binary(token) do
    cutoff = Wx.Security.cutoff()

    result =
      from(u in User, as: :user)
      |> join(:inner, [u], t in ApiToken, on: t.user_id == u.id)
      |> where([_u, t], t.token_hash == ^hash(token))
      |> where([_u, t], coalesce(t.last_used_at, t.created_at) > ^cutoff)
      |> where([u], is_nil(u.deleted_at))
      # An agent goes with its person (delete_account/1), even if its own deletion failed.
      |> where([u], is_nil(u.owner_id) or exists(from(o in User, where: o.id == parent_as(:user).owner_id and is_nil(o.deleted_at))))
      |> select([u, t], {u, t.id, t.last_used_at})
      |> Repo.one()

    case result do
      {user, token_id, last_used} ->
        # Keep "last used" roughly current without writing on every request.
        if is_nil(last_used) or DateTime.diff(DateTime.utc_now(), last_used) > 86_400 do
          Repo.update_all(where(ApiToken, id: ^token_id), set: [last_used_at: DateTime.utc_now()])
        end

        user

      nil ->
        nil
    end
  end

  def user_for_token(_), do: nil

  @doc "What's kept of a token."
  def hash_token(token), do: hash(token)
  defp hash(token), do: :crypto.hash(:sha256, token)

  defp default_name(email), do: email |> String.split("@") |> hd()
end
