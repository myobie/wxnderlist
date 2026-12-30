defmodule WxWeb.ChatView do
  @moduledoc """
  A list's chat on the web: the pane it opens in (`chat/1`, what `Wx.ChatPane.read/6` gives) and what shows of it
  beside the list's people while it's closed (`glance/1`). The events are `WxWeb.AppLive`'s; how wide the bubbles
  are, their corners, scrolling and writing are assets/js/chat.js; sizes and colours the "A list's chat" part of app.css.
  """
  use WxWeb, :html

  import WxWeb.AppLive, only: [agent_ask: 1, avatar: 1, comment_text: 1, comment_when: 3, member_of: 2, page_menu: 1]

  alias Wx.ListChat

  attr :chat, :map, required: true
  attr :users, :map, required: true
  attr :today, :any, required: true
  attr :tz_offset, :integer, required: true
  attr :offers, :map, default: nil, doc: "Your agents to add, in a list with none (Wx.AgentOffers)."
  attr :ask, :map, default: nil, doc: "The one picked: asks before it's added."
  attr :editing, :string, default: nil, doc: "The message of yours whose words are in the box."
  attr :origin, :string, required: true, doc: "This server's address, for an agent's setup prompt."
  attr :mentions, :string, required: true
  attr :owners, :string, required: true

  def chat(assigns) do
    assigns = assign(assigns, empty: assigns.chat.runs == [], several: assigns.offers != nil and length(assigns.offers.offers) > 1)

    ~H"""
    <section class="wx-card wx-chat" id="chat-card" aria-label={"Chat, #{@chat.title}"}>
      <header class="wx-chat-head">
        <h2 title={@chat.title}>{@chat.title}</h2>
        <button :if={@chat.others != []} type="button" class="wx-chat-people" phx-click="share_chat" aria-label={"Share #{@chat.title}"}>
          <span :for={id <- Enum.take(@chat.others, 3)} class="wx-here"><.avatar user={@users[id]} users={@users} size={24} /></span>
        </button>
        <button type="button" class="wx-chat-add" id="chat-add" phx-click="share_chat" aria-label="Add people" title="Add people"><.icon name="icon-plus" /></button>
      </header>

      <div :if={!@empty} class="wx-chat-scroll" id={"chat-scroll-#{@chat.list_id}"} phx-hook="Chat" phx-mounted={JS.ignore_attributes(["style"])} tabindex="-1"
           data-first-unread={@chat.first_unread} data-last={@chat.last} data-heard={@chat.heard}>
        <button :if={@chat.more} type="button" class="wx-chat-older" phx-click="older_messages">Show earlier messages</button>
        <div :for={run <- @chat.runs} class={["wx-run", run.mine && "wx-mine"]} id={"run-#{run.id}"}>
          <%= for m <- run.messages do %>
            <% who = who(m, @users, @today, @tz_offset) %>
            <div class={["wx-bubble", @editing == m.id && "wx-editing-this"]} id={"message-#{m.id}"} tabindex="0" role="group" aria-label={who} phx-hook="ChatMessage">
              <p class="wx-comment-text"><.comment_text spans={m.spans} /></p>
              <.page_menu dom={"message-#{m.id}"}>
                <button type="button" role="menuitem" data-copy={m.plain} phx-click={JS.dispatch("wx:copy")}>Copy Text</button>
                <button :if={run.mine and @chat.can_write} type="button" role="menuitem" phx-click={JS.push("edit_message", value: %{id: m.id}) |> JS.focus(to: "#chat-text")}>Edit</button>
                <button :if={run.mine and @chat.can_write} type="button" role="menuitem" phx-click="delete_message" phx-value-id={m.id} class="wx-menu-danger">Delete Message</button>
                <button :if={!run.mine} type="button" role="menuitem" phx-click="open_report" phx-value-kind="message" phx-value-id={m.id}>Report Message…</button>
              </.page_menu>
            </div>
            <span class="wx-chat-who" aria-hidden="true">{who}</span>
          <% end %>
          <.status origin={@origin} :if={run.status} status={run.status} />
          <span :if={!run.mine} class="wx-run-face"><.face user={@users[run.author_id]} users={@users} size={20} id={"chat-face-#{run.id}"} live_until={run.status && run.status.live && run.status.live_until} list={@chat.list_id} /></span>
        </div>
      </div>
      <p class="wx-sr" id={"chat-heard-#{@chat.list_id}"} role="status" phx-update="ignore"></p>

      <div :if={@empty} class="wx-chat-empty" id="chat-empty">
        <.avatar :if={@chat.agent} user={@users[@chat.agent.id]} users={@users} size={32} />
        <h3>{elem(empty_words(@chat), 0)}</h3>
        <p>{elem(empty_words(@chat), 1)}</p>
        <button :for={q <- @chat.questions} type="button" class="wx-chat-pill" phx-click={JS.dispatch("wx:write", to: "#chat-text", detail: %{text: ListChat.ask(q, @chat.agent.name)})}>{q}</button>
        <button :if={@chat.others == [] and @chat.can_write} type="button" class="wx-chat-pill" phx-click="share_chat"><.icon name="icon-person-2-16" /> Invite People</button>
        <%= if @offers && !@several do %>
          <% [offer] = @offers.offers %>
          <button type="button" class="wx-chat-pill" id="chat-add-agent" phx-click="ask_agent" phx-value-agent={offer.id || ""} phx-value-for="chat">
            <.icon :if={!offer.id} name="icon-agents-outline" /><.avatar :if={@chat.offered} user={@chat.offered} users={@users} size={16} /> {if offer.id, do: "Add #{offer.name}", else: "Add an Agent"}
          </button>
        <% end %>
        <details :if={@several} class="wx-more wx-chat-agents" id="chat-agents">
          <summary class="wx-chat-pill"><.icon name="icon-agents-outline" /> Add an Agent</summary>
          <div class="wx-menu">
            <button :for={o <- @offers.offers} type="button" phx-click="ask_agent" phx-value-agent={o.id} phx-value-for="chat">{o.name}</button>
            <hr />
            <.link patch={"/app/settings/agents/new?to=#{@offers.place.kind}:#{@offers.place.id}"}>New Agent…</.link>
          </div>
        </details>
      </div>

      <form phx-submit="message" id="chat-form" phx-hook="MessageForm" class={["wx-comment-form", !@chat.can_write && "wx-off", @editing && "wx-editing"]}>
        <div :if={@editing} class="wx-editing-line"><.icon name="icon-pencil" /><span>Editing your message</span><button type="button" phx-click="stop_editing" aria-label="Stop editing" title="Stop editing (Esc)"><.icon name="icon-hero-x-mark" /></button></div>
        <input type="hidden" name="linked" id="chat-linked" phx-update="ignore" />
        <textarea name="text" id="chat-text" rows="1" placeholder={if @chat.can_write, do: "Message #{@chat.title}…", else: "You can only view this list"} disabled={!@chat.can_write} autocomplete="off" phx-hook="GrowingField" class="wx-growing"
                  aria-label={"Message #{@chat.title}"} data-list={@chat.list_id} data-edit={@editing} data-edit-text={@editing && words(@chat, @editing)} data-agent-offers={@offers && Jason.encode!(@offers.offers)} data-mentions={@mentions} data-mention-owners={@owners}
                  aria-autocomplete="list" aria-controls="chat-mentions" phx-mounted={JS.ignore_attributes(["aria-activedescendant", "style"])}></textarea>
        <button class="wx-send" title={if @editing, do: "Save (or press Return)", else: "Send (or press Return)"}>{if @editing, do: "Save", else: "Send"}</button>
        <ul id="chat-mentions" class="wx-mentions" role="listbox" aria-label="Mention" phx-update="ignore" hidden></ul>
        <.agent_ask :if={@ask && @ask.task_id == nil} ask={@ask} />
      </form>
    </section>
    """
  end

  defp words(chat, id), do: Enum.find_value(chat.runs, fn run -> Enum.find_value(run.messages, &(&1.id == id && &1.text)) end)

  # "Ben · 14:05 · edited"; an agent's says whose it is.
  defp who(message, users, today, offset) do
    [member_of(users, message.author_id).spoken, comment_when(message, today, offset), message.edited_at && "edited"]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end

  defp empty_words(%{can_write: false}), do: {"Nothing here yet", "You can read what people write about this list."}
  defp empty_words(%{others: []}), do: {"It’s just you here", "Add someone to talk to."}
  defp empty_words(%{agent: nil}), do: {"Talk about this list", "Everyone on it can read along."}
  defp empty_words(%{agent: agent}), do: {"Talk about this list", "Everyone on it can read along. Type @ to ask #{agent.name}."}

  attr :status, :map, required: true
  attr :origin, :string, required: true

  # What an agent does with what it was asked: three dots while it works, else a line.
  defp status(%{status: %{doing: :working}} = assigns) do
    ~H"""
    <div class="wx-bubble wx-chat-status" role="group" aria-label={"#{@status.name}: #{@status.text}"}><span class={["wx-dots", @status.live && "wx-live"]}><i></i><i></i><i></i></span></div>
    """
  end

  defp status(assigns) do
    ~H"""
    <div class={["wx-bubble wx-chat-status", @status.detail && "wx-late"]} role="group" aria-label={@status.name}>
      <p>{@status.text}</p>
      <p :if={@status.detail} class="wx-chat-detail">{@status.detail}</p>
      <button :if={@status.setup} type="button" class="wx-chat-pill" data-copy={Wx.Agents.watch_prompt(@status.setup, Wx.Agents.server_address(@origin))} data-copied="Copied the prompt." phx-click={JS.dispatch("wx:copy")}>Copy Setup Prompt</button>
      <.link :if={@status.detail && @status.mine && !@status.setup} patch={"/app/settings/agents/#{@status.agent_id}"} class="wx-chat-pill">How to start {@status.name}</.link>
    </div>
    """
  end

  attr :user, :map, required: true
  attr :users, :map, required: true
  attr :size, :integer, required: true
  attr :id, :string, required: true
  attr :live_until, :any, default: nil
  attr :list, :string, required: true

  # Someone's face; an agent's eyes move while it's at work.
  defp face(assigns) do
    ~H"""
    <.avatar user={@user} users={@users} size={@size} id={@id} status={@live_until && "working"} live_until={@live_until} task={@list} quiet />
    """
  end

  attr :glance, :map, required: true
  attr :users, :map, required: true
  attr :list_id, :string, required: true
  attr :dom, :string, required: true

  @doc """
  Beside the list's people while its chat is closed: a face, how many messages are unread, and for a while the
  words (else while it's pointed at). A click opens the chat.
  """
  def glance(assigns) do
    assigns = assign(assigns, says: says(assigns.glance, assigns.users))

    ~H"""
    <button type="button" class={["wx-glance", @glance.open && "wx-open", @glance.status && "wx-status"]} id={@dom <> "chat-glance"} phx-hook="ChatGlance" phx-click="toggle_chat" phx-mounted={JS.ignore_attributes(["data-tight"])} aria-label={@says}>
      <.face user={@users[@glance.user_id]} users={@users} size={22} id={@dom <> "chat-glance-face"} live_until={@glance.live_until} list={@list_id} />
      <span :if={@glance.words} class="wx-glance-words"><span>{@glance.words}</span></span>
      <span :if={@glance.unread > 0} class="wx-glance-count">{if @glance.unread > 99, do: "99+", else: @glance.unread}</span>
    </button>
    """
  end

  defp says(glance, users) do
    name = member_of(users, glance.user_id).plain
    words = if(glance.status, do: glance.words, else: Enum.join(Enum.reject([name, glance.words], &is_nil/1), ": "))
    if glance.unread > 0, do: "#{words}. #{glance.unread} unread. Open the chat", else: "#{words}. Open the chat"
  end
end
