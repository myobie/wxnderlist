defmodule Wx.GroupReorder do
  @moduledoc """
  Dragging a to-do within its group (Group by). A section's rows are a run of the view's own
  order (`Wx.Grouping` keeps it), so the to-do lands next to its neighbours in that section,
  whatever the other sections hold. WxCore has the same rules (GroupReorder), and both pass
  fixtures/group_reorder.json.
  """

  @doc """
  Views ordered by position: a list in the shared order or mine, Today and Tomorrow (by
  position across lists), and any smart list grouped by list (each section is one list).
  `smart`: the smart list's name; nil for a list, whose `sort` it is.
  """
  def allowed?(_smart, _sort, grouping) when grouping in [nil, "none"], do: false
  def allowed?(nil, sort, _grouping), do: sort in ~w(shared manual)
  def allowed?(smart, _sort, _grouping) when smart in ~w(today tomorrow), do: true
  def allowed?(smart, _sort, grouping), do: grouping == "list" and smart != "completed"

  @doc "Whether a to-do can be dragged to another group (`Wx.Grouping.change/5`): everywhere but Completed, which only looks back."
  def between?(smart), do: smart != "completed"

  @doc """
  Where the dragged to-dos land when dropped above index `above` of their section (`section`:
  its to-dos' ids as drawn; its length: the end): `{:before, id}` the first one there at or after
  the drop that isn't being dragged, else `{:after, id}` the last one above it; nil when the
  section holds only what's dragged.
  """
  def placement(section, dragged, above) do
    at = above |> max(0) |> min(length(section))
    {top, rest} = Enum.split(section, at)

    case Enum.find(rest, &(&1 not in dragged)) do
      nil -> top |> Enum.reverse() |> Enum.find(&(&1 not in dragged)) |> then(&(&1 && {:after, &1}))
      next -> {:before, next}
    end
  end
end
