defmodule WxWeb.ListChatLiveTest do
  @moduledoc "A list's chat on the web: opening it, writing, reading, the add field, and what shows while it's closed."
  # Not async: LIST_CHAT is the app's setting.
  use WxWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Wx.SyncHelpers
  import Wx.SelfHostedHelpers, only: [setting: 2]
  import WxWeb.StateOracle
  alias Wx.Api.Router
  alias Wx.{Agents, Repo, UUIDv7}

  defp sign_in(conn, user) do
    token = Wx.Accounts.issue_token(user, "Web")

    conn
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session(:token, token)
    |> Plug.Conn.put_session(:live_socket_id, "token_socket:" <> WxWeb.UserSocket.token_id(token))
  end

  setup %{conn: conn} do
    setting(:list_chat, true)
    [ann, ben] = for name <- ["Ann", "Ben"], do: user!(name)
    list = list!(ann, "Weekend trip")
    share!(ann, list, ben)
    {:ok, conn: sign_in(conn, ann), ann: ann, ben: ben, list: list, path: "/app/lists/#{list.id}"}
  end

  defp say!(user, list, text, more \\ %{}) do
    {:ok, %{object: m}} = Router.call("POST", "messages", Map.merge(%{"id" => UUIDv7.generate(), "list_id" => list.id, "text" => text}, more), user)
    m
  end

  defp claude!(owner, list) do
    {:ok, %{agent: claude}} = Agents.create(owner, "Claude")
    {:ok, _} = Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => list.id, "agent_id" => claude.id, "role" => "editor"}, owner)
    claude
  end

  defp messages(list), do: Repo.all(Wx.Message) |> Enum.filter(&(&1.list_id == list.id)) |> Enum.sort_by(& &1.id) |> Enum.map(& &1.text)
  defp find(view, selector), do: view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query(selector)
  defp bubbles(view), do: for(b <- find(view, "#chat-card .wx-bubble"), do: b |> LazyHTML.query("p") |> LazyHTML.text() |> String.trim())
  defp titles(list), do: Repo.all(Wx.Task) |> Enum.filter(&(&1.list_id == list.id)) |> Enum.map(& &1.title)

  test "the faces open it, × closes it; what's written shows in a run per person", c do
    say!(c.ben, c.list, "Works for me.")
    {:ok, view, _} = live(c.conn, c.path)
    refute has_element?(view, "#chat-card")
    view |> element("#chat-people") |> render_click()
    assert_patch(view, c.path <> "?chat=1")
    assert has_element?(view, "#chat-people[aria-expanded=true]")

    view |> form("#chat-form") |> render_submit(%{"text" => "The cabin is booked"})
    say!(c.ben, c.list, "Great")
    say!(c.ben, c.list, "Who brings the tent?")
    settle(view)
    assert bubbles(view) == ["Works for me.", "The cabin is booked", "Great", "Who brings the tent?"]
    assert Enum.count(find(view, "#chat-card .wx-run")) == 3
    assert Enum.count(find(view, "#chat-card .wx-run.wx-mine")) == 1
    assert_fresh(view, c.conn, c.path <> "?chat=1")

    # (On the page, × is the browser's back when that's the same: floating_chat.js.)
    render_hook(view, "close_chat", %{"beside" => false})
    assert_patch(view, c.path)
    refute has_element?(view, "#chat-card")
    assert has_element?(view, "#chat-float:not([data-place])")
  end

  test "it floats: an open to-do stays open, and Esc closes the chat first", c do
    task = task!(c.ann, c.list, "Buy firewood")
    {:ok, view, _} = live(c.conn, c.path <> "?task=#{task.id}")
    view |> element("#chat-people") |> render_click()
    both = c.path <> "?task=#{task.id}&chat=1"
    assert_patch(view, both)
    assert has_element?(view, "#detail-card") and has_element?(view, "#chat-card")
    assert_fresh(view, c.conn, both)
    render_hook(view, "key", %{"key" => "Escape"})
    assert_patch(view, c.path <> "?task=#{task.id}")
    assert has_element?(view, "#detail-card")
    render_hook(view, "key", %{"key" => "Escape"})
    assert_patch(view, c.path)
  end

  test "the chat stays open when a to-do opens beside it, and closes with its list", c do
    task = task!(c.ann, c.list, "Buy firewood")
    other = list!(c.ann, "Garden")
    {:ok, view, _} = live(c.conn, c.path <> "?chat=1")
    render_hook(view, "row_click", %{"id" => task.id})
    assert_patch(view, c.path <> "?task=#{task.id}&chat=1")
    assert has_element?(view, "#chat-card")
    view |> element("#nav-#{other.id}") |> render_click()
    refute has_element?(view, "#chat-card")
  end

  test "Activity: a mention names its list, opens the chat, and reading it there takes it off the bell", c do
    say!(c.ben, c.list, "The cabin is booked")
    said = say!(c.ben, c.list, "@Ann can you drive?")
    {:ok, view, _} = live(c.conn, "/app/smart/today")
    unread = Wx.Web.unread_activity(c.ann)
    render_click(view, "open_activity", %{})
    event = ~s(#activity .wx-act-comment[phx-click="open_chat_from_activity"])
    head = "#activity .wx-act-head[phx-click=open_chat_from_activity]"
    assert has_element?(view, head <> " .wx-act-who", "Ben") and has_element?(view, head <> " .wx-act-verb", "mentioned you")
    refute has_element?(view, head <> " .wx-act-place")
    assert has_element?(view, event <> " .wx-act-ref-title", "Weekend trip")
    assert has_element?(view, event <> " .wx-act-bubble", said.text)
    assert has_element?(view, event <> " .wx-act-link", "Chat")
    refute render(view) =~ "The cabin is booked"

    view |> element(event) |> render_click()
    assert_patch(view, c.path <> "?chat=1")
    refute has_element?(view, "#activity")
    render_hook(view, "chat_seen", %{"through" => said.id})
    assert Wx.Web.unread_activity(c.ann) == unread - 1
  end

  test "reading it marks it read, on every device", c do
    last = say!(c.ben, c.list, "Works for me.")
    {:ok, view, _} = live(c.conn, c.path)
    assert has_element?(view, "#chat-people .wx-chat-end b", "1")
    # (What was there already doesn't show its words by itself.)
    refute has_element?(view, "#chat-slot[data-open]")
    view |> element("#chat-people") |> render_click()
    assert has_element?(view, "#chat-scroll-#{c.list.id}[data-first-unread='#{last.id}']")
    render_hook(view, "chat_seen", %{"through" => last.id})
    refute has_element?(view, "[data-first-unread]")
    render_hook(view, "close_chat", %{"beside" => true})
    refute has_element?(view, "#chat-people b")
    assert has_element?(view, "#chat-people .icon-bubble-left")
    assert_fresh(view, c.conn, c.path)
  end

  test "a new message comes in with its words and who wrote it, for a while; then how many there are", c do
    {:ok, view, _} = live(c.conn, c.path)
    say!(c.ben, c.list, "The cabin is **booked**")
    settle(view)
    assert has_element?(view, "#chat-slot[data-open] .wx-chat-words", "The cabin is booked")
    assert has_element?(view, "#chat-people .wx-chat-words small", "Ben")
    assert has_element?(view, "#chat-people .wx-chat-face.wx-writes[data-user='#{c.ben.id}']")
    # One is what you're reading; from two it says how many.
    refute has_element?(view, "#chat-people .wx-chat-new b")
    say!(c.ben, c.list, "And the boat")
    settle(view)
    assert has_element?(view, "#chat-people .wx-chat-new", "And the boat")
    assert has_element?(view, "#chat-people .wx-chat-new b", "2")
    :sys.replace_state(view.pid, fn state ->
      {id, at} = state.socket.assigns.chat_known
      put_in(state.socket.assigns.chat_known, {id, at - 9_000})
    end)
    send(view.pid, :chat_due)
    refute has_element?(view, "#chat-slot[data-open]")
    assert has_element?(view, "#chat-people .wx-chat-end b", "2")
  end

  test "@ and a name at the start of the add field writes to the chat, not a to-do", c do
    {:ok, view, _} = live(c.conn, c.path)
    render_change(view, "add_typing", %{"title" => "Ask @Ben tomorrow"})
    refute has_element?(view, ".wx-add-to-do")
    # While the name is being typed it may still be either: nothing to choose for a to-do yet.
    render_change(view, "add_typing", %{"title" => "@Be"})
    refute has_element?(view, ".wx-add-dates")
    render_change(view, "add_typing", %{"title" => "@Ben can you drive tomorrow?"})
    assert has_element?(view, "#add-form.wx-add-message .wx-add-to-do")
    refute has_element?(view, ".wx-add-dates")
    render_submit(view, "add", %{"title" => "@Ben can you drive tomorrow?"})
    assert messages(c.list) == ["@Ben can you drive tomorrow?"]
    assert titles(c.list) == []
    # You see that it was sent, and the field is for to-dos again.
    assert has_element?(view, "#chat-slot[data-open] .wx-chat-words", "@Ben can you drive tomorrow?")
    refute has_element?(view, ".wx-add-to-do")
  end

  test "the bubble in the field makes it a to-do after all, for that text only", c do
    {:ok, view, _} = live(c.conn, c.path)
    render_change(view, "add_typing", %{"title" => "@Ben drives"})
    render_hook(view, "add_mode", %{"mode" => "to_do", "text" => "@Ben drives"})
    refute has_element?(view, ".wx-add-to-do")
    render_submit(view, "add", %{"title" => "@Ben drives"})
    assert messages(c.list) == []
    assert [_] = titles(c.list)
    render_change(view, "add_typing", %{"title" => "@Ben hello"})
    assert has_element?(view, ".wx-add-to-do")
  end

  test "+ ▸ Chat writes any text to it, once", c do
    {:ok, view, _} = live(c.conn, c.path)
    render_hook(view, "add_mode", %{"mode" => "message"})
    assert has_element?(view, "#add-form.wx-add-message input[placeholder='Message Weekend trip…']")
    render_submit(view, "add", %{"title" => "Who drives?"})
    render_submit(view, "add", %{"title" => "Buy firewood"})
    assert messages(c.list) == ["Who drives?"]
    assert titles(c.list) == ["Buy firewood"]
  end

  test "to-dos in a message are by their titles, for those who can see them", c do
    task = task!(c.ben, c.list, "Buy firewood")
    hidden = task!(c.ben, list!(c.ben, "Surprise"), "Bake a cake")
    say!(c.ben, c.list, "wx://task/#{task.id} and wx://task/#{hidden.id}")
    {:ok, view, html} = live(c.conn, c.path <> "?chat=1")
    refute html =~ "Bake a cake"
    assert has_element?(view, "#chat-card a[data-phx-link=patch][href='/app/tasks/#{task.id}']", "Buy firewood")

    # It opens beside the list, and the chat stays.
    view |> element("#chat-card a", "Buy firewood") |> render_click()
    assert_patch(view, c.path <> "?task=#{task.id}&chat=1")
  end

  test "what's sent has the links the field kept", c do
    task = task!(c.ann, c.list, "Buy firewood")
    {:ok, view, _} = live(c.conn, c.path <> "?chat=1")
    linked = "Take [Buy firewood](wx://task/#{task.id})"
    render_submit(view, "message", %{"text" => "Take Buy firewood", "linked" => linked})
    assert messages(c.list) == [linked]
    render_hook(view, "task_offers", %{"query" => "fire"})
    assert_reply(view, %{tasks: [%{title: "Buy firewood"}]})
    render_hook(view, "link_titles", %{"ids" => [task.id, "nonsense"]})
    id = task.id
    assert_reply(view, %{titles: %{^id => "Buy firewood"}})
  end

  test "an agent that's asked: waiting, at work, and done", c do
    claude = claude!(c.ann, c.list)
    {:ok, view, _} = live(c.conn, c.path <> "?chat=1")
    asked = say!(c.ann, c.list, "@Claude split this")
    settle(view)
    assert has_element?(view, ".wx-chat-status", "Waiting for Claude…")
    {:ok, _} = Router.call("POST", "agents/#{claude.id}/claims", %{"message_id" => asked.id}, c.ann)
    settle(view)
    assert has_element?(view, ".wx-chat-status .wx-dots.wx-live")
    assert_fresh(view, c.conn, c.path <> "?chat=1")
    say!(claude, c.list, "Done", %{"answers_id" => asked.id})
    settle(view)
    refute has_element?(view, ".wx-chat-status")
    assert bubbles(view) == ["@Claude split this", "Done"]
  end

  test "an agent that hasn't picked it up for a while: why, and how to start it, for its owner", c do
    claude = claude!(c.ann, c.list)
    asked = say!(c.ann, c.list, "@Claude split this")
    Repo.update!(Ecto.Changeset.change(Repo.get!(Wx.Message, asked.id), created_at: DateTime.add(DateTime.utc_now(), -400) |> DateTime.truncate(:microsecond)))
    {:ok, view, _} = live(c.conn, c.path <> "?chat=1")
    assert has_element?(view, ".wx-chat-status", "hasn’t picked this up yet")
    assert has_element?(view, ".wx-chat-status a[href='/app/settings/agents/#{claude.id}']", "How to start Claude")
    {:ok, bens, _} = live(sign_in(Phoenix.ConnTest.build_conn(), c.ben), c.path <> "?chat=1")
    assert has_element?(bens, ".wx-chat-status", "Ann can start it.")
    refute has_element?(bens, ".wx-chat-status a")
  end

  test "an agent that's connected but hasn't picked it up: its setup prompt, to copy, for its owner", c do
    claude = claude!(c.ann, c.list)
    asked = say!(c.ann, c.list, "@Claude split this")
    Repo.update!(Ecto.Changeset.change(Repo.get!(Wx.Message, asked.id), created_at: DateTime.add(DateTime.utc_now(), -400) |> DateTime.truncate(:microsecond)))
    # As a watching `wx` joins (WxWeb.UserChannel).
    :ok = :pg.join(Wx.Online, claude.id, self())
    {:ok, view, _} = live(c.conn, c.path <> "?chat=1")
    assert has_element?(view, ".wx-chat-status", "It’s connected, so it may be busy or need a new setup.")
    assert has_element?(view, ".wx-chat-status button[data-copy*='--agent #{claude.id}']", "Copy Setup Prompt")
    refute has_element?(view, ".wx-chat-status a")
    {:ok, bens, _} = live(sign_in(Phoenix.ConnTest.build_conn(), c.ben), c.path <> "?chat=1")
    refute has_element?(bens, ".wx-chat-status button")
  end

  test "an empty chat says what it's for, and only names an agent when there's nobody else", c do
    {:ok, _} = Agents.create(c.ann, "Robin")
    says = fn path -> {:ok, view, _} = live(c.conn, path <> "?chat=1"); view |> element("#chat-empty") |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("h3, p, button") |> Enum.map(&String.trim(LazyHTML.text(&1))) end
    everyone = ["Talk about this list", "Everyone on it can read along."]
    assert says.(c.path) == everyone
    claude!(c.ann, c.list)
    assert says.(c.path) == everyone

    own = list!(c.ann, "Ideas")
    assert says.("/app/lists/#{own.id}") == ["It’s just you here", "Add someone to talk to.", "Invite People"]
    claude!(c.ann, own)
    assert says.("/app/lists/#{own.id}") == ["Talk about this list", "Type @ to ask Claude."]
  end

  test "someone who can only view reads it, and the box is off", c do
    viewer = user!("Cleo")
    share!(c.ann, c.list, viewer, "viewer")
    {:ok, view, _} = live(sign_in(Phoenix.ConnTest.build_conn(), viewer), c.path <> "?chat=1")
    assert has_element?(view, "#chat-empty", "Nothing here yet")
    assert has_element?(view, "#chat-text[disabled][placeholder='You can only view this list']")
    refute has_element?(view, "#add-wrap[data-chat]")
    render_submit(view, "message", %{"text" => "Hello"})
    assert messages(c.list) == []
  end

  test "no chat: the Inbox, a list you're alone on has one to start, and a server with it off", c do
    alone = list!(c.ann, "Ideas")
    {:ok, view, _} = live(c.conn, "/app/lists/#{alone.id}")
    render_hook(view, "add_mode", %{"mode" => "message"})
    assert_patch(view, "/app/lists/#{alone.id}?chat=1")
    assert has_element?(view, "#chat-empty", "It’s just you here")

    setting(:list_chat, false)
    {:ok, view, _} = live(c.conn, c.path <> "?chat=1")
    refute has_element?(view, "#chat-card")
    refute has_element?(view, "#chat-people")
    render_submit(view, "add", %{"title" => "@Ben drives"})
    assert [_] = titles(c.list)
  end

  test "a list beside the first has its own chat", c do
    other = list!(c.ann, "Garden")
    share!(c.ann, other, c.ben)
    path = "/app/lists/#{c.list.id}?beside=#{other.id}"
    {:ok, view, _} = live(c.conn, path)
    [pane] = live_children(view) |> Enum.filter(&has_element?(&1, "h1", "Garden"))
    pane |> element("button.wx-chat-button") |> render_click()
    assert_patch(view, path <> "&chat=2")
    assert has_element?(view, "#chat-card[data-list='#{other.id}'][aria-label*=Garden]")
    render_submit(view, "message", %{"text" => "Tulips?"})
    assert messages(other) == ["Tulips?"]
    settle(pane)
    assert has_element?(pane, "button.wx-chat-button[aria-expanded=true]")
    assert has_element?(view, "#chat-people[aria-expanded=false]")
    assert_fresh(view, c.conn, path <> "&chat=2")
    # One chat at a time: the first list's opens in its place.
    view |> element("#chat-people") |> render_click()
    assert_patch(view, path <> "&chat=1")
    assert has_element?(view, "#chat-card[data-list='#{c.list.id}']")
    settle(pane)
    assert has_element?(pane, "button.wx-chat-button[aria-expanded=false]")
    render_hook(view, "close_chat", %{"beside" => true})
    refute has_element?(view, "#chat-card")
  end

  test "a list nobody else is on has Share beside its name, and on a phone in its ⋯", c do
    list = list!(c.ann, "Reading")
    {:ok, view, _} = live(c.conn, "/app/lists/#{list.id}")
    assert has_element?(view, "button.wx-share", "Share")
    view |> element("#menu-share.wx-phone-only") |> render_click()
    assert has_element?(view, ".wx-share-subject", "Reading")
  end

  test "⋯ in the chat opens the list's sharing; the list's own menu has it too", c do
    {:ok, view, _} = live(c.conn, c.path <> "?chat=1")
    refute has_element?(view, "button.wx-share")
    view |> element("#chat-share") |> render_click()
    assert has_element?(view, ".wx-share-subject", "Weekend trip")
    render_click(view, "close_sharing")
    refute has_element?(view, "dialog.wx-share-sheet")
    assert has_element?(view, "#chat-card")
    {:ok, view, _} = live(c.conn, c.path)
    view |> element("#menu-share") |> render_click()
    assert has_element?(view, ".wx-share-subject", "Weekend trip")
  end

  test "earlier messages come a hundred at a time", c do
    for i <- 1..105, do: say!(c.ann, c.list, "Message #{i}")
    {:ok, view, _} = live(c.conn, c.path <> "?chat=1")
    assert length(bubbles(view)) == 100
    view |> element("button", "Show earlier messages") |> render_click()
    assert length(bubbles(view)) == 105
    refute has_element?(view, "button", "Show earlier messages")
  end

  test "your own message is edited in the box, or deleted; what's saved shows for everyone", c do
    m = say!(c.ann, c.list, "Keys on Thursday")
    say!(c.ann, c.list, "Thanks")
    say!(c.ben, c.list, "Works for me.")
    {:ok, view, _} = live(c.conn, c.path <> "?chat=1")
    assert Enum.count(find(view, "#chat-card .wx-page-menu [phx-value-kind=message]")) == 1

    view |> element("#message-#{m.id}-menu button", "Edit") |> render_click()
    assert has_element?(view, "#message-#{m.id}.wx-editing-this")
    assert has_element?(view, "#chat-text[data-edit='#{m.id}'][data-edit-text='Keys on Thursday']")
    view |> element("[aria-label='Stop editing']") |> render_click()
    refute has_element?(view, ".wx-editing-line")

    render_hook(view, "edit_message", %{"id" => m.id})
    view |> form("#chat-form") |> render_submit(%{"text" => "Keys on Friday"})
    refute has_element?(view, ".wx-editing-line")
    assert messages(c.list) == ["Keys on Friday", "Thanks", "Works for me."]
    assert render(view) =~ "edited"
    assert_fresh(view, c.conn, c.path <> "?chat=1")

    view |> element("#message-#{m.id}-menu button", "Delete Message") |> render_click()
    assert bubbles(view) == ["Thanks", "Works for me."]
    assert Repo.get(Wx.Message, m.id).deleted_at
  end

  test "only your own message can be edited; one deleted meanwhile isn't edited any more", c do
    theirs = say!(c.ben, c.list, "Works for me.")
    mine = say!(c.ann, c.list, "Keys on Thursday")
    {:ok, view, _} = live(c.conn, c.path <> "?chat=1")
    render_hook(view, "edit_message", %{"id" => theirs.id})
    refute has_element?(view, ".wx-editing-line")

    render_hook(view, "edit_message", %{"id" => mine.id})
    {:ok, _} = Router.call("DELETE", "messages/#{mine.id}", %{"revision" => mine.revision}, c.ann)
    settle(view)
    refute has_element?(view, ".wx-editing-line")
  end

  test "someone else's message can be reported", c do
    m = say!(c.ben, c.list, "something nasty")
    {:ok, view, _} = live(c.conn, c.path <> "?chat=1")
    view |> element("#message-#{m.id}-menu button", "Report Message…") |> render_click()
    assert view |> element("#report-form") |> render() =~ "Report this message by Ben"
    view |> form("#report-form") |> render_submit(%{"note" => "Rude"})
    assert has_element?(view, "#report-sent")
    Swoosh.TestAssertions.assert_email_sent(subject: "Report: a message by Ben")
  end
end
