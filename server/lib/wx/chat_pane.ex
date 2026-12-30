defmodule Wx.ChatPane do
  @moduledoc """
  A list's chat as the web app draws it, read from the database each time (WxCore's `ChatPane` and
  `Store.chatGlance`): its messages, what the agents asked in it are doing, what an empty one offers, and what
  shows beside the list's people while it's closed. The rules are `Wx.ListChat`'s.
  """

  import Ecto.Query
  alias Wx.{ChatWork, LinkedText, ListChat, MemberName, Mention, Message, Messages, Permissions, Repo, User, Web}
  alias Wx.Sync.Reads

  # As many messages as are drawn at first, and more each time older ones are asked for.
  @page 100

  def page, do: @page

  @doc "The people of a list that has a chat to open: the server has them, and you're on the list (not your Inbox). Else nil."
  def people(%User{} = user, list) do
    if Messages.on?() and list != nil and not list.is_inbox do
      people = list.id |> Mention.members() |> Enum.sort_by(& &1.id)
      if Enum.any?(people, &(&1.id == user.id)), do: people
    end
  end

  @doc "Whether you may write in it: as with comments, not when you can only view the list."
  def can_write?(user, list_id), do: Permissions.can?(Reads.membership_in_list(user, list_id), :comment)

  @doc """
  The chat, with its `limit` latest messages (more, if older ones are unread); nil when there's none to show.
  `today` is your day, `clock` says a time (a DateTime) in your time zone.
  """
  def read(%User{} = user, list, users, limit, today, clock) do
    if people = people(user, list), do: read(user, list, people, users, limit, today, clock)
  end

  defp read(user, list, people, users, limit, today, clock) do
    now = DateTime.utc_now()
    unread = unread(user, list.id)
    {messages, more} = Messages.latest(user, list.id, max(limit, unread.count + 20))
    titles = Web.link_titles(user, LinkedText.ids(Enum.map(messages, & &1.text)))
    names = Enum.map(people, &(&1.name || ""))
    others = Enum.reject(people, &(&1.id == user.id))
    can_write = can_write?(user, list.id)
    statuses = statuses(user, list, people, users, List.last(messages), now, clock)
    # Your own agent first: it's the one sure to take what you ask.
    agents = Enum.filter(others, &(&1.kind == "agent"))
    agent = if(messages == [] and can_write, do: Enum.find(agents, &(&1.owner_id == user.id)) || Enum.find(agents, &(&1.pickup_from == "anyone")))

    %{
      list_id: list.id,
      title: list.title,
      others: Enum.map(others, & &1.id),
      # Who and what "@" offers, as in a comment.
      members: Enum.map(others, &%{user_id: &1.id}),
      runs:
        for run <- messages |> Enum.map(&message(&1, names, titles)) |> ListChat.runs(& &1.author_id) do
          %{id: hd(run).id, author_id: hd(run).author_id, mine: hd(run).author_id == user.id, messages: run, status: nil}
        end
        |> with_statuses(statuses),
      count: length(messages),
      last: with(%{} = m <- List.last(messages), do: m.id),
      # Said aloud when it comes in while the chat is open.
      heard: with(%{} = m <- List.last(messages), true <- m.author_id != user.id, do: "#{said_by(users, m.author_id)}: #{LinkedText.line(m.text, titles)}", else: (_ -> nil)),
      more: more,
      first_unread: unread.first,
      can_write: can_write,
      agent: agent && %{id: agent.id, name: agent.name},
      questions: if(agent, do: ListChat.questions(soonest(list.id, today), today, for(p <- others, p.kind != "agent", do: first_name(p.name))), else: []),
      changes_at: statuses |> Enum.map(& &1.changes_at) |> Enum.reject(&is_nil/1) |> Enum.min(fn -> nil end)
    }
  end

  defp said_by(users, id), do: with(%{spoken: spoken} <- MemberName.for_user(users, id), do: spoken, else: (_ -> "Someone"))

  defp message(m, names, titles) do
    spans = m.text |> LinkedText.spans(titles) |> named(names)
    %{id: m.id, author_id: m.author_id, created_at: m.created_at, edited_at: m.edited_at, text: m.text, plain: Enum.map_join(spans, & &1.text), spans: spans}
  end

  # An agent's line is the last bubble of its run when it wrote the last message.
  defp with_statuses(runs, statuses) do
    Enum.reduce(statuses, runs, fn status, runs ->
      case List.last(runs) do
        %{author_id: id, status: nil} = run when id == status.agent_id -> List.replace_at(runs, -1, %{run | status: status})
        _ -> runs ++ [%{id: "status-" <> status.agent_id, author_id: status.agent_id, mine: false, messages: [], status: status}]
      end
    end)
  end

  @doc "Marks the parts of a text's spans that name someone on the list (`mention: true`), to draw them."
  def named(spans, names) do
    text = Enum.map_join(spans, & &1.text)
    {out, _} = Enum.map_reduce(spans, {0, Mention.ranges(text, names)}, &cut/2)
    List.flatten(out)
  end

  defp cut(span, {at, ranges}) do
    stop = at + byte_size(span.text)
    inside = for {from, size} <- ranges, from < stop, from + size > at, do: {max(from, at) - at, min(from + size, stop) - at}

    {parts, left} =
      Enum.flat_map_reduce(inside, 0, fn {from, to}, done ->
        {[%{span | text: binary_part(span.text, done, from - done)}, span |> Map.put(:text, binary_part(span.text, from, to - from)) |> Map.put(:mention, true)], to}
      end)

    rest = %{span | text: binary_part(span.text, left, byte_size(span.text) - left)}
    {Enum.reject(parts ++ [rest], &(&1.text == "")), {stop, ranges}}
  end

  # ── What the agents are doing ──

  defp statuses(user, list, people, users, last, now, clock) do
    asked = asked(list.id)
    work = ChatWork.work(list.id, people, asked, now)
    ms = DateTime.to_unix(now, :millisecond)
    # The last message counts too: that an agent doesn't take one shows until something else is written.
    written = for(m <- asked, do: {m.id, DateTime.to_unix(m.created_at, :millisecond)}) ++ if(last && not Enum.any?(asked, &(&1.id == last.id)), do: [{last.id, 0}], else: [])

    for {agent_id, doing} <- ListChat.statuses(written, work, ms) do
      agent = Enum.find(people, &(&1.id == agent_id))
      owner = with(%{name: name} <- users[agent.owner_id], do: first_name(name), else: (_ -> nil))
      mine = agent.owner_id == user.id
      seen = if(doing == :not_picked_up and mine, do: seen(agent, clock))

      %{
        agent_id: agent_id,
        name: agent.name,
        doing: if(is_tuple(doing), do: elem(doing, 0), else: doing),
        live_until: with({:working, until} <- doing, do: DateTime.from_unix!(until, :millisecond), else: (_ -> nil)),
        live: match?({:working, until} when until > ms, doing),
        text: ListChat.status_text(doing, agent.name, owner),
        detail: if(doing == :not_picked_up, do: ListChat.status_detail(seen, owner)),
        # Connected and still not picked up: what runs it may be from before there were chats, so its setup prompt is offered.
        setup: if(seen && seen.online, do: agent),
        mine: mine,
        changes_at:
          case doing do
            :waiting -> late_at(work, written, agent_id, ms)
            {:working, until} when until > ms -> until
            _ -> nil
          end
      }
    end
  end

  defp late_at(work, written, agent_id, now) do
    since = for {id, at} <- written, {^agent_id, :waiting} <- Map.get(work, id, []), do: at
    Enum.min(since, fn -> now end) + ListChat.late()
  end

  defp seen(agent, clock) do
    seen = Wx.Agents.seen(agent)
    %{online: seen.online, last_seen: seen.last_seen_at && clock.(seen.last_seen_at)}
  end

  # The messages that could be asking an agent something: recent, or picked up and not answered.
  defp asked(list_id) do
    since = DateTime.add(DateTime.utc_now(), -14 * 86_400)

    from(m in Message,
      where: m.list_id == ^list_id and is_nil(m.deleted_at) and like(m.text, "%@%") and (m.created_at > ^since or m.picked_up != ^%{}),
      order_by: [desc: m.id],
      limit: 200
    )
    |> Repo.all()
    |> Enum.reverse()
  end

  defp soonest(list_id, today) do
    Repo.one(from t in Wx.Task, where: t.list_id == ^list_id and not t.completed and is_nil(t.deleted_at) and t.due_date >= ^today, select: min(t.due_date))
  end

  defp first_name(name), do: name |> to_string() |> String.split() |> List.first() || ""

  # ── Beside the list's people ──

  @doc """
  What shows beside the list's people while its chat is closed (`Wx.ListChat.glance/6`), and what's known of
  its newest unread message now (`known`, from the last look). `sent`: what you just sent from the list.
  """
  def glance(%User{} = user, list, known, sent) do
    case people(user, list) do
      nil -> {nil, nil}
      people -> glance(user, list, people, known, sent, DateTime.utc_now())
    end
  end

  defp glance(user, list, people, known, sent, now) do
    ms = DateTime.to_unix(now, :millisecond)
    unread = unread(user, list.id)
    known = ListChat.look(known, unread.last && unread.last.id, ms)
    latest = unread.last && %{user_id: unread.last.author_id, words: words(user, unread.last.text), at: 0}
    asked = if(latest == nil, do: last_asked(user, list, people, now, ms))
    glance = ListChat.glance(latest, unread.count, latest && ListChat.arrived(known, unread.last.id), asked, sent, ms)
    {glance && Map.update!(glance, :live_until, &(&1 && DateTime.from_unix!(&1, :millisecond))), known}
  end

  @doc "A message in one line, without its marks."
  def words(user, text), do: LinkedText.line(text, Web.link_titles(user, LinkedText.ids([text])))

  @doc """
  A message as an email or a push says it to `user`: `%{author_id, list, words}`, with the to-dos they can see by
  their titles. nil once it's deleted, or when they aren't on the list (any more).
  """
  def said(%User{} = user, message_id) do
    with true <- Messages.on?(),
         %Message{deleted_at: nil} = m <- Repo.get(Message, message_id),
         true <- Reads.member_of_list?(user, m.list_id),
         %Wx.List{deleted_at: nil} = list <- Repo.get(Wx.List, m.list_id) do
      titles = Web.link_titles(user, LinkedText.ids([m.text]))
      %{author_id: m.author_id, list: list, words: m.text |> LinkedText.spans(titles) |> Enum.map_join(& &1.text)}
    else
      _ -> nil
    end
  end

  # Your newest question that isn't answered: which agent, and since when.
  defp last_asked(user, list, people, now, ms) do
    mine = for m <- asked(list.id), m.author_id == user.id, do: m
    work = ChatWork.work(list.id, people, mine, now)

    mine
    |> Enum.reverse()
    |> Enum.find_value(fn m ->
      Enum.find_value(Map.get(work, m.id, []), fn {agent_id, state} ->
        written = DateTime.to_unix(m.created_at, :millisecond)

        {doing, since} =
          case state do
            :waiting -> {ListChat.waited(written, ms), written}
            {:working, until} -> {state, until - Wx.AgentWork.window_seconds() * 1000}
            _ -> {nil, nil}
          end

        name = Enum.find(people, &(&1.id == agent_id)).name
        doing && %{agent_id: agent_id, doing: doing, words: ListChat.status_text(doing, name, nil), since: since}
      end)
    end)
  end

  # ── Unread ──

  # `ListChat.unread/4` in the database: how many, the first one's id and the last one.
  defp unread(user, list_id) do
    seen = with(%{chat_read_through_id: "" <> id} <- Web.list_preference(user, list_id), do: id, else: (_ -> nil))
    joined = with(%{id: id} <- Reads.membership_in_list(user, list_id), do: id)
    through = max(seen || "", joined || "")
    query = from m in Message, where: m.list_id == ^list_id and is_nil(m.deleted_at) and m.author_id != ^user.id
    query = if through == "", do: query, else: where(query, [m], m.id > ^through)

    case Repo.one(from m in query, select: %{count: count(m.id), first: fragment("min(?::text)", m.id), last: fragment("max(?::text)", m.id)}) do
      %{count: 0} -> %{count: 0, first: nil, last: nil}
      %{last: last} = unread -> %{unread | last: Repo.get(Message, last)}
    end
  end
end
