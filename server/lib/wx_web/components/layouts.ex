defmodule WxWeb.Layouts do
  @moduledoc "The page every view is drawn in (layouts/root.html.heex), and its messages."
  use WxWeb, :html

  embed_templates "layouts/*"

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"
  attr :connection, :boolean, default: true, doc: "toasts when the connection drops (the app shows an icon instead)"

  slot :before, doc: "messages under any flash (the last one there is the one shown)"
  slot :inner_block, doc: "messages over any flash"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} class="wx-toasts" aria-live="polite">
      {render_slot(@before)}
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        :if={@connection}
        id="client-error"
        kind={:error}
        title="We can't find the internet"
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Attempting to reconnect
        <.icon name="icon-hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        :if={@connection}
        id="server-error"
        kind={:error}
        title="Something went wrong!"
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Attempting to reconnect
        <.icon name="icon-hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
      {render_slot(@inner_block)}
    </div>
    """
  end
end
