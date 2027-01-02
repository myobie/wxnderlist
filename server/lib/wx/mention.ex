defmodule Wx.Mention do
  @moduledoc """
  "@Helper plan the snacks" in the add field assigns the new to-do to the
  member named Helper (an agent then works it) and takes the mention out of
  the title. Names can have spaces: the longest member name the text after
  @ starts with wins (ignoring case, ending at a space or the end); failing
  that, a member's first word; `@"Full Name"` (straight or curly quotes) too.
  fixtures/mentions.json holds the cases both Elixir and Swift check.
  """

  import Ecto.Query, only: [from: 2]

  @doc "Returns `{title, index of the member mentioned or nil}`."
  def extract(title, names) do
    chars = String.graphemes(title)

    chars
    |> Enum.with_index()
    |> Enum.find_value({title, nil}, fn {char, i} ->
      with "@" <- char,
           true <- i == 0 or Enum.at(chars, i - 1) == " ",
           {stop, m} <- name_at(Enum.drop(chars, i + 1), names) do
        rest = (Enum.take(chars, i) ++ [" "] ++ Enum.drop(chars, i + 1 + stop)) |> Enum.join() |> String.split(" ", trim: true) |> Enum.join(" ")
        # A title that's only a mention stays as typed.
        if rest == "", do: {title, nil}, else: {rest, m}
      else
        _ -> nil
      end
    end)
  end

  # The member named at the start of `chars` (just after an @): `{graphemes it takes, index}` or nil.
  # Quoted (straight or curly), or the longest whole name that ends at a space or the end, or a first word.
  defp name_at([q | rest], names) when q in ["\"", "“"] do
    with j when not is_nil(j) <- Enum.find_index(rest, &(&1 in ["\"", "”"])),
         true <- Enum.at(rest, j + 1) in [nil, " "],
         wanted when wanted != "" <- rest |> Enum.take(j) |> Enum.join() |> String.trim() |> String.downcase(),
         m when not is_nil(m) <- Enum.find_index(names, &matches?(&1, wanted)) do
      {j + 2, m}
    else
      _ -> nil
    end
  end

  defp name_at(chars, names) do
    whole =
      names
      |> Enum.with_index()
      |> Enum.flat_map(fn {name, m} ->
        len = length(String.graphemes(name || ""))

        if len > 0 and Enum.at(chars, len) in [nil, " "] and length(Enum.take(chars, len)) == len and
             String.downcase(Enum.join(Enum.take(chars, len))) == String.downcase(name),
           do: [{len, m}],
           else: []
      end)
      |> Enum.max_by(fn {len, m} -> {len, -m} end, fn -> nil end)

    word = Enum.take_while(chars, &(&1 != " "))
    wanted = word |> Enum.join() |> String.downcase()

    cond do
      whole -> whole
      wanted == "" -> nil
      m = Enum.find_index(names, &matches?(&1, wanted)) -> {length(word), m}
      true -> nil
    end
  end

  @doc """
  Who a comment mentions: the indexes of the names it @mentions, each once,
  in the order first mentioned. "@" then a member's whole name (spaces and all:
  the longest that fits, as auto-complete writes it), or else a word that is a
  whole name or a first name. Punctuation around the mention doesn't count
  ("(@Bob)", "@John,"); an email address isn't a mention.
  fixtures/comment_mentions.json holds the cases both sides check.
  """
  def in_comment(text, names) do
    text = text || ""

    ~r/(?:^|\s)[^\p{L}\p{N}@\s]*@/u
    |> Regex.scan(text, return: :index)
    |> Enum.flat_map(fn [{start, length}] ->
      after_at = binary_part(text, start + length, byte_size(text) - start - length)

      case whole_name(after_at, names) || word_name(after_at, names) do
        nil -> []
        i -> [i]
      end
    end)
    |> Enum.uniq()
  end

  @doc """
  Whether a text asks the one called `name`, among a list's `names`: "@Claude (Bob)" doesn't ask Claude (Ann).
  Their own name goes first: a first name two members share asks each of them.
  """
  def asks?(text, name, names), do: 0 in in_comment(text, [name || "" | List.delete(names, name)])

  @doc "The names of everyone on a list, for `asks?/3`."
  def names(list_id), do: list_id |> members() |> Enum.map(&(&1.name || ""))

  # The longest member name `text` starts with (ignoring case), ending at a non-letter.
  defp whole_name(text, names) do
    lower = String.downcase(text)

    names
    |> Enum.with_index()
    |> Enum.filter(fn {name, _} ->
      n = String.downcase(name)
      next = String.slice(lower, String.length(n), 1)
      n != "" and String.starts_with?(lower, n) and not Regex.match?(~r/^[\p{L}\p{N}]/u, next)
    end)
    |> Enum.reduce(nil, fn {name, i}, best ->
      if best == nil or String.length(name) > String.length(Enum.at(names, best)), do: i, else: best
    end)
  end

  # A word (trailing punctuation dropped) that's a member's whole name or first word.
  defp word_name(text, names) do
    wanted = text |> first_word() |> String.downcase()
    if wanted == "", do: nil, else: Enum.find_index(names, &matches?(&1, wanted))
  end

  # Without the punctuation after it.
  defp first_word(text) do
    [word | _] = String.split(text, ~r/\s/u, parts: 2)
    String.replace(word, ~r/[^\p{L}\p{N}_-]+$/u, "")
  end

  @doc "Where a text names one of these people with \"@\" (the \"@\" too), to draw them: `{byte it starts at, bytes}`."
  def ranges(text, names) do
    ~r/(?:^|\s)[^\p{L}\p{N}@\s]*@/u
    |> Regex.scan(text, return: :index)
    |> Enum.flat_map(fn [{start, length}] ->
      at = start + length - 1
      after_at = binary_part(text, at + 1, byte_size(text) - at - 1)

      cond do
        i = whole_name(after_at, names) -> [{at, 1 + byte_size(String.slice(after_at, 0, String.length(Enum.at(names, i))))}]
        word_name(after_at, names) -> [{at, 1 + byte_size(first_word(after_at))}]
        true -> []
      end
    end)
  end

  @doc "Whether a text starts with \"@\" and a member's name, as a message for the list's chat does (`Wx.ListChat.message?/3`)."
  def starts_with?("@" <> rest, names), do: name_at(String.graphemes(rest), names) != nil
  def starts_with?(_text, _names), do: false

  @doc "The accepted members of a list a comment mentions, as `%Wx.User{}`s."
  def mentioned_members(list_id, text) do
    if String.contains?(text || "", "@") do
      users = members(list_id)
      text |> in_comment(Enum.map(users, & &1.name)) |> Enum.map(&Enum.at(users, &1))
    else
      []
    end
  end

  @doc "The accepted members of a list, its shared folder's included."
  def members(list_id) do
    ids =
      Wx.Repo.all(from(m in Wx.ListMembership, where: m.list_id == ^list_id and m.status == "accepted" and is_nil(m.deleted_at), select: m.user_id)) ++
        Wx.Repo.all(
          from(m in Wx.FolderMembership,
            join: l in Wx.List,
            on: l.shared_folder_id == m.shared_folder_id,
            where: l.id == ^list_id and m.status == "accepted" and is_nil(m.deleted_at),
            select: m.user_id
          )
        )

    Wx.Repo.all(from(u in Wx.User, where: u.id in ^Enum.uniq(ids)))
  end

  defp matches?(name, wanted) do
    lower = String.downcase(name || "")
    lower == wanted or List.first(String.split(lower, " ")) == wanted
  end

  @doc "For a new to-do in a list: `{title, assignee_id or nil}` from the list's members."
  def for_list(user, list_id, title) do
    if String.contains?(title, "@") do
      members = Wx.Sync.Reads.memberships_for_list(user, list_id) |> Enum.filter(&(&1.status == "accepted"))
      ids = Enum.map(members, & &1.user_id)
      users = Wx.Repo.all(from(u in Wx.User, where: u.id in ^ids))
      {rest, i} = extract(title, Enum.map(users, & &1.name))
      {rest, i && Enum.at(users, i).id}
    else
      {title, nil}
    end
  end
end
