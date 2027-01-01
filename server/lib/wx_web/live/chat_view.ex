defmodule WxWeb.ChatView do
  @moduledoc """
  A list's chat on the web, floating over its list as on the Mac (on a phone, as on the iPhone): its button with the
  other people's faces beside the list's name (`button/1`), which grows into a new message for a few seconds, and the
  chat it grows into (`floating/1`, what `Wx.ChatPane.read/5` gives). The events are `WxWeb.AppLive`'s. Where it all is
  and how it moves: assets/js/floating.js and floating_chat.js. How wide the bubbles are, their corners, scrolling and
  writing: assets/js/chat.js. Sizes and colours: the "A list's chat" part of app.css.
  """
  use WxWeb, :html

  import WxWeb.AppLive, only: [agent_ask: 1, avatar: 1, comment_text: 1, comment_when: 3, member_of: 2, page_menu: 1]

  attr :chat, :map, default: nil, doc: "nil: none is open."
  attr :place, :string, default: nil, doc: "The open list it's over."
  attr :users, :map, required: true
  attr :today, :any, required: true
  attr :tz_offset, :integer, required: true
  attr :offers, :map, default: nil, doc: "Your agents that @ offers, in a list with none (Wx.AgentOffers)."
  attr :ask, :map, default: nil, doc: "The one picked: asks before it's added."
  attr :editing, :string, default: nil, doc: "The message of yours whose words are in the box."
  attr :origin, :string, required: true, doc: "This server's address, for an agent's setup prompt."
  attr :mentions, :string, default: nil
  attr :owners, :string, default: nil

  @doc """
  Over the whole page, and only what's drawn of it takes clicks. The card is always there, so that it can close with
  what was in it (floating_chat.js): `chat-over` has the button's faces on their way into the header.
  """
  def floating(assigns) do
    ~H"""
    <aside class="wx-float" id="chat-float" phx-hook="FloatingChat" phx-mounted={JS.ignore_attributes(["class", "style"])} data-place={@place} data-bare={@chat && @chat.runs == []}>
      <div class="wx-float-ground" id="chat-ground" phx-update="ignore"></div>
      <div class="wx-float-shape" id="chat-shape" phx-mounted={JS.ignore_attributes(["style", "class"])}>
        <.chat :if={@chat} {assigns} />
      </div>
      <div class="wx-float-shape wx-float-over" id="chat-over" phx-update="ignore" aria-hidden="true"></div>
    </aside>
    """
  end

  defp chat(assigns) do
    assigns = assign(assigns, empty: assigns.chat.runs == [])

    ~H"""
    <section class="wx-chat" id="chat-card" data-list={@chat.list_id} aria-label={"Chat, #{@chat.title}"} phx-mounted={JS.ignore_attributes(["style"])}>
      <div :if={!@empty} class="wx-chat-scroll" id={"chat-scroll-#{@chat.list_id}"} phx-hook="Chat" phx-mounted={JS.ignore_attributes(["style"])} tabindex="-1"
           data-first-unread={@chat.first_unread} data-last={@chat.last} data-heard={@chat.heard}>
       <div class="wx-chat-messages">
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
      </div>
      <p class="wx-sr" id={"chat-heard-#{@chat.list_id}"} role="status" phx-update="ignore"></p>

      <div :if={@empty} class="wx-chat-empty" id="chat-empty">
        <h3>{elem(empty_words(@chat), 0)}</h3>
        <p>{elem(empty_words(@chat), 1)}</p>
        <button :if={@chat.others == [] and @chat.can_write} type="button" class="wx-chat-pill" phx-click="share_chat"><.icon name="icon-person-2-16" /> Invite People</button>
      </div>

      <%!-- What's under the header and the box is blurred, more the further out. --%>
      <div :for={edge <- ["top", "bottom"]} :if={!@empty} class={"wx-chat-edge wx-chat-edge-" <> edge} id={"chat-edge-" <> edge} phx-update="ignore" aria-hidden="true"><i :for={_ <- 1..5}></i><b></b></div>
      <button :if={!@empty} type="button" class="wx-chat-latest" id="chat-latest" phx-mounted={JS.ignore_attributes(["class", "tabindex"])} tabindex="-1" aria-label="Newest message" title="Newest message"><.icon name="icon-arrow-down" /></button>

      <div class="wx-chat-controls">
        <button type="button" id="chat-share" phx-click="share_chat" aria-label="Share" title="Share"><.icon name="icon-ellipsis" /></button>
        <button type="button" id="chat-close" aria-label="Close chat" title="Close chat (Esc)"><.icon name="icon-xmark" /></button>
      </div>

      <form phx-submit="message" id="chat-form" phx-hook="MessageForm" class={["wx-comment-form", !@chat.can_write && "wx-off", @editing && "wx-editing"]}>
        <div :if={@editing} class="wx-editing-line"><.icon name="icon-pencil" /><span>Editing your message</span><button type="button" phx-click="stop_editing" aria-label="Stop editing" title="Stop editing (Esc)"><.icon name="icon-hero-x-mark" /></button></div>
        <input type="hidden" name="linked" id="chat-linked" phx-update="ignore" />
        <textarea name="text" id="chat-text" rows="1" placeholder={if @chat.can_write, do: "Message #{@chat.title}…", else: "You can only view this list"} disabled={!@chat.can_write} autocomplete="off" phx-hook="GrowingField" class="wx-growing"
                  aria-label={"Message #{@chat.title}"} data-list={@chat.list_id} data-edit={@editing} data-edit-text={@editing && words(@chat, @editing)} data-agent-offers={@offers && Jason.encode!(@offers.offers)} data-mentions={@mentions} data-mention-owners={@owners}
                  aria-autocomplete="list" aria-controls="chat-mentions" phx-mounted={JS.ignore_attributes(["aria-activedescendant", "style"])}></textarea>
        <button class="wx-send wx-chat-send" aria-label={if @editing, do: "Save", else: "Send"} title={if @editing, do: "Save (or press Return)", else: "Send (or press Return)"}><.icon name={if @editing, do: "icon-checkmark", else: "icon-arrow-up"} /></button>
        <ul id="chat-mentions" class="wx-mentions" role="listbox" aria-label="Mention" phx-update="ignore" hidden></ul>
        <.agent_ask :if={@ask && @ask.chat} ask={@ask} />
      </form>
      <%!-- The card's bottom edge: dragged, the chat is as tall as you want it (not on a phone). --%>
      <div :if={!@empty} class="wx-chat-height" id="chat-height" role="slider" aria-orientation="vertical" aria-label="Chat height" aria-valuemin="240" aria-valuemax="2000" aria-valuenow="440" tabindex="0" phx-mounted={JS.ignore_attributes(["aria-valuenow", "aria-valuemax"])}></div>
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
  defp empty_words(%{only_agent: nil}), do: {"Talk about this list", "Everyone on it can read along."}
  defp empty_words(%{only_agent: name}), do: {"Talk about this list", "Type @ to ask #{name}."}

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

  attr :people, :list, required: true, doc: "The other people, who's here first: `%{user_id, state}`."
  attr :glance, :map, default: nil
  attr :users, :map, required: true
  attr :open, :boolean, required: true
  attr :list_id, :string, required: true
  attr :dom, :string, required: true

  @doc """
  The chat's button: the faces of three of the other people, and a bubble, or how many messages you haven't read.
  `glance` (Wx.ChatPane.glance/4): a new message's words are in it for a while, and it grows to show them.
  """
  def button(%{people: people, glance: glance} = assigns) do
    faces = Enum.take(people, 3)
    writer = glance && glance.user_id
    unread = if(glance, do: glance.unread, else: 0)

    assigns =
      assign(assigns,
        faces: faces,
        writer: writer,
        extra: writer && not Enum.any?(faces, &(&1.user_id == writer)),
        more: length(people) - length(faces),
        count: count(unread),
        # Beside a new message from two: one is what you're reading.
        new: if(unread > 1, do: count(unread)),
        says: Enum.join(["Chat with " <> in_words(for(p <- people, do: member_of(assigns.users, p.user_id).plain)), unread > 0 && "#{unread} unread", glance && glance.open && says(glance, assigns.users)] |> Enum.filter(& &1), ". ")
      )

    ~H"""
    <span class="wx-chat-slot" id={@dom <> "chat-slot"} phx-hook="ChatButton" data-list={@list_id} data-open={@glance && @glance.open}>
      <button type="button" class="wx-chat-button" id={@dom <> "chat-people"} phx-click="toggle_chat" phx-mounted={JS.ignore_attributes(["style"])} aria-label={@says} aria-expanded={to_string(@open)}>
        <span class="wx-chat-faces" style={"--faces: #{length(@faces)}"}>
          <span :for={{p, i} <- Enum.with_index(@faces)} class={["wx-chat-face", p.state && "wx-#{p.state}", p.user_id == @writer && "wx-writes"]} style={"--i: #{i}"} data-user={p.user_id} title={here(member_of(@users, p.user_id).plain, p.state)}>
            <.face user={@users[p.user_id]} users={@users} size={20} id={@dom <> "chat-button-" <> p.user_id} live_until={if p.user_id == @writer, do: @glance.live_until} list={@list_id} />
          </span>
          <span :if={@extra} class="wx-chat-face wx-writes wx-extra" data-user={@writer}><.face user={@users[@writer]} users={@users} size={20} id={@dom <> "chat-button-" <> @writer} live_until={@glance.live_until} list={@list_id} /></span>
        </span>
        <span :if={@more > 0} class="wx-chat-more">+{@more}</span>
        <span class="wx-chat-end"><.icon :if={!@count} name="icon-bubble-left" /><b :if={@count}>{@count}</b></span>
        <span :if={@glance} class={["wx-chat-new", @glance.status && "wx-status"]}>
          <span class="wx-chat-words"><span>{@glance.words}</span><small>{member_of(@users, @writer).spoken}</small></span>
          <b :if={@new}>{@new}</b>
        </span>
      </button>
    </span>
    """
  end

  defp count(0), do: nil
  defp count(n), do: if(n > 99, do: "99+", else: to_string(n))

  defp here(name, :active), do: "#{name} is here"
  defp here(name, :idle), do: "#{name} is here (idle)"
  defp here(name, nil), do: name

  defp says(%{status: true, words: words}, _users), do: words
  defp says(glance, users), do: "#{member_of(users, glance.user_id).plain}: #{glance.words}"

  # "Ann, Ben and Claude"
  defp in_words([one]), do: one
  defp in_words(names), do: Enum.join(Enum.drop(names, -1), ", ") <> " and " <> List.last(names)
end
