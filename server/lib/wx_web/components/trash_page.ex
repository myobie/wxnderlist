defmodule WxWeb.TrashPage do
  @moduledoc """
  The Trash, where other places have their to-dos: what `Wx.TrashContent` says. An item opens
  beside the list as a to-do does, to read; to change it, it's put back first. Deleting for good asks first.
  """
  use Phoenix.Component
  import WxWeb.CoreComponents, only: [icon: 1]

  attr :trash, :map, required: true
  attr :open, :string, default: nil
  attr :unfolded, :any, required: true, doc: "ids of the deleted lists and folders that show what's in them"
  attr :menu, :map, default: nil, doc: "the row right-clicked, and where: `%{id, x, y}`"

  def trash(assigns) do
    ~H"""
    <div id="trash" class="wx-trash">
      <div class="wx-trash-top">
        <p>{@trash.nothing}</p>
        <button :if={@trash.emptying} type="button" id="empty-trash" phx-click="trash_ask" phx-value-id="">Empty Trash</button>
      </div>
      <ul :if={@trash.rows != []} id="trash-list" phx-hook="TrashRows">
        <%= for row <- @trash.rows do %>
          <li id={"trash-#{row.id}"} data-trashed={row.id} class={@open == row.id && "wx-trash-open"}>
            <div class="wx-trash-row" phx-click="trash_open" phx-value-id={row.id}>
              <.icon name={row_icon(row.item)} class="wx-trash-icon" />
              <button type="button" class="wx-trash-title" phx-click="trash_open" phx-value-id={row.id} aria-expanded={to_string(@open == row.id)}>{row.title}</button>
              <button :if={row.inside != []} type="button" class="wx-trash-fold" id={"trash-fold-#{row.id}"} phx-click="trash_fold" phx-value-id={row.id}
                      aria-expanded={to_string(MapSet.member?(@unfolded, row.id))} aria-label={fold_label(MapSet.member?(@unfolded, row.id))}><.icon name="icon-chevron-right-bold-16" /></button>
              <span :if={row.left} class="wx-trash-left">{row.left}</span>
            </div>
          </li>
          <%= if MapSet.member?(@unfolded, row.id) do %>
            <li :for={i <- row.inside} id={"trash-in-#{i.id}"} class={["wx-trash-in", i.done && "wx-trash-done"]}><.icon name={if i.done, do: "icon-xmark-square", else: row_icon(i.kind)} class="wx-trash-icon" /><span>{i.title}</span></li>
            <li :if={row.inside != [] and row.more} id={"trash-more-#{row.id}"} class="wx-trash-in wx-trash-dim">{row.more}</li>
          <% end %>
        <% end %>
      </ul>
      <.menu :for={row <- @trash.rows} :if={@menu && @menu.id == row.id} row={row} at={@menu} open={@open == row.id} unfolded={MapSet.member?(@unfolded, row.id)} />
    </div>
    """
  end

  attr :row, :map, required: true
  attr :reading, :list, required: true
  slot :back, required: true

  @doc "The item open, where a to-do's detail is: what's in it, to read."
  def trashed(assigns) do
    ~H"""
    <aside class="wx-detail wx-trashed" id={"trashed-#{@row.id}"} aria-label={@row.title}>
      {render_slot(@back)}
      <div class="wx-card">
        <div class="wx-card-body">
          <h1>{@row.title}</h1>
          <div :if={@row.put_back or @row.delete} class="wx-trash-buttons">
            <button :if={@row.put_back} type="button" id={"put-back-#{@row.id}"} phx-click="trash_put_back" phx-value-id={@row.id} phx-value-kind={@row.kind}>Put Back</button>
            <button :if={@row.delete} type="button" id={"delete-now-#{@row.id}"} phx-click="trash_ask" phx-value-id={@row.id}>Delete Now…</button>
          </div>
          <p class="wx-trash-about">{@row.about}</p>
          <div class="wx-trash-read">
            <p :if={@reading == [] and @row.kind == "task"} class="wx-trash-dim">Nothing else in it.</p>
            <.line :for={line <- @reading} line={line} />
          </div>
        </div>
      </div>
    </aside>
    """
  end

  # A row's menu (right-click), where it was clicked.
  defp menu(assigns) do
    ~H"""
    <div id={"trash-menu-#{@row.id}"} class="wx-menu wx-row-menu" role="menu" phx-hook="RowMenu" style={"left: #{@at.x}px; top: #{@at.y}px"}
         phx-click-away="trash_menu_close" phx-window-keydown="trash_menu_close" phx-key="Escape">
      <button type="button" role="menuitem" phx-click="trash_open" phx-value-id={@row.id}>{if @open, do: "Close", else: "Open"}</button>
      <button :if={@row.inside != []} type="button" role="menuitem" phx-click="trash_fold" phx-value-id={@row.id}>{fold_label(@unfolded)}</button>
      <button :if={@row.put_back} type="button" role="menuitem" phx-click="trash_put_back" phx-value-id={@row.id} phx-value-kind={@row.kind}>Put Back</button>
      <hr :if={@row.delete} />
      <button :if={@row.delete} type="button" role="menuitem" class="wx-menu-danger" phx-click="trash_ask" phx-value-id={@row.id}>Delete Now…</button>
    </div>
    """
  end

  defp line(%{line: %{kind: "heading"}} = assigns), do: ~H"<h2>{@line.text}</h2>"
  defp line(%{line: %{kind: "subheading"}} = assigns), do: ~H"<h3>{@line.text}</h3>"
  defp line(%{line: %{kind: "quote"}} = assigns), do: ~H"<blockquote>{@line.text}</blockquote>"
  defp line(%{line: %{kind: "divider"}} = assigns), do: ~H"<hr />"

  defp line(%{line: %{kind: "item"}} = assigns),
    do: ~H"""
    <p class="wx-trash-marked" style={"padding-left: #{@line.level * 18}px"}><span class="wx-trash-dim">{@line.mark}</span><span>{@line.text}</span></p>
    """

  defp line(%{line: %{kind: "subtask"}} = assigns),
    do: ~H"""
    <p class={["wx-trash-marked", @line.done && "wx-trash-done"]}>
      <span role="img" aria-label={if @line.done, do: "Completed", else: "Not completed"}><.icon name={if @line.done, do: "icon-xmark-square", else: "icon-square"} /></span><span>{@line.text}</span>
    </p>
    """

  defp line(%{line: %{kind: kind}} = assigns) when kind in ~w(file link),
    do: ~H"""
    <p class="wx-trash-marked"><.icon name={if @line.kind == "file", do: "icon-paperclip", else: "icon-link"} class="wx-trash-dim" /><span>{@line.text}</span></p>
    """

  defp line(%{line: %{kind: "comment"}} = assigns),
    do: ~H"""
    <p class="wx-trash-comment"><strong>{@line.by}</strong><span>{@line.text}</span></p>
    """

  defp line(assigns), do: ~H"<p>{@line.text}</p>"

  defp fold_label(unfolded), do: if(unfolded, do: "Hide What's in It", else: "Show What's in It")

  defp row_icon("page"), do: "icon-doc-plaintext"
  defp row_icon("link"), do: "icon-link"
  defp row_icon("file"), do: "icon-doc"
  defp row_icon("list"), do: "icon-list-bullet"
  defp row_icon("shared_folder"), do: "icon-folder"
  defp row_icon(_), do: "icon-square"
end
