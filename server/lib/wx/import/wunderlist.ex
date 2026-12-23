defmodule Wx.Import.Wunderlist do
  @moduledoc """
  Imports a Wunderlist backup (the JSON from Wunderlist's "Create backup":
  `{"data": {"lists", "tasks", "subtasks", "notes", "reminders",
  "task_positions"}}`), as the person importing.

  - Each list becomes a new list (the Wunderlist inbox goes into your Inbox).
  - To-dos keep title, star, due date, repeat, completion and order.
  - Notes come back as writing on the to-do's page; subtasks come back as
    subtasks, in order (drawn after the writing).
  - Future reminders come back as reminders.

  Everything is written through the same API as any client, so it syncs to
  your devices as usual. Wunderlist ids aren't reused; importing twice makes
  two copies.
  """

  alias Wx.Import.Common

  def run(user, %{"data" => data}) when is_map(data), do: run(user, data)

  def run(user, %{"lists" => lists, "tasks" => tasks} = data) when is_list(lists) and is_list(tasks),
    do: Common.write(user, convert(data))

  def run(_user, _), do: {:error, 422, %{error: "invalid", message: "That doesn't look like a Wunderlist backup."}}

  @doc "A backup in the shape every importer produces (`Wx.Import.Common`)."
  def convert(%{"lists" => lists, "tasks" => tasks} = data) do
    by_list = Enum.group_by(tasks, & &1["list_id"])
    positions = Map.new(data["task_positions"] || [], &{&1["list_id"], &1["values"] || []})

    extras = %{
      notes: Enum.group_by(data["notes"] || [], & &1["task_id"], & &1["content"]),
      subtasks: Enum.group_by(data["subtasks"] || [], & &1["task_id"]),
      reminders: Map.new(data["reminders"] || [], &{&1["task_id"], &1["date"]})
    }

    lists =
      for list <- lists do
        %{
          "title" => list["title"] || "Untitled",
          "inbox" => list["list_type"] == "inbox" or list["title"] == "inbox",
          "tasks" => for(t <- ordered(by_list[list["id"]] || [], positions[list["id"]] || []), do: task(t, extras))
        }
      end

    %{"lists" => lists}
  end

  # Wunderlist's saved order first, then the rest oldest first.
  defp ordered(tasks, order) do
    rank = order |> Enum.with_index() |> Map.new()
    Enum.sort_by(tasks, &{Map.get(rank, &1["id"], length(order)), &1["created_at"] || "", to_string(&1["id"])})
  end

  defp task(t, extras) do
    subtasks = Enum.sort_by(extras.subtasks[t["id"]] || [], &{&1["created_at"] || "", to_string(&1["id"])})

    t
    |> Map.take(~w(title starred due_date completed completed_at recurrence_type))
    |> Map.merge(%{
      "recurrence_interval" => t["recurrence_count"],
      "note" => (extras.notes[t["id"]] || []) |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join("\n\n"),
      "checklist" => subtasks,
      "remind_at" => extras.reminders[t["id"]]
    })
  end
end
