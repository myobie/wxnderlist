defmodule WxWeb.PeoplePane do
  @moduledoc """
  Settings ▸ People and Settings ▸ This Server, for the admins of a self-hosted server
  (`Wx.People`): the people with a search, a page for each and for adding one, and how the server
  is doing.

  Anywhere else, and for anyone else, these pages are a 404 (`WxWeb.Auth.server_admin/2`), and
  each event here (`WxWeb.Auth.still_server_admin/1`), and each event, patch and message of the page
  it's on (`WxWeb.Auth.on_mount(:require_server_admin)`), first checks that this is still an admin. It shows nothing of anyone's lists, to-dos or
  files, and no secrets.

  What's kept here and not in the database: the question being asked, what just happened and a
  new sign-in link, all about the person selected and gone when you leave them.
  """
  use WxWeb, :live_component
  alias Wx.{People, SelfHosted}
  alias WxWeb.SettingsPage

  @base "/app/settings/people"

  @impl true
  def mount(socket) do
    # The page it's on gets the message, and has this read again (AppLive, :people_changed).
    if connected?(socket), do: Phoenix.PubSub.subscribe(Wx.PubSub, People.topic())
    {:ok, assign(socket, about: nil, confirm: nil, link: nil, done: nil, error: nil, new: %{}, server: nil, tested: nil)}
  end

  # Every page is an address: …/people?q=ann&page=2, …/people/new?email=…, …/people/server, …/people/<id>.
  # `at.page` is :index, :new, :server or someone's id.
  @impl true
  def update(%{at: %{page: selected, params: params, section: section}} = assigns, socket) do
    there = socket.assigns.about == selected
    socket = assign(socket, current_user: assigns.current_user, token: assigns.token, section: section, q: String.trim(params["q"] || ""), page: page(params["page"]), selected: selected)
    # Going to someone else leaves the question, the link and the note behind.
    socket = if there, do: socket, else: assign(socket, about: selected, confirm: nil, link: nil, done: nil, error: nil)
    socket = if selected == :new and not there, do: assign(socket, new: %{"email" => params["email"] || "", "name" => ""}), else: socket
    {:ok, socket |> load() |> check_server()}
  end

  defp page(text) do
    case Integer.parse(text || "1") do
      {n, ""} when n > 0 -> n
      _ -> 1
    end
  end

  defp load(socket) do
    me = socket.assigns.current_user
    {:ok, %{people: people, total: total, page: page, pages: pages}} = People.list(me, search: socket.assigns.q, page: socket.assigns.page)

    person =
      with id when is_binary(id) <- socket.assigns.selected, {:ok, person} <- People.get(me, id), do: person, else: (_ -> nil)

    assign(socket, people: people, total: total, page: page, pages: pages, person: person)
  end

  # Looking at storage can take seconds when it's down, so the page doesn't wait for it.
  defp check_server(%{assigns: %{selected: :server, server: nil}} = socket) do
    if connected?(socket), do: start_async(socket, :server, &SelfHosted.status/0), else: socket
  end

  defp check_server(socket), do: socket

  @impl true
  def handle_async(:server, {:ok, status}, socket), do: {:noreply, assign(socket, server: status)}
  def handle_async(:server, {:exit, _}, socket), do: {:noreply, socket}
  def handle_async(:test, {:ok, said}, socket), do: {:noreply, assign(socket, tested: said)}
  def handle_async(:test, {:exit, _}, socket), do: {:noreply, assign(socket, tested: "That didn't work. Try again.")}

  @impl true
  def handle_event(event, params, socket) do
    case WxWeb.Auth.still_server_admin(socket) do
      {:cont, socket} -> event(event, params, socket)
      {:halt, socket} -> {:noreply, socket}
    end
  end

  defp event("search", %{"q" => q}, socket), do: {:noreply, push_patch(socket, to: to(:index, String.trim(q), 1), replace: true)}

  defp event("add", %{"email" => email, "name" => name}, socket) do
    case People.add(socket.assigns.current_user, email, name) do
      {:ok, %{person: person, link: link}} ->
        {:noreply,
         socket
         |> assign(about: person.id, confirm: nil, error: nil, link: link, done: "#{person.name} is on this server now. Send them this link to sign in.", q: "", page: 1)
         |> push_patch(to: to(person.id, "", 1))}

      {:error, {:invalid, message}} ->
        {:noreply, assign(socket, error: message, new: %{"email" => email, "name" => name})}
    end
  end

  defp event("link", _, %{assigns: %{person: %{id: id}}} = socket) do
    case People.sign_in_link(socket.assigns.current_user, id) do
      {:ok, link} -> {:noreply, socket |> did(nil) |> assign(link: link)}
      error -> {:noreply, failed(socket, error)}
    end
  end

  defp event("ask", %{"what" => what}, socket) when what in ~w(admin member sign_out remove),
    do: {:noreply, assign(socket, confirm: what, error: nil, done: nil)}

  defp event("cancel", _, socket), do: {:noreply, assign(socket, confirm: nil, error: nil)}

  # Only what was asked about, on the page that asked: each answers a question in `confirm`.
  defp event("confirm", params, %{assigns: %{confirm: what, person: %{id: id} = person, current_user: me}} = socket) when is_binary(what) do
    case what do
      "admin" -> {:noreply, answer(socket, People.set_admin(me, id, true), "#{person.name} is an admin now.")}
      "member" -> {:noreply, answer(socket, People.set_admin(me, id, false), "#{person.name} is a member now.")}
      "sign_out" -> {:noreply, socket |> assign(link: nil) |> answer(People.sign_out(me, id), "#{person.name} is signed out everywhere. They need a new link or code to sign in.")}
      "remove" -> {:noreply, remove(socket, person, params["typed"])}
    end
  end

  # To the admin who asks, never to an address the browser sends. The mail service or Apple may take a while.
  defp event("test_" <> kind, _, %{assigns: %{current_user: me, tested: tested}} = socket) when kind in ~w(email push) and tested != :sending do
    send_test = if kind == "email", do: &SelfHosted.test_email/1, else: &SelfHosted.test_push/1

    case Wx.Rates.check(:sign_in_email, person: me.id) do
      :ok -> {:noreply, socket |> assign(tested: :sending) |> start_async(:test, fn -> send_test.(me.email) end)}
      {:error, {:rate_limited, _, wait}} -> {:noreply, assign(socket, tested: Wx.Rates.message(:test, wait))}
    end
  end

  defp event(_, _, socket), do: {:noreply, socket}

  defp remove(socket, person, typed) do
    if String.downcase(String.trim(typed || "")) == String.downcase(to_type(person)) do
      case People.remove(socket.assigns.current_user, person.id) do
        :ok -> socket |> put_flash(:info, "#{person.name} was removed.") |> push_patch(to: to(:index, socket.assigns.q, socket.assigns.page))
        error -> failed(socket, error)
      end
    else
      assign(socket, error: "That isn't #{to_type(person)}. Nobody was removed.")
    end
  end

  defp answer(socket, :ok, words), do: did(socket, words)
  defp answer(socket, error, _), do: failed(socket, error)

  defp did(socket, words), do: socket |> assign(confirm: nil, error: nil, done: words) |> load()
  defp failed(socket, {:error, {:invalid, words}}), do: socket |> assign(confirm: nil, done: nil, error: words) |> load()
  defp failed(socket, {:error, :not_found}), do: load(socket)
  defp failed(socket, _), do: socket |> assign(confirm: nil, done: nil, error: "That didn't work. Try again.") |> load()

  # ── Words ────────────────────────────────────────────────────────────────

  defp to(selected, q, page) do
    query = URI.encode_query(for {k, v} <- [q: q, page: page], v not in ["", 1], do: {k, v})
    last = if selected == :index, do: "", else: "/#{selected}"
    @base <> last <> if(query == "", do: "", else: "?" <> query)
  end

  defp to_type(person), do: person.email || person.name

  defp active(nil), do: "Not signed in"
  defp active(at), do: if(DateTime.to_date(at) == Date.utc_today(), do: "Active today", else: "Active " <> Calendar.strftime(at, "%b %-d"))

  defp size(0), do: "None"
  defp size(bytes) when bytes < 1_000_000, do: "Less than 1 MB"
  defp size(bytes), do: Wx.Backup.size_text(bytes)

  defp under_name(person, me), do: [person.id == me.id && "You", person.admin && "Admin", active(person.last_active)] |> Enum.filter(& &1) |> Enum.join(" · ")

  @impl true
  def render(assigns) do
    ~H"""
    <div class="wx-settings-pane" id="settings-pane">
    <SettingsPage.section id="people-page" section={@section} page={@selected} up={@selected not in [:index, :server] && to(:index, @q, @page)}>
      <:action :if={@selected == :index}><.link patch={to(:new, @q, @page)} id="nav-add" class="wx-button wx-primary">Add Person</.link></:action>
      <section id="people-detail">
        <%= cond do %>
          <% @selected == :new -> %>
            <.add new={@new} error={@error} />
          <% @selected == :index -> %>
            <p :if={@total <= 1 and @q == ""} id="people-welcome">Add the people who'll use this server. Each gets a link from you that signs them in.</p>
            <form phx-change="search" phx-submit="search" phx-target="#settings-pane" id="people-search" role="search">
              <input type="search" name="q" value={@q} placeholder="Name or email" aria-label="Search people" autocomplete="off" phx-debounce="200" />
            </form>
            <SettingsPage.heading id="people-total" title={if @q == "", do: counted(@total), else: "#{@total} found"} />
            <.link :for={p <- @people} patch={to(p.id, @q, @page)} id={"person-" <> p.id} class="wx-agents-item">
              <WxWeb.AppLive.avatar user={p} size={28} />
              <span><bdi>{p.name}</bdi><small>{under_name(p, @current_user)}</small></span>
            </.link>
            <div :if={@pages > 1} class="wx-row wx-people-pages" id="people-pages">
              <.link :if={@page > 1} patch={to(@selected, @q, @page - 1)} id="people-before" class="wx-button"><.icon name="icon-arrow-left" /> Before</.link>
              <span class="wx-grow wx-quiet">Page {@page} of {@pages}</span>
              <.link :if={@page < @pages} patch={to(@selected, @q, @page + 1)} id="people-after" class="wx-button">After <.icon name="icon-arrow-right" /></.link>
            </div>
          <% @selected == :server -> %>
            <.server server={@server} tested={@tested} email={@current_user.email} />
          <% @person -> %>
            <.person person={@person} me={@current_user} confirm={@confirm} link={@link} done={@done} error={@error} />
          <% true -> %>
            <p id="person-gone">This person isn't on this server.</p>
        <% end %>
      </section>
    </SettingsPage.section>
    </div>
    """
  end

  defp counted(1), do: "1 person"
  defp counted(n), do: "#{n} people"

  defp add(assigns) do
    ~H"""
    <h2 class="wx-agents-title">Add a person</h2>
    <form phx-submit="add" phx-target="#settings-pane" id="add-person" class="wx-people-form">
      <label for="add-email">Email</label>
      <input id="add-email" name="email" type="email" value={@new["email"]} required autocomplete="off" placeholder="ann@example.com" phx-mounted={JS.focus()} />
      <label for="add-name">Name</label>
      <input id="add-name" name="name" value={@new["name"]} maxlength="96" autocomplete="off" placeholder="They can change it" />
      <p class="wx-quiet">They can use this server as a member. You get a link to send them, which signs them in.</p>
      <p :if={@error} class="wx-error" role="alert" id="add-error">{@error}</p>
      <button class="wx-primary">Add</button>
    </form>
    """
  end

  defp person(assigns) do
    assigns = assign(assigns, mine: assigns.person.id == assigns.me.id)

    ~H"""
    <div class="wx-row wx-agent-head" id={"person-head-" <> @person.id}>
      <WxWeb.AppLive.avatar user={@person} size={48} />
      <div class="wx-grow wx-people-who"><h2 class="wx-agents-title"><bdi>{@person.name}</bdi></h2><span class="wx-quiet">{@person.email || "A guest, with no email"}</span></div>
    </div>
    <p :if={@done} class="wx-notice" role="status" id="person-done">{@done}</p>
    <p :if={@error} class="wx-error" role="alert" id="person-error">{@error}</p>
    <dl class="wx-people-facts" id="person-facts">
      <div><dt>Role</dt><dd>{if @person.admin, do: "Admin", else: "Member"}</dd></div>
      <div><dt>Last active</dt><dd>{active(@person.last_active) |> String.replace_prefix("Active ", "") |> String.capitalize()}</dd></div>
      <div><dt>Devices</dt><dd>{@person.devices}</dd></div>
      <div><dt>Files</dt><dd>{size(@person.bytes)}</dd></div>
    </dl>

    <div :if={@person.email} class="wx-people-part">
      <SettingsPage.heading title="Sign-in link" hint={if !@link, do: "#{if @mine, do: "Signs you in on another device.", else: "Signs them in on a new device, or gets them back in."} You send it yourself."} />
      <div :if={@link} class="wx-created-url" id="person-link">
        <div class="wx-row">
          <input readonly value={@link} id="person-link-value" class="wx-grow" aria-label="Sign-in link" onclick="this.select()" />
          <button type="button" phx-click={JS.dispatch("wx:copy", to: "#person-link-value")}>Copy Link</button>
        </div>
        <p class="wx-hint">Shown only now. It can be used once and expires after two days. Whoever opens it is signed in as {@person.name}, so send it only to them.</p>
      </div>
      <div><button type="button" phx-click="link" phx-target="#settings-pane" id="make-link">{if @link, do: "Make Another Link", else: "Make a Sign-In Link"}</button></div>
    </div>

    <div :if={@person.email} class="wx-people-part">
      <SettingsPage.heading title="Role" hint={if @person.admin, do: "An admin adds and removes people, and makes sign-in links.", else: "A member uses the server. Only admins see this page."} />
      <div :if={@confirm not in ~w(admin member)}>
        <button :if={!@person.admin} type="button" phx-click="ask" phx-target="#settings-pane" phx-value-what="admin" id="make-admin">Make Admin…</button>
        <button :if={@person.admin} type="button" phx-click="ask" phx-target="#settings-pane" phx-value-what="member" id="make-member">Make Member…</button>
      </div>
      <.question :if={@confirm == "admin"} id="confirm-admin" yes="Make Admin">
        Make {@person.name} an admin? They can add and remove people, choose who's an admin, sign people out, and make a link that signs in as anyone here, you too.
      </.question>
      <.question :if={@confirm == "member"} id="confirm-member" yes="Make Member">
        {if @mine, do: "Stop being an admin? You won't see this page any more. Another admin can make you one again.", else: "Make #{@person.name} a member? They keep their account and can't manage people any more."}
      </.question>
    </div>

    <p :if={@mine} class="wx-quiet" id="person-mine">Your own devices and account are in <.link navigate={SettingsPage.path(:account)} class="wx-link">Account</.link>.</p>

    <div :if={!@mine} class="wx-people-part">
      <SettingsPage.heading title="Devices" hint="Signs out their devices, the assistants connected to their account, and their agents." />
      <div :if={@confirm != "sign_out"}><button type="button" phx-click="ask" phx-target="#settings-pane" phx-value-what="sign_out" id="sign-out">Sign Out Everywhere…</button></div>
      <.question :if={@confirm == "sign_out"} id="confirm-sign-out" yes="Sign Out" class="wx-danger">
        Sign {@person.name} out everywhere? Links and codes they haven't used stop working too, and so do their calendar and mail-in links. They need a new one to sign in again.
      </.question>
    </div>

    <div :if={!@mine} class="wx-people-part">
      <button :if={@confirm != "remove"} type="button" phx-click="ask" phx-target="#settings-pane" phx-value-what="remove" class="wx-link-danger" id="remove">Remove…</button>
      <form :if={@confirm == "remove"} phx-submit="confirm" phx-target="#settings-pane" id="confirm-remove" class="wx-people-remove">
        <p><strong>Remove {@person.name}?</strong> Their account is deleted, with their own lists, to-dos and files. A list they share goes to whoever has been on it longest. This can't be undone.</p>
        <label for="typed">To remove them, type <bdi>{to_type(@person)}</bdi></label>
        <input id="typed" name="typed" autocomplete="off" autocapitalize="off" spellcheck="false" required phx-mounted={JS.focus()} />
        <div class="wx-row"><button type="button" phx-click="cancel" phx-target="#settings-pane">Cancel</button><button class="wx-danger">Remove</button></div>
      </form>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :yes, :string, required: true
  attr :class, :string, default: "wx-primary"
  slot :inner_block, required: true

  # A question in place, as on the Agents page. Cancel has the focus.
  defp question(assigns) do
    ~H"""
    <div class="wx-people-question" id={@id} role="group">
      <p>{render_slot(@inner_block)}</p>
      <div class="wx-row">
        <button type="button" phx-click="cancel" phx-target="#settings-pane" phx-mounted={JS.focus()}>Cancel</button>
        <button type="button" phx-click="confirm" phx-target="#settings-pane" class={@class}>{@yes}</button>
      </div>
    </div>
    """
  end

  defp backup_due?(server), do: server != nil and elem(server.backup, 0) in [:never, :old]

  defp last_backup({state, _}) when state in [:new, :never], do: "None yet"
  defp last_backup({_, %{made_at: at, bytes: bytes}}), do: "#{Calendar.strftime(at, "%b %-d, %H:%M")} UTC, #{size(bytes)}"

  defp server(assigns) do
    ~H"""
    <p :if={!@server} class="wx-quiet" id="server-looking">Looking…</p>
    <dl :if={@server} class="wx-people-facts" id="server-facts">
      <div :if={@server.version}><dt>Version</dt><dd id="server-version">{@server.version}</dd></div>
      <div><dt>Database</dt><dd id="server-database">{if @server.database, do: "Working · " <> @server.database, else: "Not answering"}</dd></div>
      <div><dt>File storage</dt><dd id="server-storage">{if @server.storage, do: "Working", else: "Not answering"}</dd></div>
      <div><dt>Email</dt><dd id="server-email">{if @server.email, do: "On", else: "Not set up"}</dd></div>
      <div><dt>Push notifications</dt><dd id="server-push">{if @server.push, do: "On", else: "Not set up"}</dd></div>
      <div :if={@server.oidc}><dt>Sign-in with {@server.oidc.name}</dt><dd id="server-oidc">{if @server.oidc.working, do: "Working", else: "Not answering"}</dd></div>
      <div><dt>Last backup</dt><dd id="server-backup">{last_backup(@server.backup)}</dd></div>
    </dl>
    <p :if={@server && elem(@server.backup, 0) == :new} id="backup-hint">
      To make a backup every night, run this on the server's machine: <code>bin/self-host backup --nightly</code>
    </p>
    <p :if={backup_due?(@server)} class="wx-people-warning" id="backup-warning">
      {if elem(@server.backup, 0) == :never, do: "This server has no backup.", else: "The last backup is more than a week old."} To make one every night, run this on the server's machine: <code>bin/self-host backup --nightly</code>
    </p>
    <div :if={@server && @server.email}><button type="button" phx-click="test_email" phx-target="#settings-pane" id="test-email">Send a Test Email</button> <span class="wx-quiet">to {@email}</span></div>
    <div :if={@server && @server.push}><button type="button" phx-click="test_push" phx-target="#settings-pane" id="test-push">Send a Test Notification</button> <span class="wx-quiet">to your iPhone, iPad and Mac</span></div>
    <p :if={@tested} class="wx-notice wx-people-said" role="status" id="tested">{if @tested == :sending, do: "Sending…", else: @tested}</p>
    <p class="wx-quiet">Settings are changed on the machine it runs on: <a href="https://github.com/myobie/wxnderlist/blob/main/docs/self-hosting.md" target="_blank" rel="noopener" class="wx-link">Self-hosting</a>.</p>
    """
  end
end
