defmodule Wx.Import.Common do
  @moduledoc """
  What every importer produces and how it's written. An import is a list of
  lists, each with to-dos:

      %{"lists" => [%{"title" => "Groceries", "inbox" => false, "tasks" => [
        %{"title" => "Milk", "starred" => true, "due_date" => "2026-12-01",
          "recurrence_type" => "week", "recurrence_interval" => 1,
          "completed" => false, "note" => "…", "checklist" => [{"Oat", false}],
          "remind_at" => "2026-11-30T09:00:00Z"}]}]}

  This shape is also the "generic" import (the Mac sends Apple Reminders
  this way). Everything goes through the API router like any client, so it
  syncs as usual. A list marked "inbox" (or titled Inbox) goes into yours.
  """

  alias Wx.Api.Router

  @types ~w(day week month year)

  @doc """
  Writes an import. Returns how many came in, and how many to-dos (or their notes and
  subtasks) didn't (`skipped`): an account has its limits (docs/limits.md).
  """
  def write(user, %{"lists" => lists}) when is_list(lists) do
    inbox = Wx.Repo.get_by!(Wx.List, created_by_id: user.id, is_inbox: true)
    now = DateTime.utc_now()

    counts =
      for list <- lists, is_map(list), reduce: %{lists: 0, tasks: 0, notes: 0, reminders: 0, skipped: 0} do
        acc ->
          title = list["title"] |> to_string() |> String.trim()
          into_inbox? = list["inbox"] == true or String.downcase(title) == "inbox" or title == ""
          tasks = list["tasks"] |> List.wrap() |> Enum.filter(&is_map/1)

          case if(into_inbox?, do: {:ok, inbox.id}, else: new_list(user, title)) do
            {:ok, list_id} ->
              acc = if into_inbox?, do: acc, else: count(acc, :lists)
              Enum.reduce(tasks, acc, &write_task(user, list_id, &1, now, &2))

            :error ->
              count(acc, :skipped, length(tasks))
          end
      end

    {:ok, counts}
  end

  def write(_user, _), do: {:error, 422, %{error: "invalid", message: "Nothing to import."}}

  defp count(acc, key, n \\ 1), do: Map.update!(acc, key, &(&1 + n))

  defp new_list(user, title) do
    case Router.call("POST", "lists", %{"id" => Wx.UUIDv7.generate(), "title" => String.slice(title, 0, 255)}, user) do
      {:ok, %{object: list}} -> {:ok, list.id}
      _ -> :error
    end
  end

  defp write_task(user, list_id, t, now, acc) do
    {title, rest} = t["title"] |> to_string() |> String.trim() |> Wx.Task.split_title()
    id = Wx.UUIDv7.generate()

    completed = t["completed"] == true

    # Completed, it's made completed (on the day it was, when the source says), and without its
    # repeat, as a backup restores it: completing it here would make its next occurrence.
    params =
      %{"id" => id, "list_id" => list_id, "title" => title, "starred" => t["starred"] == true}
      |> put_if("due_date", date(t["due_date"]))
      |> Map.merge(if completed, do: %{"completed" => true}, else: recurrence(t))
      |> then(&if(completed and completed_at(t["completed_at"]), do: Map.put(&1, :completed_at, completed_at(t["completed_at"])), else: &1))

    with false <- title == "",
         {:ok, _} <- Router.call("POST", "tasks", params, user) do
      Wx.Pages.write_at_start(user, id, rest)

      acc
      |> count(:tasks)
      |> add_note(user, id, note_text(t["note"]))
      |> add_subtasks(user, id, t["checklist"])
      |> remind(user, id, t, now)
    else
      true -> acc
      _ -> count(acc, :skipped)
    end
  end

  @doc """
  When a source says a to-do was completed: an ISO 8601 time (an offset like +0000 too), or a
  day (its noon, UTC). Nil when it doesn't say, or says something else.
  """
  def completed_at(value) when is_binary(value) do
    value = String.trim(value)
    fixed = Regex.replace(~r/([+-]\d{2})(\d{2})$/, value, "\\1:\\2")

    case DateTime.from_iso8601(fixed) do
      {:ok, at, _} ->
        at

      _ ->
        case Date.from_iso8601(String.slice(value, 0, 10)) do
          {:ok, day} when byte_size(value) == 10 -> DateTime.new!(day, ~T[12:00:00], "Etc/UTC")
          _ -> nil
        end
    end
  end

  def completed_at(_), do: nil

  # A source's note goes on the to-do's page as a text block (its subtasks, added after, draw below it).
  defp add_note(acc, _user, _task_id, ""), do: acc

  defp add_note(acc, user, task_id, text) do
    case Wx.Pages.create(user, task_id, [Wx.PageBlocks.text_block(text)]) do
      {:ok, _} -> count(acc, :notes)
      _ -> count(acc, :skipped)
    end
  end

  # Checklist items (or another app's subtasks) become subtasks, in order: `{title, done}`,
  # `[title, done]`, `%{"title", "completed"}` or a title.
  defp add_subtasks(acc, user, task_id, items) do
    items
    |> List.wrap()
    |> Enum.map(&item/1)
    |> Enum.reject(fn {title, _} -> title == "" end)
    |> Enum.reduce({acc, nil}, fn {title, done}, {acc, last} ->
      position = Wx.FractionalIndex.key_between!(last, nil)

      case Router.call("POST", "subtasks", %{"id" => Wx.UUIDv7.generate(), "task_id" => task_id, "title" => String.slice(title, 0, 1000),
             "completed" => done, "position" => position}, user) do
        {:ok, _} -> {acc, position}
        _ -> {count(acc, :skipped), last}
      end
    end)
    |> elem(0)
  end

  # Only a reminder still to come, on an open to-do.
  defp remind(acc, user, task_id, t, now) do
    with at when is_binary(at) <- t["remind_at"],
         {:ok, dt, _} <- DateTime.from_iso8601(at),
         :gt <- DateTime.compare(dt, now),
         false <- t["completed"] == true,
         {:ok, _} <- Router.call("POST", "reminders", %{"id" => Wx.UUIDv7.generate(), "task_id" => task_id, "remind_at" => DateTime.to_iso8601(dt)}, user) do
      count(acc, :reminders)
    else
      _ -> acc
    end
  end

  defp item({t, d}), do: {clean(t), d == true}
  defp item([t, d]), do: {clean(t), d == true}
  defp item(%{"title" => t} = m), do: {clean(t), m["completed"] == true}
  defp item(t), do: {clean(t), false}
  defp clean(t), do: t |> to_string() |> String.replace("\n", " ") |> String.trim()

  defp note_text(text), do: (text || "") |> to_string() |> String.replace("\r\n", "\n") |> String.trim()

  defp recurrence(%{"recurrence_type" => type} = t) when type in @types,
    do: %{"recurrence_type" => type, "recurrence_interval" => max(int(t["recurrence_interval"]) || 1, 1)}

  defp recurrence(_), do: %{}

  defp int(n) when is_integer(n), do: n
  defp int(s) when is_binary(s), do: (case Integer.parse(s) do {n, _} -> n; _ -> nil end)
  defp int(_), do: nil

  @doc "YYYY-MM-DD from a date or a timestamp, or nil."
  def date(nil), do: nil
  def date(""), do: nil

  def date(s) when is_binary(s) do
    case Date.from_iso8601(String.slice(s, 0, 10)) do
      {:ok, d} -> Date.to_iso8601(d)
      _ -> nil
    end
  end

  def date(_), do: nil

  defp put_if(map, _key, nil), do: map
  defp put_if(map, key, value), do: Map.put(map, key, value)

  @doc "A small RFC 4180 CSV reader: quoted fields, doubled quotes, newlines inside quotes."
  def csv(text) do
    text
    |> String.replace_prefix("﻿", "")
    |> String.replace("\r\n", "\n")
    |> String.graphemes()
    |> parse_csv([], [], "", false)
  end

  defp parse_csv([], rows, row, field, _q), do: finish(rows, row, field)
  defp parse_csv(["\"", "\"" | rest], rows, row, field, true), do: parse_csv(rest, rows, row, field <> "\"", true)
  defp parse_csv(["\"" | rest], rows, row, field, true), do: parse_csv(rest, rows, row, field, false)
  defp parse_csv(["\"" | rest], rows, row, "", false), do: parse_csv(rest, rows, row, "", true)
  defp parse_csv([c | rest], rows, row, field, true), do: parse_csv(rest, rows, row, field <> c, true)
  defp parse_csv(["," | rest], rows, row, field, false), do: parse_csv(rest, rows, [field | row], "", false)
  defp parse_csv(["\n" | rest], rows, row, field, false), do: parse_csv(rest, [Enum.reverse([field | row]) | rows], [], "", false)
  defp parse_csv([c | rest], rows, row, field, false), do: parse_csv(rest, rows, row, field <> c, false)

  defp finish(rows, [], ""), do: rows |> Enum.reverse() |> Enum.reject(&(&1 == [""]))
  defp finish(rows, row, field), do: finish([Enum.reverse([field | row]) | rows], [], "")

  @doc "CSV rows as maps keyed by the header row."
  def csv_maps([header | rows]) do
    keys = Enum.map(header, &String.trim/1)
    Enum.map(rows, fn row -> keys |> Enum.zip(row ++ List.duplicate("", max(length(keys) - length(row), 0))) |> Map.new() end)
  end

  def csv_maps([]), do: []
end
