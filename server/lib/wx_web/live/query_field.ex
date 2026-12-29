defmodule WxWeb.QueryField do
  @moduledoc """
  A search's field, where a list has its add field: its pills, what's typed after them, the pills offered for it
  (`Wx.QueryWords`), and what can be done with the search. `state/2` is all it's drawn from. Keys go through the
  QueryField hook (assets/js/query_field.js) to `WxWeb.AppLive`, which changes the search.
  """
  use WxWeb, :html
  alias Wx.{ItemQuery, QueryWords}

  @doc """
  What the field shows for `query` in `view`. `kept`: what it looks for as it's saved (nil for a new search);
  `text`: what's typed; `offers`: the pills offered (nil: none now), `at` the chosen one's place in them.
  """
  def state(view, query, kept, %{text: text, offers: offers, at: at, labels: labels}) do
    changed = if kept, do: query != kept, else: not ItemQuery.empty?(query)
    smart = with({:smart, kind} <- view, do: kind, else: (_ -> nil))
    fixed = if smart, do: ItemQuery.fixed(query, smart), else: []

    %{
      pills: for(p <- query.pills, do: %{token: ItemQuery.token(p), label: ItemQuery.label(p, labels), stays: p in fixed}),
      text: text,
      offers: for({o, i} <- Enum.with_index(offers || []), do: o |> Map.put(:token, ItemQuery.token(o.pill)) |> Map.put(:on, i == at)),
      save:
        cond do
          smart && !changed -> "Done"
          kept && changed && (smart || not ItemQuery.empty?(query)) -> "Save"
          is_nil(kept) && changed -> "Save Search"
          true -> nil
        end,
      standard: smart != nil and query != ItemQuery.standard(smart),
      clear: changed && if(kept, do: "Undo the changes", else: "Clear"),
      # Ready to type: a new search, and a smart list being changed.
      focus: smart != nil or (is_nil(kept) and not changed)
    }
  end

  attr :state, :map, required: true
  attr :dom, :string, default: "", doc: "what its ids begin with"

  def query_field(assigns) do
    ~H"""
    <div class="wx-query" id={@dom <> "query-field"} phx-hook="QueryField" data-focus={@state.focus && "true"}>
      <div class="wx-query-well">
        <.icon name="icon-magnifyingglass" class="wx-query-icon" />
        <div class="wx-query-line">
          <span :for={p <- @state.pills} class={["wx-query-pill", p.stays && "wx-query-stays"]} data-pill={p.token}>
            <span class="wx-query-label">{p.label}</span>
            <button :if={!p.stays} type="button" phx-click="query_remove" phx-value-pill={p.token} title="Remove" aria-label={"Remove #{p.label}"}><.icon name="icon-xmark" /></button>
          </span>
          <input type="text" id={@dom <> "query"} name="query" value={@state.text} placeholder={if @state.pills == [], do: "Search"} autocomplete="off" autocapitalize="off" spellcheck="false" enterkeyhint="search"
                 aria-label="Search" role="combobox" aria-expanded={to_string(@state.offers != [])} aria-controls={@dom <> "query-offers"}
                 aria-activedescendant={if i = Enum.find_index(@state.offers, & &1.on), do: "#{@dom}query-offer-#{i}"} />
        </div>
        <div :if={@state.standard or @state.save || @state.clear} class="wx-query-ends">
          <button :if={@state.standard} type="button" id={@dom <> "query-default"} class="wx-query-default" phx-click="query_default">Use Default</button>
          <button :if={@state.save} type="button" id={@dom <> "query-save"} class="wx-query-save" phx-click="query_save">{@state.save}</button>
          <button :if={@state.clear} type="button" id={@dom <> "query-clear"} class="wx-query-clear" phx-click="query_clear" title={@state.clear} aria-label={@state.clear}><.icon name="icon-xmark" /></button>
        </div>
      </div>
      <ul :if={@state.offers != []} class="wx-query-offers" id={@dom <> "query-offers"} role="listbox" aria-label="Search for">
        <li :for={{o, i} <- Enum.with_index(@state.offers)} id={"#{@dom}query-offer-#{i}"} role="option" aria-selected={to_string(o.on)} class={o.on && "wx-on"} phx-click="query_take" phx-value-pill={o.token}>
          <span :if={o.symbol == "number"} class="wx-query-hash" aria-hidden="true">#</span><.icon :if={o.symbol != "number"} name={icon_name(o.symbol)} /><span>{o.label}</span><span :if={o.note} class="wx-query-note">{o.note}</span>
        </li>
      </ul>
    </div>
    """
  end

  # The apps' names for the icons (QueryWords.symbol/1), as this page's.
  defp icon_name("checkmark.circle"), do: "icon-xmark-square"
  defp icon_name("checkmark.square"), do: "icon-xmark-square"
  defp icon_name("text.alignleft"), do: "icon-text-insert"
  defp icon_name(symbol), do: "icon-" <> String.replace(symbol, ".", "-")

  @doc "What a pill offered as `token` is, among what's offered for `text`; nil when it isn't."
  def offer(token, text, query, names), do: text |> QueryWords.suggestions(query, names) |> Enum.find(&(ItemQuery.token(&1.pill) == token))
end
