defmodule Wx.PagePreview do
  @moduledoc """
  How much is on a page, as its item's mark shows it (WxCore `PagePreview`; fixtures/page_preview.json).

  Four lines in the checkbox's colour in an 18 box, and over them, in the tertiary text colour (fg.tertiary): the title's
  line, always whole; then the next three fill from the left, one after another, with the page's
  length in characters (full at 50, 200 and 600). Each line is `{x, width}` or nil, in the box's units.
  """

  @widths [18, 18, 18, 13]
  @full [50, 200, 600]

  def widths, do: @widths

  @doc "Each of the four lines' bar, or nil where it's bare."
  def lines(plain_text, title) do
    count = length(plain_text, title)
    [first | rest] = @widths

    {filled, _} =
      Enum.zip(rest, @full)
      |> Enum.map_reduce(0, fn {width, stop}, start ->
        part = div(width * min(max(count - start, 0), stop - start), stop - start)
        {if(part > 0, do: {0, max(2, part)}), stop}
      end)

    [{0, first} | filled]
  end

  @doc "The page's length: the characters of its lines, trimmed, without a first line that's the title."
  def length(plain_text, title) do
    texts = (plain_text || "") |> String.split(~r/\R/) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    texts = if List.first(texts) == String.trim(title || ""), do: tl(texts), else: texts
    texts |> Enum.map(&String.length/1) |> Enum.sum()
  end
end
