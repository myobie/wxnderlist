defmodule Wx.Reports do
  @moduledoc """
  Reporting an invitation, a comment, a message in a list's chat or a person (docs/features.md, Report and block). A
  report is an email to whoever runs the server (`SUPPORT_EMAIL`; on our servers
  support@wxnderlist.app): who reported, who was reported, what (the invitation's
  list or folder title, the comment's or message's text), when, and the reporter's note.
  Nothing is stored. Without `SUPPORT_EMAIL` (a self-hosted server that hasn't
  set it) the report is only logged, by kind and ids, never its words.

  `block: true` also blocks the person reported (`Wx.Blocks.create/2`).
  Reports are rate-limited (`report` in fixtures/rates.json).

  Params: `kind` ("invitation", "comment", "message" or "person") and its id
  (`list_membership_id` or `folder_membership_id`, `comment_id`, `message_id`, `user_id`),
  `note` (optional), `block` (optional), and with `block` a `block_id` (the
  new block's UUIDv7; made here when left out).
  """

  require Logger
  alias Wx.{FolderMembership, ListMembership, Repo, User}

  def support_email do
    case Application.get_env(:wxnderlist, :support_email) do
      address when is_binary(address) and address != "" -> address
      _ -> nil
    end
  end

  @doc """
  Makes the report. `{:ok, %{sent: boolean, block: result | nil}}`: `sent` is
  whether an email went (false when the server has no support address, or the
  email failed: it's in the log then); `block` the block's write when one was asked for.
  """
  def report(%User{} = reporter, params) do
    note = params |> Map.get("note") |> then(&if(is_binary(&1), do: String.trim(&1), else: ""))

    with :ok <- Wx.Limits.check(:report_note_length, String.length(note), "That note is too long", 0),
         {:ok, about} <- about(reporter, params),
         :ok <- if(about.person.id == reporter.id, do: {:error, {:invalid, "You can't report yourself."}}, else: :ok),
         {:ok, block} <- maybe_block(reporter, about.person, params) do
      sent = deliver(reporter, about, note)
      {:ok, %{sent: sent, block: block}}
    end
  end

  # What's reported, and who: only what the reporter can see.
  defp about(reporter, %{"kind" => "invitation", "list_membership_id" => id}) when is_binary(id) do
    with %ListMembership{user_id: uid} = m when uid == reporter.id <- valid(id) && Repo.get(ListMembership, id),
         %Wx.List{} = list <- Repo.get(Wx.List, m.list_id),
         %User{} = person <- m.invited_by_id && Repo.get(User, m.invited_by_id) do
      {:ok, %{kind: "invitation", person: person, place: "the list “#{list.title}”", text: nil, at: Wx.UUIDv7.timestamp(m.id)}}
    else
      _ -> {:error, :not_found}
    end
  end

  defp about(reporter, %{"kind" => "invitation", "folder_membership_id" => id}) when is_binary(id) do
    with %FolderMembership{user_id: uid} = m when uid == reporter.id <- valid(id) && Repo.get(FolderMembership, id),
         %Wx.SharedFolder{} = folder <- Repo.get(Wx.SharedFolder, m.shared_folder_id),
         %User{} = person <- m.invited_by_id && Repo.get(User, m.invited_by_id) do
      {:ok, %{kind: "invitation", person: person, place: "the folder “#{folder.title}”", text: nil, at: Wx.UUIDv7.timestamp(m.id)}}
    else
      _ -> {:error, :not_found}
    end
  end

  defp about(reporter, %{"kind" => "comment", "comment_id" => id}) when is_binary(id) do
    with %Wx.Comment{deleted_at: nil} = c <- valid(id) && Repo.get(Wx.Comment, id),
         true <- Wx.Sync.Reads.readable_list?(reporter, c.list_id),
         %User{} = person <- Repo.get(User, c.author_id) do
      task = Repo.get(Wx.Task, c.task_id)
      list = Repo.get(Wx.List, c.list_id)
      place = "on “#{task && task.title}” in the list “#{list && list.title}”"
      {:ok, %{kind: "comment", person: person, place: place, text: c.text, at: Wx.UUIDv7.timestamp(c.id)}}
    else
      _ -> {:error, :not_found}
    end
  end

  defp about(reporter, %{"kind" => "message", "message_id" => id}) when is_binary(id) do
    with [%Wx.Message{} = m] <- if(valid(id) && Wx.Messages.on?(), do: Wx.Messages.by_ids(reporter, [id]), else: []),
         %User{} = person <- Repo.get(User, m.author_id) do
      list = Repo.get(Wx.List, m.list_id)
      {:ok, %{kind: "message", person: person, place: "in the chat of the list “#{list && list.title}”", text: m.text, at: Wx.UUIDv7.timestamp(m.id)}}
    else
      _ -> {:error, :not_found}
    end
  end

  # Someone you share a list or folder with, or have blocked (they may share nothing with you now).
  defp about(reporter, %{"kind" => "person", "user_id" => id}) when is_binary(id) do
    person =
      valid(id) &&
        (List.first(Wx.Sync.Reads.users_by_ids(reporter, [id])) ||
           (Wx.Blocks.blocks?(reporter.id, id) && Repo.get(User, id)))

    case person do
      %User{} = person -> {:ok, %{kind: "person", person: person, place: nil, text: nil, at: nil}}
      _ -> {:error, :not_found}
    end
  end

  defp about(_reporter, _params),
    do: {:error, {:invalid, "Say what you're reporting: kind (invitation, comment, message or person) and its id."}}

  defp valid(id), do: Wx.UUIDv7.valid?(id)

  defp maybe_block(reporter, person, %{"block" => true} = params) do
    case Wx.Blocks.create(reporter, %{"id" => params["block_id"] || Wx.UUIDv7.generate(), "blocked_user_id" => person.id}) do
      {:ok, result} -> {:ok, result}
      error -> error
    end
  end

  defp maybe_block(_reporter, _person, _params), do: {:ok, nil}

  defp deliver(reporter, about, note) do
    case support_email() do
      nil ->
        Logger.warning("report (no SUPPORT_EMAIL, so not emailed): #{about.kind} of #{about.person.id} by #{reporter.id}")
        false

      address ->
        match?({:ok, _}, reporter |> email(address, about, note) |> Wx.Mailer.send("report"))
    end
  end

  @doc false
  def email(reporter, address, about, note) do
    import Swoosh.Email

    what =
      case about.kind do
        "invitation" -> "An invitation to #{about.place}"
        "comment" -> "A comment #{about.place}"
        "message" -> "A message #{about.place}"
        "person" -> "A person"
      end

    new()
    |> to(address)
    |> from(Application.get_env(:wxnderlist, :mail_from))
    |> reply_to({reporter.name, reporter.email})
    |> subject("Report: #{subject(about)}")
    |> text_body("""
    #{what} was reported.

    Reported: #{person(about.person)}
    Reported by: #{person(reporter)}
    #{if about.at, do: "Sent: #{DateTime.to_iso8601(about.at)}\n", else: ""}Reported at: #{DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()}
    #{if about.text, do: "\nThe #{about.kind}:\n#{about.text}\n", else: ""}
    Their note: #{if note == "", do: "(none)", else: "\n" <> note}

    Server: #{Wx.Emails.url("/")}
    """)
  end

  defp subject(%{kind: "invitation", person: p}), do: "an invitation from #{p.name}"
  defp subject(%{kind: "comment", person: p}), do: "a comment by #{p.name}"
  defp subject(%{kind: "message", person: p}), do: "a message by #{p.name}"
  defp subject(%{kind: "person", person: p}), do: p.name

  defp person(%User{} = u), do: "#{u.name} <#{u.email}> (#{u.kind}, id #{u.id}#{if u.owner_id, do: ", owned by #{u.owner_id}", else: ""})"
end
