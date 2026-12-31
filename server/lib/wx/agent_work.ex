defmodule Wx.AgentWork do
  @moduledoc """
  An agent's work queue: what's waiting for it, and claims on that work. Messages
  in lists' chats that mention it are `Wx.ChatWork`.

  Waiting is worked out from data everyone already has (no queue to keep in
  step):

    * a to-do assigned to the agent that it hasn't answered (commented on)
      since it was assigned (trigger `assigned:<assigned_at>`), or
    * a comment from someone else that mentions it (`@Claude`) anywhere it
      can read, newer than its own last comment there (trigger
      `comment:<comment id>`). Other comments don't wake it, even on a
      to-do assigned to it.

  Whatever picks it up (a scheduled task or a chat over MCP, a Claude Code
  session watching with `wx watch`) claims an item before it starts, so two
  never both start it. A claim that names a session (a claude.ai link) is how
  the to-do shows where the work is happening: the link goes on the to-do.
  """

  import Ecto.Query
  alias Wx.{Comment, Mention, Permissions, Repo, Task, User}
  alias Wx.Sync.Reads

  defmodule Claim do
    @moduledoc false
    use Ecto.Schema
    @primary_key {:id, :binary_id, autogenerate: false}
    schema "agent_claims" do
      field :agent_id, :binary_id
      field :task_id, :binary_id
      field :trigger, :string
      field :runner, :string
      field :session_url, :string
      timestamps(type: :utc_datetime_usec, inserted_at: :created_at)
    end
  end

  # Mentions older than this aren't waiting any more (a stale @ shouldn't wake an agent).
  @mention_days 14

  @doc """
  What's waiting for the agent, oldest first: `%{task, trigger, reason, comment}`
  (comment is the one that asked, or nil). Claimed items are left out unless
  `include_claimed: true`.
  """
  def waiting(user, opts \\ [])

  def waiting(%User{kind: "agent"} = agent, opts) do
    list_ids = agent |> Wx.Web.readable_lists() |> Enum.map(& &1.id)

    # Whose work it picks up (Settings ▸ Agents): only its owner's by default, or anyone's in its lists.
    from_owner = agent.pickup_from != "anyone"
    assigned_query = from t in Task, where: t.assignee_id == ^agent.id and t.list_id in ^list_ids and not t.completed and is_nil(t.deleted_at)
    assigned = Repo.all(if from_owner, do: where(assigned_query, [t], t.assigned_by_id == ^agent.owner_id), else: assigned_query)
    since = DateTime.add(DateTime.utc_now(), -@mention_days * 86_400)

    mention_query =
      from c in Comment,
        where: c.list_id in ^list_ids and c.author_id != ^agent.id and is_nil(c.deleted_at) and c.created_at > ^since and ilike(c.text, ^mentions_like(agent.name)),
        select: c.task_id,
        distinct: true

    mentioned_ids = Repo.all(if from_owner, do: where(mention_query, [c], c.author_id == ^agent.owner_id), else: mention_query)

    mentioned = Repo.all(from t in Task, where: t.id in ^mentioned_ids and not t.completed and is_nil(t.deleted_at))
    tasks = Enum.uniq_by(assigned ++ mentioned, & &1.id)
    # Only where it may write: it can't work where it only reads (as in the chats, Wx.ChatWork).
    writes = tasks |> Enum.map(& &1.list_id) |> Enum.uniq() |> Enum.filter(&Permissions.can?(Reads.membership_in_list(agent, &1), :comment))
    tasks = Enum.filter(tasks, &(&1.list_id in writes))
    names = Map.new(writes, &{&1, Mention.names(&1)})
    comments = comments_by_task(Enum.map(tasks, & &1.id))
    claimed = if opts[:include_claimed], do: MapSet.new(), else: claimed_set(agent.id, Enum.map(tasks, & &1.id))

    tasks
    |> Enum.flat_map(&item(&1, Map.get(comments, &1.id, []) |> from_whom(agent, from_owner), agent, names[&1.list_id]))
    |> Enum.reject(&MapSet.member?(claimed, {&1.task.id, &1.trigger}))
    |> Enum.sort_by(& &1.at, DateTime)
  end

  def waiting(_user, _opts), do: []

  defp item(task, comments, agent, names) do
    mine = Enum.filter(comments, &(&1.author_id == agent.id))
    my_last = List.last(mine)
    answered_after = my_last && my_last.created_at
    newer = Enum.filter(comments, &(&1.author_id != agent.id and (is_nil(answered_after) or DateTime.compare(&1.created_at, answered_after) == :gt)))
    assigned_to_me = task.assignee_id == agent.id
    assigned_at = task.assigned_at || task.updated_at

    # Only an assignment or an @mention wakes the agent. A comment without one
    # (a "thanks", a note to someone else) doesn't, even on its own to-do.
    assignment =
      if assigned_to_me and (is_nil(answered_after) or DateTime.compare(assigned_at, answered_after) == :gt) do
        %{task: task, trigger: "assigned:" <> DateTime.to_iso8601(assigned_at), reason: "This to-do was assigned to you.", comment: nil, at: assigned_at}
      end

    mention =
      case Enum.find(Enum.reverse(newer), &Mention.asks?(&1.text, agent.name, names)) do
        nil -> nil
        c -> %{task: task, trigger: "comment:" <> c.id, reason: "You were mentioned in a comment.", comment: c, at: c.created_at}
      end

    # The newer one wins: an @mention after the assignment is new work, even
    # before the agent has commented.
    case {assignment, mention} do
      {nil, nil} -> []
      {a, nil} -> [a]
      {nil, m} -> [m]
      {a, m} -> if DateTime.compare(m.at, a.at) == :gt, do: [m], else: [a]
    end
  end

  # Picking up only its owner's work, a mention from anyone else doesn't count (the agent's own comments stay: they say what's answered).
  defp from_whom(comments, _agent, false), do: comments
  defp from_whom(comments, agent, true), do: Enum.filter(comments, &(&1.author_id in [agent.id, agent.owner_id]))

  defp comments_by_task([]), do: %{}

  defp comments_by_task(task_ids) do
    from(c in Comment, where: c.task_id in ^task_ids and is_nil(c.deleted_at), order_by: [c.created_at, c.id])
    |> Repo.all()
    |> Enum.group_by(& &1.task_id)
  end

  defp claimed_set(_agent_id, []), do: MapSet.new()

  defp claimed_set(agent_id, task_ids) do
    from(c in Claim, where: c.agent_id == ^agent_id and c.task_id in ^task_ids, select: {c.task_id, c.trigger})
    |> Repo.all()
    |> MapSet.new()
  end

  @doc "The agent's handle's first word, lowercased: \"Claude (Ann)\" is mentioned as @claude."
  def first_word(name), do: (name || "") |> String.downcase() |> String.split(" ", trim: true) |> List.first() || ""

  @doc "An ilike pattern every text that mentions `name` matches (a first pass: other texts may too)."
  def mentions_like(name), do: "%@#{like_escape(first_word(name))}%"

  defp like_escape(s), do: String.replace(s, ~r/([\\%_])/, "\\\\\\1")

  @doc """
  Claims an item for a runner (`"mcp"`, `"api"`...). The first
  claim wins; later ones get `{:error, :claimed}`. Only the agent or its owner
  can claim, and only an item that is waiting.
  """
  def claim(%User{} = by, %User{kind: "agent"} = agent, task_id, trigger, runner, session_url \\ nil) do
    cond do
      by.id != agent.id and by.id != agent.owner_id ->
        {:error, :forbidden}

      not Wx.UUIDv7.valid?(task_id) ->
        {:error, :not_waiting}

      true ->
        row = %Claim{id: Wx.UUIDv7.generate(), agent_id: agent.id, task_id: task_id, trigger: trigger, runner: runner, session_url: session_url}

        with {:ok, result} <- Wx.Sync.Result.transact(fn -> record_claim(row,agent) end) do
          Wx.Api.Broadcast.changes(result)
          if session_url, do: link_session(agent, task_id, session_url)
          {:ok, result.value}
        end
    end
  end

  defp record_claim(row, agent) do
    alias Wx.Sync.{Tree, Result}

    with %Task{deleted_at: nil, completed: false} = task <- Tree.lock_task(row.task_id),
         [list] <- Tree.lock_lists([task.list_id]),
         access = Tree.lock_access([list]),
         true <-
           Enum.any?(waiting(agent, include_claimed: true), &(&1.task.id == task.id and &1.trigger == row.trigger)) do
      Repo.insert!(row, on_conflict: :nothing, conflict_target: [:agent_id, :task_id, :trigger])

      case Repo.get_by!(Claim, agent_id: agent.id, task_id: task.id, trigger: row.trigger) do
        %{id: id} when id != row.id ->
          {:error, :claimed}

        claim ->
          if task.assignee_id == agent.id and not task.agent_claimed do
            updated = Repo.update!(Ecto.Changeset.change(task, agent_claimed: true, revision: task.revision + 1))
            Tree.record_written(Task, updated)
            %Result{value: claim, changes: [updated], users: Tree.bump_lists([task.list_id], access, %{})}
          else
            %Result{value: claim}
          end
      end
    else
      _ -> {:error, :not_waiting}
    end
  end

  # Only web sessions get a link (a local run's id isn't somewhere to go).
  defp link_session(agent, task_id, url) do
    if String.starts_with?(url, ["https://", "http://"]), do: add_session_link(agent, task_id, url)
  end

  @doc "Adds a link at the end of a to-do's links, as `user`."
  def add_link(%User{} = user, task_id, url, title \\ nil) do
    last = Repo.one(from l in Wx.Link, where: l.task_id == ^task_id and is_nil(l.deleted_at), select: max(l.position))

    params =
      %{"id" => Wx.UUIDv7.generate(), "task_id" => task_id, "url" => url, "position" => Wx.FractionalIndex.key_between!(last, nil)}
      |> then(&if(title, do: Map.put(&1, "title", title), else: &1))

    Wx.Web.api(user, "POST", "links", params)
  end

  @session_title "Claude session"

  @doc """
  Shows where an agent is working on a to-do: a link titled "Claude session"
  (the agent's latest one is updated in place, so a to-do keeps one).
  """
  def add_session_link(%User{} = agent, task_id, url) do
    existing = Repo.one(from l in Wx.Link, where: l.task_id == ^task_id and l.created_by_id == ^agent.id and l.title == ^@session_title and is_nil(l.deleted_at), limit: 1)

    cond do
      existing && existing.url == url -> {:ok, %{object: existing}}
      existing -> Wx.Web.update(agent, Wx.Link, "links", existing.id, %{"url" => url})
      true -> add_link(agent, task_id, url, @session_title)
    end
  end

  @window_seconds 600

  @doc "How long after its latest act on a to-do an agent counts as at work on it now (WxCore AgentWorkState.window)."
  def window_seconds, do: @window_seconds

  @doc """
  The rule (fixtures/agent-work.json, WxCore's `AgentWorkState.of`): `"queued"` (shown as
  "Waiting for <agent>") until the agent has done something on the to-do since it was
  assigned (a comment, link or subtask, timed by its UUIDv7 id, as the server's clock isn't
  synced; `assigned_at` to the millisecond, any time when there's none) or claimed it, then
  `"working"`. `live_until`: window_seconds after its latest act, when its eyes stop moving
  (nil: still; a claim alone has no time on the clients). `acts` are `{by, id}`.

  `due` on a later day than `today` (the reader's, both `Date`s): `"queued"` until that day,
  whatever the agent did on it, unless it's live on it at `now`.
  """
  def state(assignee, assigned_at, claimed, acts, due, today, now) do
    since = DateTime.truncate(assigned_at || ~U[1970-01-01 00:00:00Z], :millisecond)

    latest =
      acts
      |> Enum.filter(fn {by, _} -> by == assignee end)
      |> Enum.map(fn {_, id} -> Wx.UUIDv7.timestamp(id) end)
      |> Enum.filter(&(DateTime.compare(&1, since) != :lt))
      |> Enum.max(DateTime, fn -> nil end)

    live_until = latest && DateTime.add(latest, @window_seconds * 1000, :millisecond)
    later = due != nil and Date.compare(due, today) == :gt and not live?(live_until, now)

    if (claimed || latest) && !later,
      do: %{status: "working", live_until: live_until},
      else: %{status: "queued", live_until: nil}
  end

  @doc "Whether the agent is at work now (its eyes move): before `live_until`."
  def live?(nil, _now), do: false
  def live?(live_until, now), do: DateTime.compare(now, live_until) == :lt

  @doc "The row status of each open to-do assigned to an agent (`state/7`'s status); `today` is the reader's day."
  def statuses(tasks, today, now \\ DateTime.utc_now()), do: Map.new(states(tasks, today, now), fn {id, s} -> {id, s.status} end)

  @doc "`state/7` for each open to-do assigned to an agent; `today` is the reader's day."
  def states(tasks, today, now \\ DateTime.utc_now()) do
    open = Enum.filter(tasks, &(is_binary(&1.assignee_id) and not &1.completed))
    agent_ids = Repo.all(from u in User, where: u.id in ^Enum.map(open, & &1.assignee_id) and u.kind == "agent", select: u.id) |> MapSet.new()
    mine = Enum.filter(open, &MapSet.member?(agent_ids, &1.assignee_id))

    if mine == [] do
      %{}
    else
      ids = Enum.map(mine, & &1.id)

      acts =
        (Repo.all(from(c in Comment, where: c.task_id in ^ids and is_nil(c.deleted_at), select: {c.task_id, c.author_id, c.id})) ++
           Repo.all(from(l in Wx.Link, where: l.task_id in ^ids and is_nil(l.deleted_at), select: {l.task_id, l.created_by_id, l.id})) ++
           Repo.all(from(s in Wx.Subtask, where: s.task_id in ^ids and is_nil(s.deleted_at), select: {s.task_id, s.created_by_id, s.id})))
        |> Enum.group_by(&elem(&1, 0), fn {_, by, id} -> {by, id} end)

      Map.new(mine, fn t -> {t.id, state(t.assignee_id, t.assigned_at, t.agent_claimed, Map.get(acts, t.id, []), t.due_date, today, now)} end)
    end
  end

  @doc """
  Each agent's open to-do's section in the Agents smart list (WxCore's AgentsList.section):
  "queued", "working", or "quiet" (working, with nothing from the agent on it for a day:
  its last comment, link or subtask, or when it was assigned). `%{task_id => section}`.
  """
  def sections(tasks, today, now \\ DateTime.utc_now()) do
    statuses = statuses(tasks, today, now)
    ids = Map.keys(statuses)

    acts =
      Repo.all(from(c in Comment, where: c.task_id in ^ids and is_nil(c.deleted_at), select: {c.task_id, c.author_id, c.id})) ++
        Repo.all(from(l in Wx.Link, where: l.task_id in ^ids and is_nil(l.deleted_at), select: {l.task_id, l.created_by_id, l.id})) ++
        Repo.all(from(s in Wx.Subtask, where: s.task_id in ^ids and is_nil(s.deleted_at), select: {s.task_id, s.created_by_id, s.id}))

    for t <- tasks, status = statuses[t.id], into: %{} do
      times = for({task_id, by, id} <- acts, task_id == t.id and by == t.assignee_id, do: Wx.UUIDv7.timestamp(id)) ++ List.wrap(t.assigned_at)
      last = if times == [], do: nil, else: Enum.max(times, DateTime)
      {t.id, Wx.Grouping.section(status, last, now)}
    end
  end

  @doc "An agent's queue as `user` may see it: its owner doesn't see what's in lists they aren't in (an agent can make a list for someone else)."
  def waiting_seen_by(%User{id: id}, %User{id: id} = agent), do: waiting(agent)

  def waiting_seen_by(user, agent) do
    case waiting(agent) do
      [] -> []
      items ->
        mine = Repo.all(from m in Wx.ListMembership, where: m.user_id == ^user.id and m.status == "accepted" and is_nil(m.deleted_at), select: m.list_id)
        Enum.filter(items, &(&1.task.list_id in mine))
    end
  end

  @doc "An item as JSON for runners and MCP."
  def json(%{task: t} = item) do
    list = Repo.get(Wx.List, t.list_id)

    %{
      task_id: t.id,
      title: t.title,
      list: list && if(list.is_inbox, do: "Inbox", else: list.title),
      trigger: item.trigger,
      reason: item.reason,
      comment: item.comment && %{id: item.comment.id, text: item.comment.text, author: author_name(item.comment.author_id)},
      session_url: last_session_any(t.id)
    }
  end

  defp last_session_any(task_id),
    do: Repo.one(from c in Claim, where: c.task_id == ^task_id and not is_nil(c.session_url), order_by: [desc: c.created_at], limit: 1, select: c.session_url)

  defp author_name(id), do: (Repo.get(User, id) || %{name: "Someone"}).name
end
