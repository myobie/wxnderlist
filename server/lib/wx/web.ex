defmodule Wx.Web do
  @moduledoc """
  Reads and writes for the web app. The web has no local store: it reads
  Postgres (only what the user can see) and writes through `Wx.Api.Router`,
  the same door the apps use, so permissions, revisions, bumps and live
  updates are identical. As a server-side writer it sends the row's current
  revision, so it never conflicts with itself (see architecture.md).
  """

  import Ecto.Query
  alias Wx.{ItemQuery, Repo, User}
  alias Wx.Sync.Reads

  @memo :wx_web_reading

  # ── Reads ────────────────────────────────────────────────────────────────

  @doc """
  Runs `fun` with reads that many others repeat (the lists you can open, your
  settings) read once and reused inside it: one load of the web app asks
  for each several times. Only for reads: nothing inside may write.
  """
  def reading(fun) do
    if Process.get(@memo) do
      fun.()
    else
      Process.put(@memo, %{})

      try do
        fun.()
      after
        Process.delete(@memo)
      end
    end
  end

  defp memo(key, fun) do
    case Process.get(@memo) do
      nil ->
        fun.()

      cache when is_map_key(cache, key) ->
        cache[key]

      cache ->
        value = fun.()
        Process.put(@memo, Map.put(cache, key, value))
        value
    end
  end

  @doc "Every live list the user can open (direct memberships and shared folders)."
  def readable_lists(%User{} = user), do: memo({:readable_lists, user.id}, fn -> read_lists(user) end)

  defp read_lists(user) do
    direct = for m <- Reads.memberships_for_user(user), m.status == "accepted", do: m.list_id
    folders = for m <- Reads.folder_memberships_for_user(user), m.status == "accepted", do: m.shared_folder_id
    Enum.uniq_by(Reads.lists_by_ids(user, direct) ++ Reads.lists_in_folders(user, folders), & &1.id)
  end

  @doc """
  The lists in the order they count in across lists (WxCore's `Store.lists`): by my place for
  the list, or for the shared folder it's in, then the list's own, then id. Starred, Assigned, All
  and Agents go in it, and so do the sections of Group by List.
  """
  def lists_in_order(%User{} = user) do
    lists = for m <- Reads.memberships_for_user(user), m.status == "accepted", into: %{}, do: {m.list_id, m.sidebar_position}
    folders = for m <- Reads.folder_memberships_for_user(user), m.status == "accepted", into: %{}, do: {m.shared_folder_id, m.sidebar_position}
    user |> readable_lists() |> Enum.sort_by(&{folders[&1.shared_folder_id] || lists[&1.id] || "", &1.position || "", &1.id})
  end

  defp by_list(tasks, user) do
    rank = user |> lists_in_order() |> Enum.with_index() |> Map.new(fn {l, i} -> {l.id, i} end)
    Enum.sort_by(tasks, &{rank[&1.list_id], &1.position, &1.id})
  end

  @doc """
  Of these lists, the ones shared with someone: more than one accepted member,
  not counting your own agents (as the apps count them, `Store.memberCounts`).
  """
  def shared_lists(%User{} = user, list_ids) do
    from(m in Wx.ListMembership,
      left_join: u in User, on: u.id == m.user_id,
      where: m.list_id in ^list_ids and m.status == "accepted" and is_nil(m.deleted_at),
      where: not (u.kind == "agent" and u.owner_id == ^user.id),
      group_by: m.list_id,
      having: count(m.id) > 1,
      select: m.list_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  The sidebar: `%{inbox, items, invitations}` where items are
  `{:list, list, open}`, `{:private_folder, folder, [{list, open}]}` or
  `{:shared_folder, folder, [{list, open}]}` in the user's order. `shared` is
  the ids of lists with someone else in them, `marks` the other people in
  each list and shared folder (`Wx.ShareMark`, the mark on its row).
  """
  def sidebar(%User{} = user) do
    memberships = Reads.memberships_for_user(user)
    folder_memberships = Reads.folder_memberships_for_user(user)
    lists = Map.new(readable_lists(user), &{&1.id, &1})
    open = open_counts(Map.keys(lists))
    with_count = fn l -> {l, Map.get(open, l.id, 0)} end
    folders = live_by_id(Wx.SharedFolder, Enum.map(folder_memberships, & &1.shared_folder_id))
    invited = live_by_id(Wx.List, for(m <- memberships, m.status == "pending", do: m.list_id))
    private = Reads.private_folders(user)
    private_ids = MapSet.new(private, & &1.id)
    accepted = Enum.filter(memberships, &(&1.status == "accepted"))

    top =
      for m <- accepted, l = lists[m.list_id], l != nil, is_nil(l.shared_folder_id), not l.is_inbox,
          is_nil(m.private_folder_id) or not MapSet.member?(private_ids, m.private_folder_id) do
        {m.sidebar_position, {:list, l, Map.get(open, l.id, 0)}}
      end

    private_items =
      for f <- private do
        inside =
          accepted
          |> Enum.filter(&(&1.private_folder_id == f.id))
          |> Enum.sort_by(&{&1.sidebar_position, &1.id})
          |> Enum.flat_map(fn m -> if l = lists[m.list_id], do: [with_count.(l)], else: [] end)

        {f.sidebar_position, {:private_folder, f, inside}}
      end

    shared_items =
      for fm <- folder_memberships, fm.status == "accepted", f = folders[fm.shared_folder_id] do
        inside = lists |> Map.values() |> Enum.filter(&(&1.shared_folder_id == f.id)) |> Enum.sort_by(&{&1.position, &1.id}) |> Enum.map(with_count)
        {fm.sidebar_position, {:shared_folder, f, inside}}
      end

    invitations =
      for(m <- memberships, m.status == "pending", l = invited[m.list_id], do: {:list, m, l.title}) ++
        for(m <- folder_memberships, m.status == "pending", f = folders[m.shared_folder_id], do: {:folder, m, f.title})

    inbox = lists |> Map.values() |> Enum.find(& &1.is_inbox)

    %{
      inbox: inbox && with_count.(inbox),
      shared: shared_lists(user, Map.keys(lists)),
      marks: Wx.ShareMark.marks(user, Map.keys(lists), Map.keys(folders)),
      # My own memberships, by list and by shared folder: what I own (Delete) or can only leave.
      mine: Map.new(memberships, &{&1.list_id, &1}),
      my_folders: Map.new(folder_memberships, &{&1.shared_folder_id, &1}),
      items: (top ++ private_items ++ shared_items) |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1)),
      invitations: invitations
    }
  end

  defp live_by_id(_schema, []), do: %{}
  defp live_by_id(schema, ids), do: from(r in schema, where: r.id in ^ids and is_nil(r.deleted_at)) |> Repo.all() |> Map.new(&{&1.id, &1})

  defp open_counts([]), do: %{}

  defp open_counts(list_ids) do
    Wx.Task
    |> where([t], t.list_id in ^list_ids and is_nil(t.deleted_at) and not t.completed)
    |> group_by([t], t.list_id)
    |> select([t], {t.list_id, count(t.id)})
    |> Repo.all()
    |> Map.new()
  end

  @smart ~w(assigned starred today tomorrow agents all completed)

  def smart_lists, do: @smart

  def smart_title("assigned"), do: "Assigned to me"
  def smart_title(kind), do: String.capitalize(kind)

  @doc "To-dos in a list (in the user's sort) or a smart list. Completed ones last, newest first."
  def tasks_in_list(%User{} = user, list_id) do
    # Only lists you've joined: an invitation's list can be read, but the page shows the invitation instead.
    tasks =
      if Wx.UUIDv7.valid?(list_id) and Reads.member_of_list?(user, list_id),
        do: Reads.tasks_for_list(user, list_id) |> Enum.sort_by(&{&1.position, &1.id}),
        else: []

    case list_preference(user, list_id) do
      %{sort: sort, manual_order: order} -> Wx.ListSort.sort(tasks, sort, order)
      nil -> tasks
    end
  end

  @doc "My preference for a list (its sort and my own order), or nil."
  def list_preference(%User{} = user, list_id) do
    if is_binary(list_id) and Wx.UUIDv7.valid?(list_id),
      do: Repo.one(from p in Wx.ListPreference, where: p.user_id == ^user.id and p.list_id == ^list_id and is_nil(p.deleted_at))
  end

  @doc "How I sort a list: `shared` (the default), `alpha`, `recent`, `due` or `manual` (Wx.ListSort)."
  def list_sort(%User{} = user, list_id) do
    case list_preference(user, list_id) do
      %{sort: sort} -> sort
      nil -> "shared"
    end
  end

  @doc """
  Sets how I sort a list, like WxCore's `setSort`: choosing my own order for
  the first time starts it from the order shown now; otherwise my own order is kept.
  """
  def set_sort(%User{} = user, list_id, sort) do
    current = list_preference(user, list_id)

    order =
      if sort == "manual" and (is_nil(current) or current.manual_order == []),
        do: user |> tasks_in_list(list_id) |> Enum.map(& &1.id),
        else: (current && current.manual_order) || []

    set_preference(user, list_id, current, sort, order)
  end

  @doc "What I picked to group a view by (`{:list, id}` or `{:smart, kind}`), or nil: `Wx.Grouping.applied/3` says what that shows."
  def chosen_grouping(%User{} = user, {:list, id}) do
    case list_preference(user, id) do
      %{group_by: by} -> by
      nil -> nil
    end
  end

  def chosen_grouping(%User{} = user, {:smart, kind}), do: setting(user, "group_by." <> kind, nil)
  def chosen_grouping(%User{}, _view), do: nil

  @doc "Groups a view by one of its choices, for me alone, like WxCore's `setGrouping`: a list's sort and my own order stay."
  def set_grouping(%User{} = user, {:list, id}, by) do
    case list_preference(user, id) do
      nil -> api(user, "POST", "list_preferences", %{"id" => new_id(), "list_id" => id, "group_by" => by})
      pref -> api(user, "PUT", "list_preferences/#{pref.id}", %{"revision" => pref.revision, "group_by" => by})
    end
  end

  def set_grouping(%User{} = user, {:smart, kind}, by), do: set_setting(user, "group_by." <> kind, by)

  @doc "I've read a list's chat up to this message. Never goes back, and writes nothing when it's no news (WxCore's `markChatRead`)."
  def mark_chat_read(%User{} = user, list_id, through) do
    pref = list_preference(user, list_id)

    cond do
      not Wx.UUIDv7.valid?(through) or not Repo.exists?(from m in Wx.Message, where: m.id == ^through and m.list_id == ^list_id) -> {:ok, nil}
      pref == nil -> api(user, "POST", "list_preferences", %{"id" => new_id(), "list_id" => list_id, "chat_read_through_id" => through})
      through > (pref.chat_read_through_id || "") -> api(user, "PUT", "list_preferences/#{pref.id}", %{"revision" => pref.revision, "chat_read_through_id" => through})
      true -> {:ok, nil}
    end
  end

  @doc """
  Moves a to-do in my own order of its list (only I see it), before `before_id`
  or at the end, like WxCore's `reorderTaskPrivately`.
  """
  def reorder_privately(%User{} = user, list_id, moving_id, before_id) do
    order = user |> tasks_in_list(list_id) |> Enum.map(& &1.id) |> Enum.reject(&(&1 == moving_id))
    index = (before_id && Enum.find_index(order, &(&1 == before_id))) || length(order)
    set_preference(user, list_id, list_preference(user, list_id), "manual", List.insert_at(order, index, moving_id))
  end

  defp set_preference(user, list_id, nil, sort, order),
    do: api(user, "POST", "list_preferences", %{"id" => new_id(), "list_id" => list_id, "sort" => sort, "manual_order" => order})

  defp set_preference(user, _list_id, pref, sort, order),
    do: api(user, "PUT", "list_preferences/#{pref.id}", %{"revision" => pref.revision, "sort" => sort, "manual_order" => order})

  def tasks(user, view, today \\ Date.utc_today())

  def tasks(%User{} = user, {:list, list_id}, _today), do: tasks_in_list(user, list_id)
  def tasks(%User{} = user, {:search, q}, today), do: found(user, ItemQuery.parse(q), today)
  # What's in the Trash isn't to-dos any more (Wx.TrashContent).
  def tasks(%User{}, {:trash, _}, _today), do: []

  # Today and Tomorrow are relative to the user's day (the page passes its local date): Today holds
  # what is due that day or before, Tomorrow what is due the day after (WxCore's Store.holds, fixtures/smart_days.json).
  def tasks(%User{} = user, {:smart, kind}, today) when kind in @smart, do: smart_found(user, kind, smart_query(user, kind), today)

  @doc "What a smart list shows when it looks for `query`: its own rows, in its own order."
  def smart_found(%User{} = user, kind, query, today) do
    query = smart_tasks(user, readable_list_ids(user), query, today)

    # As WxCore's Store.smartLists.
    case kind do
      # By position alone: a drag there sets it, moving it in its list too.
      k when k in ~w(today tomorrow) -> query |> order_by([t], [t.position, t.id]) |> Repo.all()
      "completed" -> query |> newest_completed() |> Repo.all()
      _ -> query |> Repo.all() |> by_list(user)
    end
  end

  defp newest_completed(tasks), do: tasks |> order_by([t], desc: coalesce(t.completed_at, t.updated_at), desc: t.id) |> limit(200)

  @doc """
  What a search finds, by list and position, as WxCore's `Store.items`. With words, completed ones too (the
  page keeps them folded), the newest 200. An empty search finds nothing.
  """
  def found(%User{} = user, %ItemQuery{} = query, today) do
    if ItemQuery.empty?(query) do
      []
    else
      list_ids = readable_list_ids(user)
      completed = {:is, "completed"}
      open = if completed in query.pills, do: [], else: user |> smart_tasks(list_ids, query, today) |> Repo.all() |> by_list(user)
      done = if completed in query.pills or query.words != "", do: user |> smart_tasks(list_ids, ItemQuery.add(query, completed), today) |> newest_completed() |> Repo.all(), else: []
      open ++ done
    end
  end

  # MARK: Saved searches: a setting each, `saved_search.<id>` (WxCore's SavedSearch)

  @doc "The searches the person keeps, in their order: `%{id, title, emoji, name, query, position}`."
  def saved_searches(%User{} = user) do
    from(s in Wx.Setting, where: s.user_id == ^user.id and is_nil(s.deleted_at) and like(s.key, "saved\\_search.%"), select: {s.key, s.value})
    |> Repo.all()
    |> Enum.flat_map(fn {"saved_search." <> id, value} ->
      case Jason.decode(value) do
        {:ok, %{"title" => title, "query" => query, "position" => position}} ->
          {emoji, name} = Wx.ListTitle.split(title)
          [%{id: id, title: title, emoji: emoji, name: name, query: ItemQuery.parse(query), position: position}]

        _ ->
          []
      end
    end)
    |> Enum.sort_by(&{&1.position, &1.id})
  end

  @doc "Each saved search with how many open items it finds."
  def saved_counts(%User{} = user, searches, today) do
    list_ids = readable_list_ids(user)
    for s <- searches, do: {s, user |> smart_tasks(list_ids, s.query, today) |> where([t], not t.completed) |> Repo.aggregate(:count)}
  end

  @doc "Keeps a search, after the others: `{:ok, id}`."
  def add_saved_search(%User{} = user, title, %ItemQuery{} = query) do
    id = new_id()
    last = user |> saved_searches() |> List.last()
    position = Wx.FractionalIndex.key_between!(last && last.position, nil)
    with {:ok, _} <- set_setting(user, "saved_search." <> id, saved_value(title, query, position)), do: {:ok, id}
  end

  @doc "Renames a saved search (`title:`), or changes what it looks for (`query:`)."
  def update_saved_search(%User{} = user, id, changes) do
    case Enum.find(saved_searches(user), &(&1.id == id)) do
      nil -> {:error, "That's gone."}
      s -> set_setting(user, "saved_search." <> id, saved_value(changes[:title] || s.title, changes[:query] || s.query, s.position))
    end
  end

  def delete_saved_search(%User{} = user, id) do
    case Repo.one(from s in Wx.Setting, where: s.user_id == ^user.id and s.key == ^("saved_search." <> id) and is_nil(s.deleted_at), select: s.id) do
      nil -> {:error, "That's gone."}
      row -> delete(user, Wx.Setting, "settings", row)
    end
  end

  defp saved_value(title, query, position), do: Jason.encode!(%{"position" => position, "query" => ItemQuery.text(query), "title" => String.trim(title)})

  @doc "Changes what a smart list looks for; its own again when it's the same (WxCore's `setQuery`)."
  def set_smart_query(%User{} = user, kind, %ItemQuery{} = query) when kind in @smart,
    do: set_setting(user, "smart_query." <> kind, if(query == ItemQuery.standard(kind), do: "auto", else: "?" <> ItemQuery.text(query)))

  @doc "What there is to look for: my lists, the people (and agents) on them without me, and the tags (`Wx.QueryWords`)."
  def query_names(%User{} = user) do
    lists = lists_in_order(user)
    ids = Enum.map(lists, & &1.id)
    folders = lists |> Enum.map(& &1.shared_folder_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    on_lists = from m in Wx.ListMembership, where: m.list_id in ^ids and m.status == "accepted" and is_nil(m.deleted_at), select: m.user_id
    on_folders = from m in Wx.FolderMembership, where: m.shared_folder_id in ^folders and m.status == "accepted" and is_nil(m.deleted_at), select: m.user_id
    people = Repo.all(from u in User, where: (u.id in subquery(on_lists) or u.id in subquery(on_folders)) and u.id != ^user.id, select: {u.id, u.name})

    %{
      lists: Enum.map(lists, &{&1.id, if(&1.is_inbox, do: "Inbox", else: &1.title)}),
      people: Enum.sort_by(people, fn {id, name} -> {String.downcase(name || ""), id} end),
      tags: tags(ids)
    }
  end

  @doc "How many to-dos each of these smart lists holds, counted in the database: `[{kind, count}]`."
  def smart_counts(%User{} = user, kinds, today) do
    list_ids = readable_list_ids(user)
    kept = kept_settings(user, Enum.map(kinds, &"smart_query.#{&1}"))
    for kind <- kinds, do: {kind, user |> smart_tasks(list_ids, ItemQuery.smart(kind, kept["smart_query.#{kind}"]), today) |> Repo.aggregate(:count)}
  end

  defp readable_list_ids(user), do: user |> readable_lists() |> Enum.map(& &1.id)

  # What a smart list looks for: its own search, or the one its person made of it (`smart_query.<kind>`).
  def smart_query(%User{} = user, kind), do: ItemQuery.smart(kind, setting(user, "smart_query.#{kind}", "auto"))

  defp kept_settings(user, keys),
    do: Map.new(Repo.all(from s in Wx.Setting, where: s.user_id == ^user.id and s.key in ^keys and is_nil(s.deleted_at), select: {s.key, s.value}))

  defp smart_tasks(user, list_ids, query, today),
    do: ItemQuery.narrow(from(t in Wx.Task, where: t.list_id in ^list_ids and is_nil(t.deleted_at)), query, user, list_ids, today)

  @smart_defaults %{"assigned" => "auto", "starred" => "auto", "today" => "show", "tomorrow" => "auto", "agents" => "auto", "all" => "hide", "completed" => "hide"}

  @doc "The Agents smart list, mine (agents I made) or everyone's (any agent's on my lists), by list."
  def agents_tasks(%User{} = user, scope, today \\ Date.utc_today(), query \\ nil) do
    query = query || smart_query(user, "agents")
    # Everyone's: any agent, with whatever else it's narrowed to.
    query = if scope == "everyone" and {:assigned, "my-agents"} in query.pills, do: ItemQuery.add(query, {:assigned, "agents"}), else: query
    user |> smart_tasks(readable_list_ids(user), query, today) |> Repo.all() |> by_list(user)
  end

  @doc """
  The smart lists the sidebar shows, in order, with how many to-dos each
  holds. By the `smart_list.<kind>` setting, like WxCore's
  `visibleSmartLists`: "show" shows it, "auto" only when it isn't empty, and
  anything else hides it. The lists and settings are read once (the sidebar
  draws on every change).
  """
  def visible_smart_lists(%User{} = user, today) do
    list_ids = readable_list_ids(user)
    settings = kept_settings(user, Enum.flat_map(@smart, &["smart_list.#{&1}", "smart_query.#{&1}"]))

    for kind <- @smart,
        setting = Map.get(settings, "smart_list.#{kind}", @smart_defaults[kind]),
        setting in ["show", "auto"],
        count = user |> smart_tasks(list_ids, ItemQuery.smart(kind, settings["smart_query.#{kind}"]), today) |> Repo.aggregate(:count),
        setting == "show" or count > 0,
        do: {kind, count}
  end

  def search_tasks(%User{} = user, q) do
    list_ids = user |> readable_lists() |> Enum.map(& &1.id)
    from(t in Wx.Task, where: t.list_id in ^list_ids and is_nil(t.deleted_at), order_by: [t.completed, t.position], limit: 100)
    |> matching(q, list_ids)
    |> Repo.all()
  end

  @doc "Narrows a to-do query to those whose title, page or comments (in `list_ids`) contain `q`."
  def matching(query, q, list_ids) do
    like = "%" <> String.replace(q, ~w(% _ \\), &("\\" <> &1)) <> "%"

    page_tasks = from p in Wx.Page, where: p.list_id in ^list_ids and is_nil(p.deleted_at) and ilike(p.plain_text, ^like), select: p.task_id
    comment_tasks = from c in Wx.Comment, where: c.list_id in ^list_ids and is_nil(c.deleted_at) and ilike(c.text, ^like), select: c.task_id

    where(query, [t], ilike(t.title, ^like) or t.id in subquery(page_tasks) or t.id in subquery(comment_tasks))
  end

  # The apps' hashtag rule (WxCore `QuickAdd.hashtags`): # after a space or at the
  # start, then letters, digits, _ and -; lowercase.
  @hashtag ~r/(?:^|\s)#([\p{L}\p{N}_-]+)/u

  @doc "The hashtags in a text, lowercase, each once, in order."
  def hashtags(text) when is_binary(text), do: @hashtag |> Regex.scan(text, capture: :all_but_first) |> Enum.map(fn [t] -> String.downcase(t) end) |> Enum.uniq()
  def hashtags(_), do: []

  @doc "To-dos with #tag (lowercase, already checked to be a hashtag) in their title, page or comments."
  def tagged(query, tag, list_ids) do
    pattern = "(^|[[:space:]])#" <> tag <> "([^[:alnum:]_-]|$)"

    page_tasks = from p in Wx.Page, where: p.list_id in ^list_ids and is_nil(p.deleted_at) and fragment("? ~* ?", p.plain_text, ^pattern), select: p.task_id
    comment_tasks = from c in Wx.Comment, where: c.list_id in ^list_ids and is_nil(c.deleted_at) and fragment("? ~* ?", c.text, ^pattern), select: c.task_id

    where(query, [t], fragment("? ~* ?", t.title, ^pattern) or t.id in subquery(page_tasks) or t.id in subquery(comment_tasks))
  end

  @doc "Every hashtag in these lists' to-dos (titles, pages, comments), alphabetically."
  def tags(list_ids) do
    texts =
      Repo.all(from t in Wx.Task, where: t.list_id in ^list_ids and is_nil(t.deleted_at) and like(t.title, "%#%"), select: t.title) ++
        Repo.all(from p in Wx.Page, where: p.list_id in ^list_ids and is_nil(p.deleted_at) and like(p.plain_text, "%#%"), select: p.plain_text) ++
        Repo.all(from c in Wx.Comment, where: c.list_id in ^list_ids and is_nil(c.deleted_at) and like(c.text, "%#%"), select: c.text)

    texts |> Enum.flat_map(&hashtags/1) |> Enum.uniq() |> Enum.sort()
  end

  @doc "A to-do with its comments, files, subtasks, links and my reminder, if I can read it."
  def task_detail(%User{} = user, task_id) do
    with true <- is_binary(task_id) and Wx.UUIDv7.valid?(task_id),
         [task] <- Reads.tasks_by_ids(user, [task_id]),
         # Not from a list you're only invited to (hidden until you accept).
         true <- Reads.member_of_list?(user, task.list_id) do
      live = fn schema -> schema |> where([r], r.task_id == ^task_id and is_nil(r.deleted_at)) |> order_by(:id) |> Repo.all() end

      %{
        task: task,
        comments: live.(Wx.Comment),
        files: live.(Wx.Attachment),
        subtasks: Wx.Subtask |> where([r], r.task_id == ^task_id and is_nil(r.deleted_at)) |> order_by([r], [r.position, r.id]) |> Repo.all(),
        linked: linked_items(user, task_id),
        links: Wx.Link |> where([r], r.task_id == ^task_id and is_nil(r.deleted_at)) |> order_by([r], [r.position, r.id]) |> Repo.all(),
        reminder: Repo.one(from r in Wx.Reminder, where: r.task_id == ^task_id and r.user_id == ^user.id and is_nil(r.deleted_at)),
        members: Reads.memberships_for_list(user, task.list_id) |> Enum.filter(&(&1.status == "accepted"))
      }
      # Who it can be assigned to: the list's members (WxCore's Store.people(inList:)).
      |> then(fn d -> Map.put(d, :assignable, Enum.map(d.members, &{&1.user_id, nil})) end)
    else
      _ -> nil
    end
  end

  @doc "Each file item's type: its first file's extension, upper-cased (\"PDF\")."
  def file_types(tasks) do
    ids = for t <- tasks, t.kind == "file", do: t.id

    Repo.all(from f in Wx.Attachment, where: f.task_id in ^ids and is_nil(f.deleted_at), order_by: f.id, select: {f.task_id, f.name})
    |> Enum.reduce(%{}, fn {task_id, name}, acc ->
      ext = name |> Path.extname() |> String.trim_leading(".") |> String.upcase()
      Map.put_new(acc, task_id, if(ext == "", do: "FILE", else: ext))
    end)
  end

  @doc """
  Which views have the filter pills: every list, and every smart list but Agents (its row is
  its scope switcher) (WxCore's `ItemFilter.filters`).
  A view with pills shows them only when `item_bar` has some.
  """
  def item_pills?({:list, _}), do: true
  def item_pills?({:smart, kind}), do: kind != "agents"
  def item_pills?(_), do: false

  @doc """
  The title a new item gets with the pill `filter` (an id) on: a tag picked adds its
  "#tag" at the end, unless the title has it already (in any letters); otherwise as it is.
  WxCore's ItemFilter.adding (fixtures/item_filters.json "adding").
  """
  def adding_with_filter(title, filter) do
    {tag, _kind} = filter_parts(filter)

    cond do
      is_nil(tag) or tag in hashtags(title) -> title
      String.trim(title) == "" -> "#" <> tag
      true -> title <> " #" <> tag
    end
  end

  @doc """
  The filter pills above a list (WxCore's `ItemFilter.bar`, `fixtures/item_filters.json`),
  from the items that count (the open ones; in Completed the completed ones): a pill per tag ("#home"), then one per kind (To-dos, Pages, Links, then
  each file type) where there are two kinds or more. A picked one stands alone, with what
  narrows it once more beside it: a tag's kinds, or a kind's tags. At most one tag and one kind,
  in the order they were picked (`"tag:food|links"`, `"links|tag:food"`).

  `%{pills: [%{id, label, count, on, pick}], selected: id}`. `pick` is what a click picks (on a
  picked one, what's left without it). `selected` is the filter that applies, "all" for none: a
  part whose items went away falls away, so a filter never hides items without showing it.
  """
  def item_bar(tasks, types, chosen) do
    {tag, kind} = filter_parts(chosen)
    tags = item_tags(tasks)
    kinds = item_kinds(tasks, types)
    # Kinds to filter: two or more (only to-dos, say, is nothing to filter).
    several = length(kinds) > 1
    tag = if tag in tags, do: tag
    kind = if several and kind in kinds, do: kind
    kind = if Enum.any?(tasks, &item_matches?(&1, filter_id(tag, kind), types)), do: kind
    selected = if kind_first?(chosen), do: filter_id_kind_first(tag, kind), else: filter_id(tag, kind)
    shown = Enum.filter(tasks, &item_matches?(&1, selected, types))

    on = fn id, leaves -> %{id: id, label: filter_label(id), count: length(shown), on: true, pick: leaves} end

    off = fn id, pick ->
      %{id: id, label: filter_label(id), count: Enum.count(tasks, &item_matches?(&1, pick, types)), on: false, pick: pick}
    end

    pills =
      cond do
        tag && kind ->
          two = [on.("tag:" <> tag, kind), on.(kind, "tag:" <> tag)]
          if kind_first?(chosen), do: Enum.reverse(two), else: two

        tag ->
          its = item_kinds(shown, types)
          [on.("tag:" <> tag, "all") | if(length(its) > 1, do: Enum.map(its, &off.(&1, filter_id(tag, &1))), else: [])]

        kind ->
          [on.(kind, "all") | Enum.map(item_tags(shown), &off.("tag:" <> &1, filter_id_kind_first(&1, kind)))]

        true ->
          Enum.map(tags, &off.("tag:" <> &1, "tag:" <> &1)) ++ if(several, do: Enum.map(kinds, &off.(&1, &1)), else: [])
      end

    %{pills: pills, selected: selected}
  end

  defp item_tags(tasks), do: tasks |> Enum.flat_map(&hashtags(&1.title)) |> Enum.uniq() |> Enum.sort()

  # To-dos, Pages, Links, then the file types by name.
  defp item_kinds(tasks, types) do
    kinds = for id <- ~w(todos pages links), Enum.any?(tasks, &item_matches?(&1, id, types)), do: id
    kinds ++ (tasks |> Enum.flat_map(&List.wrap(types[&1.id])) |> Enum.uniq() |> Enum.sort() |> Enum.map(&("file:" <> &1)))
  end

  # A filter's tag and kind, nil for one it doesn't have. A tag has no "|" in it.
  defp filter_parts("tag:" <> rest) do
    case String.split(rest, "|", parts: 2) do
      [tag, kind] -> {String.downcase(tag), kind |> filter_parts() |> elem(1)}
      [tag] -> {String.downcase(tag), nil}
    end
  end

  # "links|tag:food": the kind was picked first.
  defp filter_parts(id) when is_binary(id) do
    case kind_first?(id) && Regex.run(~r/\A(.*)\|tag:(.*)\z/s, id) do
      [_, kind, tag] -> {String.downcase(tag), kind |> kind_part() |> elem(1)}
      _ -> kind_part(id)
    end
  end

  defp filter_parts(_), do: {nil, nil}

  defp kind_first?(id), do: is_binary(id) and not String.starts_with?(id, "tag:") and String.contains?(id, "|tag:")

  defp kind_part("notes"), do: {nil, "pages"}
  defp kind_part("file:" <> _ = kind), do: {nil, kind}
  defp kind_part(kind) when kind in ~w(todos pages links), do: {nil, kind}
  defp kind_part(_), do: {nil, nil}

  defp filter_id(nil, nil), do: "all"
  defp filter_id(nil, kind), do: kind
  defp filter_id(tag, nil), do: "tag:" <> tag
  defp filter_id(tag, kind), do: "tag:" <> tag <> "|" <> kind

  defp filter_id_kind_first(tag, kind) when is_nil(tag) or is_nil(kind), do: filter_id(tag, kind)
  defp filter_id_kind_first(tag, kind), do: kind <> "|tag:" <> tag

  defp filter_label("todos"), do: "To-dos"
  defp filter_label("pages"), do: "Pages"
  defp filter_label("links"), do: "Links"
  defp filter_label("file:" <> ext), do: ext
  defp filter_label("tag:" <> tag), do: "#" <> tag

  def item_matches?(task, filter, types) do
    {tag, kind} = filter_parts(filter)
    (is_nil(tag) or tag in hashtags(task.title)) and kind_matches?(task, kind, types)
  end

  defp kind_matches?(_task, nil, _types), do: true
  defp kind_matches?(task, "todos", _types), do: task.kind == "todo"
  defp kind_matches?(task, "pages", _types), do: task.kind == "page"
  defp kind_matches?(task, "links", _types), do: task.kind == "link"
  defp kind_matches?(task, "file:" <> ext, types), do: types[task.id] == ext

  @doc """
  Items linked to this one, as the person can see them. Each is a map:

  - `link`: the item link;
  - `item`: the other item (nil when it's `:unavailable` or `:gone`);
  - `list`: the other item's list, when it's in another list they can open
    (nil in the same list, and when unavailable);
  - `state`: `:linked` (the item is here: in this list, or another list they can
    open), `:unavailable` (in a list they can't open: the link shows, never what
    it's to), or `:gone` (it was in a list they can open and isn't there any more);
  - `from`: true for a link made on an item in another list ("Linked from …").

  Links made on this item show either way. A link made on another item shows
  only if they can open that item's list (its link lives there): in the same list
  it's two-way as it always was; from another list it's a backlink. A link in the
  same list whose other item was deleted doesn't show, as before. Only lists the
  person has accepted count: nothing about a list they can't open is read here.
  """
  def linked_items(%User{} = user, task_id) do
    links = Repo.all(from l in Wx.ItemLink, where: (l.task_id == ^task_id or l.other_task_id == ^task_id) and is_nil(l.deleted_at), order_by: l.id)
    lists = user |> readable_lists() |> Map.new(&{&1.id, &1})
    others = Enum.map(links, &if(&1.task_id == task_id, do: &1.other_task_id, else: &1.task_id))
    by_id = user |> Reads.tasks_by_ids(others) |> Enum.filter(&Map.has_key?(lists, &1.list_id)) |> Map.new(&{&1.id, &1})
    here = Repo.one(from t in Wx.Task, where: t.id == ^task_id, select: t.list_id)
    # Of the items they can't see, those that still exist somewhere (so: unavailable, not gone).
    missing = Enum.reject(others, &Map.has_key?(by_id, &1))
    live = MapSet.new(Repo.all(from t in Wx.Task, where: t.id in ^missing and is_nil(t.deleted_at), select: t.id))
    ctx = %{task_id: task_id, here: here, by_id: by_id, lists: lists, live: live}

    for l <- links, entry = linked_entry(l, ctx), entry != nil, do: entry
  end

  # A link made on this item: to an item here, in another list, or gone.
  defp linked_entry(%{task_id: id} = l, %{task_id: id} = ctx) do
    case ctx.by_id[l.other_task_id] do
      %{list_id: list_id} = item when list_id == l.list_id -> %{link: l, item: item, list: nil, state: :linked, from: false}
      %{} = item -> %{link: l, item: item, list: ctx.lists[item.list_id], state: :linked, from: false}
      nil -> unseen_entry(l, ctx)
    end
  end

  # A link made on another item, to this one: shown only when that item's list is one
  # they can open (and the item is there). In the same list it's the same as today.
  defp linked_entry(l, ctx) do
    case ctx.by_id[l.task_id] do
      nil -> nil
      %{list_id: list_id} = item when list_id == ctx.here -> %{link: l, item: item, list: nil, state: :linked, from: false}
      item -> %{link: l, item: item, list: ctx.lists[item.list_id], state: :linked, from: true}
    end
  end

  # The other item isn't one they can see. Still somewhere: unavailable. Deleted from a
  # list they can open: gone (from this list: not shown, as before). Else unavailable.
  defp unseen_entry(l, ctx) do
    cond do
      MapSet.member?(ctx.live, l.other_task_id) -> %{link: l, item: nil, list: nil, state: :unavailable, from: false}
      l.other_list_id in [nil, l.list_id] -> nil
      Map.has_key?(ctx.lists, l.other_list_id) -> %{link: l, item: nil, list: nil, state: :gone, from: false}
      true -> %{link: l, item: nil, list: nil, state: :unavailable, from: false}
    end
  end

  @doc """
  What the open item can be linked to ("Link an item"), as `%{private, everywhere,
  items}` where items are `{item, list}`: this list's items first (list nil), then
  open items in the person's other lists, each with its list. A list that's
  private to you (your Inbox, or no one else in it and not in a shared folder)
  searches everywhere; a shared one searches only itself until `others` asks for
  the other lists too (the "Other lists" button, which says what people in this
  list will see). Leaves out the item itself and what it's linked to already.
  """
  def link_candidates(%User{} = user, %{task: task, linked: linked}, others \\ false) do
    lists = readable_lists(user)
    list = Enum.find(lists, &(&1.id == task.list_id))
    private = list != nil and (list.is_inbox or (is_nil(list.shared_folder_id) and not MapSet.member?(shared_lists(user, [list.id]), list.id)))
    everywhere = private or others
    skip = MapSet.new([task.id | for(%{item: %{id: id}} <- linked, do: id)])
    live = fn ids, done -> from(t in Wx.Task, where: t.list_id in ^ids and is_nil(t.deleted_at) and (^done or not t.completed), order_by: [t.completed, t.position, t.id], limit: 1000) |> Repo.all() end
    here = if list, do: for(t <- live.([list.id], true), not MapSet.member?(skip, t.id), do: {t, nil}), else: []

    elsewhere =
      if everywhere do
        other = lists |> Enum.reject(&(&1.id == task.list_id)) |> Enum.sort_by(&{not &1.is_inbox, String.downcase(&1.title || ""), &1.id})
        by_id = Map.new(other, &{&1.id, &1})
        order = other |> Enum.with_index() |> Map.new(fn {l, i} -> {l.id, i} end)

        live.(Map.keys(by_id), false)
        |> Enum.reject(&MapSet.member?(skip, &1.id))
        |> Enum.sort_by(&order[&1.list_id])
        |> Enum.map(&{&1, by_id[&1.list_id]})
      else
        []
      end

    %{private: private, everywhere: everywhere, items: Enum.take(here ++ elsewhere, 1000)}
  end

  @doc """
  Invite People's suggestions for a list (`{:list, id}`) or shared folder
  (`{:folder, id}`): up to `limit` people I share other lists or folders with,
  the most recently shared first (membership ids are UUIDv7), each with where
  ("in Groceries"). WxCore's `Store.inviteSuggestions` is the same rule.
  """
  def invite_suggestions(%User{} = user, target, limit \\ 5) do
    already =
      case target do
        {:list, id} -> Repo.all(from m in Wx.ListMembership, where: m.list_id == ^id and is_nil(m.deleted_at), select: m.user_id)
        {:folder, id} -> Repo.all(from m in Wx.FolderMembership, where: m.shared_folder_id == ^id and is_nil(m.deleted_at), select: m.user_id)
      end
      |> MapSet.new()

    list_ids = user |> readable_lists() |> Enum.reject(& &1.is_inbox) |> Enum.map(& &1.id)
    folder_ids = for m <- Reads.folder_memberships_for_user(user), m.status == "accepted", do: m.shared_folder_id

    rows =
      Repo.all(from m in Wx.ListMembership, join: l in Wx.List, on: l.id == m.list_id,
        where: m.list_id in ^list_ids and m.status == "accepted" and is_nil(m.deleted_at), select: {m.user_id, m.id, l.title}) ++
        Repo.all(from m in Wx.FolderMembership, join: f in Wx.SharedFolder, on: f.id == m.shared_folder_id,
          where: m.shared_folder_id in ^folder_ids and m.status == "accepted" and is_nil(m.deleted_at), select: {m.user_id, m.id, f.title})

    newest =
      rows
      |> Enum.reject(fn {u, _, _} -> u == user.id or MapSet.member?(already, u) end)
      |> Enum.group_by(&elem(&1, 0))
      |> Map.new(fn {u, rs} -> {u, Enum.max_by(rs, &elem(&1, 1))} end)

    users = users_by_id(user)

    newest
    |> Enum.map(fn {u, {_, id, title}} -> {users[u], id, title} end)
    |> Enum.reject(fn {u, _, _} -> is_nil(u) or u.kind == "agent" or u.email in [nil, ""] end)
    |> Enum.sort_by(fn {u, id, _} -> {id, String.downcase(u.name)} end, :desc)
    |> Enum.take(limit)
    |> Enum.map(fn {u, _, title} -> %{user: u, context: "in #{title}"} end)
  end

  @doc "Me and everyone I share a list or folder with, by id (for names)."
  def users_by_id(%User{} = user) do
    list_ids = user |> readable_lists() |> Enum.map(& &1.id)
    co = from m in Wx.ListMembership, where: m.list_id in ^list_ids and is_nil(m.deleted_at), select: m.user_id
    folder_ids = for m <- Reads.folder_memberships_for_user(user), do: m.shared_folder_id
    fco = from m in Wx.FolderMembership, where: m.shared_folder_id in ^folder_ids and is_nil(m.deleted_at), select: m.user_id
    ids = Enum.uniq([user.id | Repo.all(co) ++ Repo.all(fco)])
    User |> where([u], u.id in ^ids) |> Repo.all() |> Map.new(&{&1.id, &1})
  end

  def setting(%User{} = user, key, default) do
    if Process.get(@memo) do
      all = memo({:settings, user.id}, fn -> Map.new(Repo.all(from s in Wx.Setting, where: s.user_id == ^user.id and is_nil(s.deleted_at), select: {s.key, s.value})) end)
      all[key] || default
    else
      Repo.one(from s in Wx.Setting, where: s.user_id == ^user.id and s.key == ^key and is_nil(s.deleted_at), select: s.value) || default
    end
  end

  @doc "The titles of these to-dos by id, for links to them: only of lists you're on."
  def link_titles(%User{} = _user, []), do: %{}

  def link_titles(%User{} = user, ids) do
    lists = user |> readable_lists() |> Enum.map(& &1.id)
    Repo.all(from t in Wx.Task, where: t.id in ^ids and t.list_id in ^lists and is_nil(t.deleted_at), select: {t.id, t.title}) |> Map.new()
  end

  @doc "Writes one of my settings, like the apps."
  def set_setting(%User{} = user, key, value) do
    case Repo.get_by(Wx.Setting, user_id: user.id, key: key) do
      nil -> api(user, "POST", "settings", %{"id" => new_id(), "key" => key, "value" => value})
      s -> update(user, Wx.Setting, "settings", s.id, %{"value" => value})
    end
  end

  @doc """
  The person's time zone: their synced `time_zone` setting (an IANA name the
  apps and the web write from the device's zone) when the time zone database
  knows it, else "UTC" (not set yet, or a zone this server doesn't know).
  """
  def time_zone(%User{} = user) do
    zone = setting(user, "time_zone", "")
    if zone not in ["", "UTC", "Etc/UTC"] and match?({:ok, _}, DateTime.shift_zone(DateTime.utc_now(), zone)), do: zone, else: "UTC"
  end

  @doc """
  The person's day at `now` and the zone it's reckoned in (`time_zone/1`):
  `{~D[2026-12-05], "America/New_York"}`. What "today" and "overdue" mean
  for them, wherever the server runs.
  """
  def today(%User{} = user, now \\ DateTime.utc_now()) do
    zone = time_zone(user)
    {now |> local(zone) |> DateTime.to_date(), zone}
  end

  @doc """
  The languages dates are read in besides English (`Wx.DateWords`): the synced `languages`
  setting ("de,fr"), which the apps and the web add the device's to.
  """
  def languages(%User{} = user), do: user |> setting("languages", "") |> String.split(",", trim: true)

  @doc """
  Adds a browser's languages (`["de-DE", "en"]`) to the `languages` setting, as the apps do
  (WxCore's `adoptLanguages`): only a change is written, and others' languages stay.
  """
  def adopt_languages(%User{} = user, languages) when is_list(languages) do
    stored = languages(user)
    all = (stored ++ (languages |> Enum.filter(&is_binary/1) |> Wx.DateWords.known())) |> Enum.uniq() |> Enum.sort()
    if length(all) > length(stored), do: set_setting(user, "languages", Enum.join(all, ","))
    :ok
  end

  def adopt_languages(_user, _languages), do: :ok

  @doc "Seconds `zone` is ahead of UTC at `now` (for `Wx.QuickAdd.parse/3`)."
  def utc_offset(zone, now \\ DateTime.utc_now()) do
    local = local(now, zone)
    local.utc_offset + local.std_offset
  end

  defp local(now, "UTC"), do: now

  defp local(now, zone) do
    case DateTime.shift_zone(now, zone) do
      {:ok, local} -> local
      _ -> now
    end
  end

  @doc """
  What each to-do row shows besides the to-do: subtask progress (the "1/4";
  note checklists don't count), link and comment counts, and whether I have a reminder on it. One query each for all rows, so a row's meta is
  part of the page's state (it changes when a comment or note does).
  """
  def row_meta(tasks, user, %Date{} = today) do
    ids = Enum.map(tasks, & &1.id)
    unread = unread_comments(user, ids)

    subtasks =
      Repo.all(from s in Wx.Subtask, where: s.task_id in ^ids and is_nil(s.deleted_at), group_by: s.task_id,
        select: {s.task_id, {count(fragment("CASE WHEN ? THEN 1 END", s.completed)), count(s.id)}})
      |> Map.new()

    comments =
      Repo.all(from c in Wx.Comment, where: c.task_id in ^ids and is_nil(c.deleted_at), group_by: c.task_id, select: {c.task_id, count(c.id)})
      |> Map.new()

    links =
      Repo.all(from l in Wx.Link, where: l.task_id in ^ids and is_nil(l.deleted_at), group_by: l.task_id, select: {l.task_id, count(l.id)})
      |> Map.new()

    texts = page_texts(tasks)
    details = item_details(tasks, texts)
    previews = Map.new(for t <- tasks, t.kind == "page", do: {t.id, Wx.PagePreview.lines(texts[t.id], t.title)})
    agents = Wx.AgentWork.states(tasks, today)
    reminders = reminder_task_ids(user, ids)

    Map.new(ids, fn id ->
      {id, %{subtasks: Map.get(subtasks, id, {0, 0}), comments: Map.get(comments, id, 0), unread: Map.get(unread, id, 0), links: Map.get(links, id, 0), detail: details[id], preview: previews[id],
        agent: agents[id] && agents[id].status, agent_live_until: agents[id] && agents[id].live_until,
        reminder: MapSet.member?(reminders, id)}}
    end)
  end

  # The to-dos I have a reminder on (reminders are each person's own): the row's bell.
  defp reminder_task_ids(nil, _ids), do: MapSet.new()
  defp reminder_task_ids(_user, []), do: MapSet.new()

  defp reminder_task_ids(%User{} = user, ids) do
    from(r in Wx.Reminder, where: r.task_id in ^ids and r.user_id == ^user.id and is_nil(r.deleted_at), select: r.task_id)
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  Comments I haven't read, per to-do (WxCore `unreadCount`): someone else's,
  newer than my read marker for the to-do (opening it moves the marker) and than
  the last time I saw the activity, which shows comments too (`activity_read_at`).
  """
  def unread_comments(nil, _ids), do: %{}
  def unread_comments(_user, []), do: %{}

  def unread_comments(%User{} = user, ids) do
    from(c in Wx.Comment,
      left_join: m in Wx.ReadMarker, on: m.task_id == c.task_id and m.user_id == ^user.id and is_nil(m.deleted_at),
      where: c.task_id in ^ids and is_nil(c.deleted_at) and c.author_id != ^user.id,
      where: is_nil(m.id) or c.id > m.read_through_id,
      where: c.id >= ^Wx.UUIDv7.after_time(activity_read_at(user)),
      group_by: c.task_id,
      select: {c.task_id, count(c.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  The second text after an item's title (WxCore TaskRowContent.detail): a link's
  host, a file's type and size ("PDF · 2.4 MB"), a page item's page text after its title.
  """
  def item_details(tasks, texts \\ nil) do
    files = for t <- tasks, t.kind == "file", do: t.id
    texts = texts || page_texts(tasks)

    sizes =
      Repo.all(from f in Wx.Attachment, where: f.task_id in ^files and is_nil(f.deleted_at), order_by: f.created_at, select: {f.task_id, {f.name, f.byte_size}})
      |> Enum.reverse() |> Map.new()

    Map.new(tasks, fn t ->
      {t.id,
       case t.kind do
         "link" -> t.url && host(t.url)
         "file" -> with {name, size} <- sizes[t.id], do: "#{file_ext(name)} · #{byte_size_text(size)}"
         "page" -> page_detail(texts[t.id], t.title)
         _ -> nil
       end}
    end)
  end

  # Each page item's page text (its plain_text), read once for the row's second text and its mark.
  defp page_texts(tasks) do
    pages = for t <- tasks, t.kind == "page", do: t.id
    Repo.all(from p in Wx.Page, where: p.task_id in ^pages and is_nil(p.deleted_at), select: {p.task_id, p.plain_text})
    |> Map.new()
  end

  defp host(url) do
    case URI.parse(url).host do
      "www." <> rest -> rest
      h -> h
    end
  end

  defp file_ext(name) do
    case name |> Path.extname() |> String.trim_leading(".") |> String.upcase() do
      "" -> "FILE"
      ext -> ext
    end
  end

  # Like Apple's ByteCountFormatter (.file): decimal units, one decimal under 10 MB.
  defp byte_size_text(n) when n < 1000, do: "#{n} bytes"
  defp byte_size_text(n) when n < 1_000_000, do: "#{round(n / 1000)} KB"
  defp byte_size_text(n) when n < 1_000_000_000, do: "#{:erlang.float_to_binary(n / 1_000_000, decimals: 1) |> String.replace_suffix(".0", "")} MB"
  defp byte_size_text(n), do: "#{:erlang.float_to_binary(n / 1_000_000_000, decimals: 1) |> String.replace_suffix(".0", "")} GB"

  defp page_detail(nil, _title), do: nil

  defp page_detail(text, title) do
    lines = text |> String.split(~r/\R/) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    lines = if List.first(lines) == String.trim(title), do: tl(lines), else: lines
    if lines == [], do: nil, else: Enum.join(lines, " · ")
  end

  @doc "To-dos grouped by list, lists in a stable order: `[{list, tasks}]`."
  def grouped_by_list(%User{} = user, tasks) do
    lists = user |> readable_lists() |> Enum.sort_by(&{not &1.is_inbox, Wx.ListSort.title_key(&1.title)})
    by_list = Enum.group_by(tasks, & &1.list_id)
    for l <- lists, ts = by_list[l.id], ts != nil, do: {l, ts}
  end

  @doc """
  What others did on lists you can see, newest first: added, completed,
  commented, mentioned you, answered you, assigned you, joined, invited you. Built from the
  rows (no event log), like the apps. `Wx.ActivityFeed.build/3` groups them.
  """
  def activity(%User{} = user, limit \\ 50) do
    lists = readable_lists(user)
    list_ids = Enum.map(lists, & &1.id)
    list_titles = Map.new(lists, &{&1.id, if(&1.is_inbox, do: "Inbox", else: &1.title)})
    on_task = fn t, extra -> Map.merge(%{task: t, task_id: t && t.id, list_id: t && t.list_id, task_title: t && t.title}, extra) end

    created =
      from(t in Wx.Task, where: t.list_id in ^list_ids and is_nil(t.deleted_at) and t.created_by_id != ^user.id, order_by: [desc: t.id], limit: ^limit)
      |> Repo.all()
      |> Enum.map(&on_task.(&1, %{kind: :created, actor_id: &1.created_by_id, via: &1.created_via, at: uuid_time(&1.id), text: &1.title}))

    completed =
      from(t in Wx.Task, where: t.list_id in ^list_ids and t.completed and t.completed_by_id != ^user.id and is_nil(t.deleted_at), order_by: [desc: t.completed_at], limit: ^limit)
      |> Repo.all()
      |> Enum.map(&on_task.(&1, %{kind: :completed, actor_id: &1.completed_by_id, via: &1.completed_via, at: &1.completed_at, text: &1.title}))

    # Assigned to me by someone else (the latest assignment).
    assigned =
      from(t in Wx.Task,
        where: t.list_id in ^list_ids and t.assignee_id == ^user.id and not is_nil(t.assigned_by_id) and t.assigned_by_id != ^user.id and not is_nil(t.assigned_at) and is_nil(t.deleted_at),
        order_by: [desc: t.assigned_at],
        limit: ^limit
      )
      |> Repo.all()
      |> Enum.map(&on_task.(&1, %{kind: :assigned, actor_id: &1.assigned_by_id, via: &1.assigned_via, at: &1.assigned_at, text: &1.title}))

    commented =
      from(c in Wx.Comment, where: c.list_id in ^list_ids and c.author_id != ^user.id and is_nil(c.deleted_at), order_by: [desc: c.id], limit: ^limit)
      |> Repo.all()

    names = for(c <- commented, String.contains?(c.text, "@"), uniq: true, do: c.list_id) |> Map.new(&{&1, Wx.Mention.names(&1)})

    commented =
      Enum.map(commented, fn c ->
        # "@John" in a comment tells John: it shows as "mentioned you", not "commented".
        kind = if Wx.Mention.asks?(c.text, user.name, names[c.list_id] || []), do: :mentioned, else: :commented
        on_task.(Repo.get(Wx.Task, c.task_id), %{kind: kind, actor_id: c.author_id, via: c.created_via, at: uuid_time(c.id), text: c.text})
      end)

    # Someone else joined one of my lists (an accepted membership, not the owner's own).
    # Its time is the membership's id: when they were invited, or joined by the link.
    joined =
      from(m in Wx.ListMembership,
        where: m.list_id in ^list_ids and m.status == "accepted" and m.user_id != ^user.id and m.role != "owner" and is_nil(m.deleted_at),
        order_by: [desc: m.id],
        limit: ^limit
      )
      |> Repo.all()
      |> Enum.map(&%{kind: :joined, actor_id: &1.user_id, at: uuid_time(&1.id), task: nil, task_id: nil, list_id: &1.list_id, task_title: nil, text: ""})

    invited =
      for {invite, m, title} <- sidebar(user).invitations,
          do: %{kind: :invited, invite: invite, membership_id: m.id, actor_id: m.invited_by_id, at: uuid_time(m.id), task: nil, task_id: nil, list_id: Map.get(m, :list_id), task_title: nil, list_title: title, text: title}

    items =
      (created ++ completed ++ assigned ++ commented ++ chat_activity(user, list_ids, limit) ++ joined ++ invited)
      |> Enum.reject(&is_nil(&1.at))
      |> Enum.map(&Map.put_new(&1, :list_title, list_titles[&1.list_id]))
      |> Enum.sort_by(& &1.at, {:desc, DateTime})
      |> Enum.take(limit)

    seen = seen(user)
    task_ids = items |> Enum.map(& &1.task_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    comments =
      from(c in Wx.Comment, where: c.task_id in ^task_ids and is_nil(c.deleted_at), group_by: c.task_id, select: {c.task_id, count(c.id)})
      |> Repo.all()
      |> Map.new()

    Enum.map(items, fn item ->
      item
      |> Map.put(:unread, unread?(item, seen))
      |> Map.put(:task_done, match?(%Wx.Task{completed: true}, item[:task]))
      |> Map.put(:task_comments, Map.get(comments, item.task_id, 0))
    end)
  end

  # The messages in lists' chats that mention me, and the agents' answers to me.
  defp chat_activity(user, list_ids, limit) do
    said = Wx.ChatWork.for_person(user, list_ids, limit)
    titles = link_titles(user, Wx.LinkedText.ids(for {_, m} <- said, do: m.text))

    for {kind, m} <- said do
      words = m.text |> Wx.LinkedText.spans(titles) |> Enum.map_join(& &1.text)
      %{kind: kind, message_id: m.id, actor_id: m.author_id, via: m.created_via, at: uuid_time(m.id), task: nil, task_id: nil, list_id: m.list_id, task_title: nil, text: words}
    end
  end

  @doc "The activity popover's invitations and days of events (`Wx.ActivityFeed`), in the person's zone."
  def activity_feed(%User{} = user, now \\ DateTime.utc_now()) do
    {_today, zone} = today(user, now)
    user |> activity() |> Wx.ActivityFeed.build(now, zone)
  end

  @doc "A to-do's or list's history (`Wx.History` entries) as the activity's days of events, in the person's zone."
  def history_feed(%User{} = user, entries, now \\ DateTime.utc_now()) do
    {_today, zone} = today(user, now)
    entries |> Wx.ActivityFeed.from_history() |> Wx.ActivityFeed.build(now, zone)
  end

  def unread_activity(%User{} = user), do: user |> activity(200) |> Enum.count(& &1.unread)

  # Unread unless seen, by the same rule as the apps (Store.activity in WxCore):
  # older than opening the activity list (`activity_read_at`), from before you
  # joined the list, about a to-do you've opened since (your read marker), or a
  # message you've read in the list's chat.
  defp seen(user) do
    joined = Map.new(Reads.memberships_for_user(user), &{&1.list_id, uuid_time(&1.id)})

    joined =
      for fm <- Reads.folder_memberships_for_user(user),
          l <- Repo.all(from(l in Wx.List, where: l.shared_folder_id == ^fm.shared_folder_id)),
          reduce: joined,
          do: (acc -> Map.put_new(acc, l.id, uuid_time(fm.id)))

    opened = Map.new(Wx.UserItems.list(user, :read_marker), &{&1.task_id, uuid_time(&1.read_through_id)})
    chats = Repo.all(from p in Wx.ListPreference, where: p.user_id == ^user.id and not is_nil(p.chat_read_through_id), select: {p.list_id, p.chat_read_through_id}) |> Map.new()
    %{read_at: activity_read_at(user), joined: joined, opened: opened, chats: chats}
  end

  defp activity_read_at(user) do
    case DateTime.from_iso8601(setting(user, "activity_read_at", "")) do
      {:ok, at, _} -> at
      _ -> ~U[2000-01-01 00:00:00Z]
    end
  end

  defp unread?(item, seen) do
    not before?(item.at, seen.read_at) and
      not (item.kind != :invited and item.list_id != nil and before?(item.at, seen.joined[item.list_id])) and
      not (item.task_id != nil and before?(item.at, seen.opened[item.task_id])) and
      not (item[:message_id] != nil and item.message_id <= Map.get(seen.chats, item.list_id, ""))
  end

  # a is at or before b (false when b is unknown).
  defp before?(_a, nil), do: false
  defp before?(a, b), do: DateTime.compare(a, b) != :gt

  @doc """
  Opening a to-do: everything about it so far is seen (its comments and the
  activity about it). The read marker reads through now; written only when
  someone else did something after the marker. Written as the apps write it (the
  router), so your other devices hear about it at once.
  """
  def mark_seen(%User{} = user, task_id) do
    with true <- Wx.UUIDv7.valid?(task_id),
         %Wx.Task{} = task <- Repo.get(Wx.Task, task_id),
         latest when latest != nil <- latest_activity(user, task) do
      marker = Enum.find(Wx.UserItems.list(user, :read_marker), &(&1.task_id == task_id))

      cond do
        marker == nil ->
          api(user, "POST", "read_markers", %{"id" => Wx.UUIDv7.generate(), "task_id" => task_id, "read_through_id" => Wx.UUIDv7.generate()})

        before?(latest, uuid_time(marker.read_through_id)) ->
          :ok

        true ->
          api(user, "PUT", "read_markers/#{marker.id}", %{"revision" => marker.revision, "read_through_id" => Wx.UUIDv7.generate()})
      end
    else
      _ -> :ok
    end
  end

  defp latest_activity(user, task) do
    comments = from(c in Wx.Comment, where: c.task_id == ^task.id and c.author_id != ^user.id and is_nil(c.deleted_at), select: c.id) |> Repo.all()

    [
      task.created_by_id not in [nil, user.id] && uuid_time(task.id),
      task.completed and task.completed_by_id not in [nil, user.id] && task.completed_at
      | Enum.map(comments, &uuid_time/1)
    ]
    |> Enum.filter(&match?(%DateTime{}, &1))
    |> Enum.max(DateTime, fn -> nil end)
  end

  defp uuid_time(id) do
    {:ok, ms} = id |> String.replace("-", "") |> String.slice(0, 12) |> Base.decode16(case: :lower) |> then(fn {:ok, b} -> {:ok, :binary.decode_unsigned(b)} end)
    DateTime.from_unix!(ms, :millisecond)
  rescue
    _ -> nil
  end

  @doc """
  Sorts the user's sidebar A–Z once, like WxCore's `sortSidebarAlphabetically`:
  lists and folders at the top level, and the lists in each private folder. A
  shared folder's lists keep their shared order (it's everyone's). Writes only
  positions that change, through the API, so every device follows.
  """
  def sort_sidebar(%User{} = user) do
    user
    |> sidebar_entries()
    |> Enum.reject(&match?({:shared, _}, &1.group))
    |> Enum.group_by(& &1.group)
    |> Enum.each(fn {_, group} -> place_a_to_z(user, group) end)
  end

  defp place_a_to_z(user, entries) do
    entries
    |> Enum.sort_by(fn %{title: title, ref: {_, id}} -> {sort_key(title), id} end)
    |> Enum.reduce(nil, fn %{key: current, write: {schema, path, id, field}}, previous ->
      key = Wx.FractionalIndex.key_between!(previous, nil)
      if key != current, do: update(user, schema, path, id, %{field => key})
      key
    end)
  end

  # Like Finder: case doesn't matter, and "list 9" comes before "list 10".
  defp sort_key(title) do
    title
    |> String.downcase()
    |> then(&Regex.split(~r/(\d+)/, &1, include_captures: true, trim: true))
    |> Enum.map(fn part -> if part =~ ~r/^\d+$/, do: {0, String.to_integer(part), ""}, else: {1, 0, part} end)
  end

  @doc """
  Moves a list or folder in the user's sidebar, like WxCore's `moveInSidebar`:
  just `before` or `after` the row it was dropped on, among that row's group.
  The groups: the top level (lists and folders, in each user's own order), a
  private folder's lists, and a shared folder's lists (their shared order, so
  it moves for everyone in the folder). A list from a private folder dropped
  among the top level leaves the folder. Refs are `{kind, id}` with kind
  "list", "private_folder" or "shared_folder". Writes one row, through the API.
  """
  def move_in_sidebar(%User{} = user, dragged, target, edge) when edge in ["before", "after"] do
    entries = sidebar_entries(user)
    find = fn ref -> Enum.find(entries, &(&1.ref == ref)) end

    with %{} = moving <- find.(dragged) || {:error, "That's gone."},
         %{} = at <- find.(target) || {:error, "That's gone."},
         true <- moving.ref != at.ref || {:error, "That's where it is."},
         {:ok, leaves} <- movable(moving, at) do
      others = entries |> Enum.filter(&(&1.group == at.group and &1.ref != moving.ref)) |> Enum.sort_by(&{&1.key, elem(&1.ref, 1)})
      i = Enum.find_index(others, &(&1.ref == at.ref))
      key_at = fn j -> if j >= 0 and j < length(others), do: Enum.at(others, j).key end

      key =
        case edge do
          "before" -> between(key_at.(i - 1), at.key)
          "after" -> between(at.key, key_at.(i + 1))
        end

      {schema, path, id, field} = moving.write
      update(user, schema, path, id, if(leaves, do: %{field => key, "private_folder_id" => nil}, else: %{field => key}))
    end
  end

  # Within its own group; or a list from a private folder out to the top level.
  defp movable(%{group: g}, %{group: g}), do: {:ok, false}
  defp movable(%{ref: {"list", _}, group: {:private, _}}, %{group: :top}), do: {:ok, true}
  defp movable(_, _), do: {:error, "It can't go there."}

  # Every sidebar row that moves: its ref, its group, its key, its title, and the row a move writes.
  defp sidebar_entries(user) do
    memberships = Reads.memberships_for_user(user) |> Enum.filter(&(&1.status == "accepted"))
    lists = Map.new(readable_lists(user), &{&1.id, &1})
    private = Reads.private_folders(user)
    private_ids = MapSet.new(private, & &1.id)

    mine =
      for m <- memberships, l = lists[m.list_id], l != nil, is_nil(l.shared_folder_id), not l.is_inbox do
        group = if m.private_folder_id && MapSet.member?(private_ids, m.private_folder_id), do: {:private, m.private_folder_id}, else: :top
        %{ref: {"list", l.id}, group: group, key: m.sidebar_position, title: l.title, write: {Wx.ListMembership, "list_memberships", m.id, "sidebar_position"}}
      end

    folders =
      for f <- private,
          do: %{ref: {"private_folder", f.id}, group: :top, key: f.sidebar_position, title: f.title, write: {Wx.PrivateFolder, "private_folders", f.id, "sidebar_position"}}

    shared =
      for fm <- Reads.folder_memberships_for_user(user), fm.status == "accepted", f = Repo.get(Wx.SharedFolder, fm.shared_folder_id), f && is_nil(f.deleted_at) do
        [%{ref: {"shared_folder", f.id}, group: :top, key: fm.sidebar_position, title: f.title, write: {Wx.FolderMembership, "folder_memberships", fm.id, "sidebar_position"}}] ++
          for l <- Map.values(lists), l.shared_folder_id == f.id,
              do: %{ref: {"list", l.id}, group: {:shared, f.id}, key: l.position, title: l.title, write: {Wx.List, "lists", l.id, "position"}}
      end

    mine ++ folders ++ List.flatten(shared)
  end

  @doc "A list's to-dos in its shared order ({id, position}), without `moving_id`."
  def shared_order(list_id, moving_id), do: list_id |> shared_order() |> Enum.reject(fn {id, _} -> id == moving_id end)

  defp shared_order(list_id),
    do: Repo.all(from t in Wx.Task, where: t.list_id == ^list_id and is_nil(t.deleted_at), order_by: [t.position, t.id], select: {t.id, t.position})

  @doc "The position that puts a to-do before `before_id` (at the end if nil or gone) among `ordered` ({id, position}, without it)."
  def position_among(ordered, before_id) do
    case Enum.find_index(ordered, fn {id, _} -> id == before_id end) do
      nil -> Wx.FractionalIndex.key_between!(ordered |> List.last() |> then(&(&1 && elem(&1, 1))), nil)
      0 -> Wx.FractionalIndex.key_between!(nil, ordered |> hd() |> elem(1))
      i -> between(elem(Enum.at(ordered, i - 1), 1), elem(Enum.at(ordered, i), 1))
    end
  end

  @doc """
  Moves a to-do before `before_id` (at the end if nil or gone) among `ordered` ({id, position},
  without it), for everyone: as `placing/2` has it, the others it spaces apart first.
  """
  def reorder(%User{} = user, id, ordered, before_id) do
    {key, respaced} = placing(ordered, before_id)

    Enum.reduce_while(respaced ++ [{id, key}], {:ok, nil}, fn {tid, position}, _ ->
      case update(user, Wx.Task, "tasks", tid, %{"position" => position}) do
        {:ok, _} = ok -> {:cont, ok}
        error -> {:halt, error}
      end
    end)
  end

  @doc """
  To-dos dragged into a view from another one that's open beside it, in one write: the first
  before `before_id` (at the end if nil or gone), each next one after it. A list takes them in;
  Today, Tomorrow, Starred and Assigned to me change them so they belong there, and leave them where
  they are in their own list. In a list I order by hand the place is in my order, and they go at the end of the shared one; in a list sorted
  another way there's no place to pick. `extra` is what else changes, by id (a group's section).
  """
  def take(%User{} = user, ids, view, before_id, today, extra \\ %{}) do
    ids = Enum.filter(ids, &Wx.UUIDv7.valid?/1)
    sort = with {:list, id} <- view, do: list_sort(user, id)
    inside = MapSet.new(tasks(user, view, today), & &1.id)
    tasks = for id <- Enum.uniq(ids), t = Repo.get(Wx.Task, id), do: t

    keys =
      case view do
        {:list, id} when sort == "shared" -> places(ids, shared_order(id), before_id)
        {:list, id} when sort == "manual" -> tasks |> Enum.reject(&(&1.list_id == id)) |> Enum.map(& &1.id) |> places(shared_order(id), nil)
        _ -> %{}
      end

    changes = Map.new(tasks, fn t -> {t.id, if(t.id in inside, do: %{}, else: belongs(view, user, today)) |> Map.merge(extra[t.id] || %{})} end)
    changes = Enum.reduce(keys, changes, fn {id, key}, all -> Map.update(all, id, %{"position" => key}, &Map.put(&1, "position", key)) end)

    with {:ok, _} = moved <- update_many(user, changes) do
      case view do
        {:list, id} when sort == "manual" ->
          order = user |> tasks_in_list(id) |> Enum.map(& &1.id) |> Enum.reject(&(&1 in ids))
          at = (before_id && Enum.find_index(order, &(&1 == before_id))) || length(order)
          {above, below} = Enum.split(order, at)
          set_preference(user, id, list_preference(user, id), "manual", above ++ Enum.map(tasks, & &1.id) ++ below)

        _ ->
          moved
      end
    end
  end

  # What makes a to-do belong in a view.
  defp belongs({:list, id}, _user, _today), do: %{"list_id" => id}
  defp belongs({:smart, "today"}, _user, today), do: %{"due_date" => Date.to_iso8601(today)}
  defp belongs({:smart, "tomorrow"}, _user, today), do: %{"due_date" => today |> Date.add(1) |> Date.to_iso8601()}
  defp belongs({:smart, "starred"}, _user, _today), do: %{"starred" => true}
  defp belongs({:smart, "assigned"}, user, _today), do: %{"assignee_id" => user.id}

  # The positions of `ids`, one after the other before `before_id` among `ordered`, and of any others spaced apart for them.
  defp places(ids, ordered, before_id) do
    ordered = Enum.reject(ordered, fn {id, _} -> id in ids end)

    {keys, _} =
      Enum.reduce(ids, {%{}, ordered}, fn id, {keys, ordered} ->
        {key, respaced} = placing(ordered, before_id)
        moved = Map.new(respaced)
        ordered = Enum.map(ordered, fn {other, old} -> {other, moved[other] || old} end)
        at = Enum.find_index(ordered, fn {other, _} -> other == before_id end) || length(ordered)
        {keys |> Map.merge(moved) |> Map.put(id, key), List.insert_at(ordered, at, {id, key})}
      end)

    keys
  end

  @doc "Changes several to-dos (`%{id => changes}`) in one write, each from its current revision: all of them or none."
  def update_many(%User{} = user, changes) do
    rows = Repo.all(from t in Wx.Task, where: t.id in ^Map.keys(changes), select: {t.id, t.revision})

    cond do
      changes == %{} -> {:ok, nil}
      length(rows) < map_size(changes) -> {:error, humanize("not_found")}
      true -> api(user, "PUT", "tasks", %{"tasks" => for({id, revision} <- rows, do: Map.merge(changes[id], %{"id" => id, "revision" => revision}))})
    end
  end

  @doc """
  The position before `before_id` among `ordered`, and the others that move to make room.
  Two to-dos can end up with one position (two devices adding at the end at once), and
  nothing fits between equal keys: then they're spaced apart first (each one equal to or
  before the one above it gets a key between that one and the next key above it). The
  same rule as WxCore's SyncEngine.placing.
  """
  def placing(ordered, before_id) do
    i = Enum.find_index(ordered, fn {id, _} -> id == before_id end)
    keys = Enum.map(ordered, &elem(&1, 1))

    case i && i > 0 && Enum.at(keys, i - 1) >= Enum.at(keys, i) do
      true ->
        spaced = space_apart(keys)
        respaced = for {{tid, old}, new} <- Enum.zip(ordered, spaced), old != new, do: {tid, new}
        {Wx.FractionalIndex.key_between!(Enum.at(spaced, i - 1), Enum.at(spaced, i)), respaced}

      _ ->
        {position_among(ordered, before_id), []}
    end
  end

  defp space_apart([first | rest]) do
    rest
    |> Enum.with_index(1)
    |> Enum.reduce([first], fn {key, j}, [previous | _] = acc ->
      if key > previous do
        [key | acc]
      else
        above = rest |> Enum.drop(j) |> Enum.find(&(&1 > previous))
        [Wx.FractionalIndex.key_between!(previous, above) | acc]
      end
    end)
    |> Enum.reverse()
  end

  defp space_apart([]), do: []

  # Equal neighbours can't be split; go just after them.
  defp between(a, nil), do: Wx.FractionalIndex.key_between!(a, nil)
  defp between(a, b) when a >= b, do: Wx.FractionalIndex.key_between!(a, nil)
  defp between(a, b), do: Wx.FractionalIndex.key_between!(a, b)

  # ── Writes (through the API router) ───────────────────────────────────────

  @doc "Calls the API as the user. Returns `{:ok, body}` or `{:error, message}`."
  def api(%User{} = user, method, path, params \\ %{}) do
    case Wx.Api.Router.request(method, path, params, user) do
      {:ok, body} -> {:ok, body}
      {:error, _status, %{message: m}} -> {:error, m}
      {:error, _status, %{error: e}} -> {:error, humanize(e)}
      {:error, status, _} -> {:error, "Something went wrong (#{status})."}
    end
  end

  defp humanize("forbidden"), do: "You can't do that on this list."
  defp humanize("not_found"), do: "That's gone."
  defp humanize("conflict"), do: "Someone changed that just now; try again."
  defp humanize("already_member"), do: "They're already in it."
  defp humanize(other), do: to_string(other)

  def new_id, do: Wx.UUIDv7.generate()

  @doc "Updates a row with its current revision (server-side writers never conflict with themselves)."
  def update(%User{} = user, schema, path, id, changes) do
    case Repo.get(schema, id) do
      nil -> {:error, "That's gone."}
      row -> api(user, "PUT", "#{path}/#{id}", Map.put(changes, "revision", row.revision))
    end
  end

  def delete(%User{} = user, schema, path, id) do
    case Repo.get(schema, id) do
      nil -> {:error, "That's gone."}
      row -> api(user, "DELETE", "#{path}/#{id}", %{"revision" => row.revision})
    end
  end
end
