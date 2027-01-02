defmodule Wx.LinkedText do
  @moduledoc """
  To-dos in a comment or a message by their titles: a to-do's bare address (wx://task/…) is drawn as its title,
  if the reader can see it, and "@" offers the list's to-dos. The same as WxCore's `LinkedText.titleLinks` and
  `Mention.taskOffers` (fixtures/linked_text.json); writing them is assets/js/linked_text.js.
  """

  alias Wx.{CommentText, TaskLink}

  @doc "The ids of the to-dos whose addresses are in these texts."
  def ids(texts) do
    for(text <- texts, text, [_, id] <- Regex.scan(~r"://task/([0-9a-f-]{36})"i, text), do: String.downcase(id)) |> Enum.uniq()
  end

  @doc "`Wx.CommentText.spans/1` with the to-dos in `titles` (by id) by their titles."
  def spans(text, titles), do: text |> CommentText.spans() |> title(titles, [])

  @doc "What shows, without the marks, on one line."
  def line(text, titles), do: text |> spans(titles) |> Enum.map_join(& &1.text) |> one_line()

  defp title([%{link: link, text: link} = span | rest], titles, done) do
    before = with([%{text: text} | _] <- done, do: text, else: (_ -> ""))
    # Written as <wx://task/…>.
    boxed = String.ends_with?(before, "<") and String.ends_with?(link, ">")
    link = if boxed, do: String.slice(link, 0..-2//1), else: link
    title = with("" <> title <- ours(link) && titles[TaskLink.id(link)], do: one_line(title), else: (_ -> ""))

    # (Not the address of a link that's being written: "[car](wx://…".)
    if title == "" or String.ends_with?(before, "]("),
      do: title(rest, titles, [span | done]),
      else: title(rest, titles, [%{span | text: title, link: TaskLink.link(TaskLink.id(link))} | without(done, title, boxed)])
  end

  defp title([span | rest], titles, done), do: title(rest, titles, [span | done])
  defp title([], _titles, done), do: Enum.reverse(done)

  # Copied together, to-dos are "Title — address": those are the title once.
  defp without([%{text: text} = span | done], title, boxed) do
    text = if boxed, do: String.slice(text, 0..-2//1), else: text

    case if(span[:link], do: text, else: String.replace_suffix(text, title <> " — ", "")) do
      "" -> done
      left -> [%{span | text: left} | done]
    end
  end

  defp without([], _title, _boxed), do: []

  # (A web address stays an address.)
  defp ours(link), do: link |> String.downcase() |> String.starts_with?(["wx://", "wxnderlist://"])

  defp one_line(text), do: text |> String.split(~r/\R/u, trim: true) |> Enum.join(" ") |> String.trim()

  @doc """
  The to-dos "@…" could be, by a word of their title that starts with what's typed (at most `most` indexes): ones
  the title itself starts with first. None before a letter is typed, nor after a person's whole name (`names`).
  """
  def offers(query, titles, names, most \\ 5) do
    q = String.downcase(query)

    if String.match?(q, ~r/\A\S/u) and not past_name?(q, names) do
      found = for {title, i} <- Enum.with_index(titles), t = String.downcase(title), rank = rank(t, q), do: {rank, i}
      found |> Enum.sort() |> Enum.take(most) |> Enum.map(&elem(&1, 1))
    else
      []
    end
  end

  defp rank(title, q) do
    cond do
      String.starts_with?(title, q) -> 0
      # (What follows the word goes on as it was typed.)
      String.match?(title, Regex.compile!("[^\\p{L}\\p{N}]" <> Regex.escape(q), "u")) -> 1
      true -> nil
    end
  end

  defp past_name?(q, names) do
    Enum.any?(names, fn name ->
      n = String.downcase(name)
      n != "" and String.starts_with?(q, n) and String.length(q) > String.length(n) and not String.match?(String.replace_prefix(q, n, ""), ~r/\A[\p{L}\p{N}]/u)
    end)
  end
end
