defmodule WxWeb.TrashPage do
  @moduledoc """
  The Trash, where other places have their to-dos: what `Wx.TrashContent` says. An item opens
  where it is, to read; to change it, it's put back first. Deleting for good asks first.
  """
  use Phoenix.Component
  import WxWeb.CoreComponents, only: [icon: 1]

  attr :trash, :map, required: true
  attr :open, :string, default: nil
  attr :reading, :list, default: []

  def trash(assigns) do
    ~H"""
    <div id="trash" class="wx-trash">
      <div class="wx-trash-top">
        <p>{@trash.nothing}</p>
        <button :if={@trash.emptying} type="button" id="empty-trash" phx-click="trash_ask" phx-value-id="">Empty Trash</button>
      </div>
      <ul :if={@trash.rows != []}>
        <li :for={row <- @trash.rows} id={"trash-#{row.id}"}>
          <div class="wx-trash-row">
            <.icon name={row_icon(row.item)} class="wx-trash-icon" />
            <button :if={row.kind == "task"} type="button" class="wx-trash-words" phx-click="trash_open" phx-value-id={row.id} aria-expanded={to_string(@open == row.id)}>
              <.words row={row} />
            </button>
            <div :if={row.kind != "task"} class="wx-trash-words"><.words row={row} /></div>
            <button :if={row.put_back} type="button" id={"put-back-#{row.id}"} phx-click="trash_put_back" phx-value-id={row.id} phx-value-kind={row.kind} aria-label={"Put back #{row.title}"}>Put Back</button>
            <button :if={row.delete} type="button" id={"delete-now-#{row.id}"} class="wx-trash-delete" phx-click="trash_ask" phx-value-id={row.id} title="Delete Now…" aria-label={"Delete #{row.title} now"}><.icon name="icon-trash" /></button>
          </div>
          <div :if={@open == row.id} class="wx-trash-read" id={"trash-read-#{row.id}"}>
            <p :if={@reading == []} class="wx-trash-dim">Nothing else in it.</p>
            <.line :for={line <- @reading} line={line} />
          </div>
        </li>
      </ul>
    </div>
    """
  end

  defp words(assigns) do
    ~H"""
    <span class="wx-trash-title">{@row.title}</span><span class="wx-trash-about">{String.replace(@row.about, ~r/(\d+) (days?) (left)$/, "\\1\u00A0\\2\u00A0\\3")}</span>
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

  defp row_icon("page"), do: "icon-doc-plaintext"
  defp row_icon("link"), do: "icon-link"
  defp row_icon("file"), do: "icon-doc"
  defp row_icon("list"), do: "icon-list-bullet"
  defp row_icon("shared_folder"), do: "icon-folder"
  defp row_icon(_), do: "icon-square"
end
