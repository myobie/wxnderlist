defmodule Wx.QuickAdd do
  @moduledoc """
  Quick add, the Elixir port of `WxCore.QuickAdd` (the web and remote MCP use
  it). Both must pass `fixtures/quick_add.json`. See the Swift file for the
  phrases understood; the matching rules here mirror it step by step.
  """

  defstruct title: "", due_date: nil, remind_at: nil, recurrence_type: nil, recurrence_interval: nil, recurrence_days: nil, starred: false, tags: []

  @weekdays ~w(sunday monday tuesday wednesday thursday friday saturday)
  @weekday_pattern "(sun|mon|tue|tues|wed|thu|thur|thurs|fri|sat)(?:day|nesday|sday|urday)?"
  @any_weekday "(?:sun|mon|tue|tues|wed|thu|thur|thurs|fri|sat)(?:day|nesday|sday|urday)?"

  def hashtags(text) do
    ~r/(?:^|\s)#([\p{L}\p{N}_-]+)/u
    |> Regex.scan(text, capture: :all_but_first)
    |> Enum.map(fn [t] -> String.downcase(t) end)
    |> Enum.uniq()
  end

  @doc """
  `now` is a UTC DateTime; `offset_seconds` how far local time is ahead of UTC.
  `dates: false` reads no dates, times or repeats (their words stay in the title);
  `star: false` leaves a `*` or `!` in it. `languages`: the person's (`Wx.Web.languages/1`),
  read besides English.
  """
  def parse(input, now \\ DateTime.utc_now(), offset_seconds \\ 0, opts \\ []) do
    local_now = DateTime.add(now, offset_seconds) |> DateTime.to_naive()
    today = NaiveDateTime.to_date(local_now)
    state = %{text: " " <> input <> " ", due: nil, time: nil, result: %__MODULE__{title: input}}

    state =
      if Keyword.get(opts, :dates, true),
        do: state |> repeats(today) |> dates(today, Wx.DateWords.new(Keyword.get(opts, :languages, []))) |> times(),
        else: state

    state = if Keyword.get(opts, :star, true), do: star(state), else: state
    finish(state, input, today, local_now, offset_seconds)
  end

  @doc """
  A date, time or repeat in `input` for the add fields to offer, never taken on its own:
  `{label, quick}` ("Tomorrow at 5 PM · Weekly"; the dates, and the title with their words
  taken out, a star or tags as typed), or nil (none, or nothing would be left of the title).
  """
  def suggestion(input, now \\ DateTime.utc_now(), offset_seconds \\ 0, languages \\ []) do
    quick = parse(input, now, offset_seconds, star: false, languages: languages)

    if (quick.due_date || quick.remind_at || quick.recurrence_type) && quick.title != input |> String.split() |> Enum.join(" "),
      do: {label(quick, now, offset_seconds), quick}
  end

  @doc "Today and Tomorrow for what's typed, to tap when no date is (the words stay): `{label, quick}` each."
  def quick_dates(input, now \\ DateTime.utc_now(), offset_seconds \\ 0) do
    today = now |> DateTime.add(offset_seconds) |> DateTime.to_date()

    for days <- [0, 1] do
      quick = %__MODULE__{title: input, due_date: today |> Date.add(days) |> Date.to_iso8601()}
      {label(quick, now, offset_seconds), quick}
    end
  end

  @doc """
  How an add reads dates: `:read` from its words (MCP, mail-in), or `{:tapped, quick}`
  only from the suggestion tapped in an add field (nil: none was).
  """
  def reading(input, dates, now \\ DateTime.utc_now(), offset_seconds \\ 0, languages \\ [])
  def reading(input, :read, now, offset_seconds, languages), do: parse(input, now, offset_seconds, languages: languages)
  def reading(input, {:tapped, accepted}, now, offset_seconds, _languages), do: adding(input, accepted, now, offset_seconds)

  @doc "What an add field adds: its words as typed (a star and tags read, no dates), with the tapped suggestion's dates (nil: none)."
  def adding(input, accepted, now \\ DateTime.utc_now(), offset_seconds \\ 0) do
    quick = parse(input, now, offset_seconds, dates: false)

    case accepted do
      nil -> quick
      a -> %{quick | due_date: a.due_date, remind_at: a.remind_at, recurrence_type: a.recurrence_type, recurrence_interval: a.recurrence_interval, recurrence_days: a.recurrence_days}
    end
  end

  @months_short ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)

  @doc """
  The suggestion's words: "Today", "Tomorrow", "Friday" (this week), "Dec 12" (", 2027" in another
  year), "at 5 PM", then " · Daily"… or "Every 2 weeks".
  """
  def label(quick, now \\ DateTime.utc_now(), offset_seconds \\ 0) do
    today = now |> DateTime.add(offset_seconds) |> DateTime.to_date()

    day =
      with d when is_binary(d) <- quick.due_date, {:ok, date} <- Date.from_iso8601(d) do
        case Date.diff(date, today) do
          0 -> "Today"
          1 -> "Tomorrow"
          n when n in 2..6 -> Calendar.strftime(date, "%A")
          _ -> "#{Enum.at(@months_short, date.month - 1)} #{date.day}" <> if(date.year == today.year, do: "", else: ", #{date.year}")
        end
      else
        _ -> nil
      end

    time =
      with at when is_binary(at) <- quick.remind_at, {:ok, utc, _} <- DateTime.from_iso8601(at) do
        local = DateTime.add(utc, offset_seconds)
        h = rem(local.hour, 12)
        h = if h == 0, do: 12, else: h
        clock = if local.minute == 0, do: "#{h}", else: "#{h}:#{String.pad_leading("#{local.minute}", 2, "0")}"
        clock <> if(local.hour < 12, do: " AM", else: " PM")
      else
        _ -> nil
      end

    when_ =
      case {day, time} do
        {nil, nil} -> nil
        {nil, t} -> "At " <> t
        {d, nil} -> d
        {d, t} -> d <> " at " <> t
      end

    every = quick.recurrence_type && Wx.When.repeat_label(quick.recurrence_type, quick.recurrence_interval, quick.recurrence_days)

    [when_, every] |> Enum.reject(&is_nil/1) |> Enum.join(" · ")
  end

  # Removes the first match of `pattern` (case-insensitive), and a word of `before` in front of
  # it, and returns {captures, state}.
  defp take(state, pattern, before \\ "on|by|due|at") do
    re = Regex.compile!("(?<=\\s)(?:(?:#{before})\\s+)?" <> pattern <> "(?=[\\s,.;]|$)", "iu")

    case Regex.run(re, state.text, return: :index) do
      nil ->
        {nil, state}

      [{start, len} | groups] ->
        captures = Enum.map(groups, fn
          {-1, 0} -> ""
          {s, l} -> state.text |> binary_part(s, l) |> String.downcase()
        end)

        text = binary_part(state.text, 0, start) <> " " <> binary_part(state.text, start + len, byte_size(state.text) - start - len)
        {captures, %{state | text: text}}
    end
  end

  defp weekday_number(s), do: Enum.find_index(@weekdays, &String.starts_with?(&1, String.slice(s, 0, 3))) + 1

  # Calendar weekday 1 = Sunday … 7 = Saturday, like Swift's Calendar.
  defp weekday(date), do: rem(Date.day_of_week(date), 7) + 1

  defp next_weekday(today, wd, strictly_after) do
    start = if strictly_after, do: Date.add(today, 1), else: today
    Enum.find(0..7, &(weekday(Date.add(start, &1)) == wd)) |> then(&Date.add(start, &1))
  end

  defp upcoming(today, month, day) do
    Enum.find_value([today.year, today.year + 1], fn y ->
      case clamped(y, month, day) do
        nil -> nil
        d -> if Date.compare(d, today) != :lt, do: d
      end
    end)
  end

  # A day past the end of its month is the month's last day ("the 31st" in
  # November, "feb 30"); an impossible month is no date (as in Swift).
  defp clamped(year, month, day) when month in 1..12 do
    last = Calendar.ISO.days_in_month(year, month)
    Date.new!(year, month, day |> max(1) |> min(last))
  end

  defp clamped(_year, _month, _day), do: nil

  defp unit("d" <> _), do: "day"
  defp unit("w" <> _), do: "week"
  defp unit("m" <> _), do: "month"
  defp unit(_), do: "year"

  defp put(state, fields), do: %{state | result: struct(state.result, fields)}

  defp repeats(state, today) do
    # Several weekdays ("every mon and thu"): a weekly repeat on them, due on the soonest.
    with {nil, state} <- take(state, "every\\s+(other\\s+)?(" <> @any_weekday <> "(?:\\s*(?:,\\s*(?:and\\s+|&\\s*)?|and\\s+|&\\s*)" <> @any_weekday <> ")+)") |> on(fn [other, list], s ->
           wds = list |> String.downcase() |> String.split(~r/[^a-z]+/, trim: true) |> Enum.reject(&(&1 == "and")) |> Enum.map(&weekday_number/1) |> Enum.uniq()
           due = wds |> Enum.map(&next_weekday(today, &1, false)) |> Enum.min(Date)
           iso = wds |> Enum.map(&if(&1 == 1, do: 7, else: &1 - 1)) |> Enum.sort()
           s |> put(recurrence_type: "week", recurrence_interval: if(other == "", do: 1, else: 2), recurrence_days: iso) |> Map.put(:due, due)
         end),
         {nil, state} <- take(state, "every\\s+(?:other\\s+)?" <> @weekday_pattern) |> on(fn [wd], s ->
           other = state.result.title |> String.downcase() |> String.contains?("every other")
           s |> put(recurrence_type: "week", recurrence_interval: if(other, do: 2, else: 1)) |> Map.put(:due, next_weekday(today, weekday_number(wd), false))
         end),
         {nil, state} <- take(state, "every\\s+month\\s+on\\s+the\\s+(\\d{1,2})(?:st|nd|rd|th)?") |> on(fn [day], s ->
           day = String.to_integer(day)
           d = clamped(today.year, today.month, day)
           d =
             if Date.compare(d, today) == :lt do
               if today.month == 12, do: clamped(today.year + 1, 1, day), else: clamped(today.year, today.month + 1, day)
             else
               d
             end
           s |> put(recurrence_type: "month", recurrence_interval: 1) |> Map.put(:due, d)
         end),
         {nil, state} <- take(state, "every\\s+(\\d{1,4})\\s+(day|week|month|year)s?") |> on(fn [n, u], s ->
           put(s, recurrence_type: unit(u), recurrence_interval: max(1, String.to_integer(n)))
         end),
         {nil, state} <- take(state, "every\\s+(other\\s+)?(day|week|month|year)") |> on(fn [other, u], s ->
           put(s, recurrence_type: unit(u), recurrence_interval: if(other == "", do: 1, else: 2))
         end),
         {nil, state} <- take(state, "(daily|weekly|monthly|yearly|annually)") |> on(fn [w], s ->
           put(s, recurrence_type: if(w == "annually", do: "year", else: unit(w)), recurrence_interval: 1)
         end) do
      state
    else
      {:done, state} -> state
    end
  end

  # Runs `fun` when a take matched; signals the `with` chain to stop.
  defp on({nil, state}, _fun), do: {nil, state}
  defp on({captures, state}, fun), do: {:done, fun.(captures, state)}

  defp dates(%{due: due} = state, _today, _words) when not is_nil(due), do: state

  defp dates(state, today, words) do
    before = Wx.DateWords.before(words)
    named = fn s, d, m -> %{s | due: upcoming(today, Wx.DateWords.month(words, m), String.to_integer(d))} end

    with {nil, state} <- take(state, Wx.DateWords.today(words), before) |> on(fn _, s -> %{s | due: today} end),
         {nil, state} <- take(state, "tonight") |> on(fn _, s -> %{s | due: today, time: {20, 0}} end),
         {nil, state} <- take(state, Wx.DateWords.tomorrow(words), before) |> on(fn _, s -> %{s | due: Date.add(today, 1)} end),
         {nil, state} <- take(state, "next\\s+week") |> on(fn _, s -> %{s | due: next_weekday(today, 2, true)} end),
         {nil, state} <- take(state, "in\\s+(\\d+|a|an|one|two|three)\\s+(day|week|month|year)s?") |> on(fn [n, u], s ->
           n = %{"a" => 1, "an" => 1, "one" => 1, "two" => 2, "three" => 3}[n] || String.to_integer(n)
           due = case unit(u) do
             "day" -> Date.add(today, n)
             "week" -> Date.add(today, 7 * n)
             "month" -> Date.shift(today, month: n)
             "year" -> Date.shift(today, year: n)
           end
           %{s | due: due}
         end),
         {nil, state} <- take(state, "(\\d{4})-(\\d{2})-(\\d{2})", before) |> on(fn [y, m, d], s ->
           %{s | due: clamped(String.to_integer(y), String.to_integer(m), String.to_integer(d))}
         end),
         {nil, state} <- take(state, Wx.DateWords.weekday_day_month(words), before) |> on(fn [d, m], s -> named.(s, d, m) end),
         {nil, state} <- take(state, Wx.DateWords.month_day(words), before) |> on(fn [m, d], s -> named.(s, d, m) end),
         {nil, state} <- take(state, Wx.DateWords.day_month(words), before) |> on(fn [d, m], s -> named.(s, d, m) end),
         {nil, state} <- numbers(state, words, before) |> on(fn [d, m, y], s ->
           {d, m} = {String.to_integer(d), String.to_integer(m)}

           due =
             case y do
               "" -> upcoming(today, m, d)
               <<_, _>> -> clamped(2000 + String.to_integer(y), m, d)
               _ -> clamped(String.to_integer(y), m, d)
             end

           %{s | due: due}
         end),
         {nil, state} <- take(state, "(next\\s+)?" <> Wx.DateWords.not_ordinary(words) <> @weekday_pattern, before) |> on(fn [nxt, wd], s ->
           %{s | due: next_weekday(today, weekday_number(wd), nxt != "")}
         end),
         {nil, state} <- other_weekday(state, words, before) |> on(fn [nxt, wd, after_], s ->
           %{s | due: next_weekday(today, Wx.DateWords.weekday(words, wd), nxt != "" or after_ != "")}
         end) do
      state
    else
      {:done, state} -> state
    end
  end

  # "25.12." only where it's how dates are written.
  defp numbers(state, words, before),
    do: if(Wx.DateWords.dotted_numbers?(words), do: take(state, Wx.DateWords.numbers(words), before), else: {nil, state})

  defp other_weekday(state, words, before),
    do: if(Wx.DateWords.others?(words), do: take(state, Wx.DateWords.other_weekday(words), before), else: {nil, state})

  defp times(%{time: t} = state) when not is_nil(t), do: state

  defp times(state) do
    with {nil, state} <- take(state, "noon") |> on(fn _, s -> %{s | time: {12, 0}} end),
         {nil, state} <- take(state, "(\\d{1,2})(?::(\\d{2}))?\\s*(am|pm)") |> on(fn [h, m, ampm], s ->
           h = rem(String.to_integer(h), 12) + if(ampm == "pm", do: 12, else: 0)
           %{s | time: {h, if(m == "", do: 0, else: String.to_integer(m))}}
         end),
         {nil, state} <- take(state, "at\\s+(\\d{1,2}):(\\d{2})") |> on(fn [h, m], s ->
           %{s | time: {String.to_integer(h), String.to_integer(m)}}
         end) do
      state
    else
      {:done, state} -> state
    end
  end

  defp star(state) do
    case take(state, "[*!]") do
      {nil, state} -> state
      {_, state} -> put(state, starred: true)
    end
  end

  defp finish(state, input, today, local_now, offset) do
    state =
      case state.time do
        {h, m} when h < 24 and m < 60 ->
          day = state.due || today
          at = NaiveDateTime.new!(day, Time.new!(h, m, 0))
          at = if is_nil(state.due) and NaiveDateTime.compare(at, local_now) != :gt, do: NaiveDateTime.add(at, 86_400), else: at
          utc = at |> DateTime.from_naive!("Etc/UTC") |> DateTime.add(-offset)
          %{state | due: NaiveDateTime.to_date(at)} |> put(remind_at: DateTime.to_iso8601(utc))

        _ ->
          state
      end

    title =
      state.text
      |> String.split()
      |> Enum.join(" ")
      |> String.replace(~r/^[ ,;]+|[ ,;]+$/, "")

    title = if title == "", do: String.trim(input), else: title
    result = struct(state.result, title: title, tags: hashtags(title), due_date: state.due && Date.to_iso8601(state.due))
    result
  end
end
