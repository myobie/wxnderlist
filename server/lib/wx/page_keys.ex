defmodule Wx.PageKeys do
  @moduledoc """
  A selection on a to-do's page that takes in more than one block, on the web
  (assets/js/page_select.js): deleting it, typing over it, and what it copies.
  The same rules as WxCore's `PageKeys.deleting(from:to:)` and `PageFlat`
  (replace, slice, markdown); both pass the selection cases in
  fixtures/pages.json `keys` (those with `‖`) and fixtures/page_selection.json.

  The page is a list of lines, one per thing drawn (`lines/2`): each line of a
  text block's writing, each subtask (its title), divider, link and file. A
  line is `%{block, kind, style, ref, text, marks, done}`; a caret is
  `{line, offset}`, the offset in UTF-16 code units (as the browser counts),
  0 or 1 on a divider, link or file (before or after it). Marks are
  `{name, start, end}` in Unicode scalars from the line's start.
  """

  alias Wx.PageBlocks

  @objects ~w(divider link file note)

  @doc "A line of the page."
  def line(block, kind, opts \\ []) do
    %{
      block: block,
      kind: kind,
      style: if(kind == "text", do: opts[:style]),
      ref: opts[:ref],
      text: opts[:text] || "",
      marks: if(kind == "text", do: normalized(opts[:marks] || []), else: []),
      done: kind == "subtask" and opts[:done] == true
    }
  end

  @doc """
  The page's lines, as it draws them (`Wx.PageBlocks.draw/2`): each line of
  writing, each subtask, divider, link and file a block places. Rows no
  block places aren't lines.
  """
  def lines(blocks, children) do
    Enum.flat_map(PageBlocks.draw(blocks, children), fn
      %{"kind" => "text"} = item ->
        marks = normalized(item["marks"] || [])

        {lines, _} =
          item["text"]
          |> String.split("\n")
          |> Enum.map_reduce(0, fn piece, start ->
            length = scalars(piece)
            mine = for {n, ms, me} <- marks, s = max(ms, start), e = min(me, start + length), e > s, do: {n, s - start, e - start}
            {line(item["block"], "text", text: piece, style: item["style"], marks: mine), start + length + 1}
          end)

        lines

      %{"kind" => "divider", "block" => block} ->
        [line(block, "divider")]

      %{"kind" => "subtask", "id" => id, "block" => block, "placed" => true} ->
        row = find_row(children, :subtasks, id)
        [line(block, "subtask", ref: id, text: get(row, :title) || "", done: get(row, :completed) == true)]

      %{"kind" => kind, "id" => id, "block" => block, "placed" => true} ->
        [line(block, kind, ref: id)]

      _ ->
        []
    end)
  end

  @doc "Writing (a paragraph or any style)."
  def writing?(%{kind: kind}), do: kind == "text"

  @doc "A divider, link or file: a block with no words of its own to type in."
  def object?(%{kind: kind}), do: kind in @objects

  @doc "A line's length: its text's in UTF-16, 1 for a divider, link or file."
  def line_length(line), do: if(object?(line), do: 1, else: u16(line.text))

  # ── Deleting ──

  @doc """
  Backspace or Delete on a selection from `a` to `b` (`a` before `b`), as
  WxCore's `PageKeys.deleting`: everything in it goes at once, the blocks
  with their rows. The writing before the selection and after it join (the
  first line's block). A subtask taken in from the very start of its title
  (when the selection goes on past it), or whose whole title is in it, goes;
  one only partly in it keeps the rest of its title.

  `{:changed, lines, caret}`; `:plain` when it's only writing (a text view
  deletes that as text) unless `writing: true`: then writing is deleted here
  too, the lines on either side joined in the first one's block (as
  `PageFlat.deleted`; on the web each text block is a field of its own).
  """
  def deleting(lines, {al, ao}, {bl, bo}, opts \\ []) do
    count = length(lines)

    cond do
      lines == [] or al < 0 or bl >= count or al > bl or (al == bl and bo <= ao) ->
        :plain

      Enum.all?(al..bl, &writing?(Enum.at(lines, &1))) ->
        if opts[:writing], do: delete_writing(lines, {al, ao}, {bl, bo}), else: :plain

      true ->
        first = Enum.at(lines, al)
        last = Enum.at(lines, bl)

        result =
          if al == bl do
            cond do
              object?(first) -> if ao == 0 and bo >= 1, do: {[], {al, 0}}
              true -> {[cut(first, min(ao, u16(first.text)), min(bo, u16(first.text)))], {al, ao}}
            end
          else
            h = head(first, ao)
            t = tail(last, bo)
            kept = if h && t && not object?(h) && writing?(t), do: [joined(h, t)], else: Enum.reject([h, t], &is_nil/1)

            caret =
              cond do
                h && object?(h) -> {al + 1, 0}
                h -> {al, u16(h.text)}
                true -> {al, 0}
              end

            {kept, caret}
          end

        case result do
          nil ->
            :plain

          {kept, caret} ->
            {before, rest} = Enum.split(lines, al)
            gone = Enum.take(rest, bl - al + 1)
            out = before ++ kept ++ Enum.drop(rest, bl - al + 1)
            # All of it went: the writing on both sides is one block, the first's.
            out = if kept == [] and Enum.any?(gone, &(not writing?(&1))), do: joining_around(al, out), else: out
            out = if out == [], do: [line(Wx.UUIDv7.generate(), "text")], else: out
            {:changed, out, clamped(caret, out)}
        end
    end
  end

  defp delete_writing(lines, {al, ao}, {bl, bo}) do
    first = Enum.at(lines, al)
    last = Enum.at(lines, bl)

    kept =
      if al == bl,
        do: cut(first, ao, min(bo, u16(first.text))),
        else: joined(cut(first, min(ao, u16(first.text)), u16(first.text)), cut(last, 0, min(bo, u16(last.text))))

    {before, rest} = Enum.split(lines, al)
    out = before ++ [kept] ++ Enum.drop(rest, bl - al + 1)
    {:changed, out, clamped({al, ao}, out)}
  end

  # The first line of a selection, the part before it.
  defp head(line, at) do
    cond do
      object?(line) -> if at >= 1, do: line
      # A subtask taken in from its very start goes, row and all.
      line.kind == "subtask" and at == 0 -> nil
      true -> cut(line, min(at, u16(line.text)), u16(line.text))
    end
  end

  # The last line of a selection, the part after it.
  defp tail(line, at) do
    cond do
      object?(line) -> if at == 0, do: line
      # A subtask's whole title taken in: it goes too.
      line.kind == "subtask" and at > 0 and at >= u16(line.text) -> nil
      true -> cut(line, 0, min(at, u16(line.text)))
    end
  end

  @doc "The caret in range: a line there is, an offset in it."
  def clamped(_caret, []), do: {0, 0}

  def clamped({l, o}, lines) do
    l = l |> max(0) |> min(length(lines) - 1)
    {l, o |> max(0) |> min(Enum.at(lines, l) |> text_length())}
  end

  defp text_length(line), do: if(object?(line), do: 0, else: u16(line.text))

  # After a line that wasn't writing went from before `i`: writing on both
  # sides of the gap that's two blocks is one, the first's.
  defp joining_around(i, lines) when i <= 0, do: lines

  defp joining_around(i, lines) do
    above = Enum.at(lines, i - 1)
    below = Enum.at(lines, i)

    if below && writing?(above) && writing?(below) && above.block != below.block do
      from = below.block

      lines
      |> Enum.with_index()
      |> Enum.map(fn {l, k} -> if k >= i and l.block == from, do: %{l | block: above.block, style: above.style}, else: l end)
    else
      lines
    end
  end

  # `b` joined onto the end of `a`: `a`'s block and look, `b`'s marks moved with its words.
  # (An item's level isn't part of its words.)
  defp joined(a, b) do
    b = if writing?(b), do: cut(b, 0, Wx.PageBlocks.level(b.text, b.style)), else: b
    offset = scalars(a.text)
    marks = if writing?(a) and writing?(b), do: normalized(a.marks ++ Enum.map(b.marks, fn {n, s, e} -> {n, s + offset, e + offset} end)), else: a.marks
    %{a | text: a.text <> b.text, marks: marks}
  end

  # The line without the UTF-16 range `from..to`, its marks moved with the words.
  defp cut(line, from, to) when to <= from, do: line

  defp cut(line, from, to) do
    {before, rest} = split_u16(line.text, from)
    {gone, after_} = split_u16(rest, to - from)
    s = scalars(before)
    e = s + scalars(gone)
    shift = fn x -> if(x <= s, do: x, else: if(x <= e, do: s, else: x - (e - s))) end
    %{line | text: before <> after_, marks: normalized(for {n, ms, me} <- line.marks, do: {n, shift.(ms), shift.(me)})}
  end

  # ── Typing over a selection ──

  @doc """
  What replacing the selection from `a` to `b` with `text` makes of the page
  (`PageFlat.replace`, the plain part): the selection goes (`deleting/4`,
  writing too), then `text` goes in at the caret as a text field types it: a
  character, words, or lines (each a line of the same block; Return is
  "\\n"). On a subtask's title only its first line goes in; on a divider,
  link or file nothing does. `{lines, caret}`.
  """
  def replace(lines, a, b, text) do
    {lines, caret} =
      case deleting(lines, a, b, writing: true) do
        {:changed, lines, caret} -> {lines, caret}
        :plain -> {lines, clamped(a, lines)}
      end

    insert(lines, caret, text)
  end

  @doc "`text` typed at the caret, as a text field types it (see `replace/4`)."
  def insert(lines, caret, ""), do: {lines, caret}

  def insert(lines, {l, o} = caret, text) do
    line = Enum.at(lines, l)
    text = String.replace(text, ~r/\r\n?/, "\n")

    cond do
      line == nil or object?(line) ->
        {lines, caret}

      line.kind == "subtask" ->
        words = text |> String.split("\n") |> hd()
        {List.replace_at(lines, l, put_in_text(line, o, words)), {l, o + u16(words)}}

      true ->
        # Return in an item under another: the next is as deep.
        level = if text == "\n", do: Wx.PageBlocks.level(line.text, line.style), else: 0
        text = text <> String.duplicate("\t", level)
        [first | more] = String.split(text, "\n")
        {before, after_} = split_line(line, max(o, level))

        case more do
          [] ->
            {List.replace_at(lines, l, put_in_text(line, o, first)), {l, o + u16(first)}}

          _ ->
            last = List.last(more)
            middle = more |> Enum.drop(-1) |> Enum.map(&%{line | text: &1, marks: []})
            new = [put_in_text(before, u16(before.text), first)] ++ middle ++ [put_in_text(after_, 0, last)]
            {List.flatten([Enum.take(lines, l), new, Enum.drop(lines, l + 1)]), {l + length(more), u16(last)}}
        end
    end
  end

  # Words put in a line at `at` (UTF-16); its marks after them move on, and don't grow.
  defp put_in_text(line, at, words) do
    {before, after_} = split_u16(line.text, at)
    s = scalars(before)
    n = scalars(words)
    marks = for {name, ms, me} <- line.marks, do: {name, if(ms >= s, do: ms + n, else: ms), if(me > s, do: me + n, else: me)}
    %{line | text: before <> words <> after_, marks: normalized(marks)}
  end

  # A line split at `at`: the first part keeps it, the second is a line of the same block.
  defp split_line(line, at) do
    {cut(line, at, u16(line.text)), cut(line, 0, at)}
  end

  # ── Copying ──

  @doc """
  The lines a selection from `a` to `b` takes in (`PageFlat.slice`): writing
  and subtask titles cut to it (a subtask only partly in it is its words, as
  writing), the dividers, links and files wholly in it. A line it only
  touches at its edge (from the end of one, to the start of the next) isn't in it.
  """
  def slice(lines, {al, ao}, {bl, bo}) do
    if lines == [] or al > bl or (al == bl and bo <= ao) do
      []
    else
      for i <- al..bl, line = Enum.at(lines, i), piece = slice_line(line, i, {al, ao}, {bl, bo}), do: piece
    end
  end

  defp slice_line(line, i, {al, ao}, {bl, bo}) do
    start = if i == al, do: ao, else: 0
    stop = if i == bl, do: bo, else: line_length(line)

    cond do
      object?(line) ->
        if start == 0 and stop >= 1, do: line

      al != bl and ((i == al and start >= u16(line.text)) or (i == bl and stop == 0)) ->
        nil

      true ->
        whole = start == 0 and stop >= u16(line.text)
        cut = line |> cut(min(stop, u16(line.text)), u16(line.text)) |> cut(0, min(start, u16(line.text)))
        if line.kind == "subtask" and not whole, do: line(line.block, "text", text: cut.text), else: cut
    end
  end

  @doc """
  A selection as Markdown (`PageFlat.markdown`; as Copy Page as Markdown
  writes the whole page, `Wx.PageBlocks.markdown/2`): the slice's blocks,
  subtasks with their titles as the lines have them, and only the links and
  files it takes in.
  """
  def markdown(lines, a, b, children) do
    cut = slice(lines, a, b)
    refs = MapSet.new(for %{ref: ref} <- cut, is_binary(ref), do: String.downcase(ref))
    mine = fn key -> Enum.filter(get(children, key) || [], &MapSet.member?(refs, String.downcase(get(&1, :id)))) end

    subtasks = for %{kind: "subtask", ref: ref} = l <- cut, do: %{id: ref, title: l.text, completed: l.done, position: ""}
    PageBlocks.markdown(blocks(cut), %{subtasks: subtasks, files: mine.(:files), links: mine.(:links)})
  end

  # ── Carets ──

  @doc "Where an offset in a block's whole text (UTF-16) is among the lines; nil if no line is the block's."
  def caret(lines, block, offset) do
    case Enum.find_index(lines, &(&1.block == block)) do
      nil -> nil
      first -> walk(lines, block, first, max(0, offset))
    end
  end

  defp walk(lines, block, i, rest) do
    line = Enum.at(lines, i)
    next = Enum.at(lines, i + 1)

    if next && next.block == block && rest > u16(line.text),
      do: walk(lines, block, i + 1, rest - u16(line.text) - 1),
      else: {i, min(rest, line_length(line))}
  end

  @doc "The caret as an offset in its block's whole text (UTF-16): `{block, offset}`."
  def offset(lines, {l, o}) do
    block = Enum.at(lines, l).block

    above =
      lines
      |> Enum.take(l)
      |> Enum.reverse()
      |> Enum.take_while(&(&1.block == block))
      |> Enum.reduce(0, &(&2 + u16(&1.text) + 1))

    {block, above + o}
  end

  # ── Lines and blocks ──

  @doc """
  The blocks the lines are, as `Wx.Automerge.page_blocks/1` gives them: side
  by side lines of one text block are one (joined by newlines).
  """
  def blocks(lines) do
    lines
    |> Enum.chunk_by(& &1.block)
    |> Enum.flat_map(fn
      [%{kind: "text"} | _] = run -> [text_block(run)]
      run -> Enum.map(run, &child_block/1)
    end)
  end

  defp text_block([first | _] = run) do
    {text, marks, _} =
      Enum.reduce(run, {nil, [], 0}, fn l, {text, marks, at} ->
        at = if text == nil, do: 0, else: at + 1
        moved = Enum.map(l.marks, fn {n, s, e} -> {n, s + at, e + at} end)
        {if(text == nil, do: l.text, else: text <> "\n" <> l.text), marks ++ moved, at + scalars(l.text)}
      end)

    block = %{"id" => first.block, "kind" => "text", "text" => text}
    block = if first.style, do: Map.put(block, "style", first.style), else: block

    case normalized(marks) do
      [] -> block
      marks -> Map.put(block, "marks", for({n, s, e} <- marks, do: %{"name" => n, "start" => s, "end" => e}))
    end
  end

  defp child_block(%{kind: "divider", block: id}), do: %{"id" => id, "kind" => "divider"}
  defp child_block(%{kind: kind, block: id, ref: ref}), do: %{"id" => id, "kind" => kind, "ref" => ref}

  @doc "The rows `{kind, id}` of the lines in `old` that `new` doesn't have."
  def removed_rows(old, new) do
    now = MapSet.new(for %{ref: ref, kind: k} <- new, is_binary(ref), do: {k, String.downcase(ref)})

    old
    |> Enum.filter(&(is_binary(&1.ref) and not writing?(&1)))
    |> Enum.map(&{&1.kind, &1.ref})
    |> Enum.uniq_by(fn {k, ref} -> {k, String.downcase(ref)} end)
    |> Enum.reject(fn {k, ref} -> MapSet.member?(now, {k, String.downcase(ref)}) end)
  end

  @doc "Marks merged where they touch or overlap, empty ones gone, in order: `{name, start, end}`."
  def normalized(marks) do
    marks
    |> Enum.map(fn
      %{"name" => n, "start" => s, "end" => e} -> {n, s, e}
      {n, s, e} -> {to_string(n), s, e}
    end)
    |> Enum.filter(fn {_, s, e} -> e > s end)
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.flat_map(fn {_name, ranges} ->
      ranges
      |> Enum.sort_by(&elem(&1, 1))
      |> Enum.reduce([], fn
        {n, s, e}, [{n, ps, pe} | done] when s <= pe -> [{n, ps, max(pe, e)} | done]
        m, done -> [m | done]
      end)
    end)
    |> Enum.sort_by(fn {n, s, _} -> {s, n} end)
  end

  # ── Text ──

  @doc "A string's length in UTF-16 code units."
  def u16(s), do: s |> String.to_charlist() |> Enum.reduce(0, &(&2 + if(&1 > 0xFFFF, do: 2, else: 1)))

  @doc "The string split after `n` UTF-16 code units (never inside a character)."
  def split_u16(s, n) when n <= 0, do: {"", s}

  def split_u16(s, n) do
    {before, _} =
      s
      |> String.to_charlist()
      |> Enum.reduce_while({[], 0}, fn c, {acc, count} ->
        if count >= n, do: {:halt, {acc, count}}, else: {:cont, {[c | acc], count + if(c > 0xFFFF, do: 2, else: 1)}}
      end)

    before = before |> Enum.reverse() |> List.to_string()
    {before, binary_part(s, byte_size(before), byte_size(s) - byte_size(before))}
  end

  defp scalars(s), do: s |> String.to_charlist() |> length()

  defp find_row(children, key, id), do: Enum.find(get(children, key) || [], &(String.downcase(get(&1, :id)) == String.downcase(id)))

  defp get(nil, _key), do: nil

  defp get(map, key) do
    if Map.has_key?(map, key), do: Map.get(map, key), else: Map.get(map, Atom.to_string(key))
  end
end
