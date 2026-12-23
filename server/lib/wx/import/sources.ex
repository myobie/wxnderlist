defmodule Wx.Import.Sources do
  @moduledoc """
  Importers from other apps, each turning its export into the common shape
  (`Wx.Import.Common`):

  - **Todoist**: the CSV a project exports (one file per project; the file
    name is the list). TYPE task/note, INDENT 2+ become checklist items of
    the task above, PRIORITY 4 (p1) stars, DATE is read like the add field
    ("every week", "tomorrow", "2026-12-01").
  - **Things**: the JSON of Things' URL scheme (`things:///json`): projects
    with to-dos, checklist items, notes, `when`/`deadline`, completed.
  - **TickTick**: the CSV backup (metadata lines, then a header row): List
    Name, Title, Content (checklist lines ▫/▪), Due Date, Repeat (RRULE),
    Priority 5 stars, Status 2 completed, parentId subtasks as checklists.
  - **Generic**: the common shape itself (the Mac sends Apple Reminders
    this way).
  """

  alias Wx.Import.Common

  @doc "Imports from a source. Files are `%{\"name\" => …, \"content\" => …}` (content is text)."
  def run(user, source, params) do
    case convert(source, params) do
      {:ok, data} -> Common.write(user, data)
      {:error, message} -> {:error, 422, %{error: "invalid", message: message}}
    end
  end

  def convert("generic", %{"lists" => _} = data), do: {:ok, data}
  def convert("todoist", params), do: with({:ok, files} <- files(params), do: {:ok, %{"lists" => Enum.map(files, &todoist/1)}})
  def convert("ticktick", params), do: with({:ok, files} <- files(params), do: ticktick(files))
  def convert("things", params), do: with({:ok, files} <- files(params), do: things(files))
  def convert(_, _), do: {:error, "That isn't something we can import."}

  defp files(%{"files" => files}) when is_list(files) and files != [], do: {:ok, files}
  defp files(%{"content" => _} = file), do: {:ok, [file]}
  defp files(_), do: {:error, "Choose the exported file first."}

  # ── Todoist ─────────────────────────────────────────────────────────────

  def todoist(%{"content" => content} = file) do
    rows = content |> Common.csv() |> Common.csv_maps()
    title = (file["name"] || "Todoist") |> Path.basename() |> Path.rootname() |> String.replace(~r/[_]+/, " ") |> String.trim()

    tasks =
      Enum.reduce(rows, [], fn row, tasks ->
        case {String.downcase(row["TYPE"] || ""), int(row["INDENT"]) || 1} do
          {"task", 1} ->
            [todoist_task(row) | tasks]

          {"task", _} ->
            update_last(tasks, fn t -> Map.update(t, "checklist", [{row["CONTENT"], false}], &(&1 ++ [{row["CONTENT"], false}])) end)

          {"note", _} ->
            update_last(tasks, fn t -> Map.update(t, "note", row["CONTENT"], &(&1 <> "\n\n" <> (row["CONTENT"] || ""))) end)

          _ ->
            tasks
        end
      end)
      |> Enum.reverse()

    %{"title" => title, "tasks" => tasks}
  end

  defp todoist_task(row) do
    date = String.trim(row["DATE"] || "")
    when_ = if date == "", do: %Wx.QuickAdd{}, else: Wx.QuickAdd.parse("x " <> date)

    %{
      "title" => row["CONTENT"] || "",
      "note" => row["DESCRIPTION"],
      "starred" => row["PRIORITY"] == "4",
      "due_date" => when_.due_date || Common.date(date),
      "recurrence_type" => when_.recurrence_type,
      "recurrence_interval" => when_.recurrence_interval
    }
  end

  defp update_last([], _fun), do: []
  defp update_last([last | rest], fun), do: [fun.(last) | rest]

  # ── TickTick ────────────────────────────────────────────────────────────

  def ticktick(files) do
    rows =
      Enum.flat_map(files, fn %{"content" => content} ->
        all = Common.csv(content)
        # Skip the metadata lines before the header row.
        header_at = Enum.find_index(all, fn row -> "Title" in row and "List Name" in row end)
        if header_at, do: Common.csv_maps(Enum.drop(all, header_at)), else: []
      end)

    if rows == [] do
      {:error, "That doesn't look like a TickTick backup."}
    else
      by_id = Map.new(rows, &{&1["taskId"], &1})
      {subtasks, top} = Enum.split_with(rows, &(&1["parentId"] not in [nil, ""] and Map.has_key?(by_id, &1["parentId"])))
      children = Enum.group_by(subtasks, & &1["parentId"])

      lists =
        top
        |> Enum.group_by(&(&1["List Name"] || "Inbox"))
        |> Enum.map(fn {name, tasks} ->
          tasks = Enum.sort_by(tasks, &(int(&1["Order"]) || 0))
          %{"title" => name, "tasks" => Enum.map(tasks, &ticktick_task(&1, children[&1["taskId"]] || []))}
        end)
        |> Enum.sort_by(&{&1["title"] != "Inbox", &1["title"]})

      {:ok, %{"lists" => lists}}
    end
  end

  defp ticktick_task(row, children) do
    content = row["Content"] || ""

    {note, checklist} =
      if String.upcase(row["Kind"] || "") == "CHECKLIST" or String.contains?(content, ["▫", "▪"]) do
        {lines, text} = content |> String.split("\n") |> Enum.split_with(&String.starts_with?(&1, ["▫", "▪"]))
        {Enum.join(text, "\n"), Enum.map(lines, &{String.trim(String.slice(&1, 1..-1//1)), String.starts_with?(&1, "▪")})}
      else
        {content, []}
      end

    rrule = row["Repeat"] || ""
    freq = Regex.run(~r/FREQ=(DAILY|WEEKLY|MONTHLY|YEARLY)/, rrule, capture: :all_but_first)
    interval = Regex.run(~r/INTERVAL=(\d+)/, rrule, capture: :all_but_first)

    %{
      "title" => row["Title"] || "",
      "note" => note,
      "checklist" => checklist ++ Enum.map(children, &{&1["Title"], &1["Status"] in ["1", "2"]}),
      "starred" => row["Priority"] == "5",
      "due_date" => Common.date(row["Due Date"]),
      "recurrence_type" => freq && %{"DAILY" => "day", "WEEKLY" => "week", "MONTHLY" => "month", "YEARLY" => "year"}[hd(freq)],
      "recurrence_interval" => interval && String.to_integer(hd(interval)),
      "completed" => row["Status"] in ["1", "2"],
      "completed_at" => row["Completed Time"]
    }
  end

  # ── Things ──────────────────────────────────────────────────────────────

  def things(files) do
    items =
      Enum.flat_map(files, fn %{"content" => content} ->
        case Jason.decode(content) do
          {:ok, list} when is_list(list) -> list
          {:ok, %{"items" => list}} when is_list(list) -> list
          _ -> []
        end
      end)

    if items == [] do
      {:error, "That doesn't look like Things JSON."}
    else
      {loose, projects} = Enum.split_with(items, &(&1["type"] == "to-do"))

      lists =
        Enum.map(projects, fn p ->
          a = p["attributes"] || %{}
          todos = Enum.filter(a["items"] || [], &(&1["type"] == "to-do"))
          %{"title" => a["title"] || "Things", "tasks" => Enum.map(todos, &things_task/1)}
        end)

      inbox = if loose == [], do: [], else: [%{"title" => "Inbox", "inbox" => true, "tasks" => Enum.map(loose, &things_task/1)}]
      {:ok, %{"lists" => inbox ++ lists}}
    end
  end

  defp things_task(%{"attributes" => a}) do
    checklist = for %{"attributes" => c} <- a["checklist-items"] || [], do: {c["title"], c["completed"] == true}
    tags = (a["tags"] || []) |> Enum.map(&("#" <> String.replace(&1, " ", "-"))) |> Enum.join(" ")
    title = Enum.join(Enum.reject([a["title"], tags], &(&1 in [nil, ""])), " ")

    %{
      "title" => title,
      "note" => a["notes"],
      "checklist" => checklist,
      "due_date" => Common.date(a["deadline"]) || things_when(a["when"]),
      "completed" => a["completed"] == true,
      "completed_at" => a["completion-date"]
    }
  end

  defp things_task(_), do: %{}

  defp things_when("today"), do: Date.to_iso8601(Date.utc_today())
  defp things_when("tomorrow"), do: Date.to_iso8601(Date.add(Date.utc_today(), 1))
  defp things_when(w), do: Common.date(w)

  defp int(n) when is_integer(n), do: n
  defp int(s) when is_binary(s), do: (case Integer.parse(String.trim(s)) do {n, _} -> n; _ -> nil end)
  defp int(_), do: nil
end
