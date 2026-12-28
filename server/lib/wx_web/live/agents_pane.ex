defmodule WxWeb.AgentsPane do
  @moduledoc """
  Settings ▸ Agents: everything that works in your lists for you. The section lists "Apps acting as you"
  (signed in as you: Claude, ChatGPT…) with Connect App, and "Agents" (the agents you own) with Add
  Agent; each has its own page. The same on the Mac and iPhone
  (docs/your-claude.md). Nothing here uses an alert or a modal: what's shown once (a token, a
  secret link) stays until you leave, confirmations are buttons in place, errors are words under
  the control that failed.
  """
  use WxWeb, :live_component
  alias Wx.MCP.OAuth
  alias WxWeb.{AppLogo, ConnectApp, SettingsPage}

  @impl true
  def mount(socket), do: {:ok, assign(socket, shown: %{}, confirm: nil, errors: %{}, connecting: "claude", epoch: 0, page: nil)}

  # Another page of it (`at.page`: :index, :new, :connect, {:app, id} or {:agent, id}), or something
  # changed (AppLive's `loads`): read it again. Something deleted elsewhere shows the groups.
  @impl true
  def update(%{at: at} = assigns, socket) do
    socket = if at.page == socket.assigns.page, do: socket, else: assign(socket, page: at.page, confirm: nil)
    {:ok, socket |> assign(current_user: assigns.current_user, origin: Wx.Agents.server_address(assigns.origin), selected: at.page) |> load() |> drop_gone()}
  end

  defp load(socket) do
    user = socket.assigns.current_user
    agents = Enum.map(Wx.Agents.list(user), &Wx.Agents.json(&1, socket.assigns.origin))
    places = Map.new(OAuth.agents_with_access(user), &{&1.id, &1})
    connections = OAuth.connections(user)

    assign(socket,
      agents: agents,
      places: places,
      apps: Enum.filter(connections, &(&1.mode == "self")),
      agent_connections: Enum.group_by(Enum.reject(connections, &(&1.mode == "self")), & &1.actor_id),
      folders: OAuth.folders(user)
    )
  end

  defp drop_gone(socket) do
    here? =
      case socket.assigns.selected do
        {:agent, id} -> Enum.any?(socket.assigns.agents, &(&1.id == id))
        {:app, id} -> Enum.any?(socket.assigns.apps, &(&1.id == id))
        _ -> true
      end

    if here?, do: socket, else: assign(socket, selected: :index)
  end

  # ── Connect App, Add Agent ────────────────────────────────────────────────────────────

  @impl true
  def handle_event("connecting", %{"app" => app}, socket), do: {:noreply, assign(socket, connecting: ConnectApp.app(app).id)}

  def handle_event("make_agent", %{"name" => name} = params, socket) do
    user = socket.assigns.current_user

    case Wx.Agents.create_identity(user, name, nil) do
      {:ok, agent} ->
        folders = Enum.filter(List.wrap(params["folders"]), fn id -> Enum.any?(socket.assigns.folders, &(&1.id == id)) end)
        for folder <- folders, do: Wx.Repo.transaction(fn -> Wx.Folders.add_agent_in_transaction(user, agent.id, folder) end)
        {:noreply, socket |> error(:add, nil) |> shown(agent.id, :setup, true) |> push_patch(to: "/app/settings/agents/#{agent.id}")}

      {:error, {:invalid, message}} ->
        {:noreply, error(socket, :add, message)}

      _ ->
        {:noreply, error(socket, :add, "Couldn't make it. Try again.")}
    end
  end

  # ── A connected app ─────────────────────────────────────────────────

  def handle_event("app_write", %{"app" => id, "write" => "no"}, socket) do
    case OAuth.remove_permission(socket.assigns.current_user, id, "wx:write") do
      :ok -> {:noreply, socket |> error({:app, id}, nil) |> load()}
      _ -> {:noreply, socket |> error({:app, id}, "Couldn't change it. Try again.") |> load()}
    end
  end

  def handle_event("app_write", _, socket), do: {:noreply, socket}

  def handle_event("disconnect", %{"id" => id} = params, socket) do
    if params["confirmed"] == "true" do
      OAuth.disconnect(socket.assigns.current_user, id)
      here? = socket.assigns.selected == {:app, id}
      socket = socket |> assign(confirm: nil) |> load() |> drop_gone()
      {:noreply, if(here?, do: push_patch(socket, to: "/app/settings/agents"), else: socket)}
    else
      {:noreply, assign(socket, confirm: {:disconnect, id})}
    end
  end

  def handle_event("cancel", _, socket), do: {:noreply, assign(socket, confirm: nil)}

  # ── An agent ─────────────────────────────────────────────────────────────

  def handle_event("rename_agent", %{"agent" => id, "name" => name}, socket) do
    user = socket.assigns.current_user

    with {:ok, agent} <- Wx.Agents.owned(user, id),
         {:ok, _} <- Wx.Api.Router.call("PUT", "users/#{id}", %{"name" => name, "revision" => agent.revision}, user) do
      {:noreply, socket |> error({id, :name}, nil) |> load()}
    else
      {:error, _, %{message: m}} -> {:noreply, socket |> error({id, :name}, m) |> redraw()}
      _ -> {:noreply, socket |> error({id, :name}, "Couldn't rename it. Try again.") |> redraw()}
    end
  end

  def handle_event("agent_pickup", %{"agent" => id, "pickup_from" => from}, socket) do
    socket =
      case Wx.Agents.update(socket.assigns.current_user, id, %{"pickup_from" => from}) do
        {:ok, _} -> error(socket, {id, :pickup}, nil)
        _ -> socket |> error({id, :pickup}, "Couldn't change it. Try again.") |> redraw()
      end

    {:noreply, load(socket)}
  end

  def handle_event("agent_color", %{"agent" => id, "agent_color" => color}, socket) do
    socket =
      case Wx.Agents.update(socket.assigns.current_user, id, %{"agent_color" => color}) do
        {:ok, _} -> error(socket, {id, :color}, nil)
        _ -> socket |> error({id, :color}, "Couldn't change it. Try again.") |> redraw()
      end

    {:noreply, load(socket)}
  end

  # A folder's checkbox: ticked adds the agent to it, unticked takes it out.
  def handle_event("agent_folder", %{"agent" => id, "folder" => folder} = params, socket) do
    user = socket.assigns.current_user

    socket =
      with {:ok, _} <- Wx.Agents.owned(user, id),
           true <- Enum.any?(socket.assigns.folders, &(&1.id == folder)),
           {:ok, _} <- if(params["on"] == "true", do: join_folder(user, id, folder), else: leave_folder(user, id, folder)) do
        Wx.Api.Broadcast.user_changed(user.id)
        error(socket, {id, :folder}, nil)
      else
        _ -> error(socket, {id, :folder}, "Couldn't change that. Try again.")
      end

    {:noreply, socket |> redraw() |> load()}
  end

  def handle_event("toggle", %{"id" => id, "what" => "setup"}, socket) do
    {:noreply, shown(socket, id, :setup, !get_in(socket.assigns.shown, [id, :setup]))}
  end

  def handle_event("agent_token", %{"id" => id}, socket) do
    case Wx.Agents.token(socket.assigns.current_user, id, socket.assigns.origin) do
      {:ok, %{token: token}} -> {:noreply, socket |> shown(id, :token, token) |> error({id, :token}, nil)}
      _ -> {:noreply, error(socket, {id, :token}, "Couldn't make a token. Try again.")}
    end
  end

  # Revoke… and Disconnect… beside a sign-in method ask in place first.
  def handle_event("ask_sign_in", %{"method" => method}, socket), do: {:noreply, assign(socket, confirm: {:sign_in, method})}

  def handle_event("agent_sign_out", %{"id" => id, "sign-in" => sign_in}, socket) do
    socket = assign(socket, confirm: nil)

    case Wx.Agents.sign_out(socket.assigns.current_user, id, sign_in) do
      :ok -> {:noreply, socket |> error({id, :sign_in}, nil) |> load()}
      _ -> {:noreply, socket |> error({id, :sign_in}, "Couldn't sign it out. Try again.") |> load()}
    end
  end

  def handle_event("agent_disconnect", %{"id" => id, "connection" => connection}, socket) do
    OAuth.disconnect(socket.assigns.current_user, connection)
    {:noreply, socket |> assign(confirm: nil) |> error({id, :sign_in}, nil) |> load()}
  end

  def handle_event("delete_agent", %{"id" => id} = params, socket) do
    if params["confirmed"] != "true" do
      {:noreply, assign(socket, confirm: {:delete, id})}
    else
      case Wx.Agents.delete(socket.assigns.current_user, id) do
        :ok -> {:noreply, socket |> assign(confirm: nil, shown: Map.delete(socket.assigns.shown, id)) |> load() |> drop_gone() |> push_patch(to: "/app/settings/agents")}
        _ -> {:noreply, socket |> assign(confirm: nil) |> error({id, :delete}, "Couldn't delete it. Try again.")}
      end
    end
  end

  defp shown(socket, id, key, value), do: assign(socket, shown: Map.update(socket.assigns.shown, id, %{key => value}, &Map.put(&1, key, value)))
  defp error(socket, key, nil), do: assign(socket, errors: Map.delete(socket.assigns.errors, key))
  defp error(socket, key, message), do: assign(socket, errors: Map.put(socket.assigns.errors, key, message))
  # A refused change: the fields go back to what's stored.
  defp redraw(socket), do: assign(socket, epoch: socket.assigns.epoch + 1)

  defp join_folder(user, agent_id, folder), do: Wx.Repo.transaction(fn -> Wx.Folders.add_agent_in_transaction(user, agent_id, folder) end)

  defp leave_folder(user, agent_id, folder) do
    import Ecto.Query

    case Wx.Repo.one(from m in Wx.FolderMembership, where: m.user_id == ^agent_id and m.shared_folder_id == ^folder and is_nil(m.deleted_at)) do
      nil -> {:ok, :gone}
      m -> Wx.Folders.delete_membership(user, m.id, %{"revision" => m.revision})
    end
  end

  # "Used today", "Last used Dec 13" (as on the Mac and the iPhone).
  defp used(nil), do: "Not used yet"
  defp used(at), do: if(DateTime.to_date(at) == Date.utc_today(), do: "Used today", else: "Last used " <> day(at))

  defp day(at), do: Calendar.strftime(at, "%b %-d")

  # When an agent was last used, through whichever of its sign-in methods.
  defp agent_used(agent, connections) do
    Enum.map(agent.sign_ins ++ connections, & &1.last_used_at) |> Enum.reject(&is_nil/1) |> Enum.max(DateTime, fn -> nil end) |> used()
  end

  defp writes?(app), do: "wx:write" in app.scopes
  defp access(app), do: if(writes?(app), do: "Read and write", else: "Read only")

  defp in_folder?(agent, places, folder), do: Enum.any?((places[agent.id] || %{folders: []}).folders, &(&1.id == folder))
  defp lists_only(agent, places), do: (places[agent.id] || %{lists: []}).lists

  @impl true
  def render(assigns) do
    ~H"""
    <div class="wx-settings-pane" id="settings-pane">
    <SettingsPage.section id={"agents-page-#{@epoch}"} section={:agents} page={@selected} up={@selected != :index && SettingsPage.path(:agents)}>
      <%= case @selected do %>
        <% :index -> %>
          <section id="agents-list">
            <SettingsPage.heading title="Apps acting as you" hint="They act as you, with access to your whole account." />
            <.link :for={c <- @apps} patch={"/app/settings/agents/apps/#{c.id}"} id={"nav-app-" <> c.id} class="wx-agents-item">
              <.app_icon name={c.name} />
              <span><bdi>{c.name}</bdi><small>{access(c)}</small></span>
            </.link>
            <.link patch="/app/settings/agents/connect" id="nav-connect" class="wx-agents-item wx-agents-add"><.icon name="icon-plus" class="wx-nav-icon" /> Connect App</.link>
          </section>
          <section>
            <SettingsPage.heading title="Agents" hint="Agents work on to-dos you assign to them." />
            <.link :for={a <- @agents} patch={"/app/settings/agents/#{a.id}"} id={"nav-agent-" <> a.id} class="wx-agents-item">
              <WxWeb.AppLive.avatar user={a} size={28} />
              <span><bdi>{a.name}</bdi><small>{agent_used(a, @agent_connections[a.id] || [])}</small></span>
            </.link>
            <.link patch="/app/settings/agents/new" id="nav-add" class="wx-agents-item wx-agents-add"><.icon name="icon-plus" class="wx-nav-icon" /> Add Agent</.link>
          </section>
        <% :connect -> %>
          <section class="wx-agents-detail" id="agents-detail"><.connect app={ConnectApp.app(@connecting)} /></section>
        <% :new -> %>
          <section class="wx-agents-detail" id="agents-detail"><.add errors={@errors} folders={@folders} /></section>
        <% {:app, id} -> %>
          <section class="wx-agents-detail" id="agents-detail"><.app app={Enum.find(@apps, &(&1.id == id))} confirm={@confirm} errors={@errors} /></section>
        <% {:agent, id} -> %>
          <section class="wx-agents-detail" id="agents-detail">
            <.agent agent={Enum.find(@agents, &(&1.id == id))} places={@places} folders={@folders} connections={@agent_connections[id] || []}
              shown={@shown[id] || %{}} confirm={@confirm} errors={@errors} />
          </section>
      <% end %>
    </SettingsPage.section>
    </div>
    """
  end

  # An app's logo, or a cube, on a tile.
  attr :name, :string, required: true
  attr :big, :boolean, default: false

  defp app_icon(assigns) do
    ~H"""
    <span class={["wx-agent-icon wx-app-icon", @big && "wx-big"]} aria-hidden="true"><AppLogo.mark name={@name} /><.icon :if={!AppLogo.of(@name)} name="icon-cube" /></span>
    """
  end

  defp connect(assigns) do
    ~H"""
    <div id="connect-app" class="wx-agent">
      <h2 class="wx-agents-title">{ConnectApp.title()}</h2>
      <p class="wx-quiet">{ConnectApp.note()}</p>
      <form phx-change="connecting" phx-target="#settings-pane" id="connecting" class="wx-segmented" role="radiogroup" aria-label="App">
        <label :for={a <- ConnectApp.apps()}><input type="radio" name="app" value={a.id} checked={a.id == @app.id} /> <span><AppLogo.mark name={a.name} />{a.name}</span></label>
      </form>
      <ol class="wx-steps">
        <li :for={{{title, text}, i} <- Enum.with_index(@app.steps)}>
          <strong>{title}</strong>
          <p :if={text} class="wx-quiet">{text}</p>
          <div :if={i == 0} class="wx-row">
            <input readonly value={OAuth.resource()} id="mcp-url" data-copied="Copied" aria-label="Connector address" class="wx-grow" onclick="this.select()" />
            <button type="button" phx-click={JS.dispatch("wx:copy", to: "#mcp-url")}>Copy</button>
          </div>
          <a :if={i == 1 && @app.open} href={elem(@app.open, 1)} target="_blank" rel="noopener" id="open-app" class="wx-button"><AppLogo.mark name={@app.name} />{elem(@app.open, 0)} <.icon name="icon-arrow-up-right" /></a>
        </li>
      </ol>
    </div>
    """
  end

  defp add(assigns) do
    ~H"""
    <div id="add-agent" class="wx-agent">
      <h2 class="wx-agents-title">Add an agent</h2>
      <form phx-submit="make_agent" phx-target="#settings-pane" id="add-agent-form">
        <input name="name" maxlength="96" required autofocus placeholder="Name (like Claude)" aria-label="Name" class="wx-agent-new-name" />
        <SettingsPage.heading :if={@folders != []} title="Folder access" />
        <label :for={f <- @folders} class="wx-setting">
          <.icon name="icon-folder" class="wx-nav-icon" /><span class="wx-setting-words"><bdi>{f.title}</bdi></span><input type="checkbox" class="wx-switch" name="folders[]" value={f.id} />
        </label>
        <p :if={@errors[:add]} class="wx-error" id="agent-add-error">{@errors[:add]}</p>
        <button class="wx-primary">Add Agent</button>
      </form>
    </div>
    """
  end

  defp app(assigns) do
    ~H"""
    <div id={"app-" <> @app.id} class="wx-agent">
      <div class="wx-row wx-agent-head">
        <.app_icon name={@app.name} big />
        <span class="wx-grow"><strong class="wx-agents-title"><bdi>{@app.name}</bdi></strong><br /><span class="wx-quiet">Connected app · Added {day(@app.created_at)}</span></span>
      </div>
      <SettingsPage.heading title="Account access" hint={if writes?(@app),
        do: "#{@app.name} can view and change to-dos on your behalf. Choose Read only to prevent changes.",
        else: "#{@app.name} can view to-dos on your behalf. To let it change them, connect it again from the app."} />
      <form phx-change="app_write" phx-target="#settings-pane" id={"app-write-" <> @app.id}>
        <input type="hidden" name="app" value={@app.id} />
        <label class="wx-setting">
          <span class="wx-setting-words">Access</span>
          <%!-- Writing comes back only by connecting again (the app asks for it). --%>
          <select name="write">
            <option value="yes" selected={writes?(@app)} disabled={!writes?(@app)}>Read and write</option>
            <option value="no" selected={!writes?(@app)}>Read only</option>
          </select>
        </label>
      </form>
      <button :if={@confirm != {:disconnect, @app.id}} phx-click="disconnect" phx-target="#settings-pane" phx-value-id={@app.id} class="wx-link-danger" id={"disconnect-" <> @app.id}>Disconnect App…</button>
      <div :if={@confirm == {:disconnect, @app.id}} class="wx-row wx-confirm" id={"confirm-disconnect-" <> @app.id}>
        <span class="wx-grow">Disconnect {@app.name}? It stops working until you connect it again.</span>
        <button phx-click="cancel" phx-target="#settings-pane">Cancel</button>
        <button phx-click="disconnect" phx-target="#settings-pane" phx-value-id={@app.id} phx-value-confirmed="true" class="wx-danger">Disconnect App</button>
      </div>
      <p :if={@errors[{:app, @app.id}]} class="wx-error">{@errors[{:app, @app.id}]}</p>
    </div>
    """
  end

  defp agent(assigns) do
    ~H"""
    <div class="wx-agent" id={"agent-" <> @agent.id}>
      <div class="wx-row wx-agent-head">
        <WxWeb.AppLive.avatar user={@agent} size={48} />
        <div class="wx-grow">
          <form phx-submit="rename_agent" phx-target="#settings-pane">
            <input type="hidden" name="agent" value={@agent.id} />
            <input name="name" value={@agent.name} aria-label="Name" maxlength="96" class="wx-agent-name" onblur="this.form.requestSubmit()" />
          </form>
          <span class="wx-quiet" id={"agent-used-" <> @agent.id}>Agent · {agent_used(@agent, @connections)}</span>
        </div>
      </div>
      <p :if={@errors[{@agent.id, :name}]} class="wx-error">{@errors[{@agent.id, :name}]}</p>

      <SettingsPage.heading title="Assignments" />
      <form phx-change="agent_pickup" phx-target="#settings-pane">
        <input type="hidden" name="agent" value={@agent.id} />
        <label class="wx-setting">
          <span class="wx-setting-words">Accept tasks from</span>
          <select name="pickup_from" id={"pickup-" <> @agent.id}>
            <option value="owner" selected={@agent.pickup_from != "anyone"}>You</option>
            <option value="anyone" selected={@agent.pickup_from == "anyone"}>Anyone in its lists</option>
          </select>
        </label>
      </form>
      <p :if={@errors[{@agent.id, :pickup}]} class="wx-error">{@errors[{@agent.id, :pickup}]}</p>
      <%!-- Its color: everyone sharing a list with it sees its hexagon in it (Wx.AgentColors). The chosen one has eyes. --%>
      <form phx-change="agent_color" phx-target="#settings-pane" class="wx-setting wx-agent-colors" id={"agent-colors-" <> @agent.id} role="radiogroup" aria-label="Agent color">
        <span class="wx-setting-words">Agent color</span>
        <input type="hidden" name="agent" value={@agent.id} />
        <label :for={c <- Wx.AgentColors.order()} class="wx-agent-swatch" title={Wx.AgentColors.name(c)} id={"agent-color-#{@agent.id}-#{c}"}>
          <input type="radio" name="agent_color" value={c} checked={Wx.AgentColors.of(@agent) == c} aria-label={Wx.AgentColors.name(c)} />
          <svg viewBox="0 0 20 20" width="28" height="28" aria-hidden="true"><path d={Wx.AgentColors.hexagon()} style={"fill:var(--agent-#{c})"} /><rect
            :for={e <- if(Wx.AgentColors.of(@agent) == c, do: Wx.AgentColors.still_eyes(nil), else: [])} class="wx-agent-eye" x={e.x} y={e.y} width={e.width} height={e.height} rx={e.rx} /></svg>
        </label>
      </form>
      <p :if={@errors[{@agent.id, :color}]} class="wx-error">{@errors[{@agent.id, :color}]}</p>

      <SettingsPage.heading title="Folder access" />
      <% lists = lists_only(@agent, @places) %>
      <p :if={@folders == [] and lists == []} class="wx-quiet" id={"agent-nowhere-" <> @agent.id}>No lists yet. Share a list with it, or add it to a shared folder.</p>
      <label :for={f <- @folders} class="wx-setting" id={"agent-folder-#{@agent.id}-#{f.id}"}>
        <.icon name="icon-folder" class="wx-nav-icon" /><span class="wx-setting-words"><bdi>{f.title}</bdi></span>
        <input type="checkbox" class="wx-switch" checked={in_folder?(@agent, @places, f.id)} phx-click="agent_folder" phx-target="#settings-pane" phx-value-agent={@agent.id} phx-value-folder={f.id}
          phx-value-on={to_string(!in_folder?(@agent, @places, f.id))} />
      </label>
      <p :if={lists != []} class="wx-quiet" id={"agent-lists-" <> @agent.id}>Also shared directly: {and_list(Enum.map(lists, & &1.title))}.</p>
      <p :if={@errors[{@agent.id, :folder}]} class="wx-error">{@errors[{@agent.id, :folder}]}</p>

      <SettingsPage.heading title="Sign-in methods" />
      <p :if={@agent.sign_ins == [] and @connections == []} class="wx-quiet" id={"agent-no-sign-ins-" <> @agent.id}>Nothing yet.</p>
      <.method :for={d <- @agent.sign_ins} id={"agent-sign-in-" <> d.id} icon="icon-key" method={d} title="Revoke" confirm={@confirm}
        ask={"Revoke “#{d.name}”? It's signed out right away."} event="agent_sign_out" phx-value-id={@agent.id} phx-value-sign-in={d.id} />
      <.method :for={c <- @connections} id={"agent-connection-" <> c.id} icon="icon-link" method={c} title="Disconnect" confirm={@confirm}
        ask={"Disconnect #{c.name}? It stops working until you connect it again."} event="agent_disconnect" phx-value-id={@agent.id} phx-value-connection={c.id} />
      <p :if={@errors[{@agent.id, :sign_in}]} class="wx-error">{@errors[{@agent.id, :sign_in}]}</p>

      <details open={@shown[:setup] == true or @shown[:token] != nil} id={"agent-setup-" <> @agent.id}>
        <summary onclick="event.preventDefault()" phx-click="toggle" phx-target="#settings-pane" phx-value-id={@agent.id} phx-value-what="setup"><.icon name="icon-terminal" class="wx-nav-icon" /> Setup prompt</summary>
        <p class="wx-quiet">Paste this into the agent (Claude Code, or any agent that can run commands). It sets itself up with wx, and asks you to allow it in your browser. A chat that can't run commands adds the MCP address instead.</p>
        <div class="wx-copy-card">
          <button type="button" phx-click={JS.dispatch("wx:copy", to: "#agent-watch-prompt-" <> @agent.id)}>Copy</button>
          <textarea readonly rows="8" id={"agent-watch-prompt-" <> @agent.id} aria-label="Setup prompt" data-copied="Copied" onclick="this.select()">{@agent.prompts.watch}</textarea>
        </div>
        <div :if={@shown[:token]} class="wx-created-url" id={"agent-token-" <> @agent.id}>
          <div class="wx-row">
            <input readonly value={@shown.token} id={"agent-token-value-" <> @agent.id} data-copied="Copied" class="wx-grow" onclick="this.select()" />
            <button type="button" phx-click={JS.dispatch("wx:copy", to: "#agent-token-value-" <> @agent.id)}>Copy</button>
          </div>
          <p class="wx-hint">Shown only now: it goes when you leave this page. Anyone with it can act as {@agent.name} in its lists.</p>
        </div>
        <button :if={!@shown[:token]} phx-click="agent_token" phx-target="#settings-pane" phx-value-id={@agent.id} id={"agent-new-token-" <> @agent.id} class="wx-link">It can't sign in? Make a token instead</button>
        <p :if={@errors[{@agent.id, :token}]} class="wx-error">{@errors[{@agent.id, :token}]}</p>
      </details>

      <button :if={@confirm != {:delete, @agent.id}} phx-click="delete_agent" phx-target="#settings-pane" phx-value-id={@agent.id} class="wx-link-danger" id={"agent-delete-" <> @agent.id}>Delete Agent…</button>
      <div :if={@confirm == {:delete, @agent.id}} class="wx-row wx-confirm" id={"agent-confirm-delete-" <> @agent.id}>
        <span class="wx-grow">Delete {@agent.name}? It leaves every list it's on, and whatever is signed in as it stops working. Its comments stay.</span>
        <button phx-click="cancel" phx-target="#settings-pane">Cancel</button>
        <button phx-click="delete_agent" phx-target="#settings-pane" phx-value-id={@agent.id} phx-value-confirmed="true" class="wx-danger">Delete Agent</button>
      </div>
      <p :if={@errors[{@agent.id, :delete}]} class="wx-error">{@errors[{@agent.id, :delete}]}</p>
    </div>
    """
  end

  # A row under Sign-in methods: when it was used, and its button, which asks in place.
  attr :id, :string, required: true
  attr :icon, :string, required: true
  attr :method, :map, required: true
  attr :title, :string, required: true
  attr :ask, :string, required: true
  attr :event, :string, required: true
  attr :confirm, :any, required: true
  attr :rest, :global

  defp method(assigns) do
    ~H"""
    <div id={@id} class="wx-agent-method">
      <div class="wx-setting">
        <.icon name={@icon} class="wx-nav-icon" /><span class="wx-setting-words"><bdi>{@method.name}</bdi><small>{used(@method.last_used_at)}</small></span>
        <button :if={@confirm != {:sign_in, @method.id}} type="button" phx-click="ask_sign_in" phx-target="#settings-pane" phx-value-method={@method.id} aria-label={"#{@title} #{@method.name}"}>{@title}…</button>
      </div>
      <div :if={@confirm == {:sign_in, @method.id}} class="wx-row wx-confirm">
        <span class="wx-grow">{@ask}</span>
        <button type="button" phx-click="cancel" phx-target="#settings-pane">Cancel</button>
        <button type="button" phx-click={@event} phx-target="#settings-pane" class="wx-danger" {@rest}>{@title}</button>
      </div>
    </div>
    """
  end

  # "Groceries, Home and Trip planning".
  defp and_list([one]), do: one
  defp and_list(several), do: Enum.join(Enum.drop(several, -1), ", ") <> " and " <> List.last(several)
end
