defmodule WxWeb.Reporting do
  @moduledoc """
  Report or block, on the web (docs/features.md, Report and block): one dialog, opened from
  an invitation, a person in a sharing sheet, or someone else's comment or chat message. It reports
  through `POST /reports` (with an optional note, and "also block"), or blocks
  through `POST /blocks`, like the apps. `WxWeb.AppLive` holds the session state
  (`reporting`: what's being reported, nil when the dialog is closed) and passes
  its events here.
  """

  use Phoenix.Component
  import Phoenix.LiveView, only: [push_patch: 2]
  alias Phoenix.LiveView.JS
  alias Wx.{Repo, User}

  @doc """
  What `open_report` with these values reports, or nil when it's gone or not
  the user's to report: `%{kind, params, person_id, name, blocked, sent}`.
  Values: `kind` ("list_invitation", "folder_invitation", "comment", "message" or "person") and `id`.
  """
  def target(%User{} = user, %{"kind" => kind, "id" => id}) when is_binary(id) do
    if Wx.UUIDv7.valid?(id), do: target(user, kind, id)
  end

  def target(_user, _params), do: nil

  defp target(user, "list_invitation", id) do
    with %{user_id: uid, invited_by_id: by} when uid == user.id and is_binary(by) <- Repo.get(Wx.ListMembership, id),
         do: about(user, %{"kind" => "invitation", "list_membership_id" => id}, by, "invitation")
  end

  defp target(user, "folder_invitation", id) do
    with %{user_id: uid, invited_by_id: by} when uid == user.id and is_binary(by) <- Repo.get(Wx.FolderMembership, id),
         do: about(user, %{"kind" => "invitation", "folder_membership_id" => id}, by, "invitation")
  end

  # Only a comment you can read, and only someone you share (or shared) something with:
  # the dialog shows their name, which any id would otherwise give away.
  defp target(user, "comment", id) do
    with %Wx.Comment{author_id: by, list_id: list_id, deleted_at: nil} when by != user.id <- Repo.get(Wx.Comment, id),
         true <- Wx.Sync.Reads.readable_list?(user, list_id),
         do: about(user, %{"kind" => "comment", "comment_id" => id}, by, "comment"),
         else: (_ -> nil)
  end

  defp target(user, "message", id) do
    with true <- Wx.Messages.on?(),
         [%{author_id: by}] when by != user.id <- Wx.Messages.by_ids(user, [id]),
         do: about(user, %{"kind" => "message", "message_id" => id}, by, "message"),
         else: (_ -> nil)
  end

  defp target(user, "person", id) do
    if id != user.id and Wx.Blocks.known?(user, id), do: about(user, %{"kind" => "person", "user_id" => id}, id, "person")
  end

  defp target(_user, _kind, _id), do: nil

  defp about(user, params, person_id, what) do
    case Repo.get(User, person_id) do
      %User{} = person -> %{what: what, params: params, person_id: person_id, name: person.name, blocked: Wx.Blocks.blocks?(user.id, person_id), sent: false}
      nil -> nil
    end
  end

  @doc "Sends the report (`note`, and `block` when ticked). The dialog then says thanks, or shows why not."
  def send_report(socket, params) do
    %{reporting: r, current_user: user} = socket.assigns
    block? = params["block"] == "true" and not r.blocked
    body = Map.merge(r.params, %{"note" => params["note"] || "", "block" => block?})

    case Wx.Web.api(user, "POST", "reports", body) do
      {:ok, _} -> {:ok, socket |> assign(reporting: %{r | sent: true, blocked: r.blocked or block?}) |> after_block(block?)}
      {:error, message} -> {:error, message}
    end
  end

  @doc "Blocks the person without reporting."
  def block(socket) do
    %{reporting: r, current_user: user} = socket.assigns

    case Wx.Web.api(user, "POST", "blocks", %{"id" => Wx.UUIDv7.generate(), "blocked_user_id" => r.person_id}) do
      {:ok, _} -> {:ok, socket |> assign(reporting: nil) |> after_block(true)}
      {:error, message} -> {:error, message}
    end
  end

  # Blocking from an open invitation declines it: the list it was for is gone from here.
  defp after_block(socket, true), do: if(socket.assigns[:invitation], do: push_patch(socket, to: "/app"), else: socket)
  defp after_block(socket, false), do: socket

  attr :reporting, :map, required: true

  @doc "The Report or block dialog's body."
  def report_form(assigns) do
    ~H'''
    <div :if={@reporting.sent} id="report-sent" class="wx-share-form">
      <p>Thanks for telling us. We'll look at it soon.</p>
      <p :if={@reporting.blocked} class="wx-quiet">{@reporting.name} is blocked: their invitations won't reach you. Settings lists who you've blocked.</p>
      <footer class="wx-share-foot"><span class="wx-grow"></span><button type="button" phx-click="close_report">Done</button></footer>
    </div>
    <form :if={!@reporting.sent} id="report-form" phx-submit="send_report" class="wx-share-form">
      <p>{intro(@reporting)}</p>
      <p class="wx-quiet">We'll see who you are, who you're reporting, {what(@reporting)} and your note. They won't know you reported them.</p>
      <textarea name="note" id="report-note" rows="3" maxlength={Wx.Limits.get(:report_note_length)} placeholder="What happened? (optional)" aria-label="Note" phx-mounted={JS.focus()}></textarea>
      <label :if={!@reporting.blocked} class="wx-share-row">
        <input type="checkbox" name="block" value="true" id="report-block" checked={@reporting.what == "invitation"} />
        <span class="wx-grow">Also block {@reporting.name}</span>
      </label>
      <p :if={@reporting.blocked} class="wx-quiet">You've blocked {@reporting.name}.</p>
      <footer class="wx-share-foot">
        <button :if={!@reporting.blocked} type="button" class="wx-quiet" id="report-block-only" phx-click="block_person"
                data-confirm={"Block #{@reporting.name}? Their invitations won't reach you, and any waiting are declined. They aren't told. You can unblock them in Settings."}>Block without reporting</button>
        <span class="wx-grow"></span>
        <button type="button" class="wx-quiet" phx-click="close_report">Cancel</button>
        <button type="submit" id="report-send">Report</button>
      </footer>
    </form>
    '''
  end

  defp intro(%{what: "invitation", name: name}), do: "Report this invitation from #{name} to the people who run Wxnderlist?"
  defp intro(%{what: "comment", name: name}), do: "Report this comment by #{name} to the people who run Wxnderlist?"
  defp intro(%{what: "message", name: name}), do: "Report this message by #{name} to the people who run Wxnderlist?"
  defp intro(%{what: "person", name: name}), do: "Report #{name} to the people who run Wxnderlist?"

  defp what(%{what: "invitation"}), do: "the list or folder's name"
  defp what(%{what: "comment"}), do: "the comment"
  defp what(%{what: "message"}), do: "the message"
  defp what(%{what: "person"}), do: "when you report"
end
