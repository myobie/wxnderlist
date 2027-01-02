defmodule Wx.Calendar do
  @moduledoc """
  Your to-dos with due dates as an iCalendar feed, for subscribing in
  Calendar, Google Calendar or Outlook. All-day events on the due date
  (repeating ones repeat), titled with the to-do, with the list in the
  notes and a link back. Read-only; open to-dos from every list you're on.
  """

  import Ecto.Query
  alias Wx.{Repo, Task, User}

  def ics(%User{} = user, now \\ DateTime.utc_now()) do
    list_ids = user |> Wx.Web.readable_lists() |> Enum.map(& &1.id)
    lists = Repo.all(from l in Wx.List, where: l.id in ^list_ids, select: {l.id, l.title, l.is_inbox}) |> Map.new(fn {id, t, inbox} -> {id, if(inbox, do: "Inbox", else: t)} end)

    tasks =
      Repo.all(
        from t in Task,
          where: t.list_id in ^list_ids and is_nil(t.deleted_at) and not t.completed and not is_nil(t.due_date),
          order_by: [t.due_date, t.id]
      )

    stamp = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")

    events =
      Enum.map(tasks, fn t ->
        [
          "BEGIN:VEVENT",
          "UID:#{t.id}@wxnderlist",
          "DTSTAMP:#{stamp}",
          "DTSTART;VALUE=DATE:#{date(t.due_date)}",
          "DTEND;VALUE=DATE:#{date(Date.add(t.due_date, 1))}",
          "SUMMARY:#{escape((if t.starred, do: "★ ", else: "") <> t.title)}",
          "DESCRIPTION:#{escape("In #{lists[t.list_id]}")}",
          "URL:#{Wx.Emails.url("/app/lists/#{t.list_id}?task=#{t.id}")}",
          rrule(t),
          "TRANSP:TRANSPARENT",
          "END:VEVENT"
        ]
        |> Enum.reject(&is_nil/1)
      end)

    (["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Wxnderlist//Calendar//EN", "CALSCALE:GREGORIAN", "METHOD:PUBLISH",
      "X-WR-CALNAME:Wxnderlist", "X-PUBLISHED-TTL:PT1H", "REFRESH-INTERVAL;VALUE=DURATION:PT1H"] ++
       List.flatten(events) ++ ["END:VCALENDAR"])
    |> Enum.map(&fold/1)
    |> Enum.join("\r\n")
    |> Kernel.<>("\r\n")
  end

  defp date(d), do: Calendar.strftime(d, "%Y%m%d")

  @freq %{"day" => "DAILY", "week" => "WEEKLY", "month" => "MONTHLY", "year" => "YEARLY"}
  @byday %{1 => "MO", 2 => "TU", 3 => "WE", 4 => "TH", 5 => "FR", 6 => "SA", 7 => "SU"}
  # Counted from the day it's completed, the days after this one aren't known.
  defp rrule(%{recurrence_from: "completed"}), do: nil

  defp rrule(%{recurrence_type: type, recurrence_interval: n} = t) when is_map_key(@freq, type) do
    days = Map.get(t, :recurrence_days)
    byday = if type == "week" and is_list(days) and days != [], do: ";BYDAY=" <> Enum.map_join(days, ",", &@byday[&1]), else: ""
    "RRULE:FREQ=#{@freq[type]};INTERVAL=#{max(n || 1, 1)}" <> byday
  end

  defp rrule(_), do: nil

  # RFC 5545 text: escape backslash, semicolon, comma and line breaks (CRLF, LF or a bare
  # CR); other control characters go, so nothing in a title can start a line of its own.
  def escape(s) do
    s
    |> String.replace("\\", "\\\\")
    |> String.replace(";", "\\;")
    |> String.replace(",", "\\,")
    |> String.replace(~r/\r\n|\r|\n/, "\\n")
    |> String.replace(~r/[\x00-\x08\x0B-\x1F\x7F]/, "")
  end

  # Lines longer than 75 octets continue on the next line after a space,
  # without splitting a UTF-8 character.
  def fold(line) when byte_size(line) <= 75, do: line

  def fold(line) do
    {first, rest} = split_at_bytes(line, 75)
    first <> "\r\n " <> fold_rest(rest)
  end

  defp fold_rest(rest) when byte_size(rest) <= 74, do: rest

  defp fold_rest(rest) do
    {chunk, more} = split_at_bytes(rest, 74)
    chunk <> "\r\n " <> fold_rest(more)
  end

  defp split_at_bytes(s, n) do
    {chunk, _} =
      s
      |> String.codepoints()
      |> Enum.reduce_while({"", 0}, fn c, {acc, size} ->
        if size + byte_size(c) > n, do: {:halt, {acc, size}}, else: {:cont, {acc <> c, size + byte_size(c)}}
      end)

    {chunk, binary_part(s, byte_size(chunk), byte_size(s) - byte_size(chunk))}
  end
end
