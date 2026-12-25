defmodule Wx.MixedAdd do
  @moduledoc """
  Smart add in a mixed list (fixtures/mixed_add.json, shared with WxCore's
  MixedAdd): "/todo" at the start makes a to-do of the rest, whatever it holds (new
  lines become spaces). "page:" or "/page" at the start makes a page item (kind page):
  all of the rest is its title, unless a ";" or a new line splits it, and then
  what's after is its page's text. Text on several lines is a page item too (a
  to-do's title is one line), split at the first new line. Nothing is cut or
  guessed. A URL at the start or end becomes a link titled by the words beside
  it, a standalone "!" stars it, anything else is a to-do read by quick add,
  however long.
  """

  defstruct kind: "todo", title: "", url: nil, page: nil, starred: false, quick: nil

  @url ~r/https?:\/\/\S+/

  @doc "`dates` as `Wx.QuickAdd.reading/4` takes it (`:read`, or `{:tapped, quick}` from an add field), `languages` as `Wx.QuickAdd.parse/4`."
  def parse(input, now \\ DateTime.utc_now(), offset_seconds \\ 0, dates \\ :read, languages \\ []) do
    {text, starred} = input |> String.trim() |> bang()

    todo = command("/todo", text)
    rest = page_prefix(text)

    cond do
      todo not in [nil, ""] ->
        todo = todo |> String.split("\n") |> Enum.map_join(" ", &String.trim/1)
        quick = Wx.QuickAdd.reading(todo, dates, now, offset_seconds, languages)
        %__MODULE__{kind: "todo", title: quick.title, starred: starred or quick.starred, quick: quick}

      rest not in [nil, ""] ->
        {title, page} = split(rest, [";", "\n"])
        %__MODULE__{kind: "page", title: title, page: page, starred: starred}

      String.contains?(text, "\n") ->
        {title, page} = split(text, ["\n"])
        %__MODULE__{kind: "page", title: title, page: page, starred: starred}

      url = link_url(text) ->
        rest = text |> String.replace(url, "", global: false) |> String.trim() |> String.replace(~r/\s+/, " ")
        %__MODULE__{kind: "link", title: if(rest == "", do: host(url), else: rest), url: url, starred: starred}

      true ->
        quick = Wx.QuickAdd.reading(text, dates, now, offset_seconds, languages)
        %__MODULE__{kind: "todo", title: quick.title, starred: starred or quick.starred, quick: quick}
    end
  end

  # What follows "page:" or "/page" (then a space, a colon, a new line or nothing), any case
  # (a line break right after it goes with it: it doesn't split).
  defp page_prefix(text) do
    down = String.downcase(text)

    cond do
      String.starts_with?(down, "page:") -> text |> String.slice(5..-1//1) |> String.trim()
      true -> command("/page", text)
    end
  end

  # What follows a command such as "/page" (then a space, a colon, a new line or nothing), any case.
  defp command(name, text) do
    n = String.length(name)

    if String.starts_with?(String.downcase(text), name) and String.at(text, n) in [nil, " ", ":", "\n"],
      do: text |> String.slice(n..-1//1) |> String.trim_leading(":") |> String.trim()
  end

  # The title and page text: split at the first of `separators`, each trimmed.
  # No title before it: the page text is the title.
  defp split(text, separators) do
    case String.split(text, separators, parts: 2) do
      [title] ->
        {String.trim(title), nil}

      [title, page] ->
        {title, page} = {String.trim(title), String.trim(page)}

        cond do
          title == "" -> {page, nil}
          page == "" -> {title, nil}
          true -> {title, page}
        end
    end
  end

  # A link: the text starts or ends with its URL. One in the middle of a sentence stays in a to-do.
  defp link_url(text) do
    case Regex.run(@url, text) do
      [url] -> if String.starts_with?(text, url) or String.ends_with?(text, url), do: url
      _ -> nil
    end
  end

  defp bang(text) do
    {text, a} = if text == "!" or String.starts_with?(text, "! "), do: {text |> String.slice(1..-1//1) |> String.trim(), true}, else: {text, false}
    {text, b} = if String.ends_with?(text, " !"), do: {text |> String.slice(0..-2//1) |> String.trim(), true}, else: {text, false}
    {text, a or b}
  end

  defp host(url) do
    [_, host] = Regex.run(~r/^https?:\/\/([^\/?#]+)/, url)
    String.replace_prefix(host, "www.", "")
  end
end
