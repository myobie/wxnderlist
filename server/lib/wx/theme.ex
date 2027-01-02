defmodule Wx.Theme do
  @moduledoc """
  The built-in themes, the same as WxCore's `Theme`: the theme builder's export
  (fixtures/color-system.json, read at compile time), each a light and a dark
  set of `Wx.ColorSystem` variables, plus a font, a completion sound and a
  widget look.

  Themes are per account (the `theme`, `appearance`, `font` and `sound`
  settings). `appearance` picks the set: `system` follows the device (the page
  carries both, switched by `prefers-color-scheme`), `light` or `dark` always.
  The older themes' names are still accepted and show as their successors.
  """

  @fixture Path.expand("../../../fixtures/color-system.json", __DIR__)
  @external_resource @fixture

  @themes (for t <- @fixture |> File.read!() |> Jason.decode!() |> Map.fetch!("themes") do
             %{
               id: t["id"],
               name: t["name"],
               note: t["note"],
               light: Wx.ColorSystem.set(false, t["light"]["set"]),
               dark: Wx.ColorSystem.set(true, t["dark"]["set"])
             }
           end)

  # Each theme's font, completion sound and widget look (WxCore's `Theme.personas`).
  @personas %{
    "classic" => {"rounded", "pop", "soft"},
    "notes" => {"grotesk", "pencil", "outline"},
    "ctp" => {"rounded", "chime", "soft"},
    "rp" => {"serif", "chime", "soft"},
    "ayu" => {"grotesk", "synth", "soft"},
    "everforest" => {"serif", "wood", "soft"},
    "mint" => {"rounded", "pop", "soft"},
    "purple" => {"grotesk", "synth", "solid"}
  }

  # What the older themes became (WxCore's `Theme.formerNames`); any other is Classic.
  @former %{
    "Catppuccin Latte" => "Catppuccin",
    "Catppuccin Macchiato" => "Catppuccin",
    "Rosé Pine Dawn" => "Rosé Pine",
    "Ayu Mirage" => "Ayu",
    "Everforest Dark" => "Everforest",
    "Everforest Light" => "Everforest",
    "Dark Notes" => "Notes"
  }

  # The older themes that were dark (WxCore's `Theme.formerDarkNames`). "Rosé Pine" was too,
  # but it's also a new theme's name.
  @former_dark ["Dark Graphite", "Charcoal", "Solarized Dark", "Panic Mode", "Gotham", "Dracula", "Toothpaste", "Cobalt", "Dieci",
                "Ayu Mirage", "Nord", "Dark Notes", "Lighthaus", "Tokyo Night", "Academia", "Atom", "Catppuccin Macchiato",
                "Shibuya Jazz", "Shibuya Lo-fi", "Everforest Dark"]

  @by_name (for t <- @themes, into: %{} do
              {font, sound, widget} = Map.fetch!(@personas, t.id)
              {t.name, Map.merge(t, %{font: font, sound: sound, widget: widget})}
            end)

  # The checkbox's X in the theme's on-accent colour (CSS can't colour a data URI). The landing
  # page's X, which is the icon's X: arms 3.2 wide on a 24 grid, crossing at the centre and
  # reaching from 6.27 to 17.73, their square ends' corners slightly rounded.
  @x_path "M15.15,6.59 Q15.47,6.27 15.79,6.59 L17.41,8.21 Q17.73,8.53 17.41,8.85 L14.26,12 L17.41,15.15 Q17.73,15.47 17.41,15.79 L15.79,17.41 Q15.47,17.73 15.15,17.41 L12,14.26 L8.85,17.41 Q8.53,17.73 8.21,17.41 L6.59,15.79 Q6.27,15.47 6.59,15.15 L9.74,12 L6.59,8.85 Q6.27,8.53 6.59,8.21 L8.21,6.59 Q8.53,6.27 8.85,6.59 L12,9.74 Z"

  # Each set's colour declarations, worked out once at compile time (`css/3` adds the font):
  # every resolved variable and derived colour as a custom property (`bg.raised` as
  # `--bg-raised`, `onBtn` as `--on-btn`), then the tick and `color-scheme`.
  colours = fn set ->
    resolved = Wx.ColorSystem.resolve(set)
    derived = set |> Wx.ColorSystem.derived(resolved) |> Map.drop(~w(buttonStyle filterStyle danger))
    resolved |> Map.take(Wx.ColorSystem.variables()) |> Map.merge(derived)
  end

  declared = fn vars ->
    vars
    |> Enum.sort()
    |> Enum.map_join("; ", fn {k, v} -> "--#{k |> String.replace(".", "-") |> String.replace(~r/([A-Z])/, "-\\1") |> String.downcase()}: #{v}" end)
  end

  @colours (for t <- @themes, {mode, set} <- [{"light", t.light}, {"dark", t.dark}], into: %{} do
              resolved = Wx.ColorSystem.resolve(set)
              vars = declared.(colours.(set))

              svg = ~s(<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24'><path d='#{@x_path}' fill='#{resolved["on.solid"]}'/></svg>)
              svg = svg |> String.replace("#", "%23") |> String.replace("<", "%3C") |> String.replace(">", "%3E")
              {{t.id, mode}, {vars, ~s[--tick: url("data:image/svg+xml,#{svg}"); color-scheme: #{mode}]}}
            end)

  # And what's different on a card that floats over the rows (a list's chat), with its shadow: a colour, and how strong the
  # wide and the close one are (WxCore's FloatingShadow).
  @shadows %{"light" => %{"shade" => "52 38 26", "far" => 0.17, "near" => 0.06}, "dark" => %{"shade" => "0 0 0", "far" => 0.2, "near" => 0.08}}
  @floating (for t <- @themes, {mode, set} <- [{"light", t.light}, {"dark", t.dark}], into: %{} do
               floating = Wx.ColorSystem.floating(set)
               own = colours.(set)
               changed = Map.reject(colours.(floating), fn {k, v} -> own[k] == v end)
               {{t.id, mode}, declared.(changed |> Map.merge(Wx.ColorSystem.over(floating)) |> Map.merge(@shadows[mode]))}
             end)

  @fonts %{
    "rounded" => "ui-rounded, 'SF Pro Rounded', -apple-system, system-ui, sans-serif",
    "serif" => "'New York', ui-serif, Charter, Georgia, serif",
    "mono" => "ui-monospace, 'SF Mono', Menlo, monospace",
    "grotesk" => "-apple-system, 'SF Pro Text', 'Helvetica Neue', system-ui, sans-serif"
  }

  @sounds %{
    "pop" => %{label: "Pop", type: "sine", notes: [784, 1175], gap: 0.06, len: 0.18, vol: 0.14},
    "paper" => %{label: "Paper", type: "triangle", notes: [523, 392], gap: 0.05, len: 0.12, vol: 0.12},
    "typewriter" => %{label: "Typewriter", type: "square", notes: [1760, 2637], gap: 0.03, len: 0.04, vol: 0.05},
    "synth" => %{label: "Synth", type: "sawtooth", notes: [440, 659, 880], gap: 0.06, len: 0.16, vol: 0.05},
    "wood" => %{label: "Wood", type: "sine", notes: [330, 495], gap: 0.05, len: 0.1, vol: 0.2},
    "arcade" => %{label: "Arcade", type: "square", notes: [659, 988, 1319], gap: 0.05, len: 0.08, vol: 0.05},
    "chime" => %{label: "Chime", type: "sine", notes: [1047, 1319, 1568], gap: 0.08, len: 0.5, vol: 0.08},
    "pencil" => %{label: "Pencil", type: "triangle", notes: [1568], gap: 0, len: 0.06, vol: 0.08}
  }

  def default_name, do: "Classic"
  def names, do: Enum.map(@themes, & &1.name)
  def former_names, do: @former

  @doc "The `appearance` for someone who never chose one: `dark` on an older dark theme (as they left it), else `system`."
  def default_appearance(theme_name), do: if(theme_name in @former_dark, do: "dark", else: "system")
  def fonts, do: @fonts
  def sounds, do: @sounds

  @doc "A theme by name (an older theme's successor; Classic when unknown): its sets and personality."
  def get(name), do: Map.get(@by_name, Map.get(@former, name, name)) || Map.fetch!(@by_name, default_name())

  @doc """
  The settings to write, in order, to choose the theme `name`, given the stored
  `theme` and `font` (nil when never set): the theme, and first, while the font
  follows the theme, the font shown now. So choosing a theme never changes the
  font (fixtures/theme-choice.json, like WxCore's `settingsToChoose`).
  Choosing the theme already shown writes nothing.
  """
  def settings_to_choose(theme, font_choice, name) do
    current = get(theme)
    chosen = get(name)

    cond do
      chosen.id == current.id -> []
      Map.has_key?(@fonts, font_choice) -> [{"theme", chosen.name}]
      true -> [{"font", current.font}, {"theme", chosen.name}]
    end
  end

  @doc "The theme's set for a mode (`\"light\"` or `\"dark\"`)."
  def set(name, "dark"), do: get(name).dark
  def set(name, _), do: get(name).light

  @doc "The CSS font family for a `font` setting: the chosen one, or the theme's own."
  def font(name, choice), do: @fonts[choice] || @fonts[get(name).font]

  @doc """
  The declarations for one of a theme's sets: every resolved variable as a CSS
  custom property (`bg.raised` as `--bg-raised`, `navSelected` as
  `--nav-selected`), the derived colours (`--btn`, `--on-btn`,
  `--pills-tint`…), the font as `--font`, the checkbox's tick as `--tick`, and
  `color-scheme`.
  """
  def css(name, font_choice \\ "theme", mode \\ "light") do
    theme = get(name)
    font = font(name, font_choice)
    {vars, rest} = Map.fetch!(@colours, {theme.id, if(mode == "dark", do: "dark", else: "light")})
    agents = if(mode == "dark", do: Wx.AgentColors.dark(), else: Wx.AgentColors.light())
    "#{vars}; --font: #{font}; #{rest}; " <> Enum.map_join(agents, "; ", fn {k, v} -> "--agent-#{k}: #{v}" end)
  end

  @doc """
  The page's theme stylesheet for `selector`: the light or dark set, or for
  `system` the light set with the dark one under `prefers-color-scheme: dark`.
  Built only from the built-in themes and fonts, so it's safe to put in a
  `<style>` unescaped.
  """
  def stylesheet(selector, name, font_choice \\ "theme", mode \\ "system"), do: rules(selector, mode, &css(name, font_choice, &1))

  @doc "`stylesheet/4` for a card that floats over the rows, inside what that's for: only what's different there."
  def floating_stylesheet(selector, name, mode \\ "system") do
    id = get(name).id
    rules(selector, mode, &Map.fetch!(@floating, {id, &1}))
  end

  defp rules(selector, mode, css) when mode in ["light", "dark"], do: "#{selector} { #{css.(mode)} }"
  defp rules(selector, _system, css), do: "#{selector} { #{css.("light")} }\n@media (prefers-color-scheme: dark) { #{selector} { #{css.("dark")} } }"
end
