defmodule Wx.QueryWords do
  @moduledoc """
  What could be meant by what's being typed in a search: the pills offered for it, best first. The same rules
  as WxCore's `QueryWords`; `fixtures/query_typing.json` has the cases both must pass. Labels are `Wx.ItemQuery`'s.

  `names` is `%{lists: [{id, title}], people: [{id, name}], tags: [tag]}`, in the order they're offered.
  """
  alias Wx.ItemQuery

  @first [
    who: "me",
    due: "today",
    due: "tomorrow",
    due: "week",
    due: "overdue",
    due: "any",
    due: "none",
    is: "starred",
    assigned: "me",
    assigned: "none",
    assigned: "my-agents",
    assigned: "agents",
    by: "me",
    kind: "todo",
    kind: "page",
    kind: "link",
    kind: "file",
    is: "completed"
  ]
  @usual [who: "me", due: "today", due: "week", is: "starred", assigned: "me", kind: "page", kind: "link", is: "completed"]

  @doc "The names by id, for `Wx.ItemQuery.describe/2` and `label/2`."
  def by_id(names), do: Map.new(names.lists ++ names.people)

  @doc "What a pill means, where its label doesn't say."
  def note({:who, "me"}), do: "Added by you or assigned to you"
  def note({:due, "today"}), do: "And what's overdue"
  def note(_), do: nil

  @doc "A pill's icon, by the name the apps have for it."
  def symbol({kind, _}) when kind in [:who, :assigned, :by], do: "person"
  def symbol({:due, _}), do: "calendar"
  def symbol({:is, "starred"}), do: "star"
  def symbol({:is, "completed"}), do: "checkmark.circle"
  def symbol({:kind, "todo"}), do: "checkmark.square"
  def symbol({:kind, "page"}), do: "text.alignleft"
  def symbol({:kind, "link"}), do: "link"
  def symbol({:kind, "file"}), do: "paperclip"
  def symbol({:tag, _}), do: "number"
  def symbol({:list, _}), do: "list.bullet"

  @doc """
  The pills whose name, or a word in it, starts with the last word typed (or the last two or three), without the ones
  `query` has. Nothing typed: the usual few. Each is `%{pill, label, note, symbol, sure, rest}`: `sure` when it's surely
  what was meant, so Return takes it; `rest` is the words left when it's taken.
  """
  def suggestions(typed, %ItemQuery{} = query, names, most \\ 8) do
    by_id = by_id(names)

    cond do
      String.trim(typed) == "" -> for pill <- @usual, pill not in query.pills, do: suggestion(pill, by_id, false, "")
      # After a space a new word starts, and nothing's typed of it yet.
      typed =~ ~r/\s\z/u -> []
      true -> typed |> String.split() |> found(Enum.reject(all(names), &(&1 in query.pills)), by_id) |> Enum.take(most)
    end
  end

  defp found(parts, free, names) do
    for count <- min(3, length(parts))..1//-1,
        typed = parts |> Enum.take(-count) |> Enum.join(" ") |> String.downcase(),
        rest = parts |> Enum.drop(-count) |> Enum.join(" "),
        {rank, pill} <- ranked(free, typed, names) do
      suggestion(pill, names, rank <= 1, rest)
    end
    |> Enum.uniq_by(& &1.pill)
  end

  # Best first; the ones as good as each other in the order they're offered (the sort keeps it).
  defp ranked(free, typed, names), do: for(pill <- free, rank = rank(pill, typed, names), do: {rank, pill}) |> Enum.sort_by(&elem(&1, 0))

  defp suggestion(pill, names, sure, rest),
    do: %{pill: pill, label: ItemQuery.label(pill, names), note: note(pill), symbol: symbol(pill), sure: sure, rest: rest}

  # Every pill there could be, the ones that need nobody's name first.
  defp all(names) do
    @first ++
      Enum.flat_map(names.people, fn {id, _} -> [assigned: id, by: id] end) ++
      Enum.map(names.lists, fn {id, _} -> {:list, id} end) ++ Enum.map(names.tags, &{:tag, &1})
  end

  # Ids aren't words: a person's or a list's is written up to its ":".
  defp named?({:list, _}), do: true
  defp named?({:assigned, who}), do: who not in ~w(me none agents my-agents)
  defp named?({:by, who}), do: who != "me"
  defp named?(_), do: false

  # How well a pill fits what's typed: 0 or 1, it's surely meant; 2, it could be; nil, no.
  defp rank(pill, typed, names) do
    label = pill |> ItemQuery.label(names) |> String.downcase()
    named = named?(pill)
    {kind, _} = pill
    written = if named, do: "#{kind}:", else: ItemQuery.token(pill)
    words = String.split(label, ~r/[^\p{L}\p{N}#]+/u, trim: true)

    cond do
      # One letter says too little, and so does "in" or "assigned" without a name after it.
      String.starts_with?(label, typed) or String.starts_with?(written, typed) ->
        cond do
          String.length(typed) < 2 or (named and not String.contains?(typed, " ")) -> 2
          named -> 1
          true -> 0
        end

      # "assigned:be", "list:ho": the name after what it's about.
      named and String.starts_with?(typed, written) ->
        name = String.replace_prefix(typed, written, "")
        if words |> Enum.drop(1) |> Enum.any?(&String.starts_with?(&1, name)), do: 1

      # "today" and "links" on their own mean the pill; a list's or a person's name may be a word to look for.
      not named and String.length(typed) > 2 and typed in words -> 1
      Enum.any?(words, &String.starts_with?(&1, typed)) or tag?(pill, typed) -> 2
      String.contains?(typed, " ") and String.contains?(label, " " <> typed) -> 2
      true -> nil
    end
  end

  defp tag?({:tag, tag}, typed), do: String.starts_with?(tag, typed)
  defp tag?(_, _), do: false
end

defmodule Wx.QueryTyping do
  @moduledoc """
  A search in its field: what it looks for, and what's typed after its pills. The same rules as WxCore's `QueryTyping`;
  `fixtures/query_typing.json` has the cases both must pass. Each function takes and gives `{query, text}`.
  """
  alias Wx.{ItemQuery, QueryWords}

  @starts ~w(who: due: is: kind: assigned: by: list: tag: #)

  @doc "The field says this now. A pill written out (\"due:today \") becomes one, and leaves the text."
  def type(%ItemQuery{} = query, text) do
    typed = read(text)
    left = cond do
      typed.pills == [] -> text
      typed.words == "" -> ""
      true -> typed.words <> " "
    end

    {Enum.reduce(typed.pills, %{query | words: typed.words}, &ItemQuery.add(&2, &1)), left}
  end

  @doc "Takes an offered pill: what was typed for it goes."
  def take(%ItemQuery{} = query, %{pill: pill, rest: rest}),
    do: {ItemQuery.add(%{query | words: rest}, pill), if(rest == "", do: "", else: rest <> " ")}

  @doc "Return: takes the pill that was surely meant, or one written out; nil when there's neither."
  def enter(%ItemQuery{} = query, text, names) do
    with [%{sure: true} = offer | _] <- QueryWords.suggestions(text, query, names) do
      take(query, offer)
    else
      _ ->
        all = ItemQuery.parse(text)
        if all.pills != [], do: {Enum.reduce(all.pills, %{query | words: all.words}, &ItemQuery.add(&2, &1)), all.words}
    end
  end

  @doc "The query changed elsewhere (Save, Use Default, another device): what's typed stays when it says the same."
  def show(%ItemQuery{} = query, text), do: if(read(text).words == query.words, do: text, else: query.words)

  @doc """
  What's typed, as a search: a pill written out ("due:today") counts once a space follows it, and one that's half
  written ("due:to") is no word to look for.
  """
  def read(text) do
    last = text |> String.split() |> List.last()

    if last && not (text =~ ~r/\s\z/u) do
      query = text |> String.replace_suffix(last, "") |> ItemQuery.parse()
      half = last |> String.downcase() |> String.starts_with?(@starts)
      if half, do: query, else: %{query | words: String.trim(query.words <> " " <> last)}
    else
      ItemQuery.parse(text)
    end
  end
end
