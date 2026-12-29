defmodule Wx.TrashWords do
  @moduledoc "The Trash's words, the same on every client (fixtures/trash.json; WxCore's `TrashWords`)."

  def title, do: "Trash"

  @doc "Shown, automatic (when there's something in it) or hidden, as for a smart list."
  def setting, do: "smart_list.trash"

  @doc """
  What an open row says (without the days, which its title's line has): where it was, who deleted it, how long it stays.
  `by`: a name, "" for you, nil when it isn't known.
  """
  def about(kind, %{list: list, count: count, by: by, days_left: days}) do
    place =
      case {kind, count} do
        {"task", _} -> list
        {"list", nil} -> "List"
        {"list", 0} -> "Empty list"
        {"list", n} -> "List with #{things(n, "to-do")}"
        {"shared_folder", nil} -> "Folder"
        {"shared_folder", 0} -> "Empty folder"
        {"shared_folder", n} -> "Folder with #{things(n, "list")}"
      end

    [place, by && "Deleted by #{if by == "", do: "you", else: by}", left(days)] |> Enum.filter(& &1) |> Enum.join(" · ")
  end

  @doc "At the end of a row's one line: how long it stays."
  def left(days), do: days && "#{things(days, "day")} left"

  @doc "The last line under an unfolded list or folder that has more than is listed; nil when that's all."
  def more(count, listed), do: if((count || 0) > listed, do: "and #{count - listed} more")

  @doc "What Delete Now asks: `%{ask, message, button}`."
  def deleting(kind, title, count) do
    inside = if kind == "task", do: 0, else: count || 0
    thing = if kind == "shared_folder", do: "list", else: "to-do"

    goes =
      case inside do
        0 -> ""
        1 -> "Its #{thing} goes with it. "
        n -> "Its #{things(n, thing)} go with it. "
      end

    %{ask: "Delete “#{title}” for good?", message: goes <> "You can't undo this.", button: "Delete Now"}
  end

  @doc "What Empty Trash asks. `mine`: what I may delete for good; `others`: what stays, from lists I don't own."
  def emptying(mine, others) do
    stays = if others > 0, do: " What's from lists you don't own stays.", else: ""
    %{ask: "Empty the Trash?", message: "#{things(mine, "thing")} #{if mine == 1, do: "is", else: "are"} deleted for good. You can't undo this." <> stays, button: "Empty Trash"}
  end

  def nothing(days), do: "What you delete shows up here#{if days, do: " for #{things(days, "day")}"}, and you can put it back."

  defp things(n, thing), do: "#{n} #{thing}#{if n == 1, do: "", else: "s"}"
end
