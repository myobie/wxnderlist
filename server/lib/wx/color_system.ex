defmodule Wx.ColorSystem do
  @moduledoc """
  The colour system, the same as WxCore's
  `ColorSystem`: a theme is a light and a dark set, each naming colours for a
  fixed list of variables; optional accents fall back along fixed chains, and a
  few colours are derived. Both implementations must reproduce
  fixtures/color-system.json (the theme builder's export) exactly.

  A set is `%{dark: boolean, values: %{"bg.raised" => "#RRGGBB", …}}`. Store
  the set, never the resolved values.
  """

  # A page's divider ("---"): the raised ground mixed toward the text, from 10% up in steps of 1%,
  # until it stands this far from the ground (WCAG contrast), on every theme and appearance.
  @page_rule_contrast 1.6

  @required ~w(bg.sunken bg.base bg.raised bg.selected border.subtle border.base border.selected
               fill.base fill.hover fill.pressed solid.base solid.hover on.solid
               fg.primary fg.secondary fg.tertiary fg.danger)

  @accents ~w(buttons navActive navIcon pills filters detailActions ribbon title due dueToday link navSelected)

  @fallback %{
    "buttons" => "fg.secondary",
    "navActive" => "buttons",
    "navIcon" => "buttons",
    "pills" => "buttons",
    "filters" => "buttons",
    "detailActions" => "buttons",
    "ribbon" => "solid.base",
    "title" => "fg.primary",
    "due" => "fg.secondary",
    "dueToday" => "due",
    "link" => "buttons",
    "navSelected" => "bg.sunken"
  }

  def required, do: @required
  def accents, do: @accents
  def variables, do: @required ++ @accents
  def fallback, do: @fallback

  @doc "A set from its mode and variables (hex upper-cased)."
  def set(dark, values), do: %{dark: dark, values: Map.new(values, fn {k, v} -> {k, String.upcase(v)} end)}

  # The variable an unset accent takes its colour from.
  defp source(id, values) do
    Stream.iterate(@fallback[id], &@fallback[&1])
    |> Enum.find(fn f -> not Map.has_key?(@fallback, f) or Map.has_key?(values, f) end)
  end

  @doc "The set with any missing required variable filled in, as the builder does once for older data."
  def complete(%{values: v} = set) do
    v =
      v
      |> put_new("bg.selected", fn x -> x["fill.base"] end)
      |> put_new("border.selected", fn x -> x["border.base"] end)
      |> put_new("solid.hover", fn x -> mix_ok(x["solid.base"], x["fg.primary"], 0.15) end)
      |> put_new("on.solid", fn x -> mark_on(x, x["solid.base"]) end)
      |> put_new("fg.danger", &danger/1)

    %{set | values: v}
  end

  defp put_new(map, key, fun), do: if(Map.has_key?(map, key), do: map, else: Map.put(map, key, fun.(map)))

  @doc "Every variable, with unset accents taken from their fallbacks."
  def resolve(%{values: values} = set) do
    done = complete(set).values
    Enum.reduce(@accents, done, fn id, acc -> Map.put_new(acc, id, done[source(id, values)]) end)
  end

  @doc "For each unset accent, the variable it resolved to."
  def fallbacks(%{values: values}), do: for(id <- @accents, not Map.has_key?(values, id), into: %{}, do: {id, source(id, values)})

  @doc """
  The set for a card floating over the rows, and everything on it (WxCore's `ColorSet.floating`): in dark, where a shadow
  hardly shows, all its grounds are 3 points of OKLCH lightness nearer white. In light, as it is.
  """
  def floating(%{dark: false} = set), do: set

  def floating(%{values: values} = set) do
    lifted =
      for id <- ~w(bg.raised bg.selected fill.base fill.hover fill.pressed), hex = resolve(set)[id], into: %{} do
        {l, c, h} = oklch(hex)
        {id, color(l + 0.03, c, h)}
      end

    %{set | values: set |> resolve() |> Map.take(Map.keys(values)) |> Map.merge(lifted)}
  end

  # What lies over a floating chat's messages (its box, the round buttons) is see-through, over a stronger blur of them:
  # how much of its own colour it has, and how much of the card's colour lies over the blur (WxCore's surfaceAlpha, surfaceVeil).
  @over_alpha 0.88
  @over_veil 0.4

  @doc """
  The colours of what lies over a floating chat's messages, from its `derived/2` and resolved colours (`WxCore`'s
  `ColorSet.Colors.surface` and `ink`): `over` is the box's and the round buttons', `over-veil` what's under it, `over-pills`
  and `over-words` the buttons' icons and the box's placeholder on it.
  """
  def over(%{dark: dark} = set) do
    v = resolve(set)
    d = derived(set, v)
    ground = v["bg.raised"]
    # Half a step stronger than a bubble's, so it stands out from one beside it.
    fill = hex(Enum.zip_with(rgb(d["fillArea"]), rgb(v["fill.base"]), &((&1 + &2) / 2)))
    own = Enum.zip_with(rgb(fill), rgb(ground), fn c, g -> (c - g * (1 - @over_alpha)) / @over_alpha end) |> Enum.map(&min(255.0, max(0.0, &1)))
    # On the card, and with one of your own messages behind it.
    behind = mix(d["myBubble"], ground, @over_veil)
    grounds = for g <- [ground, behind], do: hex(Enum.zip_with(own, rgb(g), fn c, g -> c * @over_alpha + g * (1 - @over_alpha) end))

    %{
      "over" => "rgba(#{Enum.map_join(own, ",", &js_round/1)},#{@over_alpha})",
      "over-veil" => alpha(ground, @over_veil),
      "over-pills" => ink(v["pills"], grounds, v["fg.primary"], dark),
      "over-words" => ink(v["detailActions"], grounds, v["fg.primary"], dark)
    }
  end

  # `ink`, nearer the text's colour, and then white or black, where it would have less contrast than 4.5.
  defp ink(ink, grounds, text, dark) do
    strongest = if(dark, do: "#FFFFFF", else: "#000000")

    Enum.find_value(0..40, strongest, fn step ->
      t = step / 20
      c = if(t <= 1, do: mix(ink, text, t), else: mix(text, strongest, t - 1))
      if Enum.all?(grounds, &(contrast(c, &1) >= 4.5)), do: c
    end)
  end

  @doc "The derived colours, by their names in the fixture (`derived`)."
  def derived(set), do: derived(set, resolve(set))

  @doc "`derived/1` for a set already resolved with `resolve/1`."
  def derived(%{values: set, dark: dark}, v) do
    on = &mark_on(v, &1)
    auto = not Map.has_key?(set, "buttons")
    auto_filter = auto and not Map.has_key?(set, "filters")
    # A bright accent fills the selected filter itself, unless the theme sets `filters`.
    bright = bright?(v)
    bright_filter = bright and not Map.has_key?(set, "filters")

    filter_on =
      cond do
        bright_filter -> bright_fill(v["link"])
        auto_filter -> v["fg.secondary"]
        true -> v["filters"]
      end

    raised = v["bg.raised"]
    group_fill = mix(v["bg.base"], filter_on, if(dark, do: 0.16, else: 0.12))
    faint = contrast(filter_on, group_fill) < 3
    on_btn = if(auto, do: v["fg.secondary"], else: on.(v["buttons"]))

    %{
      "buttonStyle" => if(auto, do: "neutral", else: "accent"),
      "filterStyle" => if(auto_filter and not bright_filter, do: "neutral", else: "accent"),
      "btn" => if(auto, do: v["fill.base"], else: v["buttons"]),
      "onBtn" => on_btn,
      "btnOn" => if(auto, do: v["fill.pressed"], else: v["buttons"]),
      "onBtnOn" => on_btn,
      "filterOn" => filter_on,
      "onFilterOn" => if(bright_filter, do: readable(v["fg.primary"], filter_on, dark), else: on.(filter_on)),
      "groupFill" => group_fill,
      "groupText" => if(bright_filter and faint, do: v["fg.primary"], else: readable(filter_on, group_fill, dark, 3)),
      "onButtons" => on.(v["buttons"]),
      "onPills" => on.(v["pills"]),
      "onRibbon" => if(Map.has_key?(set, "ribbon"), do: set["on.ribbon"] || on.(v["ribbon"]), else: v["on.solid"]),
      "glass" => alpha(raised, 0.78),
      "rowDone" => alpha(raised, 0.6),
      "danger" => v["fg.danger"],
      "pillsTint" => tint(raised, v["pills"], 0.1),
      "smartChipBg" => mix(raised, v["buttons"], if(dark, do: 0.2, else: 0.12)),
      "smartRing" => alpha(v["buttons"], 0.45),
      "dropBg" => alpha(v["buttons"], 0.06),
      "fileIcon" => mix(v["fill.base"], v["buttons"], 0.1),
      "toastBg" => if(dark, do: mix(raised, "#FFFFFF", 0.86), else: mix(v["fg.primary"], "#000000", 0.35)),
      "toastFg" => if(dark, do: "#141414", else: "#FFFFFF"),
      "scrim" => alpha(v["bg.base"], 0.55),
      "widgetBg" => mix(mix(v["bg.base"], raised, 0.45), v["buttons"], if(dark, do: 0.08, else: 0.05)),
      "pageRule" => rule(raised, v["fg.primary"], @page_rule_contrast)
    }
    |> Map.merge(template(set, v, dark, bright))
  end

  # ── The contrast template ────────────────────────────────────────────────
  # How strong each surface and its text are, worked out the same way for every theme, in OKLCH
  # lightness (a point is 0.01). What each colour is for is with its name in WxCore's `ColorSet.Colors`,
  # and why each rule is so in its `ColorTemplate`.

  defp template(set, v, dark, bright) do
    set_fill = set_fill(v, dark, bright)
    late_fill = late_fill(v, dark)
    own_nav = Map.has_key?(set, "navSelected")
    nav_fill = if bright and not own_nav, do: faint_fill(v, "bg.base", 0.05, 0.10), else: v["navSelected"]
    nav_ink = if bright or own_nav, do: accent_ink(v, nav_fill, dark, bright)

    %{
      "fillArea" => area(v),
      "setFill" => set_fill,
      "setText" => accent_ink(v, set_fill, dark, bright),
      "lateFill" => late_fill,
      "lateText" => readable(v["fg.danger"], late_fill, dark),
      "emptyRule" => empty_rule(v, dark),
      "fillOnSelected" => on_selected(v["fill.base"], v, dark),
      "fillHoverOnSelected" => on_selected(v["fill.hover"], v, dark),
      "navFill" => nav_fill,
      "navText" => nav_ink || v["navActive"],
      "navCount" => nav_ink || v["fg.secondary"],
      "unreadCount" => if(bright, do: v["fg.primary"], else: v["link"]),
      "myBubble" => my_bubble(v, dark, bright)
    }
  end

  defp area(v) do
    {card, card_chroma, _} = oklch(v["bg.raised"])
    {fill, fill_chroma, hue} = oklch(v["fill.base"])
    chroma = if fill_chroma > card_chroma, do: card_chroma + (fill_chroma - card_chroma) * 5 / 8, else: fill_chroma
    step = 0.05 - max(0.0, chroma - card_chroma) / 2
    if abs(fill - card) > step, do: color(card + if(fill < card, do: -step, else: step), chroma, hue), else: v["fill.base"]
  end

  defp my_bubble(v, dark, bright) do
    others = area(v)
    {l, chroma, fill_hue} = oklch(others)
    {_, _, hue} = oklch(v["solid.base"])

    if not bright and chroma > 0.01 and abs(turn(hue, fill_hue)) < 15,
      do: color(l + if(dark, do: 0.025, else: -0.025), 0.038, hue + max(-55, min(55, turn(hue, 250)))),
      else: accent_bubble(v, others, 6)
  end

  defp accent_bubble(v, others, percent) do
    mixed = &mix(v["bg.raised"], v["solid.base"], &1 / 100)

    if percent < 50 and apart(mixed.(percent), others) < 0.05 and contrast(v["fg.primary"], mixed.(percent + 1)) >= 4,
      do: accent_bubble(v, others, percent + 1),
      else: mixed.(percent)
  end

  # The shorter way round between two hues, in degrees (-180 to 180).
  defp turn(from, to) do
    case to - from do
      d when d > 180 -> d - 360
      d when d < -180 -> d + 360
      d -> d
    end
  end

  defp empty_rule(v, dark) do
    {_, chroma, hue} = oklch(v["border.subtle"])
    color(lightness(v["bg.base"]) + if(dark, do: 0.03, else: -0.02), chroma, hue)
  end

  defp on_selected(hex, v, dark) do
    {l, chroma, hue} = oklch(hex)
    least = lightness(v["bg.selected"]) + (lightness(v["fill.base"]) - lightness(v["bg.raised"]))
    if (dark and l < least) or (not dark and l > least), do: color(least, chroma, hue), else: hex
  end

  defp bright?(v), do: contrast(v["link"], v["bg.raised"]) < 3

  defp bright_fill(link) do
    {l, _, hue} = oklch(link)
    if l >= 0.8, do: link, else: color(0.83, 0.18, hue + 4)
  end

  defp faint_fill(v, ground, step, chroma) do
    {_, _, hue} = oklch(bright_fill(v["link"]))
    color(lightness(v[ground]) - step, chroma, max(81.0, hue))
  end

  defp accent(v), do: if(v["navActive"] == v["fg.secondary"], do: v["solid.base"], else: v["navActive"])
  defp accent_ink(v, fill, dark, bright), do: readable(if(bright, do: v["fg.primary"], else: accent(v)), fill, dark)

  defp set_fill(v, _dark, true), do: faint_fill(v, "bg.raised", 0.06, 0.07)

  defp set_fill(v, dark, false) do
    empty = area(v)
    {_, fill_chroma, fill_hue} = oklch(v["fill.base"])
    {_, ink_chroma, hue} = oklch(accent(v))
    chroma = min(ink_chroma, 0.05 + min(0.0, fill_chroma * :math.cos((hue - fill_hue) * :math.pi() / 180)))
    set_fill(lightness(empty), chroma, hue, empty, lightness(v["bg.raised"]), dark)
  end

  defp set_fill(l, chroma, hue, empty, card, dark) do
    out = color(l, chroma, hue)

    if apart(out, empty) < 0.045 and abs(l - card) < 0.07,
      do: set_fill(l + if(dark, do: 0.002, else: -0.002), chroma, hue, empty, card, dark),
      else: out
  end

  defp late_fill(v, dark) do
    {_, chroma, hue} = oklch(v["fg.danger"])
    color(lightness(v["bg.raised"]) + if(dark, do: 0.05, else: -0.05), min(chroma, 0.2) * if(dark, do: 0.25, else: 0.18), hue)
  end

  # How different two colours look: their distance in OKLab.
  defp apart(a, b) do
    {l, c, h} = oklch(a)
    {m, d, i} = oklch(b)
    between = c * c + d * d - 2 * c * d * :math.cos((h - i) * :math.pi() / 180)
    :math.sqrt((l - m) * (l - m) + max(0.0, between))
  end

  # `col` with its lightness moved (hue and chroma kept) until it stands 4.5:1 from `bg`.
  # `target`: 4.5 for words, 3 for an icon.
  defp readable(col, bg, dark, target \\ 4.5) do
    {l, c, h} = oklch(col)
    readable(col, l, c, h, bg, if(dark, do: 0.002, else: -0.002), target)
  end

  defp readable(out, l, c, h, bg, step, target) do
    if contrast(out, bg) < target and l > 0 and l < 1,
      do: readable(color(l + step, c, h), l + step, c, h, bg, step, target),
      else: out
  end

  # ── Text on colour ───────────────────────────────────────────────────────

  @doc "White, the text colour or the well, whichever reads best on `fill` (ties keep the earlier)."
  def mark_on(v, fill) do
    Enum.reduce([v["fg.primary"], v["bg.sunken"]], "#FFFFFF", fn b, a ->
      if contrast(b, fill) > contrast(a, fill), do: b, else: a
    end)
  end

  # The older danger rule, for a set without fg.danger.
  defp danger(v) do
    bg = v["bg.raised"]
    text0 = v["fg.primary"]
    dark = lum_plain(bg) < 0.4
    row = if dark, do: mix(bg, text0, 0.07), else: bg
    text = ensure(text0, row, 4.5, if(dark, do: "#FFFFFF", else: "#000000"))
    ensure(if(dark, do: "#FF7A7A", else: "#C9372C"), row, 4.5, text)
  end

  # ── Colour arithmetic, as the builder does it ────────────────────────────

  defp rgb("#" <> h), do: for(i <- [0, 2, 4], do: String.to_integer(binary_part(h, i, 2), 16) * 1.0)

  defp js_round(v), do: trunc(Float.floor(v + 0.5))

  defp hex(channels), do: "#" <> Enum.map_join(channels, fn v -> v |> js_round() |> Integer.to_string(16) |> String.upcase() |> String.pad_leading(2, "0") end)

  @doc "A straight per-channel sRGB mix."
  def mix(a, b, t), do: Enum.zip_with(rgb(a), rgb(b), fn v, w -> v + (w - v) * t end) |> hex()

  def alpha(h, a) do
    [r, g, b] = Enum.map(rgb(h), &trunc/1)
    "rgba(#{r},#{g},#{b},#{if a == trunc(a), do: trunc(a), else: Float.to_string(a)})"
  end

  defp lum_plain(h) do
    [r, g, b] = Enum.map(rgb(h), &(&1 / 255))
    0.2126 * r + 0.7152 * g + 0.0722 * b
  end

  defp lum(h, threshold) do
    [r, g, b] =
      Enum.map(rgb(h), fn v ->
        x = v / 255
        if x <= threshold, do: x / 12.92, else: :math.pow((x + 0.055) / 1.055, 2.4)
      end)

    0.2126 * r + 0.7152 * g + 0.0722 * b
  end

  defp ratio_with(a, b, threshold) do
    x = lum(a, threshold)
    y = lum(b, threshold)
    (max(x, y) + 0.05) / (min(x, y) + 0.05)
  end

  @doc "WCAG 2 contrast (0.04045 threshold: markOn and the minimums)."
  def contrast(a, b), do: ratio_with(a, b, 0.04045)

  # WCAG 2 contrast with the 0.03928 threshold (pillsTint, danger).
  defp ratio(a, b), do: ratio_with(a, b, 0.03928)

  defp ensure(col, on, target, toward) do
    Enum.find_value(0..20, String.upcase(toward), fn k ->
      m = mix(col, toward, k / 20)
      if ratio(m, on) >= target, do: m
    end)
  end

  @doc "How far a page's divider stands from the page (WCAG contrast): `pageRule`."
  def page_rule_contrast, do: @page_rule_contrast

  defp rule(base, ink, target, t \\ 0.1) do
    if t < 1 and contrast(mix(base, ink, t), base) < target, do: rule(base, ink, target, t + 0.01), else: mix(base, ink, t)
  end

  defp tint(base, ink, t) do
    if t < 0.3 and ratio(mix(base, ink, t), base) < 1.08, do: tint(base, ink, t + 0.01), else: mix(base, ink, t)
  end

  # OkLab, for completing a missing solid.hover (source.js C.mix).

  defp to_lin(v), do: if(v <= 0.04045, do: v / 12.92, else: :math.pow((v + 0.055) / 1.055, 2.4))
  defp to_gam(v), do: if(v <= 0.0031308, do: 12.92 * v, else: 1.055 * :math.pow(v, 1 / 2.4) - 0.055)
  defp cbrt(x), do: :math.pow(x, 1 / 3)

  defp lab(h) do
    [r, g, b] = Enum.map(rgb(h), &to_lin(&1 / 255))
    l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
    m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
    s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)

    [
      0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
      1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
      0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s
    ]
  end

  # OKLCH, the hue in degrees (0 for a grey).
  defp oklch(h) do
    [l, a, b] = lab(h)
    c = :math.sqrt(a * a + b * b)
    hue = if c > 0.000001, do: :math.atan2(b, a) * 180 / :math.pi(), else: 0.0
    {l, if(c > 0.000001, do: c, else: 0.0), if(hue < 0, do: hue + 360, else: hue)}
  end

  defp lightness(h), do: h |> oklch() |> elem(0)

  defp linear(l_, c_, h_) do
    a = c_ * :math.cos(h_ * :math.pi() / 180)
    b = c_ * :math.sin(h_ * :math.pi() / 180)
    l = cube(l_ + 0.3963377774 * a + 0.2158037573 * b)
    m = cube(l_ - 0.1055613458 * a - 0.0638541728 * b)
    s = cube(l_ - 0.0894841775 * a - 1.291485548 * b)

    [
      4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
      -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
      -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s
    ]
  end

  defp cube(x), do: x * x * x
  defp in_gamut?(c), do: Enum.all?(c, &(&1 >= -0.0001 and &1 <= 1.0001))
  defp clamp(x), do: min(1.0, max(0.0, x))

  defp max_chroma(l, _h) when l <= 0 or l >= 1, do: 0.0

  defp max_chroma(l, h) do
    {lo, _} =
      Enum.reduce(1..18, {0.0, 0.4}, fn _, {lo, hi} ->
        mid = (lo + hi) / 2
        if in_gamut?(linear(l, mid, h)), do: {mid, hi}, else: {lo, mid}
      end)

    lo
  end

  defp color(l0, c0, h) do
    l = clamp(l0)
    c = max(0.0, c0)
    lin = linear(l, c, h)
    lin = if in_gamut?(lin), do: lin, else: linear(l, max_chroma(l, h), h)
    lin |> Enum.map(&(clamp(to_gam(clamp(&1))) * 255)) |> hex()
  end

  @doc "A mix in OkLab, pulled into sRGB by lowering chroma."
  def mix_ok(a, b, t) do
    [l1, a1, b1] = lab(a)
    [l2, a2, b2] = lab(b)
    l = l1 + (l2 - l1) * t
    aa = a1 + (a2 - a1) * t
    bb = b1 + (b2 - b1) * t
    h = :math.fmod(:math.atan2(bb, aa) * 180 / :math.pi() + 360, 360)
    color(l, :math.sqrt(aa * aa + bb * bb), h)
  end
end
