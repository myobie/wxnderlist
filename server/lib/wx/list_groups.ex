defmodule Wx.ListGroups do
  @moduledoc """
  The lists as the sidebar has them, for choosing one ("Move to…", ⌘K's Move to and Add to): the
  Inbox first, then lists and folders in the sidebar's order. Lists outside folders that follow
  each other are one group with no folder. A folder with nothing to choose isn't there.
  fixtures/list_groups.json; WxCore's is `ListGroup`.
  """

  @doc "`[{folder | nil, [list]}]` from `Wx.Web.sidebar/1`. `without`: the id of a list that isn't a choice."
  def groups(sidebar, without \\ nil) do
    inbox = if sidebar.inbox, do: [{nil, [elem(sidebar.inbox, 0)]}], else: []

    items =
      Enum.map(sidebar.items, fn
        {:list, list, _open} -> {nil, [list]}
        {kind, folder, inside} when kind in [:private_folder, :shared_folder] -> {folder, Enum.map(inside, &elem(&1, 0))}
      end)

    (inbox ++ items)
    |> Enum.map(fn {folder, lists} -> {folder, Enum.reject(lists, &(&1.id == without))} end)
    |> Enum.reject(fn {_, lists} -> lists == [] end)
    |> Enum.reduce([], fn
      {nil, lists}, [{nil, before} | rest] -> [{nil, before ++ lists} | rest]
      group, out -> [group | out]
    end)
    |> Enum.reverse()
  end
end
