defmodule Wx.ChatWork do
  @moduledoc """
  An agent's work in lists' chats: the messages (`Wx.Messages`) that mention it. They're in its
  work queue beside its to-dos (`Wx.AgentWork`).

  A message waits for each agent it mentions until that agent picks it up or answers it. Picking
  it up is written on the message (`picked_up`), so everyone in the chat sees it's being worked
  on, and the first to do it wins. The agent's answer is a message of its own that names the one
  it answers (`answers_id`). An agent's later message that names none counts as an answer to
  everything before it.

  `state/5` is the rule for the clients and the queue alike (WxCore's `ChatWork`,
  fixtures/list_chat.json, `agent_state`).
  """

  import Ecto.Query
  alias Wx.{AgentWork, Mention, Message, Messages, Permissions, Repo, User}
  alias Wx.Sync.{Reads, Result, Tree}
  alias Wx.Sync.Tree.Access

  # As for comments: a stale @ shouldn't wake an agent.
  @mention_days 14

  @doc """
  Where an agent is with a message:

    * `:none`: it isn't asked (or was asked too long ago to be waiting);
    * `:not_taken`: it's asked, but only takes work from its owner, or may not write here;
    * `:waiting`, `:working` (picked up), `:answered`.

  `agent`: `%{id, name, owner_id, pickup_from, may_write}`. `names`: everyone's on the list, so
  "@Claude (Bob)" doesn't ask Claude (Ann). `said`: the agent's own messages in the chat.
  """
  def state(message, agent, names, said, now) do
    cond do
      message.author_id == agent.id or not Mention.asks?(message.text, agent.name, names) -> :none
      Enum.any?(said, &answers?(&1, message)) -> :answered
      Map.has_key?(message.picked_up, agent.id) -> :working
      DateTime.diff(now, message.created_at) > @mention_days * 86_400 -> :none
      not agent.may_write or not takes_from?(agent, message.author_id) -> :not_taken
      true -> :waiting
    end
  end

  defp answers?(%{answers_id: nil, created_at: at}, message), do: DateTime.compare(at, message.created_at) == :gt
  defp answers?(%{answers_id: id}, message), do: id == message.id

  defp takes_from?(agent, author_id), do: agent.pickup_from == "anyone" or author_id == agent.owner_id

  @doc "The messages waiting for the agent, oldest first: `%{message, list, at}`."
  def waiting(%User{kind: "agent"} = agent) do
    if Messages.on?(), do: read_waiting(agent), else: []
  end

  def waiting(_user), do: []

  defp read_waiting(agent) do
    lists = agent |> Wx.Web.readable_lists() |> Map.new(&{&1.id, &1})
    now = DateTime.utc_now()
    since = DateTime.add(now, -@mention_days * 86_400)

    asked =
      Repo.all(
        from m in Message,
          where: m.list_id in ^Map.keys(lists) and is_nil(m.deleted_at) and m.author_id != ^agent.id and m.created_at > ^since and ilike(m.text, ^AgentWork.mentions_like(agent.name)),
          order_by: [m.created_at, m.id]
      )

    list_ids = asked |> Enum.map(& &1.list_id) |> Enum.uniq()
    said = said(agent.id, list_ids)
    people = Map.new(list_ids, &{&1, Mention.names(&1)})
    views = Map.new(list_ids, &{&1, view(agent, &1)})

    for m <- asked, state(m, views[m.list_id], people[m.list_id], Map.get(said, m.list_id, []), now) == :waiting do
      %{message: m, list: lists[m.list_id], at: m.created_at}
    end
  end

  defp view(agent, list_id) do
    may_write = Permissions.can?(Reads.membership_in_list(agent, list_id), :comment)
    agent |> Map.take([:id, :name, :owner_id, :pickup_from]) |> Map.put(:may_write, may_write)
  end

  defp said(agent_id, list_ids) do
    from(m in Message, where: m.author_id == ^agent_id and m.list_id in ^list_ids and is_nil(m.deleted_at), select: map(m, [:list_id, :answers_id, :created_at]))
    |> Repo.all()
    |> Enum.group_by(& &1.list_id)
  end

  @doc """
  What each agent on a list is doing with each of these messages of its chat, for drawing it: per message id,
  `{agent id, state}`, where `:working` is `{:working, until}`: when its eyes stop moving, in milliseconds.
  `people`: everyone on the list.
  """
  def work(list_id, people, messages, now) do
    agents = Enum.filter(people, &(&1.kind == "agent"))
    asking = Enum.filter(messages, &String.contains?(&1.text, "@"))

    if agents == [] or asking == [] do
      %{}
    else
      names = Enum.map(people, &(&1.name || ""))
      views = for a <- agents, do: {view(a, list_id), a.id |> said([list_id]) |> Map.get(list_id, [])}

      for m <- asking, into: %{} do
        {m.id, for({agent, said} <- views, state = state(m, agent, names, said, now), state != :none, do: {agent.id, until(state, m, agent.id)})}
      end
    end
  end

  defp until(:working, message, agent_id) do
    at =
      case DateTime.from_iso8601(message.picked_up[agent_id] || "") do
        {:ok, at, _} -> DateTime.to_unix(at, :millisecond)
        _ -> 0
      end

    {:working, at + AgentWork.window_seconds() * 1000}
  end

  defp until(state, _message, _agent_id), do: state

  @doc """
  The people an agent's new message answers: whoever wrote the message it names (`answers_id`), or, when it
  names none, whoever wrote what it was asked and hadn't answered yet.
  """
  def askers(%Message{answers_id: "" <> id, list_id: list_id}, %User{kind: "agent"}) do
    Repo.all(from u in User, join: m in Message, on: m.author_id == u.id, where: m.id == ^id and m.list_id == ^list_id and is_nil(m.deleted_at) and u.kind == "person", select: u.id)
  end

  def askers(%Message{} = answer, %User{kind: "agent", id: id}) do
    # (As it's set now: a connection's own copy may be older.)
    agent = Repo.get!(User, id)
    since = asked_since(answer)
    before = from m in Message, where: m.list_id == ^answer.list_id and is_nil(m.deleted_at) and m.id < ^answer.id
    said = Repo.all(from m in before, where: m.author_id == ^id, select: map(m, [:answers_id, :created_at]))

    asked =
      Repo.all(
        from m in before,
          join: u in User,
          on: u.id == m.author_id and u.kind == "person",
          where: m.created_at > ^since and ilike(m.text, ^AgentWork.mentions_like(agent.name)),
          order_by: m.id
      )

    for(m <- still_open(answer, asked, view(agent, answer.list_id), Mention.names(answer.list_id), said), do: m.author_id) |> Enum.uniq()
  end

  def askers(_message, _author), do: []

  defp asked_since(answer), do: DateTime.add(answer.created_at, -@mention_days * 86_400)

  # What was asked before an answer that names no message, and wasn't answered yet.
  defp still_open(answer, asked, view, names, said) do
    since = asked_since(answer)

    for m <- asked, m.id < answer.id, DateTime.compare(m.created_at, since) == :gt, state(m, view, names, said, answer.created_at) in [:waiting, :working], do: m
  end

  @doc """
  The messages in these lists' chats that are for `user`, newest first: `{:mentioned | :answered, message}`.
  The same ones `Wx.Notify` tells them of (WxCore's `ChatActivity.swift`; fixtures/list_chat.json, `activity`).
  """
  def for_person(%User{} = user, list_ids, limit) do
    if Messages.on?() and list_ids != [], do: read_for_person(user, list_ids, limit), else: []
  end

  defp read_for_person(user, list_ids, limit) do
    mine = from m in Message, where: m.author_id == ^user.id and m.list_id in ^list_ids and is_nil(m.deleted_at)

    # A first pass: texts that may mention me, and agents' messages that answer me or name no message.
    maybe =
      Repo.all(
        from m in Message,
          join: u in User,
          on: u.id == m.author_id,
          left_join: a in subquery(mine),
          on: a.id == m.answers_id,
          where: m.list_id in ^list_ids and is_nil(m.deleted_at) and m.author_id != ^user.id,
          where: ilike(m.text, ^AgentWork.mentions_like(user.name)) or (u.kind == "agent" and (is_nil(m.answers_id) or not is_nil(a.id))),
          order_by: [desc: m.id],
          limit: ^(limit * 4),
          select: {m, u, not is_nil(a.id)}
      )

    names = maybe |> Enum.map(fn {m, _, _} -> m.list_id end) |> Enum.uniq() |> Map.new(&{&1, Mention.names(&1)})
    # What only an answer that names no message needs.
    open = for {%{answers_id: nil} = m, %{kind: "agent"} = u, _} <- maybe, uniq: true, do: {u, m.list_id}
    views = Map.new(open, fn {agent, list_id} -> {{agent.id, list_id}, view(agent, list_id)} end)
    said = Map.new(Enum.uniq_by(open, fn {agent, _} -> agent.id end), fn {agent, _} -> {agent.id, said(agent.id, list_ids)} end)
    asked = asked_in(open |> Enum.map(&elem(&1, 1)) |> Enum.uniq(), mine)

    for {m, author, answers_me?} <- maybe, kind = kind(m, author, answers_me?, user, names[m.list_id], {views, said, asked}), kind != nil do
      {kind, m}
    end
    |> Enum.take(limit)
  end

  # What I last asked in each of these chats: enough to tell what an answer there was for.
  @asked_per_chat 200
  defp asked_in(list_ids, mine) do
    Map.new(list_ids, fn id -> {id, Repo.all(from m in mine, where: m.list_id == ^id and like(m.text, "%@%"), order_by: [desc: m.id], limit: @asked_per_chat)} end)
  end

  defp kind(m, author, answers_me?, user, names, {views, said, asked}) do
    cond do
      Mention.asks?(m.text, user.name, names) -> :mentioned
      author.kind != "agent" -> nil
      m.answers_id != nil -> if(answers_me?, do: :answered)
      true ->
        # (`said` has this message and later ones too.)
        before = for s <- get_in(said, [author.id, m.list_id]) || [], DateTime.compare(s.created_at, m.created_at) == :lt, do: s
        if still_open(m, asked[m.list_id] || [], views[{author.id, m.list_id}], names, before) != [], do: :answered
    end
  end

  @doc "`waiting/1` as `user` may see it: the agent itself, or its owner (only lists the owner is in)."
  def waiting_seen_by(%User{id: id}, %User{id: id} = agent), do: waiting(agent)

  def waiting_seen_by(user, agent) do
    case waiting(agent) do
      [] ->
        []

      items ->
        mine = user |> Wx.Web.readable_lists() |> MapSet.new(& &1.id)
        Enum.filter(items, &(&1.message.list_id in mine))
    end
  end

  @doc """
  Picks a message up for the agent. The first wins; later ones get `{:error, :claimed}`. Only the
  agent or its owner can, and only a message that's waiting for it.
  """
  def pick_up(%User{} = by, %User{kind: "agent"} = agent, message_id) do
    cond do
      by.id != agent.id and by.id != agent.owner_id -> {:error, :forbidden}
      not Messages.on?() or not Wx.UUIDv7.valid?(message_id) -> {:error, :not_waiting}
      true -> with({:ok, result} <- Result.transact(fn -> write_pick_up(agent, message_id) end), do: {:ok, broadcast(result)})
    end
  end

  defp broadcast(result) do
    Wx.Api.Broadcast.changes(result)
    result.value
  end

  # Locks the message, then its list and access rows (the global order, Wx.Sync.Tree).
  defp write_pick_up(agent, message_id) do
    with %Message{deleted_at: nil} = message <- Message |> where(id: ^message_id) |> lock("FOR NO KEY UPDATE") |> Repo.one(),
         {:ok, list} <- Wx.Lists.locked_live_list(message.list_id),
         access = Tree.lock_access([list]),
         me when me != nil <- Access.member(access, list.id, agent.id),
         :ok <- if(Map.has_key?(message.picked_up, agent.id), do: {:error, :claimed}, else: :ok),
         view = agent |> Map.take([:id, :name, :owner_id, :pickup_from]) |> Map.put(:may_write, Permissions.can?(me, :comment)),
         :waiting <- state(message, view, Mention.names(list.id), Map.get(said(agent.id, [list.id]), list.id, []), DateTime.utc_now()) do
      picked_up = Map.put(message.picked_up, agent.id, DateTime.to_iso8601(DateTime.utc_now()))
      message |> Ecto.Changeset.change(picked_up: picked_up) |> Repo.update!()
      users = Tree.bump_lists([list.id], access, %{rows: [{Message, message.id}]})
      row = Repo.get!(Message, message.id)
      %Result{value: row, changes: [row], users: users}
    else
      {:error, :claimed} -> {:error, :claimed}
      _ -> {:error, :not_waiting}
    end
  end

  @reason "You were mentioned in this list's chat."

  @doc "An item as JSON for runners."
  def json(%{message: m, list: list, at: at}) do
    %{
      message_id: m.id,
      list_id: m.list_id,
      list: if(list.is_inbox, do: "Inbox", else: list.title),
      text: m.text,
      author: (Repo.get(User, m.author_id) || %{name: "Someone"}).name,
      author_id: m.author_id,
      at: at,
      reason: @reason
    }
  end
end
