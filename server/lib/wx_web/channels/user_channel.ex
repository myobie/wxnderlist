defmodule WxWeb.UserChannel do
  @moduledoc """
  Sync requests and live updates on `user:<id>`.

  Clients push `"request"` events shaped like HTTP requests:

      %{"method" => "GET", "path" => "/tasks", "params" => %{"ids" => [...]}}

  Each request runs in its own supervised task, so replies come back
  concurrently and in any order, matched to the push's ref. At most
  `@max_in_flight` requests run at once per connection; the rest queue here.

  Replies: `{:ok, body}` or `{:error, %{status: status, body: body}}`.
  Live updates arrive as `"change"` events with `%{objects: [...]}`.

  Push (`Wx.Push`), apps only: `"push_device"` with
  `%{token, platform: "ios" | "macos", environment: "sandbox" | "production",
  bundle_id}` registers this sign-in's device (reply `%{push: true}`, or
  `%{push: false}` when the server doesn't send pushes);
  `"push_device_remove"` forgets it. The join reply says `%{push: bool}`, and
  `list_chat: true` when lists have a chat (`Wx.Messages`).
  `"in_use"`, which older apps send, is answered and ignored.
  """

  use Phoenix.Channel
  require Logger

  @max_in_flight 32
  @max_waiting 1_000

  @impl true
  def join("user:" <> user_id, _payload, socket) do
    # Phoenix subscribes the channel to its own topic, so `Wx.Api.Broadcast`
    # messages sent to "user:<id>" arrive in handle_info/2.
    if user_id == socket.assigns.user.id do
      # A process group, so every machine in the cluster sees it (it leaves when the channel ends).
      :pg.join(Wx.Online, user_id, self())
      {:ok, %{push: Wx.Push.enabled?()} |> Map.merge(Wx.SelfHosted.restored()) |> Map.merge(Wx.Messages.joined()), assign(socket, in_flight: 0, queue: :queue.new())}
    else
      {:error, %{reason: "unauthorized"}}
    end
  end

  @impl true
  def handle_in("request", payload, socket) do
    # 503, not 429: the apps keep a change and send it again after a 5xx.
    if :queue.len(socket.assigns.queue) >= @max_waiting do
      {:reply, {:error, %{status: 503, body: %{error: "busy", message: "Too many requests waiting."}}}, socket}
    else
      ref = socket_ref(socket)
      {:noreply, socket |> enqueue({ref, payload}) |> drain()}
    end
  end

  # Older apps say how they're being used. Nothing needs it.
  def handle_in("in_use", _payload, socket), do: {:reply, :ok, socket}

  def handle_in("push_device", payload, socket) when is_map(payload) do
    cond do
      not Wx.Push.enabled?() ->
        {:reply, {:ok, %{push: false}}, socket}

      Wx.Push.register(socket.assigns.user, push_token_id(socket), payload) == :ok ->
        {:reply, {:ok, %{push: true}}, socket}

      true ->
        {:reply, {:error, %{status: 422, body: %{error: "invalid_device"}}}, socket}
    end
  end

  def handle_in("push_device_remove", _payload, socket) do
    if id = push_token_id(socket), do: Wx.Push.unregister(id)
    {:reply, :ok, socket}
  end

  def handle_in(event, _payload, socket) do
    {:reply, {:error, %{status: 400, body: %{error: "unknown_event", event: event}}}, socket}
  end

  @impl true
  def handle_info({:request_done, _task_pid}, socket) do
    {:noreply, socket |> assign(:in_flight, socket.assigns.in_flight - 1) |> drain()}
  end

  def handle_info({:wx_change, payload}, socket) do
    push(socket, Wx.Api.Broadcast.event(), payload)
    {:noreply, socket}
  end

  def handle_info({:wx_reminder, payload}, socket) do
    push(socket, "reminder", payload)
    {:noreply, socket}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  # When an agent was last here, for "Last seen" (Wx.Agents.json/2): a connection may stay open for days.
  @impl true
  def terminate(_reason, %{assigns: %{user: %{kind: "agent"}}} = socket) do
    if hash = token_hash(socket), do: Wx.Accounts.touch_token_hash(hash)
    :ok
  end

  def terminate(_reason, _socket), do: :ok

  # The sign-in (API token row) this socket was opened with.
  defp push_token_id(socket), do: if(hash = token_hash(socket), do: Wx.Push.api_token_id(hash))

  defp token_hash(socket) do
    with id when is_binary(id) <- socket.assigns[:token_id], {:ok, hash} <- Base.url_decode64(id, padding: false), do: hash, else: (_ -> nil)
  end

  defp enqueue(socket, item), do: assign(socket, :queue, :queue.in(item, socket.assigns.queue))

  defp drain(%{assigns: %{in_flight: n}} = socket) when n >= @max_in_flight, do: socket

  defp drain(socket) do
    case :queue.out(socket.assigns.queue) do
      {:empty, _} ->
        socket

      {{:value, {ref, payload}}, rest} ->
        start(ref, payload, socket)
        socket |> assign(queue: rest, in_flight: socket.assigns.in_flight + 1) |> drain()
    end
  end

  defp start(ref, payload, socket) do
    channel = self()
    {user, client_ip, token_hash} = {socket.assigns.user, socket.assigns[:client_ip], token_hash(socket)}

    {:ok, _pid} =
      Task.Supervisor.start_child(Wx.RequestSupervisor, fn ->
        try do
          Wx.Rates.put_client_ip(client_ip)
          Wx.Security.put_this_device(token_hash)
          reply(ref, run(payload, user))
        rescue
          e ->
            # Kept in memory (GET /_status) with a reference the app gets, then logged as before.
            error_ref = Wx.Errors.record(:error, e, __STACKTRACE__, "socket #{payload["method"]} #{payload["path"] |> to_string() |> String.split("/", trim: true) |> List.first()}")
            Logger.error("ref #{error_ref}: " <> Exception.format(:error, e, __STACKTRACE__), wx_recorded: true)
            reply(ref, {:error, %{status: 500, body: %{error: "server_error", ref: error_ref}}})
        after
          send(channel, {:request_done, self()})
        end
      end)
  end

  defp run(%{"params" => params}, _user) when not is_map(params) and not is_nil(params),
    do: {:error, %{status: 400, body: %{error: "invalid", message: "params is an object."}}}

  defp run(%{"method" => method, "path" => path} = payload, user) do
    case Wx.Api.Router.request(method, path, Map.get(payload, "params", %{}), user) do
      {:ok, body} -> {:ok, body}
      {:error, status, body} -> {:error, %{status: status, body: body}}
    end
  end

  defp run(_payload, _user), do: {:error, %{status: 400, body: %{error: "bad_request"}}}
end
