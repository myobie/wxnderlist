defmodule Wx.CommandBar do
  @moduledoc """
  The ⌘K command bar (fixtures/command_bar.json and command_search.json, shared
  with WxCore's CommandBar, CommandSearch and CommandBarSections): every command
  for a context, what an empty bar shows, drill-ins, matching, search results
  and their sections. Each command is `{id, label, glyph, hint}`; pages run them by id.

  A context is a map: `:selected` (a task or nil, with `:title`, `:kind`,
  `:completed`, `:starred`, `:list_id`, `:due_date`), `:lists` (maps with `:id`,
  `:title`, `:is_inbox`), `:groups` (the same lists in their folders, from
  `Wx.ListGroups`), `:themes`, `:sound_on`, `:sidebar_hidden`, `:here`
  ("list:<id>" | "smart:<kind>" | nil), `:clipboard` (an address or nil) and
  `:recent_lists` (ids, newest first).
  """

  @places [
    {"go:inbox", "Go to Inbox", "▥"},
    {"go:today", "Go to Today", "◷"},
    {"go:starred", "Go to Starred", "★"},
    {"go:assigned", "Go to Assigned to me", "☺"},
    {"go:tomorrow", "Go to Tomorrow", "◶"},
    {"go:all", "Go to All", "▤"},
    {"go:completed", "Go to Completed", "✓"}
  ]

  @appearances [{"system", "System"}, {"light", "Light"}, {"dark", "Dark"}]
  @fonts [{"theme", "The theme’s"}, {"rounded", "Rounded"}, {"serif", "Serif"}, {"mono", "Mono"}, {"grotesk", "Grotesk"}]

  @item_commands ~w(complete star drill:due drill:move delete quicklook rename due-today due-tomorrow due-next-week due-pick due-none totodo link indent)
  @add_commands ~w(new-todo new-page add-link add-link-clipboard add-file new-list)

  defp context(c) do
    c = Map.merge(%{selected: nil, lists: [], themes: [], sound_on: true, sidebar_hidden: false, here: nil, clipboard: nil, recent_lists: [], appearance: "system", font: "theme"}, c)
    Map.put_new(c, :groups, [{nil, c.lists}])
  end

  @doc "A list's name in a command (\"Inbox\" for the Inbox)."
  def name(%{is_inbox: true}), do: "Inbox"
  def name(list), do: list.title

  @doc "Where something new goes: the open list, else the Inbox."
  def add_to(c) do
    c = context(c)
    open = c.here && String.starts_with?(c.here, "list:") && Enum.find(c.lists, &("list:" <> &1.id == c.here))
    open || Enum.find(c.lists, & &1.is_inbox)
  end

  defp here_place(c) do
    inbox = Enum.find(c.lists, & &1.is_inbox)

    cond do
      c.here == nil -> nil
      String.starts_with?(c.here, "smart:") -> "go:" <> String.replace_prefix(c.here, "smart:", "")
      inbox && c.here == "list:" <> inbox.id -> "go:inbox"
      true -> nil
    end
  end

  defp link_command(c) do
    host = c.clipboard && URI.parse(c.clipboard).host

    if host do
      {"add-link-clipboard", "Add link from clipboard: " <> String.replace_prefix(host, "www.", ""), "↗", ""}
    else
      {"add-link", "Add link…", "↗", ""}
    end
  end

  defp due_commands(sel) do
    [
      {"due-today", "Due today", "◷", ""},
      {"due-tomorrow", "Due tomorrow", "◷", ""},
      {"due-next-week", "Due next week", "◷", ""},
      {"due-pick", "Pick a due date…", "◷", ""}
    ] ++ if(Map.get(sel, :due_date), do: [{"due-none", "Remove the due date", "◷", ""}], else: [])
  end

  @doc "Every command for this context (all can be typed for), in WxCore's order."
  def commands(c) do
    c = context(c)
    sel = c.selected

    item =
      if sel do
        todo = sel.kind == "todo"

        Enum.filter(
          [
            todo && {"complete", if(sel.completed, do: "Mark “#{sel.title}” not done", else: "Complete “#{sel.title}”"), "✓", "⌘↩"},
            {"star", if(sel.starred, do: "Unstar", else: "Star"), "★", "S"},
            {"drill:due", "Due…", "◷", ""},
            {"drill:move", "Move to…", "→", ""},
            {"delete", "Delete", "⌫", "⌫"},
            {"rename", "Rename", "Aa", "↩"},
            {"quicklook", "Quick Look", "◎", "Space"},
            {"link", "Link to another item…", "∞", ""},
            not todo && {"totodo", "Turn into to-do", "☐", ""},
            todo && {"indent", "Make it a subtask of the item above", "⇥", "Tab"}
          ],
          & &1
        ) ++
          due_commands(sel) ++
          for(l <- c.lists, l.id != sel.list_id, do: {"move:" <> l.id, "Move to " <> name(l), "→", ""})
      else
        []
      end

    skip = here_place(c)

    item ++
      [{"new-todo", "New to-do", "+", ""}, {"new-page", "New page", "✎", ""}, link_command(c), {"add-file", "Add file…", "▭", ""}, {"new-list", "New list", "≡", ""}] ++
      for({id, label, glyph} <- @places, id != skip, do: {id, label, glyph, ""}) ++
      [
        {"sidebar", if(c.sidebar_hidden, do: "Show sidebar", else: "Hide sidebar"), "▤", ""},
        {"help", "Keyboard shortcuts", "?", "?"},
        {"sound", if(c.sound_on, do: "Turn completion sound off", else: "Turn completion sound on"), "♪", ""},
        {"drill:theme", "Theme…", "◐", ""}
      ] ++
      for(t <- c.themes, do: {"theme:" <> t, "Theme: " <> t, "◐", ""}) ++
      # Mode and font, as Settings ▸ Appearance offers them (the current one marked ✓).
      [{"drill:appearance", "Appearance…", "◑", ""}] ++
      for({v, l} <- @appearances, do: {"appearance:" <> v, "Appearance: " <> l, "◑", mark(c.appearance == v)}) ++
      [{"drill:font", "Font…", "Aa", ""}] ++
      for({v, l} <- @fonts, do: {"font:" <> v, "Font: " <> l, "Aa", mark(c.font == v)})
  end

  @doc """
  What an empty bar shows (Recent aside): an item selected, its main commands,
  New to-do and New page, then Go to's first two places and the last list opened;
  nothing selected, Add (to-do, page, link, file, list), three places and the
  two lists opened last. Go to skips where you are. Results as `results/4`.
  """
  def defaults(c) do
    c = context(c)
    by_id = Map.new(commands(c), &{elem(&1, 0), &1})
    item = if c.selected, do: ~w(complete star drill:due drill:move delete), else: []
    add = if c.selected, do: ~w(new-todo new-page), else: ["new-todo", "new-page", elem(link_command(c), 0), "add-file", "new-list"]
    skip = here_place(c)
    go = @places |> Enum.take(4) |> Enum.map(&elem(&1, 0)) |> Enum.reject(&(&1 == skip)) |> Enum.take(if(c.selected, do: 2, else: 3))
    open = c.here && String.starts_with?(c.here, "list:") && String.replace_prefix(c.here, "list:", "")

    lists =
      c.recent_lists
      |> Enum.flat_map(fn id -> Enum.filter(c.lists, &(&1.id == id and not &1.is_inbox and &1.id != open)) end)
      |> Enum.take(if(c.selected, do: 1, else: 2))

    for(id <- item ++ add ++ go, cmd = by_id[id], do: {:command, cmd}) ++ for(l <- lists, do: {:list, l.id, l.title})
  end

  @doc """
  Commands only the web has (the Mac does these from its menus or windows): new
  folder, showing completed to-dos, sharing and renaming the open list (`share`:
  it can be shared), activity and settings. They're typed for, not in the empty bar.
  """
  def web_commands(show_completed, share) do
    Enum.filter(
      [
        {"new-folder", "New folder", "▭", ""},
        {"completed", if(show_completed, do: "Hide completed to-dos", else: "Show completed to-dos"), "✓", ""},
        share && {"share", "Share this list…", "☺", ""},
        share && {"rename-list", "Rename this list", "Aa", ""},
        {"activity", "Activity", "◔", ""},
        {"settings", "Settings", "⚙", ""}
      ],
      & &1
    )
  end

  @doc "A drill-in's choices: \"due\", \"move\", \"theme\" or \"add-to\" (`addto:<id>`), with short labels."
  def drill("due", c) do
    case context(c).selected do
      nil ->
        []

      sel ->
        short = %{"due-today" => "Today", "due-tomorrow" => "Tomorrow", "due-next-week" => "Next week", "due-pick" => "Pick a date…", "due-none" => "No due date"}
        for {id, _, glyph, _} <- due_commands(sel), do: {id, short[id], glyph, ""}
    end
  end

  def drill("move", c) do
    c = context(c)

    case c.selected do
      nil -> []
      sel -> for {_, lists} <- c.groups, l <- lists, l.id != sel.list_id, do: {"move:" <> l.id, name(l), "→", ""}
    end
  end

  def drill("theme", c), do: for(t <- context(c).themes, do: {"theme:" <> t, t, "◐", ""})
  def drill("appearance", c), do: for({v, l} <- @appearances, do: {"appearance:" <> v, l, "◑", mark(context(c).appearance == v)})
  def drill("font", c), do: for({v, l} <- @fonts, do: {"font:" <> v, l, "Aa", mark(context(c).font == v)})
  def drill("add-to", c), do: for({_, lists} <- context(c).groups, l <- lists, do: {"addto:" <> l.id, name(l), "≡", ""})
  def drill(_, _), do: []

  @doc """
  A drill-in as it's drawn, filtered by what's typed: `[{title, folder?, results}]`. Its own title,
  then for lists each folder's under the folder's name, as in the sidebar.
  """
  def drill_sections(id, query, c) do
    choices = matches(query, drill(id, c), 100)

    cond do
      choices == [] -> []
      id in ["move", "add-to"] -> in_folders(choices, id, context(c).groups)
      true -> [{drill_title(id), false, commands_of(choices)}]
    end
  end

  defp in_folders(choices, id, groups) do
    groups
    |> Enum.reduce([{drill_title(id), false, []}], fn {folder, lists}, [{title, folder?, before} | rest] = out ->
      ids = MapSet.new(lists, & &1.id)
      results = choices |> Enum.filter(fn {command, _, _, _} -> MapSet.member?(ids, command |> String.split(":", parts: 2) |> List.last()) end) |> commands_of()

      cond do
        results == [] -> out
        folder -> [{folder.title, true, results} | out]
        folder? -> [{"", false, results} | out]
        true -> [{title, false, before ++ results} | rest]
      end
    end)
    |> Enum.reverse()
  end

  defp commands_of(choices), do: Enum.map(choices, &{:command, &1})

  @doc "A drill-in's title."
  def drill_title("due"), do: "Due"
  def drill_title("move"), do: "Move to"
  def drill_title("theme"), do: "Theme"
  def drill_title("add-to"), do: "Add to"
  def drill_title("appearance"), do: "Appearance"
  def drill_title("font"), do: "Font"
  def drill_title(id), do: id

  @doc "Every command whose label holds all the words (case-insensitive), `limit` at most."
  def matches(query, commands, limit \\ 8) do
    words = query |> String.downcase() |> String.split()
    commands |> Enum.filter(fn {_, label, _, _} -> Enum.all?(words, &String.contains?(String.downcase(label), &1)) end) |> Enum.take(limit)
  end

  @doc """
  ⌘K as commands and search (fixtures/command_search.json): nothing typed,
  `defaults`; ">" first, commands only; otherwise up to 3 commands, lists
  holding every word (5), items (8), "show all" when there are items, and last
  the quick add row. Lists are `{id, title}`; hits are maps with `:task_id`.
  Results are `{:command, c} | {:list, id, title} | {:item, hit} | {:show_all, q} | {:add, q}`.
  """
  def results(query, commands, defaults, lists, hits) do
    q = String.trim(query)

    cond do
      q == "" ->
        defaults

      String.starts_with?(q, ">") ->
        for c <- matches(String.slice(q, 1..-1//1), commands), do: {:command, c}

      true ->
        words = q |> String.downcase() |> String.split()
        found = for {id, title} <- lists, Enum.all?(words, &String.contains?(String.downcase(title), &1)), do: {:list, id, title}

        Enum.map(matches(q, commands, 3), &{:command, &1}) ++
          Enum.take(found, 5) ++
          Enum.map(Enum.take(hits, 8), &{:item, &1}) ++
          if(hits == [], do: [], else: [{:show_all, q}]) ++ [{:add, q}]
    end
  end

  @doc "The section a result goes in (WxCore CommandBarSections); `typed`: something is typed."
  def section({:command, {id, _, _, _}}, c, _typed) do
    c = context(c)

    cond do
      id in @item_commands -> item_title(c.selected)
      id in @add_commands -> "Add to " <> ((l = add_to(c)) && name(l) || "Inbox")
      String.starts_with?(id, "go:") -> "Go to"
      String.starts_with?(id, "move:") -> "Move to"
      String.starts_with?(id, "theme:") or id == "drill:theme" -> "Themes"
      Enum.any?(~w(appearance: font: drill:appearance drill:font), &String.starts_with?(id, &1)) -> "Appearance"
      true -> "General"
    end
  end

  def section({:list, _, _}, _c, typed), do: if(typed, do: "Lists", else: "Go to")
  def section({:add, _}, _c, _typed), do: ""
  def section(_, _c, _typed), do: "Items"

  defp mark(true), do: "✓"
  defp mark(false), do: ""

  defp item_title(nil), do: "To-do"

  defp item_title(sel) do
    case String.trim(sel.title || "") do
      "" -> %{"page" => "Page", "link" => "Link", "file" => "File"}[sel.kind] || "To-do"
      title -> title
    end
  end

  @doc "Results in titled sections, `[{title, results}]`, Recent first when nothing is typed (`recent`, newest first, 3 at most)."
  def sections(query, results, recent, c) do
    typed = String.trim(query) != ""
    latest = if typed, do: [], else: recent |> Enum.uniq_by(&result_id/1) |> Enum.take(3)
    seen = MapSet.new(latest, &result_id/1)
    rest = Enum.reject(results, &(result_id(&1) in seen))

    grouped =
      Enum.reduce(rest, [], fn r, acc ->
        title = section(r, c, typed)

        case Enum.find_index(acc, fn {t, _} -> t == title end) do
          nil -> acc ++ [{title, [r]}]
          i -> List.update_at(acc, i, fn {t, rs} -> {t, rs ++ [r]} end)
        end
      end)

    if latest == [], do: grouped, else: [{"Recent", latest} | grouped]
  end

  @doc "A result's id, as the fixture writes it."
  def result_id({:command, {id, _, _, _}}), do: "command:" <> id
  def result_id({:list, id, _}), do: "list:" <> id
  def result_id({:item, hit}), do: "item:" <> hit.task_id
  def result_id({:show_all, q}), do: "all:" <> q
  def result_id({:add, q}), do: "add:" <> q
end
