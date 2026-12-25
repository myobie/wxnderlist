defmodule Wx.DateWords do
  @moduledoc """
  The words quick add reads dates with, in English and the person's other languages
  (fixtures/date_words.json says what each list is for). The Elixir port of WxCore's
  `DateWords`: the patterns here and there are the same.
  """

  # Read at compile time from the shared fixture.
  @path Path.expand("../../../fixtures/date_words.json", __DIR__)
  @external_resource @path
  @languages @path |> File.read!() |> Jason.decode!() |> Map.fetch!("languages")

  @doc ~S{The languages read besides English, of `languages` ("de-DE", "fr"), sorted: ["de", "fr"].}
  def known(languages) do
    languages
    |> Enum.map(&(&1 |> String.downcase() |> String.split(["-", "_"]) |> hd()))
    |> Enum.filter(&(&1 != "en" and Map.has_key?(@languages, &1)))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc "The words for these languages and English."
  def new(languages), do: Enum.map(["en" | known(languages)], &Map.fetch!(@languages, &1))

  @doc "Whether a language besides English is read."
  def others?(words), do: length(words) > 1

  def dotted_numbers?(words), do: Enum.any?(words, & &1["dotted_numbers"])

  @doc ~S{Goes with a date, and leaves the title with it ("on", "am", "bis zum").}
  def before(words), do: any(all(words, "before"))

  def today(words), do: "(?:#{any(all(words, "today"))})"
  def tomorrow(words), do: not_after(all(words, "not_tomorrow_after") ++ all(words, "every")) <> "(?:#{any(all(words, "tomorrow"))})"

  @doc ~S{"Do, 25. Dez": with its weekday, which goes with it.}
  def weekday_day_month(words), do: not_every(words) <> "(?:#{any_weekday(words)})\\.?,?\\s+" <> day_month(words, true)

  @doc ~S{"25 dec", "25. Dez", "1er mai", "25 de diciembre".}
  def day_month(words), do: not_every(words) <> day_month(words, false)

  @doc ~S{"dec 5" (English months only), but not the "August 18" of "5. August 18 Uhr".}
  def month_day(words) do
    months = any(List.flatten(@languages["en"]["months"]))

    "(?<!\\d\\.\\s)" <>
      if(others?(words), do: "(?<!\\d\\s)", else: "") <>
      "(?:(?:#{any_weekday(words)})\\.?,?\\s+)?(#{months})\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?"
  end

  @doc ~S{"25.12.", "Do, 25.12.2026", "25.12.26": day, month and year ("" when there's none).}
  def numbers(words) do
    not_every(words) <>
      "(?:(?:#{any_weekday(words)})\\.?,?\\s+)?(0?[1-9]|[12]\\d|3[01])\\.(0?[1-9]|1[0-2])\\.(\\d{4}|(?<=\\d\\d\\.\\d\\d\\.)\\d{2}|)(?!\\.?\\d)"
  end

  @doc ~S{A weekday on its own in another language than English ("nächsten Montag", "lundi prochain"): next, the weekday, next.}
  def other_weekday(words) do
    next = any(all(words, "next"))
    "((?:#{next})\\s+)?" <> not_every(words) <> "(#{any(all(tl(words), "weekdays"))})(\\s+(?:#{next})|)"
  end

  @doc "Before an English weekday read on its own: not one that's an everyday word in a language that's read (French \"mon\")."
  def not_ordinary(words) do
    case all(words, "ordinary") do
      [] -> ""
      ordinary -> "(?!(?:#{any(ordinary)})(?=[\\s,.;]|$))"
    end
  end

  @doc "1 for January."
  def month(words, word), do: number(words, "months", &(word in &1 or (word <> ".") in &1))

  @doc "1 for Sunday."
  def weekday(words, word), do: number(words, "weekdays", &(word in &1))

  defp number(words, key, fun), do: Enum.find_value(words, fn l -> if i = Enum.find_index(l[key], fun), do: i + 1 end)

  # After a dot, "may" is a month only at the end ("step 5. May need glue").
  defp day_month(words, any_month) do
    {dotted, plain} = words |> all("months") |> Enum.split_with(&String.ends_with?(&1, "."))
    dotted = Enum.map(dotted, &String.trim_trailing(&1, "."))
    month = if any_month, do: "(#{any(plain ++ dotted)})", else: "(#{any(plain)}|(?:#{any(dotted)})(?=\\.))"
    "(\\d{1,2})(?:(?:#{any(all(words, "ordinals"))})?\\s+|\\.\\s*(?!may\\s+\\S))(?:(?:#{any(all(words, "between"))})\\s+)?#{month}\\.?"
  end

  defp any_weekday(words), do: any(all(words, "weekdays") ++ all(words, "short_weekdays"))
  defp not_every(words), do: not_after(all(words, "every"))

  defp all(words, key), do: words |> Enum.map(& &1[key]) |> List.flatten()

  # One of `list`, the longest first ("bis zum" before "bis"). Never empty: nothing matches `(?!)`.
  defp any([]), do: "(?!)"

  defp any(list) do
    list
    |> Enum.uniq()
    |> Enum.sort_by(&{-String.length(&1), &1})
    |> Enum.map_join("|", &(&1 |> String.split(" ") |> Enum.map_join("\\s+", fn w -> Regex.escape(w) end)))
  end

  # Not right after one of `list`.
  defp not_after(list), do: list |> Enum.uniq() |> Enum.sort() |> Enum.map_join(&"(?<!\\s#{String.replace(&1, " ", "\\s")}\\s)")
end
