defmodule Wx.Import.Common do
  @moduledoc """
  What every importer produces and how it's written. An import is a list of
  lists, each with to-dos:

      %{"lists" => [%{"title" => "Groceries", "inbox" => false, "tasks" => [
        %{"title" => "Milk", "starred" => true, "due_date" => "2026-12-01",
          "recurrence_type" => "week", "recurrence_interval" => 1,
          "recurrence_days" => [1, 3], "completed" => false, "note" => "…",
          "checklist" => [{"Oat", false}], "remind_at" => "2026-11-30T09:00:00Z",
          "links" => [%{"url" => "https://example.com", "title" => "Recipe"}]}]}]}

  An importer on the server can give a to-do files too, under the atom `:files`, which JSON from
  a client can't: `%{name: "Label.png", content_type: "image/png", fetch: fun}`, where
  `fun.(path)` puts the bytes at that path and answers `:ok`. They're fetched one at a time.
  `:files` can also be a function that gives the list (or `:unknown`), called when the to-do is made.

  This shape is also the "generic" import (the Mac sends Apple Reminders
  this way). Everything goes through the API router like any client, so it
  syncs as usual. A list marked "inbox" (or titled Inbox) goes into yours.
  """

  require Logger
  alias Wx.Api.Router

  @types ~w(day week month year)

  @doc """
  Writes an import. Returns how many came in, and how many to-dos (or their notes and
  subtasks) didn't (`skipped`): an account has its limits (docs/limits.md). Files that didn't
  are in `files_skipped`, by name. `progress` is called with the counts after each to-do.
  """
  def write(user, data, progress \\ fn _ -> :ok end)

  def write(user, %{"lists" => lists}, progress) when is_list(lists) do
    inbox = Wx.Repo.get_by!(Wx.List, created_by_id: user.id, is_inbox: true)
    now = DateTime.utc_now()

    counts =
      for list <- lists, is_map(list), reduce: %{lists: 0, tasks: 0, notes: 0, reminders: 0, links: 0, files: 0, files_skipped: [], skipped: 0} do
        acc ->
          title = list["title"] |> to_string() |> String.trim()
          into_inbox? = list["inbox"] == true or String.downcase(title) == "inbox" or title == ""
          tasks = list["tasks"] |> List.wrap() |> Enum.filter(&is_map/1)

          case if(into_inbox?, do: {:ok, inbox.id}, else: new_list(user, title)) do
            {:ok, list_id} ->
              acc = if into_inbox?, do: acc, else: count(acc, :lists)

              Enum.reduce(tasks, acc, fn t, acc ->
                acc = try_task(user, list_id, t, now, acc)
                progress.(acc)
                acc
              end)

            :error ->
              count(acc, :skipped, length(tasks))
          end
      end

    {:ok, Map.update!(counts, :files_skipped, &Enum.reverse/1)}
  end

  def write(_user, _, _), do: {:error, 422, %{error: "invalid", message: "Nothing to import."}}

  defp count(acc, key, n \\ 1), do: Map.update!(acc, key, &(&1 + n))

  defp new_list(user, title) do
    case Router.call("POST", "lists", %{"id" => Wx.UUIDv7.generate(), "title" => String.slice(title, 0, 255)}, user) do
      {:ok, %{object: list}} -> {:ok, list.id}
      _ -> :error
    end
  end

  # One to-do we can't make sense of doesn't stop the rest. Logged without its words.
  defp try_task(user, list_id, t, now, acc) do
    write_task(user, list_id, printable(t), now, acc)
  rescue
    error ->
      Logger.error("Import: a to-do couldn't be added: #{inspect(error.__struct__)} at #{Exception.format_stacktrace_entry(hd(__STACKTRACE__ |> Enum.map(&without_values/1)))}")
      count(acc, :skipped)
  end

  defp without_values({m, f, args, at}) when is_list(args), do: {m, f, length(args), at}
  defp without_values(entry), do: entry

  # Postgres stores no zero character.
  defp printable(text) when is_binary(text), do: String.replace(text, <<0>>, "")
  defp printable(list) when is_list(list), do: Enum.map(list, &printable/1)
  defp printable(map) when is_map(map) and not is_struct(map), do: Map.new(map, fn {k, v} -> {k, printable(v)} end)
  defp printable({title, done}), do: {printable(title), done}
  defp printable(other), do: other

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
      |> add_links(user, id, t["links"])
      |> remind(user, id, t, now)
      |> add_files(user, id, t[:files])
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

  defp add_links(acc, user, task_id, links) do
    for %{"url" => url} = link when is_binary(url) <- List.wrap(links), reduce: acc do
      acc ->
        title = link["title"] |> clean() |> String.slice(0, 255)

        case Wx.AgentWork.add_link(user, task_id, String.trim(url), if(title != "", do: title)) do
          {:ok, _} -> count(acc, :links)
          _ -> count(acc, :skipped)
        end
    end
  end

  # As a backup's files come back (Wx.Backup): made, stored, then ready. One that can't be
  # fetched, or is over a limit, is left out by name, and its row goes.
  defp add_files(acc, user, task_id, files) when is_function(files, 0), do: add_files(acc, user, task_id, files.())
  defp add_files(acc, _user, _task_id, :unknown), do: Map.update!(acc, :files_skipped, &["A to-do's files" | &1])
  defp add_files(acc, user, task_id, files), do: files |> List.wrap() |> Enum.reduce(acc, &add_file(user, task_id, &1, &2))

  defp add_file(user, task_id, %{name: name, fetch: fetch} = file, acc) do
    path = Path.join(System.tmp_dir!(), "wx-import-#{Wx.UUIDv7.generate()}")
    type = file[:content_type] || "application/octet-stream"

    try do
      with :ok <- fetch.(path),
           {:ok, %{size: size}} <- File.stat(path),
           {:ok, %{object: row}} <-
             Router.call("POST", "files", %{"id" => Wx.UUIDv7.generate(), "task_id" => task_id, "name" => name, "content_type" => type, "byte_size" => size}, user) do
        with :ok <- Wx.Storage.upload_from(storage_key(row.id), path, type),
             {:ok, _} <- Router.call("PUT", "files/#{row.id}", %{"revision" => row.revision, "state" => "ready"}, user) do
          count(acc, :files)
        else
          _ ->
            Router.call("DELETE", "files/#{row.id}", %{"revision" => row.revision}, user)
            Map.update!(acc, :files_skipped, &[name | &1])
        end
      else
        _ -> Map.update!(acc, :files_skipped, &[name | &1])
      end
    after
      File.rm(path)
    end
  end

  defp storage_key(file_id), do: Wx.Repo.get!(Wx.Attachment, file_id).storage_key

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
    do: %{"recurrence_type" => type, "recurrence_interval" => max(int(t["recurrence_interval"]) || 1, 1), "recurrence_days" => days(type, t["recurrence_days"])}

  defp recurrence(_), do: %{}

  # Weekdays, 1 (Monday) to 7 (Sunday), of a weekly repeat; anything else is as if none were given.
  defp days("week", days) when is_list(days) and days != [], do: if(Enum.all?(days, &(&1 in 1..7)), do: days)
  defp days(_, _), do: nil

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

  @doc "A small RFC 4180 CSV reader: quoted fields, doubled quotes, newlines inside quotes. Read byte by byte: what separates fields is never part of another character in UTF-8."
  def csv(text) do
    text
    |> String.replace_prefix("﻿", "")
    |> String.replace("\r\n", "\n")
    |> parse_csv([], [], "", false)
  end

  defp parse_csv("", rows, row, field, _q), do: finish(rows, row, field)
  defp parse_csv(<<?", ?", rest::binary>>, rows, row, field, true), do: parse_csv(rest, rows, row, <<field::binary, ?">>, true)
  defp parse_csv(<<?", rest::binary>>, rows, row, field, true), do: parse_csv(rest, rows, row, field, false)
  defp parse_csv(<<?", rest::binary>>, rows, row, "", false), do: parse_csv(rest, rows, row, "", true)
  defp parse_csv(<<c, rest::binary>>, rows, row, field, true), do: parse_csv(rest, rows, row, <<field::binary, c>>, true)
  defp parse_csv(<<?,, rest::binary>>, rows, row, field, false), do: parse_csv(rest, rows, [field | row], "", false)
  defp parse_csv(<<?\n, rest::binary>>, rows, row, field, false), do: parse_csv(rest, [Enum.reverse([field | row]) | rows], [], "", false)
  defp parse_csv(<<c, rest::binary>>, rows, row, field, false), do: parse_csv(rest, rows, row, <<field::binary, c>>, false)

  defp finish(rows, [], ""), do: rows |> Enum.reverse() |> Enum.reject(&(&1 == [""]))
  defp finish(rows, row, field), do: finish([Enum.reverse([field | row]) | rows], [], "")

  @doc "CSV rows as maps keyed by the header row."
  def csv_maps([header | rows]) do
    keys = Enum.map(header, &String.trim/1)
    Enum.map(rows, fn row -> keys |> Enum.zip(row ++ List.duplicate("", max(length(keys) - length(row), 0))) |> Map.new() end)
  end

  def csv_maps([]), do: []
end
