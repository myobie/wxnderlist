defmodule Wx.People do
  @moduledoc """
  The people on a self-hosted server (Wx.SelfHosted; docs/self-hosting.md, People): adding
  and removing them, sign-in links, and who's an admin. Nothing here works on any other server.

  `by` says who's asking: `:command_line` (`Wx.Release.people/1`), or an admin. An admin has
  to be a person signed in on the web: only a LiveView that came from a browser session
  says so (`put_web_session/0`), so an app's token, an assistant or an agent acting as an
  admin is refused. Being an admin is read from the database each time.

  There's always an admin once there is one: the last can't be made a member, removed, or
  delete their account. Changes of admins lock every admin's row first (by id), so two at
  once can't leave none.

  Admins never see what's in anyone's lists here. A sign-in link does let whoever opens it
  into that person's account, so each one is in the person's security log.
  """

  import Ecto.Query
  alias Wx.{Accounts, ApiToken, Repo, SelfHosted, User, UserEmail}

  @page_size 50
  @max 10_000
  @only_admin "This server needs an admin. Make someone else an admin first."

  def page_size, do: @page_size
  def max, do: @max
  def topic, do: "people"

  # ── Who may ──────────────────────────────────────────────────────────────

  @doc "Whether this person is an admin now."
  def admin?(%User{id: id}), do: SelfHosted.on?() and Repo.exists?(from u in admins(), where: u.id == ^id)
  def admin?(_), do: false

  @doc "Whether the server has an admin yet."
  def any_admin?, do: Repo.exists?(admins())

  defp admins, do: from(u in User, where: u.server_admin and u.kind == "person" and is_nil(u.deleted_at))

  @doc "Marks this process as a page of someone signed in on the web (`WxWeb.Auth`)."
  def put_web_session, do: Process.put(:wx_web_session, true)
  def web_session?, do: Process.get(:wx_web_session) == true

  defp allowed(:command_line), do: if(SelfHosted.on?(), do: :ok, else: {:error, :forbidden})
  defp allowed(%User{} = by), do: if(web_session?() and admin?(by), do: :ok, else: {:error, :forbidden})

  @doc """
  Whether `user` may get a code for another device here. An admin only gets one on the web:
  otherwise an app's token could get a code, sign in on the web with it, and manage people.
  """
  def may_get_code(%User{} = user) do
    if not web_session?() and admin?(user),
      do: {:error, {:invalid, "You're an admin of this server. Get the code on the web, in Settings ▸ Account."}},
      else: :ok
  end

  # ── Seeing them ──────────────────────────────────────────────────────────

  @doc """
  A page of people, by name: `%{people, total, page, pages}`. `search:` matches a name or any of
  their emails. Each is `%{id, name, email, avatar_key, kind, admin, last_active, bytes, devices}`
  (`email` is nil for a guest from before).
  """
  def list(by, opts \\ []) do
    with :ok <- allowed(by) do
      query = search(people(), opts[:search])
      total = Repo.aggregate(query, :count)
      pages = max(div(total + @page_size - 1, @page_size), 1)
      page = (opts[:page] || 1) |> max(1) |> min(pages)
      users = Repo.all(from u in query, order_by: [fragment("lower(?)", u.name), u.id], limit: @page_size, offset: ^((page - 1) * @page_size))
      {:ok, %{people: details(users), total: total, page: page, pages: pages}}
    end
  end

  @doc "One person, like a row of `list/2`."
  def get(by, id) do
    with :ok <- allowed(by), {:ok, user} <- person(id), do: {:ok, hd(details([user]))}
  end

  defp people, do: from(u in User, as: :user, where: u.kind == "person" and is_nil(u.deleted_at))

  defp search(query, text) do
    case String.trim(text || "") do
      "" ->
        query

      text ->
        like = "%" <> String.replace(text, ~r/([\\%_])/, "\\\\\\1") <> "%"
        others = from(e in UserEmail, where: e.user_id == parent_as(:user).id and ilike(e.email, ^like))
        from u in query, where: ilike(u.name, ^like) or ilike(u.email, ^like) or exists(others)
    end
  end

  defp details(users) do
    ids = Enum.map(users, & &1.id)
    cutoff = Wx.Security.cutoff()

    devices =
      from(t in ApiToken,
        where: t.user_id in ^ids and coalesce(t.last_used_at, t.created_at) > ^cutoff,
        group_by: t.user_id,
        select: {t.user_id, {count(), type(max(coalesce(t.last_used_at, t.created_at)), :utc_datetime_usec)}}
      )
      |> Repo.all()
      |> Map.new()

    bytes =
      from(f in Wx.Attachment, where: f.uploader_id in ^ids and is_nil(f.deleted_at), group_by: f.uploader_id, select: {f.uploader_id, type(sum(f.byte_size), :integer)})
      |> Repo.all()
      |> Map.new()

    for u <- users do
      {count, last} = Map.get(devices, u.id, {0, nil})

      %{
        id: u.id,
        name: u.name,
        email: if(Wx.Guests.guest?(u), do: nil, else: u.email),
        avatar_key: u.avatar_key,
        kind: u.kind,
        admin: u.server_admin,
        last_active: last,
        bytes: Map.get(bytes, u.id, 0),
        devices: count
      }
    end
  end

  defp person(id) do
    with true <- Wx.UUIDv7.valid?(id), %User{} = user <- Repo.one(from u in people(), where: u.id == ^id), do: {:ok, user}, else: (_ -> {:error, :not_found})
  end

  # ── Changing them ────────────────────────────────────────────────────────

  @doc """
  Adds a person and makes their sign-in link: `{:ok, %{person, link}}`. They're a member;
  the command line can make them an admin (`admin: true`). A blank name is guessed from the
  address, and they're asked for one the first time they sign in.
  """
  def add(by, email, name, opts \\ []) do
    email = Wx.SignIn.normalize(email || "")
    name = String.trim(name || "")
    admin = by == :command_line and opts[:admin] == true

    with :ok <- allowed(by),
         true <- Wx.SignIn.address?(email) || {:error, {:invalid, "That doesn't look like an email address."}},
         nil <- Accounts.get_user_by_email(email),
         true <- Repo.aggregate(people(), :count) < @max || {:error, {:invalid, "This server has #{@max} people, which is the most there can be."}},
         {:ok, user} <- create(email, if(name == "", do: Wx.SignIn.guess_name(email), else: name), admin) do
      {:ok, _} = Wx.SampleList.create(user)
      note(by, user, :person_added, :added_to_server, guessed: name == "")
      if admin, do: note(by, user, nil, :made_admin)
      {:ok, link} = Wx.SignIn.link_for(user.email)
      {:ok, %{person: user, link: link}}
    else
      %User{} -> {:error, {:invalid, "#{email} is already on this server."}}
      error -> error
    end
  end

  @doc """
  Adds someone the server's own OIDC provider vouches for (`Wx.OIDC`, which has checked their
  email and group). Never an admin.
  """
  def add_from_provider(email, name, provider) do
    with true <- Repo.aggregate(people(), :count) < @max || {:error, :closed},
         {:ok, user} <- create(email, name, false, :provider) do
      {:ok, _} = Wx.SampleList.create(user)
      Wx.Security.record(user, :added_to_server, by: provider)
      {:ok, user}
    else
      # Two at once: the other one made it, so the next try finds it.
      {:error, {:invalid, _}} -> {:error, :invalid}
      error -> error
    end
  end

  defp create(email, name, admin, by \\ :admin) do
    Repo.transaction(fn ->
      case Accounts.create_user(%{"email" => email, "name" => name}, by: by) do
        {:ok, user} ->
          if admin, do: Repo.update_all(where(User, id: ^user.id), set: [server_admin: true])
          %{user | server_admin: admin}

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
    |> case do
      {:error, %Ecto.Changeset{errors: errors}} ->
        {:error, {:invalid, if(errors[:email], do: "That email can't be used.", else: "That name is too long (at most #{Wx.Limits.get(:name_length)} characters).")}}

      other ->
        other
    end
  end

  @doc "A new one-time sign-in link for someone, good for two days (`Wx.SignIn.link_for/1`)."
  def sign_in_link(by, id) do
    with :ok <- allowed(by), {:ok, user} <- person(id), :ok <- has_email(user), {:ok, link} <- Wx.SignIn.link_for(user.email) do
      note(by, user, :person_link, :sign_in_link)
      {:ok, link}
    end
  end

  @doc """
  Signs someone out everywhere: their devices and browsers, the assistants connected to
  their account, and the same for their agents. Links and codes they haven't used stop working,
  and so do their calendar and mail-in links.
  """
  def sign_out(by, id) do
    with :ok <- allowed(by), :ok <- not_me(by, id), {:ok, user} <- person(id) do
      cut_off(user)
      note(by, user, :person_signed_out, :signed_out_everywhere)
      :ok
    end
  end

  defp cut_off(user) do
    ids = [user.id | Enum.map(Wx.Agents.list(user), & &1.id)]

    {:ok, hashes} =
      Repo.transaction(fn ->
        {_, hashes} = Repo.delete_all(from t in ApiToken, where: t.user_id in ^ids, select: t.token_hash)
        Repo.delete_all(from g in Wx.MCP.Grant, where: g.owner_id == ^user.id or g.actor_id in ^ids)
        Repo.update_all(from(u in Wx.McpUrls.McpUrl, where: u.user_id in ^ids and is_nil(u.revoked_at)), set: [revoked_at: DateTime.utc_now()])
        Wx.SignIn.forget(emails(user))
        hashes
      end)

    Enum.each(hashes, &WxWeb.UserSocket.disconnect_token_hash/1)
  end

  defp emails(user), do: user |> Wx.UserEmails.list() |> Enum.map(& &1.email)

  @doc "Makes someone an admin (`true`) or a member (`false`)."
  def set_admin(by, id, admin) when is_boolean(admin) do
    with :ok <- allowed(by), {:ok, user} <- person(id), :ok <- if(admin, do: has_email(user), else: :ok) do
      Repo.transaction(fn ->
        admins = lock_admins()

        cond do
          by != :command_line and by.id not in admins -> Repo.rollback(:forbidden)
          admin == id in admins -> :same
          not admin and admins == [id] -> Repo.rollback({:invalid, @only_admin})
          Repo.update_all(from(u in people(), where: u.id == ^id), set: [server_admin: admin]) == {1, nil} -> :changed
          true -> Repo.rollback(:not_found)
        end
      end)
      |> case do
        {:ok, :changed} -> if(admin, do: note(by, user, :person_made_admin, :made_admin), else: note(by, user, :person_made_member, :made_member))
        {:ok, :same} -> :ok
        error -> error
      end
    end
  end

  defp lock_admins, do: Repo.all(from u in admins(), order_by: u.id, lock: "FOR NO KEY UPDATE", select: u.id)

  @doc "`:ok` unless this is the server's only admin (who can't go, or delete their account, until there's another)."
  def may_leave(%User{} = user) do
    if SelfHosted.on?() and Repo.all(from u in admins(), select: u.id, limit: 2) == [user.id],
      do: {:error, {:invalid, @only_admin <> " It's in Settings ▸ People on the web."}},
      else: :ok
  end

  @doc """
  The first step of deleting an account (`Wx.Accounts.delete_account/1`): an admin stops
  being one, unless they're the only one. After it, finishing the rest can't leave the
  server without an admin, however many go at once.
  """
  def step_down(%User{} = user) do
    if SelfHosted.on?() do
      Repo.transaction(fn ->
        case lock_admins() do
          [id] when id == user.id -> Repo.rollback({:invalid, @only_admin <> " It's in Settings ▸ People on the web."})
          ids -> if user.id in ids, do: Repo.update_all(where(User, id: ^user.id), set: [server_admin: false])
        end
      end)
      |> case do
        {:ok, _} -> :ok
        error -> error
      end
    else
      :ok
    end
  end

  @doc """
  Removes someone: deletes their account by the usual rules (`Wx.Accounts.delete_account/1`:
  lists they share go to the longest-standing member, the rest are deleted).
  """
  def remove(by, id) do
    with :ok <- allowed(by), :ok <- not_me(by, id), {:ok, user} <- person(id), emails = emails(user), :ok <- Accounts.delete_account(user) do
      Wx.SignIn.forget(emails)
      note(by, user, :person_removed, nil)
      :ok
    end
  end

  defp not_me(%User{id: id}, id), do: {:error, {:invalid, "That's you. Your devices and your account are in Settings."}}
  defp not_me(_, _), do: :ok

  defp has_email(user), do: if(Wx.Guests.guest?(user), do: {:error, {:invalid, "They're a guest with no email address."}}, else: :ok)

  # ── Telling ──────────────────────────────────────────────────────────────

  # In the admin's security log (`mine`) and the person's (`theirs`), and open People pages reload.
  defp note(by, user, mine, theirs, more \\ []) do
    if by != :command_line and mine, do: Wx.Security.record(by, mine, name: user.name, email: if(Wx.Guests.guest?(user), do: nil, else: user.email))
    if theirs, do: Wx.Security.record(user, theirs, [by: if(by == :command_line, do: nil, else: by.name)] ++ more)
    changed()
  end

  @doc "Tells open People pages to look again (a person's name, devices or role changed)."
  def changed do
    if SelfHosted.on?(), do: Phoenix.PubSub.broadcast(Wx.PubSub, topic(), :people_changed)
    :ok
  end
end
