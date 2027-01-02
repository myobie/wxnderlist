defmodule Wx.Grouping do
  @moduledoc """
  Group by (WxCore's Grouping, for the web): the round button at the right end of a list's
  pills, and the sections it makes, drawn like the smart lists grouped by list. The cases
  are in fixtures/grouping.json, which WxCore passes too.

    * "none": no headings (the list as it is).
    * "list": by list, in the order given by `list_rank` (smart lists only).
    * "tag": under every tag a to-do has (the to-do in each of those sections), tags A to Z,
      then "No tag". An id is unique within a section, not across them.
    * "date": Overdue, Today, Tomorrow, Later, No date (on the person's day).
    * "added" ("Date added"): by the day it was made, newest first, the Finder way: Today,
      Yesterday, Previous 7 days, Previous 30 days, each earlier month of this year by name,
      then earlier years (on the person's day).
    * "completed" ("Date completed", the Completed smart list only): by the day it was
      completed, with Date added's sections.
    * "starred": Starred, then "Not starred" (not in the Starred smart list, where all are).
    * "person": by who it's assigned to (people and agents, by name), then "Unassigned".
    * "agent": to-dos assigned to agents, by agent, then "No agent".
    * "status" ("Agent status"): agents' to-dos by where the agent is with them (Working,
      Queued, Quiet), then "No agent" for the rest. The Agents smart list's standard.

  Rows keep their order within a section; empty sections aren't shown. The choice is saved for
  you alone, on all your devices: a list's in `list_preferences.group_by`, a smart list's in
  its `group_by.*` setting (`Wx.Web.chosen_grouping/2`).
  """

  @labels %{"none" => "None", "list" => "List", "tag" => "Tag", "date" => "Date", "added" => "Date added", "completed" => "Date completed", "starred" => "Starred", "person" => "Person", "agent" => "Agent", "status" => "Agent status"}

  def label(by), do: Map.fetch!(@labels, by)

  @doc "What a view offers: a list (nil) or a smart list's kind."
  def choices(nil), do: ~w(none tag date added starred person agent status)
  def choices("agents"), do: ~w(status agent list date added starred person tag none)
  def choices("completed"), do: ~w(none completed list tag starred person agent)
  def choices("starred"), do: ~w(none list tag date added person agent status)
  def choices(_smart), do: ~w(none list tag date added starred person agent status)

  @doc "What a view groups by until something else is picked: Today by date while something in it is overdue."
  def standard(smart, overdue \\ false)
  def standard(smart, _overdue) when smart in ["starred", "all", "assigned"], do: "list"
  def standard("agents", _overdue), do: "status"
  def standard("today", true), do: "date"
  def standard(_smart, _overdue), do: "none"

  @doc "What's applied: the pick if the view offers it, else its standard."
  def applied(chosen, smart, overdue \\ false), do: if(chosen in choices(smart), do: chosen, else: standard(smart, overdue))

  @doc """
  The sections `[{id, title, ids}]` for items (maps with id, title, list, list_title,
  list_rank, due (a Date or "YYYY-MM-DD"), added and completed (the days it was made and completed, the same), starred, assignee, assignee_name, agent), or nil for none.
  """
  def sections(_items, "none", _today), do: nil

  def sections(items, by, today) do
    today = to_string(today)
    tomorrow = today |> Date.from_iso8601!() |> Date.add(1) |> Date.to_iso8601()

    items
    |> Enum.with_index()
    |> Enum.flat_map(fn {item, i} -> for k <- keys(item, by, today, tomorrow), do: {item, i, k} end)
    |> Enum.reduce({[], %{}}, fn {item, i, {id, title, rank}}, {order, acc} ->
      case acc do
        %{^id => s} -> {order, Map.put(acc, id, %{s | ids: [item.id | s.ids]})}
        _ -> {[id | order], Map.put(acc, id, %{id: id, title: title, rank: rank, first: i, ids: [item.id]})}
      end
    end)
    |> then(fn {order, acc} -> order |> Enum.reverse() |> Enum.map(&acc[&1]) end)
    |> Enum.sort_by(&{&1.rank, &1.first})
    |> Enum.map(&{&1.id, &1.title, Enum.reverse(&1.ids)})
  end

  # By tag, a section for each tag it has (once each); everything else, one.
  defp keys(item, "tag", _, _) do
    case item.title |> Wx.Web.hashtags() |> Enum.uniq() do
      [] -> [{"tag", "No tag", ["1"]}]
      tags -> for tag <- tags, do: {"tag:" <> tag, "#" <> tag, ["0", tag]}
    end
  end

  defp keys(item, by, today, tomorrow), do: [key(item, by, today, tomorrow)]

  defp key(item, "list", _, _), do: {"list:#{item.list}", item.list_title, [String.pad_leading(Integer.to_string(item.list_rank), 8, "0")]}


  defp key(item, "date", today, tomorrow) do
    case item.due && to_string(item.due) do
      nil -> {"date:none", "No date", ["4"]}
      due when due < today -> {"date:overdue", "Overdue", ["0"]}
      ^today -> {"date:today", "Today", ["1"]}
      ^tomorrow -> {"date:tomorrow", "Tomorrow", ["2"]}
      _ -> {"date:later", "Later", ["3"]}
    end
  end

  @months ~w(January February March April May June July August September October November December)

  # Today (or later, a clock ahead), Yesterday, Previous 7 days (2 to 7 days ago), Previous 30
  # days (8 to 30), a month of this year, an earlier year.
  defp key(item, "added", today, _), do: past(Map.get(item, :added), "added", today)
  defp key(item, "completed", today, _), do: past(Map.get(item, :completed), "completed", today)

  defp key(item, "starred", _, _), do: if(Map.get(item, :starred), do: {"starred:yes", "Starred", ["0"]}, else: {"starred:no", "Not starred", ["1"]})

  defp key(%{assignee: nil}, "person", _, _), do: {"person", "Unassigned", ["1"]}
  defp key(item, "person", _, _), do: {"person:" <> item.assignee, item.assignee_name || "", ["0", String.downcase(item.assignee_name || ""), item.assignee]}

  defp key(%{agent: true, assignee: who} = item, "agent", _, _) when is_binary(who),
    do: {"agent:" <> who, item.assignee_name || "", ["0", String.downcase(item.assignee_name || ""), who]}

  defp key(_item, "agent", _, _), do: {"agent", "No agent", ["1"]}

  defp key(item, "status", _, _) do
    case Map.get(item, :status) do
      "working" -> {"status:working", "Working", ["0"]}
      "queued" -> {"status:queued", "Queued", ["1"]}
      "quiet" -> {"status:quiet", "Quiet", ["2"]}
      _ -> {"status", "No agent", ["3"]}
    end
  end

  # `prefix`: the sections' ids.
  defp past(nil, prefix, _today), do: {prefix <> ":none", "No date", ["6"]}

  defp past(day, prefix, today) do
    [day, today] = Enum.map([day, today], &(&1 |> to_string() |> Date.from_iso8601!()))
    ago = Date.diff(today, day)

    cond do
      ago <= 0 -> {prefix <> ":today", "Today", ["0"]}
      ago == 1 -> {prefix <> ":yesterday", "Yesterday", ["1"]}
      ago <= 7 -> {prefix <> ":7", "Previous 7 days", ["2"]}
      ago <= 30 -> {prefix <> ":30", "Previous 30 days", ["3"]}
      day.year == today.year -> {prefix <> ":" <> String.slice(Date.to_iso8601(day), 0, 7), Enum.at(@months, day.month - 1), ["4", pad(12 - day.month, 2)]}
      true -> {"#{prefix}:#{day.year}", "#{day.year}", ["5", pad(9999 - day.year, 4)]}
    end
  end

  @doc """
  Dragging a to-do from section `from` to section `to`: the fields that change, so it leaves one and
  joins the other, or nil when it can't (it's there already, or nothing you could change puts a to-do
  there: Later and Overdue are no one day). WxCore's Grouping.change; cases in fixtures/group_moves.json.
  """
  def change(_task, _by, section, section, _today), do: nil
  def change(_task, "list", _from, "list:" <> list, _today), do: %{"list_id" => list}

  def change(%{title: title}, "tag", from, to, _today) do
    changed =
      case {from, to} do
        {"tag:" <> old, "tag:" <> new} -> retagged(title, [old], new)
        {_, "tag:" <> new} -> retagged(title, [], new)
        {_, _} -> retagged(title, Wx.Web.hashtags(title), nil)
      end

    if changed not in ["", title], do: %{"title" => changed}
  end

  def change(_task, "date", _from, "date:today", today), do: %{"due_date" => to_string(today)}
  def change(_task, "date", _from, "date:tomorrow", today), do: %{"due_date" => today |> to_string() |> Date.from_iso8601!() |> Date.add(1) |> Date.to_iso8601()}
  def change(_task, "date", _from, "date:none", _today), do: %{"due_date" => nil}
  def change(_task, "starred", _from, "starred:yes", _today), do: %{"starred" => true}
  def change(_task, "starred", _from, "starred:no", _today), do: %{"starred" => false}
  def change(_task, "person", _from, "person:" <> who, _today), do: %{"assignee_id" => who}
  def change(_task, "agent", _from, "agent:" <> who, _today), do: %{"assignee_id" => who}
  def change(_task, by, _from, by, _today) when by in ~w(person agent status), do: %{"assignee_id" => nil}
  def change(_task, _by, _from, _to, _today), do: nil

  @doc "Whether a to-do can be dropped on this section at all (Later, Overdue, the days added and completed, and an agent's status don't)."
  def takes_drops?(section), do: section in ~w(tag person agent status date:today date:tomorrow date:none starred:yes starred:no) or String.starts_with?(section, ~w(list: tag: person: agent:))

  # Without the tags in `old`, and with `new`: in the first old one's place, else at the end; not twice.
  defp retagged(title, old, new) do
    add = if new && new not in Wx.Web.hashtags(title), do: new
    gone? = fn tag -> String.downcase(tag) in old end
    parts = Regex.split(~r/(?:^|\s)#[\p{L}\p{N}_-]+/u, title, include_captures: true)

    {parts, left} =
      Enum.map_reduce(parts, add, fn part, add ->
        case Regex.run(~r/\A(\s?)#([\p{L}\p{N}_-]+)\z/u, part) do
          [_, space, tag] -> if gone?.(tag), do: {if(add, do: space <> "#" <> add, else: ""), nil}, else: {part, add}
          nil -> {part, add}
        end
      end)

    String.trim(Enum.join(parts) <> if(left, do: " #" <> left, else: ""))
  end

  defp pad(n, width), do: n |> Integer.to_string() |> String.pad_leading(width, "0")

  @quiet_after 24 * 60 * 60

  @doc """
  An agent's to-do's section: "queued", "working", or "quiet" when it's working with nothing
  from the agent for a day (`last`: its last comment, link or subtask, or when it was assigned).
  """
  def section("queued", _last, _now), do: "queued"
  def section("working", nil, _now), do: "working"
  def section("working", last, now), do: if(DateTime.diff(now, last, :second) >= @quiet_after, do: "quiet", else: "working")

  @doc """
  The web's items for to-dos: `lists` in the order their sections go in (Wx.Web.lists_in_order),
  people and agents by name (a heading draws whose agent it is after it, dimmer: Wx.MemberName).
  """
  def items(tasks, lists, users, sections \\ %{}, offset \\ 0) do
    rank = lists |> Enum.with_index() |> Map.new(fn {l, i} -> {l.id, {i, l}} end)

    Enum.map(tasks, fn t ->
      {r, list} = Map.get(rank, t.list_id, {99_999_999, nil})
      who = t.assignee_id && users[t.assignee_id]

      %{id: t.id, title: t.title, list: t.list_id, list_title: list && if(list.is_inbox, do: "Inbox", else: list.title), list_rank: r,
        due: t.due_date, added: day(t.created_at, offset), completed: t.completed && day(t.completed_at || t.updated_at, offset), starred: t.starred, assignee: t.assignee_id, assignee_name: who && name(who, users), agent: who != nil and who.kind == "agent", status: sections[t.id]}
    end)
  end

  # A time's day, on the person's day (`offset`: seconds east of UTC, as the page has it).
  defp day(%DateTime{} = at, offset), do: at |> DateTime.add(offset) |> DateTime.to_date()
  defp day(_at, _offset), do: nil

  defp name(user, _users), do: String.trim(user.name || "")
end
