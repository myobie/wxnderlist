defmodule Wx.ReminderRule do
  @moduledoc """
  Reminder arithmetic, in named time zones (never a fixed UTC offset: the
  offset of a day weeks away can differ across a daylight saving change).

  A relative reminder is `day_offset` calendar days from the due date at a
  wall-clock `local_time` in `zone`. A local time that doesn't exist that day
  (the hour skipped in spring) becomes the first valid time after the gap; one
  that happens twice (autumn) is the first. The Swift side
  (`WxCore.ReminderRule`) does the same, checked by fixtures/when.json.
  """

  alias Wx.Reminder

  def known_zone?(zone) when is_binary(zone) and zone != "",
    do: zone in ["UTC", "Etc/UTC"] or match?({:ok, _}, DateTime.shift_zone(~U[2026-01-01 00:00:00Z], zone))

  def known_zone?(_), do: false

  @doc "The UTC instant of `time` on `date` in `zone`."
  def at(%Date{} = date, %Time{} = time, zone) do
    time = %{time | microsecond: {0, 0}}

    case DateTime.new(date, time, zone) do
      {:ok, dt} -> DateTime.shift_zone!(dt, "Etc/UTC")
      {:ambiguous, first, _second} -> DateTime.shift_zone!(first, "Etc/UTC")
      {:gap, _before, just_after} -> DateTime.shift_zone!(just_after, "Etc/UTC")
      {:error, _} -> DateTime.new!(date, time, "Etc/UTC")
    end
    |> to_usec()
  end

  @doc "When a relative rule fires for a to-do due on `due`."
  def resolve(%Date{} = due, offset, %Time{} = time, zone) when is_integer(offset),
    do: at(Date.add(due, offset), time, zone)

  @doc "When a reminder fires: its own time, or when it's snoozed until if that's later."
  def rings_at(%{snoozed_until: %DateTime{} = until, remind_at: at}), do: if(DateTime.compare(until, at) == :gt, do: until, else: at)
  def rings_at(%{remind_at: at}), do: at

  @doc """
  The reminder's fields after its to-do's due date changes to `due`: a
  relative one moves with it; with no due date left it keeps its instant and
  becomes fixed. A fixed one stays put. `nil` when nothing changes.
  """
  def follow(%Reminder{mode: "relative"} = r, nil), do: %{mode: "fixed", day_offset: nil, local_time: nil, remind_at: r.remind_at}

  def follow(%Reminder{mode: "relative"} = r, %Date{} = due) do
    at = resolve(due, r.day_offset, r.local_time, r.time_zone)
    if DateTime.compare(at, r.remind_at) == :eq, do: nil, else: %{remind_at: at}
  end

  def follow(%Reminder{}, _due), do: nil

  @doc """
  The reminder's fields on a repeat's next to-do (due `next_due`, made by
  repeating every `interval` `type`s): a relative rule from the new due date;
  a fixed instant advanced by the same interval on its own local date, at the
  same wall-clock time, in the zone it was set in (`fallback_zone` for rows
  that didn't record one).
  """
  def carry(%Reminder{mode: "relative"} = r, %Date{} = next_due, _type, _interval, _fallback_zone) do
    %{mode: "relative", day_offset: r.day_offset, local_time: r.local_time, time_zone: r.time_zone,
      remind_at: resolve(next_due, r.day_offset, r.local_time, r.time_zone)}
  end

  def carry(%Reminder{} = r, _next_due, type, interval, fallback_zone) do
    zone = if known_zone?(r.time_zone), do: r.time_zone, else: fallback_zone
    local = DateTime.shift_zone!(r.remind_at, zone)
    date = Wx.Repeat.next_date(DateTime.to_date(local), type, interval || 1)
    %{mode: "fixed", day_offset: nil, local_time: nil, time_zone: r.time_zone, remind_at: at(date, DateTime.to_time(local), zone)}
  end

  defp to_usec(%DateTime{microsecond: {us, _}} = dt), do: %{dt | microsecond: {us, 6}}
end
