defmodule Wx.OpenLists do
  @moduledoc """
  Lists open next to each other, left to right: never none, at most three, each once.
  The same rules as the Mac (WxCore's OpenLists, `fixtures/open_lists.json`).
  """

  @most 3

  @doc "The most lists open side by side."
  def most, do: @most

  @doc "The row from what an address or a client says: each once, no more than fit."
  def new([_ | _] = open), do: open |> Enum.uniq() |> Enum.take(@most)

  @doc "A plain click: just that one."
  def only(_open, place), do: [place]

  @doc "A Shift-click: opens it on the right (in the last place when the row is full), or closes it."
  def toggle(open, place) do
    if place in open, do: close(open, place), else: Enum.take(open, @most - 1) ++ [place]
  end

  @doc "Closes one. The last one open stays."
  def close([_] = open, _place), do: open
  def close(open, place), do: List.delete(open, place)

  @doc "Esc."
  def close_last(open), do: close(open, List.last(open))

  @doc """
  Which go first when they don't all fit, of `n` with the one at `active` in use: the furthest
  from it, and of two as far the one on the right (WxCore's OpenListsLayout).
  """
  def out_first(n, active), do: Enum.sort_by(Enum.to_list(0..(n - 1)) -- [active], &{-abs(&1 - active), -&1})

  @doc "Closes the ones that are gone, unless that's all of them."
  def keep(open, exists?) do
    case Enum.filter(open, exists?) do
      [] -> open
      left -> left
    end
  end
end
