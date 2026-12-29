defmodule Wx.UserEmail do
  @moduledoc "One more email for an account (the main one is users.email)."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: false}
  schema "user_emails" do
    field :user_id, :binary_id
    field :email, :string
    field :inserted_at, :utc_datetime_usec
  end
end

defmodule Wx.UserEmails do
  @moduledoc """
  More than one email per account:

  - Up to 10 emails per account (the main one, users.email, counts). Each
    one signs you in, and an invitation to any of them finds you.
  - To add one, you open a link we email to it (it works for a day) and confirm
    it there, signed in to the account that asked.
  - An email that's already on another account can't be added.
  - You can remove any email but the last. Removing the main one makes the
    next one main (emails go to the main one).
  - Linking an Apple ID (`link_apple/2`) makes "Sign in with Apple" find this
    account even when Apple hides the email.

  Inviting someone by any of their emails shows only that one until they accept
  (`as_seen_by/2`): otherwise an invitation would tell whoever sent it the main one.

  These rows aren't synced: the apps ask for them in Settings. Deleting the
  account deletes them at once, so the addresses are free again.
  """
  import Ecto.Query
  alias Wx.{FolderMembership, ListMembership, Repo, User, UserEmail, UUIDv7}
  alias Wx.Sync.{Result, Tree}

  @max 10
  def max, do: @max

  @doc "The account's emails, the main one first: `[%{email, main}]`."
  def list(%User{} = user) do
    main = if user.email && not Wx.Guests.guest?(user), do: [%{email: user.email, main: true}], else: []
    others = from(e in UserEmail, where: e.user_id == ^user.id, order_by: e.inserted_at, select: e.email) |> Repo.all()
    main ++ Enum.map(others, &%{email: &1, main: false})
  end

  @doc "The live account with this email, main or not."
  def owner(email) when is_binary(email) do
    email = String.downcase(String.trim(email))

    from(u in User,
      left_join: e in UserEmail,
      on: e.user_id == u.id,
      where: is_nil(u.deleted_at) and (fragment("lower(?)", u.email) == ^email or fragment("lower(?)", e.email) == ^email),
      limit: 1
    )
    |> Repo.one()
  end

  # MARK: Invitations: which email someone sees

  @doc "The address an invitation was made with, kept on the membership. Nil for an agent."
  def invited(%{"agent_id" => _}), do: nil
  def invited(%{"email" => email}) when is_binary(email), do: String.downcase(String.trim(email))
  def invited(_params), do: nil

  @doc "Accepted: the address isn't needed any more."
  def forget_invited(changeset) do
    if Ecto.Changeset.get_field(changeset, :status) == "accepted", do: Ecto.Changeset.put_change(changeset, :invited_email, nil), else: changeset
  end

  @doc """
  `users` with the email `viewer_id` may see. While all someone has with the viewer is
  invitations they haven't accepted, it's the address of the newest one. What they share
  now decides; if nothing, what they once shared. Invitations from before addresses were
  kept show the main email when it's the account's only one, else none.

  Live updates show people this way too (`Wx.Api.Broadcast`). Previews of who gains access
  don't need it: they only ever have people who accepted.
  """
  def as_seen_by(users, viewer_id) do
    ids = for %User{kind: "person", id: id} <- users, id != viewer_id, do: id
    shared = if ids == [], do: [], else: shared(ListMembership, :list_id, ids, viewer_id) ++ shared(FolderMembership, :shared_folder_id, ids, viewer_id)

    invited =
      for {id, rows} <- Enum.group_by(shared, & &1.user_id),
          live = Enum.filter(rows, & &1.live),
          rows = if(live == [], do: rows, else: live),
          Enum.all?(rows, &(&1.status == "pending")),
          into: %{},
          do: {id, Enum.max_by(rows, & &1.id).email}

    unknown = for {id, nil} <- invited, do: id
    several = if unknown == [], do: [], else: Repo.all(from e in UserEmail, where: e.user_id in ^unknown, distinct: true, select: e.user_id)

    Enum.map(users, fn %User{id: id} = u ->
      case invited do
        %{^id => nil} -> if id in several, do: %{u | email: ""}, else: u
        %{^id => email} -> %{u | email: email}
        _ -> u
      end
    end)
  end

  defp shared(schema, key, ids, viewer_id) do
    Repo.all(
      from theirs in schema,
        join: mine in ^schema,
        on: field(mine, ^key) == field(theirs, ^key),
        where: theirs.user_id in ^ids and mine.user_id == ^viewer_id,
        select: %{
          user_id: theirs.user_id,
          id: theirs.id,
          status: theirs.status,
          email: theirs.invited_email,
          live: is_nil(mine.deleted_at) and is_nil(theirs.deleted_at)
        }
    )
  end

  @doc """
  Step one: email a link to the new address. Nothing changes until it's confirmed.
  The rate limit comes first: whether an address is on another account is only
  answered as often as a link could be sent.
  """
  def start(%User{} = user, email) do
    email = Wx.SignIn.normalize(email || "")

    cond do
      not Regex.match?(~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/, email) -> {:error, {:invalid, "That doesn't look like an email address."}}
      Wx.Guests.guest?(user) -> {:error, {:invalid, "Add your first email from the guest banner."}}
      length(list(user)) >= @max -> {:error, {:invalid, "An account can have #{@max} emails at most."}}
      (limited = Wx.Rates.check(:sign_in_email, email: email, person: user.id, network: Wx.Rates.client_ip())) != :ok -> limited
      taken?(user, email) -> taken(user, email)
      true ->
        token = Phoenix.Token.sign(WxWeb.Endpoint, "add-email", {user.id, email})
        email |> Wx.Emails.add_email(Wx.Emails.url("/account/emails/#{token}")) |> Wx.Mailer.send("add_email")
        {:ok, %{sent: true, email: email, link: if(Wx.SignIn.show_codes?(), do: "/account/emails/#{token}")}}
    end
  end

  @expired "That link doesn't work any more. Add the email again from Settings."

  @doc """
  What a link would add, without adding it: `{:ok, user_id, email}`. Opening the link
  (a GET, which mail scanners do too) only shows this; confirming is `confirm/2`.
  """
  def peek(token) when is_binary(token) do
    case Phoenix.Token.verify(WxWeb.Endpoint, "add-email", token, max_age: 86_400) do
      {:ok, {user_id, email}} -> {:ok, user_id, email}
      _ -> {:error, {:invalid, @expired}}
    end
  end

  def peek(_token), do: {:error, {:invalid, @expired}}

  @doc """
  Step two: someone signed in as the account that asked confirms the link (a POST from
  its page). The link proves the address is theirs; being signed in proves the account
  is. Anyone else holding it (the address's owner, a mail scanner) adds nothing.
  """
  def confirm(%User{} = signed_in, token) do
    with {:ok, user_id, email} <- peek(token),
         true <- user_id == signed_in.id || {:error, {:invalid, "This link is for another account. Sign in to the account that asked for it, then open the link again."}},
         %User{deleted_at: nil} = user <- Repo.get(User, user_id) || {:error, {:invalid, @expired}} do
      cond do
        Enum.any?(list(user), &(&1.email == email)) -> {:ok, user, email}
        taken?(user, email) -> taken(user, email)
        length(list(user)) >= @max -> {:error, {:invalid, "An account can have #{@max} emails at most."}}
        true ->
          %UserEmail{id: UUIDv7.generate(), user_id: user.id, email: email, inserted_at: DateTime.utc_now()} |> Repo.insert!()
          Wx.Security.ways_in_changed(user, :email_added, [email: email], [user.email])
          {:ok, user, email}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, {:invalid, @expired}}
    end
  end

  @doc "Removes an email; never the last. Removing the main one makes the next one main."
  def remove(%User{} = user, email) do
    email = Wx.SignIn.normalize(email || "")
    emails = list(user)

    cond do
      not Enum.any?(emails, &(&1.email == email)) -> {:error, :not_found}
      length(emails) == 1 -> {:error, {:invalid, "That's your only email: add another one first."}}
      user.email && String.downcase(user.email) == email ->
        [%{email: next} | _] = Enum.reject(emails, & &1.main)
        Result.transact(fn ->
          Repo.delete_all(from e in UserEmail, where: e.user_id == ^user.id and fragment("lower(?)", e.email) == ^next)
          Repo.update_all(where(User, id: ^user.id), set: [email: next])
          users = Tree.bump(%{users: [user.id]})
          row = Repo.get!(User, user.id)
          %Result{value: row, changes: [row], users: users}
        end)
        |> tap(fn result -> if match?({:ok, _}, result), do: Wx.Security.ways_in_changed(user, :email_removed, [email: email], [next, email]) end)
      true ->
        Repo.delete_all(from e in UserEmail, where: e.user_id == ^user.id and fragment("lower(?)", e.email) == ^email)
        Wx.Security.ways_in_changed(user, :email_removed, [email: email], [user.email, email])
        {:ok, %{removed: email}}
    end
  end

  @doc "Links an Apple ID: Sign in with Apple then finds this account, even with Hide My Email."
  def link_apple(%User{} = user, identity_token, secret \\ nil, code \\ nil) do
    with {:ok, %{"sub" => sub} = claims} <- Wx.AppleAuth.verify_from_app(identity_token, secret) do
      case Repo.one(from u in User, where: u.apple_sub == ^sub and is_nil(u.deleted_at)) do
        %User{id: id} when id == user.id -> {:ok, %{apple: true}}
        %User{} -> {:error, {:invalid, "That Apple ID already signs in to another account."}}
        nil ->
          Repo.update_all(where(User, id: ^user.id), set: [apple_sub: sub])
          Wx.AppleTokens.keep(user, code, Wx.AppleAuth.client_id(claims))
          Wx.Security.ways_in_changed(user, :apple_linked, [], [user.email])
          {:ok, %{apple: true}}
      end
    else
      other -> {:error, {:invalid, Wx.AppleAuth.unchecked_message(other)}}
    end
  end

  @doc """
  Unlinks the Apple ID: Sign in with Apple doesn't find this account by it any more, and Apple is
  told (Wx.AppleTokens.revoke/1). Then Apple stops passing on mail to a hidden address of theirs,
  so while that's the main email it can't be unlinked.
  """
  def unlink_apple(%User{} = user) do
    cond do
      is_nil(user.apple_sub) -> {:ok, %{apple: false}}
      Wx.Guests.guest?(user) or is_nil(user.email) -> {:error, {:invalid, "Add an email first: the Apple ID is your only way to sign in."}}
      String.ends_with?(String.downcase(user.email), "@privaterelay.appleid.com") ->
        {:error, {:invalid, "Your primary email is one Apple hides for you, and it stops working without the Apple ID. Add another email and remove that one first."}}
      true ->
        Repo.update_all(where(User, id: ^user.id), set: [apple_sub: nil])
        Wx.AppleTokens.revoke(user)
        Wx.Security.ways_in_changed(user, :apple_unlinked, [], [user.email])
        {:ok, %{apple: false}}
    end
  end

  @doc "Account deletion: the emails go at once, so the addresses are free again."
  def delete_all(user_id), do: Repo.delete_all(from e in UserEmail, where: e.user_id == ^user_id)

  defp taken?(user, email), do: match?(%User{id: id} when id != user.id, owner(email))
  defp taken(_user, _email), do: {:error, {:invalid, "That email is already on another account."}}
end
