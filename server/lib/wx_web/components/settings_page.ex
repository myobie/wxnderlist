defmodule WxWeb.SettingsPage do
  @moduledoc """
  Settings on the web: a dialog over the lists (`AppLive`). Down its left, the sections and whose
  account it is (`dialog/1`); on the right the one that's open (`section/1`), which `SettingsPane`,
  `AgentsPane` or `PeoplePane` draws.

  Each section has an address, and so has a page inside one (one agent, one person): `at/2` reads
  it. `/app/settings` names none: a wide window opens the first one there, and a phone shows the
  list of sections (`data-screen`, app.css). On a phone an opened section has the whole screen, with
  a way back; a page inside a section has a way back to it on every screen.
  """
  use WxWeb, :html

  # {key, what draws it (@panes), its address after /app/settings, its name, its icon}.
  # The names and their order are the Mac's and the iPhone's.
  @groups [
    {nil,
     [
       {:general, :settings, "/general", "General", "icon-gearshape"},
       {:lists, :settings, "/lists", "Smart lists", "icon-list-bullet"},
       {:appearance, :settings, "/appearance", "Appearance", "icon-themes"},
       {:notifications, :settings, "/notifications", "Notifications", "icon-bell"},
       {:agents, :agents, "/agents", "Agents", "icon-agents-outline"},
       {:account, :settings, "/account", "Account", "icon-person-crop-circle"},
       {:support, :settings, "/support", "Support Us", "icon-heart"}
     ]},
    {"Admin",
     [
       {:people, :people, "/people", "People", "icon-person"},
       {:server, :people, "/people/server", "This Server", "icon-globe"}
     ]}
  ]

  @sections for {_, sections} <- @groups, {key, view, path, name, _} <- sections, do: {key, view, "/app/settings" <> path, name}

  # Where sections that were here before went (old links, bookmarks).
  @moved %{"/smart-lists" => :lists, "/calendar" => :notifications, "/devices" => :account, "/import" => :account, "/blocked" => :account, "/tip-jar" => :support}

  # People is for a server's admins only, on a page of its own (router.ex): going there loads it.
  @panes %{settings: WxWeb.SettingsPane, agents: WxWeb.AgentsPane, people: WxWeb.PeoplePane}
  @base "/app/settings"

  @doc "Addresses of sections that are part of another one now, as `{address, section}`."
  def moved, do: for({path, section} <- @moved, do: {"/app/settings" <> path, section})

  @doc "The sections `SettingsPane` draws, as `{key, address}`."
  def routes, do: for({key, :settings, path, _} <- @sections, do: {key, path})

  @doc "Every address of Settings but People's: the router's routes."
  def addresses do
    [@base | Enum.map(routes() ++ [agents: @base <> "/agents"], &elem(&1, 1))] ++
      Enum.map(moved(), &elem(&1, 0)) ++ for(page <- ~w(new connect apps/:app :agent), do: "#{@base}/agents/#{page}")
  end

  @doc """
  What an address of Settings shows: the `section`, the `page` inside it (`:index` for its own), the
  `pane` that draws it, and what a phone shows (`screen`). `{:moved, address}` for one from before.
  """
  def at(path, params) do
    case String.split(String.replace_prefix(path, @base, ""), "/", trim: true) do
      [] -> at(:general, :index, params, "list")
      ["agents"] -> at(:agents, :index, params)
      ["agents", page] when page in ~w(new connect) -> at(:agents, String.to_existing_atom(page), params)
      ["agents", "apps", id] -> at(:agents, {:app, id}, params)
      ["agents", id] -> at(:agents, {:agent, id}, params)
      ["people"] -> at(:people, :index, params)
      ["people", "new"] -> at(:people, :new, params)
      ["people", "server"] -> at(:server, :server, params)
      ["people", id] -> at(:people, id, params)
      [name] -> if(section = @moved["/" <> name], do: {:moved, path(section)}, else: at(named(name), :index, params))
    end
  end

  defp at(section, page, params, screen \\ "detail"), do: %{section: section, page: page, pane: @panes[view(section)], screen: screen, params: params}
  defp named(name), do: @sections |> List.keyfind(@base <> "/" <> name, 2) |> elem(0)
  defp view(section), do: @sections |> List.keyfind(section, 0) |> elem(1)

  def path(section), do: @sections |> List.keyfind(section, 0) |> elem(2)
  # What it's about: tips, or without any only your other devices.
  def name(:support), do: Wx.TipJar.words(if(Wx.TipJar.web?(), do: "page", else: "page_without_tips"))
  def name(section), do: @sections |> List.keyfind(section, 0) |> elem(3)

  @doc """
  The sections `user` (as the database has them now) has, for `dialog/1`: people and the
  server only for an admin of a self-hosted server.
  """
  def nav(user) do
    admin = Wx.People.admin?(user)
    backup = if admin, do: Wx.LastBackup.state()

    for {heading, sections} <- @groups, sections = Enum.filter(sections, &here?(&1, admin)), sections != [] do
      {heading, for({key, _, path, name, icon} <- sections, do: %{key: key, path: "/app/settings" <> path, name: if(key == :support, do: name(key), else: name), icon: icon(key, icon), note: note(key, backup)})}
    end
  end

  def has?(nav, section), do: Enum.any?(nav, fn {_, sections} -> Enum.any?(sections, &(&1.key == section)) end)

  defp here?({_, :people, _, _, _}, admin), do: admin
  defp here?(_, _), do: true

  defp icon(:support, icon), do: if(Wx.TipJar.web?(), do: icon, else: "icon-hero-computer-desktop-micro")
  defp icon(_, icon), do: icon

  defp note(:server, :never), do: "No backup yet"
  defp note(:server, :old), do: "The last backup is old"
  defp note(_, _), do: nil

  attr :at, :map, required: true, doc: "From at/2."
  attr :nav, :list, required: true, doc: "From nav/1."
  attr :user, :map, required: true
  slot :inner_block, required: true

  @doc "The dialog: the sections, whose account it is, and the open section beside them. `close_settings` closes it."
  def dialog(assigns) do
    ~H"""
    <dialog class="wx-settings" id="settings" phx-hook="Dialog" data-close="close_settings" data-screen={@at.screen} phx-mounted={JS.ignore_attributes(["open"])} aria-labelledby="settings-title">
      <div class="wx-settings-side">
        <h1 id="settings-title">Settings</h1>
        <nav class="wx-sections-nav" aria-label="Settings">
          <div :for={{heading, sections} <- @nav} class="wx-sections-group" role="group" aria-label={heading || "You"}>
            <h2 :if={heading} aria-hidden="true">{heading}</h2>
            <.link :for={s <- sections} {if(same_page?(s.key, @at.section), do: %{patch: s.path}, else: %{navigate: s.path})} id={"nav-" <> Atom.to_string(s.key)}
              class={["wx-section-link", s.key == @at.section && "wx-on"]} aria-current={s.key == @at.section && "page"}>
              <.icon name={s.icon} />
              <span>{s.name}<small :if={s.note} id={"nav-#{s.key}-note"}>{s.note}</small></span>
            </.link>
          </div>
        </nav>
        <div class="wx-settings-who" id="settings-who">
          <strong><bdi>{@user.name}</bdi></strong>
          <span :if={@user.email}>{@user.email}</span>
          <%!-- Which commit this server runs (deploys pass it in; a local server has none). --%>
          <span :if={Wx.Build.commit()} id="server-commit">Server version {Wx.Build.commit()}</span>
        </div>
      </div>
      {render_slot(@inner_block)}
      <button type="button" class="wx-settings-close" id="close-settings" phx-click="close_settings" aria-label="Close" title="Close (Esc)"><.icon name="icon-hero-x-mark" /></button>
    </dialog>
    """
  end

  # People is a live session of its own (router.ex).
  defp same_page?(a, b), do: view(a) == :people == (view(b) == :people)

  attr :id, :string, required: true
  attr :section, :atom, required: true
  attr :page, :any, default: :index, doc: "The page inside the section: each one starts at its top."
  attr :up, :string, default: nil, doc: "On a page inside the section: the address of the section's own page."
  slot :action, doc: "The section's main action, beside its name."
  slot :inner_block, required: true

  @doc """
  The open section, inside its component's root (`#settings-pane`: what events in it name as their target).
  It has the focus when the dialog opens, so the arrow keys scroll it and no control looks chosen.
  """
  def section(assigns) do
    ~H"""
    <div class="wx-settings-scroll" id={"settings-at-#{@section}-#{slug(@page)}"} tabindex="-1" autofocus>
      <div class="wx-section" id={"section-" <> Atom.to_string(@section)}>
        <.link :if={@up} patch={@up} class="wx-back-link" id="back-to-section"><.icon name="icon-chevron-left" />{name(@section)}</.link>
        <.link :if={!@up} patch="/app/settings" class="wx-back-link wx-phone-back" id="back-to-settings"><.icon name="icon-chevron-left" />Settings</.link>
        <header :if={!@up}>
          <h2>{name(@section)}</h2>
          {render_slot(@action)}
        </header>
        <div class="wx-section-body" id={@id}>{render_slot(@inner_block)}</div>
      </div>
    </div>
    """
  end

  defp slug({kind, id}), do: "#{kind}-#{id}"
  defp slug(page), do: page

  attr :title, :string, default: nil
  attr :hint, :string, default: nil
  attr :rest, :global, doc: "For the title."

  @doc "What starts a group of settings: its title, what it's for in a line, and a line under both."
  def heading(assigns) do
    ~H"""
    <div class="wx-heading">
      <h3 :if={@title} {@rest}>{@title}</h3>
      <p :if={@hint} class="wx-quiet">{@hint}</p>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :icon, :string, default: nil
  attr :for, :string, default: nil, doc: "The id of the control it names."
  attr :hint, :string, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  @doc "One setting: its name on the left, its control on the right."
  def setting(assigns) do
    ~H"""
    <div class="wx-setting" {@rest}>
      <.icon :if={@icon} name={@icon} class="wx-nav-icon" />
      <div class="wx-setting-words"><label for={@for}>{@label}</label><small :if={@hint} id={@for && @for <> "-hint"}>{@hint}</small></div>
      {render_slot(@inner_block)}
    </div>
    """
  end
end
