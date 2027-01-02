defmodule WxWeb.AppLive do
  @moduledoc """
  The web app: sidebar, the selected list (or smart list, or search), and the
  selected to-do. Reads come from `Wx.Web`; writes go through the API router,
  so they broadcast to everyone's apps like any other write. This page
  listens on the user's topic and reloads when anything they can see changes.

  On a phone it's one thing at a time, as the iPhone app is: the lists (`/app`),
  then a list, then a to-do. Which one is `screen/2`, from the address and the
  data; every screen is in the page whatever its width, and app.css shows one
  (the end of the file: On a phone).

  Settings is a dialog over it (`WxWeb.SettingsPage`): `/app/settings/…` keeps what's behind as it is.

  Several lists can be open next to each other (`Wx.OpenLists`). The address says which:
  `/app/lists/A?beside=B,today&task=x&in=1` is A, B and Today, with a to-do of B open. `chat=1` is the
  chat of the first list (`2`: the second's), floating over it (`WxWeb.ChatView`), with or without a to-do open. This page shows
  the first list and what's open beside it; each list beside it is a `WxWeb.PaneLive`, which runs the
  same code for its own list and sends this page what concerns all of them (`handle_info({:pane, …})`).
  """

  use WxWeb, :live_view
  import Ecto.Query, only: [from: 2]
  alias Wx.{ItemQuery, Web}
  alias WxWeb.SettingsPage

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    if connected?(socket), do: Phoenix.PubSub.subscribe(Wx.PubSub, Wx.Api.Broadcast.topic(user.id))
    offset = if(connected?(socket), do: get_connect_params(socket)["tz_offset"], else: nil) || 0
    zone = if(connected?(socket), do: get_connect_params(socket)["time_zone"], else: nil)
    if connected?(socket), do: save_time_zone(user, zone)
    if connected?(socket), do: Web.adopt_languages(user, get_connect_params(socket)["languages"])

    {:ok,
     socket
     |> assign(time_zone: when_zone(user, zone))
     # The When popover's session state: the month browsed (nil: the due month or this one),
     # and a refused reminder time's message.
     |> assign(when_month: nil, when_problem: nil, when_custom: false, agent_ask: nil)
     |> assign(tz_offset: offset * 60, show_completed: false, folds: MapSet.new(), error: nil, sharing: nil, renaming: nil, refresh_queued: false)
     |> assign(folder_sharing: nil, moving: nil, page_pending: MapSet.new(), inviting: nil, invite_problems: [], invite_not_here: [])
     # Report or block (WxWeb.Reporting): what's being reported, nil when the dialog is closed.
     |> assign(reporting: nil)
     # The add field's date to tap ({label, quick}) and the one tapped (it's what the add uses).
     |> assign(add_suggestion: nil, add_accepted: nil, add_declined: nil, add_dates: [], add_typed: false, add_starred: false, add_assignee: nil)
     |> assign(selected: MapSet.new(), last_clicked: nil, undo_ids: [], undo_completed: [], moved: nil, undo_timer: nil, reminders: [], confirm_delete: nil, row_menu: nil, device_open: false, device: nil, device_problem: nil, activity_open: false, activity_expanded: MapSet.new(), help_open: false, history: nil)
     # Settings: what its address shows (SettingsPage.at/2; nil when it's closed), its sections,
     # and how often this page has read everything again, which is when Settings does too.
     |> assign(settings: nil, settings_nav: [], loads: 0)
     |> assign(epoch: 0, midnight: nil, view: nil, home: false, item_filter: "all", page_edit: nil, link_others: nil)
     # The Agents smart list's switcher: my agents' to-dos or everyone's ("mine", "everyone").
     |> assign(agents_scope: "mine", trash_ask: nil, trash_menu: nil, unfolded_in_trash: MapSet.new())
     # The lists open beside the first (`beside`), which of them all the open to-do is in (`at`, 0 the
     # first) and which was used last (`active`, a view). `panes`: each one's process and what it has
     # selected and shown. In a pane itself: `pane`, and `dom`, what its elements' ids begin with.
     # `row_task`: the open to-do, when it was opened in this list.
     |> assign(beside: [], at: 0, active: nil, panes: %{}, pane: false, dom: "", row_task: nil, nav_menu: nil, elsewhere: [])
     # The list's chat (WxWeb.ChatView). `chat_at`: which open list's floats over it (nil: none); `row_chat`: this list's does.
     # `chat`: what it shows (Wx.ChatPane), `chat_shown` how many messages. While it's closed, `glance` shows beside the
     # list's people: `chat_known` is its newest message at the last look, `chat_sent` what you just sent from here.
     # `chat_people`: who's on the list with you, nil where there's no chat; `add_mode`, `add_message`: the add field
     # writes to it (Wx.ListChat.message?/3); `chat_offers`: your agents that @ offers in it (Wx.AgentOffers).
     |> assign(chat_at: nil, row_chat: false, chat_offers: nil, chat: nil, chat_shown: Wx.ChatPane.page(), glance: nil, chat_known: nil, chat_sent: nil, chat_timer: nil)
     |> assign(chat_editing: nil, chat_people: nil, chat_writes: false, add_mode: :auto, add_message: false)
     # A search (WxWeb.QueryField): `query_text` is what's in its field; `query_offers` the pills offered (nil: none
     # now), `query_at` the chosen one. `query_edit`: what a saved search or smart list looks for instead, not saved.
     # `editing`: the smart list whose search is shown, to change it (a view).
     |> assign(query_text: "", query_offers: nil, query_at: nil, query_edit: nil, editing: nil, query_names: nil)
     |> assign(cmd_open: false, cmd_query: "", cmd_index: 0, cmd_drill: nil, cmd_add: nil, cmd_sections: [], sidebar_hidden: false, presence_topic: nil, present: [], here: %Wx.PresenceTimeline{}, here_now: 0, idle: false)
     |> allow_upload(:item_file, accept: :any, max_entries: 20, max_file_size: 100_000_000, external: &presign_item_upload/2, auto_upload: true, progress: &item_upload_progress/3)
     |> allow_upload(:file, accept: :any, max_entries: 5, max_file_size: 100_000_000, external: &presign_upload/2, auto_upload: true, progress: &upload_progress/3)}
  end

  @impl true
  # A to-do's own address (Copy Link): /app/tasks/<id> opens it in its list.
  def handle_params(%{"task_id" => id}, uri, socket) do
    socket = assign(socket, origin: origin(uri))

    case Web.task_detail(socket.assigns.current_user, Wx.TaskLink.id(id)) do
      %{task: task} ->
        views = if socket.assigns.view, do: views(socket.assigns), else: []

        to =
          case Enum.find_index(views, &(&1 == {:list, task.list_id})) do
            nil -> address([{:list, task.list_id}], task.id, 0)
            # (From a message: its chat stays open.)
            i -> address(views, task.id, i, socket.assigns.chat_at)
          end

        {:noreply, push_patch(socket, to: to, replace: true)}

      _ -> {:noreply, socket |> put_flash(:error, "That to-do isn't in your lists.") |> push_patch(to: "/app", replace: true)}
    end
  end

  def handle_params(params, uri, %{assigns: %{live_action: :settings}} = socket) do
    nav = SettingsPage.nav(Wx.Repo.get!(Wx.User, socket.assigns.current_user.id))

    case SettingsPage.at(URI.parse(uri).path, params) do
      {:moved, to} ->
        {:noreply, push_patch(socket, to: to, replace: true)}

      at ->
        cond do
          # Stripe sends people back to /app/settings?thanks=1 (docs/tip-jar.md).
          at.screen == "list" and params["thanks"] == "1" and Wx.TipJar.web?() ->
            {:noreply, push_patch(socket, to: SettingsPage.path(:support) <> "?thanks=1", replace: true)}

          not SettingsPage.has?(nav, at.section) ->
            {:noreply, push_patch(socket, to: "/app/settings", replace: true)}

          true -> {:noreply, open_settings(socket, at, nav, uri)}
        end
    end
  end

  def handle_params(params, uri, socket) do
    socket = if socket.assigns.settings, do: assign(socket, settings: nil, page_title: "Wxnderlist"), else: socket
    {:noreply, params |> show_view(assign(socket, origin: origin(uri))) |> tell_panes() |> close_gone()}
  end

  # One dialog at a time. What's behind stays as it was; opened by its address, that's the lists.
  defp open_settings(socket, at, nav, uri) do
    socket =
      assign(socket, settings: at, settings_nav: nav, origin: origin(uri), page_title: "#{SettingsPage.name(at.section)} · Settings",
        activity_open: false, device_open: false, device: nil, help_open: false, cmd_open: false, history: nil, sharing: nil, folder_sharing: nil, inviting: nil)

    if socket.assigns[:open], do: socket, else: show_view(%{}, socket)
  end

  # The list (or smart list, or search) the address names, with its open to-do.
  @doc false
  def show_view(params, socket) do
    user = socket.assigns.current_user

    view =
      cond do
        q = params["q"] -> if(String.trim(q) == "", do: :inbox, else: {:search, q |> ItemQuery.parse() |> ItemQuery.text()})
        socket.assigns[:live_action] == :search -> {:search, ""}
        id = params["saved_id"] -> {:saved, id}
        id = params["list_id"] -> {:list, id}
        params["kind"] == "trash" -> {:trash, "trash"}
        params["kind"] in Web.smart_lists() -> {:smart, params["kind"]}
        true -> :inbox
      end

    # /app itself: the lists on a phone, the Inbox beside them on a wide screen.
    home = view == :inbox

    view =
      if view == :inbox do
        case Web.sidebar(user).inbox do
          {inbox, _} -> {:list, inbox.id}
          nil -> {:smart, "all"}
        end
      else
        view
      end

    beside = if(socket.assigns.pane, do: [], else: beside(view, params["beside"]))
    task = params["task"]
    at = if(task, do: at(params["in"], beside), else: 0)
    chat_at = chat_at(params["chat"], beside)
    # The first list closed: the one that was beside it goes on here as it was.
    socket = if view != socket.assigns.view && socket.assigns.panes[view], do: assign(socket, socket.assigns.panes[view].state), else: socket
    stays = view == socket.assigns.view or is_map_key(socket.assigns.panes, view)
    # A selection belongs to the list it was made in.
    selected = if stays, do: socket.assigns.selected, else: MapSet.new()
    # The filter pill belongs to the list it was chosen in.
    filter = if stays, do: socket.assigns.item_filter, else: "all"
    socket = if params["task"] != socket.assigns[:task_id], do: assign(socket, when_month: nil, when_problem: nil, when_custom: false), else: socket
    socket = if task != socket.assigns[:task_id], do: assign(socket, agent_ask: nil), else: socket
    chat_list = chat_at && Enum.at([view | beside], chat_at)
    socket = if chat_list != chat_list(socket.assigns), do: assign(socket, agent_ask: nil, chat_editing: nil, chat_shown: Wx.ChatPane.page()), else: socket
    # What's known of a list's chat, and a message being written to it in the add field, belong to the list.
    socket = if view != socket.assigns.view, do: assign(socket, chat_known: nil, chat_sent: nil, add_mode: :auto, add_message: false), else: socket
    # A search being changed is the open one's, and so is what's typed.
    socket =
      cond do
        view == socket.assigns.view -> socket
        match?({{:search, _}, {:search, _}}, {view, socket.assigns.view}) -> socket
        true -> assign(socket, query_edit: nil, query_text: "", query_offers: nil, query_at: nil, editing: if(socket.assigns.editing == view, do: view))
      end

    # So does a delete being asked about.
    socket = if view == socket.assigns.view, do: socket, else: assign(socket, confirm_delete: nil, trash_ask: nil, trash_menu: nil)
    # Only the open item changed (a to-do opened or closed in the list that's shown): only what hangs on it reloads.
    detail_only = connected?(socket) and view == socket.assigns.view and Map.has_key?(socket.assigns, :open)
    socket = socket |> assign(view: view, home: home, task_id: task, selected: selected, item_filter: filter)
    socket = socket |> assign(beside: beside, at: at, row_task: at == 0 && task, chat_at: chat_at, row_chat: chat_at == 0, panes: Map.take(socket.assigns.panes, beside)) |> track_presence()
    # Opening a to-do marks everything about it seen.
    if params["task"] && connected?(socket) && !match?({:trash, _}, view), do: Web.mark_seen(user, params["task"])
    if(detail_only, do: load_detail(socket, true), else: load(socket))
  end

  # The lists an address says are open beside `view`: list ids and smart lists' kinds.
  defp beside(view, open) do
    places =
      for place <- String.split(to_string(open), ",", trim: true), view = to_view(place), do: view

    [view | places] |> Wx.OpenLists.new() |> tl()
  end

  defp to_view(place) do
    cond do
      place in Web.smart_lists() -> {:smart, place}
      Wx.UUIDv7.valid?(place) -> {:list, place}
      true -> nil
    end
  end

  # Which open list's chat an address says is open: `chat=1` is the first's.
  defp chat_at(n, beside), do: with({n, ""} when n > 0 and n <= length(beside) + 1 <- Integer.parse(to_string(n)), do: n - 1, else: (_ -> nil))

  # That list.
  defp chat_list(%{chat_at: nil}), do: nil
  defp chat_list(%{chat_at: at} = assigns), do: Enum.at(views(assigns), at)

  # Where its chat is when `views` are open; nil once the list isn't.
  defp chat_in(assigns, views), do: with(%{} = _ <- assigns, view when view != nil <- chat_list(assigns), do: Enum.find_index(views, &(&1 == view)))

  # A view as addresses and the page's elements name it.
  defp place({:search, _}), do: "search"
  defp place({_, name}), do: name

  defp at(n, beside) do
    case Integer.parse(to_string(n)) do
      {n, ""} when n > 0 and n <= length(beside) -> n
      _ -> 0
    end
  end

  # ── Lists beside the first ──

  defp views(assigns), do: [assigns.view | assigns.beside]

  # The list in use: keys and ⌘K are for it. The one the open to-do is in, else the open chat's, else the one used last.
  defp active(%{task_id: task, at: at} = assigns) when task != nil, do: Enum.at(views(assigns), at)
  defp active(%{chat_at: at} = assigns) when at != nil, do: Enum.at(views(assigns), at)
  defp active(assigns), do: if(assigns.active in assigns.beside, do: assigns.active, else: assigns.view)

  # The open item's list, when it's open from somewhere else (as WxCore's ListPill).
  defp list_elsewhere(%{detail: %{task: task}, lists: lists} = assigns), do: if(Enum.at(views(assigns), assigns.at) != {:list, task.list_id}, do: lists[task.list_id])

  # The address of that list in place of the one the item is open from (or where it's open already), with `task` open.
  defp its_list(assigns, id, task) do
    open = views(assigns)
    views = if {:list, id} in open, do: open, else: List.replace_at(open, assigns.at, {:list, id})
    address(views, task, Enum.find_index(views, &(&1 == {:list, id})), chat_in(assigns, views))
  end

  # Each pane's open to-do, and whether its chat is: only the list it was opened in has it.
  defp tell_panes(socket) do
    for {view, i} <- Enum.with_index(socket.assigns.beside, 1), pane = socket.assigns.panes[view],
        do: send(pane.pid, shows(socket.assigns, i))

    socket
  end

  defp shows(%{at: at, task_id: task, chat_at: chat}, i), do: {:show, if(at == i, do: task), chat == i}

  # The address of `views` with a to-do open in the one at `at`, and the chat of the one at `chat`.
  defp address([view | beside], task, at, chat \\ nil) do
    [path | query] = view |> view_path() |> String.split("?")
    others = Enum.map_join(beside, ",", &place/1)
    query = query ++ if(others == "", do: [], else: ["beside=" <> others]) ++ if(task, do: ["task=#{task}"], else: []) ++ if(task && at > 0, do: ["in=#{at}"], else: []) ++ if(chat, do: ["chat=#{chat + 1}"], else: [])
    Enum.join([path | if(query == [], do: [], else: [Enum.join(query, "&")])], "?")
  end

  # Other lists open: the to-do, and the chat, stay open when their list does.
  defp show_lists(socket, views, opts \\ []) do
    %{at: at, task_id: task} = socket.assigns
    at = task && Enum.find_index(views, &(&1 == Enum.at(views(socket.assigns), at)))
    push_patch(socket, [to: address(views, at && task, at || 0, chat_in(socket.assigns, views))] ++ opts)
  end

  # From the command bar with ⌥↩: a list beside the others (or the one that's open), with an item of it open.
  defp open_beside(socket, view, item) do
    views = Wx.OpenLists.beside(views(socket.assigns), view)
    socket = assign(socket, cmd_open: false, cmd_query: "", cmd_index: 0, active: view)
    if item, do: {:noreply, push_patch(socket, to: address(views, item, Enum.find_index(views, &(&1 == view)), chat_in(socket.assigns, views)))}, else: {:noreply, show_lists(socket, views)}
  end

  # Where to go when the first list goes: the ones beside it, or the lists.
  defp after_gone(%{assigns: %{beside: []}}), do: "/app"
  defp after_gone(%{assigns: %{beside: beside}}), do: address(beside, nil, 0)

  # A list that's gone (deleted, or you were removed) closes, unless it's the only one open.
  defp close_gone(%{assigns: %{view: {:saved, _}, kept_query: nil}} = socket), do: push_patch(socket, to: after_gone(socket), replace: true)
  # Put back or deleted for good, here or elsewhere: it isn't open any more.
  defp close_gone(%{assigns: %{view: {:trash, _}, task_id: id, trashed: nil}} = socket) when id != nil,
    do: push_patch(socket, to: app_path(socket, task: nil), replace: true)

  defp close_gone(%{assigns: %{beside: []}} = socket), do: socket

  defp close_gone(socket) do
    %{lists: lists, sidebar: sidebar} = socket.assigns
    invited = for {:list, m, _} <- sidebar.invitations, do: m.list_id
    views = views(socket.assigns)

    case Wx.OpenLists.keep(views, fn {kind, id} -> kind != :list or is_map_key(lists, id) or id in invited end) do
      ^views -> socket
      left -> show_lists(socket, left, replace: true)
    end
  end

  # To-dos of the lists beside this one that a message here is about (their titles; a delete being asked).
  # Only ones this person can read: the open one's id comes from the address, which can say anything.
  defp elsewhere(%{assigns: %{beside: []}}, _shown), do: []

  defp elsewhere(socket, shown) do
    ids = Enum.reject((socket.assigns.confirm_delete || []) ++ socket.assigns.undo_completed, &MapSet.member?(shown, &1))
    if ids == [], do: [], else: Wx.Sync.Reads.tasks_by_ids(socket.assigns.current_user, ids)
  end

  # Everything on screen, from the database: no database reads at render time, so
  # what's on screen after any change is what a fresh load would show.
  defp load(socket), do: Web.reading(fn -> load_all(socket) end)

  defp load_all(socket) do
    # The user too (their name changes from other devices).
    user = Wx.Repo.get(Wx.User, socket.assigns.current_user.id) || socket.assigns.current_user
    # Read before everything else: every change committed by now is in what's read below.
    root_revision = Wx.Repo.one(from r in Wx.Root, where: r.id == ^user.root_id, select: r.revision)
    socket = assign(socket, current_user: user, root_revision: root_revision)
    today = local_date(socket)
    theme = Web.setting(user, "theme", Wx.Theme.default_name())
    sidebar = Web.sidebar(user)
    trash = if match?({:trash, _}, socket.assigns.view), do: Wx.TrashContent.make(user)
    saved_searches = Web.saved_searches(user)
    kept_query = kept_query(user, socket.assigns, saved_searches)
    # Saved elsewhere meanwhile: nothing's changed any more.
    query_edit = if(kept_query && socket.assigns.query_edit != kept_query, do: socket.assigns.query_edit)
    query = query_edit || kept_query || with({:search, q} <- socket.assigns.view, do: ItemQuery.parse(q), else: (_ -> nil))

    tasks =
      case socket.assigns.view do
        {:smart, "agents"} when socket.assigns.agents_scope == "everyone" -> Web.agents_tasks(user, "everyone", today, query)
        {:smart, kind} when query != nil -> Web.smart_found(user, kind, query, today)
        {kind, _} when kind in [:search, :saved] -> if(query, do: Web.found(user, query, today), else: [])
        view -> Web.tasks(user, view, today)
      end
    # Every list holds pages, links and files beside to-dos (smart lists show only to-dos).
    mixed = match?({:list, _}, socket.assigns.view)
    file_types = Web.file_types(tasks)
    # Each web link row's mark, as state: rows redraw when it changes.
    link_marks = for t <- tasks, web_link?(t), into: %{}, do: {t.id, link_mark_image(t.url)}
    # Only open items count for the pills: completed ones are always to-dos, tucked away. In the
    # Completed smart list they're all there is. Where there are pills: Web.item_pills?.
    completed_view = socket.assigns.view == {:smart, "completed"}
    counted = Enum.filter(tasks, &(&1.completed == completed_view))
    bar = if Web.item_pills?(socket.assigns.view), do: Web.item_bar(counted, file_types, socket.assigns.item_filter), else: %{pills: [], selected: "all"}
    filter = bar.selected
    all_tasks = tasks
    tasks = Enum.filter(tasks, &Web.item_matches?(&1, filter, file_types))
    {open, done} = Enum.split_with(tasks, &(not &1.completed))
    done = Enum.sort_by(done, &(&1.completed_at || &1.updated_at), {:desc, DateTime})
    # The rows Group by groups: the open ones; in Completed, the completed ones.
    grouped = if completed_view, do: done, else: open
    detail = open_detail(user, socket.assigns)
    lists = Web.readable_lists(user)
    lists_by_id = Map.new(lists, &{&1.id, &1})
    shown = MapSet.new(open ++ done, & &1.id)
    elsewhere = elsewhere(socket, shown)
    # The sharing panel closes when its list goes away (deleted, or you were removed).
    sharing = socket.assigns.sharing && Map.has_key?(lists_by_id, socket.assigns.sharing) && socket.assigns.sharing
    sharing_members = (sharing && members(user, sharing)) || []
    activity_open = socket.assigns.activity_open
    # A shared folder's members panel closes when the folder goes away (deleted, or you left).
    folder = Enum.find_value(sidebar.items, fn {:shared_folder, f, _} -> f.id == socket.assigns.folder_sharing && f; _ -> nil end)
    move_change = move_change(user, socket.assigns.moving)
    users = Web.users_by_id(user)

    # Group by (nil in a search: results group by list).
    # Today groups by date while something in it is overdue (Wx.Grouping.standard/2): before the filter pills, as the apps.
    overdue = socket.assigns.view == {:smart, "today"} and Enum.any?(all_tasks, &overdue?(&1, today))
    grouping = grouping(user, socket.assigns.view, overdue)

    # An invitation you haven't answered, for the list that's open: shown instead of its to-dos.
    invitation =
      case socket.assigns.view do
        {:list, id} -> Enum.find_value(sidebar.invitations, fn {:list, m, title} when m.list_id == id -> {m, title}; _ -> nil end)
        _ -> nil
      end

    socket
    |> assign(
      today: today,
      start_week: if(detail, do: Web.setting(user, "start_week", "monday"), else: "monday"),
      sidebar: sidebar,
      invitation: invitation,
      mixed: mixed,
      pills: bar.pills,
      filter_on: filter,
      file_types: file_types,
      link_marks: link_marks,
      open: open,
      done: done,
      detail: detail,
      page: page_view(user, detail, lists_by_id, socket.assigns[:page_pending] || MapSet.new()),
      link_preview: link_preview(detail),
      link_titles: link_titles(user, detail),
      agent_offers: agent_offers(user, detail, lists_by_id, users),
      # "Link an item": this list's items, then other lists' (all at once when the list is
      # private to you; after "Other lists" when it's shared). Wx.Web.link_candidates/3.
      link_candidates: detail && Web.link_candidates(user, detail, socket.assigns.link_others == detail.task.id),
      lists: lists_by_id,
      users: users,
      title: if(invitation, do: elem(invitation, 1), else: title(socket.assigns.view, lists, saved_searches)),
      theme_style: theme_style(theme, Web.setting(user, "font", "theme"), Web.setting(user, "appearance", Wx.Theme.default_appearance(theme))),
      theme_sound: Wx.Theme.get(theme).sound,
      # Smart lists in the sidebar follow the same settings as the apps: show, auto (when not empty), hide.
      smart: Web.visible_smart_lists(user, today),
      trash: trash,
      trashed: trashed(user, trash, socket.assigns.task_id),
      trash_shown: Wx.TrashContent.shown?(user, Web.setting(user, Wx.TrashWords.setting(), "auto")),
      groups: groups(user, socket.assigns.view, grouped, today, grouping, users, socket.assigns.tz_offset),
      group_by: grouping,
      agents_view: socket.assigns.view == {:smart, "agents"},
      saved_searches: Web.saved_counts(user, saved_searches, today),
      query: query,
      kept_query: kept_query,
      query_edit: query_edit,
      # Read when typing starts: every tag is.
      query_names: nil,
      query_text: if(query, do: Wx.QueryTyping.show(query, socket.assigns.query_text), else: ""),
      # A search for what's completed shows it, as Completed does.
      completed_search: query != nil and not completed_view and {:is, "completed"} in query.pills,
      # The Group by button: where the view offers grouping and has rows to group.
      group_choices: if(grouping && grouped != [] && !invitation, do: Wx.Grouping.choices(smart_kind(socket.assigns.view)), else: []),
      row_meta: Web.row_meta(open ++ done, user, local_date(socket)),
      # For load_detail/1: what the rows and the list's text are made from.
      all_tasks: all_tasks,
      # The list's sort (mine) and the list as text for the ⋯ menu's copy (not filtered by the pills).
      sort: (mixed && Web.list_sort(user, current_list_id(socket))) || "shared",
      list_text: (mixed && lists_by_id[current_list_id(socket)] && Wx.ListText.for_tasks(lists_by_id[current_list_id(socket)].title, all_tasks)) || nil,
      unread_activity: Web.unread_activity(user),
      device_card: Wx.OIDC.on?() and Wx.OIDC.device_card?(Wx.Repo.get!(Wx.User, user.id)),
      sounds: Web.setting(user, "sounds", "true") == "true",
      # Selected to-dos that are no longer shown aren't selected.
      selected: MapSet.intersection(socket.assigns.selected, shown),
      # "Delete …?" asks about to-dos that are shown; gone when none of them is.
      confirm_delete: confirming(socket.assigns.confirm_delete, MapSet.union(shown, MapSet.new(elsewhere, & &1.id))),
      elsewhere: elsewhere,
      sharing: sharing || nil,
      sharing_members: sharing_members,
      # Mine among them: whether I may invite, and whose role I may change (Wx.Permissions).
      sharing_me: Wx.Permissions.membership_for(sharing_members, user.id),
      # The sharing sheets (Wx.SharingSheet, as the apps draw them): the open list's, a shared folder's.
      share_list: sharing && share_view(user, {:list, sharing}, users),
      share_folder: folder && share_view(user, {:folder, folder.id}, users),
      folder_sharing: folder && folder.id,
      sharing_folder: folder,
      moving: move_change && socket.assigns.moving,
      move_change: move_change,
      activity: activity_open && Wx.Web.activity_feed(user),
      history: reload_history(socket.assigns.history, user),
      cmd: command_matches(socket.assigns, detail, lists, sidebar, user),
      # Others with this list open (and what they have open): the header and row pills.
      present: present(socket.assigns.presence_topic, user)
    )
    |> load_chat()
    |> track_here()
    |> then(&assign(&1, header_people: header_people(&1.assigns, user)))
    |> split_cmd()
    |> reload_settings()
    |> schedule_midnight()
  end

  defp theme_style(theme, font, appearance),
    do: Wx.Theme.stylesheet("#wx-app", theme, font, appearance) <> "\n" <> Wx.Theme.floating_stylesheet("#wx-app :is(.wx-float, .wx-chat-button.wx-lifts)", theme, appearance)

  # Settings, when it's open, reads its section again (WxWeb.SettingsPane.update/2 and the others).
  defp reload_settings(%{assigns: %{settings: nil}} = socket), do: socket
  defp reload_settings(socket), do: assign(socket, loads: socket.assigns.loads + 1, settings_nav: SettingsPage.nav(Wx.Repo.get!(Wx.User, socket.assigns.current_user.id)))

  # What hangs on the open item, and what writing on its page or opening it
  # changes: the item and its page, the rows' meta (unread, checklist counts,
  # the page's first line), the list as text (it holds subtasks), and when
  # it's opened, Activity's unread count (opening marks things seen). Opening an item and editing its
  # page reload only this; any write also comes back as a live change
  # (handle_info, queue_refresh), and that reloads everything.
  defp load_detail(socket, opened \\ false), do: Web.reading(fn -> load_detail_now(socket, opened) end)

  defp load_detail_now(socket, opened) do
    user = socket.assigns.current_user
    detail = open_detail(user, socket.assigns)
    lists_by_id = socket.assigns.lists
    lists = Web.readable_lists(user)
    mixed = socket.assigns.mixed
    list = mixed && lists_by_id[current_list_id(socket)]

    socket
    |> assign(
      detail: detail,
      trashed: trashed(user, socket.assigns.trash, socket.assigns.task_id),
      page: page_view(user, detail, lists_by_id, socket.assigns[:page_pending] || MapSet.new()),
      link_preview: link_preview(detail),
      link_titles: link_titles(user, detail),
      agent_offers: agent_offers(user, detail, lists_by_id, socket.assigns.users),
      link_candidates: detail && Web.link_candidates(user, detail, socket.assigns.link_others == detail.task.id),
      row_meta: Web.row_meta(socket.assigns.open ++ socket.assigns.done, user, local_date(socket)),
      list_text: (list && Wx.ListText.for_tasks(list.title, socket.assigns.all_tasks)) || nil,
      cmd: command_matches(socket.assigns, detail, lists, socket.assigns.sidebar, user)
    )
    |> load_chat()
    |> split_cmd()
    |> then(&if(opened, do: assign(&1, unread_activity: Web.unread_activity(user)), else: &1))
  end

  # The titles of the to-dos its comments link to.
  defp link_titles(user, detail), do: Web.link_titles(user, Wx.LinkedText.ids(for c <- (detail && detail.comments) || [], do: c.text))

  # The list's chat: what shows of it beside its people, and, on the page itself, the one that's open.
  # Both change with the time alone (a pill shrinks, an agent is late): then it's read again.
  defp load_chat(socket), do: Web.reading(fn -> load_chat_now(socket) end)

  defp load_chat_now(socket) do
    %{current_user: user, lists: lists, users: users} = socket.assigns
    list = if(is_nil(socket.assigns.invitation), do: open_list(socket.assigns))
    people = Wx.ChatPane.people(user, list)
    {glance, known} = if people, do: Wx.ChatPane.glance(user, list, socket.assigns.chat_known, socket.assigns.chat_sent), else: {nil, nil}
    glance = if(socket.assigns.row_chat, do: nil, else: glance)

    chat =
      with false <- socket.assigns.pane, {:list, id} <- chat_list(socket.assigns) do
        Wx.ChatPane.read(user, lists[id], users, socket.assigns.chat_shown, &last_seen_words(&1, socket.assigns.tz_offset))
      else
        _ -> nil
      end

    offers = if(chat && chat.can_write, do: Wx.AgentOffers.for_list(user, lists[chat.list_id], Enum.map(chat.others, &users[&1])))

    socket
    |> assign(chat: chat, chat_editing: still_mine(chat, socket.assigns.chat_editing), glance: glance, chat_known: known, chat_offers: offers)
    |> assign(chat_people: people && for(p <- people, p.id != user.id, do: p.id), chat_writes: people != nil and Wx.ChatPane.can_write?(user, list.id))
    |> chat_due(Enum.reject([glance && glance.changes_at, chat && chat.changes_at], &is_nil/1))
  end

  # The message being edited, while it's there to edit.
  defp still_mine(%{can_write: true, runs: runs}, id) when id != nil,
    do: if(Enum.any?(runs, fn run -> run.mine and Enum.any?(run.messages, &(&1.id == id)) end), do: id)

  defp still_mine(_chat, _id), do: nil

  defp chat_due(socket, times) do
    if socket.assigns.chat_timer, do: Process.cancel_timer(socket.assigns.chat_timer)
    now = System.os_time(:millisecond)
    assign(socket, chat_timer: if(times != [] and connected?(socket), do: Process.send_after(self(), :chat_due, max(Enum.min(times) - now, 0) + 20)))
  end

  # "8:12" today, "Dec 28" before.
  defp last_seen_words(at, offset) do
    local = local_time(at, offset)
    today = DateTime.utc_now() |> local_time(offset) |> DateTime.to_date()
    Calendar.strftime(local, if(DateTime.to_date(local) == today, do: "%-H:%M", else: "%b %-d"))
  end

  # The names of the list's other people: who a message is to.
  defp chat_names(assigns), do: for(id <- assigns.chat_people || [], user = assigns.users[id], do: user.name || "")

  # ⌘K's results (flat, for ↑↓ and ↩) and the same in titled sections (for drawing).
  defp split_cmd(%{assigns: %{cmd: {commands, sections}}} = socket), do: assign(socket, commands: commands, cmd_sections: sections)

  defp confirming(nil, _shown), do: nil

  defp confirming(ids, shown) do
    case Enum.filter(ids, &MapSet.member?(shown, &1)) do
      [] -> nil
      left -> left
    end
  end

  # The user's local date (their browser's time zone).
  defp local_date(socket), do: socket |> local_today() |> Date.from_iso8601!()

  # This server as the browser reached it (https://app.wxnderlist.app): Copy Link's address.
  defp origin(uri) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(uri)
    default = (scheme == "https" and port == 443) or (scheme == "http" and port == 80)
    "#{scheme}://#{host}#{if port && !default, do: ":#{port}"}"
  end

  # Days change at midnight without any write: refresh then (Today, due labels, counts).
  defp schedule_midnight(socket) do
    if connected?(socket) and socket.assigns.midnight != socket.assigns.today do
      now = DateTime.utc_now() |> DateTime.add(socket.assigns.tz_offset)
      next = socket.assigns.today |> Date.add(1) |> DateTime.new!(~T[00:00:01], "Etc/UTC")
      Process.send_after(self(), :refresh, max(DateTime.diff(next, now, :millisecond), 1000))
      assign(socket, midnight: socket.assigns.today)
    else
      socket
    end
  end

  # An open history follows its subject: recomputed on every change. It draws
  # as the activity does (Wx.ActivityFeed.from_history/1): days of events.
  defp reload_history(nil, _user), do: nil

  defp reload_history(%{subject: {kind, id}} = history, user) do
    result = if kind == "task", do: Wx.History.for_task(user, id), else: Wx.History.for_list(user, id)

    case result do
      {:ok, entries} -> Map.merge(history, %{entries: entries, feed: Wx.Web.history_feed(user, entries)})
      _ -> nil
    end
  end

  # Search results group by list; elsewhere as Group by says (Starred, All and Assigned by list until something else is picked).
  defp groups(user, {kind, _}, open, _today, _grouping, _users, _offset) when kind in [:search, :saved],
    do: for({l, ts} <- Web.grouped_by_list(user, open), do: {if(l.is_inbox, do: "Inbox", else: l.title), ts, "list:" <> l.id})

  defp groups(user, _view, open, today, grouping, users, offset) do
    by_id = Map.new(open, &{&1.id, &1})
    # By status, each agent's to-do's section (Working, Queued, Quiet: Wx.AgentWork.sections).
    sections = if grouping == "status", do: Wx.AgentWork.sections(open, today), else: %{}

    case Wx.Grouping.sections(Wx.Grouping.items(open, Web.lists_in_order(user), users, sections, offset), grouping || "none", today) do
      nil -> nil
      sections -> for {id, title, ids} <- sections, do: {title, Enum.map(ids, &by_id[&1]), id}
    end
  end

  # The open rows in the order they're drawn: grouped, section by section (a to-do under two
  # tags counts where it first shows), so j and k go down the screen.
  # A folded section's rows aren't drawn.
  defp drawn_ids(%{trash: %{rows: rows}}), do: Enum.map(rows, & &1.id)

  defp drawn_ids(%{groups: groups} = assigns) when is_list(groups) do
    groups |> Enum.reject(&folded?(assigns, elem(&1, 2))) |> Enum.flat_map(fn g -> Enum.map(elem(g, 1), & &1.id) end) |> Enum.uniq()
  end

  # Completed's rows are the completed ones.
  defp drawn_ids(%{view: {:smart, "completed"}} = assigns), do: Enum.map(assigns.done, & &1.id)
  defp drawn_ids(assigns), do: Enum.map(assigns.open, & &1.id)

  # Groups fold where Group by makes them; a search's headings (its lists) don't.
  defp foldable?({kind, _}) when kind in [:search, :saved], do: false
  defp foldable?(_), do: true
  defp fold_key(assigns, section), do: {assigns.view, assigns.group_by, section}
  defp folded?(assigns, section), do: MapSet.member?(assigns.folds, fold_key(assigns, section))

  # What the drop changes, or nil. Only someone its list offers can be assigned a to-do (Web.task_detail's assignable).
  defp group_change(user, id, by, from, to, today) do
    with %{task: task, assignable: assignable} <- Web.task_detail(user, id),
         %{} = change <- Wx.Grouping.change(task, by, from, to, today) do
      case change do
        %{"assignee_id" => who} when is_binary(who) -> if List.keymember?(assignable, who, 0), do: change
        _ -> change
      end
    end
  end

  # A grouped row's DOM id: unique per section, since by tag one to-do can be in two ("t-<n>-<id>").
  defp row_dom_id(section, id), do: "t-#{section}-#{id}"

  defp smart_kind({:smart, kind}), do: kind
  defp smart_kind(_), do: nil

  defp grouping(user, {kind, _} = view, overdue) when kind in [:list, :smart],
    do: Wx.Grouping.applied(Web.chosen_grouping(user, view), smart_kind(view), overdue)

  defp grouping(_user, _view, _overdue), do: nil

  # The item open in the Trash and what's in it to read, while it's there.
  defp trashed(user, %{rows: rows}, id) when is_binary(id) do
    if row = Enum.find(rows, &(&1.id == id)), do: %{row: row, reading: if(row.kind == "task", do: Wx.TrashContent.reading(user, id), else: Wx.TrashContent.reading(row))}
  end

  defp trashed(_user, _trash, _id), do: nil

  # The open to-do. (In the Trash an item is only read: `trashed/3`.)
  defp open_detail(_user, %{view: {:trash, _}}), do: nil
  defp open_detail(user, %{task_id: id}), do: id && Web.task_detail(user, id)

  # What Empty Trash (nil id: "") or a row's Delete Now asks; nil once there's nothing to ask about.
  defp trash_question(nil, _ask), do: nil
  defp trash_question(_trash, nil), do: nil
  defp trash_question(trash, ""), do: trash.emptying
  defp trash_question(trash, id), do: Enum.find_value(trash.rows, &(&1.id == id && &1.delete && &1.deleting))

  # What the open saved search looks for as it's saved, or the smart list being changed. Nil elsewhere, and when it's gone.
  defp kept_query(user, %{view: view, editing: editing}, saved) do
    case view do
      {:saved, id} -> Enum.find_value(saved, &(&1.id == id && &1.query))
      {:smart, kind} when editing == view -> Web.smart_query(user, kind)
      _ -> nil
    end
  end

  # What people and lists are called, for a pill.
  defp query_labels(users, lists),
    do: Map.merge(Map.new(users, fn {id, u} -> {id, u.name} end), Map.new(lists, fn {id, l} -> {id, if(l.is_inbox, do: "Inbox", else: l.title)} end))

  @doc "What the search's field shows (WxWeb.QueryField.state/4)."
  def query_state(assigns) do
    WxWeb.QueryField.state(assigns.view, assigns.query, assigns.kept_query,
      %{text: assigns.query_text, offers: assigns.query_offers, at: assigns.query_at, labels: query_labels(assigns.users, assigns.lists)})
  end

  defp title({:list, id}, lists, _saved) do
    case Enum.find(lists, &(&1.id == id)) do
      %{is_inbox: true} -> "Inbox"
      %{title: t} -> t
      nil -> "Not found"
    end
  end

  defp title({:smart, kind}, _, _), do: Web.smart_title(kind)
  defp title({:search, _}, _, _), do: "Search"
  defp title({:saved, id}, _, saved), do: Enum.find_value(saved, "Not found", &(&1.id == id && &1.title))
  defp title({:trash, _}, _, _), do: Wx.TrashWords.title()

  # Live updates: coalesce bursts (a move touches many rows) into one reload.
  @impl true
  # Each change in my tree bumps my root: one at or below the root revision the page
  # last loaded with is already on it (my own write, which reloaded at once).
  # Anything else, or a change outside the tree (no revisions), reloads.
  def handle_info({:wx_change, payload}, socket) do
    seen = socket.assigns[:root_revision]
    shown? = is_integer(seen) and Enum.any?(payload[:revisions] || [], &(&1.type == "root" and &1.revision <= seen))
    # Settings reads what changed at once: it may be what's being waited for there (a device signing in).
    socket = reload_settings(socket)
    {:noreply, if(shown?, do: socket, else: queue_refresh(socket))}
  end
  def handle_info({:link_preview, url}, socket) do
    if socket.assigns[:task_id], do: describe_links(socket.assigns.current_user, socket.assigns.task_id, url)
    # A long list's link rows each bring one: coalesced into one reload, like live changes.
    {:noreply, queue_refresh(socket)}
  end
  def handle_info({:wx_reminder, payload}, socket), do: {:noreply, assign(socket, reminders: socket.assigns.reminders ++ [payload])}
  # Undo's time is up (a newer one has a timer of its own).
  def handle_info({:undo_over, timer}, socket), do: {:noreply, if(timer == socket.assigns.undo_timer, do: offer_undo(socket, []), else: socket)}
  def handle_info(:refresh, socket), do: {:noreply, socket |> assign(refresh_queued: false) |> load() |> close_gone()}

  # From a list beside this one (WxWeb.PaneLive).
  def handle_info({:pane, view, message}, socket) do
    case Enum.find_index(socket.assigns.beside, &(&1 == view)) do
      nil -> {:noreply, socket}
      i -> {:noreply, from_pane(message, view, i + 1, socket)}
    end
  end

  # Settings ▸ People (Wx.People.topic) and ▸ Account (a sign-in link's time is up).
  def handle_info(:people_changed, socket), do: {:noreply, reload_settings(socket)}

  def handle_info({:device_expired, link}, socket) do
    if match?(%{pane: WxWeb.SettingsPane}, socket.assigns.settings), do: send_update(WxWeb.SettingsPane, id: "settings-open", device_expired: link)
    # The sidebar's: a new one with the button.
    {:noreply, if(match?(%{device: %{link: ^link}}, socket.assigns), do: assign(socket, device: nil), else: socket)}
  end

  # Someone opened or left the list, or opened another item.
  # Only who's here changes: the header's people and the rows' pills.
  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff"}, socket) do
    socket = socket |> assign(present: present(socket.assigns.presence_topic, socket.assigns.current_user)) |> track_here()
    {:noreply, assign(socket, header_people: header_people(socket.assigns, socket.assigns.current_user))}
  end

  # Someone has finished leaving a to-do: their avatar (or the capsule) goes.
  def handle_info(:prune_here, socket) do
    now = here_now()
    socket = assign(socket, here: Wx.PresenceTimeline.prune(socket.assigns.here, now), here_now: now)
    {:noreply, schedule_here_prune(socket)}
  end
  # A list's chat looks different now (load_chat/1).
  def handle_info(:chat_due, socket), do: {:noreply, load_chat(socket)}
  def handle_info(_, socket), do: {:noreply, socket}

  defp from_pane({:here, pid}, view, i, socket) do
    socket = assign(socket, panes: Map.put(socket.assigns.panes, view, %{pid: pid, state: %{}}))
    send(pid, shows(socket.assigns, i))
    socket
  end

  defp from_pane({:state, state}, view, _i, socket) do
    case socket.assigns.panes do
      %{^view => pane} = panes -> assign(socket, panes: %{panes | view => %{pane | state: state}})
      _ -> socket
    end
  end

  defp from_pane(:close, view, _i, socket), do: show_lists(socket, Wx.OpenLists.close(views(socket.assigns), view))

  # Completed or deleted there: Undo is one message, for all the lists.
  defp from_pane({:undo, moved: moved}, _view, _i, socket), do: offer_undo(socket, moved: moved)

  defp from_pane({:undo, what}, _view, _i, socket),
    do: socket |> offer_undo(for({key, ids} <- what, do: {key, Enum.uniq(socket.assigns[key] ++ ids)})) |> load()

  defp from_pane({:flash, flash}, _view, _i, socket), do: Enum.reduce(flash, socket, fn {kind, words}, socket -> put_flash(socket, kind, words) end)

  # It goes somewhere: a to-do of its own opens beside it, a list that's open is gone to,
  # another takes its place, and the lists (/app: its list is gone) close it.
  defp from_pane({:goes, to}, view, i, socket) do
    uri = URI.parse(to)
    query = URI.decode_query(uri.query || "")
    views = views(socket.assigns)

    target =
      case uri.path do
        "/app/lists/" <> id -> {:list, id}
        "/app/smart/" <> kind -> {:smart, kind}
        _ -> nil
      end

    cond do
      target -> case Enum.find_index(views, &(&1 == target)) do
        nil ->
          views = List.replace_at(views, i, target)
          push_patch(socket, to: address(views, query["task"], i, if(query["chat"], do: i, else: chat_in(socket.assigns, views))))

        n ->
          # (It says what's open of that list. What's open of another stays.)
          %{task_id: task, at: at, chat_at: chat} = socket.assigns
          {task, at} = if query["task"] || at in [n, i], do: {query["task"], n}, else: {task, at}
          chat = if query["chat"], do: n, else: if(chat not in [n, i], do: chat)
          push_patch(socket, to: address(views, task, at, chat))
      end
      to == "/app" -> show_lists(socket, Wx.OpenLists.close(views, view))
      true -> push_patch(socket, to: to)
    end
  end

  defp queue_refresh(%{assigns: %{refresh_queued: true}} = socket), do: socket

  defp queue_refresh(socket) do
    Process.send_after(self(), :refresh, 80)
    assign(socket, refresh_queued: true)
  end

  # A list's open to-dos in their shared order (position compared bytewise, then id).
  defp open_in_order(list_id) do
    import Ecto.Query

    from(t in Wx.Task,
      where: t.list_id == ^list_id and not t.completed and is_nil(t.deleted_at),
      order_by: [fragment("? COLLATE \"C\"", t.position), t.id],
      select: %{id: t.id, position: t.position, starred: t.starred}
    )
    |> Wx.Repo.all()
  end

  # The add field's chips forgotten (added, or emptied).
  defp clear_add(socket), do: assign(socket, add_suggestion: nil, add_accepted: nil, add_declined: nil, add_dates: [], add_typed: false, add_starred: false, add_assignee: nil)

  # Who Assign offers for a new to-do in this list: you, then the list's people, as `{id, name}`.
  defp add_people(user, users, {:list, list_id}) do
    on = for m <- members(user, list_id), m.status == "accepted", m.user_id != user.id, do: m.user_id
    [{user.id, "Me"}] ++ Enum.map(on, &{&1, member_of(users, &1).plain})
  end

  defp add_people(_user, _users, _view), do: []

  # How the add field reads dates (WxCore's AddChoices.submit): the date tapped, else the one in
  # the words unless it was turned off (its words leave the title then). ⌘K's quick add reads
  # them from the words. Returns the text to add and how to read it.
  defp submitting(%{assigns: %{cmd_reading: true}}, text), do: {text, :read}
  defp submitting(%{assigns: %{add_accepted: {_, quick}}}, text), do: {text, {:tapped, quick}}

  defp submitting(socket, text) do
    case found_date(socket, text) do
      {_label, quick} -> {quick.title, {:tapped, quick}}
      nil -> {text, {:tapped, nil}}
    end
  end

  # The date in a to-do's words that adding takes (smart dates on, not turned off), or nil.
  defp found_date(socket, text) do
    now = DateTime.utc_now()
    todo = Wx.MixedAdd.parse(text, now, socket.assigns.tz_offset, {:tapped, nil}).kind == "todo"

    with true <- todo and Web.setting(socket.assigns.current_user, "smart_dates", "true") != "false",
         languages = Web.languages(socket.assigns.current_user),
         {label, _} = found when label != socket.assigns.add_declined <- Wx.QuickAdd.suggestion(String.trim(text), now, socket.assigns.tz_offset, languages) do
      found
    else
      _ -> nil
    end
  end

  # A name being picked at the start (it may become a message): no choices for a to-do yet, so the list stays where it is.
  defp naming?(socket, text), do: socket.assigns.chat_writes and socket.assigns.add_mode == :auto and text =~ ~r/^\s*@\S*$/u

  # Whether what's in the add field is a message for the list's chat.
  defp message?(socket, text), do: socket.assigns.chat_writes and Wx.ListChat.message?(text, socket.assigns.add_mode, chat_names(socket.assigns))

  # What was written with to-dos in it: the words with their links (assets/js/linked_text.js), else as it came.
  defp linked(params, text), do: if(blank(String.trim(params["linked"] || "")), do: params["linked"], else: text)

  # Saved, the box is for new messages again; not saved, it keeps your words.
  defp edited(socket, {:ok, _} = done), do: socket |> assign(chat_editing: nil) |> write(done)
  defp edited(socket, failed), do: write(socket, failed)

  # From the add field. You stay in the list: what's beside its people says what happens with it.
  defp send_message(socket, list_id, text) do
    user = socket.assigns.current_user
    sent = Web.api(user, "POST", "messages", %{"id" => Web.new_id(), "list_id" => list_id, "text" => text})
    line = if(match?({:ok, _}, sent), do: %{user_id: user.id, words: Wx.ChatPane.words(user, text), at: System.os_time(:millisecond)})
    socket = if line, do: socket |> clear_add() |> assign(chat_sent: line, add_mode: :auto, add_message: false), else: socket
    write(socket, with({:ok, _} <- sent, do: {:ok, nil}))
  end

  defp add_item(socket, _text, _user, nil), do: {:noreply, socket}

  defp add_item(socket, text, user, list_id) do
    {text, reading} = submitting(socket, text)
    m = Wx.MixedAdd.parse(text, DateTime.utc_now(), socket.assigns.tz_offset, reading, Web.languages(user))
    q = m.quick || %Wx.QuickAdd{}
    chosen = {socket.assigns.add_starred, socket.assigns.add_assignee}
    socket = clear_add(socket)
    id = Web.new_id()
    view = socket.assigns.view
    todo = m.kind == "todo"
    # "@Helper plan the snacks" assigns a to-do to the member (an agent works it).
    {title, mentioned} = if todo, do: Wx.Mention.for_list(user, list_id, m.title), else: {m.title, nil}
    # A tag pill on: the new item gets the tag, so it stays in view (not a link: its title is its page's, later; nor in Completed, where a new to-do doesn't show).
    title = if m.kind == "link", do: title, else: Web.adding_with_filter(title, (view != {:smart, "completed"} && socket.assigns[:filter_on]) || "all")
    # Too long: it ends at the last word that fits, the rest at the top of its page.
    {title, rest} = Wx.Task.split_title(title)

    starred = m.starred or elem(chosen, 0) or view == {:smart, "starred"}

    params =
      %{"id" => id, "list_id" => list_id, "title" => title, "kind" => m.kind, "url" => m.url,
        "starred" => starred,
        "due_date" => q.due_date || smart_due(socket, view),
        "recurrence_type" => q.recurrence_type, "recurrence_interval" => q.recurrence_interval,
        "recurrence_days" => q.recurrence_days,
        "assignee_id" => elem(chosen, 1) || mentioned || if(view == {:smart, "assigned"}, do: user.id),
        # The add field is at the top: new items go there (after the starred ones) unless the setting says bottom.
        "position" => Wx.Tasks.new_position(user, list_id, starred)}
      |> Enum.reject(fn {_, v} -> is_nil(v) end)
      |> Map.new()

    with {:ok, _} <- Web.api(user, "POST", "tasks", params) do
      # A page item's text is its page (every item's detail is its page).
      if m.page, do: Wx.Pages.create(user, id, [%{"id" => Web.new_id(), "kind" => "text", "text" => m.page}])
      Wx.Pages.write_at_start(user, id, rest)
      if q.remind_at, do: Web.api(user, "POST", "reminders", %{"id" => Web.new_id(), "task_id" => id, "remind_at" => q.remind_at})
      write(socket, {:ok, nil})
    else
      error -> write(socket, error)
    end
  end

  defp add_choices(socket, text) do
    user = socket.assigns.current_user
    now = DateTime.utc_now()
    typed = String.trim(text) != ""
    todo = Wx.MixedAdd.parse(text, now, socket.assigns.tz_offset, {:tapped, nil}).kind == "todo"
    socket = if typed, do: socket, else: clear_add(socket)
    accepted = socket.assigns.add_accepted
    smart = todo and Web.setting(user, "smart_dates", "true") != "false"
    # The date in the words: taken (a set chip) unless it was turned off; then the menu offers it.
    in_words = if is_nil(accepted) and smart, do: Wx.QuickAdd.suggestion(String.trim(text), now, socket.assigns.tz_offset, Web.languages(user))
    {suggestion, off} = if in_words && elem(in_words, 0) == socket.assigns.add_declined, do: {nil, in_words}, else: {in_words, nil}

    dates =
      if typed and todo and is_nil(accepted) and is_nil(suggestion),
        do: List.wrap(off) ++ (Wx.QuickAdd.quick_dates(String.trim(text), now, socket.assigns.tz_offset) |> Enum.reject(fn {label, _} -> off && label == elem(off, 0) end)),
        else: []

    {:noreply, assign(socket, add_suggestion: suggestion, add_accepted: accepted, add_dates: dates, add_typed: typed and todo)}
  end

  # ── Events ───────────────────────────────────────────────────────────────

  @impl true
  # What's typed (Wx.MixedAdd): a to-do, a page item or a link ("/todo" keeps it a to-do). In a
  # smart list, whatever its kind, it gets what that list shows (a due date, a star, you).
  def handle_event("add", %{"title" => text} = params, socket) do
    user = socket.assigns.current_user
    list_id = list_for_new(socket)

    case String.trim(text) do
      "" ->
        {:noreply, socket}

      text ->
        # (⌘K's words are always for a to-do.)
        if !socket.assigns[:cmd_reading] and message?(socket, text),
          do: send_message(socket, list_id, linked(params, text)),
          else: add_item(assign(socket, add_mode: :auto), text, user, list_id)
    end
  end

  # Typing in the add field: chips to tap, as Reminders' quick bar (WxCore AddChoices). Only what
  # applies is a chip (a date in the words, smart dates on; the date, star and who once chosen);
  # the … menu has every choice (Today and Tomorrow, Star, Assign in a list). None for a page or
  # link, or with nothing typed (emptied, what was tapped goes).
  def handle_event("add_typing", %{"title" => text}, socket) do
    socket = assign(socket, add_mode: Wx.ListChat.mode(socket.assigns.add_mode, text))
    message = message?(socket, text)
    socket = assign(socket, add_message: message)
    if message or naming?(socket, text), do: {:noreply, clear_add(socket)}, else: add_choices(socket, text)
  end

  # + ▸ Chat: what's typed next is a message. With nobody else on the list, the chat itself: there you can add someone.
  def handle_event("add_mode", %{"mode" => "message"}, %{assigns: %{chat_writes: true}} = socket) do
    if socket.assigns.chat_people == [],
      do: {:noreply, open_chat(socket, 0)},
      else: {:noreply, socket |> clear_add() |> assign(add_mode: :message, add_message: true)}
  end

  # The bubble in place of the +: a to-do after all (also when its text still starts with someone's name).
  def handle_event("add_mode", %{"mode" => "to_do", "text" => text}, socket) do
    auto = assign(socket, add_mode: :auto)
    socket = if socket.assigns.add_mode == :message and not message?(auto, text), do: auto, else: assign(socket, add_mode: :to_do)
    socket |> assign(add_message: false) |> add_choices(text)
  end

  def handle_event("add_mode", _, socket), do: {:noreply, socket}

  # ── The list's chat ──

  # The list's people: its chat opens, or closes.
  def handle_event("toggle_chat", _, socket), do: {:noreply, open_chat(socket, if(socket.assigns.row_chat, do: nil, else: 0))}

  # Whichever open list's it is. `beside`: with a click beside it, which then does what it does there.
  def handle_event("close_chat", params, socket), do: {:noreply, open_chat(socket, nil, replace: params["beside"] == true)}

  def handle_event("message", %{"text" => text} = params, %{assigns: %{chat: %{list_id: list_id}}} = socket) do
    %{current_user: user, chat_editing: editing} = socket.assigns
    text = String.trim(linked(params, text))

    cond do
      text == "" -> {:noreply, socket}
      editing -> edited(socket, Web.update(user, Wx.Message, "messages", editing, %{"text" => text}))
      true -> write(socket, Web.api(user, "POST", "messages", %{"id" => Web.new_id(), "list_id" => list_id, "text" => text}))
    end
  end

  # Editing one of your messages: the box has its words until they're saved, or you stop.
  def handle_event("edit_message", %{"id" => id}, socket), do: {:noreply, assign(socket, chat_editing: still_mine(socket.assigns.chat, id))}
  def handle_event("stop_editing", _, socket), do: {:noreply, assign(socket, chat_editing: nil)}
  def handle_event("delete_message", %{"id" => id}, socket), do: write(socket, Web.delete(socket.assigns.current_user, Wx.Message, "messages", id))

  # Its messages were in front of you, up to this one.
  def handle_event("chat_seen", %{"through" => id}, %{assigns: %{chat: %{list_id: list_id}}} = socket) do
    Web.mark_chat_read(socket.assigns.current_user, list_id, id)
    {:noreply, load_chat(socket)}
  end

  def handle_event("older_messages", _, socket), do: {:noreply, socket |> assign(chat_shown: socket.assigns.chat_shown + Wx.ChatPane.page()) |> load_chat()}

  # Its + and its people: the list's sharing, or the shared folder's it's in.
  def handle_event("share_chat", _, %{assigns: %{chat: %{list_id: id}, lists: lists}} = socket) do
    case lists[id] do
      %{shared_folder_id: "" <> folder} -> handle_event("open_folder_sharing", %{"id" => folder}, socket)
      _ -> in_list(socket, chat_list(socket.assigns), {:command, "share"}) || handle_event("open_sharing", %{}, socket)
    end
  end

  # (The chat closed meanwhile.)
  def handle_event(event, _, socket) when event in ~w(message chat_seen share_chat), do: {:noreply, socket}

  # The to-dos "@…" could be, in a message (`chat`) or a comment: this list's, open ones first, not the one it's written on.
  def handle_event("task_offers", %{"query" => query} = params, socket) do
    %{current_user: user, detail: detail, chat: chat} = socket.assigns
    chat = params["chat"] && chat
    list_id = (chat && chat.list_id) || (detail && detail.task.list_id) || current_list_id(socket)
    people = if(list_id, do: Wx.Mention.members(list_id), else: [])

    tasks =
      if Enum.any?(people, &(&1.id == user.id)),
        do: Enum.sort_by(for(t <- Web.tasks(user, {:list, list_id}, local_date(socket)), chat || t.id != socket.assigns.task_id, do: t), & &1.completed),
        else: []

    offers = Wx.LinkedText.offers(query, Enum.map(tasks, & &1.title), for(p <- people, p.id != user.id, do: p.name || ""))
    {:reply, %{tasks: for(i <- offers, t = Enum.at(tasks, i), do: %{id: t.id, title: t.title})}, socket}
  end

  # The titles of to-dos whose links were pasted there.
  def handle_event("link_titles", %{"ids" => ids}, socket) when is_list(ids) do
    ids = ids |> Enum.filter(&Wx.UUIDv7.valid?/1) |> Enum.take(50)
    {:reply, %{titles: Web.link_titles(socket.assigns.current_user, ids)}, socket}
  end

  # The date in the words, tapped: turned off (adding won't take it; its words stay). The …
  # menu offers it again, with Today and Tomorrow.
  def handle_event("decline_suggestion", _params, socket) do
    case socket.assigns.add_suggestion do
      nil ->
        {:noreply, socket}

      {label, quick} = suggestion ->
        dates = [suggestion | Enum.reject(Wx.QuickAdd.quick_dates(quick.title, DateTime.utc_now(), socket.assigns.tz_offset), &(elem(&1, 0) == label))]
        {:noreply, assign(socket, add_suggestion: nil, add_declined: label, add_dates: dates)}
    end
  end

  # From the menu: Today or Tomorrow (the words as they are), or the date in the words taken
  # back after turning it off (its words leave the field; the browser's ResetOnSubmit puts the
  # rest back). Set as a pill until it's added or dropped.
  def handle_event("accept_date", %{"day" => day}, socket) do
    case Enum.at(socket.assigns.add_dates, String.to_integer(day)) do
      nil ->
        {:noreply, socket}

      {label, quick} = date when label == socket.assigns.add_declined ->
        {:noreply, socket |> assign(add_dates: [], add_accepted: date, add_declined: nil) |> push_event("add_text", %{text: quick.title, form: socket.assigns.dom <> "add-form"})}

      date ->
        {:noreply, assign(socket, add_dates: [], add_accepted: date)}
    end
  end

  # The set date's ×: offered again (Today and Tomorrow, or the date typed, which left the field).
  def handle_event("drop_suggestion", _params, socket) do
    dates =
      case socket.assigns.add_accepted do
        {_, %{title: title}} -> Wx.QuickAdd.quick_dates(title, DateTime.utc_now(), socket.assigns.tz_offset)
        _ -> []
      end

    {:noreply, assign(socket, add_accepted: nil, add_dates: dates)}
  end

  def handle_event("toggle_add_star", _params, socket), do: {:noreply, assign(socket, add_starred: not socket.assigns.add_starred)}

  # Assign's menu: who the new to-do is for ("" is no one).
  def handle_event("add_assign", %{"assignee" => who}, socket), do: {:noreply, assign(socket, add_assignee: if(who == "", do: nil, else: who))}

  def handle_event("toggle_complete", %{"id" => id}, socket) do
    case Wx.Repo.get(Wx.Task, id) do
      nil ->
        {:noreply, load(socket)}

      # Only to-dos complete (x, the command bar and a stray click on a page, link or file do nothing).
      %{kind: kind} when kind != "todo" ->
        {:noreply, socket}

      task ->
        result = Web.update(socket.assigns.current_user, Wx.Task, "tasks", id, %{"completed" => not task.completed})
        # Completed: a message with Undo (it reopens it). Reopened: that message goes.
        # Several soon after each other: one Undo for all of them.
        undo = if task.completed, do: socket.assigns.undo_completed -- [id], else: Enum.uniq(socket.assigns.undo_completed ++ [id])
        socket = if match?({:ok, _}, result), do: offer_undo(socket, undo_completed: undo), else: socket
        action_write(socket, result, id, !task.completed && "complete")
    end
  end

  # Clicks on rows (from the Rows hook, with modifier keys): ⌘ toggles one in
  # the selection, ⇧ selects a range, a plain click opens the to-do.
  def handle_event("row_click", %{"id" => id} = params, socket) do
    ids = drawn_ids(socket.assigns) ++ Enum.map(if(socket.assigns.show_completed and socket.assigns.view != {:smart, "completed"}, do: socket.assigns.done, else: []), & &1.id)
    selected = socket.assigns.selected

    cond do
      params["meta"] ->
        selected = if MapSet.member?(selected, id), do: MapSet.delete(selected, id), else: MapSet.put(selected, id)
        selected = if socket.assigns.row_task, do: MapSet.put(selected, socket.assigns.row_task), else: selected
        # Only rows that are shown can be selected (the same rule load/1 applies).
        {:noreply, assign(socket, selected: MapSet.intersection(selected, MapSet.new(ids)), last_clicked: id)}

      params["shift"] && socket.assigns.last_clicked ->
        [a, b] = Enum.sort([Enum.find_index(ids, &(&1 == id)) || 0, Enum.find_index(ids, &(&1 == socket.assigns.last_clicked)) || 0])
        {:noreply, assign(socket, selected: MapSet.new(Enum.slice(ids, a..b)), last_clicked: id)}

      # A click on the open to-do closes its detail (as on the Mac).
      true ->
        open = if socket.assigns.row_task == id, do: nil, else: id
        {:noreply, socket |> assign(selected: MapSet.new(), last_clicked: id) |> push_patch(to: app_path(socket, task: open))}
    end
  end

  def handle_event("clear_selection", _, socket), do: {:noreply, assign(socket, selected: MapSet.new())}

  def handle_event("bulk", %{"action" => action}, socket) do
    user = socket.assigns.current_user
    ids = MapSet.to_list(socket.assigns.selected)
    tasks = Enum.map(ids, &Wx.Repo.get(Wx.Task, &1)) |> Enum.reject(&is_nil/1)

    case action do
      "complete" ->
        # Only to-dos complete: pages, links and files in the selection stay as they are.
        tasks = Enum.filter(tasks, &(&1.kind == "todo"))
        done = Enum.any?(tasks, &(not &1.completed))
        changed = for t <- tasks, t.completed != done, match?({:ok, _}, Web.update(user, Wx.Task, "tasks", t.id, %{"completed" => done})), do: t.id
        undo = if done, do: Enum.uniq(socket.assigns.undo_completed ++ changed), else: socket.assigns.undo_completed -- changed
        {:noreply, socket |> assign(selected: MapSet.new()) |> offer_undo(undo_completed: undo) |> load()}

      "star" ->
        starred = Enum.any?(tasks, &(not &1.starred))
        Enum.each(tasks, &Web.update(user, Wx.Task, "tasks", &1.id, %{"starred" => starred}))
        {:noreply, socket |> load()}

      "today" ->
        Enum.each(tasks, &Web.update(user, Wx.Task, "tasks", &1.id, %{"due_date" => local_today(socket)}))
        {:noreply, socket |> load()}

      "delete" ->
        delete_tasks(socket, ids)
    end
  end

  def handle_event("bulk_move", %{"list_id" => list_id}, socket) do
    user = socket.assigns.current_user
    for id <- MapSet.to_list(socket.assigns.selected), do: Web.update(user, Wx.Task, "tasks", id, %{"list_id" => list_id})
    {:noreply, socket |> assign(selected: MapSet.new()) |> load()}
  end

  # Drag and drop (the Rows and DropTarget hooks). Sorted by my own order, a drag
  # moves it there (only I see it); in the shared order, for everyone. A–Z and
  # newest first have no order to drag in.
  # In Today or Tomorrow (ordered by position across lists) a drag sets the position between its
  # new neighbours there, which moves it in its own list too.
  def handle_event("reorder", %{"id" => id} = params, socket) when socket.assigns.view in [{:smart, "today"}, {:smart, "tomorrow"}] do
    user = socket.assigns.current_user

    ordered =
      for t <- Web.tasks(user, socket.assigns.view, local_date(socket)), not t.completed, t.id != id, do: {t.id, t.position}

    write(socket, Web.reorder(user, id, ordered, params["before"]))
  end

  def handle_event("reorder", %{"id" => id} = params, socket) do
    user = socket.assigns.current_user

    case Wx.Repo.get(Wx.Task, id) do
      nil -> {:noreply, socket}
      task ->
        case Web.list_sort(user, task.list_id) do
          "manual" -> write(socket, Web.reorder_privately(user, task.list_id, id, params["before"]))
          "shared" -> write(socket, Web.reorder(user, id, Web.shared_order(task.list_id, id), params["before"]))
          _ -> {:noreply, load(socket)}
        end
    end
  end

  # Grouped, a to-do dragged within its own section lands next to its neighbours there
  # (Wx.GroupReorder): `before` is the one it lands above there (none: the section's end).
  def handle_event("reorder_in_group", %{"id" => id, "section" => section} = params, socket) do
    %{view: view, current_user: user} = socket.assigns
    ids = for {_, tasks, ^section} <- socket.assigns.groups || [], t <- tasks, not t.completed, do: t.id
    above = (params["before"] && Enum.find_index(ids, &(&1 == params["before"]))) || length(ids)

    with true <- id in ids and reorders_in_group?(view, socket.assigns.sort, socket.assigns.group_by),
         placement when placement != nil <- Wx.GroupReorder.placement(ids, [id], above),
         %Wx.Task{} = task <- Wx.Repo.get(Wx.Task, id) do
      write(socket, place_in_group(user, view, task, placement, local_date(socket)))
    else
      _ -> {:noreply, socket}
    end
  end

  # How I sort the open list (the ⋯ menu's Sort).
  def handle_event("set_sort", %{"sort" => sort}, socket) when sort in ~w(shared alpha recent due manual) do
    case current_list_id(socket) do
      nil -> {:noreply, socket}
      list_id -> write(socket, Web.set_sort(socket.assigns.current_user, list_id, sort))
    end
  end

  # Dragged here from another list that's open (the Rows hook): to the place it's dropped at, or into the section.
  def handle_event("take", %{"ids" => [_ | _] = ids} = params, socket) do
    %{current_user: user, view: view, group_by: by} = socket.assigns
    today = local_date(socket)
    section = params["section"]
    extra = if section, do: for(id <- ids, change = group_change(user, id, by, nil, section, today), into: %{}, do: {id, change}), else: %{}

    if takes?(socket.assigns) do
      result = Web.take(user, ids, view, params["before"], today, extra)
      socket = if match?({{:ok, _}, {:list, _}}, {result, view}), do: put_flash(socket, :info, moved_words(ids)), else: socket
      write(socket, result)
    else
      {:noreply, socket}
    end
  end

  def handle_event("drop_on_list", %{"list_id" => list_id} = params, socket) do
    ids = dragged(socket, params)
    socket |> assign(selected: MapSet.new()) |> move_to(ids, list_id)
  end

  # Dragged to another section of a grouped list: each to-do changes so it belongs there (Wx.Grouping.change).
  def handle_event("drop_in_group", %{"items" => items, "to" => to}, socket) when is_list(items) do
    %{current_user: user, group_by: by, view: view} = socket.assigns
    results = for %{"id" => id, "from" => from} <- items, Wx.GroupReorder.between?(smart_kind(view)), change = group_change(user, id, by, from, to, local_today(socket)), do: Web.update(user, Wx.Task, "tasks", id, change)
    write(assign(socket, selected: MapSet.new()), Enum.find(results, {:ok, nil}, &match?({:error, _}, &1)))
  end

  def handle_event("undo", _, socket) do
    for id <- socket.assigns.undo_ids, do: Wx.Api.Router.request("POST", "tasks/#{id}/restore", %{}, socket.assigns.current_user)
    {:noreply, socket |> offer_undo([]) |> load()}
  end

  # The reminder shown: Open goes to its to-do, × only closes it. The next one waiting shows then.
  def handle_event("open_reminder", _, %{assigns: %{reminders: [r | rest]}} = socket),
    do: {:noreply, socket |> assign(reminders: rest) |> push_patch(to: "/app/lists/#{r.list_id}?task=#{r.task_id}")}

  def handle_event("open_reminder", _, socket), do: {:noreply, socket}
  def handle_event("close_reminder", _, socket), do: {:noreply, assign(socket, reminders: Enum.drop(socket.assigns.reminders, 1))}

  # Undo after completing: the to-dos it completed open again.
  def handle_event("undo_complete", _, socket) do
    user = socket.assigns.current_user
    results = for id <- socket.assigns.undo_completed, do: Web.update(user, Wx.Task, "tasks", id, %{"completed" => false})
    write(offer_undo(socket, []), Enum.find(results, {:ok, nil}, &match?({:error, _}, &1)))
  end

  # The answer to "Delete …?" (asked by ⌘⌫): the to-dos it named go (with Undo), or nothing does.
  def handle_event("confirm_delete", _, socket) do
    case socket.assigns.confirm_delete do
      nil -> {:noreply, socket}
      ids -> delete_tasks(assign(socket, confirm_delete: nil), ids)
    end
  end

  def handle_event("cancel_delete", _, socket), do: {:noreply, assign(socket, confirm_delete: nil)}

  # Several lists open: a key is for the one the open to-do is in, else the one used last.

  # ── The Trash (WxWeb.TrashPage) ──
  def handle_event("trash_open", %{"id" => id}, socket),
    do: {:noreply, socket |> assign(trash_menu: nil) |> push_patch(to: app_path(socket, task: if(socket.assigns.task_id != id, do: id)))}

  # A row's menu (right-click on it, from the TrashRows hook).
  def handle_event("trash_menu", %{"id" => id, "x" => x, "y" => y}, socket) when is_number(x) and is_number(y),
    do: {:noreply, assign(socket, trash_menu: %{id: id, x: round(x), y: round(y)})}

  # A deleted list or folder shows what's in it, or hides it.
  def handle_event("trash_fold", %{"id" => id}, socket) do
    unfolded = socket.assigns.unfolded_in_trash
    {:noreply, assign(socket, trash_menu: nil, unfolded_in_trash: if(id in unfolded, do: MapSet.delete(unfolded, id), else: MapSet.put(unfolded, id)))}
  end

  def handle_event("trash_menu_close", _, socket), do: {:noreply, assign(socket, trash_menu: nil)}

  def handle_event("trash_put_back", %{"id" => id, "kind" => kind}, socket),
    do: write(assign(socket, trash_menu: nil), Web.api(socket.assigns.current_user, "POST", Wx.TrashContent.put_back_path(kind, id)))

  def handle_event("trash_ask", %{"id" => id}, socket), do: {:noreply, assign(socket, trash_ask: id, trash_menu: nil)}
  def handle_event("trash_cancel", _, socket), do: {:noreply, assign(socket, trash_ask: nil)}

  def handle_event("trash_confirm", _, socket) do
    %{current_user: user, trash: trash, trash_ask: ask} = socket.assigns
    socket = assign(socket, trash_ask: nil)

    case trash && ask && (ask == "" || Enum.find(trash.rows, &(&1.id == ask))) do
      nil -> {:noreply, socket}
      true -> write(socket, Web.api(user, "DELETE", "trash"))
      %{kind: kind, id: id} -> write(socket, Web.api(user, "DELETE", "trash/#{kind}s/#{id}"))
    end
  end

  def handle_event("key", %{"key" => key}, %{assigns: %{beside: [_ | _]}} = socket) do
    %{task_id: task, panes: panes, beside: beside} = socket.assigns
    views = views(socket.assigns)
    active = active(socket.assigns)
    pane = panes[active]
    selected = for {_, %{state: %{selected: ids}}} <- panes, id <- ids, do: id
    open? = Enum.any?([:confirm_delete, :cmd_open, :help_open, :activity_open, :device_open, :task_id, :chat_at], &socket.assigns[&1])

    cond do
      key in ["command_bar", "/", "?"] -> key(key, socket)
      # Esc closes what's open, then the last list.
      key == "Escape" and not open? and selected == [] and MapSet.size(socket.assigns.selected) == 0 ->
        {:noreply, show_lists(socket, Wx.OpenLists.close_last(views))}

      key == "Escape" ->
        unless socket.assigns.confirm_delete, do: for({_, %{pid: pid}} <- panes, do: send(pid, :clear_selection))
        key(key, socket)

      active in beside and is_nil(pane) -> {:noreply, socket}
      is_nil(pane) -> key(key, socket)
      # The question is this page's.
      key == "delete" and task != nil ->
        ids = MapSet.to_list(pane.state[:selected] || MapSet.new())
        {:noreply, socket |> assign(confirm_delete: if(length(ids) > 1, do: ids, else: [task])) |> load()}

      true ->
        send(pane.pid, {:key, key})
        {:noreply, socket}
    end
  end

  # Keyboard shortcuts (the Keys hook sends keys typed outside text fields).
  def handle_event("key", %{"key" => key}, socket), do: key(key, socket)

  # One of several lists was clicked in or typed in (the Pages hook).
  def handle_event("use_list", %{"place" => place}, socket), do: {:noreply, assign(socket, active: to_view(place))}

  # A Shift-click on a list in the sidebar (the Sidebar hook), or its menu: opens it beside the others, or closes it.
  def handle_event("toggle_beside", %{"place" => place}, socket) do
    socket = assign(socket, nav_menu: nil)

    case to_view(place) do
      nil -> {:noreply, socket}
      view -> {:noreply, socket |> assign(active: view) |> show_lists(Wx.OpenLists.toggle(views(socket.assigns), view))}
    end
  end

  # An Option-click on a folder in the sidebar, or its menu: its lists open side by side, the first the one in use.
  def handle_event("open_folder", %{"id" => id}, socket) do
    views = Enum.find_value(socket.assigns.sidebar.items, [], fn {kind, %{id: ^id}, lists} when kind != :list -> for({l, _} <- lists, do: {:list, l.id}); _ -> nil end)

    case Wx.OpenLists.all(views(socket.assigns), views) do
      [first | _] = open when views != [] -> {:noreply, socket |> assign(active: first) |> show_lists(open)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("open_only", %{"place" => place}, socket) do
    socket = assign(socket, nav_menu: nil)

    case to_view(place) do
      nil -> {:noreply, socket}
      view -> {:noreply, show_lists(socket, Wx.OpenLists.only(views(socket.assigns), view))}
    end
  end

  # Close in a list's ⋯ menu, with several open.
  def handle_event("close_list", _, socket), do: {:noreply, show_lists(socket, Wx.OpenLists.close(views(socket.assigns), socket.assigns.view))}

  # A right-click on a list in the sidebar (the Sidebar hook).
  def handle_event("nav_menu", %{"place" => place, "x" => x, "y" => y}, socket) when is_number(x) and is_number(y) do
    view = with("saved:" <> id <- place, do: {:saved, id}, else: (_ -> to_view(place)))
    {:noreply, assign(socket, nav_menu: view && %{view: view, x: round(x), y: round(y)})}
  end

  def handle_event("close_nav_menu", _, socket), do: {:noreply, assign(socket, nav_menu: nil)}

  def handle_event("toggle_help", _, socket), do: {:noreply, assign(socket, help_open: not socket.assigns.help_open)}
  def handle_event("close_help", _, socket), do: {:noreply, assign(socket, help_open: false)}

  # The Idle hook: this tab went to the background or nobody has touched it for a while (or came back).
  def handle_event("idle", %{"idle" => idle}, socket) when is_boolean(idle) do
    if idle == socket.assigns.idle, do: {:noreply, socket}, else: {:noreply, socket |> assign(idle: idle) |> track_presence()}
  end

  # "Sign in on your phone or computer" (Wx.OIDC.device_card?/1): the link and code, made when asked.
  def handle_event("open_device", _, socket) do
    case WxWeb.DeviceLink.make(socket.assigns.current_user) do
      {:ok, device} -> {:noreply, assign(socket, device_open: true, device: device, device_problem: nil)}
      {:error, message} -> {:noreply, assign(socket, device_open: true, device: nil, device_problem: message)}
    end
  end

  def handle_event("close_device", _, socket), do: {:noreply, socket |> assign(device_open: false, device: nil) |> load()}

  def handle_event("close_device_card", _, socket) do
    Wx.OIDC.close_device_card(socket.assigns.current_user)
    {:noreply, load(socket)}
  end

  # Activity: what others did, grouped into events (Wx.ActivityFeed).
  def handle_event("open_activity", _, socket), do: {:noreply, socket |> assign(activity_open: true) |> load()}

  def handle_event("close_activity", _, socket) do
    Web.set_setting(socket.assigns.current_user, "activity_read_at", DateTime.utc_now() |> DateTime.to_iso8601())
    {:noreply, socket |> assign(activity_open: false, activity_expanded: MapSet.new()) |> load()}
  end

  # "Show N more" and "Show less" on an event, while the activity is open.
  def handle_event("toggle_activity_more", %{"id" => id}, socket) do
    expanded = socket.assigns.activity_expanded
    {:noreply, assign(socket, activity_expanded: if(MapSet.member?(expanded, id), do: MapSet.delete(expanded, id), else: MapSet.put(expanded, id)))}
  end

  # Mark All as Read (at the end of the activity): everything so far is read, and it stays open.
  def handle_event("mark_activity_read", _, socket) do
    Web.set_setting(socket.assigns.current_user, "activity_read_at", DateTime.utc_now() |> DateTime.to_iso8601())
    {:noreply, load(socket)}
  end

  # An event's sentence opens its list.
  # (A history draws the same events: they open what they're about too, and close it.)
  def handle_event("open_list_from_activity", %{"list" => list_id}, socket) do
    {:noreply, socket |> assign(activity_open: false, history: nil) |> push_patch(to: "/app/lists/#{list_id}")}
  end

  def handle_event("open_chat_from_activity", %{"list" => list_id}, socket) do
    {:noreply, socket |> assign(activity_open: false, history: nil) |> push_patch(to: "/app/lists/#{list_id}?chat=1")}
  end

  def handle_event("open_from_activity", %{"task" => task_id, "list" => list_id}, socket) do
    {:noreply, socket |> assign(activity_open: false, history: nil) |> push_patch(to: "/app/lists/#{list_id}?task=#{task_id}")}
  end

  # Folders.
  def handle_event("new_folder", %{"title" => title} = params, socket) do
    user = socket.assigns.current_user
    title = String.trim(title)

    result =
      if params["shared"] == "true",
        do: Web.api(user, "POST", "shared_folders", %{"id" => Web.new_id(), "title" => title, "membership_id" => Web.new_id()}),
        else: Web.api(user, "POST", "private_folders", %{"id" => Web.new_id(), "title" => title})

    write(socket, result)
  end

  def handle_event("rename_folder", %{"folder_id" => id, "kind" => kind, "title" => title}, socket) do
    {schema, path} = folder_route(kind)
    write(socket, Web.update(socket.assigns.current_user, schema, path, id, %{"title" => String.trim(title)}))
  end

  def handle_event("delete_folder", %{"id" => id, "kind" => kind}, socket) do
    {schema, path} = folder_route(kind)
    write(socket, Web.delete(socket.assigns.current_user, schema, path, id))
  end

  def handle_event("place_list", %{"folder" => folder}, socket) do
    user = socket.assigns.current_user
    list_id = current_list_id(socket)

    case Wx.Repo.get_by(Wx.ListMembership, list_id: list_id, user_id: user.id) do
      nil -> {:noreply, socket}
      m -> write(socket, Web.update(user, Wx.ListMembership, "list_memberships", m.id, %{"private_folder_id" => blank(folder)}))
    end
  end

  # ── Sharing folders, leaving, moving lists between shared folders (as the Mac's sidebar menu) ──

  # A private folder becomes a shared one (lists someone else owns stay out); then its members open.
  def handle_event("share_folder", %{"id" => id}, socket) do
    shared_id = Web.new_id()

    case Web.api(socket.assigns.current_user, "POST", "private_folders/#{id}/share", %{"shared_folder_id" => shared_id, "membership_id" => Web.new_id()}) do
      {:ok, reply} ->
        socket = socket |> assign(folder_sharing: shared_id) |> write({:ok, reply}) |> elem(1)

        case length(reply[:skipped] || []) do
          0 -> {:noreply, socket}
          n -> {:noreply, put_flash(socket, :info, if(n == 1, do: "1 list stayed out: it's someone else's.", else: "#{n} lists stayed out: they're someone else's."))}
        end

      error ->
        write(socket, error)
    end
  end

  def handle_event("open_folder_sharing", %{"id" => id}, socket), do: {:noreply, socket |> assign(folder_sharing: id) |> load()}
  def handle_event("close_folder_sharing", _, socket), do: {:noreply, socket |> assign(folder_sharing: nil) |> load()}

  def handle_event("folder_set_role", %{"membership" => id, "role" => role}, socket),
    do: write(socket, Web.update(socket.assigns.current_user, Wx.FolderMembership, "folder_memberships", id, %{"role" => role}))

  def handle_event("folder_remove_member", %{"id" => id}, socket),
    do: write(socket, Web.delete(socket.assigns.current_user, Wx.FolderMembership, "folder_memberships", id))

  # Someone else's list: you leave it (your membership goes) instead of deleting it for everyone.
  def handle_event("leave_list", _, socket) do
    case socket.assigns.sidebar.mine[current_list_id(socket)] do
      nil -> {:noreply, socket}
      m -> socket |> push_patch(to: after_gone(socket)) |> write(Web.delete(socket.assigns.current_user, Wx.ListMembership, "list_memberships", m.id))
    end
  end

  # Someone else's shared folder: you leave it, and every list in it.
  def handle_event("leave_folder", %{"id" => folder_id}, socket) do
    case socket.assigns.sidebar.my_folders[folder_id] do
      nil ->
        {:noreply, socket}

      m ->
        inside = match?(%{shared_folder_id: ^folder_id}, socket.assigns.lists[current_list_id(socket)])
        socket = if inside, do: push_patch(socket, to: after_gone(socket)), else: socket
        write(socket, Web.delete(socket.assigns.current_user, Wx.FolderMembership, "folder_memberships", m.id))
    end
  end

  # Moving a list into or out of a shared folder changes who can see it: confirm first, naming who gains and loses access.
  def handle_event("propose_move", %{"folder" => "keep"}, socket), do: {:noreply, socket}

  def handle_event("propose_move", %{"folder" => folder}, socket),
    do: {:noreply, socket |> assign(moving: %{list_id: current_list_id(socket), folder_id: blank(folder)}) |> load()}

  def handle_event("cancel_move", _, socket), do: {:noreply, socket |> assign(moving: nil) |> load()}

  def handle_event("move_list", _, socket) do
    case socket.assigns.moving do
      nil ->
        {:noreply, socket}

      %{list_id: list_id, folder_id: folder_id} ->
        params = %{"membership_id" => Web.new_id(), "shared_folder_id" => folder_id}
        socket |> assign(moving: nil) |> write(Web.api(socket.assigns.current_user, "POST", "lists/#{list_id}/move", params))
    end
  end

  # Dragging in the sidebar (the Sidebar hook): a list or folder before or after another row, or a list into a private folder.
  def handle_event("sidebar_move", %{"kind" => kind, "id" => id, "target_kind" => target_kind, "target" => target, "edge" => edge}, socket)
      when edge in ["before", "after"],
      do: write(socket, Web.move_in_sidebar(socket.assigns.current_user, {kind, id}, {target_kind, target}, edge))

  def handle_event("sidebar_into_folder", %{"id" => list_id, "folder" => folder_id}, socket) do
    case socket.assigns.sidebar.mine[list_id] do
      %{private_folder_id: ^folder_id} -> {:noreply, socket}
      nil -> {:noreply, socket}
      m -> write(socket, Web.update(socket.assigns.current_user, Wx.ListMembership, "list_memberships", m.id, %{"private_folder_id" => folder_id}))
    end
  end

  # To-dos dropped on a smart list: Starred stars them, Today makes them due today, Tomorrow due tomorrow, Assigned to me assigns you.
  def handle_event("drop_on_smart", %{"kind" => kind} = params, socket) when kind in ["starred", "today", "tomorrow", "assigned"] do
    user = socket.assigns.current_user
    ids = dragged(socket, params)

    changes =
      case kind do
        "starred" -> %{"starred" => true}
        "today" -> %{"due_date" => local_today(socket)}
        "tomorrow" -> %{"due_date" => local_tomorrow(socket)}
        "assigned" -> %{"assignee_id" => user.id}
      end

    results = for id <- ids, do: Web.update(user, Wx.Task, "tasks", id, changes)
    write(assign(socket, selected: MapSet.new()), Enum.find(results, {:ok, nil}, &match?({:error, _}, &1)))
  end

  # Comments: your own can be edited or deleted.
  def handle_event("edit_comment", %{"comment_id" => id, "text" => text}, socket),
    do: write(socket, Web.update(socket.assigns.current_user, Wx.Comment, "comments", id, %{"text" => String.trim(text)}))

  def handle_event("delete_comment", %{"id" => id}, socket), do: write(socket, Web.delete(socket.assigns.current_user, Wx.Comment, "comments", id))

  def handle_event("toggle_star", %{"id" => id}, socket) do
    case Wx.Repo.get(Wx.Task, id) do
      nil -> {:noreply, load(socket)}
      task ->
        starred = not task.starred
        # Starring moves it to the top; unstarring, to just after the starred ones there (Wx.StarPlacement).
        moved = if task.completed, do: nil, else: Wx.StarPlacement.position(id, starred, open_in_order(task.list_id))
        changes = if moved, do: %{"starred" => starred, "position" => moved}, else: %{"starred" => starred}
        result = Web.update(socket.assigns.current_user, Wx.Task, "tasks", id, changes)
        action_write(socket, result, id, starred && "star")
    end
  end

  # ── The command bar (⌘K) ──
  def handle_event("cmd_query", %{"q" => q}, socket), do: {:noreply, socket |> assign(cmd_query: q, cmd_index: 0) |> load()}

  def handle_event("cmd_key", %{"key" => "ArrowDown"}, socket),
    do: {:noreply, assign(socket, cmd_index: min(socket.assigns.cmd_index + 1, max(length(socket.assigns.commands) - 1, 0)))}

  def handle_event("cmd_key", %{"key" => "ArrowUp"}, socket), do: {:noreply, assign(socket, cmd_index: max(socket.assigns.cmd_index - 1, 0))}
  # Esc, or ⌫ in an empty field, goes back out of a drill-in; Esc outside one closes the bar.
  def handle_event("cmd_key", %{"key" => k}, %{assigns: %{cmd_drill: d}} = socket) when d != nil and (k == "Escape" or (k == "Backspace" and socket.assigns.cmd_query == "")),
    do: {:noreply, socket |> assign(cmd_drill: nil, cmd_add: nil, cmd_query: "", cmd_index: 0) |> load()}

  def handle_event("cmd_key", %{"key" => "Escape"}, socket), do: {:noreply, assign(socket, cmd_open: false)}

  # ⌥↩: a list, or an item with its list, opens beside what's open. On the quick add row: pick the list it goes to.
  def handle_event("cmd_key", %{"key" => "Enter", "altKey" => true}, socket) do
    case Enum.at(socket.assigns.commands, socket.assigns.cmd_index) do
      {:add, q} -> {:noreply, socket |> assign(cmd_drill: "add-to", cmd_add: q, cmd_query: "", cmd_index: 0) |> load()}
      {:list, id, _} -> open_beside(socket, {:list, id}, nil)
      {:item, hit} -> open_beside(socket, {:list, hit.list_id}, hit.task_id)
      {:command, {"go:inbox", _, _, _}} -> if(inbox = socket.assigns.sidebar.inbox, do: open_beside(socket, {:list, elem(inbox, 0).id}, nil), else: {:noreply, socket})
      {:command, {"go:" <> kind, _, _, _}} -> if(view = to_view(kind), do: open_beside(socket, view, nil), else: {:noreply, socket})
      _ -> {:noreply, socket}
    end
  end

  def handle_event("cmd_key", _, socket), do: {:noreply, socket}

  def handle_event("cmd_run", params, socket) do
    result_id = params["id"] || ((r = Enum.at(socket.assigns.commands, socket.assigns.cmd_index)) && Wx.CommandBar.result_id(r))
    adding = socket.assigns.cmd_add
    socket = assign(socket, cmd_open: false, cmd_query: "", cmd_index: 0, cmd_drill: nil, cmd_add: nil)

    case result_id do
      # A drill-in opens inside the bar (Move to…, Due…, Theme…).
      "command:drill:" <> drill -> {:noreply, socket |> assign(cmd_open: true, cmd_drill: drill) |> load()}
      # Quick add: what's typed as a to-do, its dates and #tags read from the words; to the list picked with ⌥↩.
      "add:" <> q -> in_active(socket, {:quick_add, q}) || quick_add(socket, q, nil)
      "command:addto:" <> list_id -> quick_add(socket, adding || "", list_id)
      "command:" <> id -> (id in ~w(new-todo new-page add-link add-file share rename-list completed indent) && in_active(socket, {:command, id})) || run_command(id, socket)
      "list:" <> id -> {:noreply, push_patch(socket, to: "/app/lists/#{id}")}
      "item:" <> id ->
        case Enum.find(socket.assigns.commands, &match?({:item, %{task_id: ^id}}, &1)) do
          {:item, hit} -> {:noreply, push_patch(socket, to: "/app/lists/#{hit.list_id}?task=#{id}")}
          _ -> {:noreply, socket}
        end
      "all:" <> q -> {:noreply, push_patch(socket, to: view_path({:search, q}))}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("close_command_bar", _, socket), do: {:noreply, assign(socket, cmd_open: false, cmd_drill: nil)}

  # ── Items: to-dos, pages, links and files ──
  def handle_event("filter", %{"id" => id}, socket), do: {:noreply, socket |> assign(item_filter: id) |> load()}

  def handle_event("agents_scope", %{"scope" => scope}, socket) when scope in ~w(mine everyone),
    do: {:noreply, socket |> assign(agents_scope: scope) |> load()}

  def handle_event("group", %{"by" => by}, socket) do
    view = socket.assigns.view

    if match?({kind, _} when kind in [:list, :smart], view) and by in Wx.Grouping.choices(smart_kind(view)),
      do: write(socket, Web.set_grouping(socket.assigns.current_user, view, by)),
      else: {:noreply, socket}
  end

  def handle_event("turn_into_todo", %{"id" => id}, socket), do: write(socket, Web.update(socket.assigns.current_user, Wx.Task, "tasks", id, %{"kind" => "todo"}))

  # Only an open to-do (a page can't be completed; the server refuses it).
  def handle_event("turn_into_page", %{"id" => id}, socket), do: write(socket, Web.update(socket.assigns.current_user, Wx.Task, "tasks", id, %{"kind" => "page"}))

  def handle_event("link_item", %{"other" => ""}, socket), do: {:noreply, socket}

  def handle_event("link_item", %{"other" => other}, socket) do
    params = %{"id" => Web.new_id(), "task_id" => socket.assigns.task_id, "other_task_id" => other}
    write(socket, Web.api(socket.assigns.current_user, "POST", "item_links", params))
  end

  # A shared list's "Other lists": the link search takes in every list you can open.
  def handle_event("link_other_lists", _, socket), do: {:noreply, socket |> assign(link_others: socket.assigns.task_id) |> load()}

  def handle_event("unlink", %{"id" => id}, socket), do: write(socket, Web.delete(socket.assigns.current_user, Wx.ItemLink, "item_links", id))

  # ── Links on a to-do (web pages, emails) ──

  def handle_event("add_link", %{"url" => url}, socket) do
    url = String.trim(url)
    url = if not Regex.match?(~r/^[a-z][a-z0-9+.-]{1,31}:/i, url) and String.contains?(url, ".") and not String.contains?(url, " "), do: "https://" <> url, else: url
    task_id = socket.assigns.task_id

    if url == "" or is_nil(task_id) do
      {:noreply, socket}
    else
      last = Wx.Repo.one(from l in Wx.Link, where: l.task_id == ^task_id and is_nil(l.deleted_at), select: max(l.position))
      params = %{"id" => Web.new_id(), "task_id" => task_id, "url" => url, "position" => Wx.FractionalIndex.key_between!(last, nil)}
      added = Web.api(socket.assigns.current_user, "POST", "links", params)
      result = write(socket, added)
      # The page's title and description: read by the server for the web (like a link item's
      # preview), only once the link is there (someone who can't add it can't have it fetched).
      if match?({:ok, _}, added) and String.starts_with?(url, ["http://", "https://"]) do
        Wx.LinkPreview.fetch_async(url, self())
        describe_links(socket.assigns.current_user, task_id, url)
      end

      result
    end
  end

  def handle_event("remove_link", %{"id" => id}, socket), do: write(socket, Web.delete(socket.assigns.current_user, Wx.Link, "links", id) |> unplace(socket, id))

  # Rename a link (WxCore renameLink): an empty name goes back to the address.
  # Only a change from the name the field started with is written.
  def handle_event("rename_link", %{"link_id" => id, "title" => title} = params, socket) do
    title = String.trim(title)
    base = params["base"] || ""

    if title == String.trim(base),
      do: {:noreply, load(socket)},
      else: write(socket, Web.update(socket.assigns.current_user, Wx.Link, "links", id, %{"title" => blank(title)}))
  end

  # A link's new address (WxCore editLinkAddress): read as on a page (example.com is https:), what
  # the old page said about itself goes, and the new page's is fetched. The same address: nothing.
  def handle_event("edit_link_address", %{"link_id" => id, "url" => url} = params, socket) do
    url = page_url(url) || String.trim(url)

    if url == String.trim(params["base"] || "") do
      {:noreply, load(socket)}
    else
      fields = %{"url" => url, "title" => nil, "description" => nil, "image_url" => nil, "site_name" => nil, "snapshot_file_id" => nil}
      result = Web.update(socket.assigns.current_user, Wx.Link, "links", id, fields)

      if match?({:ok, _}, result) and String.starts_with?(url, ["http://", "https://"]) do
        Wx.LinkPreview.fetch_async(url, self())
        describe_links(socket.assigns.current_user, socket.assigns.task_id, url)
      end

      write(socket, result)
    end
  end

  # An attached file (WxCore deleteFile).
  def handle_event("remove_file", %{"id" => id}, socket), do: write(socket, Web.delete(socket.assigns.current_user, Wx.Attachment, "files", id) |> unplace(socket, id))

  def handle_event("validate_item_upload", _, socket), do: {:noreply, socket}

  # ── The detail page (every item opens as its page, whatever its kind) ──
  # The page is a list of blocks (docs/architecture.md, ### page). Each text
  # block is a textarea keyed by its block id (assets/js/page.js); subtasks,
  # files, links and dividers are objects between them. Focus notes the
  # page as it was ("begin_page"); a save sends page ops made from that
  # document, merged into the stored page (Wx.Pages.write_from), so an edit
  # made elsewhere meanwhile stays, and the next save starts from it. Opening
  # a to-do never writes anything.
  def handle_event("begin_page", _params, socket), do: {:noreply, assign(socket, page_edit: begin_page(socket))}

  def handle_event("end_page", _params, socket), do: {:noreply, assign(socket, page_edit: nil)}

  # Typing in a text block. The end field (`end`) has an id ready: the first
  # save there places what's drawn above it, then a text block with that id.
  def handle_event("save_page", %{"block" => block, "text" => text} = params, socket) when is_binary(block) and is_binary(text) do
    edit = page_edit(socket)

    ops =
      case page_block(edit, block) do
        %{"kind" => "text", "text" => ^text} -> []
        %{"kind" => "text"} -> [%{"op" => "set_text", "block" => block, "text" => text}]
        nil -> if String.trim(text) != "", do: end_ops(socket, edit, params, block, text) || [], else: []
        _ -> []
      end

    if ops == [], do: {:noreply, socket}, else: page_write(socket, edit, ops)
  end

  # A line of a text block becomes something else: a subtask ("[] title"), a
  # style ("# ", "- "…), a divider ("---"), a link (an address on its own).
  # The block splits around it (fixtures/pages.json, split).
  # Lines of Markdown pasted in a field (Wx.PageBlocks.pasting/2): its blocks at the caret, the
  # words before it staying in the field's block, those after it below them. The reply says what
  # the field holds now and where the caret goes; `plain` when it's pasted as it is.
  def handle_event("page_paste", %{"block" => block, "before" => before, "after" => after_text, "pasted" => pasted} = params, socket)
      when is_binary(block) and byte_size(block) in 1..64 and is_binary(before) and is_binary(after_text) and is_binary(pasted) and
             byte_size(pasted) <= 200_000 do
    edit = page_edit(socket)
    existing = page_block(edit, block)
    is_end = existing == nil and params["end"] in [true, "1"]
    # What's drawn above the end field that no block places yet (before the new rows are made).
    unplaced = if is_end, do: placing(socket, edit), else: []

    with true <- is_end or match?(%{"kind" => "text"}, existing),
         {made, rows} <- Wx.PageBlocks.pasting(pasted),
         :ok <- paste_rows(socket, edit, block, rows) do
      last = List.last(made)
      object = last["kind"] in ["divider", "link", "file"]
      rest_id = Web.new_id()

      {ops, holds, rest} =
        cond do
          is_end ->
            head = if before != "", do: [%{"id" => Web.new_id(), "kind" => "text", "text" => before}], else: []
            tail = if after_text != "" or object, do: [%{"id" => block, "kind" => "text", "text" => after_text}], else: []
            {[%{"op" => "append", "blocks" => unplaced ++ head ++ made ++ tail}], after_text, block}

          before == "" ->
            # The field's block keeps the words after the caret, below what was pasted.
            prev = edit.blocks |> Enum.take_while(&(&1["id"] != block)) |> List.last()
            {inserts(made, prev && prev["id"]) ++ [%{"op" => "set_text", "block" => block, "text" => after_text}], after_text, block}

          true ->
            tail = if after_text != "" or object, do: [%{"op" => "insert", "after" => last["id"], "block" => %{"id" => rest_id, "kind" => "text", "text" => after_text}}], else: []
            {[%{"op" => "set_text", "block" => block, "text" => before} | inserts(made, block)] ++ tail, before, rest_id}
        end

      focus =
        case last do
          %{"kind" => "text", "id" => id} -> %{dom: "page-text-" <> id, caret: :end}
          %{"kind" => "subtask", "ref" => ref} -> %{dom: "page-sub-title-" <> ref, caret: :end}
          _ -> %{dom: "page-text-" <> rest, caret: 0}
        end

      case page_restructure(socket, edit, ops, focus) do
        {:reply, reply, socket} -> {:reply, Map.put(reply, :text, holds), socket}
        other -> other
      end
    else
      nil -> {:reply, %{plain: true}, socket}
      {:error, message} -> write(socket, {:error, message})
      _ -> {:reply, %{plain: true}, socket}
    end
  end

  def handle_event("page_line", %{"block" => block, "text" => text, "line" => line, "to" => to} = params, socket)
      when is_binary(block) and is_binary(text) and is_integer(line) and line >= 0 do
    edit = page_edit(socket)
    lines = String.split(text, "\n")
    raw = Enum.at(lines, line)

    {prep, style} =
      case page_block(edit, block) do
        %{"kind" => "text"} = b -> {[], b["style"]}
        nil -> {end_ops(socket, edit, params, block, text), nil}
        _ -> {nil, nil}
      end

    # A subtask the browser drew at once ("[] ", Return after "[ ] title"), with the ids it made.
    drawn = to == "subtask" && client_id(params["row"]) && client_id(params["after_id"])

    with true <- is_binary(raw) and is_list(prep),
         {:ok, made, focus} <- page_line_block(socket, edit, block, raw, to, params) do
      {made, socket} = if made["pending"], do: {Map.delete(made, "pending"), put_pending(socket, made["ref"])}, else: {made, socket}
      before = lines |> Enum.take(line) |> Enum.join("\n")
      after_text = lines |> Enum.drop(line + 1) |> Enum.join("\n")
      after_id = (drawn && params["after_id"]) || Web.new_id()

      {ops, focus} =
        case made do
          # A styled line on its own: the block takes the style.
          %{"kind" => "text", "style" => new_style} when before == "" and after_text == "" ->
            {[%{"op" => "set_text", "block" => block, "text" => made["text"]}, %{"op" => "set_style", "block" => block, "style" => new_style}],
             %{dom: "page-text-" <> block, caret: 0}}

          _ ->
            split = %{"op" => "split", "block" => block, "before" => before, "insert" => made, "after" => after_text, "after_id" => after_id}
            restyle = if style, do: [%{"op" => "set_style", "block" => after_id, "style" => style}], else: []
            {[split | restyle], focus || %{dom: "page-text-" <> after_id, caret: 0}}
        end

      page_restructure(socket, edit, prep ++ ops, focus, drawn: drawn != false and drawn != nil)
    else
      {:error, message} -> write(socket, {:error, message})
      _ -> {:noreply, socket}
    end
  end

  # Return on an empty last item of a list or quote ends it: a paragraph after.
  def handle_event("page_end_list", %{"block" => block, "text" => text}, socket) when is_binary(block) and is_binary(text) do
    edit = page_edit(socket)

    case page_block(edit, block) do
      %{"kind" => "text"} ->
        new_id = Web.new_id()

        ops = [
          %{"op" => "set_text", "block" => block, "text" => String.trim_trailing(text, "\n")},
          %{"op" => "insert", "after" => block, "block" => %{"id" => new_id, "kind" => "text", "text" => ""}}
        ]

        page_restructure(socket, edit, ops, %{dom: "page-text-" <> new_id, caret: 0})

      _ ->
        {:noreply, socket}
    end
  end

  # Backspace at the start of a heading, subheading or quote: a paragraph.
  def handle_event("page_style", %{"block" => block} = params, socket) when is_binary(block) do
    edit = page_edit(socket)
    style = if params["style"] in ~w(heading subheading bullet number quote), do: params["style"]

    case page_block(edit, block) do
      %{"kind" => "text"} -> page_restructure(socket, edit, [%{"op" => "set_style", "block" => block, "style" => style}], %{dom: "page-text-" <> block, caret: 0})
      _ -> {:noreply, socket}
    end
  end

  # Return at the end of a subtask's title: the next subtask starts on a line
  # after it ("[ ] ", a subtask once it has a title). Return on an emptied
  # title: the subtask goes and writing carries on there. The browser has
  # already drawn the next one (`next`, its id) and moved the caret into it.
  def handle_event("page_subtask_return", %{"id" => id, "title" => title} = params, socket) when is_binary(id) and is_binary(title) do
    if String.trim(title) == "" do
      page_unwrap(socket, id, "")
    else
      edit = page_edit(socket)

      socket =
        if pending?(socket, id) do
          {_, socket} = make_pending(socket, id, title)
          socket
        else
          rename_subtask_now(socket, id, title)
        end

      {block, prep} = place_row(socket, edit, "subtask", id)
      # The next subtask, untitled, the caret in its title.
      drawn = client_id(params["next"])
      next = Wx.PageBlocks.block("subtask", drawn || Web.new_id())
      ops = prep ++ [%{"op" => "insert", "after" => block, "block" => next}]
      page_restructure(put_pending(socket, next["ref"]), edit, ops, %{dom: "page-sub-title-" <> next["ref"], caret: :end}, drawn: drawn != nil)
    end
  end

  # Backspace at the start of a subtask's title: it goes back to a line of
  # text (a text block in its place, then the subtask goes, so it joins the
  # writing around it).
  def handle_event("page_subtask_unwrap", %{"id" => id, "title" => title}, socket) when is_binary(id) and is_binary(title),
    do: page_unwrap(socket, id, title)

  # Return while a block is selected, or Write Above in its menu: an empty line
  # above it, the caret there (another line of the paragraph above, or one of
  # its own; WxCore's `PageKeys.lineAbove`).
  def handle_event("page_write_above", %{"kind" => kind, "id" => id}, socket) when kind in ~w(divider subtask file link) and is_binary(id) do
    edit = page_edit(socket)
    {block, prep} = if kind == "divider", do: {id, []}, else: place_row(socket, edit, kind, id)
    blocks = edit.blocks ++ Enum.flat_map(prep, & &1["blocks"])

    case Enum.find_index(blocks, &(&1["id"] == block)) do
      nil ->
        {:noreply, socket}

      i ->
        case i > 0 && Enum.at(blocks, i - 1) do
          %{"kind" => "text", "id" => above, "text" => text} = b when not is_map_key(b, "style") ->
            page_restructure(socket, edit, prep ++ [%{"op" => "set_text", "block" => above, "text" => text <> "\n"}], %{dom: "page-text-" <> above, caret: :end})

          above ->
            new = Wx.PageBlocks.text_block("")
            ops = prep ++ [%{"op" => "insert", "after" => above && above["id"], "block" => new}]
            page_restructure(socket, edit, ops, %{dom: "page-text-" <> new["id"], caret: 0})
        end
    end
  end

  # Delete a block from the page (right-click Delete, the ×, or Backspace
  # twice after it): the row goes (undoably) and so does its block.
  def handle_event("page_delete", %{"kind" => "divider", "id" => block}, socket) when is_binary(block) do
    edit = page_edit(socket)
    page_restructure(socket, edit, [%{"op" => "remove", "block" => block}], focus_after_remove(edit.blocks, block, nil))
  end

  def handle_event("page_delete", %{"kind" => kind, "id" => id}, socket) when kind in ~w(subtask file link) and is_binary(id) do
    edit = page_edit(socket)
    {schema, path} = row_api(kind)

    focus =
      case Wx.PageBlocks.blocks_for(edit.blocks, id) do
        [b | _] -> focus_after_remove(edit.blocks, b["id"], nil)
        [] -> nil
      end

    case Web.delete(socket.assigns.current_user, schema, path, id) do
      {:ok, _} ->
        _ = Wx.Pages.remove_row(socket.assigns.current_user, socket.assigns.task_id, id)
        {:reply, focus_reply(focus), socket |> assign(page_edit: nil, error: nil, epoch: socket.assigns.epoch + 1) |> push_event("written", %{ok: true}) |> load()}

      error ->
        write(socket, error)
    end
  end

  # A selection that spans blocks (assets/js/page_select.js): `from` and `to`
  # are places on the page, `%{"kind", "id", "offset"}` (a text block's id and
  # an offset in its whole text, a subtask's row and an offset in its title, a
  # divider's block or a link's or file's row and 0 or 1, before or after it).
  # Copy: the reply has it as Markdown (Wx.PageKeys.markdown/4).
  def handle_event("page_copy_range", %{"from" => from, "to" => to}, socket) do
    case page_range(socket, page_edit(socket), from, to) do
      {lines, _prep, children, a, b} -> {:reply, %{markdown: Wx.PageKeys.markdown(lines, a, b, children)}, socket}
      nil -> {:reply, %{markdown: ""}, socket}
    end
  end

  # Delete, Backspace, Cut, or typing over it (`text`, as a text field types
  # it): everything in it goes at once, as one write, with the rows of the
  # subtasks, links and files wholly in it (Wx.PageKeys.replace/4, the rule
  # WxCore's PageKeys.deleting follows). `copy`: the reply has what it was, as
  # Markdown, too (Cut).
  def handle_event("page_delete_range", %{"from" => from, "to" => to} = params, socket) do
    edit = page_edit(socket)
    text = if is_binary(params["text"]) and byte_size(params["text"]) <= 200_000, do: params["text"], else: ""

    case page_range(socket, edit, from, to) do
      {lines, prep, children, a, b} ->
        copied = if params["copy"] in [true, "1"], do: %{markdown: Wx.PageKeys.markdown(lines, a, b, children)}, else: %{}
        {after_lines, caret} = Wx.PageKeys.replace(lines, a, b, text)
        ops = prep ++ range_ops(edit.blocks ++ Enum.flat_map(prep, & &1["blocks"]), Wx.PageKeys.blocks(after_lines))
        user = socket.assigns.current_user

        with {:ok, _} <- Wx.Pages.write_from(user, socket.assigns.task_id, edit.base, ops),
             :ok <- range_rows(socket, lines, after_lines) do
          reply = Map.merge(copied, focus_reply(range_focus(after_lines, caret)))
          {:reply, reply, socket |> assign(page_edit: nil, error: nil, epoch: socket.assigns.epoch + 1) |> push_event("written", %{ok: true}) |> load()}
        else
          {:error, message} -> socket |> assign(page_edit: nil) |> write({:error, message})
          error -> socket |> assign(page_edit: nil) |> write(error)
        end

      nil ->
        {:reply, %{}, socket}
    end
  end

  # ── Subtasks ──
  def handle_event("toggle_subtask", %{"id" => id}, socket) do
    case Wx.Repo.get(Wx.Subtask, id) do
      nil -> {:noreply, load(socket)}
      s ->
        result = Web.update(socket.assigns.current_user, Wx.Subtask, "subtasks", id, %{"completed" => not s.completed})
        action_write(socket, result, id, !s.completed && "subtask")
    end
  end

  # The subtask's title when editing began (like the to-do title's): only a change
  # from it is written, so a rename from elsewhere isn't overwritten on blur.
  def handle_event("begin_subtask", %{"id" => id}, socket) do
    base = case Wx.Repo.get(Wx.Subtask, id) do
      %Wx.Subtask{title: title} -> title
      nil -> nil
    end

    {:noreply, assign(socket, subtask_base: {id, base})}
  end

  # One typed without a title: made now it has one; left untitled, its block goes.
  def handle_event("rename_subtask", %{"subtask_id" => id, "title" => title}, socket) when is_binary(id) do
    if pending?(socket, id), do: title_pending(socket, id, String.trim(title)), else: rename_subtask(socket, id, title)
  end

  def handle_event("rename_subtask_blur", %{"id" => id, "value" => title}, socket), do: handle_event("rename_subtask", %{"subtask_id" => id, "title" => title}, socket)

  def handle_event("delete_subtask", %{"id" => id}, socket) do
    if pending?(socket, id),
      do: title_pending(socket, id, ""),
      else: write(socket, Web.delete(socket.assigns.current_user, Wx.Subtask, "subtasks", id) |> unplace(socket, id))
  end

  # Make a To-Do (WxCore promoteSubtask): the subtask becomes a to-do right below
  # its parent, ticked if it was, and the subtask goes.
  def handle_event("promote_subtask", %{"id" => id}, socket) do
    user = socket.assigns.current_user

    with %Wx.Subtask{deleted_at: nil} = s <- Wx.Repo.get(Wx.Subtask, id),
         %Wx.Task{deleted_at: nil} = parent <- Wx.Repo.get(Wx.Task, s.task_id) do
      params =
        %{"id" => Web.new_id(), "list_id" => parent.list_id, "title" => Wx.Task.fit_title(s.title), "position" => Wx.Tasks.position_after(parent.list_id, parent.id)}
        |> then(&if(s.completed, do: Map.put(&1, "completed", true), else: &1))

      with {:ok, _} <- Web.api(user, "POST", "tasks", params) do
        write(socket, Web.delete(user, Wx.Subtask, "subtasks", id) |> unplace(socket, id))
      else
        error -> write(socket, error)
      end
    else
      _ -> write(socket, {:error, "That's gone."})
    end
  end

  # Tab: the selected to-do becomes the last subtask of the one above it (one
  # level deep: not a to-do that has subtasks of its own).
  def handle_event("nest_task", %{"id" => id}, socket) do
    user = socket.assigns.current_user
    open = socket.assigns.open
    index = Enum.find_index(open, &(&1.id == id))
    has_subtasks = Wx.Repo.exists?(from s in Wx.Subtask, where: s.task_id == ^id and is_nil(s.deleted_at))

    cond do
      is_nil(index) or index == 0 -> {:noreply, socket}
      has_subtasks -> write(socket, {:error, "A to-do with subtasks can't become a subtask."})
      true ->
        child = Enum.at(open, index)
        parent = Enum.at(open, index - 1)
        last = Wx.Repo.one(from s in Wx.Subtask, where: s.task_id == ^parent.id and is_nil(s.deleted_at), select: max(s.position))
        params = %{"id" => Web.new_id(), "task_id" => parent.id, "title" => child.title, "completed" => child.completed,
                   "position" => Wx.FractionalIndex.key_between!(last, nil)}

        # On the parent's page too, at its end (as the apps' Tab and add_subtask do).
        with {:ok, _} <- Web.api(user, "POST", "subtasks", params),
             {:ok, _} <- Wx.Pages.place_at_end(user, parent.id) do
          write(socket, Web.delete(user, Wx.Task, "tasks", child.id))
        else
          error -> write(socket, error)
        end
    end
  end

  def handle_event("select", %{"id" => id}, socket), do: {:noreply, push_patch(socket, to: app_path(socket, task: id))}

  # Settings closes onto what's behind it. People is in a live session of its own (router.ex): leaving it loads the page.
  def handle_event("close_settings", _, socket) do
    %{home: home, task_id: task, settings: settings, at: at, chat_at: chat} = socket.assigns
    to = if home and is_nil(task) and is_nil(chat) and socket.assigns.beside == [], do: "/app", else: address(views(socket.assigns), task, at, chat)
    {:noreply, if(match?(%{pane: WxWeb.PeoplePane}, settings), do: push_navigate(socket, to: to), else: push_patch(socket, to: to))}
  end

  def handle_event("close", _, socket), do: {:noreply, push_patch(socket, to: app_path(socket, task: nil))}
  # A click on a group's heading hides its rows, or shows them again, as Completed's does (WxCore
  # SectionFolds: per view and grouping). Only a section drawn now, so the set can't grow past them.
  def handle_event("fold_section", %{"section" => section}, socket) do
    key = fold_key(socket.assigns, section)
    folds = socket.assigns.folds
    drawn = Enum.any?(socket.assigns.groups || [], &(elem(&1, 2) == section))

    cond do
      MapSet.member?(folds, key) -> {:noreply, assign(socket, folds: MapSet.delete(folds, key))}
      drawn and foldable?(socket.assigns.view) -> {:noreply, assign(socket, folds: MapSet.put(folds, key))}
      true -> {:noreply, socket}
    end
  end

  def handle_event("toggle_completed_list", _, socket), do: {:noreply, assign(socket, show_completed: not socket.assigns.show_completed)}

  # ── A search's field (WxWeb.QueryField): what's typed, and its keys ──

  # Each event brings what's typed; the answer is what's left in the field.
  def handle_event("query_type", %{"text" => text}, %{assigns: %{query: %ItemQuery{}}} = socket),
    do: socket |> query_type(text) |> offer() |> query_reply()

  def handle_event("query_focus", %{"text" => text}, %{assigns: %{query: %ItemQuery{}}} = socket),
    do: socket |> query_type(text) |> offer() |> query_reply()

  def handle_event("query_key", %{"key" => key, "text" => text}, %{assigns: %{query: %ItemQuery{}}} = socket) do
    # The offers as they're drawn: typing more since then makes new ones.
    socket = if text == socket.assigns.query_text, do: socket, else: socket |> query_type(text) |> offer()
    query_key(key, socket)
  end

  def handle_event("query_blur", _, socket), do: {:noreply, assign(socket, query_offers: nil, query_at: nil)}

  def handle_event("query_take", %{"pill" => token}, %{assigns: %{query: %ItemQuery{} = query}} = socket) do
    socket = with_names(socket)

    case WxWeb.QueryField.offer(token, socket.assigns.query_text, query, socket.assigns.query_names) do
      nil -> {:noreply, socket}
      offer -> {:noreply, socket |> take(offer) |> push_query_text()}
    end
  end

  def handle_event("query_remove", %{"pill" => token}, %{assigns: %{query: %ItemQuery{} = query}} = socket),
    do: {:noreply, look_for(socket, ItemQuery.remove(query, ItemQuery.pill(token)), socket.assigns.query_text)}

  # × in a new search empties it; in a saved one or a smart list it takes the changes back.
  def handle_event("query_clear", _, %{assigns: %{query: %ItemQuery{}}} = socket) do
    query = socket.assigns.kept_query || %ItemQuery{}
    {:noreply, socket |> look_for(query, query.words) |> push_query_text()}
  end

  def handle_event("query_default", _, %{assigns: %{view: {:smart, kind}, query: %ItemQuery{}}} = socket),
    do: {:noreply, socket |> look_for(ItemQuery.standard(kind), "") |> push_query_text()}

  def handle_event("query_save", _, %{assigns: %{query: %ItemQuery{} = query, view: view, current_user: user}} = socket) do
    socket = assign(socket, query_offers: nil, query_at: nil)

    case view do
      {:search, _} -> save_new(socket, query)
      {:saved, id} -> written(socket, Web.update_saved_search(user, id, query: query), query_edit: nil)
      {:smart, _} when is_nil(socket.assigns.query_edit) -> {:noreply, socket |> assign(editing: nil) |> load()}
      {:smart, kind} -> written(socket, Web.set_smart_query(user, kind, query), query_edit: nil, editing: nil)
    end
  end

  # The search in the field went away meanwhile (another device deleted it).
  def handle_event("query_" <> _, _, socket), do: {:noreply, socket}

  # A smart list opens with its search in the field, to change it.
  def handle_event("edit_query", params, socket) do
    view = if(params["place"], do: to_view(params["place"]), else: socket.assigns.view)
    socket = assign(socket, nav_menu: nil)

    cond do
      not match?({:smart, _}, view) -> {:noreply, socket}
      view == socket.assigns.view -> {:noreply, socket |> assign(editing: view, query_edit: nil, query_text: "") |> load()}
      true -> {:noreply, socket |> assign(editing: view) |> show_lists(Wx.OpenLists.only(views(socket.assigns), view))}
    end
  end

  def handle_event("rename_saved", %{"id" => id}, socket) do
    socket = assign(socket, nav_menu: nil, renaming: id)
    if socket.assigns.view == {:saved, id}, do: {:noreply, socket}, else: {:noreply, push_patch(socket, to: view_path({:saved, id}))}
  end

  def handle_event("delete_saved", %{"id" => id}, socket) do
    {:noreply, socket} = socket |> assign(nav_menu: nil) |> write(Web.delete_saved_search(socket.assigns.current_user, id))
    {:noreply, close_gone(socket)}
  end

  # The title as it was when editing began: only a change from it is written, so a rename
  # from another device that arrives while the field is focused isn't overwritten on blur.
  def handle_event("begin_title", _params, socket) do
    {:noreply, assign(socket, title_base: socket.assigns.detail && socket.assigns.detail.task.title)}
  end

  def handle_event("rename_task", %{"title" => title}, socket) do
    # One line: the title field wraps, but a line break in it (pasted) is a space.
    title = title |> String.replace(~r/\s*[\r\n]+\s*/, " ") |> String.trim()
    base = socket.assigns[:title_base] || (socket.assigns.detail && socket.assigns.detail.task.title)

    if title == "" or title == base do
      {:noreply, assign(socket, title_base: nil)}
    else
      user = socket.assigns.current_user
      # Too long: it ends at the last word that fits, the rest at the top of its page.
      {title, rest} = Wx.Task.split_title(title)
      result = Web.update(user, Wx.Task, "tasks", socket.assigns.task_id, %{"title" => title})
      if match?({:ok, _}, result), do: Wx.Pages.write_at_start(user, socket.assigns.task_id, rest)
      socket |> assign(title_base: nil) |> write(result)
    end
  end

  def handle_event("rename_task_blur", %{"value" => title}, socket), do: handle_event("rename_task", %{"title" => title}, socket)

  # A new due date opens the calendar at its month again.
  # Taking the date off stops a repeat too: nothing repeats without a date.
  def handle_event("set_due", %{"due" => due}, socket) do
    params = if blank(due), do: %{"due_date" => due}, else: %{"due_date" => nil, "recurrence_type" => nil, "recurrence_interval" => nil, "recurrence_days" => nil}
    socket |> assign(when_month: nil) |> write(Web.update(socket.assigns.current_user, Wx.Task, "tasks", socket.assigns.task_id, params))
  end

  # Custom… opens the editor under the menu (Wx.When.custom_start: a weekly repeat on the due date's
  # day); a choice from the menu closes it.
  def handle_event("set_repeat", %{"repeat" => "custom"}, socket) do
    task = socket.assigns.detail.task
    socket |> assign(when_custom: true) |> write_repeat(Wx.When.custom_start(repeat_of(task), task.due_date, socket.assigns.today))
  end

  def handle_event("set_repeat", %{"repeat" => rep}, socket) do
    {type, n} =
      case String.split(rep, ":") do
        [""] -> {nil, nil}
        [t, n] -> {t, String.to_integer(n)}
      end

    socket |> assign(when_custom: false) |> write_repeat(%{type: type, interval: n, days: nil})
  end

  # The Custom… editor: Every [n] [unit], and weekdays for weeks.
  def handle_event("repeat_custom", %{"every" => every, "unit" => unit}, socket) do
    task = socket.assigns.detail.task
    current = repeat_of(task)
    r = if unit != current.type, do: Wx.When.custom_unit(current, unit, task.due_date, socket.assigns.today), else: current

    r =
      case Integer.parse(every) do
        {n, ""} -> Wx.When.custom_every(r, n)
        _ -> r
      end

    if r == current, do: {:noreply, socket}, else: write_repeat(socket, r)
  end

  # What it counts from: its due date, or the day it's completed.
  def handle_event("repeat_from", %{"from" => from}, socket) when from in ~w(due completed) do
    params = %{"recurrence_from" => if(from == "completed", do: from)}
    write(socket, Web.update(socket.assigns.current_user, Wx.Task, "tasks", socket.assigns.task_id, params))
  end

  def handle_event("repeat_day", %{"day" => day}, socket) do
    write_repeat(socket, Wx.When.custom_toggle(repeat_of(socket.assigns.detail.task), String.to_integer(day)))
  end

  def handle_event("assign", %{"assignee" => who}, socket) do
    write(socket, Web.update(socket.assigns.current_user, Wx.Task, "tasks", socket.assigns.task_id, %{"assignee_id" => blank(who)}))
  end

  # In a list with no agents, one of yours picked in Assign or after an @: asks first, as it can then see
  # the list. With none of your own: making one, for this list. `chat`: after an @ in the list's chat.
  def handle_event("ask_agent", %{"agent" => id, "for" => then} = params, socket) when then in ["assign", "mention"] do
    chat = params["chat"] == true

    case if(chat, do: socket.assigns.chat_offers, else: socket.assigns.agent_offers) do
      %{place: place, offers: [%{id: nil}]} ->
        {:noreply, push_patch(socket, to: "/app/settings/agents/new?to=#{place.kind}:#{place.id}")}

      %{place: place, offers: offers} ->
        offer = Enum.find(offers, &(&1.id == id))
        {:noreply, assign(socket, agent_ask: offer && %{task_id: if(!chat, do: socket.assigns.task_id), chat: chat, agent: offer, place: place, for: then})}

      nil ->
        {:noreply, assign(socket, agent_ask: nil)}
    end
  end

  def handle_event("agent_ask_cancel", _, socket), do: {:noreply, assign(socket, agent_ask: nil)}

  def handle_event("agent_ask_add", _, %{assigns: %{agent_ask: %{} = ask, current_user: user}} = socket) do
    socket = assign(socket, agent_ask: nil)

    case Wx.Agents.add_to(user, ask.agent.id, ask.place) do
      {:ok, _} when ask.for == "assign" -> write(socket, Web.update(user, Wx.Task, "tasks", ask.task_id, %{"assignee_id" => ask.agent.id}))
      {:ok, _} -> {:noreply, socket |> load() |> push_event("mention", %{name: ask.agent.name})}
      _ -> write(socket, {:error, {:invalid, "Couldn't add #{ask.agent.name}. Try again."}})
    end
  end

  def handle_event("agent_ask_add", _, socket), do: {:noreply, assign(socket, agent_ask: nil)}

  # The When popover. Browsing months writes nothing.
  def handle_event("when_month", %{"step" => step}, socket) do
    month = Date.beginning_of_month(socket.assigns.when_month || when_shown_month(socket))
    {:noreply, assign(socket, when_month: Date.shift(month, month: String.to_integer(step)))}
  end

  # Remind me's switch: off removes my reminder; on makes one (Wx.When.switch_on).
  def handle_event("when_remind_switch", _, socket) do
    case socket.assigns.detail.reminder do
      nil ->
        zone = socket.assigns.time_zone
        local = DateTime.now!(zone)

        case Wx.When.switch_on(socket.assigns.detail.task.due_date, DateTime.to_date(local), DateTime.to_time(local)) do
          %{mode: "fixed", local_date: d} = rule -> remind(socket, %{mode: "fixed", date: d, local_time: rule.local_time})
          rule -> remind(socket, rule)
        end

      r ->
        socket |> assign(when_problem: nil) |> write(Web.delete(socket.assigns.current_user, Wx.Reminder, "reminders", r.id))
    end
  end

  # Custom: my reminder becomes fixed where it is now (its day and time), and the day field shows.
  def handle_event("when_offset", %{"offset" => "custom"}, socket) do
    case socket.assigns.detail.reminder do
      %{mode: "relative"} = r -> remind(socket, %{mode: "fixed", date: local_date_of(r, socket), local_time: r.local_time || local_time_of(r, socket)})
      _ -> {:noreply, socket}
    end
  end

  # A day offset from the due date, at the reminder's time.
  def handle_event("when_offset", %{"offset" => offset}, socket) do
    r = socket.assigns.detail.reminder
    time = (r && r.local_time) || (r && local_time_of(r, socket)) || ~T[09:00:00]

    case Integer.parse(offset) do
      {n, ""} -> remind(socket, %{mode: "relative", day_offset: n, local_time: time})
      _ -> {:noreply, socket}
    end
  end

  # A time: a relative reminder keeps its offset, a fixed one its day; with none yet, the due date.
  def handle_event("when_time", %{"time" => time}, socket) do
    r = socket.assigns.detail.reminder
    due = socket.assigns.detail.task.due_date

    case {parse_time(time), r} do
      {{:ok, t}, %{mode: "relative"}} when not is_nil(due) -> remind(socket, %{mode: "relative", day_offset: r.day_offset, local_time: t})
      {{:ok, t}, %{}} -> remind(socket, %{mode: "fixed", date: local_date_of(r, socket), local_time: t})
      # No reminder yet: a time on a dated to-do is on its due date.
      {{:ok, t}, nil} when not is_nil(due) -> remind(socket, %{mode: "relative", day_offset: 0, local_time: t})
      _ -> {:noreply, socket}
    end
  end

  # A fixed day and time (Custom, or any reminder on an undated to-do).
  def handle_event("when_fixed", %{"date" => date, "time" => time}, socket) do
    with {:ok, d} <- Date.from_iso8601(date), {:ok, t} <- parse_time(time) do
      remind(socket, %{mode: "fixed", date: d, local_time: t})
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("when_remove_reminder", _, socket) do
    case socket.assigns.detail.reminder do
      nil -> {:noreply, socket}
      r -> write(socket, Web.delete(socket.assigns.current_user, Wx.Reminder, "reminders", r.id))
    end
  end

  # Clear all: the shared due date and repeat, and only my reminder (never anyone else's).
  # Each write stands alone; whatever failed shows, and the popover redraws from what was saved.
  def handle_event("when_clear_all", _, socket) do
    user = socket.assigns.current_user
    r = socket.assigns.detail.reminder
    removed = if r, do: Web.delete(user, Wx.Reminder, "reminders", r.id), else: {:ok, nil}
    cleared = Web.update(user, Wx.Task, "tasks", socket.assigns.task_id, %{"due_date" => nil, "recurrence_type" => nil, "recurrence_interval" => nil})
    result = Enum.find([removed, cleared], {:ok, nil}, &match?({:error, _}, &1))
    socket |> assign(when_month: nil, when_problem: nil) |> write(result)
  end

  def handle_event("delete_task", _, socket), do: delete_tasks(socket, [socket.assigns.task_id])

  # A row's menu (right-click on it, from the Rows hook), as the Mac's: what it offers is row_menu_items/2.
  def handle_event("row_menu", %{"id" => id, "x" => x, "y" => y}, socket) when is_number(x) and is_number(y) do
    case Enum.find(socket.assigns.open ++ socket.assigns.done, &(&1.id == id)) do
      nil -> {:noreply, assign(socket, row_menu: nil)}
      task -> {:noreply, assign(socket, row_menu: %{task: task, x: round(x), y: round(y)})}
    end
  end

  def handle_event("close_row_menu", _, socket), do: {:noreply, assign(socket, row_menu: nil)}

  def handle_event("row_menu_do", %{"do" => action}, %{assigns: %{row_menu: %{task: task}}} = socket) do
    socket = assign(socket, row_menu: nil)
    user = socket.assigns.current_user
    due = fn date -> write(socket, Web.update(user, Wx.Task, "tasks", task.id, %{"due_date" => Date.to_iso8601(date)})) end

    case action do
      "complete" -> handle_event("toggle_complete", %{"id" => task.id}, socket)
      "star" -> handle_event("toggle_star", %{"id" => task.id}, socket)
      "page" -> handle_event("turn_into_page", %{"id" => task.id}, socket)
      "todo" -> handle_event("turn_into_todo", %{"id" => task.id}, socket)
      "today" -> due.(socket.assigns.today)
      "tomorrow" -> due.(Date.add(socket.assigns.today, 1))
      "no-date" -> write(socket, Web.update(user, Wx.Task, "tasks", task.id, %{"due_date" => nil, "recurrence_type" => nil, "recurrence_interval" => nil, "recurrence_days" => nil}))
      "delete" -> delete_tasks(socket, [task.id])
      _ -> {:noreply, socket}
    end
  end

  def handle_event("row_menu_do", _, socket), do: {:noreply, assign(socket, row_menu: nil)}

  def handle_event("move_task", %{"list_id" => list_id}, socket) do
    move_to(socket, [socket.assigns.task_id], list_id)
  end

  # "Moved to Groceries", clicked: that list, with the to-do open (several: only the list).
  def handle_event("follow_moved", _, %{assigns: %{moved: %{list_id: list_id, ids: ids}}} = socket) do
    query = if match?([_], ids), do: "?task=#{hd(ids)}", else: ""
    {:noreply, socket |> offer_undo([]) |> push_patch(to: "/app/lists/#{list_id}#{query}")}
  end

  def handle_event("follow_moved", _, socket), do: {:noreply, socket}

  def handle_event("comment", %{"text" => text} = params, socket) do
    text = String.trim(linked(params, text))

    if text == "",
      do: {:noreply, socket},
      else: write(socket, Web.api(socket.assigns.current_user, "POST", "comments", %{"id" => Web.new_id(), "task_id" => socket.assigns.task_id, "text" => text}))
  end

  # Lists, sharing, invitations

  def handle_event("sort_lists", _, socket) do
    Web.sort_sidebar(socket.assigns.current_user)
    {:noreply, load(socket)}
  end

  def handle_event("new_list", %{"title" => title} = params, socket) do
    id = Web.new_id()
    title = if String.trim(title) == "", do: "New List", else: String.trim(title)

    # New List in Folder (a folder's own form): inside that private or shared folder.
    folder =
      case params do
        %{"folder_id" => f, "kind" => "private"} -> %{"private_folder_id" => f}
        %{"folder_id" => f, "kind" => "shared"} -> %{"shared_folder_id" => f}
        _ -> %{}
      end

    case Web.api(socket.assigns.current_user, "POST", "lists", Map.merge(%{"id" => id, "title" => title, "membership_id" => Web.new_id()}, folder)) do
      {:ok, _} -> {:noreply, push_patch(socket, to: "/app/lists/#{id}")}
      {:error, m} -> {:noreply, assign(socket, error: m)}
    end
  end

  def handle_event("start_rename_list", _, socket), do: {:noreply, assign(socket, renaming: current_list_id_from(socket.assigns.view))}
  def handle_event("cancel_rename", _, socket), do: {:noreply, assign(socket, renaming: nil)}

  def handle_event("rename_list", %{"title" => title}, socket) do
    id = socket.assigns.renaming
    socket = assign(socket, renaming: nil)

    # Only a changed, non-empty name is written (an emptied field keeps the old one).
    case {id, String.trim(title)} do
      {nil, _} -> {:noreply, socket}
      {_, ""} -> {:noreply, socket}
      {_, title} when title == socket.assigns.title -> {:noreply, socket}
      {id, title} when socket.assigns.view == {:saved, id} -> write(socket, Web.update_saved_search(socket.assigns.current_user, id, title: title))
      {id, title} -> write(socket, Web.update(socket.assigns.current_user, Wx.List, "lists", id, %{"title" => title}))
    end
  end

  # Clicking away saves (after Esc or Return, editing is already over: nothing to do).
  def handle_event("rename_list_blur", %{"value" => title}, socket), do: handle_event("rename_list", %{"title" => title}, socket)

  def handle_event("show_history", %{"kind" => kind}, socket) do
    user = socket.assigns.current_user

    subject =
      case kind do
        "task" -> socket.assigns.detail && {"task", socket.assigns.detail.task.id}
        "list" -> {"list", current_list_id(socket)}
      end

    # The history of what was opened, recomputed on every change (see load/1).
    case subject && reload_history(%{kind: kind, subject: subject, entries: []}, user) do
      nil -> {:noreply, socket}
      history -> {:noreply, assign(socket, history: history)}
    end
  end

  def handle_event("close_history", _, socket), do: {:noreply, assign(socket, history: nil, activity_expanded: MapSet.new())}

  def handle_event("restore_entry", %{"id" => id}, socket) do
    user = socket.assigns.current_user

    case Wx.History.restore(user, id) do
      :ok -> handle_event("show_history", %{"kind" => socket.assigns.history.kind}, load(socket))
      _ -> {:noreply, put_flash(socket, :error, "Couldn't restore that.")}
    end
  end

  def handle_event("restore_list_to", %{"at" => at}, socket) do
    case Wx.Api.Router.request("POST", "lists/#{current_list_id(socket)}/restore", %{"at" => at}, socket.assigns.current_user) do
      {:ok, _} -> handle_event("show_history", %{"kind" => "list"}, load(socket))
      {:error, 429, %{message: message}} -> {:noreply, put_flash(socket, :error, message)}
      _ -> {:noreply, put_flash(socket, :error, "Some things couldn't be restored.")}
    end
  end

  def handle_event("duplicate_list", _, socket) do
    id = Web.new_id()

    case Wx.Api.Router.call("POST", "lists/#{current_list_id(socket)}/duplicate", %{"id" => id}, socket.assigns.current_user) do
      {:ok, _} -> {:noreply, push_patch(socket, to: "/app/lists/#{id}")}
      _ -> {:noreply, put_flash(socket, :error, "Couldn't duplicate the list.")}
    end
  end

  def handle_event("delete_list", _, socket) do
    result = Web.delete(socket.assigns.current_user, Wx.List, "lists", current_list_id(socket))
    socket |> push_patch(to: after_gone(socket)) |> write(result)
  end

  def handle_event("open_sharing", _, socket), do: {:noreply, socket |> assign(sharing: current_list_id(socket)) |> load()}

  # ── Invite links (lists and shared folders alike) ──
  def handle_event("make_link", %{"key" => key, "id" => id} = params, socket) when key in ["list_id", "shared_folder_id"],
    do: write(socket, Wx.Api.Router.request("POST", "invite_links", %{key => id, "role" => params["role"] || "editor"}, socket.assigns.current_user))

  def handle_event("link_role", %{"link" => id, "role" => role}, socket),
    do: write(socket, Wx.Api.Router.request("PUT", "invite_links/#{id}", %{"role" => role}, socket.assigns.current_user))

  def handle_event("close_sharing", _, socket), do: {:noreply, assign(socket, sharing: nil, share_list: nil, inviting: nil, invite_problems: [], invite_not_here: [])}

  # Who can join: anyone with the link (a new link, people who join can view) or only people you invite (the link off).
  # Waiting to join's Cancel invitation: the link in their email stops working.
  def handle_event("cancel_emailed", %{"id" => id}, socket) do
    case Wx.InviteLinks.revoke(socket.assigns.current_user, id) do
      {:ok, _} -> {:noreply, load(socket)}
      _ -> {:noreply, socket |> put_flash(:error, "That invitation can't be cancelled.") |> load()}
    end
  end

  def handle_event("who_can_join", %{"anyone" => anyone, "key" => key, "target" => id} = params, socket) when key in ["list_id", "shared_folder_id"] do
    user = socket.assigns.current_user

    case {anyone, params["link"]} do
      {"true", _} -> write(socket, Wx.Api.Router.request("POST", "invite_links", %{key => id, "role" => "viewer"}, user))
      {"false", link} when is_binary(link) and link != "" -> write(socket, Wx.Api.Router.call("DELETE", "invite_links/#{link}", %{}, user))
      _ -> {:noreply, load(socket)}
    end
  end

  # Invite People: a second dialog over the sheet.
  def handle_event("open_invite", %{"kind" => kind}, socket) when kind in ["list", "folder"],
    do: {:noreply, assign(socket, inviting: kind, invite_problems: [], invite_not_here: [])}

  def handle_event("close_invite", _, socket), do: {:noreply, assign(socket, inviting: nil, invite_problems: [], invite_not_here: [])}

  # Everyone in To: (addresses, comma-separated), the suggestions ticked, and your agents ticked, with one role.
  # What fails stays named, with why; when nothing fails the dialog closes.
  def handle_event("invite_people", params, socket) do
    user = socket.assigns.current_user
    role = params["role"] || "editor"
    {key, id, path} =
      case socket.assigns.inviting do
        "folder" -> {"shared_folder_id", socket.assigns.folder_sharing, "folder_memberships"}
        _ -> {"list_id", socket.assigns.sharing, "list_memberships"}
      end

    typed = (params["emails"] || "") |> String.split([",", ";", " ", "\n"], trim: true)
    emails = Enum.uniq(typed ++ List.wrap(params["people"]))
    agents = List.wrap(params["agents"])
    agent_role = if role in ~w(editor commenter viewer), do: role, else: "editor"

    problems =
      for(email <- emails, do: {email, Web.api(user, "POST", path, %{"id" => Web.new_id(), key => id, "email" => email, "role" => role})}) ++
        for(agent <- agents, do: {agent_name(socket.assigns.users, agent), Web.api(user, "POST", path, %{"id" => Web.new_id(), key => id, "agent_id" => agent, "role" => agent_role})})

    # Someone who isn't on this self-hosted server, and an admin inviting: a way to add them (Wx.People).
    not_here = for {who, {:error, message}} <- problems, message == Wx.SelfHosted.not_here_admin(), do: who
    # An address with no account: the server emailed them a link of their own (Wx.InviteLinks.or_email/4).
    emailed = for {_who, {:ok, %{emailed: email}}} <- problems, do: email
    problems = for {who, {:error, message}} <- problems, do: invite_problem(who, message)
    socket = assign(socket, invite_not_here: not_here)
    socket = if emailed == [], do: socket, else: put_flash(socket, :info, if(match?([_], emailed), do: "Emailed an invitation to #{hd(emailed)}.", else: "Emailed #{length(emailed)} invitations."))

    cond do
      emails == [] and agents == [] -> {:noreply, socket}
      problems == [] -> {:noreply, socket |> assign(inviting: nil, invite_problems: [], invite_not_here: []) |> load()}
      true -> {:noreply, socket |> assign(invite_problems: problems) |> load()}
    end
  end

  def handle_event("leave_sharing", %{"kind" => "list", "id" => id}, socket) do
    socket = assign(socket, sharing: nil)
    socket |> push_patch(to: after_gone(socket)) |> write(Web.delete(socket.assigns.current_user, Wx.ListMembership, "list_memberships", id))
  end

  def handle_event("leave_sharing", %{"kind" => "folder", "id" => id}, socket) do
    socket = assign(socket, folder_sharing: nil)
    write(socket, Web.delete(socket.assigns.current_user, Wx.FolderMembership, "folder_memberships", id))
  end

  # Owners (as the apps' Stop Sharing): everyone else leaves and the invite link turns off.
  def handle_event("stop_sharing", %{"kind" => "list"}, socket) do
    user = socket.assigns.current_user
    id = socket.assigns.sharing
    others = for m <- members(user, id), m.user_id != user.id, do: {Wx.ListMembership, "list_memberships", m.id}
    stop_sharing(socket, others, %{"list_id" => id})
  end

  def handle_event("stop_sharing", %{"kind" => "folder"}, socket) do
    user = socket.assigns.current_user
    id = socket.assigns.folder_sharing
    others = for m <- Wx.Sync.Reads.memberships_for_folder(user, id), m.user_id != user.id, do: {Wx.FolderMembership, "folder_memberships", m.id}
    stop_sharing(socket, others, %{"shared_folder_id" => id})
  end

  def handle_event("invite_agent", %{"agent_id" => agent_id, "role" => role} = params, socket) do
    {key, id, path} =
      if params["kind"] == "folder",
        do: {"shared_folder_id", socket.assigns.folder_sharing, "folder_memberships"},
        else: {"list_id", socket.assigns.sharing, "list_memberships"}

    write(socket, Web.api(socket.assigns.current_user, "POST", path, %{"id" => Web.new_id(), key => id, "agent_id" => agent_id, "role" => role}))
  end

  def handle_event("set_role", %{"membership" => id, "role" => role}, socket),
    do: write(socket, Web.update(socket.assigns.current_user, Wx.ListMembership, "list_memberships", id, %{"role" => role}))

  def handle_event("remove_member", %{"id" => id}, socket),
    do: write(socket, Web.delete(socket.assigns.current_user, Wx.ListMembership, "list_memberships", id))

  def handle_event("accept", %{"kind" => "list", "id" => id}, socket),
    do: write(socket, Web.update(socket.assigns.current_user, Wx.ListMembership, "list_memberships", id, %{"status" => "accepted"}))

  def handle_event("accept", %{"kind" => "folder", "id" => id}, socket),
    do: write(socket, Web.update(socket.assigns.current_user, Wx.FolderMembership, "folder_memberships", id, %{"status" => "accepted"}))

  def handle_event("decline", %{"kind" => "list", "id" => id}, socket) do
    {:noreply, socket} = write(socket, Web.delete(socket.assigns.current_user, Wx.ListMembership, "list_memberships", id))
    {:noreply, push_patch(socket, to: after_gone(socket))}
  end

  def handle_event("decline", %{"kind" => "folder", "id" => id}, socket),
    do: write(socket, Web.delete(socket.assigns.current_user, Wx.FolderMembership, "folder_memberships", id))

  # Report or block (WxWeb.Reporting): from an invitation, a person, or someone else's comment.
  def handle_event("open_report", params, socket),
    do: {:noreply, assign(socket, reporting: WxWeb.Reporting.target(socket.assigns.current_user, params))}

  def handle_event("close_report", _, socket), do: {:noreply, assign(socket, reporting: nil)}

  def handle_event("send_report", params, socket) when socket.assigns.reporting != nil do
    case WxWeb.Reporting.send_report(socket, params) do
      {:ok, socket} -> {:noreply, socket |> assign(error: nil) |> load()}
      {:error, message} -> write(socket, {:error, message})
    end
  end

  def handle_event("block_person", _, socket) when socket.assigns.reporting != nil do
    case WxWeb.Reporting.block(socket) do
      {:ok, socket} -> {:noreply, socket |> assign(error: nil) |> load()}
      {:error, message} -> write(socket, {:error, message})
    end
  end

  def handle_event("validate_upload", _, socket), do: {:noreply, socket}
  def handle_event("dismiss_error", _, socket), do: {:noreply, assign(socket, error: nil)}

  # Deletes, then offers Undo (the server restores deleted to-dos with their notes and comments).
  @doc false
  # A row's menu, in the Mac's order (TaskActions.prepareRowMenu): {action, title}, :separator between groups.
  def row_menu_items(task) do
    turn = if task.kind != "todo", do: [{"todo", "Turn Into To-Do"}, :separator], else: []
    marks = if(task.kind == "todo", do: [{"complete", if(task.completed, do: "Uncomplete", else: "Complete")}], else: []) ++ [{"star", if(task.starred, do: "Unstar", else: "Star")}]
    page = if task.kind == "todo" and not task.completed, do: [{"page", "Turn Into Page"}], else: []
    dates = [{"today", "Due Today"}, {"tomorrow", "Due Tomorrow"}] ++ if(task.due_date, do: [{"no-date", "Remove Due Date"}], else: [])
    turn ++ marks ++ page ++ [:separator] ++ dates ++ [:separator, {"copy-link", "Copy Link"}, :separator, {"delete", "Delete"}]
  end

  # In the Trash an item is only read.
  @doc false
  def key(key, %{assigns: %{view: {:trash, _}}} = socket) when key in ~w(x s Tab complete delete e), do: {:noreply, socket}

  def key(key, socket) do
    ids = drawn_ids(socket.assigns)
    current = socket.assigns.task_id
    index = current && Enum.find_index(ids, &(&1 == current))

    case key do
      k when k in ["j", "ArrowDown"] -> move_selection(socket, ids, if(index, do: min(index + 1, length(ids) - 1), else: 0))
      k when k in ["k", "ArrowUp"] -> move_selection(socket, ids, if(index, do: max(index - 1, 0), else: 0))
      "x" when current != nil -> handle_event("toggle_complete", %{"id" => current}, socket)
      "s" when current != nil -> handle_event("toggle_star", %{"id" => current}, socket)
      "Tab" when current != nil -> handle_event("nest_task", %{"id" => current}, socket)
      "command_bar" -> {:noreply, socket |> assign(cmd_open: not socket.assigns.cmd_open, cmd_query: "", cmd_index: 0, cmd_drill: nil) |> load()}
      "complete" when current != nil -> handle_event("toggle_complete", %{"id" => current}, socket)
      # ⌘⌫ (Ctrl+Backspace), as the Mac's Delete To-Do: asks first, in place (plain ⌫ does nothing).
      "delete" when current != nil ->
        ids = if MapSet.size(socket.assigns.selected) > 1, do: MapSet.to_list(socket.assigns.selected), else: [current]
        {:noreply, assign(socket, confirm_delete: ids)}

      # Esc while a delete is being asked: only the question goes.
      "Escape" when socket.assigns.confirm_delete != nil -> {:noreply, assign(socket, confirm_delete: nil)}
      # A floating chat closes before the to-do it may be beside.
      "Escape" when socket.assigns.chat_at != nil -> {:noreply, open_chat(socket, nil)}
      "n" -> {:noreply, push_event(socket, "focus", %{selector: "##{socket.assigns.dom}add-form input"})}
      # Search lives in the command bar, as on the Mac.
      "/" -> {:noreply, socket |> assign(cmd_open: true, cmd_query: "", cmd_index: 0, cmd_drill: nil) |> load()}
      "e" when current != nil -> {:noreply, push_event(socket, "focus", %{selector: ".wx-title-input"})}
      "Escape" -> {:noreply, socket |> assign(selected: MapSet.new(), help_open: false, activity_open: false, device_open: false, device: nil, cmd_open: false) |> push_patch(to: app_path(socket, task: nil))}
      "?" -> {:noreply, assign(socket, help_open: not socket.assigns.help_open)}
      _ -> {:noreply, socket}
    end
  end

  # What a drag takes: the selected to-dos when it's one of them. The page says which (they can be in a list beside this one).
  defp dragged(_socket, %{"ids" => [_ | _] = ids}), do: Enum.filter(ids, &is_binary/1)
  defp dragged(socket, %{"id" => id}), do: if(MapSet.member?(socket.assigns.selected, id), do: MapSet.to_list(socket.assigns.selected), else: [id])

  # Moves to-dos to a list and says where they went.
  defp move_to(socket, ids, list_id) do
    %{current_user: user, lists: lists} = socket.assigns

    results =
      for id <- ids, %Wx.Task{} = task <- [Wx.Repo.get(Wx.Task, id)], task.list_id != list_id do
        {task, Web.update(user, Wx.Task, "tasks", id, %{"list_id" => list_id})}
      end

    moved = for {task, {:ok, _}} <- results, do: task
    name = title({:list, list_id}, Map.values(lists), [])
    socket = if moved == [], do: socket, else: offer_undo(socket, moved: %{list_id: list_id, name: name, ids: Enum.map(moved, & &1.id), titles: Enum.map(moved, & &1.title)})
    write(socket, Enum.find(Enum.map(results, &elem(&1, 1)), {:ok, nil}, &match?({:error, _}, &1)))
  end

  defp moved_words(ids), do: "Moved #{length(ids)} to-do#{if length(ids) == 1, do: "", else: "s"}"

  # Whether to-dos dragged from another open list can be dropped in this one.
  defp takes?(%{invitation: invitation}) when invitation != nil, do: false
  defp takes?(%{view: {:list, id}, lists: lists}), do: is_map_key(lists, id)
  defp takes?(%{view: {:smart, kind}}), do: kind in ~w(assigned starred today tomorrow)
  defp takes?(_), do: false

  defp delete_tasks(socket, ids) do
    user = socket.assigns.current_user
    deleted = for id <- ids, match?({:ok, _}, Web.delete(user, Wx.Task, "tasks", id)), do: id
    socket = if socket.assigns.task_id in deleted, do: push_patch(socket, to: app_path(socket, task: nil)), else: socket
    {:noreply, socket |> assign(selected: MapSet.new()) |> offer_undo(undo_ids: socket.assigns.undo_ids ++ deleted) |> load()}
  end

  # Shows Undo for what was just completed (undo_completed) or deleted (undo_ids), or where to-dos went (moved),
  # for a few seconds; [] takes it away. A list on the page shows what moved to it: nothing to say.
  defp offer_undo(socket, moved: %{list_id: id} = moved) do
    if {:list, id} in [socket.assigns.view | socket.assigns.beside], do: offer_undo(socket, []), else: show_offer(socket, moved: moved)
  end

  defp offer_undo(socket, what), do: show_offer(socket, what)

  defp show_offer(socket, what) do
    timer = if Enum.any?(what, fn {_, ids} -> ids != [] end), do: make_ref()
    if timer, do: Process.send_after(self(), {:undo_over, timer}, Wx.Toast.seconds(:undo, "Undo") * 1000)
    socket |> assign(undo_completed: [], undo_ids: [], moved: nil, undo_timer: timer) |> assign(what)
  end

  defp move_selection(socket, [], _), do: {:noreply, socket}
  defp move_selection(socket, ids, index), do: {:noreply, push_patch(socket, to: app_path(socket, task: Enum.at(ids, index)))}

  defp folder_route("shared"), do: {Wx.SharedFolder, "shared_folders"}
  defp folder_route(_), do: {Wx.PrivateFolder, "private_folders"}

  # Removes each membership, then turns the invite link off; the first failure is what's shown.
  # Only for the owner (the button shows only to them; the server checks each removal too).
  defp stop_sharing(socket, memberships, target) do
    user = socket.assigns.current_user
    sidebar = socket.assigns.sidebar

    owner =
      case target do
        %{"list_id" => id} -> match?(%{role: "owner", status: "accepted"}, sidebar.mine[id])
        %{"shared_folder_id" => id} -> owns_folder?(sidebar, id)
      end

    if owner do
      # (Someone's agents go with them, so by its turn one may be gone already.)
      removed = for {schema, path, id} <- memberships, is_nil(Wx.Repo.get!(schema, id).deleted_at), do: Web.delete(user, schema, path, id)

      link =
        case invite_link(user, target) do
          %{id: id} -> [Web.api(user, "DELETE", "invite_links/#{id}")]
          _ -> []
        end

      write(socket, Enum.find(removed ++ link, {:ok, nil}, &match?({:error, _}, &1)))
    else
      write(socket, {:error, "Only the owner can stop sharing."})
    end
  end

  # Only the initiating client celebrates a successful action. The list row may be
  # removed in this very patch, so give it its exit transition before patching.
  # "Completed “Paint the door”", or how many (one that isn't in the rows any more has no title here).
  defp undo_sentence(verb, ids, tasks) do
    case for(t <- tasks, t.id in ids, do: t.title) do
      [] when length(ids) == 1 -> "#{verb} 1 to-do"
      [title] when length(ids) == 1 -> Wx.Toast.sentence(verb, [title])
      _ -> Wx.Toast.sentence(verb, ids)
    end
  end

  defp action_write(socket, {:ok, _} = result, id, action) when is_binary(action) do
    socket = if action == "complete", do: push_event(socket, "completing", %{id: id}, dispatch: :before), else: socket
    socket = if action != "star" and socket.assigns.sounds, do: push_event(socket, "sound", %{name: "complete"}), else: socket
    socket |> push_event("action-motion", %{id: id, action: action}) |> write(result)
  end

  defp action_write(socket, result, _, _), do: write(socket, result)

  # A search was saved (or not: then it stays as it's being changed).
  defp written(socket, {:ok, _} = done, then), do: socket |> assign(then) |> write(done)
  defp written(socket, {:error, _} = no, _then), do: write(socket, no)

  # A new search goes in the sidebar, open and ready to be named.
  defp save_new(socket, query) do
    title = query |> ItemQuery.describe(query_labels(socket.assigns.users, socket.assigns.lists)) |> String.slice(0, 60)

    case Web.add_saved_search(socket.assigns.current_user, title, query) do
      {:ok, id} -> {:noreply, socket |> assign(error: nil, renaming: id) |> push_patch(to: view_path({:saved, id}))}
      error -> write(socket, error)
    end
  end

  # What's typed now.
  defp query_type(socket, text) do
    {query, left} = Wx.QueryTyping.type(socket.assigns.query, text)
    look_for(socket, query, left)
  end

  # The open search looks for `query` now, with `text` in the field. A new search is its address.
  defp look_for(%{assigns: %{query: now}} = socket, now, text), do: assign(socket, query_text: text)

  defp look_for(socket, query, text) do
    socket = assign(socket, query_text: text, query: query)

    case socket.assigns.view do
      {:search, _} -> push_patch(socket, to: view_path({:search, ItemQuery.text(query)}), replace: true)
      {:smart, kind} -> socket |> assign(query_edit: ItemQuery.kept(query, kind)) |> load()
      _ -> socket |> assign(query_edit: query) |> load()
    end
  end

  # With pills and nothing typed it waits for a letter or ↓, so what the search finds isn't covered.
  defp offer(socket, asked \\ false) do
    %{query: query, query_text: text} = socket.assigns

    if asked or query.pills == [] or text != "" do
      socket = with_names(socket)
      offers = Wx.QueryWords.suggestions(text, query, socket.assigns.query_names)
      # The one Return takes: the first if it's surely meant, else none until ↓ or ↑ picks one.
      assign(socket, query_offers: offers, query_at: if(match?([%{sure: true} | _], offers), do: 0))
    else
      assign(socket, query_offers: nil, query_at: nil)
    end
  end

  defp with_names(%{assigns: %{query_names: nil}} = socket), do: assign(socket, query_names: Web.query_names(socket.assigns.current_user))
  defp with_names(socket), do: socket

  defp take(socket, offer) do
    {query, text} = Wx.QueryTyping.take(socket.assigns.query, offer)
    socket |> look_for(query, text) |> offer()
  end

  defp query_reply(socket), do: {:reply, %{text: socket.assigns.query_text}, socket}

  # The field is the browser's while it's typed in: told what's left in it.
  defp push_query_text(socket), do: push_event(socket, "query_text", %{id: socket.assigns.dom <> "query", text: socket.assigns.query_text})

  defp query_key(key, %{assigns: %{query_offers: offers, query_at: at, query: query}} = socket) do
    offers = offers || []
    chosen = at && Enum.at(offers, at)
    move = fn at -> socket |> assign(query_at: at) |> query_reply() end
    n = length(offers)

    case key do
      "ArrowDown" when n > 0 -> move.(if(at, do: rem(at + 1, n), else: 0))
      "ArrowUp" when n > 0 -> move.(if(at, do: rem(at + n - 1, n), else: n - 1))
      "ArrowDown" -> socket |> offer(true) |> query_reply()
      "Enter" when chosen != nil -> socket |> take(chosen) |> query_reply()
      "Enter" -> query_enter(socket)
      "Tab" when n > 0 -> socket |> take(chosen || hd(offers)) |> query_reply()
      "Backspace" when query.pills != [] -> socket |> look_for(remove_last(query, socket.assigns.view), socket.assigns.query_text) |> offer() |> query_reply()
      "Escape" when n > 0 -> socket |> assign(query_offers: nil, query_at: nil) |> query_reply()
      "Escape" -> {:reply, %{blur: true}, if(socket.assigns.editing && is_nil(socket.assigns.query_edit), do: socket |> assign(editing: nil) |> load(), else: socket)}
      _ -> query_reply(socket)
    end
  end

  # A pill written out needs no space after it.
  defp query_enter(%{assigns: %{query: query, query_text: text}} = socket) do
    case Wx.QueryTyping.enter(query, text, %{lists: [], people: [], tags: []}) do
      nil -> socket |> assign(query_offers: nil, query_at: nil) |> query_reply()
      {query, text} -> socket |> look_for(query, text) |> assign(query_offers: nil, query_at: nil) |> query_reply()
    end
  end

  defp remove_last(query, view) do
    last = List.last(query.pills)
    fixed = with({:smart, kind} <- view, do: ItemQuery.fixed(query, kind), else: (_ -> []))
    if last in fixed, do: query, else: ItemQuery.remove(query, last)
  end

  defp write(socket, {:ok, _}), do: {:noreply, socket |> assign(error: nil) |> push_event("written", %{ok: true}) |> load()}
  # A failed write changed nothing, but the browser may show what was clicked
  # (a checkbox, a select): a new epoch redraws those controls from state.
  defp write(socket, {:error, message}),
    do: {:noreply, socket |> assign(error: message, epoch: socket.assigns.epoch + 1) |> push_event("written", %{ok: false}) |> load()}

  # Typing on the page: my ops on the document as editing began, merged into
  # the stored page; the next save starts from what I wrote. A failed write
  # redraws the page from state.
  defp page_write(socket, edit, ops) do
    case Wx.Pages.write_from(socket.assigns.current_user, socket.assigns.task_id, edit.base, ops) do
      {:ok, next} ->
        blocks = if next, do: Wx.Automerge.page_blocks(next.body), else: []
        socket |> assign(page_edit: %{edit | base: next, blocks: blocks}) |> page_written({:ok, nil})

      {:error, message} ->
        socket |> assign(page_edit: nil) |> page_written({:error, message})
    end
  end

  # A write on the open item's page: as write/2, reloading only what hangs on the item.
  defp page_written(socket, {:ok, _}), do: {:noreply, socket |> assign(error: nil) |> push_event("written", %{ok: true}) |> load_detail()}

  defp page_written(socket, {:error, message}),
    do: {:noreply, socket |> assign(error: message, epoch: socket.assigns.epoch + 1) |> push_event("written", %{ok: false}) |> load()}

  # A change to the page's shape (a split, a block in or out): written like
  # typing, then the page redraws from state (a new epoch: the fields that
  # were typed in go) and the browser puts the caret back where it belongs.
  # `drawn: true` when the browser already drew the change itself (a subtask
  # made with "[] " or Return, assets/js/page.js), with the ids it sent: then
  # no new epoch, so the redraw patches what's there and the field being
  # typed in keeps its text and caret.
  defp page_restructure(socket, edit, ops, focus, opts \\ []) do
    case Wx.Pages.write_from(socket.assigns.current_user, socket.assigns.task_id, edit.base, ops) do
      {:ok, _next} ->
        epoch = if opts[:drawn], do: socket.assigns.epoch, else: socket.assigns.epoch + 1
        {:reply, focus_reply(focus), socket |> assign(page_edit: nil, error: nil, epoch: epoch) |> push_event("written", %{ok: true}) |> load_detail()}

      {:error, message} ->
        socket |> assign(page_edit: nil) |> write({:error, message})
    end
  end

  # An id the browser made for something it drew before the server wrote it (a UUID), else nil.
  defp client_id(id), do: if(Wx.UUIDv7.valid?(id), do: String.downcase(id))

  defp focus_reply(%{dom: dom, caret: caret}), do: %{focus: dom, caret: if(caret == :end, do: "end", else: caret)}
  defp focus_reply(_), do: %{}

  # Where editing began (or now, if a save comes without a focus first).
  defp page_edit(socket) do
    case socket.assigns.page_edit do
      %{task_id: id} = edit when id == socket.assigns.task_id -> edit
      _ -> begin_page(socket)
    end
  end

  defp begin_page(socket) do
    task_id = socket.assigns.task_id
    base = task_id && Wx.Pages.base(socket.assigns.current_user, task_id)
    %{task_id: task_id, base: base, blocks: if(base, do: Wx.Automerge.page_blocks(base.body), else: [])}
  end

  defp page_block(edit, id), do: Enum.find(edit.blocks, &(&1["id"] == id))

  # Writing in the end field: blocks for what's drawn above it that no block
  # places yet, then the new text block (the field's id). Nil when `block`
  # isn't the end field.
  defp end_ops(socket, edit, params, block, text) do
    if params["end"] in [true, "1"] and byte_size(block) in 1..64,
      do: [%{"op" => "append", "blocks" => placing(socket, edit) ++ [%{"id" => block, "kind" => "text", "text" => text}]}]
  end

  # Blocks for the children no block places, in the order they're drawn.
  defp placing(socket, edit) do
    children = hide_own_file(Wx.Pages.children(socket.assigns.current_user, socket.assigns.task_id), socket.assigns.detail && socket.assigns.detail.task)

    for %{"placed" => false, "kind" => kind, "id" => id} <- Wx.PageBlocks.draw(edit.blocks, children),
        do: Wx.PageBlocks.block(kind, id)
  end

  # The block that places a row, and the ops that place it first when no
  # block does (with every other child not placed yet, as the end does).
  defp place_row(socket, edit, kind, id) do
    case Wx.PageBlocks.blocks_for(edit.blocks, id) do
      [b | _] ->
        {b, []}

      [] ->
        placed = placing(socket, edit)

        case Wx.PageBlocks.blocks_for(placed, id) do
          [b | _] -> {b, [%{"op" => "append", "blocks" => placed}]}
          [] -> {nil, []}
        end
    end
    |> then(fn {b, ops} -> {b && b["kind"] == kind && b["id"], ops} end)
  end

  # A selection on the page as Wx.PageKeys has it: the page's lines (with
  # blocks for the children no block places yet, and `prep`, the ops that
  # place them), the children, and its two ends in order. Nil when its start
  # isn't on the page; an end that isn't (the end field, not written yet) is
  # the end of the page.
  defp page_range(socket, edit, from, to) do
    children = hide_own_file(Wx.Pages.children(socket.assigns.current_user, socket.assigns.task_id), socket.assigns.detail && socket.assigns.detail.task)
    placed = placing(socket, edit)
    prep = if placed == [], do: [], else: [%{"op" => "append", "blocks" => placed}]
    lines = Wx.PageKeys.lines(edit.blocks ++ placed, children)
    last = length(lines) - 1
    finish = if last >= 0, do: {last, Wx.PageKeys.line_length(Enum.at(lines, last))}

    case {range_point(lines, from), range_point(lines, to) || finish} do
      {a, b} when is_tuple(a) and is_tuple(b) -> {lines, prep, children, min(a, b), max(a, b)}
      _ -> nil
    end
  end

  defp range_point(lines, %{"kind" => kind, "id" => id, "offset" => offset}) when is_binary(id) and is_integer(offset) do
    id = String.downcase(id)
    same = &(is_binary(&1) and String.downcase(&1) == id)

    case kind do
      "text" ->
        Wx.PageKeys.caret(lines, id, offset) || Enum.find_value(lines, &(same.(&1.block) && Wx.PageKeys.caret(lines, &1.block, offset)))

      "divider" ->
        lines |> Enum.find_index(&(&1.kind == "divider" and same.(&1.block))) |> range_at(lines, offset)

      kind when kind in ~w(subtask link file) ->
        lines |> Enum.find_index(&(&1.kind == kind and same.(&1.ref))) |> range_at(lines, offset)

      _ ->
        nil
    end
  end

  defp range_point(_lines, _point), do: nil

  defp range_at(nil, _lines, _offset), do: nil
  defp range_at(i, lines, offset), do: {i, offset |> max(0) |> min(Wx.PageKeys.line_length(Enum.at(lines, i)))}

  # The ops that make the page's blocks `new` from `old`: words changed (with
  # the marks the new words have), styles, blocks gone (writing first, so the
  # writing a removed object leaves side by side joins as WxCore's rule
  # joins it), and a block made (an emptied page's first line).
  defp range_ops(old, new) do
    old_ids = MapSet.new(old, & &1["id"])
    new_ids = MapSet.new(new, & &1["id"])
    by_id = Map.new(old, &{&1["id"], &1})

    changed =
      for %{"kind" => "text", "id" => id} = b <- new, was = by_id[id], was do
        words = if was["text"] != b["text"], do: [%{"op" => "set_text", "block" => id, "text" => b["text"]}], else: []
        style = if was["style"] != b["style"], do: [%{"op" => "set_style", "block" => id, "style" => b["style"]}], else: []

        marks =
          if words == [],
            do: [],
            else: for(m <- b["marks"] || [], do: %{"op" => "mark", "block" => id, "name" => m["name"], "start" => m["start"], "end" => m["end"], "on" => true})

        words ++ style ++ marks
      end

    {gone_text, gone_other} = old |> Enum.reject(&MapSet.member?(new_ids, &1["id"])) |> Enum.split_with(&(&1["kind"] == "text"))
    removes = for b <- gone_text ++ gone_other, do: %{"op" => "remove", "block" => b["id"]}

    {made, _} =
      Enum.flat_map_reduce(new, nil, fn b, prev ->
        if MapSet.member?(old_ids, b["id"]),
          do: {[], b["id"]},
          else: {[%{"op" => "insert", "after" => prev, "block" => b}], b["id"]}
      end)

    List.flatten(changed) ++ removes ++ made
  end

  # The rows a selection took off the page are deleted (undoably), and the
  # subtasks whose titles it cut are renamed.
  defp range_rows(socket, old, new) do
    user = socket.assigns.current_user
    titles = Map.new(for %{kind: "subtask", ref: ref, text: t} <- old, do: {String.downcase(ref), t})

    for %{kind: "subtask", ref: ref, text: t} <- new, titles[String.downcase(ref)] not in [nil, t], String.trim(t) != "",
        do: rename_subtask_now(socket, ref, t)

    Enum.reduce_while(Wx.PageKeys.removed_rows(old, new), :ok, fn {kind, id}, :ok ->
      {schema, path} = row_api(kind)

      case Web.delete(user, schema, path, id) do
        {:ok, _} -> {:cont, :ok}
        {:error, message} -> {:halt, {:error, message}}
        _ -> {:halt, {:error, "Couldn't delete everything selected."}}
      end
    end)
  end

  # Where the caret goes after a change to a selection: a text block's field, or a subtask's title.
  defp range_focus(lines, {l, o} = caret) do
    case Enum.at(lines, l) do
      %{kind: "text"} ->
        {block, offset} = Wx.PageKeys.offset(lines, caret)
        %{dom: "page-text-" <> block, caret: offset}

      %{kind: "subtask", ref: ref} ->
        %{dom: "page-sub-title-" <> ref, caret: o}

      _ ->
        nil
    end
  end

  # What a line turns into (`page_line`): `{:ok, block, focus}`, nil if it can't.
  defp page_line_block(socket, edit, block, raw, "subtask", params) do
    if Regex.match?(~r/^\s*(?:-\s*)?(?:\[( |x|X)?\])?\s*$/u, raw) do
      # No title yet ("[] " on an empty line, / ▸ Subtask): its block at once,
      # the caret in its title; its row is made when it gets one.
      id = client_id(params["row"]) || Web.new_id()
      {:ok, Map.put(Wx.PageBlocks.block("subtask", id), "pending", true), %{dom: "page-sub-title-" <> id, caret: :end}}
    else
      page_line_subtask(socket, edit, block, raw, params)
    end
  end

  defp page_line_block(_socket, _edit, _block, raw, style, _params) when style in ~w(heading subheading bullet number quote) do
    rest = Regex.replace(~r/^\s*(?:##?|[-*]|\d+\.|>)\s/, raw, "", global: false)
    rest = if style in ~w(bullet number), do: rest, else: Wx.PageBlocks.flat(rest)
    made = %{"id" => Web.new_id(), "kind" => "text", "text" => rest, "style" => style}
    {:ok, made, %{dom: "page-text-" <> made["id"], caret: 0}}
  end

  defp page_line_block(_socket, _edit, _block, _raw, "divider", _params), do: {:ok, %{"id" => Web.new_id(), "kind" => "divider"}, nil}

  defp page_line_block(socket, _edit, _block, raw, "link", params) do
    task_id = socket.assigns.task_id

    case page_url(params["url"] || raw) do
      nil ->
        nil

      url ->
        last = Wx.Repo.one(from l in Wx.Link, where: l.task_id == ^task_id and is_nil(l.deleted_at), select: max(l.position))
        id = Web.new_id()

        with {:ok, _} <- Web.api(socket.assigns.current_user, "POST", "links", %{"id" => id, "task_id" => task_id, "url" => url, "position" => Wx.FractionalIndex.key_between!(last, nil)}) do
          if String.starts_with?(url, ["http://", "https://"]) do
            Wx.LinkPreview.fetch_async(url, self())
            describe_links(socket.assigns.current_user, task_id, url)
          end

          {:ok, Wx.PageBlocks.block("link", id), nil}
        end
    end
  end

  defp page_line_block(_socket, _edit, _block, _raw, _to, _params), do: nil

  # Blocks inserted one after another, the first after `after` (nil: at the page's start).
  defp inserts(blocks, after_id) do
    {ops, _} = Enum.map_reduce(blocks, after_id, fn b, prev -> {%{"op" => "insert", "after" => prev, "block" => b}, b["id"]} end)
    ops
  end

  # The rows for pasted subtasks and links: subtasks where the page puts them (in order),
  # links after the others.
  defp paste_rows(socket, edit, block, rows) do
    user = socket.assigns.current_user
    task_id = socket.assigns.task_id
    {lo, hi} = page_subtask_bounds(task_id, edit, block)

    rows
    |> Enum.reduce_while({:ok, lo}, fn
      %{"kind" => "subtask", "id" => id, "title" => title, "completed" => completed}, {:ok, prev} ->
        position = Wx.FractionalIndex.key_between!(prev, hi)
        params = %{"id" => id, "task_id" => task_id, "title" => title, "completed" => completed, "position" => position}
        step(Web.api(user, "POST", "subtasks", params), position)

      %{"kind" => "link", "id" => id, "url" => url}, {:ok, prev} ->
        last = Wx.Repo.one(from l in Wx.Link, where: l.task_id == ^task_id and is_nil(l.deleted_at), select: max(l.position))
        made = Web.api(user, "POST", "links", %{"id" => id, "task_id" => task_id, "url" => url, "position" => Wx.FractionalIndex.key_between!(last, nil)})
        if match?({:ok, _}, made) and String.starts_with?(url, ["http://", "https://"]), do: Wx.LinkPreview.fetch_async(url, self())
        step(made, prev)
    end)
    |> case do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp step({:ok, _}, position), do: {:cont, {:ok, position}}
  defp step({:error, message}, _), do: {:halt, {:error, message}}

  defp page_line_subtask(socket, edit, block, raw, params) do
    with {title, completed} <- Wx.PageBlocks.subtask_line(raw) do
      id = client_id(params["row"]) || Web.new_id()
      position = page_subtask_position(socket.assigns.task_id, edit, block)
      params_ = %{"id" => id, "task_id" => socket.assigns.task_id, "title" => title, "completed" => completed, "position" => position}

      with {:ok, _} <- Web.api(socket.assigns.current_user, "POST", "subtasks", params_) do
        # Made as it was typed: carry on in its title. Made with Return: on the next line.
        focus = if params["focus"] == "row", do: %{dom: "page-sub-title-" <> id, caret: :end}
        {:ok, Wx.PageBlocks.block("subtask", id), focus}
      end
    end
  end

  defp title_pending(socket, id, "") do
    edit = page_edit(socket)

    case Wx.PageBlocks.blocks_for(edit.blocks, id) do
      [b | _] -> page_restructure(drop_pending(socket, id), edit, [%{"op" => "remove", "block" => b["id"]}], nil)
      [] -> {:noreply, drop_pending(socket, id)}
    end
  end

  defp title_pending(socket, id, title) do
    {result, socket} = make_pending(socket, id, title)
    write(socket, result)
  end

  defp rename_subtask(socket, id, title) do
    title = String.trim(title)

    base =
      case socket.assigns[:subtask_base] do
        {^id, base} -> base
        _ -> Wx.Repo.get(Wx.Subtask, id) |> then(&(&1 && &1.title))
      end

    socket = assign(socket, subtask_base: nil)

    if title == "" or base == nil or title == base do
      {:noreply, socket}
    else
      write(socket, Web.update(socket.assigns.current_user, Wx.Subtask, "subtasks", id, %{"title" => title}))
    end
  end

  # An address (or an email address) on its own, as a link's URL; else nil.
  defp page_url(text) do
    text = String.trim(text || "")

    cond do
      text == "" or String.contains?(text, [" ", "\t"]) -> nil
      Regex.match?(~r/^[^@\/:]+@[^@\/:]+\.[a-z]{2,}$/i, text) -> "mailto:" <> text
      Regex.match?(~r/^(https?|mailto):\S+$/i, text) -> text
      Regex.match?(~r/^[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}(\/\S*)?$/i, text) -> "https://" <> text
      true -> nil
    end
  end

  # A subtask back to text: a text block holding `title` in its place, then
  # the subtask goes (so it joins the writing around it), and its row too.
  defp page_unwrap(socket, id, title) do
    edit = page_edit(socket)

    case place_row(socket, edit, "subtask", id) do
      {block, prep} when is_binary(block) ->
        new_id = Web.new_id()
        blocks = edit.blocks ++ Enum.flat_map(prep, & &1["blocks"])
        focus = focus_after_remove(blocks, block, {new_id, title})
        ops = prep ++ [%{"op" => "insert", "after" => block, "block" => %{"id" => new_id, "kind" => "text", "text" => title}}, %{"op" => "remove", "block" => block}]

        if pending?(socket, id) do
          # Never made: nothing to delete.
          page_restructure(drop_pending(socket, id), edit, ops, focus)
        else
          case Web.delete(socket.assigns.current_user, Wx.Subtask, "subtasks", id) do
            {:ok, _} -> page_restructure(socket, edit, ops, focus)
            error -> write(socket, error)
          end
        end

      _ ->
        {:noreply, socket}
    end
  end

  # Where the caret goes when a block is removed (and the text blocks around
  # it join into the first): the end of the text before it (and past the
  # newline, when text follows), else the start of what follows. `inserted`
  # is `{id, text}` for a text block put in its place first.
  defp focus_after_remove(blocks, removed, inserted) do
    i = Enum.find_index(blocks, &(&1["id"] == removed))
    prev = i && i > 0 && Enum.at(blocks, i - 1)
    next = i && Enum.at(blocks, i + 1)

    following =
      case {inserted, next} do
        {{_id, text}, _} -> text
        {nil, %{"kind" => "text", "text" => text}} -> text
        _ -> nil
      end

    cond do
      is_nil(i) -> nil
      match?(%{"kind" => "text"}, prev) -> %{dom: "page-text-" <> prev["id"], caret: utf16_length(prev["text"]) + if(prev["text"] != "" and following not in [nil, ""], do: 1, else: 0)}
      inserted -> %{dom: "page-text-" <> elem(inserted, 0), caret: 0}
      match?(%{"kind" => "text"}, next) -> %{dom: "page-text-" <> next["id"], caret: 0}
      true -> nil
    end
  end

  # The browser counts a textarea's characters in UTF-16 code units.
  defp utf16_length(text), do: text |> :unicode.characters_to_binary(:utf8, {:utf16, :little}) |> byte_size() |> div(2)

  defp rename_subtask_now(socket, id, title) do
    case Wx.Repo.get(Wx.Subtask, id) do
      %Wx.Subtask{title: old} when old != title ->
        _ = Web.update(socket.assigns.current_user, Wx.Subtask, "subtasks", id, %{"title" => String.trim(title)})
        socket

      _ ->
        socket
    end
  end

  defp row_api("subtask"), do: {Wx.Subtask, "subtasks"}
  defp row_api("file"), do: {Wx.Attachment, "files"}
  defp row_api("link"), do: {Wx.Link, "links"}

  # After a row is deleted from its own ✕: its block goes too.
  defp unplace(result, socket, id) do
    with {:ok, _} <- result, task_id when is_binary(task_id) <- socket.assigns.task_id do
      _ = Wx.Pages.remove_row(socket.assigns.current_user, task_id, id)
    end

    result
  end

  # A subtask made on the page goes among the subtasks where the page puts it:
  # just after the last one drawn before its line, else just before the first
  # one drawn after it.
  defp page_subtask_position(task_id, edit, block) do
    {lo, hi} = page_subtask_bounds(task_id, edit, block)
    Wx.FractionalIndex.key_between!(lo, hi)
  end

  # The positions a subtask written at `block` goes between (nil: no end there).
  defp page_subtask_bounds(task_id, edit, block) do
    drawn = Wx.PageBlocks.draw(edit.blocks, Wx.Pages.children(task_id))
    at = Enum.find_index(drawn, &(&1["kind"] == "text" and &1["block"] == block)) || length(drawn)
    {before, rest} = Enum.split(drawn, at)
    ids = fn items -> for %{"kind" => "subtask", "id" => id} <- items, do: String.downcase(id) end
    order = Wx.Repo.all(from s in Wx.Subtask, where: s.task_id == ^task_id and is_nil(s.deleted_at), order_by: [s.position, s.id], select: {s.id, s.position})
    index = fn id -> Enum.find_index(order, fn {sid, _} -> String.downcase(sid) == id end) end
    position = fn i -> if i && i >= 0, do: elem(Enum.at(order, i) || {nil, nil}, 1) end

    case {ids.(before) |> List.last() |> then(&(&1 && index.(&1))), ids.(rest) |> List.first() |> then(&(&1 && index.(&1)))} do
      {i, _} when is_integer(i) -> {position.(i), position.(i + 1)}
      {nil, j} when is_integer(j) -> {position.(j - 1), position.(j)}
      _ -> {order |> List.last() |> then(&(&1 && elem(&1, 1))), nil}
    end
  end

  # What an item's page draws, assigned in load/1 (every kind opens as its
  # page; nil with nothing open): the items of Wx.PageBlocks.draw/2 with their
  # rows, links side by side as a grid, photos side by side as a grid. Each
  # field to write in knows the object drawn just before it (Backspace there
  # selects it). The end field's id (the text block its first save makes) is
  # made from the page's state, so a fresh load draws the same.
  defp page_view(user, %{task: task} = detail, _lists, pending) do
    page = Wx.Pages.for_task(user, task.id)
    blocks = Wx.Pages.blocks(page)
    detail = with_pending(detail, blocks, pending)
    children = hide_own_file(%{subtasks: detail.subtasks, files: detail.files, links: detail.links}, task)
    end_id = end_block_id(task.id, page)

    rows =
      for {kind, list} <- [{"subtask", detail.subtasks}, {"file", detail.files}, {"link", detail.links}],
          row <- list,
          into: %{},
          do: {{kind, String.downcase(row.id)}, row}

    drawn = Wx.PageBlocks.draw(blocks, children)
    last_text = drawn |> Enum.filter(&(&1["kind"] in ~w(text end))) |> List.last()
    hint = Wx.PageBlocks.hint?(drawn)

    {items, _prev} =
      Enum.map_reduce(drawn, nil, fn item, prev ->
        case item do
          %{"kind" => "text"} ->
            {{:text, %{id: item["block"], text: item["text"], style: item["style"], prev: prev, placeholder: hint and item == last_text}}, nil}

          %{"kind" => "end"} ->
            {{:end, %{id: end_id, prev: prev, placeholder: hint}}, nil}

          %{"kind" => "divider", "block" => block} ->
            {{:divider, block}, %{dom: "page-divider-" <> block, kind: "divider", id: block}}

          %{"kind" => kind, "id" => id} ->
            row = rows[{kind, String.downcase(id)}]
            {{:block, kind, row}, %{dom: page_dom(kind, row.id), kind: kind, id: row.id}}
        end
      end)

    # Copy Page as Markdown (WxCore's PageText.markdown): pasted on a page, the same blocks again.
    %{items: group_page_items(items), markdown: Wx.PageBlocks.markdown(blocks, children)}
  end

  defp page_view(_user, _detail, _lists, _pending), do: nil

  # Subtasks typed on the page without a title yet ("[] " on an empty line,
  # / ▸ Subtask, Return after a title): an untitled row for each one a block
  # of this page places, so it draws its box and title field at once. Its row
  # is made when it gets a title (a subtask needs one).
  defp with_pending(detail, blocks, pending) do
    have = MapSet.new(detail.subtasks, &String.downcase(&1.id))

    drafts =
      for %{"kind" => "subtask", "ref" => ref} <- blocks, is_binary(ref), id = String.downcase(ref),
          MapSet.member?(pending, id), not MapSet.member?(have, id),
          do: %Wx.Subtask{id: ref, task_id: detail.task.id, title: "", completed: false, position: "\x7F", revision: 0}

    %{detail | subtasks: detail.subtasks ++ drafts}
  end

  defp pending?(socket, id), do: is_binary(id) and MapSet.member?(socket.assigns[:page_pending] || MapSet.new(), String.downcase(id))
  defp put_pending(socket, id), do: update(socket, :page_pending, &MapSet.put(&1 || MapSet.new(), String.downcase(id)))
  defp drop_pending(socket, id), do: update(socket, :page_pending, &MapSet.delete(&1 || MapSet.new(), String.downcase(id)))

  # A subtask typed without a title gets its row now it has one, among the
  # subtasks where its block is on the page.
  defp make_pending(socket, id, title) do
    edit = page_edit(socket)
    task_id = socket.assigns.task_id
    before = Enum.take_while(edit.blocks, &(&1["ref"] != id))
    after_ = edit.blocks |> Enum.drop(length(before) + 1)
    position = pending_position(task_id, before, after_)
    params = %{"id" => id, "task_id" => task_id, "title" => String.trim(title), "position" => position}
    {Web.api(socket.assigns.current_user, "POST", "subtasks", params), drop_pending(socket, id)}
  end

  # Just after the last subtask the page places before it, else just before the first after it.
  defp pending_position(task_id, before, after_) do
    children = Wx.Pages.children(task_id)
    placed = fn blocks -> for %{"kind" => "subtask", "placed" => true, "id" => id} <- Wx.PageBlocks.draw(blocks, children), do: String.downcase(id) end
    order = Wx.Repo.all(from s in Wx.Subtask, where: s.task_id == ^task_id and is_nil(s.deleted_at), order_by: [s.position, s.id], select: {s.id, s.position})
    index = fn id -> Enum.find_index(order, fn {sid, _} -> String.downcase(sid) == id end) end
    position = fn i -> if i && i >= 0, do: elem(Enum.at(order, i) || {nil, nil}, 1) end

    case {before |> placed.() |> List.last() |> then(&(&1 && index.(&1))), after_ |> placed.() |> List.first() |> then(&(&1 && index.(&1)))} do
      {i, _} when is_integer(i) -> Wx.FractionalIndex.key_between!(position.(i), position.(i + 1))
      {nil, j} when is_integer(j) -> Wx.FractionalIndex.key_between!(position.(j - 1), position.(j))
      _ -> Wx.FractionalIndex.key_between!(order |> List.last() |> then(&(&1 && elem(&1, 1))), nil)
    end
  end

  # A file item's file: the first of its files (by id, as every client picks
  # it). It shows above the page, so the page doesn't draw it again.
  # Where the open item's files are, the ones that have finished uploading (Download All).
  defp downloads(detail), do: for(%{state: "ready", id: id} <- detail.files, do: "/files/#{id}")

  defp own_file(%{task: %{kind: "file"}, files: [file | _]}), do: file
  defp own_file(_detail), do: nil

  defp hide_own_file(%{files: [_ | _] = files} = children, %{kind: "file"}),
    do: %{children | files: List.delete(files, Enum.min_by(files, & &1.id))}

  defp hide_own_file(children, _task), do: children

  # An id for the end field's text block, the same for the same page state
  # (a UUID from a hash of the to-do and the page's revision).
  defp end_block_id(task_id, page) do
    <<a::48, _::4, b::12, _::2, c::62, _::bits>> = :crypto.hash(:sha256, "#{task_id}:#{page && page.id}:#{page && page.revision}")
    hex = Base.encode16(<<a::48, 8::4, b::12, 2::2, c::62>>, case: :lower)
    Enum.join([binary_part(hex, 0, 8), binary_part(hex, 8, 4), binary_part(hex, 12, 4), binary_part(hex, 16, 4), binary_part(hex, 20, 12)], "-")
  end

  def page_dom("subtask", id), do: "page-sub-" <> id
  def page_dom("file", id), do: "page-file-" <> id
  def page_dom("link", id), do: "page-link-" <> id

  # Links next to each other draw as a grid of previews, photos next to each other as a grid of pictures.
  defp group_page_items(items) do
    items
    |> Enum.chunk_by(fn
      {:block, "link", _} -> :links
      {:block, "file", row} -> if photo?(row), do: :photos, else: make_ref()
      _ -> make_ref()
    end)
    |> Enum.flat_map(fn
      [{:block, "link", _} | _] = links when length(links) > 1 -> [{:grid, "links", links}]
      [{:block, "file", _} | _] = photos when length(photos) > 1 -> [{:grid, "photos", photos}]
      items -> items
    end)
  end

  defp photo?(row), do: String.starts_with?(row.content_type || "", "image/") and row.state == "ready"

  # Choosing a theme keeps the font on screen (Wx.Theme.settings_to_choose).
  defp choose_theme(user, name) do
    Wx.Theme.settings_to_choose(Web.setting(user, "theme", nil), Web.setting(user, "font", nil), name)
    |> Enum.reduce_while({:ok, nil}, fn {k, v}, _ ->
      case Web.set_setting(user, k, v) do
        {:error, _} = e -> {:halt, e}
        ok -> {:cont, ok}
      end
    end)
  end

  # The browser's zone becomes the synced time_zone setting (the server's
  # "today" for MCP and repeats), only when it differs: no revision churn.
  # A zone the database doesn't know is left alone.
  @doc false
  def save_time_zone(user, zone) when is_binary(zone) and zone != "" do
    if zone != Web.setting(user, "time_zone", "") and match?({:ok, _}, DateTime.shift_zone(DateTime.utc_now(), zone)) do
      Web.set_setting(user, "time_zone", zone)
    end

    :ok
  end

  def save_time_zone(_user, _zone), do: :ok

  # ── Files: the browser uploads straight to storage (a signed URL) ─────────

  defp presign_upload(entry, socket) do
    params = %{"id" => Web.new_id(), "task_id" => socket.assigns.task_id, "name" => entry.client_name, "content_type" => entry.client_type || "application/octet-stream", "byte_size" => entry.client_size}

    case Wx.Api.Router.request("POST", "files", params, socket.assigns.current_user) do
      {:ok, %{upload_url: url, object: file}} -> {:ok, %{uploader: "Storage", url: url, file_id: file.id}, socket}
      {:error, _, body} -> {:error, %{reason: body[:message] || "That file couldn't be added."}, assign(socket, error: body[:message])}
    end
  end

  defp presign_item_upload(entry, socket) do
    user = socket.assigns.current_user
    task_id = Web.new_id()
    task = %{"id" => task_id, "list_id" => list_for_new(socket), "title" => entry.client_name, "kind" => "file"}
    file = %{"id" => Web.new_id(), "task_id" => task_id, "name" => entry.client_name, "content_type" => entry.client_type || "application/octet-stream", "byte_size" => entry.client_size}

    with {:ok, _} <- Web.api(user, "POST", "tasks", task),
         {:ok, %{upload_url: url, object: f}} <- Wx.Api.Router.request("POST", "files", file, user) do
      {:ok, %{uploader: "Storage", url: url, file_id: f.id}, socket}
    else
      {:error, _, body} -> {:error, %{reason: body[:message] || "That file couldn't be added."}, assign(socket, error: body[:message])}
      {:error, _} -> {:error, %{reason: "That file couldn't be added."}, socket}
    end
  end

  defp item_upload_progress(:item_file, entry, socket) do
    if entry.done? do
      file_id = consume_uploaded_entry(socket, entry, fn %{file_id: id} -> {:ok, id} end)
      write(socket, Web.update(socket.assigns.current_user, Wx.Attachment, "files", file_id, %{"state" => "ready"}))
    else
      {:noreply, socket}
    end
  end

  defp upload_progress(:file, entry, socket) do
    if entry.done? do
      file_id = consume_uploaded_entry(socket, entry, fn %{file_id: id} -> {:ok, id} end)
      write(socket, Web.update(socket.assigns.current_user, Wx.Attachment, "files", file_id, %{"state" => "ready"}))
    else
      {:noreply, socket}
    end
  end

  # ── Helpers ──────────────────────────────────────────────────────────────

  # This page is a copy of the list that's open: tracked on the list's topic
  # with the item it has open (Wx.Presence), so others see it.
  defp track_presence(socket) do
    if connected?(socket) do
      user_id = socket.assigns.current_user.id
      old = socket.assigns.presence_topic
      # Only on a list this person can read: a page opened on any list's id (a non-member's)
      # mustn't show them "here" to its members. Checked when the list changes.
      topic = case socket.assigns.view do
        {:list, id} -> if(Wx.Presence.topic(id) == old or Wx.Sync.Reads.readable_list?(socket.assigns.current_user, id), do: Wx.Presence.topic(id))
        _ -> nil
      end
      meta = %{open: socket.assigns.row_task || nil, idle: socket.assigns[:idle] == true}

      cond do
        topic == old and topic != nil -> Wx.Presence.update(self(), topic, user_id, meta)
        true ->
          if old, do: (Wx.Presence.untrack(self(), old, user_id); Phoenix.PubSub.unsubscribe(Wx.PubSub, old))
          if topic, do: (Phoenix.PubSub.subscribe(Wx.PubSub, topic); Wx.Presence.track(self(), topic, user_id, meta))
      end

      assign(socket, presence_topic: topic)
    else
      socket
    end
  end

  # The list's people in the header (not me): here and active first (a green
  # ring), then here but idle (a yellow ring), then the rest; four at most. Where
  # they open the chat, all of them: its button says how many more there are.
  defp header_people(%{view: {:list, id}, invitation: nil, present: present, chat_people: people}, user) do
    here = Map.new(present, &{&1.user_id, if(&1.idle, do: :idle, else: :active)})
    rank = %{active: 0, idle: 1, nil: 2}

    # (Where there's a chat, a shared folder's people too: they open it.)
    others = people || for(m <- members(user, id), m.status == "accepted", m.user_id != user.id, do: m.user_id)

    sorted = for(id <- others, do: %{user_id: id, state: here[id]}) |> Enum.sort_by(&{rank[&1.state], &1.user_id})
    if people, do: sorted, else: Enum.take(sorted, 4)
  end

  defp header_people(_assigns, _user), do: []

  # Who has each to-do open and since when (Wx.PresenceTimeline): the rows' capsules animate from it.
  defp track_here(socket) do
    now = here_now()
    list_id = with "list:" <> id <- socket.assigns.presence_topic, do: id
    here = Wx.PresenceTimeline.update(socket.assigns.here, socket.assigns.present, list_id, now)
    if here == socket.assigns.here, do: socket, else: socket |> assign(here: here, here_now: now) |> schedule_here_prune()
  end

  defp schedule_here_prune(socket) do
    if connected?(socket) do
      case Wx.PresenceTimeline.next_prune(socket.assigns.here) do
        nil -> socket
        at -> (Process.send_after(self(), :prune_here, max(round((at - here_now()) * 1000), 0) + 5); socket)
      end
    else
      socket
    end
  end

  defp here_now, do: System.os_time(:millisecond) / 1000

  # Everyone else with the list open (not me: my other copies don't count).
  defp present(nil, _user), do: []
  defp present("list:" <> list_id, user), do: Enum.reject(Wx.Presence.summary(list_id), &(&1.user_id == user.id))

  defp names(users), do: Map.new(users, fn {id, u} -> {id, u.name} end)

  # ⌘K: commands and search in one field (fixtures/command_bar.json and
  # command_search.json, shared with WxCore): nothing typed, the selection's main
  # commands, Add to and Go to; typed, commands, lists, items, "Show all results"
  # and the quick add row; inside a drill-in, its choices.
  defp command_matches(%{cmd_open: true} = assigns, detail, lists, sidebar, user) do
    selected = detail && detail.task
    # The list in use, when several are open.
    view = active(assigns)
    sound_on = Web.setting(user, "sounds", "true") == "true"

    here =
      case view do
        {:list, id} -> "list:" <> id
        {:smart, kind} -> "smart:" <> kind
        _ -> nil
      end

    context = %{selected: selected, lists: lists, groups: Wx.ListGroups.groups(sidebar), themes: Wx.Theme.names(), sound_on: sound_on, sidebar_hidden: assigns.sidebar_hidden, here: here,
      appearance: Web.setting(user, "appearance", Wx.Theme.default_appearance(Web.setting(user, "theme", nil))), font: Web.setting(user, "font", "theme")}
    share = can_share?(%{view: view, lists: Map.new(lists, &{&1.id, &1})})
    commands = Wx.CommandBar.commands(context) ++ Wx.CommandBar.web_commands(if(view == assigns.view, do: assigns.show_completed, else: assigns.panes[view] && assigns.panes[view].state[:show_completed]) == true, share)
    q = String.trim(assigns.cmd_query)
    searching = q != "" and not String.starts_with?(q, ">") and assigns.cmd_drill == nil
    titles = Map.new(lists, &{&1.id, if(&1.is_inbox, do: "Inbox", else: &1.title)})

    hits =
      if searching do
        user |> Web.search_tasks(q) |> Enum.take(9)
        |> Enum.map(&%{task_id: &1.id, title: &1.title, list_id: &1.list_id, kind: &1.kind, list_title: titles[&1.list_id] || ""})
      else
        []
      end

    if drill = assigns.cmd_drill do
      sections = Wx.CommandBar.drill_sections(drill, q, context)
      {Enum.flat_map(sections, &elem(&1, 2)), sections}
    else
      results = Wx.CommandBar.results(assigns.cmd_query, commands, Wx.CommandBar.defaults(context), Enum.map(lists, &{&1.id, titles[&1.id]}), hits)
      {results, for({title, rows} <- Wx.CommandBar.sections(assigns.cmd_query, results, [], context), do: {title, false, rows})}
    end
  end

  defp command_matches(_assigns, _detail, _lists, _sidebar, _user), do: {[], []}

  # ⌘K's quick add: the add field's add, its dates read from the words, to `list_id` (nil: where the add field adds).
  @doc false
  def quick_add(socket, text, list_id) do
    {:noreply, socket} = handle_event("add", %{"title" => text}, assign(socket, cmd_reading: true, cmd_list: list_id))
    {:noreply, assign(socket, cmd_reading: false, cmd_list: nil)}
  end

  # Each section with the index of its first row.
  defp cmd_numbered(sections) do
    {out, _} = Enum.map_reduce(sections, 0, fn {title, folder?, rows}, n -> {{title, folder?, rows, n}, n + length(rows)} end)
    out
  end

  # A ⌘K row: its icon, its words, and what's at its end: keys ({:keys, "⌘↩"}) or words.
  defp cmd_parts({:command, {id, label, _glyph, hint}}, done), do: {cmd_icon(id, done), label, {:keys, if(id == "new-todo", do: "N", else: hint)}}
  defp cmd_parts({:list, _id, title}, _), do: {"icon-list-bullet", title, "List"}
  defp cmd_parts({:item, hit}, _), do: {item_icon(hit.kind), hit.title, hit.list_title}
  defp cmd_parts({:show_all, q}, _), do: {"icon-magnifyingglass", "Show all results for “#{q}”", ""}
  defp cmd_parts({:add, q}, _), do: {"icon-plus", "Add “#{q}”", {:keys, "⌥↩ other list"}}

  defp item_icon("page"), do: "icon-doc-plaintext"
  defp item_icon("link"), do: "icon-link"
  defp item_icon("file"), do: "icon-doc"
  defp item_icon(_), do: "icon-square"

  # Each command's icon, the same as the apps' (WxCore CommandBar.symbol).
  @cmd_icons %{
    "new-todo" => "icon-plus", "new-page" => "icon-doc-plaintext", "add-link" => "icon-link", "add-link-clipboard" => "icon-doc-on-doc",
    "add-file" => "icon-paperclip", "new-list" => "icon-list-bullet", "new-folder" => "icon-folder",
    "go:inbox" => "icon-tray", "go:today" => "icon-calendar-today", "go:starred" => "icon-star", "go:assigned" => "icon-person",
    "go:tomorrow" => "icon-calendar-tomorrow", "go:all" => "icon-infinity", "go:completed" => "icon-xmark-square",
    "drill:due" => "icon-calendar", "drill:move" => "icon-arrow-right", "drill:theme" => "icon-themes", "drill:font" => "icon-textformat-size",
    "drill:appearance" => "icon-circle-lefthalf-filled", "appearance:light" => "icon-hero-sun-micro", "appearance:dark" => "icon-hero-moon-micro",
    "star" => "icon-star", "quicklook" => "icon-eye", "rename" => "icon-character-cursor-ibeam", "delete" => "icon-trash",
    "due-today" => "icon-calendar", "due-tomorrow" => "icon-calendar", "due-next-week" => "icon-calendar", "due-pick" => "icon-calendar", "due-none" => "icon-calendar",
    "totodo" => "icon-xmark-square", "link" => "icon-link", "indent" => "icon-arrow-right-to-line",
    "sound" => "icon-speaker-wave-2", "completed" => "icon-checkmark", "settings" => "icon-gearshape", "sidebar" => "icon-sidebar-left"
  }

  defp cmd_icon("complete", true), do: "icon-square"
  defp cmd_icon("complete", _), do: "icon-checkmark"
  defp cmd_icon("move:" <> _, _), do: "icon-arrow-right"
  defp cmd_icon("theme:" <> _, _), do: "icon-themes"
  defp cmd_icon("addto:" <> _, _), do: "icon-list-bullet"
  defp cmd_icon("font:" <> _, _), do: "icon-textformat-size"
  defp cmd_icon("appearance:" <> way, _) when way not in ~w(light dark), do: "icon-circle-lefthalf-filled"
  defp cmd_icon(id, _), do: Map.get(@cmd_icons, id, "icon-command")

  # The keys and marks we have a drawing for (WxIcon.key in the apps).
  @key_icons %{
    "⌘" => "icon-command-16", "⇧" => "icon-shift-16", "⌥" => "icon-option-16", "⌃" => "icon-control-16", "↩" => "icon-return-16", "⌫" => "icon-delete-left-16",
    "↑" => "icon-arrow-up", "↓" => "icon-arrow-down", "›" => "icon-chevron-right-16", "✓" => "icon-checkmark"
  }

  attr :words, :string, required: true

  @doc "A shortcut's words with its keys (⌘ ⇧ ⌥ ⌃ ↩ ⌫ ↑ ↓) as our own icons; read out as they're written."
  def keys(assigns) do
    parts = for part <- Regex.split(~r/[⌘⇧⌥⌃↩⌫↑↓›✓]/u, assigns.words, include_captures: true, trim: true), do: {part, @key_icons[part]}
    assigns = assign(assigns, parts: parts)

    ~H"""
    <span class="wx-keys" role="img" aria-label={@words}><%= for {part, icon} <- @parts do %><.icon :if={icon} name={icon} /><span :if={!icon}>{part}</span><% end %></span>
    """
  end

  # What ⌘K does to a list, for the pane of the one in use; nil when that's the first list.
  defp in_active(socket, message), do: in_list(socket, active(socket.assigns), message)

  defp in_list(socket, view, message) do
    with %{pid: pid} <- socket.assigns.panes[view] do
      send(pid, message)
      {:noreply, load(socket)}
    end
  end

  @doc false
  def run_command(id, socket) do
    user = socket.assigns.current_user
    task = socket.assigns.detail && socket.assigns.detail.task
    today = socket.assigns.today

    case {id, task} do
      {"complete", %{id: t}} -> handle_event("toggle_complete", %{"id" => t}, socket)
      {"star", %{id: t}} -> handle_event("toggle_star", %{"id" => t}, socket)
      {"quicklook", %{id: t}} -> quick_look(socket, t)
      {"rename", _} -> {:noreply, push_event(socket, "focus", %{selector: ".wx-title-input"})}
      {"due-today", %{}} -> handle_event("set_due", %{"due" => Date.to_iso8601(today)}, socket)
      {"due-tomorrow", %{}} -> handle_event("set_due", %{"due" => Date.to_iso8601(Date.add(today, 1))}, socket)
      {"due-none", %{}} -> handle_event("set_due", %{"due" => ""}, socket)
      {"due-next-week", %{}} -> handle_event("set_due", %{"due" => Date.to_iso8601(Date.add(today, 7))}, socket)
      {"due-pick", _} -> {:noreply, push_event(socket, "focus", %{selector: ".wx-detail input[type=date]"})}
      {"add-link", _} -> {:noreply, push_event(socket, "focus", %{selector: "##{socket.assigns.dom}add-form input[name=title]"})}
      {"add-file", _} -> {:noreply, push_event(socket, "click", %{selector: "##{socket.assigns.dom}item-upload .wx-file-input"})}
      {"totodo", %{id: t}} -> handle_event("turn_into_todo", %{"id" => t}, socket)
      {"link", _} -> {:noreply, push_event(socket, "focus", %{selector: "form[id^=link-item] select"})}
      {"indent", %{id: t}} -> handle_event("nest_task", %{"id" => t}, socket)
      {"move:" <> list_id, %{}} -> handle_event("move_task", %{"list_id" => list_id}, socket)
      {"delete", %{id: t}} -> delete_tasks(socket, [t])
      {"new-page", _} ->
        params = %{"id" => Web.new_id(), "list_id" => list_for_new(socket), "title" => "Untitled page", "kind" => "page"}
        write(socket, Web.api(user, "POST", "tasks", params))
      {"new-todo", _} -> {:noreply, push_event(socket, "focus", %{selector: "##{socket.assigns.dom}add-form input[name=title]"})}
      {"new-list", _} -> {:noreply, push_event(socket, "focus", %{selector: "#new-list-form input"})}
      {"new-folder", _} -> {:noreply, push_event(socket, "focus", %{selector: "#new-folder-form input[name=title]"})}
      {"go:inbox", _} -> {:noreply, push_patch(socket, to: if(inbox = socket.assigns.sidebar.inbox, do: "/app/lists/#{elem(inbox, 0).id}", else: "/app"))}
      {"go:" <> kind, _} -> {:noreply, push_patch(socket, to: "/app/smart/#{kind}")}
      {"completed", _} -> {:noreply, assign(socket, show_completed: not socket.assigns.show_completed)}
      {"share", _} -> handle_event("open_sharing", %{}, socket)
      {"rename-list", _} -> handle_event("start_rename_list", %{}, socket)
      {"activity", _} -> handle_event("open_activity", %{}, socket)
      {"settings", _} -> {:noreply, push_patch(socket, to: "/app/settings")}
      {"sidebar", _} -> {:noreply, assign(socket, sidebar_hidden: not socket.assigns.sidebar_hidden)}
      {"help", _} -> {:noreply, assign(socket, help_open: true)}
      {"sound", _} -> write(socket, Web.set_setting(user, "sounds", if(Web.setting(user, "sounds", "true") == "true", do: "false", else: "true")))
      {"theme:" <> name, _} -> write(socket, choose_theme(user, name))
      # Mode and font: the setting Settings ▸ Appearance writes.
      {"appearance:" <> mode, _} -> write(socket, Web.set_setting(user, "appearance", mode))
      {"font:" <> font, _} -> write(socket, Web.set_setting(user, "font", font))
      _ -> {:noreply, load(socket)}
    end
  end

  # Quick Look on the web: the item's first file, in a new tab.
  defp quick_look(socket, _task_id) do
    case socket.assigns.detail && socket.assigns.detail.files do
      [f | _] -> {:noreply, push_event(socket, "open", %{url: "/files/#{f.id}"})}
      _ -> {:noreply, load(socket)}
    end
  end

  # The live invite link (nil if none), or :none when the user isn't an owner.
  defp invite_link(user, target) do
    case Wx.InviteLinks.get(user, target) do
      {:ok, link} -> link && Wx.InviteLinks.json(link)
      _ -> :none
    end
  end

  # The link search's other lists, in order, each with its items.
  defp other_list_groups(items) do
    items
    |> Enum.filter(&elem(&1, 1))
    |> Enum.chunk_by(&elem(&1, 1).id)
    |> Enum.map(fn [{_, list} | _] = chunk -> {list, Enum.map(chunk, &elem(&1, 0))} end)
  end

  # A link with no title yet takes the page's, once it's known.
  defp describe_links(user, task_id, url) do
    with %{} = preview <- Wx.LinkPreview.cached(url),
         title when is_binary(title) and title != "" <- Map.get(preview, :title) do
      for l <- Wx.Repo.all(from l in Wx.Link, where: l.task_id == ^task_id and l.url == ^url and is_nil(l.title) and is_nil(l.deleted_at)) do
        params = %{"revision" => l.revision, "title" => title, "description" => Map.get(preview, :description), "image_url" => Map.get(preview, :image),
                   "site_name" => URI.parse(url).host |> to_string() |> String.replace_prefix("www.", "")}
        Web.api(user, "PUT", "links/#{l.id}", params)
      end
    end

    :ok
  end

  defp link_mark("message:" <> _), do: "✉"
  defp link_mark("mailto:" <> _), do: "@"
  defp link_mark(_), do: nil

  defp link_label(%{title: t}) when is_binary(t) and t != "", do: t
  defp link_label(%{url: "message:" <> _}), do: "Email"
  defp link_label(%{url: url}), do: url |> String.replace(~r{^(https?://|mailto:)}i, "") |> String.replace_prefix("www.", "") |> String.trim_trailing("/")

  defp link_place(%{url: "message:" <> _} = l), do: l.site_name || "Mail"
  defp link_place(%{url: url} = l), do: l.site_name || link_host(url)

  # The design's tinted tile: the file's type, or an arrow. A page has no tile: page_lines.
  defp tile_mark(%{kind: "page"} = assigns), do: ~H""
  defp tile_mark(%{kind: "file"} = assigns), do: ~H'{String.slice(@type || "FILE", 0, 4)}'
  defp tile_mark(%{kind: "link"} = assigns), do: ~H'<.icon name="icon-arrow-up-right" />'
  defp tile_mark(assigns), do: ~H'<.icon name="icon-square" />'

  # A web link row's mark: {:picture, url} for the page's image,
  # {:icon, url} for the site's icon, nil for the arrow (not known yet: asked for once, and the
  # rows redraw together when previews arrive).
  defp web_link?(task), do: task.kind == "link" and is_binary(task.url) and String.match?(task.url, ~r/^https?:\/\//i)

  defp link_mark_image(url) do
    case Wx.LinkPreview.cached(url) do
      nil ->
        Wx.LinkPreview.fetch_async(url, self())
        nil

      %{image: image} when is_binary(image) ->
        {:picture, image}

      %{} = preview ->
        if is_binary(preview[:icon]), do: {:icon, preview[:icon]}
    end
  end

  # The open link's preview: what's known now; fetched (once) when it isn't, and
  # the page redraws when it arrives. The same address draws the same preview.
  # A link's, and the address a link keeps after it's turned into a to-do or a page.
  defp link_preview(%{task: task}) do
    case preview_url(task) do
      nil -> nil
      url -> link_preview_for(url)
    end
  end

  defp link_preview(_), do: nil

  defp link_preview_for(url) do
    case Wx.LinkPreview.cached(url) do
      nil ->
        Wx.LinkPreview.fetch_async(url, self())
        nil

      preview ->
        preview
    end
  end

  # TaskRecord.previewAddress: any kind but a file item, with an address.
  defp preview_url(%{kind: kind, url: url}) when kind != "file" and is_binary(url) do
    case String.trim(url) do
      "" -> nil
      url -> url
    end
  end

  defp preview_url(_), do: nil

  defp link_host(url) do
    case URI.parse(url) do
      %URI{host: host} when is_binary(host) -> String.replace_prefix(host, "www.", "")
      _ -> url
    end
  end

  # Only http(s) links open (never javascript: or data:).
  defp safe_url(url), do: if(String.starts_with?(url, ["http://", "https://"]), do: url, else: "#")


  defp current_list_id(%{assigns: %{view: {:list, id}}}), do: id
  defp current_list_id(_), do: nil

  defp list_for_new(%{assigns: %{cmd_list: id}}) when is_binary(id), do: id
  defp list_for_new(%{assigns: %{view: {:list, id}}}), do: id
  defp list_for_new(socket), do: socket.assigns.sidebar.inbox && elem(socket.assigns.sidebar.inbox, 0).id

  defp view_path({:list, id}), do: "/app/lists/#{id}"
  defp view_path({:smart, kind}), do: "/app/smart/#{kind}"
  defp view_path({:trash, _}), do: "/app/smart/trash"
  defp view_path({:search, ""}), do: "/app/search"
  defp view_path({:search, q}), do: "/app/search?" <> URI.encode_query(%{q: q})
  defp view_path({:saved, id}), do: "/app/saved/#{id}"

  @doc """
  What a phone shows, one at a time: the open to-do, the lists (`/app`), or a list
  (a smart list and a search too). A to-do that's gone shows its list.
  """
  def screen(_home, detail) when detail != nil, do: "detail"
  def screen(true, _detail), do: "home"
  def screen(_home, _detail), do: "list"

  # Here, with this to-do of the first list open (nil: none). The chat stays as it is.
  defp app_path(socket, task: task), do: address(views(socket.assigns), task, 0, socket.assigns.chat_at)

  # Here, with the chat of the list at `chat` open (nil: none).
  defp open_chat(socket, chat, opts \\ []) do
    %{task_id: task, at: at} = socket.assigns
    push_patch(socket, [to: address(views(socket.assigns), task, at, chat)] ++ opts)
  end

  defp blank(""), do: nil
  defp blank(v), do: v

  defp local_today(socket), do: DateTime.utc_now() |> DateTime.add(socket.assigns.tz_offset) |> DateTime.to_date() |> Date.to_iso8601()
  defp local_tomorrow(socket), do: socket |> local_date() |> Date.add(1) |> Date.to_iso8601()

  # A to-do added in Today is due today, in Tomorrow due tomorrow (so it stays where it was added).
  defp smart_due(socket, {:smart, "today"}), do: local_today(socket)
  defp smart_due(socket, {:smart, "tomorrow"}), do: local_tomorrow(socket)
  defp smart_due(_socket, _view), do: nil

  # The zone reminders keep their wall time in: the browser's, else the synced setting, else UTC.
  defp when_zone(user, zone) do
    Enum.find([zone, Web.setting(user, "time_zone", "")], "Etc/UTC", &Wx.ReminderRule.known_zone?/1)
  end

  defp when_shown_month(socket) do
    (socket.assigns.detail && socket.assigns.detail.task.due_date) || socket.assigns.today
  end

  defp parse_time(time) when is_binary(time) do
    case Time.from_iso8601(if String.length(time) == 5, do: time <> ":00", else: time) do
      {:ok, t} -> {:ok, %{t | microsecond: {0, 0}}}
      error -> error
    end
  end

  defp parse_time(_), do: :error

  # My reminder's day and time on the wall clock it was set in.
  defp local_date_of(r, socket), do: r |> when_local(socket.assigns.time_zone) |> elem(0)
  defp local_time_of(r, socket), do: r |> when_local(socket.assigns.time_zone) |> elem(1)

  # Writes my reminder (creating it if there's none). A time that has already
  # passed isn't scheduled silently: it's refused, and the popover says so.
  defp remind(socket, rule) do
    user = socket.assigns.current_user
    # An edit keeps the zone the reminder was set in (it's shown on that wall clock too);
    # a new one takes the viewer's.
    zone =
      case socket.assigns.detail.reminder do
        %{time_zone: z} when is_binary(z) -> if Wx.ReminderRule.known_zone?(z), do: z, else: socket.assigns.time_zone
        _ -> socket.assigns.time_zone
      end
    due = socket.assigns.detail.task.due_date

    at =
      case rule do
        %{mode: "relative"} when is_nil(due) -> nil
        %{mode: "relative", day_offset: n, local_time: t} -> Wx.ReminderRule.resolve(due, n, t, zone)
        %{mode: "fixed", date: d, local_time: t} -> Wx.ReminderRule.at(d, t, zone)
      end

    params = %{
      "mode" => rule.mode,
      "day_offset" => rule[:day_offset],
      "local_time" => if(rule.mode == "relative", do: rule.local_time |> Time.to_iso8601() |> String.slice(0, 5)),
      "time_zone" => zone,
      "remind_at" => at && DateTime.to_iso8601(at)
    }

    cond do
      is_nil(at) -> write(socket, {:error, "A reminder before the due date needs a due date."})
      # Said in the popover, under the fields, until the next reminder change.
      DateTime.compare(at, DateTime.utc_now()) == :lt -> {:noreply, assign(socket, when_problem: "That time has already passed. Pick a later one.")}
      r = socket.assigns.detail.reminder -> socket |> assign(when_problem: nil) |> write(Web.update(user, Wx.Reminder, "reminders", r.id, params))
      true -> socket |> assign(when_problem: nil) |> write(Web.api(user, "POST", "reminders", Map.merge(params, %{"id" => Web.new_id(), "task_id" => socket.assigns.task_id})))
    end
  end

  def due_label(nil, _today), do: nil

  def due_label(%Date{} = d, today) do
    case Date.diff(d, today) do
      0 -> "Today"
      1 -> "Tomorrow"
      -1 -> "Yesterday"
      n when n > 1 and n < 7 -> Calendar.strftime(d, "%A")
      _ -> Calendar.strftime(d, "%a %b %-d")
    end
  end

  def overdue?(%{due_date: %Date{} = d, completed: false}, today), do: Date.compare(d, today) == :lt
  def overdue?(_, _today), do: false

  # A UTC time in the user's time zone, for display.
  def local_time(%DateTime{} = at, offset), do: DateTime.add(at, offset)
  def local_time(%NaiveDateTime{} = at, offset), do: NaiveDateTime.add(at, offset)

  def name(users, id), do: (users[id] && users[id].name) || "Someone"

  # In a list with no agents: what Assign and typing @ offer (Wx.AgentOffers).
  defp agent_offers(_user, nil, _lists, _users), do: nil
  defp agent_offers(user, detail, lists, users), do: Wx.AgentOffers.for_list(user, lists[detail.task.list_id], Enum.map(detail.members, &users[&1.user_id]))

  defp chat_members(people), do: Enum.map(people || [], &%{user_id: &1})

  # Who a comment can @mention (auto-complete): the list's other members, as JSON.
  defp mention_names(detail, users, me) do
    detail.members
    |> Enum.reject(&(&1.user_id == me.id))
    |> Enum.map(&(users[&1.user_id] && users[&1.user_id].name))
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.uniq()
    |> Jason.encode!()
  end

  # For each agent's name offered there: whose it is (drawn dimmer after it) and what's said aloud.
  defp mention_owners(detail, users, me) do
    for m <- detail.members, m.user_id != me.id, member = Wx.MemberName.for_user(users, m.user_id), member.spoken != member.name, into: %{} do
      {member.name, %{owner: member.owner, spoken: member.spoken}}
    end
    |> Jason.encode!()
  end

  @doc "A list you can rename from its title: not the Inbox, not an unanswered invitation."
  def can_rename?(assigns) do
    case assigns.view do
      {:list, id} -> l = assigns.lists[id]; l && not l.is_inbox && is_nil(assigns.invitation)
      {:saved, _} -> true
      _ -> false
    end
  end

  def can_share?(assigns) do
    case assigns.view do
      {:list, id} -> l = assigns.lists[id]; l && not l.is_inbox && is_nil(l.shared_folder_id)
      _ -> false
    end
  end

  def members(user, list_id), do: Wx.Sync.Reads.memberships_for_list(user, list_id)

  # A sharing sheet: Wx.SharingSheet for a list or shared folder, its invite link
  # (nil, a map, or :none for someone who doesn't manage it), your agents not on it,
  # and Invite People's suggestions.
  defp share_view(user, {kind, id} = target, users) do
    memberships = if kind == :list, do: members(user, id), else: Wx.Sync.Reads.memberships_for_folder(user, id)
    key = if kind == :list, do: "list_id", else: "shared_folder_id"
    on = MapSet.new(memberships, & &1.user_id)
    agents_to_add = user |> Wx.Agents.list() |> Enum.reject(&MapSet.member?(on, &1.id))
    members = Enum.map(memberships, &Wx.SharingSheet.member(&1, users))
    sheet0 = Wx.SharingSheet.make(user.id, kind, members)
    link = if sheet0.manages_link, do: invite_link(user, %{key => id}), else: :none
    sheet = if is_map(link), do: Wx.SharingSheet.make(user.id, kind, members, has_link: true), else: sheet0

    # Invitations emailed to people with no account, not used yet (for those who can invite).
    waiting = with(true <- sheet.adding == :people, {:ok, list} <- Wx.InviteLinks.emailed(user, %{key => id}), do: list, else: (_ -> []))

    %{kind: kind, id: id, key: key, sheet: sheet, link: link, agents_to_add: agents_to_add, waiting: waiting,
      suggestions: if(sheet.adding == :people, do: Web.invite_suggestions(user, target), else: [])}
  end

  defp agent_name(users, id), do: (users[id] && users[id].name) || "Your agent"

  # Under To:, when an invitation didn't go out.
  defp invite_problem(who, "They're already in it."), do: "#{who} is already on it."
  defp invite_problem(who, message), do: "#{who}: #{message}"

  # Dragging within a group (Wx.GroupReorder), where the page's sections are in the order the
  # drag writes: a list in the shared order or mine, Today and Tomorrow, and the others by list.
  defp reorders_in_group?({:list, _}, sort, group_by), do: Wx.GroupReorder.allowed?(nil, sort, group_by)
  defp reorders_in_group?({:smart, kind}, sort, group_by), do: Wx.GroupReorder.allowed?(kind, sort, group_by)
  defp reorders_in_group?(_view, _sort, _group_by), do: false

  # Placed before a to-do, or after one (before the one after it, in the order the write uses).
  # Today and Tomorrow by position across lists; the others are in each list's shared order.
  defp place_in_group(user, {:smart, kind} = view, task, placement, today) when kind in ~w(today tomorrow) do
    ordered = for t <- Web.tasks(user, view, today), not t.completed, t.id != task.id, do: {t.id, t.position}
    Web.reorder(user, task.id, ordered, before_id(placement, Enum.map(ordered, &elem(&1, 0))))
  end

  defp place_in_group(user, view, task, placement, _today) do
    case match?({:list, _}, view) && Web.list_sort(user, task.list_id) do
      "manual" ->
        order = for t <- Web.tasks(user, {:list, task.list_id}), t.id != task.id, do: t.id
        Web.reorder_privately(user, task.list_id, task.id, before_id(placement, order))

      _ ->
        ordered = Web.shared_order(task.list_id, task.id)
        Web.reorder(user, task.id, ordered, before_id(placement, Enum.map(ordered, &elem(&1, 0))))
    end
  end

  defp before_id({:before, id}, _order), do: id
  defp before_id({:after, id}, order), do: order |> Enum.drop_while(&(&1 != id)) |> Enum.at(1)

  @doc "The list that's open (nil for smart lists and search)."
  def open_list(%{view: {:list, id}, lists: lists}) when is_map(lists), do: lists[id]
  def open_list(_assigns), do: nil

  @doc "Owners delete a list; everyone else leaves it. A shared folder's owner owns its lists too (as on the Mac)."
  def owns_list?(sidebar, list),
    do: match?(%{role: "owner", status: "accepted"}, sidebar.mine[list.id]) or owns_folder?(sidebar, list.shared_folder_id)

  def owns_folder?(_sidebar, nil), do: false
  def owns_folder?(sidebar, folder_id), do: match?(%{role: "owner", status: "accepted"}, sidebar.my_folders[folder_id])

  @doc "Owners can move a list into a shared folder (when there is one) or out of the one it's in."
  def can_move_to_shared?(sidebar, list) do
    not list.is_inbox and owns_list?(sidebar, list) and
      (list.shared_folder_id != nil or Enum.any?(sidebar.items, &match?({:shared_folder, _, _}, &1)))
  end

  # Who gains and loses access if the list moves (the confirmation), or nil when there's nothing to confirm.
  defp move_change(_user, nil), do: nil

  defp move_change(user, %{list_id: list_id, folder_id: folder_id}) do
    case list_id && Wx.Folders.access_change(user, list_id, folder_id) do
      {:ok, %{gains: gains, loses: loses}} -> %{gains: Enum.map(gains, & &1.name), loses: Enum.map(loses, & &1.name)}
      _ -> nil
    end
  end

  # The Sort choices, worded as on the iPhone (Extras.swift's list settings).
  def sort_choices(true = _inbox), do: [{"Manual order", "shared"}, {"Alphabetically", "alpha"}, {"Newest first", "recent"}, {"Due date", "due"}]
  def sort_choices(false), do: [{"Shared order", "shared"}, {"Alphabetically", "alpha"}, {"Newest first", "recent"}, {"Due date", "due"}, {"My own order", "manual"}]

  # The Inbox has no "my own order" to show: it shows as its manual (shared) order.
  def shown_sort("manual", true), do: "shared"
  def shown_sort(sort, _inbox), do: sort

  defp inbox?(%{view: {:list, id}, lists: lists}), do: match?(%{is_inbox: true}, lists[id])
  defp inbox?(_), do: false

  @repeats [{"Never", ""}, {"Daily", "day:1"}, {"Weekly", "week:1"}, {"Every 2 weeks", "week:2"}, {"Monthly", "month:1"}, {"Yearly", "year:1"}]
  def repeats, do: @repeats
  defp repeat_of(task), do: %{type: task.recurrence_type, interval: task.recurrence_interval, days: task.recurrence_days}

  # Nothing repeats without a date: a repeat picked on an undated to-do makes it due today.
  defp write_repeat(socket, %{type: type, interval: n, days: days}) do
    params = %{"recurrence_type" => type, "recurrence_interval" => n, "recurrence_days" => days}
    params = if type && is_nil(socket.assigns.detail.task.due_date), do: Map.put(params, "due_date", Date.to_iso8601(socket.assigns.today)), else: params
    write(socket, Web.update(socket.assigns.current_user, Wx.Task, "tasks", socket.assigns.task_id, params))
  end

  def repeat_value(%{recurrence_type: nil}), do: ""
  def repeat_value(t), do: "#{t.recurrence_type}:#{t.recurrence_interval || 1}"

  @impl true
  def render(assigns) do
    ~H"""
    <div class={["wx-app", @sidebar_hidden && "wx-no-sidebar"]} id="wx-app" data-screen={screen(@home and is_nil(@chat), @detail || @trashed)} phx-hook="Keys" data-sound={@theme_sound} data-complete-exit={JS.transition("wx-finishing", time: 460)}>
      <%!-- The theme: built from the built-in themes and fonts only, so it's safe unescaped (a style element doesn't decode entities). --%>
      <style id="wx-theme"><%= Phoenix.HTML.raw(@theme_style) %></style>
      <%!-- An agent's status, said once when it changes (agent_avatar.js). --%>
      <div id="wx-agent-said" class="wx-said" aria-live="polite" phx-update="ignore"></div>
      <nav class="wx-sidebar" id="sidebar" phx-hook="Sidebar">
        <div class="wx-me">
          <.avatar user={@users[@current_user.id]} size={30} />
          <span class="wx-grow wx-me-name">{@current_user.name}</span>
          <%!-- Offline: an icon, not a toast (the words are its tooltip); it goes when the connection is back. --%>
          <span id="wx-offline" class="wx-side-icon wx-offline" role="status" title="Offline: changes wait until the connection is back" aria-label="Offline" hidden
            phx-disconnected={JS.remove_attribute("hidden")} phx-connected={JS.set_attribute({"hidden", ""})}><.icon name="icon-cloud-slash" /></span>
          <button class={["wx-bell", "wx-side-icon", @unread_activity > 0 && "wx-unread"]} phx-click="open_activity" title="Activity" aria-label={"Activity" <> if(@unread_activity > 0, do: ", #{@unread_activity} new", else: "")}>
            <.icon name="icon-bell" /><span :if={@unread_activity > 0} class="wx-bell-count">{@unread_activity}</span>
          </button>
          <.link patch="/app/settings" class="wx-side-icon" title="Settings" aria-label="Settings"><.icon name="icon-gearshape" /></.link>
        </div>
        <%!-- For someone who signs in with the server's own provider: the apps can't, so this is how they get in. --%>
        <div :if={@device_card} class="wx-invite wx-device-card" id="device-card">
          <div><strong>Sign in on your phone or computer</strong><br />Get the app at <a href="https://wxnderlist.app" target="_blank" rel="noopener">wxnderlist.app</a>, then sign it in from here.</div>
          <button type="button" phx-click="open_device" id="device-card-open">Show QR Code</button>
          <button type="button" phx-click="close_device_card" id="device-card-close">Not Now</button>
        </div>
        <.nav_list :if={@sidebar.inbox} list={elem(@sidebar.inbox, 0)} count={elem(@sidebar.inbox, 1)} title="Inbox" open={[@view | @beside]} icon="icon-tray" />
        <%!-- Drop to-dos on Starred to star them, on Today or Tomorrow to make them due that day, on Assigned to me to take them. --%>
        <.link :for={{kind, n} <- @smart} patch={"/app/smart/#{kind}"} id={"smart-#{kind}"} data-place={kind} data-smart={kind in ~w(assigned starred today tomorrow) && kind}
               class={["wx-nav", {:smart, kind} in [@view | @beside] && "wx-active"]}>
          <.icon name={smart_icon(kind)} class="wx-nav-icon" /><span class="wx-grow">{Wx.Web.smart_title(kind)}</span><span class="wx-count">{count(if kind == "completed", do: 0, else: n)}</span>
        </.link>
        <%!-- Search, and the searches the person saved: an emoji first in the name is its icon, as a list's. --%>
        <.link patch="/app/search" id="nav-search" class={["wx-nav", match?({:search, _}, @view) && "wx-active"]}><.icon name="icon-magnifyingglass" class="wx-nav-icon" /><span class="wx-grow">Search</span></.link>
        <.link :for={{s, n} <- @saved_searches} patch={"/app/saved/#{s.id}"} id={"saved-#{s.id}"} data-saved={s.id} class={["wx-nav", @view == {:saved, s.id} && "wx-active"]}>
          <span :if={s.emoji} class="wx-nav-icon wx-nav-emoji" aria-hidden="true">{s.emoji}</span><.icon :if={!s.emoji} name="icon-magnifyingglass" class="wx-nav-icon" /><span class="wx-grow">{s.name}</span><span class="wx-count">{count(n)}</span>
        </.link>
        <%!-- Last of these, above your lists. --%>
        <.link :if={@trash_shown} patch="/app/smart/trash" id="smart-trash" class={["wx-nav", match?({:trash, _}, @view) && "wx-active"]}>
          <.icon name="icon-trash" class="wx-nav-icon" /><span class="wx-grow">{Wx.TrashWords.title()}</span>
        </.link>
        <div class="wx-divider"></div>
        <%!-- "Lists" over your lists and folders, as on the Mac and iPhone. --%>
        <div :if={@sidebar.items != [] or @sidebar.invitations != []} class="wx-side-heading" id="lists-heading">Lists</div>
        <%!-- Invitations you haven't answered: lists with a dot; opening one asks Accept or Decline. --%>
        <%= for {kind, m, title} <- @sidebar.invitations do %>
          <.link :if={kind == :list} patch={"/app/lists/#{m.list_id}"} id={"nav-#{m.list_id}"}
                 class={["wx-nav", {:list, m.list_id} in [@view | @beside] && "wx-active"]}>
            <.icon name="icon-list-bullet" class="wx-nav-icon" /><span class="wx-grow">{title}</span><span class="wx-new-dot" aria-label="New invitation"></span>
          </.link>
          <div :if={kind == :folder} class="wx-invite">
            <div><strong>{name(@users, m.invited_by_id)}</strong> invited you to the folder “{title}”</div>
            <button phx-click="accept" phx-value-kind="folder" phx-value-id={m.id}>Accept</button>
            <button phx-click="decline" phx-value-kind="folder" phx-value-id={m.id} class="wx-quiet">Decline</button>
            <button phx-click="open_report" phx-value-kind="folder_invitation" phx-value-id={m.id} class="wx-quiet" id={"report-invite-#{m.id}"}>Report…</button>
          </div>
        <% end %>
        <%= for item <- @sidebar.items do %>
          <%= case item do %>
            <% {:list, l, n} -> %>
              <.nav_list list={l} count={n} title={sidebar_name(l)} emoji={sidebar_emoji(l)} open={[@view | @beside]} shared_with={@sidebar.marks[l.id]} group="top" />
            <% {kind, f, lists} -> %>
              <%!-- A folder: its name (drag to reorder; drop a list on a private folder to file it there), and a ⋯ menu with
                   what you can do to it: rename, add a list, share, delete or leave. Its lists always show under it. --%>
              <div class="wx-folder-row" id={"folder-#{f.id}"}>
                <div class="wx-folder" draggable="true" data-sidebar-kind={Atom.to_string(kind)} data-sidebar-id={f.id} data-sidebar-group="top"><.icon name="icon-chevron-down" class="wx-nav-icon wx-folder-chevron" /><span class="wx-grow">{f.title}</span><.share_mark :if={@sidebar.marks[f.id]} names={@sidebar.marks[f.id]} class="wx-folder-shared" /></div>
                <.folder_menu kind={kind} folder={f} several={length(lists) > 1} owns={kind == :shared_folder and owns_folder?(@sidebar, f.id)} />
              </div>
              <.nav_list :for={{l, n} <- lists} list={l} count={n} title={sidebar_name(l)} emoji={sidebar_emoji(l)} open={[@view | @beside]} indent shared_with={@sidebar.marks[l.id]}
                         group={if kind == :shared_folder, do: "shared:#{f.id}", else: "folder:#{f.id}"} />
          <% end %>
        <% end %>
        <%!-- The foot, as on the Mac: + New List (a list or a folder), ⌘K and ?. --%>
        <div class="wx-side-foot">
          <details class="wx-new-menu" id="new-menu" phx-mounted={JS.ignore_attributes(["open"])}>
            <summary class="wx-new-button"><.icon name="icon-plus" /> New List</summary>
            <div class="wx-new-pop">
              <form phx-submit={JS.push("new_list") |> JS.remove_attribute("open", to: "#new-menu")} id="new-list-form" phx-hook="ResetOnSubmit">
                <input name="title" placeholder="List name" required autocomplete="off" aria-label="New list name" />
              </form>
              <form phx-submit={JS.push("new_folder") |> JS.remove_attribute("open", to: "#new-menu")} id="new-folder-form" phx-hook="ResetOnSubmit" class="wx-new-folder">
                <input name="title" placeholder="Or a folder name" required autocomplete="off" aria-label="New folder name" />
                <label class="wx-quiet"><input type="checkbox" name="shared" value="true" /> Shared with its members</label>
              </form>
              <button type="button" class="wx-quiet wx-sort-lists" phx-click={JS.push("sort_lists") |> JS.remove_attribute("open", to: "#new-menu")}>Sort lists A–Z</button>
            </div>
          </details>
          <button class="wx-key-button" phx-click={JS.push("key", value: %{key: "command_bar"})} title="Search and commands" aria-label="Search and commands"><span class="wx-wide-only"><.mod_key />K</span><span class="wx-phone-only"><.icon name="icon-magnifyingglass" /> Search</span></button>
          <button class="wx-key-button wx-wide-only" phx-click="toggle_help" title="Keyboard shortcuts" aria-label="Keyboard shortcuts">?</button>
        </div>
      </nav>

      <%!-- A list's menu in the sidebar (right-click), where it was clicked. --%>
      <div :if={@nav_menu} id={"nav-menu-#{place(@nav_menu.view)}"} class="wx-menu wx-row-menu" role="menu" phx-hook="RowMenu" style={"left: #{@nav_menu.x}px; top: #{@nav_menu.y}px"}
           phx-click-away="close_nav_menu" phx-window-keydown="close_nav_menu" phx-key="Escape">
        <% open? = @nav_menu.view in [@view | @beside] %>
        <%= case @nav_menu.view do %>
          <% {:saved, id} -> %>
            <button :if={not open?} type="button" role="menuitem" phx-click={JS.push("close_nav_menu") |> JS.patch("/app/saved/#{id}")}>Open</button>
            <a href={"/app/saved/#{id}"} target="_blank" role="menuitem" phx-click="close_nav_menu">Open in New Tab</a>
            <hr />
            <.saved_actions id={id} title={Enum.find_value(@saved_searches, "", fn {s, _} -> s.id == id && s.title end)} />
          <% _ -> %>
        <button :if={not open?} type="button" role="menuitem" phx-click="open_only" phx-value-place={place(@nav_menu.view)}>Open</button>
        <button :if={not open?} type="button" role="menuitem" class="wx-wide-only" phx-click="toggle_beside" phx-value-place={place(@nav_menu.view)}>Open Beside</button>
        <button :if={open? and @beside != []} type="button" role="menuitem" phx-click="open_only" phx-value-place={place(@nav_menu.view)}>Show Only This</button>
        <button :if={open? and @beside != []} type="button" role="menuitem" phx-click="toggle_beside" phx-value-place={place(@nav_menu.view)}>Close</button>
        <hr :if={not open? or @beside != []} />
        <a href={view_path(@nav_menu.view)} target="_blank" role="menuitem" phx-click="close_nav_menu">Open in New Tab</a>
        <button type="button" role="menuitem" data-copy={@origin <> view_path(@nav_menu.view)} data-copied="Copied" phx-click={JS.dispatch("wx:copy") |> JS.push("close_nav_menu")}>Copy Link</button>
        <button :if={match?({:smart, _}, @nav_menu.view)} type="button" role="menuitem" phx-click="edit_query" phx-value-place={place(@nav_menu.view)}>Edit What It Shows…</button>
        <% end %>
      </div>

      <div :if={@cmd_open} class="wx-scrim" phx-click="close_command_bar"></div>
      <section :if={@cmd_open} class="wx-command-bar" role="dialog" aria-label="Command bar">
        <form phx-change="cmd_query" phx-submit="cmd_run" id="cmd-form">
          <input name="q" value={@cmd_query} placeholder="Search or type a command…" autocomplete="off" aria-label="Search and commands" id="cmd-field" phx-hook="CommandField" phx-keydown="cmd_key" phx-mounted={Phoenix.LiveView.JS.focus()} />
          <button type="button" class="wx-cmd-close wx-phone-only" phx-click="close_command_bar">Cancel</button>
        </form>
        <div role="listbox" aria-label="Commands">
          <%!-- Titled sections (Wx.CommandBar.sections); the index runs on across them, as ↑↓ does. --%>
          <div :for={{title, folder?, rows, first} <- cmd_numbered(@cmd_sections)} role="group" aria-label={title != "" && title} class={folder? && "wx-cmd-in-folder"}>
            <h3 :if={title != "" and not folder?} class="wx-cmd-section">{title}</h3>
            <h3 :if={folder?} class="wx-cmd-folder"><.icon name="icon-folder" class="wx-cmd-icon" /><span class="wx-grow">{title}</span></h3>
            <button :for={{r, i} <- Enum.with_index(rows, first)} role="option" aria-selected={to_string(i == @cmd_index)} class={["wx-cmd", i == @cmd_index && "wx-on"]} phx-click="cmd_run" phx-value-id={Wx.CommandBar.result_id(r)}>
              <% {icon, label, hint} = cmd_parts(r, @detail && @detail.task.completed) %>
              <.icon name={icon} class="wx-cmd-icon" /><span class="wx-grow">{label}</span><span class="wx-quiet"><%= case hint do %><% {:keys, ""} -> %><% {:keys, words} -> %><.keys words={words} /><% words -> %>{words}<% end %></span>
            </button>
          </div>
          <p :if={@commands == []} class="wx-quiet">Nothing matches</p>
        </div>
        <footer class="wx-quiet"><span><kbd><.keys words="↑" /></kbd><kbd><.keys words="↓" /></kbd> choose</span><span><kbd><.keys words="↩" /></kbd> open</span><span><kbd>Esc</kbd> close</span><span class="wx-grow"></span><span>Type &gt; for commands only</span></footer>
      </section>
      <%!-- The first list, the ones beside it, and the open to-do, which app.css puts after the list it's in. --%>
      <div class="wx-pages" id="pages" phx-hook="Pages" data-places={Enum.map_join([@view | @beside], ",", &place/1)}
           phx-mounted={JS.ignore_attributes(["style"])} data-lists={@beside != [] && length(@beside) + 1} data-at={(@detail || @trashed) && @at} data-active={place(active(assigns))}>
      <main class="wx-main" data-place={place(@view)} phx-drop-target={@mixed && @uploads.item_file.ref}>
        {list_page(assigns)}
      </main>
      <%= for {view, i} <- Enum.with_index(@beside, 1) do %>
        {live_render(@socket, WxWeb.PaneLive, id: "pane-" <> place(view), container: {:section, class: "wx-main wx-pane", "data-place": place(view), "aria-labelledby": "pane-#{place(view)}-list-title"},
          session: %{"place" => place(view), "task" => if(@at == i, do: @task_id), "chat" => @chat_at == i, "origin" => @origin})}
      <% end %>

      <%!-- The open item: a rounded card on the right. One scroll view holds the title,
           the page and the comments (title and pills stay at the top while it scrolls); the controls row
           (+, the comment field, ⋯) stays at the bottom. The DetailCard hook (assets/js/notes.js) puts the
           comments just below the fold and shows the newest one's bubble while they're out of view. --%>
      <WxWeb.TrashPage.trashed :if={@trashed} row={@trashed.row} reading={@trashed.reading}>
        <:back><.back to={address([@view | @beside], nil, 0)} id="back-to-list">{@title}</.back></:back>
      </WxWeb.TrashPage.trashed>

      <aside :if={@detail} class="wx-detail" id={"detail-#{@epoch}"}>
        <%!-- Where the lists or the list aren't beside it: back to the list. --%>
        <.back to={address([@view | @beside], nil, 0, @chat_at)} id="back-to-list">{if @at == 0, do: @title, else: title(Enum.at(@beside, @at - 1), Map.values(@lists), [])}</.back>
        <div class="wx-card" id="detail-card" phx-hook="DetailCard" phx-mounted={JS.ignore_attributes(["data-comments", "style"])}>
        <div class="wx-card-body" id="detail-scroll" phx-mounted={JS.ignore_attributes(["style"])}>
        <div class="wx-detail-spacer" aria-hidden="true"></div>
        <%!-- The star: a ribbon hanging from the card's top edge when starred (it unfurls as it becomes starred), else a plain star. --%>
        <button type="button" id="detail-star" class={["wx-detail-star", @detail.task.starred && "wx-on"]} data-task={@detail.task.id}
                phx-click="toggle_star" phx-value-id={@detail.task.id}
                aria-pressed={to_string(@detail.task.starred)} aria-label="Star" title={if @detail.task.starred, do: "Unstar", else: "Star"}>
          <svg :if={@detail.task.starred} class="wx-ribbon" viewBox="0 0 26 51" aria-hidden="true">
            <path class="wx-ribbon-cloth" d="M0 1.6Q0 0 1.6 0L24.4 0Q26 0 26 1.6L26 49.2Q26 51 24.4 50.4L13 46.1L1.6 50.4Q0 51 0 49.2Z" />
            <path class="wx-ribbon-star" d="M13 21.2L14.85 25.02L19 25.62L15.97 28.51L16.69 32.67L13 30.69L9.31 32.67L10.03 28.51L7 25.62L11.15 25.02Z" />
          </svg>
          <svg :if={!@detail.task.starred} class="wx-star-plain" viewBox="0 0 24 24" aria-hidden="true">
            <path d="M12 3L14.41 9.28L21.13 9.63L15.9 13.87L17.64 20.37L12 16.7L6.36 20.37L8.1 13.87L2.87 9.63L9.59 9.28Z" />
          </svg>
        </button>
        <div class="wx-detail-sticky">
          <%!-- Only a to-do has a checkbox; a page's, link's or file's title and When/Who take its room (wx-item). --%>
          <div class={["wx-detail-head", @detail.task.kind != "todo" && "wx-item"]}>
            <input :if={@detail.task.kind == "todo"} type="checkbox" checked={@detail.task.completed} phx-click="toggle_complete" phx-value-id={@detail.task.id} aria-label="Done" />
            <form phx-submit="rename_task" class="wx-title-form">
              <textarea name="title" id="detail-title" class="wx-title-input" rows="1" phx-hook="TitleField" phx-focus="begin_title" phx-blur="rename_task_blur"
                        placeholder="Title" aria-label="Title">{"\n" <> (@detail.task.title || "")}</textarea>
            </form>
          </div>
          <%!-- When and Who, under the title where its text starts; each opens its popover. --%>
          <div class={["wx-chips", @detail.task.kind != "todo" && "wx-item"]} id="page-chips">
            <details class={["wx-chip wx-chip-when", (@detail.task.due_date || @detail.reminder) && "wx-chip-set", overdue?(@detail.task, @today) && "wx-chip-warn"]} id="when-chip" phx-mounted={JS.ignore_attributes(["open"])}>
              <summary>
                <.icon name={if @detail.task.due_date || @detail.reminder, do: "icon-calendar-fill-16", else: "icon-calendar-16"} class="wx-chip-icon" />
                <span>{when_label(@detail, @today, @time_zone) || "When"}</span><span :if={@detail.task.recurrence_type} class="wx-chip-repeat" aria-label="repeats"><.icon name="icon-arrow-clockwise-16" /></span>
              </summary>
              <div class="wx-chip-menu wx-when-menu" id="when-menu" phx-mounted={JS.ignore_attributes(["style", "popover"])}>
                <.when_controls task={@detail.task} reminder={@detail.reminder} today={@today} zone={@time_zone} start_week={@start_week}
                                month={@when_month} problem={@when_problem} custom={@when_custom} />
              </div>
            </details>
            <details class={["wx-chip wx-chip-who", @detail.task.assignee_id && "wx-chip-set"]} id="who-chip" phx-mounted={JS.ignore_attributes(["open"])}>
              <summary>
                <%= if @detail.task.assignee_id do %>
                  <.avatar user={@users[@detail.task.assignee_id]} size={18} />
                <% else %>
                  <.icon name="icon-person-16" class="wx-chip-icon" />
                <% end %>
                <span :if={@detail.task.assignee_id in [nil, @current_user.id]}>{who_label(@detail.task.assignee_id, @current_user, @users)}</span>
                <span :if={@detail.task.assignee_id not in [nil, @current_user.id]}><.member m={member_of(@users, @detail.task.assignee_id)} /></span>
              </summary>
              <div class="wx-chip-menu wx-who-menu" id="who-menu" phx-mounted={JS.ignore_attributes(["popover"])}>
                <.assign_control task={@detail.task} assignable={@detail.assignable} users={@users} current_user={@current_user}
                  offers={@agent_offers} ask={asking_agent(@agent_ask, @detail, "assign")} />
              </div>
            </details>
            <%!-- The list it's in, when it's open from a smart list or a search: goes there, the item still open beside it
                 (on a phone, where it would cover the list, only the list). --%>
            <%= if own = list_elsewhere(assigns) do %>
              <.link :for={{id, size, task} <- [{"list-chip", "wx-wide-only", @detail.task.id}, {"list-chip-phone", "wx-phone-only", nil}]} id={id}
                     patch={its_list(assigns, own.id, task)} class={["wx-chip-list", size]} aria-label={"Open the list " <> title({:list, own.id}, [own], [])}>
                <.icon name="icon-list-bullet" class="wx-chip-icon" /><span>{title({:list, own.id}, [own], [])}</span>
              </.link>
            <% end %>
          </div>
        </div>

        <div class="wx-detail-above">
        <%!-- No row of #tags: tags live in the title's text (as on the Mac and the iPhone). --%>
        <%!-- A link item's preview (opens the page), a file item's file. --%>
        <a :if={@link_preview && @link_preview.image} href={safe_url(@detail.task.url)} target="_blank" rel="noopener noreferrer" class="wx-link-preview wx-preview">
          <img src={@link_preview.image} alt={@link_preview.title || ""} referrerpolicy="no-referrer" loading="lazy" />
        </a>
        <p :if={@link_preview && @link_preview.title && @link_preview.title != @detail.task.title} class="wx-link-title">{@link_preview.title}</p>
        <p :if={@link_preview && @link_preview[:description]} class="wx-link-title">{@link_preview[:description]}</p>
        <p :if={preview_url(@detail.task)} class="wx-prop-link">
          <a href={safe_url(@detail.task.url)} target="_blank" rel="noopener noreferrer">Open {link_host(@detail.task.url)}</a>
        </p>
        <%!-- A file item's file, above its page (the page doesn't draw it again). --%>
        <div :if={own_file(@detail)} class="wx-own-file" id="own-file">
          <.own_file_view file={own_file(@detail)} />
        </div>

        <ul :if={@detail.linked != []} class="wx-related" aria-label="Related items">
          <li :for={entry <- @detail.linked} id={"related-#{entry.link.id}"}>
            <.related_item entry={entry} />
          </li>
        </ul>

        <%!-- The page: the item's blocks in order, writing between its subtasks, files, links and dividers (assets/js/page.js). --%>
        <div class="wx-page" id={"page-#{@detail.task.id}"} phx-hook="Page" tabindex="-1">
          <%!-- A selection across blocks is drawn here (assets/js/page_select.js). --%>
          <div class="wx-page-range-layer" id={"page-range-#{@detail.task.id}"} phx-update="ignore" aria-hidden="true"></div>
          <%= for item <- @page.items do %>
            <%= case item do %>
              <% {:text, t} -> %>
                <.page_text id={t.id} text={t.text} style={t.style} prev={t.prev} placeholder={t.placeholder} />
              <% {:end, e} -> %>
                <.page_text id={e.id} text="" prev={e.prev} placeholder={e.placeholder} at_end />
              <% {:divider, block} -> %>
                <.page_divider block={block} />
              <% {:grid, kind, blocks} -> %>
                <div class={"wx-page-grid wx-page-grid-#{kind}"}>
                  <.page_block :for={{:block, kind, row} <- blocks} kind={kind} row={row} />
                </div>
              <% {:block, kind, row} -> %>
                <.page_block kind={kind} row={row} />
            <% end %>
          <% end %>
        </div>
        </div>

        <%!-- The comments: newest last; right-click one for Copy Text (and, for yours, Edit and Delete). --%>
        <section :if={@detail.comments != []} class="wx-comments" id="detail-comments" aria-label="Comments">
          <div :for={c <- @detail.comments} class="wx-comment" id={"comment-#{c.id}"} phx-hook="PageBlock" tabindex="0">
            <.avatar user={@users[c.author_id]} size={20} />
            <div class="wx-comment-body">
              <p class="wx-comment-text"><.comment_text spans={Wx.LinkedText.spans(c.text, @link_titles)} /></p>
              <p class="wx-comment-meta"><.member m={member_of(@users, c.author_id)} /> · {comment_when(c, @today, @tz_offset)}{if c.edited_at, do: " · edited"}</p>
              <details :if={c.author_id == @current_user.id} class="wx-comment-edit" id={"comment-edit-#{c.id}"} phx-mounted={JS.ignore_attributes(["open"])}>
                <summary>Edit</summary>
                <form phx-submit="edit_comment"><input type="hidden" name="comment_id" value={c.id} /><input name="text" value={c.text} aria-label="Comment" /><button>Save</button></form>
              </details>
            </div>
            <.page_menu dom={"comment-#{c.id}"}>
              <button type="button" data-copy={c.text} phx-click={JS.dispatch("wx:copy")}>Copy Text</button>
              <button :if={c.author_id == @current_user.id} type="button" phx-click={JS.set_attribute({"open", ""}, to: "#comment-edit-#{c.id}") |> JS.focus(to: "#comment-edit-#{c.id} input[name=text]")}>Edit…</button>
              <button :if={c.author_id == @current_user.id} type="button" phx-click="delete_comment" phx-value-id={c.id} class="wx-menu-danger">Delete Comment</button>
              <button :if={c.author_id != @current_user.id} type="button" phx-click="open_report" phx-value-kind="comment" phx-value-id={c.id}>Report Comment…</button>
            </.page_menu>
          </div>
        </section>
        </div>

        <%!-- As the Mac's bar: while a comment is being written, + shrinks away and ⋯ is an × that leaves the box (what's typed stays). CSS draws it from focus; the CommentBar hook makes the × work. --%>
        <footer class="wx-card-foot" id="comment-bar" phx-hook="CommentBar">
          <% last = List.last(@detail.comments) %>
          <button :if={last} type="button" class="wx-latest-comment" id="latest-comment" aria-label="Show the comments">
            <.avatar user={@users[last.author_id]} size={24} />
            <span class="wx-latest-body"><span class="wx-latest-text">{Wx.LinkedText.line(last.text, @link_titles)}</span><span class="wx-latest-who"><.member m={member_of(@users, last.author_id)} /></span></span>
            <span :if={length(@detail.comments) > 1} class="wx-latest-count" aria-label={"#{length(@detail.comments)} comments"}>{length(@detail.comments)}</span>
          </button>
          <details class="wx-plus" id={"detail-plus-#{@epoch}"} phx-mounted={JS.ignore_attributes(["open"])}>
            <summary class="wx-ctl" aria-label="Add" title="Add"><.icon name="icon-plus" /></summary>
            <div class="wx-menu wx-plus-menu">
              <form phx-change="validate_upload" class="wx-upload" id="file-upload">
                <label class="wx-menu-row"><.icon name="icon-paperclip" /> Attach files<.live_file_input upload={@uploads.file} class="wx-file-input" /></label>
              </form>
              <form :if={@lists[@detail.task.list_id] && @link_candidates} phx-change="link_item" class="wx-menu-row wx-link-item" id={"link-item-#{@detail.task.id}-#{@epoch}"}>
                <label for="detail-link-item"><.icon name="icon-link" /> Link an item</label>
                <select name="other" id="detail-link-item">
                  <option value="">Link an item…</option>
                  <option :for={{t, nil} <- @link_candidates.items} :if={t.title} value={t.id}>{t.title}</option>
                  <optgroup :for={{list, items} <- other_list_groups(@link_candidates.items)} label={list.title}>
                    <option :for={t <- items} :if={t.title} value={t.id}>{t.title} · {list.title}</option>
                  </optgroup>
                </select>
              </form>
              <p :if={@lists[@detail.task.list_id] && @link_candidates && not @link_candidates.private} class="wx-menu-note wx-link-others" id="link-other-lists">
                <button :if={not @link_candidates.everywhere} type="button" class="wx-quiet" phx-click="link_other_lists">Other lists</button>
                People in this list who can't see the other list will see that there's a link, not what it's to.
              </p>
              <form phx-submit="add_link" class="wx-menu-row wx-add-link" id={"add-link-#{@detail.task.id}"} phx-hook="ResetOnSubmit">
                <.icon name="icon-link" />
                <input name="url" placeholder="Add a link" autocomplete="off" aria-label="Add a link" />
              </form>
            </div>
          </details>
          <form phx-submit="comment" id="comment-form" phx-hook="CommentForm" class="wx-comment-form wx-grow">
            <input type="hidden" name="linked" id="comment-linked" phx-update="ignore" />
            <textarea name="text" id="comment-text" rows="1" placeholder="Add a comment…" autocomplete="off" required phx-hook="GrowingField" class="wx-growing" aria-label="Comment" data-task={@detail.task.id} data-agent-offers={@agent_offers && Jason.encode!(@agent_offers.offers)} data-mentions={mention_names(@detail, @users, @current_user)} data-mention-owners={mention_owners(@detail, @users, @current_user)}
                      aria-autocomplete="list" aria-controls="comment-mentions" phx-mounted={JS.ignore_attributes(["aria-activedescendant"])}></textarea>
            <button class="wx-send" title="Send (or press Return)">Send</button>
            <ul id="comment-mentions" class="wx-mentions" role="listbox" aria-label="Mention" phx-update="ignore" hidden></ul>
            <.agent_ask :if={asking_agent(@agent_ask, @detail, "mention")} ask={@agent_ask} />
          </form>
          <details class="wx-more wx-up" id={"detail-more-#{@epoch}"}>
            <summary class="wx-ctl" aria-label="More" title="More">
              <.icon name="icon-ellipsis" class="size-5" />
            </summary>
            <div class="wx-menu">
              <span class="wx-menu-note">Created by {name(@users, @detail.task.created_by_id)}</span>
              <span :if={@detail.task.completed and @detail.task.completed_by_id} class="wx-menu-note" id="completed-by">Completed by {name(@users, @detail.task.completed_by_id)}</span>
              <a :if={own_file(@detail)} href={"/files/#{own_file(@detail).id}"} target="_blank" role="menuitem">Open</a>
              <button :if={@detail.task.kind != "todo"} phx-click="turn_into_todo" phx-value-id={@detail.task.id} class="wx-turn">Turn into to-do</button>
              <button :if={@detail.task.kind == "todo" and not @detail.task.completed} phx-click="turn_into_page" phx-value-id={@detail.task.id} class="wx-turn">Turn into page</button>
              <form phx-change="move_task" class="wx-menu-row wx-move">
                <label for="detail-list"><.icon name="icon-list-bullet" /> List</label>
                <select name="list_id" id="detail-list"><option :for={{id, l} <- Enum.sort_by(@lists, fn {_, l} -> {not l.is_inbox, l.title} end)} value={id} selected={id == @detail.task.list_id}>{if l.is_inbox, do: "Inbox", else: l.title}</option></select>
              </form>
              <button type="button" id="copy-task-link" data-copy={@origin <> Wx.TaskLink.web_path(@detail.task.id)} data-copied="Copied" phx-click={JS.dispatch("wx:copy")}>Copy Link</button>
              <button :if={@page && @page.markdown != ""} type="button" id="copy-page-markdown" data-copy={@page.markdown} data-copied="Page copied" phx-click={JS.dispatch("wx:copy")}>Copy Page as Markdown</button>
              <button :if={length(downloads(@detail)) > 1} type="button" id="download-all" data-files={Enum.join(downloads(@detail), " ")} phx-click={JS.dispatch("wx:download-all")}>Download All</button>
              <button phx-click="show_history" phx-value-kind="task">History</button>
              <button phx-click="close" class="wx-wide-only">Close <kbd>Esc</kbd></button>
              <button phx-click="delete_task" class="wx-menu-danger">Delete</button>
            </div>
          </details>
          <button type="button" class="wx-ctl wx-comment-close" aria-label="Stop writing" title="Stop writing (Esc)"><.icon name="icon-hero-x-mark" /></button>
        </footer>
        </div>
      </aside>
      </div>

      <%!-- An open list's chat, over it. --%>
      <WxWeb.ChatView.floating chat={@chat} place={@chat && place(chat_list(assigns))} origin={@origin} users={@users} today={@today} tz_offset={@tz_offset} editing={@chat_editing} offers={@chat_offers} ask={@agent_ask}
        mentions={@chat && mention_names(@chat, @users, @current_user)} owners={@chat && mention_owners(@chat, @users, @current_user)} />

      <%!-- A list that closes fades here (assets/js/pages.js). --%>
      <div id="pages-leaving" phx-update="ignore"></div>

      {list_dialogs(assigns)}
      <.dialog :if={@device_open} id="device" title="Sign in on your phone or computer" on_close="close_device" class="wx-device">
        <div class="wx-device-link" id="device-link">
          <WxWeb.DeviceLink.show :if={@device} device={@device} email={@current_user.email} />
          <p :if={@device_problem} class="wx-error" role="alert">{@device_problem}</p>
          <p :if={!@device and !@device_problem}>That link was used, or its time is up.</p>
          <div><button type="button" phx-click="open_device" id="device-new">Make a New Link</button></div>
        </div>
      </.dialog>
      <.dialog :if={@activity_open} id="activity" title="Activity" on_close="close_activity" class="wx-activity">
        <p :if={@activity.invitations == [] and @activity.days == []} class="wx-quiet wx-activity-empty">Nothing new.</p>
        <%!-- Invitations wait above everything until they're answered. --%>
        <div :for={i <- @activity.invitations} class="wx-act-invite" title={"#{member_of(@users, i.actor_id).plain} invited you to #{i.list_title}"}>
          <.avatar user={@users[i.actor_id]} users={@users} size={24} />
          <span class="wx-act-sentence"><span class="wx-act-who"><.member m={member_of(@users, i.actor_id)} /></span> <span class="wx-act-verb">invited you to</span> <span class="wx-act-place">{i.list_title}</span></span>
          <button type="button" class="wx-act-join" phx-click="accept" phx-value-kind={i.invite} phx-value-id={i.membership_id}>Join</button>
        </div>
        <.feed_days days={@activity.days} users={@users} expanded={@activity_expanded} />
        <%!-- The board's title bar has only the ×: closing marks everything read; these two wait at the end. --%>
        <p class="wx-act-foot">
          <button type="button" phx-click="mark_activity_read">Mark All as Read</button>
          <.link patch="/app/settings/notifications">Notification Settings…</.link>
        </p>
      </.dialog>

      <.dialog :if={@help_open} id="shortcuts" title="Keyboard shortcuts" on_close="close_help">
        <table class="wx-shortcuts">
          <tr :for={{keys, what} <- shortcuts()}><td><kbd>{keys}</kbd></td><td>{what}</td></tr>
        </table>
      </.dialog>

      <SettingsPage.dialog :if={@settings} at={@settings} nav={@settings_nav} user={@current_user}>
        <%!-- Back from linking a sign-in provider (WxWeb.OIDCController). --%>
        <p :if={said = Phoenix.Flash.get(@flash, :info)} class="wx-notice" role="status" id="settings-said">{said}</p>
        <.live_component module={@settings.pane} id="settings-open" at={@settings} current_user={@current_user} token={@token} origin={@origin} loads={@loads} />
        <%!-- Messages go over the dialog, not under it. --%>
        <.toasts connection flash={@flash} reminders={@reminders} undo_completed={@undo_completed} undo_ids={@undo_ids} moved={@moved} confirm_delete={@confirm_delete} tasks={@open ++ @done ++ @elsewhere} />
      </SettingsPage.dialog>

      <.toasts :if={!@settings} connection={false} flash={@flash} reminders={@reminders} undo_completed={@undo_completed} undo_ids={@undo_ids} moved={@moved} confirm_delete={@confirm_delete} tasks={@open ++ @done ++ @elsewhere} />
      <%!-- "Copied" (interactions.js puts it here: in the theme's colours, over any dialog). --%>
      <div id="copied-note" role="status" phx-update="ignore"></div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :class, :string, default: nil

  # A saved search's own, in its right-click menu and its ⋯.
  defp saved_actions(assigns) do
    ~H"""
    <button type="button" role="menuitem" class={@class} phx-click="rename_saved" phx-value-id={@id}>Rename</button>
    <button type="button" role="menuitem" class={@class || "wx-menu-danger"} phx-click="delete_saved" phx-value-id={@id} data-confirm={"Delete the search “#{@title}”? What it finds stays where it is."}>Delete…</button>
    """
  end

  @doc "A list as it's drawn: its title and menus, the add field, the pills and the rows. The first one's here, and each one's beside it (WxWeb.PaneLive)."
  def list_page(assigns) do
    assigns = assign(assigns, :open_list, open_list(assigns))

    ~H"""
        <header class="wx-header">
          <%!-- On a phone: back to the lists. --%>
          <.back to="/app" id={@dom <> "back-to-lists"}>Lists</.back>
          <%!-- Click the name to edit it in place: Return or clicking away saves, Esc cancels. --%>
          <%!-- Smart lists have a title too: no list is being renamed there (nil is no list's id). --%>
          <h1 :if={is_nil(@renaming) or @renaming != current_list_id_from(@view)} id={@dom <> "list-title"}
              phx-click={can_rename?(assigns) && "start_rename_list"} class={can_rename?(assigns) && "wx-renamable"}
              title={can_rename?(assigns) && "Rename"}>{@title}</h1>
          <form :if={@renaming && @renaming == current_list_id_from(@view)} phx-submit="rename_list" class="wx-rename" id={@dom <> "rename-list"}>
            <input name="title" value={@title} autofocus phx-mounted={JS.focus()} phx-blur="rename_list_blur"
                   phx-keydown="cancel_rename" phx-key="Escape" aria-label="List name" />
          </form>
          <%!-- Where a shared list has its people. --%>
          <div :if={@trash && @trash.emptying} class="wx-header-actions">
            <button type="button" id="empty-trash" class="wx-share" phx-click="trash_ask" phx-value-id="">Empty Trash</button>
          </div>
          <div :if={!@invitation and is_nil(@trash)} class="wx-header-actions">
            <%!-- The list's people. Where it has a chat, they're its button. --%>
            <div :if={@header_people != [] and !@chat_people} class="wx-present" aria-label="People on this list"><.here_people people={@header_people} users={@users} /></div>
            <WxWeb.ChatView.button :if={@header_people != [] and @chat_people} people={@header_people} glance={@glance} users={@users} open={@row_chat} list_id={elem(@view, 1)} dom={@dom} />
            <span id={@dom <> "idle-watch"} phx-hook="Idle" hidden></span>
            <%!-- (With a chat button, it's in the ⋯ and in the chat.) --%>
            <% people? = @header_people != [] and @chat_people != nil %>
            <button :if={not people? and can_share?(assigns)} phx-click="open_sharing" class="wx-share">Share</button>
            <%!-- A list in a shared folder is shared with the folder's members. --%>
            <button :if={@open_list && @open_list.shared_folder_id && not people?} phx-click="open_folder_sharing" phx-value-id={@open_list.shared_folder_id} class="wx-share">Share</button>
            <details :if={match?({:saved, _}, @view)} class="wx-more" id={@dom <> "saved-more-#{@epoch}"}>
              <summary aria-label="Search options" title="Search options"><.icon name="icon-ellipsis" class="size-5" /></summary>
              <div class="wx-menu"><.saved_actions id={elem(@view, 1)} title={@title} class="wx-quiet" /></div>
            </details>
            <details :if={elem(@view, 0) not in [:search, :saved]} class="wx-more" id={@dom <> "list-more-#{@epoch}"}>
              <summary aria-label="List options" title="List options"><.icon name="icon-ellipsis" class="size-5" /></summary>
              <div class="wx-menu">
            <button :if={people? and can_share?(assigns)} id={@dom <> "menu-share"} phx-click="open_sharing" class="wx-quiet">Share…</button>
            <button :if={@open_list && @open_list.shared_folder_id && people?} phx-click="open_folder_sharing" phx-value-id={@open_list.shared_folder_id} class="wx-quiet">Share…</button>
            <button :if={can_share?(assigns)} phx-click="start_rename_list" class="wx-quiet">Rename</button>
            <form :if={can_share?(assigns)} phx-change="place_list" class="wx-inline" id={@dom <> "place-list-#{@epoch}"}>
              <select name="folder">
                <option value="">No folder</option>
                <option :for={{:private_folder, f, _} <- @sidebar.items} value={f.id} selected={Enum.any?(elem(Enum.find(@sidebar.items, &match?({:private_folder, ^f, _}, &1)), 2), fn {l, _} -> {:list, l.id} == @view end)}>{f.title}</option>
              </select>
            </form>
            <%!-- How I see this list (the apps' Sort): the Inbox isn't shared, so it has no "my own order". --%>
            <form :if={@mixed} phx-change="set_sort" class="wx-inline" id={@dom <> "list-sort-#{@epoch}"}>
              <label for={@dom <> "list-sort"} class="wx-quiet">Sort</label>
              <select name="sort" id={@dom <> "list-sort"}>
                <option :for={{label, value} <- sort_choices(inbox?(assigns))} value={value} selected={value == shown_sort(@sort, inbox?(assigns))}>{label}</option>
              </select>
            </form>
            <%!-- What the rows are grouped by (the apps' Group By); the pill beside the filters has the same choices. --%>
            <form :if={@group_choices != []} phx-change="group" class="wx-inline" id={@dom <> "list-group-form-#{@epoch}"}>
              <label for={@dom <> "list-group"} class="wx-quiet">Group By</label>
              <select name="by" id={@dom <> "list-group"}>
                <option :for={by <- @group_choices} value={by} selected={by == @group_by}>{Wx.Grouping.label(by)}</option>
              </select>
            </form>
            <button :if={match?({:smart, _}, @view) and is_nil(@query)} type="button" id={@dom <> "edit-query"} phx-click="edit_query" class="wx-quiet">Edit What It Shows…</button>
            <button :if={@open_list} id={@dom <> "copy-list-link"} type="button" class="wx-quiet" data-copy={@origin <> Wx.ListLink.web_path(@open_list.id)} data-copied="Copied" phx-click={JS.dispatch("wx:copy")}>Copy Link</button>
            <button :if={@list_text} id={@dom <> "copy-list-text"} type="button" class="wx-quiet" data-copy={@list_text} phx-click={JS.dispatch("wx:copy")}>Copy List as Text</button>
            <button phx-click="show_history" phx-value-kind="list" class="wx-quiet">History</button>
            <button phx-click="duplicate_list" class="wx-quiet">Duplicate</button>
            <form :if={@open_list && can_move_to_shared?(@sidebar, @open_list)} phx-change="propose_move" class="wx-inline" id={@dom <> "move-shared-#{@epoch}"}>
              <select name="folder" aria-label="Move to Shared Folder">
                <%!-- Shows the move being confirmed, and nothing chosen once it's done or cancelled. --%>
                <option value="keep" selected={is_nil(@moving)}>Move to Shared Folder…</option>
                <option :for={{:shared_folder, f, _} <- @sidebar.items} :if={f.id != @open_list.shared_folder_id} value={f.id} selected={@moving && @moving.folder_id == f.id}>{f.title}</option>
                <option :if={@open_list.shared_folder_id} value="" selected={@moving && is_nil(@moving.folder_id)}>Out of the Shared Folder</option>
              </select>
            </form>
            <%!-- Owners delete a list for everyone; anyone else leaves it. --%>
            <button :if={@open_list && not @open_list.is_inbox && owns_list?(@sidebar, @open_list)} phx-click="delete_list" data-confirm="Delete this list and its to-dos for everyone on it?" class="wx-quiet">Delete</button>
            <button :if={@open_list && not @open_list.is_inbox && not owns_list?(@sidebar, @open_list) && @sidebar.mine[@open_list.id]} phx-click="leave_list" id={@dom <> "leave-list"}
                    data-confirm={"Leave “#{@open_list.title}”? You can only come back if someone invites you again."} class="wx-quiet">Leave List</button>
            <%!-- A list in someone's shared folder comes through the folder (no membership of your own on it): leaving it leaves the folder. --%>
            <button :if={@open_list && not @open_list.is_inbox && not owns_list?(@sidebar, @open_list) && is_nil(@sidebar.mine[@open_list.id]) && @open_list.shared_folder_id && @sidebar.my_folders[@open_list.shared_folder_id]}
                    phx-click="leave_folder" phx-value-id={@open_list.shared_folder_id} id={@dom <> "leave-list-folder"}
                    data-confirm={"“#{@open_list.title}” is yours through a shared folder. Leave the folder? You lose access to every list in it."} class="wx-quiet">Leave Folder</button>
            <button :if={(@pane or @beside != []) and can_share?(assigns)} phx-click="open_sharing" class="wx-quiet wx-wide-only">Share…</button>
            <button :if={@pane or @beside != []} phx-click="close_list" class="wx-quiet wx-wide-only">Close</button>
              </div>
            </details>
          </div>
        </header>
        <p :if={@error} class="wx-error" phx-click="dismiss_error">{@error}</p>
        <div :if={@invitation} class="wx-invitation" id={@dom <> "invitation"}>
          <p class="wx-invitation-ask">{name(@users, elem(@invitation, 0).invited_by_id)} invited you to this list.</p>
          <p class="wx-quiet">You'd join as {elem(@invitation, 0).role}.</p>
          <div>
            <button phx-click="decline" phx-value-kind="list" phx-value-id={elem(@invitation, 0).id} class="wx-quiet">Decline</button>
            <button phx-click="accept" phx-value-kind="list" phx-value-id={elem(@invitation, 0).id}>Accept</button>
          </div>
          <button phx-click="open_report" phx-value-kind="list_invitation" phx-value-id={elem(@invitation, 0).id} class="wx-quiet" id={@dom <> "report-invitation"}>Report or block…</button>
        </div>
        <%!-- As on the Mac and iPhone: the + opens a menu (a photo or a file); so does "/" typed first. --%>
        <WxWeb.QueryField.query_field :if={@query && !@invitation} state={query_state(assigns)} dom={@dom} />
        <div :if={!@invitation and is_nil(@trash) and is_nil(@query)} class="wx-add-wrap" id={@dom <> "add-wrap"} phx-hook="AddMenu" data-chat={@chat_writes}>
          <form phx-submit="add" phx-change="add_typing" class={["wx-add", @add_message && "wx-add-message"]} id={@dom <> "add-form"} phx-hook="ResetOnSubmit" data-to-do={@add_mode == :to_do}>
            <button :if={@add_message} type="button" class="wx-add-menu-button wx-add-to-do" title="Write a to-do instead" aria-label="Write a to-do instead"><.icon name="icon-bubble-left" class="wx-add-plus" /></button>
            <button :if={@mixed and !@add_message} type="button" class="wx-add-menu-button" title="Add a page, photo or file" aria-label="Add a page, photo or file" aria-haspopup="menu" aria-expanded="false">
              <.icon name="icon-plus" class="wx-add-plus" />
            </button>
            <.icon :if={!@mixed} name="icon-plus" class="wx-add-plus" />
            <input name="title" id={@dom <> "add-title"} placeholder={cond do
              @add_message -> "Message #{@title}…"
              @mixed -> "Add a to-do, page, link, or file"
              true -> "Add a to-do…"
            end} autocomplete="off" aria-label={if @add_message, do: "Message #{@title}", else: "Add a to-do"} phx-hook="AddField"
              data-mentions={@chat_writes && mention_names(%{members: chat_members(@chat_people)}, @users, @current_user)} data-mention-owners={@chat_writes && mention_owners(%{members: chat_members(@chat_people)}, @users, @current_user)}
              aria-autocomplete="list" aria-controls={@dom <> "add-mentions"} phx-mounted={JS.ignore_attributes(["aria-activedescendant"])} />
            <input type="hidden" name="linked" id={@dom <> "add-linked"} phx-update="ignore" />
            <button :if={@add_message} class="wx-send" title="Send (or press Return)">Send</button>
            <ul id={@dom <> "add-mentions"} class="wx-mentions" role="listbox" aria-label="Mention" phx-update="ignore" hidden></ul>
          </form>
          <%!-- Chips to tap (as Reminders' quick bar): only what applies (a date typed, taken
               unless it's tapped off; the date, star and who once chosen), then a … menu with every choice
               (Today, Tomorrow, Star, Assign). The field was too cramped with them all as chips.
               Chosen, each is set until the to-do is added. The menu closes with any redraw
               (choosing redraws), as its open isn't kept. --%>
          <div :if={@add_typed || @add_accepted} class="wx-add-dates">
            <button :if={@add_suggestion} type="button" class="wx-add-suggestion wx-add-on" id={@dom <> "add-suggestion"} phx-click="decline_suggestion"
                    aria-pressed="true" title="Don't use this date">
              <.icon name="icon-calendar" /> {elem(@add_suggestion, 0)}
            </button>
            <span :if={@add_accepted} class="wx-add-accepted" id={@dom <> "add-accepted"}>
              <.icon name="icon-calendar" /> {elem(@add_accepted, 0)}
              <button type="button" phx-click="drop_suggestion" aria-label="Remove the date" title="Remove the date"><.icon name="icon-hero-x-mark" /></button>
            </span>
            <button :if={@add_starred} type="button" id={@dom <> "add-starred"} class="wx-add-suggestion wx-add-on" phx-click="toggle_add_star"
                    aria-pressed="true" title="Unstar">
              <.icon name="icon-star-fill" /> Starred
            </button>
            <.add_assign :if={@add_assignee && match?({:list, _}, @view)} current_user={@current_user} dom={@dom} users={@users} view={@view} add_assignee={@add_assignee} />
            <details class="wx-add-more" id={@dom <> "add-more"}>
              <summary class="wx-add-suggestion" aria-label="More choices" title="A date, star or who it's for"><.icon name="icon-ellipsis" /></summary>
              <div class="wx-add-more-menu" role="menu">
                <button :for={{{label, _}, i} <- Enum.with_index(@add_dates)} type="button" role="menuitem" id={@dom <> "add-date-#{i}"}
                        phx-click="accept_date" phx-value-day={i}>
                  <.icon name="icon-calendar" /> {label}
                </button>
                <button :if={@add_accepted} type="button" role="menuitem" id={@dom <> "add-date-remove"} phx-click="drop_suggestion">
                  <.icon name="icon-hero-x-mark" /> Remove Date ({elem(@add_accepted, 0)})
                </button>
                <button :if={@add_suggestion} type="button" role="menuitem" id={@dom <> "add-date-remove"} phx-click="decline_suggestion">
                  <.icon name="icon-hero-x-mark" /> Remove Date ({elem(@add_suggestion, 0)})
                </button>
                <button type="button" role="menuitem" id={@dom <> "add-star"} phx-click="toggle_add_star" aria-pressed={to_string(@add_starred)}>
                  <.icon name={if @add_starred, do: "icon-star-fill", else: "icon-star"} /> {if @add_starred, do: "Unstar", else: "Star"}
                </button>
                <.add_assign :if={is_nil(@add_assignee) && match?({:list, _}, @view)} current_user={@current_user} dom={@dom} users={@users} view={@view} add_assignee={@add_assignee} />
              </div>
            </details>
          </div>
          <form :if={@mixed} phx-change="validate_item_upload" class="wx-item-upload" id={@dom <> "item-upload"}>
            <.live_file_input upload={@uploads.item_file} class="wx-file-input" />
          </form>
          <%!-- Opened and closed in the browser (AddMenu), so a redraw leaves it as it is. --%>
          <div :if={@mixed} class="wx-add-menu" id={@dom <> "add-menu"} role="menu" hidden phx-update="ignore">
            <button type="button" role="menuitem" data-message><.icon name="icon-bubble-left" /> Chat</button>
            <hr data-message />
            <button type="button" role="menuitem" data-page><.icon name="icon-doc-plaintext" /> Page</button>
            <button type="button" role="menuitem" data-accept="image/*"><.icon name="icon-photo" /> Photo</button>
            <button type="button" role="menuitem" data-accept="image/*" data-capture="environment" class="wx-touch-only"><.icon name="icon-camera" /> Take Photo</button>
            <button type="button" role="menuitem" data-accept=""><.icon name="icon-folder" /> Choose File</button>
          </div>
        </div>
        <%!-- Only with something to filter, or the Agents switcher: Group By is in the ⋯ too. --%>
        <div :if={@pills != [] or @agents_view} class="wx-pills" id={@dom <> "pills"} phx-hook="Pills" data-view={elem(@view, 1)}>
          <%!-- Pills that have left the row, for as long as they fade (assets/js/pills.js). --%>
          <div class="wx-pills-gone" id={@dom <> "pills-gone"} data-pills-gone aria-hidden="true" phx-update="ignore"></div>
          <div class="wx-pill-list" role="group" aria-label="Filter items">
          <%!-- The Agents smart list: my agents' to-dos, or every agent's on lists I share. --%>
          <button :for={{scope, label} <- [{"mine", "My agents"}, {"everyone", "Everyone's"}]} :if={@agents_view} type="button" id={@dom <> "agents-#{scope}"}
            class={["wx-pill", @agents_scope == scope && "wx-on"]} phx-click="agents_scope" phx-value-scope={scope} aria-pressed={to_string(@agents_scope == scope)}>{label}</button>
          <%!-- Something picked: a × that shows everything again, then the picked pill (a tag and a kind are one, cut in two). --%>
          <button :if={@filter_on != "all"} type="button" id={@dom <> "filter-clear"} data-pill class="wx-pill wx-pill-round" phx-click="filter" phx-value-id="all" aria-label="Show everything" title="Show everything">
            <.icon name="icon-xmark" />
          </button>
          <button :for={p <- @pills} type="button" id={@dom <> "filter-" <> Base.url_encode64(p.id, padding: false)} data-pill class={["wx-pill", p.on && "wx-on", p.on && Enum.count(@pills, & &1.on) == 2 && "wx-joined"]}
            phx-click="filter" phx-value-id={p.pick} aria-pressed={to_string(p.on)} aria-label={"#{p.label}, #{p.count}"}>{p.label}</button>
          </div>
          <%!-- Group by, pinned at the right end: its menu picks what the rows are grouped by (Wx.Grouping). --%>
          <details :if={@group_choices != []} class={["wx-pill-group", @group_by != "none" && "wx-grouped"]} id={@dom <> "group-by"} phx-mounted={JS.ignore_attributes(["open"])}>
            <summary class="wx-pill wx-pill-round" aria-label={group_words(@group_by)} title={group_words(@group_by)}>
              <.icon name="icon-slider-horizontal-2" />
            </summary>
            <div class="wx-menu" role="menu" aria-label="Group By">
              <div class="wx-menu-note" aria-hidden="true">Group By</div>
              <button :for={by <- @group_choices} type="button" role="menuitemradio" aria-checked={to_string(by == @group_by)}
                phx-click={JS.push("group", value: %{by: by}) |> JS.remove_attribute("open", to: "##{@dom}group-by")}>{Wx.Grouping.label(by)}</button>
            </div>
          </details>
        </div>

        <div :if={MapSet.size(@selected) > 1} class="wx-bulk">
          <span>{MapSet.size(@selected)} selected</span>
          <button phx-click="bulk" phx-value-action="complete">Complete</button>
          <button phx-click="bulk" phx-value-action="star">Star</button>
          <button phx-click="bulk" phx-value-action="today">Due today</button>
          <form phx-change="bulk_move" class="wx-inline">
            <select name="list_id"><option value="">Move to…</option><%= for {folder, lists} <- Wx.ListGroups.groups(@sidebar) do %><optgroup :if={folder} label={folder.title}><option :for={l <- lists} value={l.id}>{l.title}</option></optgroup><option :for={l <- lists} :if={!folder} value={l.id}>{Wx.CommandBar.name(l)}</option><% end %></select>
          </form>
          <button phx-click="bulk" phx-value-action="delete">Delete</button>
          <button phx-click="clear_selection" class="wx-quiet"><.icon name="icon-hero-x-mark" /></button>
        </div>

        <WxWeb.TrashPage.trash :if={@trash} trash={@trash} open={@trashed && @trashed.row.id} unfolded={@unfolded_in_trash} menu={@trash_menu} />
        <div :if={is_nil(@trash)} id={@dom <> "rows"} phx-hook="Rows" data-takes={takes?(assigns) && if(match?({:list, _}, @view), do: "place", else: "whole")} data-reorder-in-group={to_string(reorders_in_group?(@view, @sort, @group_by))} data-reorder={to_string(@group_by in [nil, "none"] and ((match?({:list, _}, @view) and @sort in ~w(shared manual)) or @view in [{:smart, "today"}, {:smart, "tomorrow"}]))}>
          <%= if @groups do %>
            <section :for={{{heading, tasks, section}, n} <- Enum.with_index(@groups)} data-section={section} data-drops={to_string(Wx.GroupReorder.between?(smart_kind(@view)) and Wx.Grouping.takes_drops?(section))}>
              <h2 :if={not foldable?(@view)} class="wx-group">{heading}</h2>
              <h2 :if={foldable?(@view)} class="wx-group">
                <button type="button" class="wx-fold" phx-click="fold_section" phx-value-section={section} aria-expanded={to_string(not folded?(assigns, section))}>
                  <span class="wx-fold-name"><%= if m = section_member(@users, section) do %><.member m={m} /><% else %>{heading}<% end %></span><.icon name="icon-chevron-right-bold-16" class="wx-show-completed-chevron" />
                </button>
              </h2>
              <%!-- Folded, the list stays, empty: a row can still be dropped on the section. --%>
              <ul class="wx-tasks">
                <li :for={t <- if(folded?(assigns, section), do: [], else: tasks)} id={@dom <> row_dom_id(n, t.id)} data-id={t.id} draggable={!t.completed && "true"} class={["wx-task", t.completed && "wx-done", @row_task == t.id && "wx-selected", MapSet.member?(@selected, t.id) && "wx-multi"]}>
                  <.task_row task={t} lists={@lists} view={@view} meta={@row_meta[t.id]} today={@today} epoch={@epoch} file_type={@file_types[t.id]} mark={@link_marks[t.id]} here={@here.capsules[t.id]} here_now={@here_now} names={names(@users)} users={@users} grouped={@group_by in [nil, "list"]} key={"#{@dom}#{n}-#{t.id}"} />
                </li>
              </ul>
            </section>
            <%!-- Grouped and empty: the Inbox's or smart list's line (Wx.EmptyState) when nothing is completed either, as ungrouped. --%>
            <p :if={@groups == [] and not (@completed_search and @done != [])} class="wx-empty" id={@dom <> "empty-state"}>{(@done == [] && (search_empty(assigns) || empty_text(@view, @lists))) || "Nothing here."}</p>
          <% else %>
            <ul class="wx-tasks">
              <li :for={t <- @open} id={@dom <> "t-#{t.id}"} data-id={t.id} draggable="true" class={["wx-task", @row_task == t.id && "wx-selected", MapSet.member?(@selected, t.id) && "wx-multi"]}>
                <.task_row task={t} lists={@lists} view={@view} meta={@row_meta[t.id]} today={@today} epoch={@epoch} file_type={@file_types[t.id]} mark={@link_marks[t.id]} here={@here.capsules[t.id]} here_now={@here_now} names={names(@users)} users={@users} key={@dom <> t.id} />
              </li>
              <%!-- An empty Inbox or smart list says what shows up there (Wx.EmptyState, the same words as the apps). --%>
              <li :if={@open == [] and @done == [] and !@invitation and (search_empty(assigns) || empty_text(@view, @lists))} class="wx-empty" id={@dom <> "empty-state"}>{search_empty(assigns) || empty_text(@view, @lists)}</li>
            </ul>
          <% end %>
          <%!-- A heading with an arrow after it, which turns: right while they're hidden, down while they show. --%>
          <button :if={@done != [] and @view != {:smart, "completed"} and not @completed_search} class="wx-show-completed" phx-click="toggle_completed_list" aria-expanded={to_string(@show_completed)}>
            <span class="wx-completed-name">Completed</span><.icon name="icon-chevron-right-bold-16" class="wx-show-completed-chevron" />
          </button>
          <%!-- Grouped, Completed's rows are in their sections above. --%>
          <ul :if={((@show_completed or @completed_search) and @view != {:smart, "completed"}) or (@view == {:smart, "completed"} and !@groups)} class="wx-tasks">
            <li :for={t <- @done} id={@dom <> "t-#{t.id}"} data-id={t.id} class={["wx-task wx-done", @row_task == t.id && "wx-selected", MapSet.member?(@selected, t.id) && "wx-multi"]}>
              <.task_row task={t} lists={@lists} view={@view} meta={@row_meta[t.id]} today={@today} epoch={@epoch} file_type={@file_types[t.id]} mark={@link_marks[t.id]} here={@here.capsules[t.id]} here_now={@here_now} names={names(@users)} users={@users} key={@dom <> t.id} />
            </li>
          </ul>
        </div>

        <%!-- A row's menu (right-click), where it was clicked: row_menu_items/1. --%>
        <div :if={@row_menu} id={@dom <> "row-menu-#{@row_menu.task.id}"} class="wx-menu wx-row-menu" role="menu" phx-hook="RowMenu" style={"left: #{@row_menu.x}px; top: #{@row_menu.y}px"}
             phx-click-away="close_row_menu" phx-window-keydown="close_row_menu" phx-key="Escape">
          <%= for item <- row_menu_items(@row_menu.task) do %>
            <hr :if={item == :separator} />
            <button :if={match?({"copy-link", _}, item)} type="button" role="menuitem" data-copy={@origin <> Wx.TaskLink.web_path(@row_menu.task.id)} data-copied="Copied"
                    phx-click={JS.dispatch("wx:copy") |> JS.push("close_row_menu")}>Copy Link</button>
            <button :if={is_tuple(item) and elem(item, 0) != "copy-link"} type="button" role="menuitem" phx-click="row_menu_do" phx-value-do={elem(item, 0)}
                    class={elem(item, 0) == "delete" && "wx-menu-danger"}>{elem(item, 1)}</button>
          <% end %>
        </div>
    """
  end

  attr :people, :list, required: true
  attr :users, :map, required: true

  defp here_people(assigns) do
    ~H"""
    <span :for={p <- @people} class={"wx-here" <> if(p.state, do: " wx-#{p.state}", else: "")}
          title={case p.state do
            :active -> "#{member_of(@users, p.user_id).plain} is here"
            :idle -> "#{member_of(@users, p.user_id).plain} is here (idle)"
            nil -> member_of(@users, p.user_id).plain
          end}>
      <.avatar user={@users[p.user_id]} size={30} />
    </span>
    """
  end

  @doc "What a list's ⋯ menu and an invitation open over the page: sharing, inviting, moving, reporting and history."
  def list_dialogs(assigns) do
    ~H"""
      <%!-- Sharing: the same sheet as the apps (Wx.SharingSheet): the people, then the link; Stop sharing… or Leave… beside Done. --%>
      <.dialog :if={@share_list} id={"sharing-#{@epoch}"} title={@share_list.sheet.title} on_close="close_sharing" class="wx-share-sheet">
        <.share_sheet share={@share_list} title={@title} users={@users} current_user={@current_user} />
      </.dialog>
      <.dialog :if={@share_folder} id={"folder-sharing-#{@epoch}"} title={@share_folder.sheet.title} on_close="close_folder_sharing" class="wx-share-sheet">
        <.share_sheet share={@share_folder} title={@sharing_folder.title} users={@users} current_user={@current_user} />
      </.dialog>
      <.dialog :if={@reporting} id="report" title="Report or block" on_close="close_report" class="wx-share-sheet">
        <WxWeb.Reporting.report_form reporting={@reporting} />
      </.dialog>
      <% inviting = if(@inviting == "folder", do: @share_folder, else: @share_list) %>
      <.dialog :if={@inviting && inviting} id={"invite-people-#{@epoch}"} title="Invite people" on_close="close_invite" class="wx-share-sheet">
        <p class="wx-share-subject">{if @inviting == "folder", do: @sharing_folder.title, else: @title}</p>
        <form id="invite-people" phx-submit="invite_people" class="wx-share-form">
          <div class="wx-share-group">
            <label class="wx-share-row">
              <span class="wx-quiet">To:</span>
              <input name="emails" type="email" multiple list="invite-suggestions" placeholder="Name or email address" autocomplete="off" aria-label="To" class="wx-grow" phx-mounted={JS.focus()} />
            </label>
            <label class="wx-share-row">
              <span class="wx-grow">They can</span>
              <select name="role" aria-label="They can"><option :for={r <- inviting.sheet.grantable} value={r} selected={r == "editor"}>{Wx.SharingSheet.verb(r)}</option></select>
            </label>
          </div>
          <datalist id="invite-suggestions"><option :for={s <- inviting.suggestions} value={s.user.email}>{s.user.name}</option></datalist>
          <ul :if={@invite_problems != []} class="wx-share-problems" id="invite-problems"><li :for={p <- @invite_problems}>{p}</li></ul>
          <p :for={email <- @invite_not_here} class="wx-share-problems"><.link href={"/app/settings/people/new?" <> URI.encode_query(email: email)} class="wx-link">Add {email} to this server…</.link></p>
          <%= if inviting.agents_to_add != [] or inviting.suggestions != [] do %>
            <h3 class="wx-share-heading">Suggested</h3>
            <div class="wx-share-group" id="invite-suggested">
              <label :for={a <- inviting.agents_to_add} class="wx-share-row">
                <.avatar user={a} size={26} />
                <span class="wx-grow">{a.name} <span class="wx-quiet">Your agent</span></span>
                <input type="checkbox" name="agents[]" value={a.id} aria-label={"Add #{a.name}"} />
              </label>
              <label :for={s <- inviting.suggestions} class="wx-share-row">
                <.avatar user={s.user} size={26} />
                <span class="wx-grow">{s.user.name} <span class="wx-quiet">{s.context}</span></span>
                <input type="checkbox" name="people[]" value={s.user.email} aria-label={"Add #{s.user.name}"} />
              </label>
            </div>
          <% end %>
          <footer class="wx-share-foot">
            <span class="wx-grow"></span>
            <button type="button" class="wx-quiet" phx-click="close_invite">Cancel</button>
            <button type="submit" id="invite-send">Invite</button>
          </footer>
        </form>
      </.dialog>

      <% asks = trash_question(@trash, @trash_ask) %>
      <.dialog :if={asks} id="trash-ask" title={asks && asks.ask} on_close="trash_cancel">
        <p>{asks.message}</p>
        <div class="wx-row">
          <button type="button" phx-click="trash_cancel" class="wx-quiet">Cancel</button>
          <button type="button" phx-click="trash_confirm" id="trash-confirm" class="wx-danger">{asks.button}</button>
        </div>
      </.dialog>
      <.dialog :if={@move_change} id="move-list" title="Move the list?" on_close="cancel_move">
        <p :if={@move_change.gains == [] and @move_change.loses == []}>Nobody's access changes.</p>
        <p :if={@move_change.gains != []}>Gains access: {Enum.join(@move_change.gains, ", ")}</p>
        <p :if={@move_change.loses != []}>Loses access: {Enum.join(@move_change.loses, ", ")}</p>
        <div class="wx-row">
          <button phx-click="cancel_move" class="wx-quiet">Cancel</button>
          <button phx-click="move_list" id="confirm-move">Move</button>
        </div>
      </.dialog>

      <.history_modal :if={@history} history={@history} users={@users} expanded={@activity_expanded} />
    """
  end

  # The messages at the bottom, one at a time: the last of these that's there is the one shown (app.css).
  attr :connection, :boolean, required: true
  attr :flash, :map, required: true
  attr :reminders, :list, required: true
  attr :undo_completed, :list, required: true
  attr :undo_ids, :list, required: true
  attr :moved, :map, required: true, doc: "the to-dos just moved and the list they went to; nil: none"
  attr :confirm_delete, :any, required: true
  attr :tasks, :list, required: true, doc: "the rows, for their titles"
  defp toasts(assigns) do
    ~H"""
    <Layouts.flash_group flash={@flash} connection={@connection}>
      <:before>
        <div :for={r <- Enum.take(@reminders, 1)} class="wx-toast" id="reminder" role="status">
          <.icon name="icon-bell" class="wx-toast-icon" />
          <span class="wx-toast-words"><span class="wx-sr">Reminder: </span>{r.title}</span>
          <button type="button" phx-click="open_reminder">Open</button>
          <button type="button" phx-click="close_reminder" class="wx-toast-close" aria-label="Close"><.icon name="icon-hero-x-mark" class="wx-toast-icon" /></button>
        </div>
        <button :if={@undo_completed != []} type="button" class="wx-toast" id="undo-complete" phx-click="undo_complete">
          <span class="wx-sr">{undo_sentence("Completed", @undo_completed, @tasks)}. </span><.icon name="icon-arrow-uturn-backward" class="wx-toast-icon" />{Wx.Toast.undo(length(@undo_completed))}
        </button>
        <button :if={@undo_ids != []} type="button" class="wx-toast" id="undo-delete" phx-click="undo">
          <span class="wx-sr">{undo_sentence("Deleted", @undo_ids, [])}. </span><.icon name="icon-arrow-uturn-backward" class="wx-toast-icon" />{Wx.Toast.undo(length(@undo_ids))}
        </button>
        <button :if={@moved} type="button" class="wx-toast" id="moved" phx-click="follow_moved" aria-label={"#{Wx.Toast.sentence("Moved", @moved.titles)} to #{@moved.name}"}>
          <.icon name="icon-arrow-right" class="wx-toast-icon" /><span class="wx-toast-words">{Wx.Toast.moved(@moved.name)}</span>
        </button>
      </:before>
      <%!-- ⌘⌫ asks here, in place (no browser dialog): Delete has the focus, so Return deletes and Esc doesn't. --%>
      <div :if={@confirm_delete} class="wx-toast wx-confirm" id="confirm-delete" role="alertdialog" aria-labelledby="confirm-delete-ask">
        <span id="confirm-delete-ask" class="wx-toast-words">{delete_question(@confirm_delete, @tasks)}</span>
        <button type="button" phx-click="cancel_delete" id="confirm-delete-no">Cancel</button>
        <button type="button" phx-click="confirm_delete" id="confirm-delete-yes" class="wx-danger" phx-mounted={JS.focus()}>Delete</button>
      </div>
    </Layouts.flash_group>
    """
  end

  @doc """
  A member as drawn (Wx.MemberName): from the users by id. `agent_name` is for one of `me`'s
  own agents that isn't among them yet (Assign offers it before it's on the list): mine, so
  its owner is me.
  """
  def member_of(users, id, agent_name \\ nil, me \\ nil) do
    case {Wx.MemberName.for_user(users, id), agent_name, me} do
      {%{} = m, _, _} -> m
      {nil, n, %{name: mine}} when is_binary(n) -> Wx.MemberName.of(n, true, mine)
      _ -> Wx.MemberName.of(agent_name || name(users, id), false, nil)
    end
  end

  # Back on a phone: up one, replacing this entry (or the browser's own back, when that's
  # where it goes: assets/js/phone.js).
  attr :to, :string, required: true
  attr :id, :string, required: true
  slot :inner_block, required: true

  def back(assigns) do
    ~H"""
    <.link patch={@to} replace id={@id} class="wx-back"><.icon name="icon-chevron-backward" /><span class="wx-back-label">{render_slot(@inner_block)}</span></.link>
    """
  end

  # A member's name as drawn everywhere: an agent's, then whose it is in the secondary colour
  # ("Claude for Wx" Ann); a screen reader hears "Claude for Wx, Ann's agent".
  attr :m, :map, required: true

  def member(assigns) do
    ~H"""
    <span class="wx-member">{@m.name}<span :if={@m.owner} class="wx-owner" aria-hidden="true"> {@m.owner}</span><span :if={@m.spoken != @m.name} class="wx-sr">{String.replace_prefix(@m.spoken, @m.name, "")}</span></span>
    """
  end

  # A Group by section of someone's to-dos (by person or agent): who it is, to draw whose agent; nil otherwise.
  # What the Group by button says (WxCore's GroupPill.accessibilityLabel).
  defp group_words("none"), do: "Group by"
  defp group_words(by), do: "Grouped by " <> String.downcase(Wx.Grouping.label(by))

  defp section_member(users, "person:" <> id), do: Wx.MemberName.for_user(users, id)
  defp section_member(users, "agent:" <> id), do: Wx.MemberName.for_user(users, id)
  defp section_member(_users, _section), do: nil

  # The When pill's popover: a header with the due
  # day, Today / Tomorrow / Next week, a card with the month and Repeat to-do
  # (a menu at its right), a card with Remind me (a switch; its summary under
  # the label; on: the day menu and the time, Custom's date and time under a
  # full-width menu). Everything saves as it's picked; browsing months writes nothing.
  attr :task, :map, required: true
  attr :reminder, :map, default: nil
  attr :today, :any, required: true
  attr :zone, :string, default: "Etc/UTC"
  attr :start_week, :string, default: "monday"
  attr :month, :any, default: nil
  attr :problem, :string, default: nil
  # Custom… was picked (the editor stays open while it's used, whatever it makes).
  attr :custom, :boolean, default: false

  def when_controls(assigns) do
    %{task: task, today: today, reminder: r, zone: zone} = assigns
    month = Date.beginning_of_month(assigns.month || task.due_date || today)
    weeks = Wx.When.weeks(month, assigns.start_week)
    days = List.flatten(weeks)
    focus = Enum.find([task.due_date, today, month], &(&1 && &1.month == month.month && &1.year == month.year))
    now = DateTime.utc_now()

    # My reminder as the summary reads it: relative (offset, time) or fixed (its day and time where it was set).
    rule =
      cond do
        is_nil(r) -> nil
        r.mode == "relative" and task.due_date -> %{mode: "relative", day_offset: r.day_offset, local_time: r.local_time}
        true -> r |> when_local(zone) |> then(fn {d, t} -> %{mode: "fixed", local_date: d, local_time: t} end)
      end

    time = rule && rule.local_time
    # A choice that would fire in the past is shown but can't be picked.
    past? = fn date, t -> DateTime.compare(Wx.ReminderRule.at(date, t, zone), now) == :lt end

    offsets =
      for {label, n} <- Wx.When.offset_choices(),
          do: %{
                label: label,
                offset: n,
                date: task.due_date && Wx.When.short_date(Date.add(task.due_date, n), today),
                on: match?(%{mode: "relative", day_offset: ^n}, rule),
                off: task.due_date && past?.(Date.add(task.due_date, n), time || ~T[09:00:00])
              }

    fixed_day = (rule && rule[:local_date]) || task.due_date || today

    assigns =
      assign(assigns,
        heading: Wx.When.heading(task.due_date, today, not is_nil(r)),
        month: month,
        weeks: weeks,
        days: days,
        focus: focus,
        weekdays: Wx.When.weekday_order(assigns.start_week),
        repeat: repeat_value(task),
        repeat_choices: repeat_choices(task),
        custom: assigns.custom or Wx.When.custom_shown?(repeat_of(task)),
        repeat_label: Wx.When.repeat_label(task.recurrence_type, task.recurrence_interval, task.recurrence_days),
        units: [{"day", "day", "days"}, {"week", "week", "weeks"}, {"month", "month", "months"}, {"year", "year", "years"}],
        # (On weekdays, or counted from the day it's completed, the reminder's weekday changes: none to name.)
        remind_label: Wx.When.summary(rule, task.due_date, unless(task.recurrence_days || task.recurrence_from, do: task.recurrence_type), task.recurrence_interval, today),
        # The day the reminder fires on, as the day row shows it at its right.
        remind_day: rule && Wx.When.short_date(if(rule.mode == "relative", do: Date.add(task.due_date, rule.day_offset), else: rule.local_date), today),
        rule: rule,
        time: time && time |> Time.to_iso8601() |> String.slice(0, 5),
        offsets: offsets,
        fixed_day: Date.to_iso8601(fixed_day),
        zone_note: r && zone_note(r, zone),
        snooze_note: r && Wx.When.snooze_note(r, zone),
        anything: task.due_date || task.recurrence_type || r
      )

    ~H"""
    <div class="wx-when-pop" id="when-popover" phx-hook="WhenPopover" role="dialog" aria-labelledby="when-heading">
      <div class="wx-when-head">
        <.when_icon name="calendar-days" class="wx-when-head-icon" />
        <h2 id="when-heading" class={["wx-when-title", is_nil(@task.due_date) && "wx-when-title-empty"]}>{@heading}</h2>
        <button :if={@anything} type="button" class="wx-when-clear" phx-click="when_clear_all">Clear All</button>
        <button type="button" class="wx-when-close" aria-label="Close" phx-click={JS.remove_attribute("open", to: "#when-chip") |> JS.focus(to: "#when-chip summary")}>
          <.when_icon name="x" />
        </button>
      </div>

      <section class="wx-when-card">
        <div class="wx-when-month">
          <h3 id="when-month-title" aria-live="polite">{Calendar.strftime(@month, "%B %Y")}</h3>
          <button type="button" class="wx-when-step" aria-label="Previous month" phx-click="when_month" phx-value-step="-1"><.when_icon name="chevron-left" /></button>
          <button type="button" class="wx-when-step" aria-label="Next month" phx-click="when_month" phx-value-step="1"><.when_icon name="chevron-right" /></button>
        </div>
        <div class="wx-when-grid" id="when-grid" role="grid" aria-labelledby="when-month-title" phx-hook="WhenGrid" data-month={Date.to_iso8601(@month)}>
          <div class="wx-when-weekdays" role="row">
            <span :for={wd <- @weekdays} role="columnheader" title={weekday_name(wd)} aria-label={weekday_name(wd)}>{String.slice(weekday_name(wd), 0, 2)}</span>
          </div>
          <div :for={week <- @weeks} class="wx-when-week" role="row">
            <span :for={d <- week} role="gridcell" aria-selected={to_string(d == @task.due_date)}>
              <button type="button" data-day={Date.to_iso8601(d)} tabindex={if d == @focus, do: "0", else: "-1"}
                      class={["wx-when-day", d.month != @month.month && "wx-when-out", d == @today && "wx-when-today", d == @task.due_date && "wx-when-due"]}
                      aria-current={d == @today && "date"} aria-pressed={to_string(d == @task.due_date)}
                      aria-label={day_words(d, @today, @task.due_date)}
                      phx-click="set_due" phx-value-due={if d == @task.due_date, do: "", else: Date.to_iso8601(d)}>{d.day}</button>
            </span>
          </div>
        </div>
      </section>

      <section class="wx-when-card">
        <div class="wx-when-row" id="when-remind">
          <.when_icon name="bell" class="wx-when-row-icon" />
          <span class="wx-when-row-label" id="when-remind-label">Remind Me</span>
          <button type="button" role="switch" class="wx-when-switch" id="when-remind-switch" aria-checked={to_string(!is_nil(@rule))}
                  aria-labelledby="when-remind-label" aria-describedby={@rule && "when-remind-summary"} phx-click="when_remind_switch"></button>
          <span :if={@rule} class="wx-when-hidden" id="when-remind-summary">{@remind_label}</span>
        </div>
        <div :if={@rule} class="wx-when-remind" id="when-remind-menu" role="group" aria-label="Remind Me">
          <div class="wx-when-line">
            <.when_offsets :if={@task.due_date} offsets={@offsets} custom={@rule.mode == "fixed"} />
            <span :if={is_nil(@task.due_date)} class="wx-when-line-label">Date</span>
            <span :if={@task.due_date && @rule.mode == "relative"} class="wx-when-line-value" id="when-remind-day">{@remind_day}</span>
            <.when_day :if={is_nil(@task.due_date) or @rule.mode == "fixed"} day={@fixed_day} time={@time} today={@today} label={@remind_day}
                       custom={!is_nil(@task.due_date)} />
          </div>
          <div class="wx-when-line">
            <label class="wx-when-line-label" for="when-clock-input">Time</label>
            <form class="wx-when-clock" id="when-clock" phx-change="when_time">
              <input type="time" id="when-clock-input" name="time" value={@time} required aria-label="Reminder time" />
            </form>
          </div>
          <p :if={@snooze_note} class="wx-when-note"><.when_icon name="bell" />{@snooze_note}</p>
          <p :if={@zone_note} class="wx-when-note"><.when_icon name="globe" />{@zone_note}</p>
          <p :if={@problem} class="wx-when-problem" role="alert">{@problem}</p>
        </div>
      </section>

      <section class="wx-when-card">
        <form class="wx-when-row" id="when-repeat" phx-change="set_repeat">
          <.when_icon name="repeat-2" class="wx-when-row-icon" />
          <label class="wx-when-row-label" for="when-repeat-select">Repeat</label>
          <span class="wx-when-menu-value wx-when-repeat">
            <select id="when-repeat-select" name="repeat">
              <option :for={{label, value} <- @repeat_choices} value={value} selected={not @custom and @repeat == value}>{label}</option>
              <option value="custom" selected={@custom}>Custom…</option>
            </select>
            <.when_icon name="chevrons-up-down" class="wx-when-updown" />
          </span>
        </form>
        <div :if={@custom and @task.recurrence_type} class="wx-when-custom" id="when-custom">
          <form class="wx-when-row" id="when-custom-every" phx-change="repeat_custom">
            <label class="wx-when-row-label" for="when-every">Every</label>
            <input id="when-every" class="wx-when-every" name="every" type="number" min="1" max="99" inputmode="numeric"
                   value={@task.recurrence_interval || 1} phx-debounce="400" aria-label="Every how many" />
            <span class="wx-when-menu-value wx-when-unit">
              <select id="when-unit" name="unit" aria-label="Unit">
                <option :for={{value, one, many} <- @units} value={value} selected={@task.recurrence_type == value}>{if (@task.recurrence_interval || 1) == 1, do: one, else: many}</option>
              </select>
              <.when_icon name="chevrons-up-down" class="wx-when-updown" />
            </span>
          </form>
          <div :if={@task.recurrence_type == "week"} class="wx-when-repeat-days" id="when-repeat-days" role="group" aria-label="On">
            <button :for={wd <- @weekdays} type="button" class={["wx-when-weekday", wd in (@task.recurrence_days || []) && "wx-when-weekday-on"]}
                    phx-click="repeat_day" phx-value-day={wd} aria-pressed={to_string(wd in (@task.recurrence_days || []))}
                    aria-label={weekday_name(wd)} title={weekday_name(wd)}>{String.first(weekday_name(wd))}</button>
          </div>
          <p class="wx-when-repeat-result" id="when-repeat-result">{@repeat_label}</p>
        </div>
        <form :if={@task.recurrence_type} class="wx-when-row wx-when-from" id="when-repeat-from" phx-change="repeat_from">
          <label class="wx-when-row-label" for="when-repeat-from-select">Counts from</label>
          <span class="wx-when-menu-value wx-when-repeat">
            <select id="when-repeat-from-select" name="from">
              <option value="due" selected={@task.recurrence_from != "completed"}>Due date</option>
              <option value="completed" selected={@task.recurrence_from == "completed"}>Completion date</option>
            </select>
            <.when_icon name="chevrons-up-down" class="wx-when-updown" />
          </span>
        </form>
      </section>
    </div>
    """
  end

  # The day menu: Same day, days before (dates in their titles; past ones can't be picked), Custom…
  # Its value in the accent with ⌃⌄, at the line's left.
  attr :offsets, :list, required: true
  attr :custom, :boolean, required: true

  defp when_offsets(assigns) do
    ~H"""
    <form class="wx-when-menu-value wx-when-offset" id="when-offset" phx-change="when_offset">
      <select name="offset" aria-label="Remind me on">
        <option :for={o <- @offsets} value={o.offset} selected={o.on} disabled={o.off && !o.on} title={o.date}>{o.label}</option>
        <option value="custom" selected={@custom}>Custom…</option>
      </select>
      <.when_icon name="chevrons-up-down" class="wx-when-updown" />
    </form>
    """
  end

  # "New York time · 00:00 in Berlin": a reminder set in another zone than the viewer's.
  defp zone_note(r, zone) do
    if Wx.ReminderRule.known_zone?(r.time_zone) and r.time_zone != zone and zone != "Etc/UTC" do
      here = r.remind_at |> DateTime.shift_zone!(zone) |> Calendar.strftime("%H:%M")
      "#{zone_city(r.time_zone)} time · #{here} in #{zone_city(zone)}"
    end
  end

  defp zone_city(zone), do: zone |> String.split("/") |> List.last() |> String.replace("_", " ")

  # A fixed reminder's day (Custom, or any reminder on an undated to-do): a button with the day and a
  # calendar icon (the date input under it opens the browser's calendar); its time goes along unchanged.
  attr :day, :string, required: true
  attr :time, :string, required: true
  attr :today, :any, required: true
  attr :label, :string, required: true
  attr :custom, :boolean, default: false

  defp when_day(assigns) do
    ~H"""
    <form class={["wx-when-datebutton", @custom && "wx-when-custom"]} id="when-fixed" phx-change="when_fixed">
      <span aria-hidden="true">{@label}</span>
      <.when_icon name="calendar-days" />
      <input type="date" name="date" value={@day} min={Date.to_iso8601(@today)} required aria-label="Reminder date" />
      <input type="hidden" name="time" value={@time} />
    </form>
    """
  end

  # The date popover's icons: our own drawings (assets/icons), by the names the popover uses.
  # Whole class names: Tailwind makes only the icon classes it finds written out.
  @when_icons %{
    "calendar-days" => "icon-calendar",
    "x" => "icon-hero-x-mark",
    "chevron-left" => "icon-chevron-left",
    "chevron-right" => "icon-chevron-right",
    "chevron-up" => "icon-chevron-up",
    "chevron-down" => "icon-chevron-down",
    "repeat-2" => "icon-arrow-trianglehead-2-clockwise",
    "bell" => "icon-bell",
    "clock-3" => "icon-clock",
    "check" => "icon-checkmark",
    "chevrons-up-down" => "icon-chevron-down",
    "globe" => "icon-globe"
  }

  attr :name, :string, required: true
  attr :class, :string, default: nil

  defp when_icon(assigns) do
    assigns = assign(assigns, :icon, Map.fetch!(@when_icons, assigns.name))

    ~H"""
    <span class={[@icon, "wx-when-icon", @class]} aria-hidden="true" />
    """
  end

  # Repeat to-do's choices as {label, "type:n"}, with a repeat set elsewhere (every 3 months) kept and shown.
  defp repeat_choices(task) do
    choices = for {label, type, n} <- Wx.When.repeat_choices(), do: {label, if(type, do: "#{type}:#{n}", else: "")}
    current = repeat_value(task)
    if Enum.any?(choices, &(elem(&1, 1) == current)), do: choices, else: choices ++ [{Wx.When.repeat_label(task.recurrence_type, task.recurrence_interval), current}]
  end

  @weekday_names ~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday)
  defp weekday_name(n), do: Enum.at(@weekday_names, n - 1)

  # A day's spoken words: "Monday, December 14, 2026", with today and due.
  defp day_words(d, today, due) do
    [Calendar.strftime(d, "%A, %B %-d, %Y"), d == today && "today", d == due && "due"] |> Enum.filter(& &1) |> Enum.join(", ")
  end

  defp when_local(r, zone) do
    zone = if Wx.ReminderRule.known_zone?(r.time_zone), do: r.time_zone, else: zone
    local = DateTime.shift_zone!(r.remind_at, zone)
    {DateTime.to_date(local), %{DateTime.to_time(local) | microsecond: {0, 0}}}
  end

  @doc "The When pill's words: the due day, with my reminder's time when it's that day, or the reminder's own day when it differs (nil: nothing planned)."
  def when_label(%{task: %{due_date: nil}, reminder: nil}, _today, _zone), do: nil

  def when_label(%{task: task, reminder: reminder}, today, zone) do
    day = task.due_date && due_label(task.due_date, today)

    case reminder && when_local(%{reminder | remind_at: Wx.ReminderRule.rings_at(reminder)}, zone) do
      nil -> day
      {d, t} when d == task.due_date -> "#{day} #{Calendar.strftime(t, "%H:%M")}"
      {d, t} when is_nil(day) -> "#{due_label(d, today)} #{Calendar.strftime(t, "%H:%M")}"
      # A reminder on another day reads apart from the due day: "Monday · Tomorrow 18:00".
      {d, t} -> "#{day} · #{due_label(d, today)} #{Calendar.strftime(t, "%H:%M")}"
    end
  end

  # The question about this to-do, in Assign or over the comment.
  defp asking_agent(%{chat: false, task_id: id, for: place} = ask, %{task: %{id: id}}, place), do: ask
  defp asking_agent(_, _, _), do: nil

  # "Add Robin to “Garden”?", before an agent offered in a list with none is added to it.
  def agent_ask(assigns) do
    ~H"""
    <div class="wx-row wx-confirm wx-agent-ask" id="agent-ask">
      <span class="wx-grow">{WxWeb.AgentsPane.words_for(:add, @ask.agent.name, @ask.place)}</span>
      <button type="button" phx-click="agent_ask_cancel">Cancel</button>
      <button type="button" class="wx-agent-add" phx-click="agent_ask_add" phx-mounted={JS.focus()}>Add</button>
    </div>
    """
  end

  # The Who pill's popover: everyone it can be assigned to, a check by who has it; picking them again unassigns.
  attr :task, :map, required: true
  attr :assignable, :list, required: true
  attr :users, :map, required: true
  attr :current_user, :map, default: nil
  attr :offers, :map, default: nil
  attr :ask, :map, default: nil

  def assign_control(assigns) do
    ~H"""
    <div class="wx-assign" role="group" aria-label="Assign to">
      <button :for={{id, agent_name} <- @assignable} type="button" class={["wx-assign-row", id == @task.assignee_id && "wx-on"]}
              phx-click="assign" phx-value-assignee={if id == @task.assignee_id, do: "", else: id} aria-pressed={to_string(id == @task.assignee_id)}>
        <.avatar user={@users[id]} users={@users} size={24} />
        <span class="wx-grow"><.member m={member_of(@users, id, agent_name, @current_user)} /></span>
        <.icon :if={id == @task.assignee_id} name="icon-checkmark" class="wx-assign-check" />
      </button>
      <button :for={o <- (@offers && @offers.offers) || []} type="button" class="wx-assign-row wx-assign-offer" id={"assign-offer-#{o.id || "new"}"}
              phx-click="ask_agent" phx-value-agent={o.id || ""} phx-value-for="assign">
        <.icon name="icon-plus" class="wx-nav-icon" /> <span class="wx-grow">{o.title}</span>
      </button>
      <.agent_ask :if={@ask} ask={@ask} />
      <p :if={length(@assignable) < 2} class="wx-menu-note">Share the list to assign others</p>
    </div>
    """
  end

  @doc "A comment's time: its time when it's from today, else its day (with the year when not this year)."
  def comment_when(%{created_at: %DateTime{} = at}, today, offset) do
    local = DateTime.add(at, offset)
    date = DateTime.to_date(local)

    cond do
      date == today -> Calendar.strftime(local, "%H:%M")
      date.year == today.year -> Calendar.strftime(local, "%b %-d")
      true -> Calendar.strftime(local, "%b %-d, %Y")
    end
  end

  def comment_when(_comment, _today, _offset), do: ""

  # Who a new to-do is for: a chip once chosen (with No one to take it off), else in the … menu.
  attr :current_user, :map, required: true
  attr :users, :map, required: true
  attr :dom, :string, default: ""
  attr :view, :any, required: true
  attr :add_assignee, :string, default: nil

  defp add_assign(assigns) do
    ~H"""
    <form id={@dom <> "add-assign"} phx-change="add_assign" class={["wx-add-suggestion", "wx-add-assign", @add_assignee && "wx-add-on"]}>
      <.icon name="icon-person-crop-circle" />
      <select name="assignee" aria-label="Assign it to">
        <option value="" selected={is_nil(@add_assignee)}>{if @add_assignee, do: "No one", else: "Assign To…"}</option>
        <option :for={{id, name} <- add_people(@current_user, @users, @view)} value={id} selected={id == @add_assignee}>{name}</option>
      </select>
    </form>
    """
  end

  @doc "The Who chip's words: Who, Me, or their name."
  def who_label(nil, _me, _users), do: "Who"
  def who_label(id, %{id: id}, _users), do: "Me"
  def who_label(id, _me, users), do: name(users, id)

  # A text block on the detail page: its own textarea keyed by the block's id
  # (assets/js/page.js, PageText). `end` is the field after everything, whose
  # id is the text block its first save makes. `prev` is the object drawn just
  # before it, which Backspace at its start selects.
  attr :id, :string, required: true
  attr :text, :string, required: true
  attr :style, :string, default: nil
  attr :prev, :map, default: nil
  attr :placeholder, :boolean, default: false
  attr :at_end, :boolean, default: false

  def page_text(assigns) do
    ~H"""
    <div class={["wx-page-textwrap", @style && "wx-style-#{@style}"]}>
      <ol :if={@style in ~w(bullet number)} class="wx-page-gutter" aria-hidden="true">
        <li :for={{level, n, _} <- Wx.PageBlocks.items(@text, @style)} style={"--level: #{level}"}>{Wx.PageBlocks.marker(@style, level, n)}</li>
      </ol>
      <textarea id={"page-text-#{@id}"} class="wx-page-text" phx-hook="PageText" data-block={@id} data-end={@at_end && "1"} data-style={@style} rows="1"
                data-prev-dom={@prev && @prev.dom} data-prev-kind={@prev && @prev.kind} data-prev-id={@prev && @prev.id}
                aria-label={if @at_end, do: "Write after everything", else: "Page"}
                placeholder={if @placeholder, do: "Write something here", else: ""}>{"\n" <> @text}</textarea>
    </div>
    """
  end

  # Through the block's hook (assets/js/page.js), which puts the caret where the reply says.
  defp write_above(kind, id), do: JS.dispatch("wx:write-above", detail: %{kind: kind, id: id})

  attr :block, :string, required: true

  def page_divider(assigns) do
    ~H"""
    <div class="wx-page-block wx-page-divider" id={"page-divider-#{@block}"} phx-hook="PageBlock" role="separator" data-page-kind="divider" data-page-id={@block}>
      <hr />
      <button class="wx-quiet wx-page-x" phx-click="page_delete" phx-value-kind="divider" phx-value-id={@block} aria-label="Remove the divider" title="Remove"><.icon name="icon-hero-x-mark" /></button>
      <.page_menu dom={"page-divider-#{@block}"}>
        <button type="button" phx-click={write_above("divider", @block)}>Write Above</button>
        <button type="button" phx-click="page_delete" phx-value-kind="divider" phx-value-id={@block}>Delete</button>
      </.page_menu>
    </div>
    """
  end

  # A file item's file above its page: a picture shows, anything else by name; it opens in a tab.
  attr :file, :map, required: true

  def own_file_view(assigns) do
    ~H"""
    <a :if={String.starts_with?(@file.content_type || "", "image/") and @file.state == "ready"} href={"/files/#{@file.id}"} target="_blank" class="wx-preview wx-own-file-picture"><img src={"/files/#{@file.id}"} alt={@file.name} loading="lazy" /></a>
    <a :if={not (String.starts_with?(@file.content_type || "", "image/") and @file.state == "ready")} href={"/files/#{@file.id}"} target="_blank" class="wx-preview wx-preview-file" aria-label={"Open #{@file.name}"}>
      <span class="wx-doc" aria-hidden="true"><span class="wx-doc-type">{file_type_label(@file)}</span></span>
    </a>
    <p class="wx-preview-meta">
      <a href={"/files/#{@file.id}"} target="_blank">{@file.name}</a> · {div((@file.byte_size || 0) + 1023, 1024)} KB{if @file.state != "ready", do: " · uploading"}
    </p>
    """
  end

  # The type on a file's sheet: its extension ("PDF"), else FILE.
  defp file_type_label(%{name: name}) when is_binary(name) do
    case Path.extname(name) do
      "." <> ext when ext != "" -> ext |> String.upcase() |> String.slice(0, 4)
      _ -> "FILE"
    end
  end

  defp file_type_label(_file), do: "FILE"

  # A comment's text: links and inline Markdown (Wx.CommentText, the same on
  # every client). Each span is escaped text in an element; never HTML from
  # the comment. On one line: the paragraph keeps white space as typed.
  attr :spans, :list, required: true, doc: "Wx.LinkedText.spans/2; `mention: true` is someone's name in a message"

  def comment_text(assigns) do
    # Where each link opens: a to-do's or list's link (wx://…) its page here, others a new tab.
    spans =
      for s <- assigns.spans do
        case s[:link] && Wx.CommentText.web_href(s.link) do
          {href, where} -> Map.merge(s, %{link: href, new_tab: where == :new_tab})
          _ -> Map.delete(s, :link)
        end
      end

    assigns = assign(assigns, :spans, spans)

    ~H"""
    <%= for s <- @spans do %><%= cond do %><% s[:link] && s.new_tab -> %><a href={s.link} target="_blank" rel="noopener noreferrer" class="wx-comment-link"><.comment_span span={s} /></a><% s[:link] -> %><.link patch={s.link} class="wx-comment-link"><.comment_span span={s} /></.link><% s[:mention] -> %><span class="wx-mention"><.comment_span span={s} /></span><% true -> %><.comment_span span={s} /><% end %><% end %>
    """
  end

  # A span's text inside an element for each style that's on: strong, em, code.
  attr :span, :map, required: true
  attr :marks, :list, default: [:bold, :italic, :code]

  defp comment_span(%{marks: []} = assigns), do: ~H"{@span.text}"

  defp comment_span(%{marks: [mark | rest]} = assigns) do
    assigns = assign(assigns, mark: if(assigns.span[mark], do: mark), rest: rest)

    ~H"""
    <%= case @mark do %><% :bold -> %><strong><.comment_span span={@span} marks={@rest} /></strong><% :italic -> %><em><.comment_span span={@span} marks={@rest} /></em><% :code -> %><code><.comment_span span={@span} marks={@rest} /></code><% nil -> %><.comment_span span={@span} marks={@rest} /><% end %>
    """
  end

  # The menu a block opens on right-click (PageBlock in assets/js/page.js).
  attr :dom, :string, required: true
  slot :inner_block, required: true

  # Its actions on a right-click, and from a ⋯ where there's no mouse (assets/js/page.js opens it).
  def page_menu(assigns) do
    ~H"""
    <button type="button" class="wx-page-more" aria-label="Options" aria-haspopup="menu"><.icon name="icon-ellipsis" class="size-5" /></button>
    <div class="wx-menu wx-page-menu" id={"#{@dom}-menu"} role="menu" hidden phx-mounted={JS.ignore_attributes(["hidden", "style", "popover"])}>
      {render_slot(@inner_block)}
    </div>
    """
  end

  # One block on the detail page: a subtask (tick, rename, make a to-do,
  # remove), a file (remove) or a link (copy, rename, remove). Each
  # has its actions on right-click too, Delete among them, and an ✕ on hover.
  attr :kind, :string, required: true
  attr :row, :map, required: true

  def page_block(%{kind: "subtask"} = assigns) do
    ~H"""
    <div class={["wx-page-block wx-subtask", @row.completed && "wx-done"]} id={"page-sub-#{@row.id}"} phx-hook="PageBlock" data-row={@row.id} data-page-kind="subtask" data-page-id={@row.id}>
      <input type="checkbox" checked={@row.completed} phx-click="toggle_subtask" phx-value-id={@row.id} aria-label={"Toggle #{@row.title}"} />
      <form phx-submit="rename_subtask" class="wx-grow" id={"page-sub-form-#{@row.id}-#{@row.revision}"}>
        <input type="hidden" name="subtask_id" value={@row.id} />
        <input name="title" id={"page-sub-title-#{@row.id}"} value={@row.title} aria-label="Subtask" data-page-sub="1" data-id={@row.id}
               phx-focus="begin_subtask" phx-blur="rename_subtask_blur" phx-value-id={@row.id} />
      </form>
      <button class="wx-quiet wx-sub-action" phx-click="promote_subtask" phx-value-id={@row.id} title="Make a To-Do" aria-label={"Make #{@row.title} a to-do"}><.icon name="icon-arrow-up-left" /></button>
      <button class="wx-quiet wx-sub-action wx-page-x" phx-click="delete_subtask" phx-value-id={@row.id} title="Remove" aria-label={"Remove #{@row.title}"}><.icon name="icon-hero-x-mark" /></button>
      <.page_menu dom={"page-sub-#{@row.id}"}>
        <button type="button" phx-click="toggle_subtask" phx-value-id={@row.id}>{if @row.completed, do: "Mark as Not Done", else: "Complete"}</button>
        <button type="button" phx-click={JS.focus(to: "#page-sub-title-#{@row.id}")}>Rename</button>
        <button type="button" phx-click="promote_subtask" phx-value-id={@row.id}>Make a To-Do</button>
        <button type="button" phx-click={write_above("subtask", @row.id)}>Write Above</button>
        <button type="button" phx-click="page_delete" phx-value-kind="subtask" phx-value-id={@row.id}>Delete</button>
      </.page_menu>
    </div>
    """
  end

  def page_block(%{kind: "file"} = assigns) do
    ~H"""
    <div class="wx-page-block wx-page-file" id={"page-file-#{@row.id}"} phx-hook="PageBlock" data-page-kind="file" data-page-id={@row.id}>
      <a :if={String.starts_with?(@row.content_type || "", "image/") and @row.state == "ready"} href={"/files/#{@row.id}"} target="_blank"><img class="wx-thumb" src={"/files/#{@row.id}"} alt={@row.name} loading="lazy" /></a>
      <span :if={not (String.starts_with?(@row.content_type || "", "image/") and @row.state == "ready")} class="wx-kind" aria-hidden="true"><.icon name="icon-doc" class="wx-line-icon" /></span>
      <a href={"/files/#{@row.id}"} target="_blank" class="wx-grow">{@row.name}</a>
      <span class="wx-quiet">{div((@row.byte_size || 0) + 1023, 1024)} KB{if @row.state != "ready", do: " · uploading"}</span>
      <button class="wx-quiet wx-page-x" phx-click="remove_file" phx-value-id={@row.id} data-confirm={"Remove “#{@row.name}”?"} aria-label={"Remove #{@row.name}"}><.icon name="icon-hero-x-mark" /></button>
      <.page_menu dom={"page-file-#{@row.id}"}>
        <a href={"/files/#{@row.id}"} target="_blank" role="menuitem">Open</a>
        <button type="button" phx-click={write_above("file", @row.id)}>Write Above</button>
        <button type="button" phx-click="page_delete" phx-value-kind="file" phx-value-id={@row.id}>Delete</button>
      </.page_menu>
    </div>
    """
  end

  def page_block(%{kind: "link"} = assigns) do
    ~H"""
    <div class="wx-page-block wx-page-link" id={"page-link-#{@row.id}"} phx-hook="PageBlock" data-page-kind="link" data-page-id={@row.id}>
      <span class="wx-kind" aria-hidden="true">{link_mark(@row.url)}<.icon :if={!link_mark(@row.url)} name="icon-link-16" class="wx-line-icon" /></span>
      <a href={@row.url} target="_blank" rel="noopener noreferrer" title={@row.url} class="wx-grow">{link_label(@row)}</a>
      <span :if={@row.title} class="wx-quiet">{link_place(@row)}</span>
      <%!-- As the Mac's right-click: copy the address, rename. --%>
      <details class="wx-more wx-link-more" id={"link-more-#{@row.id}-#{@row.revision}"}>
        <summary aria-label={"More for #{link_label(@row)}"} title="More"><.icon name="icon-ellipsis" class="size-5" /></summary>
        <div class="wx-menu">
          <button type="button" id={"copy-link-#{@row.id}"} data-copy={@row.url} phx-click={JS.dispatch("wx:copy")}>Copy Address</button>
          <form phx-submit="rename_link" id={"rename-link-#{@row.id}-#{@row.revision}"}>
            <input type="hidden" name="link_id" value={@row.id} /><input type="hidden" name="base" value={@row.title || ""} />
            <input name="title" value={@row.title || ""} placeholder={link_label(@row)} aria-label="Link name" autocomplete="off" />
            <button>Rename</button>
          </form>
          <form phx-submit="edit_link_address" id={"edit-address-#{@row.id}-#{@row.revision}"}>
            <input type="hidden" name="link_id" value={@row.id} /><input type="hidden" name="base" value={@row.url} />
            <input name="url" value={@row.url} aria-label="Address" autocomplete="off" spellcheck="false" />
            <button>Save Address</button>
          </form>
        </div>
      </details>
      <button class="wx-quiet wx-page-x" phx-click="remove_link" phx-value-id={@row.id} aria-label={"Remove #{link_label(@row)}"}><.icon name="icon-hero-x-mark" /></button>
      <.page_menu dom={"page-link-#{@row.id}"}>
        <a href={@row.url} target="_blank" rel="noopener noreferrer" role="menuitem">Open</a>
        <button type="button" data-copy={@row.url} phx-click={JS.dispatch("wx:copy")}>Copy Address</button>
        <button type="button" phx-click={JS.set_attribute({"open", ""}, to: "#link-more-#{@row.id}-#{@row.revision}") |> JS.focus(to: "#edit-address-#{@row.id}-#{@row.revision} input[name=url]")}>Edit Address…</button>
        <button type="button" phx-click={JS.set_attribute({"open", ""}, to: "#link-more-#{@row.id}-#{@row.revision}")}>Rename…</button>
        <button type="button" phx-click={write_above("link", @row.id)}>Write Above</button>
        <button type="button" phx-click="page_delete" phx-value-kind="link" phx-value-id={@row.id}>Delete</button>
      </.page_menu>
    </div>
    """
  end

  attr :history, :map, required: true
  attr :users, :map, required: true
  attr :expanded, :any, required: true

  # A to-do's or list's history, drawn as the activity is (days, events, cards); each
  # line can go back: Restore (that change) and, in a list's, List to here.
  def history_modal(assigns) do
    ~H'''
    <.dialog id="history" title={if @history.kind == "list", do: "List history", else: "To-do history"} on_close="close_history" class="wx-activity wx-history">
      <p :if={@history.entries == []} class="wx-quiet wx-activity-empty">Nothing yet.</p>
      <.feed_days days={@history.feed.days} users={@users} expanded={@expanded} history={@history.kind} />
    </.dialog>
    '''
  end

  attr :days, :list, required: true
  attr :users, :map, required: true
  attr :expanded, :any, required: true, doc: "events opened with Show N more"
  attr :history, :string, default: nil, doc: ~s("task" or "list" in a history: lines can go back)

  # Days of events (Wx.ActivityFeed): the activity's, and a history's.
  def feed_days(assigns) do
    ~H'''
    <section :for={d <- @days} class="wx-act-day">
      <h3 class="wx-act-day-head">{activity_day(d)}</h3>
      <%!-- One event: the sentence, then what it's about nested under it as cards; a timeline joins the day's events. --%>
      <div :for={{e, n} <- Enum.with_index(d.events)} class="wx-act-event">
        <span :if={n < length(d.events) - 1} class="wx-act-rail"></span>
        <.avatar user={@users[e.actor_id]} users={@users} size={24} />
        <div class="wx-act-head" phx-click={activity_open_event(e)} phx-value-list={e.list_id} phx-value-task={e.task_id}
             title={"#{member_of(@users, e.actor_id).plain}#{if e.via, do: " via " <> e.via} #{e.verb} #{e.place}"}>
          <span class="wx-act-sentence">
            <span class="wx-act-who"><.member m={member_of(@users, e.actor_id)} />{if e.via, do: " via " <> e.via}</span>
            <span class="wx-act-verb">{e.verb}</span>
            <span :if={e.kind not in [:commented, :mentioned, :answered]} class="wx-act-place">{e.place}</span>
          </span>
          <span class="wx-act-time">{e.time}</span>
        </div>
        <%!-- A comment: its to-do (box, title on up to two lines), the comment in a bubble, an elbow between, then "N comments ›". --%>
        <%!-- A message in a list's chat: its list (icon, title) in the to-do's place, then "Chat ›". --%>
        <div :if={e.kind in [:commented, :mentioned, :answered]} class="wx-act-comment" phx-click={if e.message_id, do: "open_chat_from_activity", else: e.task_id && e.list_id && "open_from_activity"} phx-value-task={e.task_id} phx-value-list={e.list_id}>
          <div class="wx-act-ref">
            <span class="wx-act-boxcol"><.icon :if={e.message_id} name="icon-list-bullet" class="wx-act-list-icon" /><span :if={!e.message_id} class={["wx-act-box", hd(e.lines).task_done && "wx-done"]}></span></span>
            <span class="wx-act-ref-title" title={e.place}>{e.place}</span>
          </div>
          <div class="wx-act-bubble"><span class="wx-act-elbow"></span><span class="wx-act-text" title={hd(e.lines).text}>{hd(e.lines).text}</span></div>
          <div :if={@history} class="wx-act-comment-actions"><.history_actions line={hd(e.lines)} history={@history} /></div>
          <span :if={e.message_id} class="wx-act-link">
            <.icon name="icon-bubble-left" class="wx-act-link-icon" />Chat<.icon name="icon-chevron-right" class="wx-act-link-icon" />
          </span>
          <span :if={e.comments > 0} class="wx-act-link">
            <.icon name="icon-bubble-left" class="wx-act-link-icon" />{if e.comments == 1, do: "1 comment", else: "#{e.comments} comments"}<.icon name="icon-chevron-right" class="wx-act-link-icon" />
          </span>
        </div>
        <div :if={e.kind in [:created, :completed, :assigned, :deleted, :changed]} class="wx-act-cards">
          <span :for={l <- if(MapSet.member?(@expanded, activity_event_id(e)), do: e.all_lines, else: e.lines)}
                class={["wx-act-line", l.task_done && "wx-done"]} phx-click={l.task_id && e.list_id && "open_from_activity"} phx-value-task={l.task_id} phx-value-list={e.list_id} title={l.text}>
            <span :if={l.task_id} class={["wx-act-box", l.task_done && "wx-done"]}></span>
            <span class="wx-act-text">{l.text}</span>
            <span :if={l[:detail]} class="wx-act-detail" title={l.detail}>{l.detail}</span>
            <.history_actions :if={@history} line={l} history={@history} />
          </span>
          <button :if={e.more > 0} type="button" class="wx-act-link wx-act-more" phx-click="toggle_activity_more" phx-value-id={activity_event_id(e)}>
            <%= if MapSet.member?(@expanded, activity_event_id(e)) do %>
              <.icon name="icon-chevron-up" class="wx-act-link-icon" />Show less
            <% else %>
              <.icon name="icon-chevron-down" class="wx-act-link-icon" />Show {e.more} more
            <% end %>
          </button>
        </div>
      </div>
    </section>
    '''
  end

  attr :line, :map, required: true
  attr :history, :string, required: true

  # Going back from a history's line. The newest entry is how things are now: nothing to go back to.
  def history_actions(assigns) do
    ~H'''
    <span class="wx-act-actions">
      <button :if={@line[:restorable]} type="button" phx-click="restore_entry" phx-value-id={@line.history_id} title="Put it back the way it was after this change">Restore</button>
      <button :if={@history == "list" and @line[:latest] == false} type="button" phx-click="restore_list_to" phx-value-at={DateTime.to_iso8601(@line.at)}
        data-confirm="Restore the whole list to this moment? To-dos added since are deleted, deleted ones come back, changes are undone.">List to here</button>
    </span>
    '''
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :on_close, :string, required: true, doc: "the event that closes it (the × button, Esc, a click outside)"
  attr :class, :string, default: nil
  slot :inner_block, required: true
  slot :menu, doc: "beside the ×, such as a ⋯ menu"

  @doc """
  A modal dialog: a real `<dialog>` opened with showModal() (the Dialog hook), so
  what's behind it dims (::backdrop) and can't be clicked, focus stays inside, and
  the × first in it takes focus. Esc, the × and a click outside send `on_close`.
  """
  def dialog(assigns) do
    ~H'''
    <dialog id={@id} class={["wx-dialog", @class]} phx-hook="Dialog" data-close={@on_close}
            phx-mounted={JS.ignore_attributes(["open"])} aria-labelledby={"#{@id}-title"}>
      <header class="wx-dialog-head">
        <h2 id={"#{@id}-title"}>{@title}</h2>
        {render_slot(@menu)}
        <button type="button" class="wx-dialog-close" phx-click={@on_close} aria-label="Close" title="Close (Esc)"><.icon name="icon-hero-x-mark" class="size-5" /></button>
      </header>
      {render_slot(@inner_block)}
    </dialog>
    '''
  end

  # A folder's ⋯ menu in the sidebar (a <details>: Return or Space opens it;
  # Esc, a click outside, or anything done from it closes it, and Esc gives
  # the focus back: assets/js/interactions.js).
  attr :kind, :atom, required: true
  attr :folder, :map, required: true
  attr :owns, :boolean, default: false
  attr :several, :boolean, default: false, doc: "it has more than one list"

  def folder_menu(assigns) do
    assigns = assign(assigns, menu: "folder-more-#{assigns.folder.id}", kind_value: if(assigns.kind == :shared_folder, do: "shared", else: "private"))

    ~H"""
    <details class="wx-more wx-folder-more" id={@menu} phx-mounted={JS.ignore_attributes(["open"])}>
      <summary aria-label={"Options for #{@folder.title}"} title="Folder options" aria-haspopup="true"><.icon name="icon-ellipsis" class="size-5" /></summary>
      <div class="wx-menu" role="group" aria-label={"#{@folder.title} options"}>
        <form phx-submit="rename_folder" class="wx-menu-form" id={"rename-folder-#{@folder.id}"}>
          <input type="hidden" name="folder_id" value={@folder.id} /><input type="hidden" name="kind" value={@kind_value} />
          <input name="title" value={@folder.title} aria-label="Folder name" required autocomplete="off" />
          <button>Rename</button>
        </form>
        <form phx-submit="new_list" class="wx-menu-form" id={"new-list-in-#{@folder.id}"} phx-hook="ResetOnSubmit">
          <input type="hidden" name="folder_id" value={@folder.id} /><input type="hidden" name="kind" value={@kind_value} />
          <input name="title" placeholder="New list in this folder" autocomplete="off" aria-label={"New list in #{@folder.title}"} required />
          <button>Add</button>
        </form>
        <button :if={@several} type="button" class="wx-wide-only" phx-click={JS.push("open_folder") |> JS.remove_attribute("open", to: "##{@menu}")} phx-value-id={@folder.id}>Open Lists Side by Side</button>
        <button :if={@kind == :private_folder} type="button" phx-click="share_folder" phx-value-id={@folder.id}
                data-confirm={"Share “#{@folder.title}”? It becomes a shared folder: people you invite can open every list in it. This can't be undone."}>Share Folder…</button>
        <button :if={@kind == :shared_folder} type="button" phx-click="open_folder_sharing" phx-value-id={@folder.id}>Share…</button>
        <button :if={@kind == :private_folder} type="button" phx-click="delete_folder" phx-value-id={@folder.id} phx-value-kind="private" data-confirm="Delete the folder? Its lists stay." class="wx-menu-danger">Delete Folder…</button>
        <button :if={@kind == :shared_folder and @owns} type="button" phx-click="delete_folder" phx-value-id={@folder.id} phx-value-kind="shared" data-confirm="Delete this folder and every list in it, for everyone?" class="wx-menu-danger">Delete Folder…</button>
        <button :if={@kind == :shared_folder and not @owns} type="button" phx-click="leave_folder" phx-value-id={@folder.id} data-confirm={"Leave “#{@folder.title}”? You lose access to every list in it."} class="wx-menu-danger">Leave Folder…</button>
      </div>
    </details>
    """
  end

  # "Delete “Book flights”?", or "Delete 3 to-dos?".
  def delete_question([id], tasks) do
    case Enum.find(tasks, &(&1.id == id)) do
      %{title: title} when is_binary(title) and title != "" -> "Delete “#{title}”?"
      _ -> "Delete this to-do?"
    end
  end

  def delete_question(ids, _tasks), do: "Delete #{length(ids)} to-dos?"

  def shortcuts do
    [
      {"⌘K (Ctrl+K)", "Search and commands"}, {"n", "New to-do"}, {"/", "Search"}, {"j / ↓", "Next to-do"}, {"k / ↑", "Previous to-do"}, {"x", "Complete"}, {"s", "Star"},
      {"e", "Edit the title"}, {"⌘⌫ (Ctrl+Backspace)", "Delete (asks first, then Undo)"}, {"⌘-click", "Select several"}, {"⇧-click", "Select a range"}, {"⇧-click a list", "Open it beside the others, or close it"}, {"⌥-click a folder (Alt)", "Open its lists side by side"}, {"Esc", "Close"}, {"?", "This list"}
    ]
  end

  # An event's identity (its newest item's), for "Show N more".
  def activity_event_id(%{message_id: "" <> id}), do: id
  def activity_event_id(%{items: [first | _]}), do: "#{first.kind}:#{first.task_id || first.list_id}:#{DateTime.to_unix(first.at, :millisecond)}"

  # An activity day's header: Today, Yesterday, or the date.
  def activity_day(%{label: :today}), do: "Today"
  def activity_day(%{label: :yesterday}), do: "Yesterday"
  def activity_day(%{date: date}), do: Calendar.strftime(date, "%A, %B %-d")

  # An event's sentence: a to-do's (comments, mentions) opens the to-do, a message's its chat, a list's the list.
  defp activity_open_event(%{message_id: "" <> _}), do: "open_chat_from_activity"
  defp activity_open_event(%{task_id: id}) when is_binary(id), do: "open_from_activity"
  defp activity_open_event(%{list_id: id}) when is_binary(id), do: "open_list_from_activity"
  defp activity_open_event(_), do: nil

  attr :entry, :map, required: true, doc: "one of Wx.Web.linked_items/2"

  # A related item. In this list: opens it. In another list: its list's name, and it opens
  # there. A link made on an item in another list: "Linked from … in …". One whose item
  # you can't see says only that (never its title), and one that's gone says so.
  def related_item(%{entry: %{state: :linked, from: true}} = assigns) do
    ~H"""
    <.related_mark kind={@entry.item.kind} />
    <span class="wx-grow wx-related-label wx-linked-from">
      Linked from <.link patch={"/app/lists/#{@entry.item.list_id}?task=#{@entry.item.id}"}>{item_name(@entry.item)}</.link>
      in {list_name(@entry.list)}
    </span>
    """
  end

  def related_item(%{entry: %{state: :linked}} = assigns) do
    ~H"""
    <.related_mark kind={@entry.item.kind} />
    <a :if={!@entry.list} href="#" phx-click="select" phx-value-id={@entry.item.id} class="wx-related-label">{item_name(@entry.item)}</a>
    <.link :if={@entry.list} patch={"/app/lists/#{@entry.item.list_id}?task=#{@entry.item.id}"} class="wx-related-label">{item_name(@entry.item)}</.link>
    <span :if={@entry.list} class="wx-quiet wx-linked-list">{list_name(@entry.list)}</span>
    <.unlink_button id={@entry.link.id} label={"Unlink #{item_name(@entry.item)}"} />
    """
  end

  def related_item(assigns) do
    ~H"""
    <.related_mark kind="link" />
    <span class="wx-grow wx-quiet wx-related-label wx-linked-unavailable">{if @entry.state == :gone, do: "An item that's no longer available", else: "An item in a list you can't see"}</span>
    <.unlink_button id={@entry.link.id} label="Unlink" />
    """
  end

  attr :preview, :list, default: []

  # A page item's mark where a to-do's checkbox is: four lines in the checkbox's colour, in its 20 box,
  # 2 high and rounded, 5/18 of the box apart, the last 13/18 long (the apps' PageLines). Over them,
  # in the tertiary text colour: the title's line, then how much is on the page (Wx.PagePreview, in 18ths of the box).
  def page_lines(assigns) do
    assigns = assign(assigns, rules: Enum.with_index(Wx.PagePreview.widths()), ink: ink_bars(assigns.preview))

    ~H"""
    <svg class="wx-page-lines" viewBox="0 0 20 20" width="20" height="20" aria-hidden="true">
      <rect :for={{width, i} <- @rules} x="0" y={eighteenths(i * 5)} width={eighteenths(width)} height="2" rx="1" />
      <rect :for={{x, y, width} <- @ink} class="wx-page-ink" x={eighteenths(x)} y={eighteenths(y)} width={eighteenths(width)} height="2" rx="1" />
    </svg>
    """
  end

  defp ink_bars(preview) do
    for {{x, width}, i} <- Enum.with_index(preview || []), do: {x, i * 5, width}
  end

  # A length in 18ths of the box, in the 20 box's units.
  defp eighteenths(n), do: Float.round(n * 20 / 18, 2)

  attr :kind, :string, required: true

  # A related item's 18-point mark (a subtask's box): a to-do's box, a page's four lines, a link's arrow, a file's sheet.
  def related_mark(assigns) do
    ~H"""
    <svg class={["wx-related-mark", "wx-related-#{@kind}"]} viewBox="0 0 18 18" aria-hidden="true">
      <%= case @kind do %>
        <% "page" -> %>
          <rect x="1" y="2.5" width="16" height="2.2" rx="1.1" /><rect x="1" y="6.5" width="16" height="2.2" rx="1.1" /><rect x="1" y="10.5" width="16" height="2.2" rx="1.1" /><rect x="1" y="14.5" width="10" height="2.2" rx="1.1" />
        <% "link" -> %>
          <rect x="0" y="0" width="18" height="18" rx="5.25" /><path class="wx-mark-line" d="M7 11l4-4M7.5 7H11v3.5" />
        <% "file" -> %>
          <rect x="0" y="0" width="18" height="18" rx="5.25" /><path class="wx-mark-line" d="M6.5 5.5h3l2 2v5h-5z" />
        <% _ -> %>
          <rect x="0" y="0" width="18" height="18" rx="5.25" />
      <% end %>
    </svg>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true

  # Unlink: the link icon, which breaks (in the danger colour) under the pointer.
  def unlink_button(assigns) do
    ~H"""
    <button type="button" class="wx-unlink" phx-click="unlink" phx-value-id={@id} aria-label={@label} title="Unlink">
      <.icon name="icon-link" class="wx-unlink-whole size-5" />
      <.icon name="icon-link-break" class="wx-unlink-broken size-5" />
    </button>
    """
  end

  defp item_name(%{title: title}) when is_binary(title) and title != "", do: title
  defp item_name(_item), do: "Untitled"
  defp list_name(%{title: title}), do: title
  defp list_name(_), do: ""

  attr :names, :list, required: true
  attr :class, :string, required: true

  # Two people: others are in this list or shared folder.
  def share_mark(assigns) do
    assigns = assign(assigns, label: Wx.ShareMark.label(assigns.names))

    ~H"""
    <span class="wx-mark" role="img" title={@label} aria-label={@label}><.icon name="icon-person-2-16" class={@class} /></span>
    """
  end

  attr :list, :map, required: true
  attr :count, :integer, default: 0
  attr :title, :string, required: true
  attr :open, :list, required: true, doc: "the views that are open"
  attr :indent, :boolean, default: false
  attr :icon, :string, default: "icon-list-bullet"
  attr :emoji, :string, default: nil, doc: "a list titled with an emoji first: that emoji instead of the icon (Wx.ListTitle)"
  attr :shared_with, :list, default: nil, doc: "the other people's names (Wx.ShareMark)"
  attr :group, :string, default: nil, doc: "where it can be dragged among (top, folder:<id>, shared:<id>); nil: it can't (the Inbox)"

  # To-dos dropped on a list move there, and lists drag around the sidebar (the Sidebar hook on the nav).
  def nav_list(assigns) do
    ~H"""
    <.link patch={"/app/lists/#{@list.id}"} id={"nav-#{@list.id}"} data-place={@list.id} data-list-id={@list.id}
           draggable={@group && "true"} data-sidebar-kind={@group && "list"} data-sidebar-id={@group && @list.id} data-sidebar-group={@group}
           class={["wx-nav", @indent && "wx-indent", {:list, @list.id} in @open && "wx-active"]}>
      <span :if={@emoji} class="wx-nav-icon wx-nav-emoji" aria-hidden="true">{@emoji}</span><.icon :if={!@emoji} name={@icon} class="wx-nav-icon" /><span class="wx-grow">{@title}</span><.share_mark :if={@shared_with} names={@shared_with} class="wx-shared-mark" /><span class="wx-count">{count(@count)}</span>
    </.link>
    """
  end

  # A list titled with an emoji first: the emoji is its icon, and the rest its name (Wx.ListTitle).
  defp sidebar_emoji(list), do: list.title |> Wx.ListTitle.split() |> elem(0)
  defp sidebar_name(list), do: list.title |> Wx.ListTitle.split() |> elem(1)

  @doc "A smart list's icon (the sidebar's; Settings ▸ Smart lists shows the same)."
  def smart_icon("assigned"), do: "icon-person"
  def smart_icon("starred"), do: "icon-star"
  def smart_icon("today"), do: "icon-calendar-today"
  def smart_icon("tomorrow"), do: "icon-calendar-tomorrow"
  def smart_icon("agents"), do: "icon-agents-outline"
  def smart_icon("all"), do: "icon-infinity"
  def smart_icon("completed"), do: "icon-xmark-square"
  def smart_icon(_), do: "icon-list-bullet"

  @doc """
  The command key's name: ⌘ on a Mac, Ctrl elsewhere. Both are drawn and CSS
  shows one (app.js marks the page with the platform), so the HTML is the same
  for everyone.
  """
  def mod_key(assigns) do
    ~H'<span class="wx-mod-mac"><.keys words="⌘" /></span><span class="wx-mod-other">Ctrl+</span>'
  end

  attr :share, :map, required: true
  attr :title, :string, required: true
  attr :users, :map, required: true
  attr :current_user, :map, required: true

  @doc "The sharing sheet's body: \"N People\" (each with ⋯ for whoever manages them), Invite people, the link, and the bottom bar."
  def share_sheet(assigns) do
    kind = Atom.to_string(assigns.share.kind)
    folder = assigns.share.kind == :folder

    assigns =
      assign(assigns,
        kind: kind,
        set_role: if(folder, do: "folder_set_role", else: "set_role"),
        remove: if(folder, do: "folder_remove_member", else: "remove_member"),
        list_id: if(folder, do: "folder-members", else: "list-members"),
        row_id: if(folder, do: "folder-member-", else: "list-member-"),
        stop_id: if(folder, do: "stop-sharing-folder", else: "stop-sharing"),
        noun: if(folder, do: "every list in the folder", else: "the list")
      )

    ~H'''
    <p class="wx-share-subject">{@title}</p>
    <h3 class="wx-share-heading">{@share.sheet.heading}</h3>
    <ul class="wx-share-group" id={@list_id}>
      <li :for={row <- @share.sheet.rows} class="wx-share-row" id={@row_id <> row.id}>
        <.avatar user={@users[row.user_id]} size={26} />
        <span class="wx-grow wx-share-name">{row.name} <span class="wx-quiet">{row.detail}</span></span>
        <span :if={row.is_me} class="wx-quiet">You</span>
        <details :if={row.roles != [] or row.removable or not row.is_me} class="wx-more wx-share-more">
          <summary aria-label={"Options for #{row.name}"} title="Options"><.icon name="icon-ellipsis" class="size-5" /></summary>
          <div class="wx-menu" role="menu">
            <button :for={r <- row.roles} type="button" role="menuitemradio" aria-checked={to_string(r == row.role)}
                    phx-click={@set_role} phx-value-membership={row.id} phx-value-role={r}>
              <span class="wx-check"><.icon :if={r == row.role} name="icon-checkmark" /></span>{Wx.SharingSheet.menu_title(r)}
            </button>
            <button :if={row.removable} type="button" role="menuitem" class="wx-menu-danger" phx-click={@remove} phx-value-id={row.id}
                    data-confirm={if row.is_pending, do: "Cancel the invitation to #{row.name}? You can invite them again.",
                                  else: "Remove #{row.name} from “#{@title}”? They lose access to #{@noun}. What they added stays."}>
              {if row.is_pending, do: "Cancel invitation…", else: "Remove #{row.name |> String.split(" ") |> List.first()}…"}
            </button>
            <button :if={not row.is_me} type="button" role="menuitem" phx-click="open_report" phx-value-kind="person" phx-value-id={row.user_id}>Report or block…</button>
          </div>
        </details>
      </li>
      <li :if={@share.sheet.adding == :people} class="wx-share-row">
        <button type="button" class="wx-share-add" id={"invite-people-#{@kind}"} phx-click="open_invite" phx-value-kind={@kind}>
          <span class="wx-share-plus" aria-hidden="true"><.icon name="icon-plus" /></span>Invite people
        </button>
      </li>
      <%!-- Your agents that aren't on it, and a new one (made in Settings ▸ Agents). --%>
      <li :if={@share.sheet.agents} class="wx-share-row">
        <.link :if={@share.agents_to_add == []} patch={"/app/settings/agents/new?to=#{@kind}:#{@share.id}"} class="wx-share-add" id={"new-agent-#{@kind}"}><span class="wx-share-plus" aria-hidden="true"><.icon name="icon-agents-outline" /></span>Add an agent</.link>
        <details :if={@share.agents_to_add != []} class="wx-more wx-share-more wx-share-agents" id={"add-agent-#{@kind}"}>
          <summary class="wx-share-add"><span class="wx-share-plus" aria-hidden="true"><.icon name="icon-agents-outline" /></span>Add an agent</summary>
          <div class="wx-menu" role="menu">
            <button :for={a <- @share.agents_to_add} type="button" role="menuitem" phx-click="invite_agent" phx-value-agent_id={a.id} phx-value-role="editor" phx-value-kind={@kind}>{a.name}</button>
            <.link patch={"/app/settings/agents/new?to=#{@kind}:#{@share.id}"} role="menuitem">New agent…</.link>
          </div>
        </details>
      </li>
    </ul>
    <p :if={@share.sheet.note} class="wx-share-note">{@share.sheet.note}</p>

    <%= if @share.waiting != [] do %>
      <h3 class="wx-share-heading">Waiting to join</h3>
      <ul class="wx-share-group" id={"waiting-#{@share.id}"} aria-label="Invited by email, not joined yet">
        <li :for={w <- @share.waiting} class="wx-share-row" id={"waiting-#{w.id}"}>
          <span class="wx-grow">{w.email}</span>
          <button :if={w.can_cancel} type="button" id={"cancel-waiting-#{w.id}"} phx-click="cancel_emailed" phx-value-id={w.id}
                  data-confirm={"Cancel the invitation to #{w.email}? The link in their email stops working."}>Cancel invitation</button>
        </li>
      </ul>
    <% end %>

    <%= if @share.sheet.manages_link and @share.link != :none do %>
      <h3 class="wx-share-heading">Link</h3>
      <div class="wx-share-group wx-invite-link" aria-label={"Invite link for this #{@kind}"}>
        <%!-- No link: who can join now, and one button that makes it (then Copy link is right there). --%>
        <div :if={is_nil(@share.link)} class="wx-share-row">
          <span class="wx-grow">Only people you invite can join.</span>
          <button type="button" id={"make-link-#{@share.id}"} phx-click="who_can_join" phx-value-anyone="true" phx-value-key={@share.key} phx-value-target={@share.id}>Make link</button>
        </div>
        <%= if @share.link do %>
          <form class="wx-share-row" phx-change="link_role">
            <input type="hidden" name="link" value={@share.link.id} />
            <label class="wx-grow" for={"joins-#{@share.id}"}>People who join can</label>
            <select name="role" id={"joins-#{@share.id}"}>
              <option :for={r <- Wx.SharingSheet.link_roles() ++ if(@share.link.role in Wx.SharingSheet.link_roles(), do: [], else: [@share.link.role])} value={r} selected={r == @share.link.role}>{Wx.SharingSheet.verb(r)}</option>
            </select>
          </form>
          <div class="wx-share-row">
            <input id={"link-url-#{@share.id}"} value={@share.link.url} readonly aria-label="Invite link" class="wx-grow" />
            <button type="button" id={"copy-link-#{@share.id}"} data-copied="Copied" phx-click={JS.dispatch("wx:copy", to: "#link-url-#{@share.id}")}>Copy link</button>
            <button type="button" class="wx-quiet" phx-click="make_link" phx-value-key={@share.key} phx-value-id={@share.id} phx-value-role={@share.link.role}
                    data-confirm="Reset the invite link? The current link stops working and a new one takes its place. People who already joined stay.">Reset link…</button>
            <button type="button" class="wx-quiet" id={"turn-off-link-#{@share.id}"} phx-click="who_can_join" phx-value-anyone="false" phx-value-key={@share.key}
                    phx-value-target={@share.id} phx-value-link={@share.link.id}>Turn off link</button>
          </div>
        <% end %>
      </div>
      <p :if={@share.link} class="wx-share-note">Anyone with the link can join. Send it in a message or an email.</p>
    <% end %>

    <footer class="wx-share-foot">
      <%= case @share.sheet.ending do %>
        <% :stop_sharing -> %>
          <button type="button" class="wx-share-danger" id={@stop_id} phx-click="stop_sharing" phx-value-kind={@kind}
                  data-confirm={"Stop sharing “#{@title}”? " <> Wx.SharingSheet.stop_sharing_message(@share.sheet, is_map(@share.link))}>Stop sharing…</button>
        <% {:leave, id} -> %>
          <button type="button" class="wx-share-danger" id={"share-leave-#{@kind}"} phx-click="leave_sharing" phx-value-kind={@kind} phx-value-id={id}
                  data-confirm={"Leave “#{@title}”? You can only come back if someone invites you again."}>{if @kind == "folder", do: "Leave folder…", else: "Leave list…"}</button>
        <% nil -> %>
      <% end %>
      <span class="wx-grow"></span>
      <button type="button" phx-click={if @kind == "folder", do: "close_folder_sharing", else: "close_sharing"} id={"done-#{@kind}"}>Done</button>
    </footer>
    '''
  end

  attr :user, :map, default: nil
  attr :size, :integer, default: 24
  attr :users, :map, default: %{}, doc: "Everyone known, to name an agent's owner."
  attr :status, :string, default: nil, doc: "An agent's status (queued, working): its eyes' shape."
  attr :live_until, :any, default: nil, doc: "Until when the agent is at work now (Wx.AgentWork.state): its eyes move till then."
  attr :id, :string, default: nil, doc: "With a status: the element's id, for the hook that moves the eyes."
  attr :quiet, :boolean, default: false, doc: "Says no status change aloud (the row's own face does)."
  attr :task, :string, default: nil, doc: "The to-do it's on: with the agent, where in its loop the eyes are (agent_avatar.js phase)."

  def avatar(%{user: %{kind: "agent"}} = assigns) do
    user = assigns.user
    owner = user.owner_id && assigns.users[user.owner_id]

    assigns =
      assign(assigns,
        color: Wx.AgentColors.of(user),
        label: Wx.AgentColors.label(user.name, owner && owner.name, assigns.status),
        eyes: Wx.AgentColors.still_eyes(assigns.status),
        moves: assigns.status != nil and assigns.id != nil
      )

    ~H"""
    <svg id={@moves && @id} phx-hook={@moves && "AgentAvatar"} data-status={@status} data-live-until={@moves && @live_until && DateTime.to_unix(@live_until, :millisecond)} data-agent={@moves && @user.id} data-task={@moves && @task} data-quiet={@quiet && "true"} class="wx-avatar wx-agent-avatar" viewBox="0 0 20 20"
         width={@size} height={@size} role="img" aria-label={@label}><title>{@label}</title><path d={Wx.AgentColors.hexagon()} style={"fill:var(--agent-#{@color})"} /><rect
         :for={e <- @eyes} class="wx-agent-eye" x={e.x} y={e.y} width={e.width} height={e.height} rx={e.rx} /></svg>
    """
  end

  def avatar(assigns) do
    ~H"""
    <img :if={@user && @user.avatar_key} src={"/avatars/#{@user.id}?k=#{@user.avatar_key |> String.split("/") |> List.last()}"} class="wx-avatar" style={"width:#{@size}px;height:#{@size}px"} alt="" />
    <span :if={!(@user && @user.avatar_key)} class="wx-avatar wx-initials" style={"width:#{@size}px;height:#{@size}px;font-size:#{round(@size * 0.42)}px;background:hsl(#{:erlang.phash2((@user && @user.name) || "?", 360)},40%,60%)"}>{initials(@user)}</span>
    """
  end

  defp initials(nil), do: "?"
  # The first letter of the first two words, skipping what isn't a letter ("Claude (Ann)" is CA), as WxCore's Initials.
  defp initials(user),
    do: user.name |> String.split() |> Enum.map(&(Regex.run(~r/\p{L}/u, &1) || [])) |> Enum.reject(&(&1 == [])) |> Enum.take(2) |> Enum.map_join(&hd/1) |> String.upcase()

  attr :task, :map, required: true
  attr :lists, :map, required: true
  attr :view, :any, required: true
  attr :grouped, :boolean, default: false
  # What makes the row's own element ids unique: the to-do's id, or the section's and its when grouped.
  attr :key, :string, default: nil
  attr :meta, :map, default: nil
  attr :today, :any, required: true
  attr :epoch, :integer, default: 0
  attr :file_type, :string, default: nil
  attr :mark, :any, default: nil
  attr :here, :map, default: nil, doc: "The to-do's presence capsule (Wx.PresenceTimeline), when someone else has it open or just left."
  attr :here_now, :any, default: 0
  attr :names, :map, default: %{}
  attr :users, :map, default: %{}

  def task_row(assigns) do
    meta = assigns.meta || %{subtasks: {0, 0}, comments: 0, links: 0}
    {done, total} = meta.subtasks
    assigns = assign(assigns, done: done, total: total, comments: meta.comments, unread: meta[:unread] || 0, links: meta[:links] || 0, detail: meta[:detail], agent: meta[:agent],
        agent_live_until: meta[:agent_live_until], reminder: meta[:reminder] || false, preview: meta[:preview] || [])
    assigns = assign(assigns, web_link: web_link?(assigns.task))
    # Whoever it's assigned to, as in the apps' rows: a person round, an agent a hexagon whose eyes show its status.
    assigns = assign(assigns, assignee: assigns.task.assignee_id && assigns.users[assigns.task.assignee_id])

    ~H"""
    <input :if={@task.kind == "todo"} type="checkbox" id={"done-#{@key || @task.id}-#{@epoch}"} checked={@task.completed} phx-click="toggle_complete" phx-value-id={@task.id} aria-label={@task.title} />
    <span :if={@task.kind != "todo" and is_nil(@mark)} class={["wx-kind", "wx-kind-#{@task.kind}", @web_link && "wx-kind-mark"]} title={@task.kind} aria-label={@task.kind}><.page_lines :if={@task.kind == "page"} preview={@preview} /><.tile_mark kind={@task.kind} type={@file_type} /></span>
    <span :if={@mark} class={["wx-kind", "wx-kind-link", "wx-kind-mark", "wx-kind-#{elem(@mark, 0)}"]} title="link" aria-label="link"><img src={elem(@mark, 1)} alt="" referrerpolicy="no-referrer" loading="lazy" decoding="async" /></span>
    <span class="wx-task-title"><.tagged text={@task.title} linked={not @task.completed} /></span>
    <span class="wx-meta">
      <span :if={not @grouped and not match?({:list, _}, @view) and @lists[@task.list_id]}>{if @lists[@task.list_id].is_inbox, do: "Inbox", else: @lists[@task.list_id].title}</span>
      <span :if={@detail}>{@detail}</span>
    </span>
    <%!-- The right side, as on the apps (fixtures/row_indicators.json): the rest, then the date, the assignee next to the star,
         8 apart. Short of room it gives way as fixtures/row_meta.json says (numbers go, then icons; new comments stay):
         container queries on the row's width in app.css. --%>
    <span class="wx-row-meta">
      <.here_capsule :if={@here} capsule={@here} now={@here_now} task={@task.id} id={"here-#{@key || @task.id}"} names={@names} users={@users} />
      <span :if={@total > 0} class="wx-sub-chip" title="Subtasks" aria-label={"#{@done} of #{@total} subtasks done"}><.icon name="icon-checklist-16" class="wx-line-icon" /><span class="wx-n">{@done}/{@total}</span></span>
      <span :if={@links > 0} class="wx-count" title="Links" aria-label={"#{@links} link#{if @links != 1, do: "s"}"}><.icon name="icon-link-16" class="wx-line-icon" /><span class="wx-n">{@links}</span></span>
      <%!-- New comments (someone else's, since you last opened it): a filled bubble and a bold count, as in the apps. --%>
      <span :if={@comments > 0} class={["wx-count", @unread > 0 && "wx-unread"]} title="Comments"
            aria-label={"#{@comments} comment#{if @comments != 1, do: "s"}#{if @unread > 0, do: ", #{@unread} new"}"}><.icon name={if @unread > 0, do: "icon-bubble-left-fill-16", else: "icon-bubble-left-16"} class="wx-line-icon" /><span class="wx-n">{@comments}</span></span>
      <%!-- The due label, then a bell (my reminder) and a repeat icon in its colour (WxCore TaskRowContent.dateMarks).
           The bell shows without a due date too; nothing repeats without one. --%>
      <span :if={not @task.completed and (@task.due_date || @reminder)} class={["wx-date", @task.due_date && overdue?(@task, @today) && "wx-overdue"]}
            aria-label={Enum.join([@task.due_date && due_label(@task.due_date, @today), @reminder && "reminder", @task.due_date && @task.recurrence_type && "repeats"] |> Enum.filter(& &1), ", ")}><span :if={@task.due_date}>{due_label(@task.due_date, @today)}</span><.icon
            :if={@reminder} name="icon-bell-16" class="wx-date-mark" /><.icon :if={@task.due_date && @task.recurrence_type} name="icon-arrow-clockwise-16" class="wx-date-mark" /></span>
      <span :if={@assignee} class="wx-row-assignee"><.avatar user={@assignee} users={@users} size={20} status={@agent} live_until={@agent_live_until} task={@task.id} id={"agent-#{@key || @task.id}"} /></span>
    </span>
    <button class={["wx-star", @task.starred && "wx-on"]} phx-click="toggle_star" phx-value-id={@task.id}
            aria-pressed={to_string(@task.starred)} aria-label={"Star #{@task.title}"}>
      <svg :if={@task.starred} class="wx-ribbon" viewBox="0 0 24 39" aria-hidden="true">
        <path class="wx-ribbon-cloth" d="M0 1C0 0 .5 0 1 0L23 0C23.5 0 24 0 24 1L24 37C24 38.3333 23.3833 38.7433 22.15 38.23L12 34 1.85 38.23C.616667 38.7433 0 38.3333 0 37Z" />
        <path class="wx-ribbon-star" d="M12 14.2L13.85 18.02 18 18.61 14.97 21.51 15.69 25.66 12 23.69 8.31 25.66 9.03 21.51 6 18.61 10.15 18.02Z" />
      </svg>
      <svg :if={!@task.starred} viewBox="0 0 24 24" width="19" height="19" aria-hidden="true">
        <path fill="currentColor" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round" d="M12 2.8L14.8 8.6 21.1 9.5 16.5 13.9 17.6 20.2 12 17.2 6.4 20.2 7.5 13.9 2.9 9.5 9.2 8.6Z" />
      </svg>
    </button>
    """
  end

  attr :capsule, :map, required: true
  attr :now, :any, required: true
  attr :task, :string, default: nil, doc: "the to-do's id: seeds its idle looks"
  attr :id, :string, required: true
  attr :names, :map, default: %{}
  attr :users, :map, default: %{}

  @doc """
  Someone else has the to-do open: a capsule with a pair of eyes and their avatars
  (WxCore's PresenceCapsule). Drawn here as it settles; presence_capsule.js animates
  arrivals and departures from the capsule's times, and gives way when the row is narrow.
  """
  def here_capsule(assigns) do
    staying = Enum.filter(assigns.capsule.viewers, &(&1.left == nil or &1.left == assigns.capsule.vanished))
    label = Wx.PresenceTimeline.label(Enum.map(staying, &(assigns.names[&1.user] || "Someone")))
    assigns = assign(assigns, staying: staying, label: label, width: if(staying == [], do: 23, else: 28 + 13 * length(staying)))

    ~H"""
    <span id={@id} phx-hook="PresenceCapsule" class="wx-here-capsule" role="img" title={@label} aria-label={@label}
          data-capsule={Jason.encode!(@capsule)} data-now={@now} data-task={@task} style={"width:#{@width}px#{if @capsule.vanished, do: ";opacity:0"}"}>
      <svg class="wx-here-eyes" width="23" height="22" viewBox="0 0 23 22" aria-hidden="true"><g :for={cx <- [7.5, 15.25]} class="wx-eye"><ellipse
           class="wx-eye-white" cx={cx} cy="11" rx="3.5" ry="5.25" /><ellipse class="wx-eye-pupil" cx={cx - 0.575} cy="11" rx="1.925" ry="3" /></g></svg>
      <span :for={v <- @capsule.viewers} class="wx-here-avatar" data-user={v.user} hidden={v not in @staying}
            style={"left:#{22 + 13 * max(Enum.find_index(@staying, &(&1 == v)) || 0, 0)}px"}><.avatar user={@users[v.user]} size={16} /></span>
    </span>
    """
  end

  attr :text, :string, required: true
  attr :linked, :boolean, default: true

  @doc "A title with its #tags as links to a tag search."
  def tagged(assigns) do
    assigns = assign(assigns, parts: Regex.split(~r/((?:^|(?<=\s))#[\p{L}\p{N}_-]+)/u, assigns.text, include_captures: true))

    # Keep title whitespace intact between text and tag links.
    ~H'<%= for part <- @parts do %><%= if @linked and String.starts_with?(part, "#") and String.length(part) > 1 do %><.link patch={"/app?" <> URI.encode_query(%{q: part})} class="wx-tag">{part}</.link><% else %>{part}<% end %><% end %>'noformat
  end

  defp count(0), do: ""
  defp count(nil), do: ""
  defp count(n), do: n

  # A search that finds nothing says so, and an empty one what to do (the Mac's words). A smart list that wasn't changed says its own.
  defp search_empty(%{query: nil}), do: nil
  defp search_empty(%{view: {:smart, _}, query_edit: nil}), do: nil
  defp search_empty(%{query: query}), do: if(ItemQuery.empty?(query), do: "Look for words, or for what's due, starred, tagged or someone's.", else: "Nothing found.")

  defp empty_text({:smart, kind}, _lists), do: Wx.EmptyState.text(kind)
  defp empty_text({:list, id}, lists), do: if(match?(%{is_inbox: true}, lists[id]), do: Wx.EmptyState.text(:inbox))
  defp empty_text(_, _), do: nil

  defp current_list_id_from({kind, id}) when kind in [:list, :saved], do: id
  defp current_list_id_from(_), do: nil
end
