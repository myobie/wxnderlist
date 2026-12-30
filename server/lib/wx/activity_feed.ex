defmodule Wx.ActivityFeed do
  @moduledoc """
  What the activity popover shows, built from `Wx.Web.activity/2`'s items,
  newest first (WxCore's `ActivityFeed` builds the same for the apps):

  - Invitations are pinned above everything, newest first, never grouped.
  - The same person doing the same thing in the same place within 10 minutes
    of the event's newest item is one event. The place is the list for added,
    completed, assigned and joined, and the to-do for comments. A mention or
    an agent's answer is always its own event.
  - An event reads as a sentence (who, the verb with its count, where, when)
    with up to three lines under it (to-do titles, or the comments, newest
    first) and how many more.
  - Events sit under their day in the person's zone: today, yesterday, a date.
    Today's say "now", "2m" or "9h"; earlier ones the days since ("1d", "4d").
  - A comment or mention names no place in its sentence ("Max commented"):
    its to-do is shown under it, with the comment. A message from a list's chat
    ("Mia mentioned you", "Claude answered you") does the same with its list.

  A to-do's or list's history is drawn the same way: `from_history/1` turns
  `Wx.History` entries into items (added, completed, deleted, commented, and
  "made a change" for everything else, each change a line under its to-do).

  The cases are in fixtures/activity_feed.json and fixtures/history_feed.json,
  shared with WxCore.
  """

  @window 10 * 60
  @max_lines 3
  @list_places [:created, :completed, :assigned, :joined, :invited, :deleted, :changed]

  @doc """
  `%{invitations: [item], days: [%{date, label, events}]}`. Items are maps with
  `kind` (atom), `actor_id`, `at` (DateTime), `task_id`, `list_id`, `text`,
  `task_title`, `list_title`, `unread`, and optionally `task_done` (the to-do
  is completed now), `task_comments` (its comment count) and `message_id` (one from the list's chat). Lines are items.
  """
  def build(items, now \\ DateTime.utc_now(), zone \\ "UTC") do
    items = Enum.sort_by(items, & &1.at, {:desc, DateTime})
    invitations = Enum.filter(items, &(&1.kind == :invited))

    groups =
      items
      |> Enum.with_index()
      |> Enum.reject(fn {i, _} -> i.kind == :invited end)
      |> Enum.reduce([], fn {item, n}, groups ->
        key = key(item, n)

        case Enum.find_index(groups, fn [first | _] -> key(first, nil) == key and DateTime.diff(first.at, item.at) <= @window end) do
          nil -> groups ++ [[item]]
          g -> List.update_at(groups, g, &(&1 ++ [item]))
        end
      end)

    today = now |> local(zone) |> DateTime.to_date()
    yesterday = Date.add(today, -1)

    days =
      groups
      |> Enum.map(fn [first | _] = g -> {first.at |> local(zone) |> DateTime.to_date(), g} end)
      |> Enum.chunk_by(&elem(&1, 0))
      |> Enum.map(fn [{date, _} | _] = chunk ->
        label =
          cond do
            date == today -> :today
            date == yesterday -> :yesterday
            true -> :date
          end

        %{date: date, label: label, events: Enum.map(chunk, fn {_, g} -> event(g, now, zone, date == today) end)}
      end)

    %{invitations: invitations, days: days}
  end

  defp key(item, n) do
    place = if item.kind in @list_places, do: item[:list_id], else: item[:task_id]
    {item.actor_id, item[:via], item.kind, place, if(item.kind in [:mentioned, :answered], do: n)}
  end

  defp event([first | _] = items, now, zone, today?) do
    count = length(items)
    lines = if first.kind == :joined, do: [], else: items

    %{
      kind: first.kind,
      actor_id: first.actor_id,
      via: first[:via],
      verb: verb(first.kind, count),
      place: if(first.kind in @list_places or first[:message_id], do: first[:list_title], else: first[:task_title]) || "",
      list_id: first[:list_id],
      task_id: if(first.kind in @list_places, do: nil, else: first[:task_id]),
      message_id: first[:message_id],
      at: first.at,
      time: if(today?, do: relative(first.at, now), else: "#{max(1, Date.diff(now |> local(zone) |> DateTime.to_date(), first.at |> local(zone) |> DateTime.to_date()))}d"),
      unread: Enum.any?(items, & &1.unread),
      lines: Enum.take(lines, @max_lines),
      more: max(0, length(lines) - @max_lines),
      all_lines: lines,
      comments: if(first.kind in @list_places, do: 0, else: first[:task_comments] || 0),
      items: items
    }
  end

  defp verb(:created, 1), do: "added to"
  defp verb(:created, n), do: "added #{n} in"
  defp verb(:completed, 1), do: "completed in"
  defp verb(:completed, n), do: "completed #{n} in"
  defp verb(:assigned, 1), do: "assigned you in"
  defp verb(:assigned, n), do: "assigned you #{n} in"
  defp verb(:deleted, 1), do: "deleted from"
  defp verb(:deleted, n), do: "deleted #{n} in"
  defp verb(:changed, 1), do: "made a change in"
  defp verb(:changed, n), do: "made #{n} changes in"
  defp verb(:commented, _), do: "commented"
  defp verb(:mentioned, _), do: "mentioned you"
  defp verb(:answered, _), do: "answered you"
  defp verb(:joined, _), do: "joined"
  defp verb(:invited, _), do: "invited you to"

  @doc """
  `Wx.History` entries (newest first) as items for `build/3`: a to-do added,
  completed or deleted, a comment written, and anything else as `:changed`,
  whose line is the to-do (or the list) and whose `detail` says what changed.
  Each item keeps its entry: `history_id`, `restorable` (a to-do, list, note
  or comment, and not the newest entry, which is how things are now) and
  `latest`. Nothing in history is unread.
  """
  def from_history(entries) do
    latest = match?([_ | _], entries) && hd(entries).id

    for e <- entries do
      kind = history_kind(e)

      text =
        cond do
          kind == :commented -> e[:title] || ""
          e.entity == "list" -> e[:list_title] || e[:title] || ""
          true -> e[:task_title] || e[:title] || ""
        end

      %{
        kind: kind,
        actor_id: e.actor_id,
        via: history_via(e[:via]),
        at: e.at,
        task_id: e.task_id,
        list_id: e.list_id,
        text: text,
        detail: if(kind == :changed, do: e[:change] || e.text),
        task_title: e[:task_title],
        list_title: e[:list_title],
        unread: false,
        task_done: e[:task_done] || false,
        task_comments: e[:task_comments] || 0,
        history_id: e.id,
        entity: e.entity,
        latest: e.id == latest,
        restorable: e.id != latest and e.entity in ~w(task list note comment)
      }
    end
  end

  defp history_kind(%{entity: "task", action: "created"}), do: :created
  defp history_kind(%{entity: "task", action: "deleted"}), do: :deleted
  defp history_kind(%{entity: "comment", action: "created"}), do: :commented

  defp history_kind(%{entity: "task", action: "updated", changes: changes}) do
    if Enum.any?(changes, &(&1.field == "completed" and &1.to == true)), do: :completed, else: :changed
  end

  defp history_kind(_), do: :changed

  # What an assistant did as someone: "Ann via Claude", like the activity.
  defp history_via("oauth:" <> client), do: client
  defp history_via(other), do: other

  @doc ~s["now" under a minute, then whole minutes ("2m"), then whole hours ("9h").]
  def relative(at, now) do
    seconds = max(0, DateTime.diff(now, at))

    cond do
      seconds < 60 -> "now"
      seconds < 3600 -> "#{div(seconds, 60)}m"
      true -> "#{div(seconds, 3600)}h"
    end
  end

  defp local(at, "UTC"), do: at

  defp local(at, zone) do
    case DateTime.shift_zone(at, zone) do
      {:ok, local} -> local
      _ -> at
    end
  end
end
