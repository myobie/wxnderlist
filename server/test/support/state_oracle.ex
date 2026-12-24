defmodule WxWeb.StateOracle do
  @moduledoc """
  Proves a page is a function of state: what an open page shows after live
  changes must equal what a fresh page load shows for the same data and the
  same UI selection.

      {:ok, view, _} = live(conn, path)
      ui = [{"select", %{"id" => task.id}}]
      replay(view, ui)
      # ...changes: events on the page, or writes from another device through Wx.Api.Router...
      assert_fresh(view, conn, path, ui)

  `ui` lists the events that select things (a to-do, an open modal): they're
  replayed on the fresh page, so only the data can differ.
  """
  import ExUnit.Assertions
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint WxWeb.Endpoint

  @doc "Replays UI events (selection, modals) on a page."
  def replay(view, ui) do
    for {event, params} <- ui, do: render_click(view, event, params)
    view
  end

  @doc """
  Runs the refresh AppLive queued for broadcasts now, instead of waiting out
  its 80 ms coalescing (a wait fails on a busy machine). Broadcasts are sent
  before a write returns, and `render` is a call, so by its reply the page has
  taken them all; the `:refresh` sent after is handled before the last render.
  """
  def settle(view) do
    _ = render(view)
    send(view.pid, :refresh)
    render(view)
  end

  def assert_fresh(view, conn, path, ui \\ []) do
    live_html = view |> settle() |> normalize()
    {:ok, fresh, _} = live(conn, path)
    fresh_html = fresh |> replay(ui) |> settle() |> normalize()

    if live_html != fresh_html do
      flunk("the page after live changes differs from a fresh load of #{path}:\n" <> diff(fresh_html, live_html))
    end

    refute live_html =~ ~r/\bin \d+ (second|minute|hour)s?\b/, "a time in the future is shown"
    live_html
  end

  @doc "Drops what differs between two renders of the same state: LiveView ids and tokens, relative times."
  def normalize(html) do
    html
    |> String.replace(~r/\s(id|for|data-phx-[\w-]+|phx-ref[\w-]*|phx-drop-target)="phx-[^"]*"/, "")
    |> String.replace(~r/\sdata-phx-(session|static|main|parent-id|id|ref[\w-]*)="[^"]*"/, "")
    |> String.replace(~r/\s(csrf-token|value|data-csrf)="[A-Za-z0-9_\-]{40,}"/, "")
    |> String.replace(~r/\b(\d+ (second|minute|hour|day)s? ago|just now)\b/, "<time>")
    # Control ids carry an epoch that changes when a write fails (to redraw them): not state.
    |> String.replace(~r/id="(done-[0-9a-f-]+|detail|detail-more|detail-plus|sharing|place-list|settings|list-more|list-sort|list-group-form|move-shared|link-item-[0-9a-f-]+)-\d+"/, ~S(id="\1"))
    # A presence capsule's times (when each person came, and the server's clock) animate it; what it draws is the rest.
    |> String.replace(~r/\sdata-(capsule|now)="[^"]*"/, "")
    |> String.replace(~r/>\s*</, ">\n<")
  end

  defp diff(a, b) do
    a = String.split(a, "\n")
    b = String.split(b, "\n")

    List.myers_difference(a, b)
    |> Enum.flat_map(fn
      {:eq, lines} -> if length(lines) > 2, do: ["  …"], else: Enum.map(lines, &("  " <> &1))
      {:del, lines} -> Enum.map(lines, &("- fresh: " <> &1))
      {:ins, lines} -> Enum.map(lines, &("+ live:  " <> &1))
    end)
    |> Enum.join("\n")
  end
end
