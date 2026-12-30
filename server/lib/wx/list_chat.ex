defmodule Wx.ListChat do
  @moduledoc """
  The rules of a list's chat that every client shares: what's unread, what shows while it's closed,
  what the agents asked in it are doing, and how its bubbles sit together. The same as WxCore's
  `ListChat`, `ChatStatus`, `ChatQuestions`, `ChatGlance` and `ChatBubbles`; fixtures/list_chat.json
  has the cases both pass. What's drawn from the database is `Wx.ChatPane`.
  """

  alias Wx.Mention

  # Milliseconds: a message waits this long before the chat says the agent may not be running;
  # a new message shows in words this long; what you just sent does.
  @late 300_000
  @open_for 8_000
  @sent_for 3_000

  def late, do: @late

  @doc """
  Messages from others, oldest first, after both the last one I've read and my own membership
  (`joined`, its id): what was said before I was invited isn't new to me. Ids are UUIDv7, so they sort by time.
  """
  def unread(messages, me, read_through, joined) do
    seen = max(read_through || "", joined || "")
    messages |> Enum.filter(&(&1.author_id != me and &1.id > seen)) |> Enum.sort_by(& &1.id)
  end

  # ── The add field ──

  @doc """
  Whether what's in a list's add field is a message for its chat. `mode`: `:auto` (it starts with "@" and a
  member's name; a name later on assigns the to-do), `:message` (Chat was picked in the + menu) or `:to_do`.
  """
  def message?(typed, mode \\ :auto, names)
  def message?(_typed, :message, _names), do: true
  def message?(_typed, :to_do, _names), do: false
  def message?(typed, :auto, names), do: Mention.starts_with?(String.trim(typed), names)

  @doc "The mode once the text has changed: turning a message back into a to-do holds for that text only."
  def mode(:to_do, typed), do: if(String.starts_with?(String.trim(typed), "@"), do: :to_do, else: :auto)
  def mode(mode, _typed), do: mode

  # ── What the agents are doing ──

  @doc """
  The lines at a chat's end: `{agent id, doing}` for each agent asked and not done, in the order they were
  first asked. `doing` is `:waiting`, `:not_picked_up` (it has waited five minutes), `{:working, until}` or
  `:not_taken`. At work on one message counts before waiting for another; that it doesn't take one shows only
  until something else is written. `messages`: `{id, written}`, oldest first; `work`: per message, `{agent id, state}`,
  where at work is `{:working, until}`. Times are in milliseconds.
  """
  def statuses(messages, work, now) do
    last = with({id, _} <- List.last(messages), do: id)

    asked =
      for {id, written} <- messages, {agent, state} <- Map.get(work, id, []), state not in [:none, :answered], state != :not_taken or id == last do
        {agent, if(state == :waiting, do: {:waiting, written}, else: state)}
      end

    for agent <- asked |> Enum.map(&elem(&1, 0)) |> Enum.uniq() do
      states = for {^agent, state} <- asked, do: state
      until = for {:working, until} <- states, do: until
      since = for {:waiting, at} <- states, do: at

      cond do
        until != [] -> {agent, {:working, Enum.max(until)}}
        since != [] -> {agent, waited(Enum.min(since), now)}
        true -> {agent, :not_taken}
      end
    end
  end

  @doc "Waiting since then: `:waiting`, or `:not_picked_up` once it's late."
  def waited(since, now), do: if(now - since >= @late, do: :not_picked_up, else: :waiting)

  @doc "A line's words. `owner`: the first name of the agent's owner, if it's known."
  def status_text(:waiting, name, _owner), do: "Waiting for #{name}…"
  def status_text(:not_picked_up, name, _owner), do: "#{name} hasn’t picked this up yet."
  def status_text({:working, _until}, _name, _owner), do: "Working on it…"
  def status_text(:not_taken, name, nil), do: "#{name} only takes work from its owner."
  def status_text(:not_taken, name, owner), do: "#{name} only takes work from #{owner}."

  @doc """
  Under "hasn't picked this up yet". `mine`: for your own agent, `%{online, last_seen}` (the time in words, or nil);
  nil for someone else's.
  """
  def status_detail(nil, nil), do: "It may not be running."
  def status_detail(nil, owner), do: "It may not be running. #{owner} can start it."
  def status_detail(%{online: true}, _owner), do: "It’s connected, so it may be busy or need a new setup."
  def status_detail(%{last_seen: nil}, _owner), do: "It may not be running."
  def status_detail(%{last_seen: seen}, _owner), do: "It may not be running. Last seen #{seen}."

  # ── Nothing written yet ──

  @doc """
  What to ask an agent. `due`: the soonest day something open is due, from today on. `others`: the first names of
  the people (not agents) on the list with you.
  """
  def questions(due, today, others) do
    left =
      case due && Date.diff(due, today) do
        0 -> "What’s left for today?"
        1 -> "What’s left for tomorrow?"
        n when n in 2..6 -> "What’s left for #{Calendar.strftime(due, "%A")}?"
        _ -> "What’s left to do?"
      end

    split =
      case others do
        [] -> "What should I do first?"
        [one] -> "Split this between #{one} and me"
        _ -> "Split this between us"
      end

    [left, split, if(others == [], do: "What did I forget?", else: "What did we forget?")]
  end

  @doc "The message a picked question becomes."
  def ask(question, name), do: "@#{name} #{question}"

  # ── While it's closed ──

  @doc """
  What shows beside the list's people while its chat is closed: the newest message you haven't read, else what an
  agent is doing with what you asked it, else, for a moment, what you just sent. nil: nothing.

  `latest`, `sent`: `%{user_id, words, at}`; `arrived`: when `latest` came in while you were here (`look/3`);
  `asked`: `%{agent_id, doing, words, since}`. Gives `%{user_id, words, open, status, unread, live_until, changes_at}`:
  `open` says whether the words show by themselves (else only while it's pointed at), `changes_at` when it looks
  different without anything new.
  """
  def glance(latest, unread, arrived, asked, sent, now) do
    unread_glance(latest, unread, arrived, now) || asked_glance(asked, now) || sent_glance(sent, now)
  end

  defp unread_glance(latest, unread, arrived, now) when latest != nil and unread > 0 do
    small = arrived && arrived + @open_for > now && arrived + @open_for
    seen(latest.user_id, latest.words, small != nil and small != false, small || nil, unread: unread)
  end

  defp unread_glance(_, _, _, _), do: nil

  defp asked_glance(nil, _now), do: nil

  defp asked_glance(asked, now) do
    # Gone once nothing says it's at work any more; waiting too long, the chat says why.
    {gone, live} =
      case asked.doing do
        {:working, until} -> {until, until}
        :waiting -> {asked.since + @late, nil}
        _ -> {now, nil}
      end

    small = asked.since + @open_for
    if gone > now, do: seen(asked.agent_id, asked.words, small > now, if(small > now, do: min(small, gone), else: gone), status: true, live_until: live)
  end

  defp sent_glance(%{at: at} = sent, now) when at + @sent_for > now, do: seen(sent.user_id, sent.words, true, at + @sent_for, [])
  defp sent_glance(_, _now), do: nil

  defp seen(user_id, words, open, changes_at, more) do
    Map.merge(%{user_id: user_id, words: words, open: open, changes_at: changes_at, status: false, unread: 0, live_until: nil}, Map.new(more))
  end

  @doc """
  Notes the newest unread message of a list, each time it's read. `known`: `{message id, when it came in}` from the
  last look, nil before the first, which finds what was there already: that never counts as having come in.
  """
  def look(nil, newest, _now), do: {newest || "", nil}
  def look({id, _at}, newest, now) when newest != nil and newest > id, do: {newest, now}
  def look(known, _newest, _now), do: known

  @doc "When this message came in, if it's the one last noted."
  def arrived({id, at}, id), do: at
  def arrived(_known, _id), do: nil

  # ── Bubbles ──

  @doc "Messages in a row by one author, as lists. `author`: who wrote one."
  def runs(messages, author), do: Enum.chunk_by(messages, author)
end
