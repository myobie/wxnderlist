defmodule Wx.Security do
  @moduledoc """
  The security log and devices.

  - The log records what happened to an account: sign-ins (with the device),
    sign-outs, revoked devices, emails and Apple IDs added or removed, secret URLs created, first used or revoked,
    agents, exports. Only the account's owner sees it.
  - Devices are the account's tokens (one per signed-in app or CLI profile).
    A token that hasn't been used for 90 days stops working; any device can
    be revoked from Settings.
  """

  import Ecto.Query
  alias Wx.{ApiToken, Repo, User}

  @idle_days 90

  def idle_days, do: @idle_days

  defmodule Event do
    @moduledoc false
    use Ecto.Schema
    @primary_key {:id, :binary_id, autogenerate: false}
    schema "security_events" do
      field :user_id, :binary_id
      field :kind, :string
      field :detail, :map, default: %{}
      timestamps(type: :utc_datetime_usec, inserted_at: :created_at, updated_at: false)
    end
  end

  @doc "Records an event for a user (or a user id)."
  def record(user, kind, detail \\ %{})
  def record(%User{id: id}, kind, detail), do: record(id, kind, detail)

  def record(user_id, kind, detail) when is_binary(user_id) do
    Repo.insert!(%Event{id: Wx.UUIDv7.generate(), user_id: user_id, kind: to_string(kind), detail: Map.new(detail, fn {k, v} -> {to_string(k), v} end)})
    # Devices, URLs and agents show in open Settings pages: tell them (after the
    # write, which callers make before recording it).
    Wx.Api.Broadcast.user_changed(user_id)
    Wx.People.changed()
    :ok
  end

  def record(_, _, _), do: :ok

  @doc "The most recent events, newest first."
  def events(%User{id: id}, limit \\ 200) do
    Event |> where(user_id: ^id) |> order_by(desc: :created_at, desc: :id) |> limit(^limit) |> Repo.all()
  end

  @doc "For someone an admin added who hasn't signed in yet, what was noted when they were (`guessed`: their name is a guess); else nil."
  def first_sign_in(%User{id: id}) do
    events = from(e in Event, where: e.user_id == ^id)

    with %Event{detail: detail} <- Repo.one(from e in events, where: e.kind == "added_to_server", limit: 1),
         false <- Repo.exists?(from e in events, where: e.kind == "signed_in"),
         do: Map.put_new(detail, "guessed", false),
         else: (_ -> nil)
  end

  @doc "What an event says, in words."
  def describe(%Event{kind: kind, detail: d}) do
    device = d["device"] || "a device"

    case kind do
      # A browser's name has its own "on": "Safari on iPhone".
      "signed_in" -> "Signed in #{if WxWeb.Browser.name?(device), do: "with", else: "on"} #{device}" <> if(d["method"] in [nil, "email"], do: "", else: ", with #{method(d["method"])}")
      "email_added" -> "Added the email #{d["email"]}"
      "email_removed" -> "Removed the email #{d["email"]}"
      "apple_linked" -> "Linked an Apple ID"
      "apple_unlinked" -> "Unlinked the Apple ID"
      "oidc_linked" -> "Linked #{d["name"]}"
      "oidc_unlinked" -> "Unlinked #{d["name"]}"
      "account_kept" -> "Added an email to this account"
      "signed_out" -> "Signed out #{if WxWeb.Browser.name?(device), do: "in", else: "on"} #{device}"
      "device_revoked" -> "Signed out #{device} from another device"
      "mcp_url_created" -> "Made a connector URL for “#{d["name"]}”"
      "agent_connector" -> "Made a new connector URL for “#{d["name"]}”"
      "mcp_url_first_used" -> "The MCP URL for “#{d["name"]}” was used for the first time"
      "mcp_url_revoked" -> "Revoked the MCP URL for “#{d["name"]}”"
      "calendar_url_created" -> "Made a new calendar feed URL"
      "calendar_url_revoked" -> "Turned off the calendar feed"
      "mail_url_created" -> "Made a new mail-in URL"
      "agent_created" -> "Made the agent “#{d["name"]}”"
      "agent_signed_in" -> "Signed #{d["device"]} in as the agent “#{d["name"]}”"
      "agent_signed_out" -> "Signed #{d["device"]} out of the agent “#{d["name"]}”"
      "agent_token" -> "Made a new token for the agent “#{d["name"]}”"
      "agent_deleted" -> "Deleted the agent “#{d["name"]}”"
      "exported" -> "Exported all data"
      "invite_link_created" -> "Made an invite link for “#{d["title"]}”"
      "invite_link_turned_off" -> "Turned off the invite link for “#{d["title"]}”"
      "invitation_emailed" -> "Emailed #{d["email"]} an invitation to “#{d["title"]}”"
      "joined_by_link" -> "Joined “#{d["title"]}” with an invite link"
      "someone_joined_by_link" -> "#{d["name"]} joined “#{d["title"]}” with your invite link"
      # A self-hosted server's people (Wx.People): what an admin did, then what was done to you.
      "person_added" -> "Added #{who(d)} to this server"
      "person_link" -> "Made a sign-in link for #{who(d)}"
      "person_signed_out" -> "Signed #{who(d)} out everywhere"
      "person_made_admin" -> "Made #{who(d)} an admin of this server"
      "person_made_member" -> "Made #{who(d)} a member of this server"
      "person_removed" -> "Removed #{who(d)} from this server"
      "added_to_server" -> "#{by(d)} added you to this server"
      "sign_in_link" -> "#{by(d)} made a sign-in link for your account"
      "signed_out_everywhere" -> "#{by(d)} signed you out everywhere"
      "made_admin" -> "#{by(d)} made you an admin of this server"
      "made_member" -> "#{by(d)} made you a member of this server"
      other -> String.replace(other, "_", " ")
    end
  end

  @doc "A way to sign in, by name: ours are kept in lower case, a self-hosted server's provider as it's called."
  def method("apple"), do: "Apple"
  def method(name), do: name

  defp who(%{"name" => name, "email" => email}) when is_binary(email), do: "#{name} (#{email})"
  defp who(d), do: d["name"]
  defp by(d), do: d["by"] || "Whoever runs this server"

  # ── Devices ──────────────────────────────────────────────────────────────

  @doc "The account's devices (tokens), most recently used first."
  def devices(%User{id: id}) do
    cutoff = cutoff()

    ApiToken
    |> where([t], t.user_id == ^id and coalesce(t.last_used_at, t.created_at) > ^cutoff)
    |> order_by([t], desc: coalesce(t.last_used_at, t.created_at))
    |> Repo.all()
    |> Enum.map(&%{id: &1.id, name: &1.name || "Unnamed device", created_at: &1.created_at, last_used_at: &1.last_used_at})
  end

  @doc """
  The app a request comes from, by its token's hash: the channel says it before it runs one, so
  `GET /devices` can tell an app which device it is.
  """
  def put_this_device(token_hash), do: Process.put(:wx_token_hash, token_hash)
  def this_device_id, do: with(hash when is_binary(hash) <- Process.get(:wx_token_hash), do: Repo.one(from t in ApiToken, where: t.token_hash == ^hash, select: t.id))

  @doc "What a device is, by its name (its icon; fixtures/devices.json): an app's, a browser's or `wx`'s."
  def kind(name) do
    cond do
      name == "Web" or WxWeb.Browser.name?(name) -> :web
      name == "wx" or String.starts_with?(name, "wx ") -> :terminal
      name =~ "iPhone" -> :phone
      name =~ "iPad" -> :tablet
      true -> :computer
    end
  end

  @doc "When a device was last used, in words (fixtures/devices.json)."
  def last_used(%Date{} = day, %Date{} = today) do
    case Date.diff(today, day) do
      days when days <= 0 -> "Today"
      1 -> "Yesterday"
      days -> "#{days} days ago"
    end
  end

  @doc "The id of the device signed in with this token, as `devices/1` has it, or nil."
  def device_id(token) when is_binary(token), do: Repo.one(from t in ApiToken, where: t.token_hash == ^Wx.Accounts.hash_token(token), select: t.id)

  @doc "What a device calls itself, as it's kept, shown and emailed: one short line. nil for anything else: a name never stops a sign-in."
  def device_name(name) when is_binary(name) do
    case name |> String.replace(~r/[[:cntrl:]]/u, "") |> String.trim() |> String.slice(0, 100) do
      "" -> nil
      name -> name
    end
  end

  def device_name(_), do: nil

  @doc "Logs a sign-in, and emails existing accounts about the new device."
  def signed_in(user, device, method, new_user?) do
    device = device_name(device)
    record(user, :signed_in, device: device, method: method)
    unless new_user? or user.kind == "agent" do
      user |> Wx.Emails.new_sign_in(device, method) |> Wx.Mailer.send("new_sign_in")
    end

    :ok
  end

  @doc """
  A way to sign in was added or removed: logs it, and emails the person at `addresses` (their
  main one; one that was just removed too, since whoever removed it may not be them).
  """
  def ways_in_changed(%User{} = user, kind, detail, addresses) do
    record(user, kind, detail)
    said = describe(%Event{kind: to_string(kind), detail: Map.new(detail, fn {k, v} -> {to_string(k), v} end)})

    for address <- Enum.uniq(addresses), is_binary(address), not String.ends_with?(address, ".invalid"),
        do: %{user | email: address} |> Wx.Emails.ways_in_changed(said) |> Wx.Mailer.send("ways_in_changed")

    :ok
  end

  @doc "Signs a device out (its token stops working, its sockets close)."
  def revoke_device(%User{id: user_id} = user, id) do
    with true <- is_binary(id) and Wx.UUIDv7.valid?(id) || {:error, :not_found},
         %ApiToken{} = token <- Repo.get_by(ApiToken, id: id, user_id: user_id) || {:error, :not_found} do
      Repo.delete!(token)
      WxWeb.UserSocket.disconnect_token_hash(token.token_hash)
      record(user, :device_revoked, device: token.name)
      :ok
    end
  end

  @doc "Tokens older than this (since last use) no longer work."
  def cutoff, do: DateTime.add(DateTime.utc_now(), -@idle_days * 86_400)
end
