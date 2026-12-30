defmodule Wx.PushDevice do
  @moduledoc "A phone or Mac that can be sent pushes: one per sign-in (`api_token_id`), dropped with it."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: false}
  @foreign_key_type :binary_id

  schema "push_devices" do
    field :user_id, :binary_id
    field :api_token_id, :binary_id
    field :token, :string
    field :platform, :string
    field :environment, :string
    field :bundle_id, :string
    field :last_seen_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec, inserted_at: :created_at)
  end
end

defmodule Wx.Push do
  @moduledoc """
  Push notifications (APNs; docs/push.md):

    * `Wx.Notify` asks `deliver/3` for each event it would tell someone about:
      with APNs on and devices registered, a push goes to every device,
      whether or not an app is open (and no email: the push is the notice).
      Without devices, email.

  Reminders aren't pushed: each device rings its own (local notifications).
  Agents and guests get no push.
  """
  import Ecto.Query
  require Logger
  alias Wx.{PushDevice, Repo, User}

  @platforms ~w(ios macos)
  @environments ~w(sandbox production)
  @max_devices 20

  def max_devices, do: @max_devices

  @doc "Whether this server sends pushes (APNs configured)."
  def enabled?, do: sender().configured?()

  defp sender, do: Application.get_env(:wxnderlist, :push_sender, Wx.Push.APNs)

  # MARK: Devices

  @doc """
  Registers (or refreshes) the device for this sign-in: one per sign-in, a
  token only ever on one; at most #{@max_devices} a person (the least recently
  seen goes). The token is hex, as Apple's are: it goes into the address a push
  is sent to. One already registered moves to this sign-in, whoever had it: it's
  the same phone, signed in as someone else now, and its last person's pushes
  mustn't keep arriving there. (Nobody else can take it: 32 random bytes that
  only the device, Apple and this server have.)
  """
  def register(%User{kind: "person"} = user, api_token_id, %{} = params) do
    with token when is_binary(token) <- params["token"],
         true <- token =~ ~r/\A[0-9A-Fa-f]{16,512}\z/,
         token = String.downcase(token),
         platform when platform in @platforms <- params["platform"],
         env when env in @environments <- params["environment"],
         bundle when is_binary(bundle) <- params["bundle_id"],
         true <- bundle =~ ~r/\A[A-Za-z0-9.-]{1,255}\z/,
         true <- is_binary(api_token_id) do
      now = DateTime.utc_now()

      Repo.transaction(fn ->
        Repo.delete_all(from d in PushDevice, where: d.token == ^token or d.api_token_id == ^api_token_id)

        Repo.insert!(%PushDevice{
          id: Ecto.UUID.generate(),
          user_id: user.id,
          api_token_id: api_token_id,
          token: token,
          platform: platform,
          environment: env,
          bundle_id: bundle,
          last_seen_at: now
        })

        extra = Repo.all(from d in PushDevice, where: d.user_id == ^user.id, order_by: [desc: d.last_seen_at], offset: @max_devices, select: d.id)
        Repo.delete_all(from d in PushDevice, where: d.id in ^extra)
      end)

      :ok
    else
      _ -> {:error, :invalid}
    end
  end

  def register(_user, _api_token_id, _params), do: {:error, :not_a_person}

  @doc "Forgets this sign-in's device (notifications turned off, say)."
  def unregister(api_token_id) when is_binary(api_token_id) do
    Repo.delete_all(where(PushDevice, api_token_id: ^api_token_id))
    :ok
  end

  def devices(user_id), do: Repo.all(from d in PushDevice, where: d.user_id == ^user_id)

  @doc "The sign-in a socket's token belongs to (its id), from the token's hash."
  def api_token_id(token_hash) when is_binary(token_hash),
    do: Repo.one(from t in Wx.ApiToken, where: t.token_hash == ^token_hash, select: t.id)

  # MARK: Deciding

  @doc """
  What `Wx.Notify` does for one event for `to`: `:push` (a push job is
  queued), `:skip` (pushes are how this person hears, and they turned this kind
  off), or `:email` (no pushes for them: the caller emails).

  Every time, whatever their apps are doing: with an app open you may still not
  see an assignment or a comment somewhere else in it (the iPhone shows the
  banner over the app).
  """
  def deliver(to, setting, %{} = args) do
    cond do
      not enabled?() or not Repo.exists?(where(PushDevice, user_id: ^to)) -> :email
      not Wx.Notify.wants?(to, setting) -> :skip
      true ->
        {:ok, _} = args |> Map.put(:to, to) |> __MODULE__.Job.new() |> Oban.insert()
        :push
    end
  end

  defmodule Job do
    @moduledoc false
    use Oban.Worker, queue: :emails, max_attempts: 3, unique: [period: 3600]

    # A send that hangs mustn't hold a slot in the emails queue.
    @impl true
    def timeout(_job), do: :timer.seconds(60)

    @impl true
    def perform(%Oban.Job{args: %{"to" => to} = args} = job) do
      if Wx.Notify.too_old?(job), do: {:cancel, "older than a day"}, else: Wx.Push.send_now(to, Wx.Push.note(args))
    end
  end

  @doc "Sends a note to each of the person's devices now; forgets devices APNs says are gone."
  def send_now(_to, nil), do: :ok

  def send_now(to, %{} = note) do
    for d <- devices(to) do
      result = sender().send(d, note)
      # Each send by result: ok, gone (a device APNs no longer knows), error (wx_push_count in Wx.Metrics).
      :telemetry.execute([:wx, :push, :sent], %{count: 1}, %{result: push_result(result)})

      case result do
        :gone -> Repo.delete(d)
        :ok -> :ok
        # Not retried (a second try could ring twice); logged so a refusal isn't silent.
        {:error, reason} -> Logger.warning("push to a #{d.platform} #{d.environment} device: #{inspect(reason)}")
      end
    end

    :ok
  end

  @doc "Sends a test notification to each of the person's devices: `[{device, :ok | {:error, reason}}]`. Forgets none."
  def test(user_id) do
    note = note("test", user_id, "Wxnderlist", "Notifications work.", nil, nil, "test")
    for d <- devices(user_id), do: {d, sender().answer(d, note)}
  end

  defp push_result(:ok), do: "ok"
  defp push_result(:gone), do: "gone"
  defp push_result(_), do: "error"

  # MARK: What it says

  @doc """
  The notification for one event, from the database as it is now (a deleted
  comment or a declined invitation sends nothing): `%{kind, title, body,
  task_id, list_id, thread, collapse, user_id}`, or nil. The email for the same
  event is `Wx.Notify.build/1`: they check the same things, so change both.
  """
  def note(%{"kind" => "invited_list", "membership_id" => id, "to" => to}) do
    with %Wx.ListMembership{status: "pending", deleted_at: nil, user_id: ^to} = m <- Repo.get(Wx.ListMembership, id),
         %Wx.List{} = list <- Repo.get(Wx.List, m.list_id) do
      note("invited_list", to, "#{name(m.invited_by_id)} invited you to a list", list.title, nil, list.id, m.id)
    else
      _ -> nil
    end
  end

  def note(%{"kind" => "invited_folder", "membership_id" => id, "to" => to}) do
    with %Wx.FolderMembership{status: "pending", deleted_at: nil, user_id: ^to} = m <- Repo.get(Wx.FolderMembership, id),
         %Wx.SharedFolder{} = folder <- Repo.get(Wx.SharedFolder, m.shared_folder_id) do
      note("invited_folder", to, "#{name(m.invited_by_id)} invited you to a folder", folder.title, nil, nil, m.id)
    else
      _ -> nil
    end
  end

  def note(%{"kind" => "joined_by_link", "link_id" => link_id, "joiner_id" => joiner_id, "to" => to}) do
    with %Wx.InviteLink{} = link <- Repo.get(Wx.InviteLink, link_id),
         %User{} = joiner <- Repo.get(User, joiner_id) do
      {title, list_id} =
        if link.list_id, do: {Repo.get(Wx.List, link.list_id).title, link.list_id}, else: {Repo.get(Wx.SharedFolder, link.shared_folder_id).title, nil}

      note("joined_by_link", to, "#{joiner.name} joined", title, nil, list_id, link.id <> joiner_id)
    else
      _ -> nil
    end
  end

  def note(%{"kind" => kind, "comment_id" => id, "to" => to}) when kind in ~w(comment mentioned) do
    with %Wx.Comment{deleted_at: nil} = c <- Repo.get(Wx.Comment, id),
         %Wx.Task{deleted_at: nil} = task <- Repo.get(Wx.Task, c.task_id),
         %User{} = user <- Repo.get(User, to),
         true <- Wx.Sync.Reads.member_of_list?(user, task.list_id) do
      title = if kind == "mentioned", do: "#{name(c.author_id)} mentioned you on #{task.title}", else: "#{name(c.author_id)} on #{task.title}"
      note(kind, to, title, c.text, task.id, task.list_id, task.id)
    else
      _ -> nil
    end
  end

  def note(%{"kind" => kind, "message_id" => id, "to" => to}) when kind in ~w(chat_mentioned chat_answered) do
    with %User{} = user <- Repo.get(User, to),
         %{} = said <- Wx.ChatPane.said(user, id) do
      did = if kind == "chat_mentioned", do: "mentioned you", else: "answered"
      note(kind, to, "#{name(said.author_id)} #{did} in #{said.list.title}", said.words, nil, said.list.id, said.list.id)
    else
      _ -> nil
    end
  end

  def note(%{"kind" => "assigned", "task_id" => id, "to" => to}) do
    with %Wx.Task{deleted_at: nil, assignee_id: ^to} = task <- Repo.get(Wx.Task, id),
         %User{} = user <- Repo.get(User, to),
         true <- Wx.Sync.Reads.member_of_list?(user, task.list_id) do
      note("assigned", to, "#{name(task.assigned_by_id)} assigned you a to-do", task.title, task.id, task.list_id, task.id)
    else
      _ -> nil
    end
  end

  def note(_), do: nil

  defp note(kind, to, title, body, task_id, list_id, collapse) do
    %{
      kind: kind,
      user_id: to,
      title: String.slice(title, 0, 200),
      body: String.slice(body || "", 0, 1000),
      task_id: task_id,
      list_id: list_id,
      thread: list_id || kind,
      # APNs caps a collapse id at 64 bytes.
      collapse: String.slice(collapse, 0, 64)
    }
  end

  defp name(nil), do: "Someone"
  defp name(id), do: (Repo.get(User, id) || %{name: "Someone"}).name
end
