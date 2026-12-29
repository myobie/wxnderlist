defmodule Wx.Toast do
  @moduledoc """
  The small message at the bottom: its words, and how long it stays. The same rules as
  WxCore's `Toast` (fixtures/toast.json).
  """

  @short 24

  @doc "The button's words: how many it takes back, when it's more than one."
  def undo(1), do: "Undo"
  def undo(count), do: "Undo #{count}"

  @doc "The whole sentence, for screen readers: \"Completed “Buy milk”\", or how many."
  def sentence(verb, [title]), do: "#{verb} “#{title}”"
  def sentence(verb, titles), do: "#{verb} #{length(titles)} to-dos"

  @doc "What's drawn after a move: where the to-dos went (the list's name)."
  def moved(name), do: "Moved to #{name}"

  @doc "How many seconds it stays. What's done is said briefly when it's short."
  def seconds(kind, _words) when kind in [:undo, :moved], do: 6
  def seconds(:problem, _words), do: 8
  def seconds(:done, words), do: if(String.length(words) <= @short, do: 2, else: 6)
end
