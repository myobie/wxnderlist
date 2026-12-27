defmodule Wx.PageBlocks do
  @moduledoc """
  Reading a to-do's page: how its blocks draw, and its `plain_text`
  projection. The same rules as WxCore; both pass `fixtures/pages.json`
  (`draws`). The document and its edit ops are `Wx.Automerge.page_*`.

  `blocks` are maps as `Wx.Automerge.page_blocks/1` gives them:
  `%{"id", "kind" => "text", "text", "style"?, "marks"?}`,
  `%{"id", "kind" => "divider"}` or `%{"id", "kind", "ref"}`.
  `children` is a map with `:subtasks`, `:files` and `:links` (structs, or
  maps with atom or string keys): the to-do's live children.

  Notes are gone: a `note` block (from pages written before) draws nothing,
  and note rows aren't children.
  """

  # The styles whose lines can be under one another, and how deep they go (0 is the list itself).
  @nesting ~w(bullet number)
  @deepest 4

  @kinds ~w(subtask file link)

  @doc "The kinds of block that place a row: subtask, file, link."
  def kinds, do: @kinds

  @doc """
  What the page draws, in order:
  - `%{"kind" => "text", "block" => id, "text" => text}` (with `"style"` and
    `"marks"` when it has them): every text block, blank ones too (a blank
    line typed between blocks stays);
  - `%{"kind" => "divider", "block" => id}`: always;
  - `%{"kind" => kind, "id" => row_id, "block" => id, "placed" => true}`: a
    child block whose row is there and no earlier block drew;
  - `%{"kind" => kind, "id" => row_id, "placed" => false}`: every child no
    block drew, in its usual order;
  - `%{"kind" => "end"}` when the last block isn't a text block (or there are
    none), or a child is drawn after it: the place to write after everything.
  """
  def draw(blocks, children) do
    rows = rows(children)
    {drawn, placed} = placed(blocks, rows)

    rest =
      for kind <- @kinds, row <- ordered(kind, Map.get(rows, kind, [])), not MapSet.member?(placed, {kind, String.downcase(id(row))}),
          do: %{"kind" => kind, "id" => id(row), "placed" => false}

    # Below a child drawn after the writing too: else there'd be no place to write under it.
    ending = if rest == [] and match?(%{"kind" => "text"}, List.last(blocks)), do: [], else: [%{"kind" => "end"}]

    Enum.map(drawn, fn
      {:text, block} -> text_item(block)
      {:divider, block} -> %{"kind" => "divider", "block" => block["id"]}
      {:row, block, kind, row} -> %{"kind" => kind, "id" => id(row), "block" => block["id"], "placed" => true}
    end) ++ rest ++ ending
  end

  @doc """
  Whether the last writing place says "Write something here" while it's empty:
  nothing is written yet in what `draw/2` gave (files and links aren't writing;
  a subtask, a divider or a line made something is).
  """
  def hint?(drawn) do
    Enum.all?(drawn, fn
      %{"kind" => "text"} = item -> blank?(item["text"]) and is_nil(item["style"])
      %{"kind" => kind} -> kind in ~w(file link end)
    end)
  end

  @doc """
  The placed things drawn, in order, joined by newlines: a text block's text
  (blank ones left out), "[ ] title" or "[x] title" for a subtask, a file's
  name, a link's URL.
  """
  def plain_text(blocks, children) do
    {drawn, _placed} = placed(blocks, rows(children))

    drawn
    |> Enum.flat_map(fn
      {:text, block} -> if blank?(block["text"]), do: [], else: [styled(block["style"], block["text"])]
      {:divider, _block} -> ["---"]
      {:row, _block, kind, row} -> [shows(kind, row)]
    end)
    |> Enum.join("\n")
  end

  @doc """
  The page as Markdown (Copy Page as Markdown; WxCore's `PageText.markdown`, fixtures/pages.json
  `markdown`), written so that `written/1` turns it back into the same page: a text block's
  lines with its style and marks (**bold**, _italic_ or *italic* inside a word, `code`;
  underline is left out), "[ ] title" or "[x] title" for a subtask, a link's address, "---"
  for a divider. Files are left out. A blank line between blocks; subtasks and links side by
  side one line each.
  """
  def markdown(blocks, children) do
    rows = rows(children)

    blocks
    |> draw(children)
    |> Enum.flat_map(fn
      %{"kind" => "text"} = item ->
        if blank?(item["text"]), do: [], else: [{styled(item["style"], markdown_lines(item["text"], item["marks"] || [])), false}]

      %{"kind" => "divider"} ->
        [{"---", false}]

      %{"kind" => kind, "id" => id} when kind in ~w(subtask link) ->
        [{shows(kind, find(rows, kind, String.downcase(id))), true}]

      _ ->
        []
    end)
    |> Enum.reduce({"", false}, fn {piece, row}, {out, last_row} ->
      sep = cond do
        out == "" -> ""
        row and last_row -> "\n"
        true -> "\n\n"
      end

      {out <> sep <> piece, row}
    end)
    |> elem(0)
  end

  defp markdown_lines(text, marks) do
    {lines, _} =
      text
      |> String.split("\n")
      |> Enum.map_reduce(0, fn line, start ->
        src = String.to_charlist(line)
        count = length(src)
        # (An item's level isn't marked.)
        words = start + tabs(line)

        mine =
          for m <- marks, s = max(m["start"], words), e = min(m["end"], start + count), e > s,
              do: {m["name"], s - start, e - start}

        {markdown_line(List.to_tuple(src), mine), start + count + 1}
      end)

    Enum.join(lines, "\n")
  end

  @space ~r/^[\p{Zs}\t]$/u
  @word ~r/^[\p{L}\p{M}\p{N}]$/u

  defp md_space?(c), do: Regex.match?(@space, <<c::utf8>>)

  # One line with its marks as Markdown: bold and italic never start or end on a space; italic
  # is `_` at word edges (so it never runs into a bold's `**`), `*` inside a word; a segment's
  # trailing spaces are written after the markers that close there.
  defp markdown_line(src, marks) do
    n = tuple_size(src)
    at = fn i -> elem(src, i) end
    word? = fn i -> i >= 0 and i < n and Regex.match?(@word, <<at.(i)::utf8>>) end

    ranges =
      for {name, s, e} <- marks, name != "underline",
          {s, e} = if(name == "code", do: {s, e}, else: trim_range(at, s, e)),
          e > s,
          do: {name, s, e}

    cuts = Enum.uniq(Enum.sort([0, n | Enum.flat_map(ranges, fn {_, s, e} -> [s, e] end)]))

    {out, open, held} =
      cuts
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.reduce({"", [], ""}, fn [a, b], {out, open, held} ->
        on = Enum.filter(ranges, fn {_, s, e} -> s <= a and e >= b end)
        emphasis = Enum.filter(["bold", "italic"], fn name -> Enum.any?(on, &(elem(&1, 0) == name)) end)
        {keep, close} = Enum.split_while(open, fn {name, _} -> name in emphasis end)
        out = out <> (close |> Enum.reverse() |> Enum.map_join(&elem(&1, 1)))
        text = for i <- a..(b - 1)//1, do: at.(i)
        code? = Enum.any?(on, &(elem(&1, 0) == "code"))
        {lead, text} = if code?, do: {[], text}, else: Enum.split_while(text, &md_space?/1)
        out = out <> held <> List.to_string(lead)

        {out, open} =
          Enum.reduce(emphasis, {out, keep}, fn name, {out, open} ->
            if Enum.any?(open, &(elem(&1, 0) == name)) do
              {out, open}
            else
              {_, s, e} = Enum.find(on, &(elem(&1, 0) == name))
              marker = if name == "bold", do: "**", else: if(word?.(s - 1) or word?.(e), do: "*", else: "_")
              {out <> marker, open ++ [{name, marker}]}
            end
          end)

        if code? do
          body = List.to_string(text)
          ticks = Enum.find(1..(length(text) + 1), &(not String.contains?(body, String.duplicate("`", &1))))
          fence = String.duplicate("`", ticks)
          {out <> fence <> body <> fence, open, ""}
        else
          {trail, rest} = text |> Enum.reverse() |> Enum.split_while(&md_space?/1)
          escaped = rest |> Enum.reverse() |> Enum.map_join(fn c -> if c in ~c"*_`", do: "\\" <> <<c::utf8>>, else: <<c::utf8>> end)
          {out <> escaped, open, trail |> Enum.reverse() |> List.to_string()}
        end
      end)

    out <> (open |> Enum.reverse() |> Enum.map_join(&elem(&1, 1))) <> held
  end

  defp trim_range(at, s, e) do
    s = Enum.find(s..e//1, e, fn i -> i == e or not md_space?(at.(i)) end)
    e = Enum.find(e..s//-1, s, fn i -> i == s or not md_space?(at.(i - 1)) end)
    {s, e}
  end

  @doc "A block for a row: `%{\"id\" => new id, \"kind\" => kind, \"ref\" => row_id}`."
  def block(kind, ref) when kind in @kinds, do: %{"id" => Wx.UUIDv7.generate(), "kind" => kind, "ref" => ref}

  @doc "A text block with a new id."
  def text_block(text), do: %{"id" => Wx.UUIDv7.generate(), "kind" => "text", "text" => text}

  @doc """
  Find and replace (`wx page replace`, the replace_in_page tool; WxCore's
  `PageText.replacing`, fixtures/pages.json `replaces`): the ops that put
  `new` where `old` is in the page's writing, when it's there exactly once.
  The writing is the text blocks' text, a newline between blocks; matches
  count in characters and may overlap. One inside a block: a set_text on it,
  then each mark that covered all of `old` on all of `new`. Otherwise
  `{:error, reason, count}`: `:empty`, `:not_found`, `:several` or
  `:spans_blocks` (removing text blocks would join their neighbours).
  """
  def replace(_blocks, "", _new), do: {:error, :empty, 0}

  def replace(blocks, old, new) do
    texts = Enum.filter(blocks, &(&1["kind"] == "text"))
    chars = Enum.map(texts, &String.codepoints(&1["text"] || ""))
    {starts, _} = Enum.map_reduce(chars, 0, fn c, at -> {at, at + length(c) + 1} end)
    hay = chars |> Enum.intersperse(["\n"]) |> Enum.concat() |> List.to_tuple()
    needle = old |> String.codepoints() |> List.to_tuple()
    n = tuple_size(needle)
    found = for at <- 0..(tuple_size(hay) - n)//1, Enum.all?(0..(n - 1), &(elem(hay, at + &1) == elem(needle, &1))), do: at

    case found do
      [] ->
        {:error, :not_found, 0}

      [at] ->
        {block, start, cs} = Enum.zip([texts, starts, chars]) |> Enum.filter(fn {_, s, _} -> s <= at end) |> List.last()
        {s, e} = {at - start, at - start + n}

        if e > length(cs) do
          {:error, :spans_blocks, 1}
        else
          text = Enum.join(Enum.take(cs, s) ++ [new] ++ Enum.drop(cs, e))
          len = length(String.codepoints(new))
          covering = for(m <- block["marks"] || [], m["start"] <= s and m["end"] >= e, do: m["name"]) |> Enum.uniq() |> Enum.sort()
          marks = if len > 0, do: Enum.map(covering, &%{"op" => "mark", "block" => block["id"], "name" => &1, "start" => s, "end" => s + len, "on" => true}), else: []
          {:ok, [%{"op" => "set_text", "block" => block["id"], "text" => text} | marks]}
        end

      several ->
        {:error, :several, length(several)}
    end
  end

  @doc "What a refused replace says (as `wx page replace` does)."
  def replace_message(:empty, _count, _old), do: "Nothing to replace: the text to find is empty."

  def replace_message(:not_found, _count, old),
    do: "\"#{old}\" isn't on the page (it matched 0 times). Give the words exactly as written, without Markdown before a line (# , - , > )."

  def replace_message(:several, count, old), do: "\"#{old}\" is on the page #{count} times; give more of the words around it so it matches once."

  def replace_message(:spans_blocks, _count, old),
    do: "\"#{old}\" runs from one block of the page into the next (a heading and the line after it, say). Replace in each block on its own."

  # ── Items under items ──
  # How deep an item of a bullet or number list is, is how many tabs its line starts with
  # (WxCore's PageIndent.swift).

  @doc """
  A list's lines as they're drawn: `{level, number, words}`, the number counted within its
  level, from 1 again under each item above it.
  """
  def items(text, style) when style in @nesting do
    {items, _} =
      text
      |> String.split("\n")
      |> Enum.map_reduce([], fn line, counts ->
        level = tabs(line)
        # `counts`: the deepest first, one for each level so far.
        counts = Enum.drop(counts, max(length(counts) - level - 1, 0))
        [n | above] = List.duplicate(0, max(level + 1 - length(counts), 0)) ++ counts
        {{level, n + 1, flat(line)}, [n + 1 | above]}
      end)

    items
  end

  @doc "What's drawn before an item: a bullet by its level, or its number."
  def marker("number", _level, n), do: "#{n}."
  def marker("bullet", level, _n), do: Enum.at(["•", "◦", "▪\uFE0E"], rem(level, 3))

  @doc "How deep a line of a block with this style is."
  def level(line, style) when style in @nesting, do: tabs(line)
  def level(_line, _style), do: 0

  @doc "A line's words, without the tabs that say how deep it is."
  def flat(line), do: String.replace(line, ~r/\A\t+/, "")

  defp tabs(line), do: byte_size(line) - byte_size(flat(line))

  @doc "The blocks that point at this row (any kind), lowercase compared."
  def blocks_for(blocks, ref) do
    ref = String.downcase(ref)
    Enum.filter(blocks, &(&1["kind"] in @kinds and is_binary(&1["ref"]) and String.downcase(&1["ref"]) == ref))
  end

  @doc """
  "[ ] Book flights" → `{"Book flights", false}`, "[x] Done" → `{"Done", true}`, else nil:
  the line that becomes a subtask when you press Return on it.
  """
  def subtask_line(line) do
    case Regex.run(~r/^\s*\[( |x|X)?\]\s+(.+)$/u, line) do
      [_, mark, title] -> if String.trim(title) == "", do: nil, else: {String.trim(title), mark not in ["", " "]}
      _ -> nil
    end
  end

  @doc """
  What written text (`wx page write`, the write_page tool) becomes: Markdown,
  the way typing it in the apps would turn out (fixtures/pages.json, `writes`;
  WxCore's `PageText.written`). A "[ ] title" line (also "- [ ] ", "* [ ] ") a
  subtask, "---" (or "***", "___") a divider, an address on its own a link,
  "# " a heading, "## " (and deeper) a subheading, lines starting "- ", "* ",
  "+ ", "1. ", "1) " or "> " a list (side by side ones one block; indented
  items go under the ones above). Other lines stay writing, side by side ones one
  block, without blank lines at its edges. In writing, **bold**, *italic* and
  `code` become marks (`inline/1`). Lines inside ``` fences stay writing as
  they are. Pieces: `%{"kind" => "text", "text", "style", "marks"?}`,
  `%{"kind" => "subtask", "title", "completed"}`, `%{"kind" => "link", "url"}`,
  `%{"kind" => "divider"}`.
  """
  def written(text) do
    {out, para, list, _fenced} =
      text
      |> String.replace("\r\n", "\n")
      |> String.replace("\r", "\n")
      |> String.split("\n")
      |> Enum.reduce({[], [], nil, false}, &written_line/2)

    out |> end_list(list) |> end_paragraph(para) |> Enum.reverse()
  end

  defp written_line(line, {out, para, list, fenced}) do
    trimmed = String.trim(line)

    cond do
      String.starts_with?(trimmed, "```") -> {end_list(out, list), [{line, []} | para], nil, not fenced}
      fenced -> {end_list(out, list), [{line, []} | para], nil, fenced}
      true -> written_piece(line, trimmed, {out, para, list, fenced})
    end
  end

  defp written_piece(line, trimmed, {out, para, list, fenced}) do
    put = fn piece -> {[piece | out |> end_list(list) |> end_paragraph(para)], [], nil, fenced} end
    plain = fn item -> {end_list(out, list), [item | para], nil, fenced} end
    divider? = Regex.match?(~r/^(?:-{3,}|\*{3,}|_{3,})$/, trimmed)

    case {written_subtask(line), divider?, link_line(autolink(line)), written_style(line)} do
      {{completed, rest}, _, _, _} ->
        # A title has no marks: its Markdown's markers go.
        {title, _marks} = rest |> String.trim() |> inline()

        if blank?(title),
          do: plain.({"", []}),
          else: put.(%{"kind" => "subtask", "title" => title, "completed" => completed})

      {nil, true, _, _} ->
        put.(%{"kind" => "divider"})

      {nil, false, url, _} when is_binary(url) ->
        put.(%{"kind" => "link", "url" => url})

      {nil, false, nil, {style, rest, _indent}} when style in ["heading", "subheading"] ->
        {words, marks} = rest |> trailing_trimmed() |> inline()
        put.(text_piece(words, style, marks))

      {nil, false, nil, {style, rest, indent}} ->
        words = rest |> trailing_trimmed() |> inline()

        # A list: its style, its lines (reversed) and its levels, by how far in their items are.
        case list do
          {kind, lines, levels} when kind == style or indent > 0 ->
            {line, levels} = item(kind, levels, indent, words)
            {out, para, {kind, [line | lines], levels}, fenced}

          _ ->
            {line, levels} = item(style, [], indent, words)
            {out |> end_list(list) |> end_paragraph(para), [], {style, [line], levels}, fenced}
        end

      _ ->
        plain.(line |> trailing_trimmed() |> inline())
    end
  end

  # An item's words with its level's tabs before them (its marks moved along), and the list's
  # levels then (how far in each is, the deepest first).
  defp item(style, levels, indent, {text, marks}) when style in @nesting do
    levels = Enum.drop_while(levels, &(&1 > indent))
    levels = if List.first(levels) == indent, do: levels, else: [indent | levels]
    level = min(length(levels) - 1, @deepest)
    # (A tab after "- " isn't a level.)
    own = tabs(text)
    marks = Enum.map(marks, &%{&1 | "start" => max(level, &1["start"] + level - own), "end" => &1["end"] + level - own})
    {{String.duplicate("\t", level) <> binary_part(text, own, byte_size(text) - own), marks}, levels}
  end

  defp item(_style, levels, _indent, words), do: {words, levels}

  defp text_piece(text, style, []), do: %{"kind" => "text", "text" => text, "style" => style}
  defp text_piece(text, style, marks), do: %{"kind" => "text", "text" => text, "style" => style, "marks" => marks}

  defp end_list(out, nil), do: out

  defp end_list(out, {style, lines, _levels}) do
    {text, marks} = lines |> Enum.reverse() |> joined_lines()
    [text_piece(text, style, marks) | out]
  end

  # `para` is reversed: drop blank lines at both edges.
  defp end_paragraph(out, para) do
    lines = para |> Enum.drop_while(&blank?(elem(&1, 0))) |> Enum.reverse() |> Enum.drop_while(&blank?(elem(&1, 0)))

    case lines do
      [] ->
        out

      lines ->
        {text, marks} = joined_lines(lines)
        [text_piece(text, nil, marks) | out]
    end
  end

  # Lines (`{text, marks}`) joined with newlines, each line's marks moved with it.
  defp joined_lines(lines) do
    {marks, _} =
      Enum.flat_map_reduce(lines, 0, fn {text, marks}, offset ->
        {Enum.map(marks, &%{&1 | "start" => &1["start"] + offset, "end" => &1["end"] + offset}), offset + length(String.codepoints(text)) + 1}
      end)

    {Enum.map_join(lines, "\n", &elem(&1, 0)), normalized_marks(marks)}
  end

  # Without spaces and tabs at the end (Markdown's two-space line break).
  defp trailing_trimmed(s), do: Regex.replace(~r/[ \t]+\z/, s, "")

  # "<https://example.com>" alone on a line: the address inside (else the line).
  defp autolink(line) do
    s = String.trim(line)
    if String.starts_with?(s, "<") and String.ends_with?(s, ">") and String.length(s) > 2, do: String.slice(s, 1..-2//1), else: line
  end

  # A subtask line as written: as typed (`subtask_prefix/1`), or after "* " or "+ ".
  defp written_subtask(line) do
    case Regex.run(~r/^\s*[*+]\s*(?=\[)/u, line) do
      [m] -> subtask_prefix(String.replace_prefix(line, m, ""))
      nil -> subtask_prefix(line)
    end
  end

  @doc """
  Inline Markdown in a line of writing (WxCore's `PageText.inline`): `{text,
  marks}`, the words without the markers and their marks (counted in code
  points). `**bold**` or `__bold__` bold, `*italic*` or `_italic_` italic
  (`***both***`), `` `code` `` code (nothing inside it is read), with
  CommonMark's flanking rules, simply: a `*` or `_` with a space on both
  sides stays, and `_` inside a word (snake_case) stays. `\\*`, `\\_` and
  `` \\` `` are the character itself. A `[text](url)` link is "text (url)"
  (pages have no link mark; just the url when they're the same); `<url>` the
  url. Web addresses stay as they are.
  """
  def inline(line) do
    src = line |> String.codepoints() |> List.to_tuple()
    {out, code} = scan(src, 0, [], [])
    chars = out |> Enum.map(&elem(&1, 0)) |> List.to_tuple()
    delimiters = out |> Enum.map(&elem(&1, 1)) |> List.to_tuple()
    n = tuple_size(chars)

    # Runs of `*` or `_`, matched with the nearest opener of the same character and length.
    {matched, _stack} = chars |> runs(delimiters, 0, []) |> Enum.reduce({[], []}, &match_run(&1, &2, chars))
    removed = MapSet.new(for {{a, b, _}, {c, d, _}} <- matched, i <- Enum.concat(a..(b - 1)//1, c..(d - 1)//1), do: i)
    moved = 0..(n - 1)//1 |> Enum.scan(0, fn i, acc -> acc + if(MapSet.member?(removed, i), do: 0, else: 1) end) |> then(&List.to_tuple([0 | &1]))

    emphasis =
      Enum.flat_map(matched, fn {{a, b, _}, {c, _, _}} ->
        range = {elem(moved, b), elem(moved, c)}
        (if b - a != 2, do: [mark("italic", range)], else: []) ++ if(b - a >= 2, do: [mark("bold", range)], else: [])
      end)

    marks = Enum.map(code, fn {s, e} -> mark("code", {elem(moved, s), elem(moved, e)}) end) ++ emphasis
    text = for i <- 0..(n - 1)//1, not MapSet.member?(removed, i), into: "", do: elem(chars, i)
    {text, normalized_marks(marks)}
  end

  defp mark(name, {s, e}), do: %{"name" => name, "start" => s, "end" => e}

  # The line's characters (`{char, may it be a delimiter}`, reversed while scanning) and its code spans.
  defp scan(src, i, out, code) when i >= tuple_size(src), do: {Enum.reverse(out), code}

  defp scan(src, i, out, code) do
    size = tuple_size(src)
    c = elem(src, i)
    prev = if i > 0, do: elem(src, i - 1)
    emit = fn out, chars, delimiters? -> Enum.reduce(chars, out, &[{&1, delimiters? and &1 in ["*", "_"]} | &2]) end

    cond do
      c == "\\" and i + 1 < size and elem(src, i + 1) in ["*", "_", "`"] ->
        scan(src, i + 2, emit.(out, [elem(src, i + 1)], false), code)

      c == "`" ->
        n = run_length(src, i, "`")

        case closing_ticks(src, i + n, n) do
          nil ->
            scan(src, i + n, emit.(out, slice(src, i, i + n), false), code)

          close ->
            start = length(out)
            scan(src, close + n, emit.(out, slice(src, i + n, close), false), [{start, start + close - i - n} | code])
        end

      c == "[" and md_link(src, i) != nil ->
        {words, url, next} = md_link(src, i)
        tail = if words == url, do: [], else: [" ", "("] ++ url ++ [")"]
        scan(src, next, out |> emit.(words, true) |> emit.(tail, false), code)

      c == "<" and web_address?(src, i + 1) and angle_end(src, i) != nil ->
        close = angle_end(src, i)
        scan(src, close + 1, emit.(out, slice(src, i + 1, close), false), code)

      web_address?(src, i) and (prev == nil or space?(prev) or prev in ["(", "*", "_"]) ->
        j = find_at(src, i, &space?/1) || size
        j = trim_back(src, i, j)
        scan(src, j, emit.(out, slice(src, i, j), false), code)

      true ->
        scan(src, i + 1, emit.(out, [c], true), code)
    end
  end

  defp slice(src, a, b), do: for(j <- a..(b - 1)//1, do: elem(src, j))

  defp find_at(src, from, pred), do: Enum.find(from..(tuple_size(src) - 1)//1, &pred.(elem(src, &1)))

  defp run_length(src, i, c), do: if(i < tuple_size(src) and elem(src, i) == c, do: 1 + run_length(src, i + 1, c), else: 0)

  # Where a run of exactly `n` backticks starts, from `j` on.
  defp closing_ticks(src, j, n) do
    case find_at(src, j, &(&1 == "`")) do
      nil -> nil
      at -> if run_length(src, at, "`") == n, do: at, else: closing_ticks(src, at + run_length(src, at, "`"), n)
    end
  end

  # `[words](url)` at `i`: `{words, url, index after it}`, or nil.
  defp md_link(src, i) do
    size = tuple_size(src)

    with close when is_integer(close) <- find_at(src, i + 1, &(&1 in ["]", "["])),
         true <- elem(src, close) == "]" and close > i + 1 and close + 1 < size and elem(src, close + 1) == "(",
         stop when is_integer(stop) <- find_at(src, close + 2, &(&1 == ")" or space?(&1))),
         true <- elem(src, stop) == ")" and stop > close + 2 do
      {slice(src, i + 1, close), slice(src, close + 2, stop), stop + 1}
    else
      _ -> nil
    end
  end

  # The ">" closing a "<" at `i` before any space, or nil.
  defp angle_end(src, i) do
    case find_at(src, i + 1, &(&1 == ">" or space?(&1))) do
      nil -> nil
      at -> if elem(src, at) == ">", do: at, else: nil
    end
  end

  defp web_address?(src, i), do: starts?(src, i, "http://") or starts?(src, i, "https://")

  defp starts?(src, i, prefix) do
    p = String.codepoints(prefix)
    i + length(p) <= tuple_size(src) and slice(src, i, i + length(p)) == p
  end

  defp trim_back(src, i, j), do: if(j > i and elem(src, j - 1) in ["*", "_"], do: trim_back(src, i, j - 1), else: j)

  # `{start, end, char}` for each run of delimiters.
  defp runs(chars, _delimiters, at, acc) when at >= tuple_size(chars), do: Enum.reverse(acc)

  defp runs(chars, delimiters, at, acc) do
    if elem(delimiters, at) do
      c = elem(chars, at)
      stop = Enum.find(at..(tuple_size(chars) - 1)//1, tuple_size(chars), &(not elem(delimiters, &1) or elem(chars, &1) != c))
      runs(chars, delimiters, stop, [{at, stop, c} | acc])
    else
      runs(chars, delimiters, at + 1, acc)
    end
  end

  defp match_run({s, e, c} = run, {matched, stack} = acc, chars) when e - s <= 3 do
    prev = if s > 0, do: elem(chars, s - 1)
    next = if e < tuple_size(chars), do: elem(chars, e)
    left = next != nil and not space?(next) and (not punctuation?(next) or prev == nil or space?(prev) or punctuation?(prev))
    right = prev != nil and not space?(prev) and (not punctuation?(prev) or next == nil or space?(next) or punctuation?(next))
    opens = if c == "*", do: left, else: left and (not right or (prev != nil and punctuation?(prev)))
    closes = if c == "*", do: right, else: right and (not left or (next != nil and punctuation?(next)))
    k = if closes, do: Enum.find_index(stack, fn {s2, e2, c2} -> c2 == c and e2 - s2 == e - s end)

    cond do
      k != nil -> {[{Enum.at(stack, k), run} | matched], Enum.drop(stack, k + 1)}
      opens -> {matched, [run | stack]}
      true -> acc
    end
  end

  defp match_run(_run, acc, _chars), do: acc

  defp space?(c), do: c in [" ", "\t"] or Regex.match?(~r/^\p{Zs}$/u, c)
  defp punctuation?(c), do: Regex.match?(~r/^[\p{P}\p{S}]$/u, c)

  # Marks sorted by start then name, touching or overlapping ranges of one name joined, empty ones left out (WxCore's `PageMark.normalized`).
  defp normalized_marks(marks) do
    marks
    |> Enum.filter(&(&1["end"] > &1["start"]))
    |> Enum.group_by(& &1["name"])
    |> Enum.flat_map(fn {_name, ms} ->
      ms
      |> Enum.sort_by(& &1["start"])
      |> Enum.reduce([], fn
        %{"start" => s} = m, [%{"end" => e} = last | rest] when s <= e -> [%{last | "end" => max(e, m["end"])} | rest]
        m, acc -> [m | acc]
      end)
    end)
    |> Enum.sort_by(&{&1["start"], &1["name"]})
  end

  @doc ~S"""
  What a line typed at the start turns into a subtask with: "[] ", "[ ] ",
  "- [ ] ", "-[] " (and "[x] " for a done one): `{completed, rest}`, or nil.
  """
  def subtask_prefix(line) do
    case Regex.run(~r/^\s*(?:-\s*)?\[( |x|X)?\] /u, line, return: :index) do
      [{0, len} | groups] ->
        completed = match?([{s, l}] when s >= 0 and l > 0, groups) and binary_part(line, elem(hd(groups), 0), 1) != " "
        {completed, binary_part(line, len, byte_size(line) - len)}

      nil ->
        nil
    end
  end

  @styles [{"## ", "subheading"}, {"# ", "heading"}, {"- ", "bullet"}, {"* ", "bullet"}, {"1. ", "number"}, {"> ", "quote"}]

  # A line's Markdown list or heading, the words after it, and how far in it is
  # (an item under another; a tab goes to the next multiple of 4). As typed, and
  # "### " or deeper a subheading, "+ " a bullet, any number then "." or ")" a
  # numbered item.
  defp written_style(line) do
    case Enum.find(@styles, fn {prefix, style} -> String.starts_with?(line, prefix) and not (style == "bullet" and subtask_prefix(line) != nil) end) do
      {prefix, style} -> {style, String.replace_prefix(line, prefix, ""), 0}
      nil -> written_style_more(line)
    end
  end

  defp written_style_more(line) do
    case {Regex.run(~r/^\#{3,6} /, line), Regex.run(~r/^(\s*)(?:([-*+])|\d+[.)]) /u, line)} do
      {[m], _} ->
        {"subheading", String.replace_prefix(line, m, ""), 0}

      {nil, [m, room | marker]} ->
        marker = if marker in [[], [""]], do: nil, else: hd(marker)
        indent = room |> String.graphemes() |> Enum.reduce(0, &if(&1 == "\t", do: (div(&2, 4) + 1) * 4, else: &2 + 1))

        if indent == 0 and marker not in [nil, "+"],
          do: nil,
          else: {if(marker, do: "bullet", else: "number"), String.replace_prefix(line, m, ""), indent}

      _ ->
        nil
    end
  end

  @doc """
  An address on its own (a web address, "example.com/x", or an email
  address): the URL for a link block, or nil. The same as WxCore's `PageText.linkLine`.
  """
  def link_line(line) do
    s = String.trim(line, " ")

    cond do
      String.length(s) <= 3 or String.match?(s, ~r/\s/u) -> nil
      web?(s) -> s
      String.match?(s, ~r/^[^@\s]+@[^@\s]+\.[A-Za-z]{2,}$/u) -> "mailto:" <> s
      String.match?(s, ~r/^(www\.)?[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}(\/\S*)?$/u) -> "https://" <> s
      true -> nil
    end
  end

  defp web?(s) do
    case URI.new(s) do
      {:ok, %URI{scheme: scheme, host: host}} when is_binary(scheme) and is_binary(host) and host != "" -> String.downcase(scheme) in ["http", "https"]
      _ -> false
    end
  end

  @doc """
  Writing `text` at the end of a page of `blocks`, as `written/1` turns it
  out (fixtures/pages.json, `writes`): `{ops, rows}`, the rows being the
  subtasks and links to make (`%{"kind", "id", "title", "completed"}`,
  `%{"kind", "id", "url"}`). Writing first goes into the last block when
  that's writing of the same kind (a paragraph after a paragraph, a list
  after the same list; a blank block takes any), after a newline, its marks
  moved after what's there; the rest are new blocks at the end. A page that doesn't end with writing gets
  `unplaced` (`{kind, row_id}`, as they draw) placed first. New ids come from
  `new_id`: for each new piece in order, its row's, then its block's.
  """
  def writing(text, blocks, unplaced, new_id \\ &Wx.UUIDv7.generate/0) do
    last =
      case List.last(blocks) do
        %{"kind" => "text"} = b -> b
        _ -> nil
      end

    {ops, pieces} =
      case {last, written(text)} do
        {_, []} -> {[], []}
        {nil, pieces} -> {[], pieces}
        {last, [%{"kind" => "text"} = first | rest] = pieces} -> merge_first(last, first, rest, pieces)
        {_, pieces} -> {[], pieces}
      end

    placed = if last == nil and pieces != [], do: Enum.map(unplaced, fn {kind, ref} -> %{"id" => new_id.(), "kind" => kind, "ref" => ref} end), else: []

    {added, rows} =
      Enum.reduce(pieces, {[], []}, fn
        %{"kind" => "text", "text" => words, "style" => style} = piece, {added, rows} ->
          block = %{"id" => new_id.(), "kind" => "text", "text" => words}
          block = if style, do: Map.put(block, "style", style), else: block
          {[if(piece["marks"], do: Map.put(block, "marks", piece["marks"]), else: block) | added], rows}

        %{"kind" => "divider"}, {added, rows} ->
          {[%{"id" => new_id.(), "kind" => "divider"} | added], rows}

        %{"kind" => kind} = piece, {added, rows} ->
          id = new_id.()
          row = piece |> Map.put("id", id)
          {[%{"id" => new_id.(), "kind" => kind, "ref" => id} | added], [row | rows]}
      end)

    new = placed ++ Enum.reverse(added)
    {if(new == [], do: ops, else: ops ++ [%{"op" => "append", "blocks" => new}]), Enum.reverse(rows)}
  end

  @doc """
  Lines of Markdown pasted on a page (what `markdown/2` gives, say), as blocks
  and the rows to make for them (as `writing/4`'s): `{blocks, rows}`. Nil when
  it's one line, or plain writing with no style, mark or anything else in it:
  that's pasted as it is. The same rule as the apps' (WxCore's
  `PageKeys.pastedMarkdown`).
  """
  def pasting(text, new_id \\ &Wx.UUIDv7.generate/0) when is_binary(text) do
    text = text |> String.replace("\r\n", "\n") |> String.replace("\r", "\n")
    pieces = if String.contains?(text, "\n"), do: written(text), else: []

    structured =
      length(pieces) > 1 or
        Enum.any?(pieces, fn
          %{"kind" => "text"} = p -> p["style"] != nil or (p["marks"] || []) != []
          _ -> true
        end)

    if structured do
      {blocks, rows} =
        Enum.reduce(pieces, {[], []}, fn
          %{"kind" => "text", "text" => words, "style" => style} = piece, {blocks, rows} ->
            block = %{"id" => new_id.(), "kind" => "text", "text" => words}
            block = if style, do: Map.put(block, "style", style), else: block
            {[if(piece["marks"], do: Map.put(block, "marks", piece["marks"]), else: block) | blocks], rows}

          %{"kind" => "divider"}, {blocks, rows} ->
            {[%{"id" => new_id.(), "kind" => "divider"} | blocks], rows}

          %{"kind" => kind} = piece, {blocks, rows} ->
            id = new_id.()
            {[%{"id" => new_id.(), "kind" => kind, "ref" => id} | blocks], [Map.put(piece, "id", id) | rows]}
        end)

      {Enum.reverse(blocks), Enum.reverse(rows)}
    end
  end

  defp merge_first(last, %{"text" => words, "style" => style} = first, rest, pieces) do
    old = last["text"] || ""
    marked = fn offset -> for m <- first["marks"] || [], do: %{"op" => "mark", "block" => last["id"], "name" => m["name"], "start" => m["start"] + offset, "end" => m["end"] + offset, "on" => true} end

    cond do
      blank?(old) ->
        restyle = if last["style"] != style, do: [%{"op" => "set_style", "block" => last["id"], "style" => style}], else: []
        {[%{"op" => "set_text", "block" => last["id"], "text" => words} | restyle] ++ marked.(0), rest}

      last["style"] == style and style not in ["heading", "subheading"] ->
        {[%{"op" => "set_text", "block" => last["id"], "text" => old <> "\n" <> words} | marked.(length(String.codepoints(old)) + 1)], rest}

      true ->
        {[], pieces}
    end
  end

  # ── Helpers ──────────────────────────────────────────────────────────────

  # What draws in the blocks, in order: `{:text, block}` and
  # `{:row, block, kind, row}`, with the rows they placed.
  defp placed(blocks, rows) do
    {drawn, placed} =
      blocks
      |> Enum.with_index()
      |> Enum.reduce({[], MapSet.new()}, fn
        # Every text block draws, blank ones too (a blank line typed between blocks stays).
        {%{"kind" => "text"} = block, _i}, {drawn, placed} ->
          {[{:text, block} | drawn], placed}

        {%{"kind" => "divider"} = block, _i}, {drawn, placed} ->
          {[{:divider, block} | drawn], placed}

        {%{"kind" => kind, "ref" => ref} = block, _i}, {drawn, placed} when kind in @kinds and is_binary(ref) ->
          key = {kind, String.downcase(ref)}

          case not MapSet.member?(placed, key) && find(rows, kind, elem(key, 1)) do
            nil -> {drawn, placed}
            false -> {drawn, placed}
            row -> {[{:row, block, kind, row} | drawn], MapSet.put(placed, key)}
          end

        _other, acc ->
          acc
      end)

    {Enum.reverse(drawn), placed}
  end

  defp text_item(block) do
    item = %{"kind" => "text", "block" => block["id"], "text" => block["text"] || ""}
    item = if is_binary(block["style"]), do: Map.put(item, "style", block["style"]), else: item
    if block["marks"] in [nil, []], do: item, else: Map.put(item, "marks", block["marks"])
  end

  # A text block in plain text: "# heading", "## subheading", each line of a
  # list or quote as an item ("- ", "1. ", "> ").
  defp styled("heading", text), do: "# " <> text
  defp styled("subheading", text), do: "## " <> text
  defp styled("quote", text), do: text |> String.split("\n") |> Enum.map_join("\n", &("> " <> &1))

  # An item under another is indented to where the words above it start.
  defp styled(style, text) when style in @nesting do
    {room, mark} = if style == "bullet", do: {"  ", fn _ -> "- " end}, else: {"   ", &"#{&1}. "}

    text
    |> items(style)
    |> Enum.map_join("\n", fn {level, n, words} -> String.duplicate(room, level) <> mark.(n) <> words end)
  end

  defp styled(_paragraph, text), do: text

  defp blank?(text), do: String.trim(text || "") == ""

  defp rows(children) do
    %{
      "subtask" => get(children, :subtasks) || [],
      "file" => get(children, :files) || [],
      "link" => get(children, :links) || []
    }
  end

  defp find(rows, kind, id), do: Enum.find(Map.get(rows, kind, []), &(String.downcase(id(&1)) == id))

  # Subtasks by position (bytewise), ties by id; the rest by id.
  defp ordered("subtask", rows), do: Enum.sort_by(rows, &{get(&1, :position), id(&1)})
  defp ordered(_kind, rows), do: Enum.sort_by(rows, &id/1)

  defp shows("subtask", row), do: if(get(row, :completed) == true, do: "[x] ", else: "[ ] ") <> (get(row, :title) || "")
  defp shows("file", row), do: get(row, :name) || ""
  defp shows("link", row), do: get(row, :url) || ""

  defp id(row), do: get(row, :id)

  defp get(map, key) do
    if Map.has_key?(map, key), do: Map.get(map, key), else: Map.get(map, Atom.to_string(key))
  end
end
