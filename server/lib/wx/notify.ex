defmodule Wx.Notify do
  @moduledoc """
  Notifications, decided after each successful write (`Wx.Api.Router`): a
  push when the person has devices for it (`Wx.Push.deliver/3`), else an email:

    * invited to a list or folder: always emailed (you can't see it otherwise)
    * assigned a to-do, a comment on a to-do you created or are assigned, or
      a comment that @mentions you anywhere you can read ("Ann mentioned
      you on …"): emailed when none of your devices is connected
    * a message in a list's chat that @mentions you, or an agent's answer to one of
      yours: the same (nobody hears about the others: they show in the app)
    * reminders: emailed at delivery when none of your devices is connected

  Email is off with the `email_notifications` setting (invitations still go
  out); `notify_*` turn a kind off for push and email alike. Reminders are
  never pushed (each device rings its own).
  Each email is an Oban job that rebuilds its content from the database when
  it runs; jobs are unique per event, so a retried write sends one email.
  "Connected" means a socket has joined `user:<id>` (see `Wx.Online`).
  """

  import Ecto.Query
  alias Wx.{Repo, User}

  def after_write(%Wx.Sync.Result{changes: changes}, %User{} = actor) do
    for row <- changes, do: notify(row, actor)
    :ok
  end

  defp notify(%Wx.ListMembership{status: "pending", user_id: to, revision: 1} = m, actor) when to != actor.id,
    do: invited(to, "invited_list", %{membership_id: m.id})

  defp notify(%Wx.FolderMembership{status: "pending", user_id: to, revision: 1} = m, actor) when to != actor.id,
    do: invited(to, "invited_folder", %{membership_id: m.id})

  defp notify(%Wx.Comment{revision: 1} = c, actor) do
    task = Repo.get(Wx.Task, c.task_id)

    # People the comment @mentions hear "mentioned you" (agents work from their work queue instead).
    mentioned = for u <- Wx.Mention.mentioned_members(c.list_id, c.text), u.kind == "person", u.id != actor.id, do: u.id

    for to <- mentioned, do: tell(to, "notify_comments", "mentioned", %{comment_id: c.id, to: to})

    for to <- Enum.uniq([task && task.assignee_id, task && task.created_by_id]), to, to != actor.id, to not in mentioned do
      tell(to, "notify_comments", "comment", %{comment_id: c.id, to: to})
    end
  end

  defp notify(%Wx.Message{revision: 1} = m, actor) do
    mentioned = for u <- Wx.Mention.mentioned_members(m.list_id, m.text), u.kind == "person", u.id != actor.id, do: u.id
    for to <- mentioned, do: tell(to, "notify_comments", "chat_mentioned", %{message_id: m.id, to: to})
    for to <- Wx.ChatWork.askers(m, actor), to not in mentioned, do: tell(to, "notify_comments", "chat_answered", %{message_id: m.id, to: to})
  end

  defp notify(%Wx.Task{assignee_id: to, assigned_by_id: by, assigned_at: %DateTime{} = at} = t, actor)
       when is_binary(to) and to != actor.id and by == actor.id do
    if DateTime.diff(DateTime.utc_now(), at) < 10, do: tell(to, "notify_activity", "assigned", %{task_id: t.id, to: to, at: DateTime.to_iso8601(at)})
  end

  defp notify(_, _), do: :ok

  @doc "Emails an invitation to an address with no account (Wx.InviteLinks.or_email/4)."
  def emailed_invitation(%Wx.InviteLink{id: id}), do: enqueue("emailed_invitation", %{link_id: id})

  @doc "Someone joined by an invite link: the link's maker hears (by email when offline)."
  def joined_by_link(%Wx.InviteLink{created_by_id: owner_id} = link, %User{id: joiner_id}) do
    tell(owner_id, "notify_activity", "joined_by_link", %{link_id: link.id, joiner_id: joiner_id, to: owner_id})
    :ok
  end

  @doc "Called by reminder delivery: email when the user has no device connected."
  def reminder(%Wx.Reminder{} = r) do
    if offline_and_opted_in?(r.user_id, "notify_reminders"), do: enqueue("reminder", %{reminder_id: r.id, at: DateTime.to_iso8601(Wx.ReminderRule.rings_at(r))})
  end

  def online?(user_id), do: :pg.get_members(Wx.Online, user_id) != []

  # A push if they have devices for it, else an email when they're offline.
  defp tell(to, setting, kind, args) do
    case Wx.Push.deliver(to, setting, Map.put(args, :kind, kind)) do
      :email -> if offline_and_opted_in?(to, setting), do: enqueue(kind, args)
      _ -> :ok
    end

    :ok
  end

  # Invitations: always emailed (you can't see one otherwise), and pushed too.
  defp invited(to, kind, args) do
    if wants?(to, "notify_activity") do
      Wx.Push.deliver(to, "notify_activity", args |> Map.put(:kind, kind) |> Map.put(:to, to))
      enqueue(kind, args)
    end
  end

  # Email on (email_notifications) and this kind on, read together.
  defp offline_and_opted_in?(user_id, kind) do
    not online?(user_id) and
      (settings(user_id, ["email_notifications", kind]) |> then(&(&1["email_notifications"] != "false" and &1[kind] != "false")))
  end

  # One kind of email (notify_reminders, notify_comments, notify_activity): on unless turned off.
  def wants?(user_id, kind), do: setting(user_id, kind) != "false"

  defp setting(user_id, key),
    do: Repo.one(from s in Wx.Setting, where: s.user_id == ^user_id and s.key == ^key and is_nil(s.deleted_at), select: s.value)

  defp settings(user_id, keys) do
    Repo.all(from s in Wx.Setting, where: s.user_id == ^user_id and s.key in ^keys and is_nil(s.deleted_at), select: {s.key, s.value})
    |> Map.new()
  end

  defp enqueue(kind, args), do: args |> Map.put(:kind, kind) |> __MODULE__.EmailJob.new() |> Oban.insert()

  defmodule EmailJob do
    @moduledoc false
    use Oban.Worker, queue: :emails, max_attempts: 5, unique: [period: 3600]

    @impl true
    def perform(%Oban.Job{args: args} = job) do
      if Wx.Notify.too_old?(job), do: {:cancel, "older than a day"}, else: send(args)
    end

    defp send(args) do
      case Wx.Notify.build(args) do
        nil -> :ok
        # Guests and agents have stand-in addresses: nobody to email.
        email -> if Enum.any?(email.to, fn {_, to} -> String.ends_with?(to, ".invalid") end), do: :ok, else: with({:ok, _} <- Wx.Mailer.send(email, kind(args["kind"])), do: :ok)
      end
    end

    # The metric's kind of email (Wx.Mailer.kinds/0).
    defp kind(kind) when kind in ~w(invited_list invited_folder emailed_invitation), do: "invitation"
    defp kind("reminder"), do: "reminder"
    defp kind(_), do: "notification"
  end

  @doc """
  An email or push about something more than a day ago (a job cut off by a crash, run again
  later) isn't sent: it would only surprise.
  """
  def too_old?(%Oban.Job{inserted_at: %DateTime{} = at}), do: DateTime.diff(DateTime.utc_now(), at) > 24 * 60 * 60
  def too_old?(_job), do: false

  # The email for one event, from the database as it is now. The push for the same event is
  # `Wx.Push.note/1`: they check the same things, so change both.
  @doc false
  def build(%{"kind" => "invited_list", "membership_id" => id}) do
    with %Wx.ListMembership{status: "pending", deleted_at: nil} = m <- Repo.get(Wx.ListMembership, id),
         %User{} = to <- Repo.get(User, m.user_id),
         %Wx.List{} = list <- Repo.get(Wx.List, m.list_id) do
      Wx.Emails.invitation(to, name(m.invited_by_id), list.title, "list")
    else
      _ -> nil
    end
  end

  def build(%{"kind" => "invited_folder", "membership_id" => id}) do
    with %Wx.FolderMembership{status: "pending", deleted_at: nil} = m <- Repo.get(Wx.FolderMembership, id),
         %User{} = to <- Repo.get(User, m.user_id),
         %Wx.SharedFolder{} = folder <- Repo.get(Wx.SharedFolder, m.shared_folder_id) do
      Wx.Emails.invitation(to, name(m.invited_by_id), folder.title, "folder")
    else
      _ -> nil
    end
  end

  def build(%{"kind" => "emailed_invitation", "link_id" => link_id}) do
    with %Wx.InviteLink{email: email} = link when is_binary(email) <- Repo.get(Wx.InviteLink, link_id),
         url when is_binary(url) <- Wx.InviteLinks.emailed_url(link),
         %User{} = from <- Repo.get(User, link.created_by_id) do
      {kind, title} = if link.list_id, do: {"list", Repo.get(Wx.List, link.list_id).title}, else: {"shared folder", Repo.get(Wx.SharedFolder, link.shared_folder_id).title}
      Wx.Emails.emailed_invitation(email, from.name, title, kind, url)
    else
      _ -> nil
    end
  end

  def build(%{"kind" => "joined_by_link", "link_id" => link_id, "joiner_id" => joiner_id, "to" => to_id}) do
    with %Wx.InviteLink{} = link <- Repo.get(Wx.InviteLink, link_id),
         %User{} = to <- Repo.get(User, to_id),
         %User{} = joiner <- Repo.get(User, joiner_id) do
      title = if link.list_id, do: Repo.get(Wx.List, link.list_id).title, else: Repo.get(Wx.SharedFolder, link.shared_folder_id).title
      Wx.Emails.joined(to, joiner.name, title)
    else
      _ -> nil
    end
  end

  def build(%{"kind" => "comment", "comment_id" => id, "to" => to_id}) do
    with %Wx.Comment{deleted_at: nil} = c <- Repo.get(Wx.Comment, id),
         %Wx.Task{deleted_at: nil} = task <- Repo.get(Wx.Task, c.task_id),
         %User{} = to <- Repo.get(User, to_id),
         true <- Wx.Sync.Reads.member_of_list?(to, task.list_id) do
      Wx.Emails.comment(to, name(c.author_id), task, c.text)
    else
      _ -> nil
    end
  end

  def build(%{"kind" => "mentioned", "comment_id" => id, "to" => to_id}) do
    with %Wx.Comment{deleted_at: nil} = c <- Repo.get(Wx.Comment, id),
         %Wx.Task{deleted_at: nil} = task <- Repo.get(Wx.Task, c.task_id),
         %User{} = to <- Repo.get(User, to_id),
         true <- Wx.Sync.Reads.member_of_list?(to, task.list_id) do
      Wx.Emails.mentioned(to, name(c.author_id), task, c.text)
    else
      _ -> nil
    end
  end

  def build(%{"kind" => kind, "message_id" => id, "to" => to_id}) when kind in ~w(chat_mentioned chat_answered) do
    with %User{} = to <- Repo.get(User, to_id),
         %{} = said <- Wx.ChatPane.said(to, id) do
      if kind == "chat_mentioned",
        do: Wx.Emails.chat_mentioned(to, name(said.author_id), said),
        else: Wx.Emails.chat_answered(to, name(said.author_id), said)
    else
      _ -> nil
    end
  end

  def build(%{"kind" => "assigned", "task_id" => id, "to" => to_id}) do
    with %Wx.Task{deleted_at: nil, assignee_id: ^to_id} = task <- Repo.get(Wx.Task, id),
         %User{} = to <- Repo.get(User, to_id),
         true <- Wx.Sync.Reads.member_of_list?(to, task.list_id) do
      Wx.Emails.assigned(to, name(task.assigned_by_id), task)
    else
      _ -> nil
    end
  end

  def build(%{"kind" => "reminder", "reminder_id" => id}) do
    with %Wx.Reminder{deleted_at: nil} = r <- Repo.get(Wx.Reminder, id),
         %Wx.Task{deleted_at: nil, completed: false} = task <- Repo.get(Wx.Task, r.task_id),
         %User{} = to <- Repo.get(User, r.user_id),
         true <- Wx.Sync.Reads.member_of_list?(to, task.list_id) do
      Wx.Emails.reminder(to, task)
    else
      _ -> nil
    end
  end

  def build(_), do: nil

  defp name(nil), do: "Someone"
  defp name(id), do: (Repo.get(User, id) || %{name: "Someone"}).name
end
