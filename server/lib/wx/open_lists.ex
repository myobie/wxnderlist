defmodule Wx.OpenLists do
  @moduledoc """
  Lists open next to each other, left to right: never none, at most twelve, each once.
  The same rules as the Mac (WxCore's OpenLists, `fixtures/open_lists.json`).
  """

  @most 12

  @doc "The most lists open side by side."
  def most, do: @most

  @doc "The row from what an address or a client says: each once, no more than there may be."
  def new([_ | _] = open), do: open |> Enum.uniq() |> Enum.take(@most)

  @doc "A plain click: just that one."
  def only(_open, place), do: [place]

  @doc "An Option click on a folder: its lists, as many as there may be. A folder without any changes nothing."
  def all(open, []), do: open
  def all(_open, places), do: new(places)

  @doc "Option-Return in the command bar: opens it beside the others. One that's open stays where it is."
  def beside(open, place), do: if(place in open, do: open, else: toggle(open, place))

  @doc "A Shift-click: opens it on the right (in the last place when the row is full), or closes it."
  def toggle(open, place) do
    if place in open, do: close(open, place), else: Enum.take(open, @most - 1) ++ [place]
  end

  @doc "Closes one. The last one open stays."
  def close([_] = open, _place), do: open
  def close(open, place), do: List.delete(open, place)

  @doc "Esc."
  def close_last(open), do: close(open, List.last(open))

  @doc "Closes the ones that are gone, unless that's all of them."
  def keep(open, exists?) do
    case Enum.filter(open, exists?) do
      [] -> open
      left -> left
    end
  end
end
