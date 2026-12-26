defmodule Wx.Import.Microsoft do
  @moduledoc """
  Microsoft To Do, as its API answers it, in the shape every importer produces
  (`Wx.Import.Common`). Nothing here talks to Microsoft: `Wx.Import.MicrosoftAPI` does.

  - The built-in "Tasks" list goes into the Inbox; flagged emails are left out.
  - Important is a star, steps are subtasks, the note is the page, categories are #tags,
    linked items are links, attachments are files.
  - Repeats: every N days, weeks (on their weekdays), months or years. "The second Tuesday"
    becomes monthly on the to-do's date, and a repeat's end goes: `changes/1` counts both.
  """

  @days %{"monday" => 1, "tuesday" => 2, "wednesday" => 3, "thursday" => 4, "friday" => 5, "saturday" => 6, "sunday" => 7}

  @doc "Whether a list is one we bring over."
  def wanted?(%{"wellknownListName" => "flaggedEmails"}), do: false
  def wanted?(_), do: true

  @doc "Whether a to-do is completed."
  def completed?(task), do: task["status"] == "completed"

  @doc """
  A list and its to-dos in the common shape. Options: `:completed` (false leaves completed to-dos
  out) and `:files`, what gives a to-do its files (`fun.(task)`, in the shape `Common` reads).
  """
  def list(list, tasks, opts \\ []) do
    tasks = if Keyword.get(opts, :completed, true), do: tasks, else: Enum.reject(tasks, &completed?/1)
    files = Keyword.get(opts, :files, fn _ -> [] end)
    inbox = list["wellknownListName"] == "defaultList"
    %{"title" => list["displayName"] || "Microsoft To Do", "inbox" => inbox, "tasks" => Enum.map(tasks, &Map.put(task(&1), :files, files.(&1)))}
  end

  @doc "A to-do in the common shape."
  def task(t) do
    due = due_date(t["dueDateTime"])

    %{
      "title" => title(t),
      "starred" => t["importance"] == "high",
      "due_date" => due,
      "completed" => completed?(t),
      "completed_at" => instant(t["completedDateTime"]),
      "note" => note(t["body"]),
      "remind_at" => if(t["isReminderOn"] == true, do: instant(t["reminderDateTime"])),
      "checklist" => for(s <- steps(t), do: {s["displayName"], s["isChecked"] == true}),
      "links" => for(%{"webUrl" => "http" <> _ = url} = l <- List.wrap(t["linkedResources"]), do: %{"url" => url, "title" => l["displayName"]})
    }
    |> Map.merge(repeat(t["recurrence"], due))
  end

  # Steps come in any order: oldest first, as the app made them.
  defp steps(t), do: t["checklistItems"] |> List.wrap() |> Enum.sort_by(&(&1["createdDateTime"] || ""))

  defp title(t) do
    tags = for c <- List.wrap(t["categories"]), is_binary(c), tag = String.replace(String.trim(c), ~r/\s+/u, "-"), tag != "", do: "#" <> tag
    Enum.join([String.trim(t["title"] || "") | tags], " ")
  end

  @doc """
  The day a to-do is due. Microsoft sends the start of that day as a time, in UTC: midnight in
  Tokyo is 15:00 the day before, and in Los Angeles 08:00 the same day. Thirteen hours later it's
  that day, UTC, for zones from 10 behind (Hawaii) to 13 ahead (New Zealand in its summer).
  American Samoa's midnight is the same moment as that one, so there it's a day late.
  """
  def due_date(%{"dateTime" => at} = due) when is_binary(at) do
    with {:ok, at, _} <- parse(at) do
      at = if utc?(due["timeZone"]), do: NaiveDateTime.add(at, 13 * 3600), else: at
      at |> NaiveDateTime.to_date() |> Date.to_iso8601()
    else
      _ -> nil
    end
  end

  def due_date(_), do: nil

  @doc "A time Microsoft gives, as ISO 8601 in UTC, or nil. A zone we don't know is read as UTC."
  def instant(%{"dateTime" => at} = time) when is_binary(at) do
    with {:ok, at, _} <- parse(at) do
      zone = if utc?(time["timeZone"]), do: "Etc/UTC", else: time["timeZone"]

      case DateTime.from_naive(at, zone) do
        {:ok, there} -> there
        {:ambiguous, first, _} -> first
        {:gap, _, later} -> later
        _ -> DateTime.from_naive!(at, "Etc/UTC")
      end
      |> DateTime.shift_zone!("Etc/UTC")
      |> DateTime.to_iso8601()
    else
      _ -> nil
    end
  end

  def instant(_), do: nil

  # "2026-12-01T15:00:00.0000000": seven decimals, one more than we keep.
  defp parse(at) do
    case NaiveDateTime.from_iso8601(at) do
      {:ok, at} -> {:ok, NaiveDateTime.truncate(at, :second), nil}
      _ -> :error
    end
  end

  defp utc?(zone), do: zone in [nil, "", "UTC", "Etc/UTC", "Etc/GMT", "GMT"]

  # A weekly repeat on the one day it's due anyway is just weekly.
  defp repeat(%{"pattern" => %{"type" => type} = pattern}, due) do
    unit =
      case type do
        "daily" -> "day"
        "weekly" -> "week"
        t when t in ~w(absoluteMonthly relativeMonthly) -> "month"
        t when t in ~w(absoluteYearly relativeYearly) -> "year"
        _ -> nil
      end

    days = for d <- List.wrap(pattern["daysOfWeek"]), n = @days[d], do: n
    days = if unit == "week" and days != [] and days != [weekday(due)], do: Enum.sort(days)
    if unit, do: %{"recurrence_type" => unit, "recurrence_interval" => pattern["interval"] || 1, "recurrence_days" => days}, else: %{}
  end

  defp repeat(_, _), do: %{}

  defp weekday(nil), do: nil
  defp weekday(due), do: due |> Date.from_iso8601!() |> Date.day_of_week()

  @doc "What changes on the way over, counted over open to-dos: `%{moved_repeats: n, ended_repeats: n}`."
  def changes(tasks) do
    open = Enum.reject(tasks, &completed?/1)

    %{
      moved_repeats: Enum.count(open, &(get_in(&1, ["recurrence", "pattern", "type"]) in ~w(relativeMonthly relativeYearly))),
      ended_repeats: Enum.count(open, &(get_in(&1, ["recurrence", "range", "type"]) in ~w(endDate numbered)))
    }
  end

  defp note(%{"content" => text, "contentType" => type}) when is_binary(text), do: if(String.downcase(type || "") == "html", do: plain(text), else: text)
  defp note(_), do: nil

  @doc "A note written as HTML, as plain text: a line for each paragraph, break and list item."
  def plain(html) do
    html
    |> String.replace(~r/<(style|script|head)\b.*?<\/\1\s*>/isu, "")
    |> String.replace(~r/<!--.*?-->/su, "")
    |> String.replace(~r/\s+/u, " ")
    |> String.replace(~r/<li\b[^>]*>/iu, "- ")
    |> String.replace(~r/<br\s*\/?>|<\/(p|div|li|h[1-6]|tr)\s*>/iu, "\n")
    |> String.replace(~r/<[^>]*>/u, "")
    |> String.replace(~r/&(#x?[0-9a-f]+|[a-z]+);/iu, &entity/1)
    |> String.split("\n")
    |> Enum.map_join("\n", &String.trim/1)
    |> String.replace(~r/\n{3,}/, "\n\n")
    |> String.trim()
  end

  @named %{"&amp;" => "&", "&lt;" => "<", "&gt;" => ">", "&quot;" => "\"", "&apos;" => "'", "&nbsp;" => " "}
  defp entity("&#" <> number = whole) do
    number = String.trim_trailing(number, ";")
    parsed = if String.starts_with?(number, ["x", "X"]), do: Integer.parse(String.slice(number, 1..-1//1), 16), else: Integer.parse(number)

    case parsed do
      {n, ""} when n in 0x20..0xD7FF or n in 0xE000..0x10FFFF -> <<n::utf8>>
      _ -> whole
    end
  end

  defp entity(name), do: @named[String.downcase(name)] || name
end
