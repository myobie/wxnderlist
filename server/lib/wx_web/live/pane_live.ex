defmodule WxWeb.PaneLive do
  @moduledoc """
  A list open beside the first one (`Wx.OpenLists`). It's `WxWeb.AppLive`'s list, run in a process of
  its own: the same events, reads and drawing. What concerns the whole page goes to `AppLive` as
  `{:pane, view, message}`: where it goes (the address is the page's), Undo and messages, and what
  is selected here. `AppLive` tells it which to-do is open in it, and passes on keys and ⌘K.
  """
  use WxWeb, :live_view
  alias WxWeb.AppLive

  on_mount {WxWeb.Auth, :require_user}

  @impl true
  def mount(_params, %{"place" => place, "task" => task, "origin" => origin}, socket) do
    {:ok, socket} = AppLive.mount(%{}, %{}, socket)
    params = if place in Wx.Web.smart_lists(), do: %{"kind" => place}, else: %{"list_id" => place}
    socket = assign(socket, pane: true, dom: "pane-#{place}-", origin: origin, params: params, told: nil)
    socket = open_task(socket, task)
    if connected?(socket), do: tell(socket, {:here, self()})
    {:ok, socket}
  end

  @impl true
  def handle_event("close_list", _, socket) do
    tell(socket, :close)
    {:noreply, socket}
  end

  def handle_event(event, params, socket), do: event |> AppLive.handle_event(params, socket) |> settle()

  @impl true
  def handle_info({:show, task}, socket), do: {:noreply, if(shown?(task || nil, socket.assigns), do: socket, else: open_task(socket, task))}
  def handle_info({:key, key}, socket), do: key |> AppLive.key(socket) |> settle()
  def handle_info({:command, id}, socket), do: id |> AppLive.run_command(socket) |> settle()
  def handle_info({:quick_add, text}, socket), do: socket |> AppLive.quick_add(text, nil) |> settle()
  def handle_info(:clear_selection, socket), do: settle({:noreply, assign(socket, selected: MapSet.new())})
  # The page itself shows reminders.
  def handle_info({:wx_reminder, _}, socket), do: {:noreply, socket}
  def handle_info(message, socket), do: message |> AppLive.handle_info(socket) |> settle()

  defp shown?(:chat, assigns), do: assigns.chat_open
  defp shown?(task, assigns), do: task == assigns.task_id and not assigns.chat_open

  # A to-do of this list, its chat (`:chat`), or neither. (The page itself draws it.)
  defp open_task(socket, :chat), do: AppLive.show_view(Map.put(socket.assigns.params, "chat", "1"), socket)
  defp open_task(socket, task), do: AppLive.show_view(Map.put(socket.assigns.params, "task", task || nil), socket)

  defp settle({:noreply, socket}), do: {:noreply, pass_on(socket)}
  defp settle({:reply, reply, socket}), do: {:reply, reply, pass_on(socket)}

  # What the page does for all of its lists.
  defp pass_on(socket) do
    socket |> goes() |> undo() |> messages() |> state()
  end

  defp goes(%{redirected: {:live, :patch, %{to: to}}} = socket) do
    tell(socket, {:goes, to})
    %{socket | redirected: nil}
  end

  defp goes(socket), do: socket

  defp undo(%{assigns: %{undo_completed: [], undo_ids: [], moved: nil}} = socket), do: socket

  defp undo(%{assigns: %{moved: %{} = moved}} = socket) do
    tell(socket, {:undo, moved: moved})
    assign(socket, moved: nil, undo_timer: nil)
  end

  defp undo(%{assigns: assigns} = socket) do
    tell(socket, {:undo, undo_completed: assigns.undo_completed, undo_ids: assigns.undo_ids})
    assign(socket, undo_completed: [], undo_ids: [], undo_timer: nil)
  end

  defp messages(%{assigns: %{flash: flash}} = socket) when flash == %{}, do: socket

  defp messages(socket) do
    tell(socket, {:flash, socket.assigns.flash})
    clear_flash(socket)
  end

  # How the list looks now: it goes on like this if it becomes the first one.
  defp state(socket) do
    state = Map.take(socket.assigns, [:selected, :show_completed, :item_filter, :folds])
    if state != socket.assigns.told, do: tell(socket, {:state, state})
    assign(socket, told: state)
  end

  defp tell(socket, message), do: send(socket.parent_pid, {:pane, socket.assigns.view, message})

  @impl true
  def render(assigns) do
    ~H"""
    <div class="wx-pane-page" phx-drop-target={@mixed && @uploads.item_file.ref}>
      {AppLive.list_page(assigns)}
    </div>
    {AppLive.list_dialogs(assigns)}
    """
  end
end
