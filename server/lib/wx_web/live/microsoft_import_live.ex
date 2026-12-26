defmodule WxWeb.MicrosoftImportLive do
  @moduledoc """
  Importing from Microsoft To Do (`/import/microsoft`): sign in, choose lists, watch it go, read
  what came over. Everything it shows is `Wx.Import.MicrosoftRun.state/1`, so a reload, or another
  window, shows the same. The Mac and iPhone apps open this page in the browser.
  """
  use WxWeb, :live_view
  alias Wx.Import.MicrosoftRun

  @problems %{
    "expired" => "That sign-in took too long, or was started in another browser. Try again.",
    "cancelled" => "You didn't allow Wxnderlist to read your Microsoft to-dos, so nothing was imported.",
    "refused" => "Microsoft didn't let you sign in. A work or school account may need its administrator to allow it.",
    "busy" => "An import is already going. This is how far it is."
  }

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_user
    if connected?(socket), do: Phoenix.PubSub.subscribe(Wx.PubSub, MicrosoftRun.topic(user.id))
    {:ok, assign(socket, page_title: "Import from Microsoft To Do", problem: @problems[params["problem"]], run: MicrosoftRun.state(user.id)), layout: false}
  end

  @impl true
  def handle_info({:microsoft_import, run}, socket), do: {:noreply, assign(socket, run: run, problem: nil)}
  def handle_info(_, socket), do: {:noreply, socket}

  @impl true
  def handle_event("import", params, socket) do
    ids = params |> Map.get("lists", []) |> List.wrap() |> Enum.filter(&is_binary/1)

    case MicrosoftRun.import(socket.assigns.current_user.id, ids, params["completed"] == "yes") do
      :ok -> {:noreply, socket}
      {:error, :nothing_chosen} -> {:noreply, assign(socket, problem: "Choose at least one list.")}
      # It ended meanwhile (a restart, or half an hour without choosing).
      _ -> {:noreply, assign(socket, run: MicrosoftRun.state(socket.assigns.current_user.id), problem: "That took too long. Sign in with Microsoft again.")}
    end
  end

  def handle_event("stop", _, socket) do
    MicrosoftRun.forget(socket.assigns.current_user.id)
    {:noreply, assign(socket, run: MicrosoftRun.state(socket.assigns.current_user.id), problem: nil)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <style><%= Phoenix.HTML.raw(Wx.Theme.stylesheet("html:has(#wx-signin), #wx-signin", Wx.Theme.default_name())) %></style>
    <main class="wx-signin wx-signin-themed" id="wx-signin">
      <div class="wx-signin-card wx-import-card" id="microsoft-import" data-phase={(@run && @run.phase) || :start}>
        <h1>Import from Microsoft To Do</h1>
        <p :if={@problem} role="alert" class="wx-error" id="problem">{@problem}</p>
        <.phase run={@run} />
        <p class="wx-hint">You're {@current_user.name}{@current_user.email && " (#{@current_user.email})"}.</p>
      </div>
    </main>
    """
  end

  defp phase(%{run: %{phase: :looking}} = assigns), do: ~H|<p role="status">Reading your lists…</p>|

  defp phase(%{run: %{phase: :ready}} = assigns) do
    ~H"""
    <form phx-submit="import" id="choose">
      <fieldset>
        <legend>Lists</legend>
        <label :for={l <- @run.lists}>
          <input type="checkbox" name="lists[]" value={l.id} checked />
          <span><bdi>{l.title}</bdi><small>{l.open} to do, {l.completed} completed{if l.inbox, do: ". Goes into your Inbox"}</small></span>
        </label>
        <p :if={@run.lists == []}>We found no lists in this account.</p>
      </fieldset>
      <p :if={@run.unread != []} class="wx-hint" id="unread">Microsoft didn't let us read: {Enum.join(@run.unread, ", ")}.</p>
      <label><input type="checkbox" name="completed" value="yes" checked /> <span>Completed to-dos too</span></label>
      <p class="wx-hint">Importing twice makes two copies. Shared lists come over as your own copy.</p>
      <button type="submit" disabled={@run.lists == []}>Import</button>
      <button type="button" class="wx-plain" phx-click="stop" id="stop">Cancel</button>
    </form>
    """
  end

  defp phase(%{run: %{phase: :importing}} = assigns) do
    ~H"""
    <p role="status" id="progress">Importing {@run.done} of {count(@run.total, "to-do")}…</p>
    <progress max={max(@run.total, 1)} value={@run.done} aria-label="Imported"></progress>
    <p class="wx-hint">You can close this page. It keeps going.</p>
    """
  end

  defp phase(%{run: %{phase: :done}} = assigns) do
    ~H"""
    <p role="status" id="summary">Imported {count(@run.counts.lists, "new list")}, {count(@run.counts.tasks, "to-do")} and {count(@run.counts.files, "file")}.</p>
    <ul :if={left_out(@run) != []} id="left-out">
      <li :for={line <- left_out(@run)}>{line}</li>
    </ul>
    <a href="/app" class="wx-main-action" id="open-app">Open Wxnderlist</a>
    """
  end

  defp phase(%{run: %{phase: :failed}} = assigns) do
    ~H"""
    <p role="alert" class="wx-error" id="failed">{@run.message}</p>
    <.sign_in />
    """
  end

  defp phase(assigns) do
    ~H"""
    <p>Sign in with Microsoft, then choose the lists to bring over.</p>
    <p id="comes-over"><strong>What comes over:</strong> your lists, to-dos, steps, notes, due dates, reminders, repeats, stars, links and files. Categories become #tags.</p>
    <p id="stays-behind"><strong>What doesn't:</strong> flagged emails, My Day, list groups, colours and icons, your own order, formatting in notes, and who lists are shared with or to-dos are assigned to.</p>
    <p>We can only read your to-dos, and only for this import. We don't keep your Microsoft sign-in.</p>
    <.sign_in />
    """
  end

  defp sign_in(assigns), do: ~H|<a href="/import/microsoft/start" class="wx-main-action" id="microsoft-sign-in">Sign in with Microsoft</a>|

  @doc "What didn't come over, or changed on the way, a line each."
  def left_out(%{counts: c} = run) do
    files = Enum.take(c.files_skipped, 20)
    more = length(c.files_skipped) - length(files)

    Enum.reject(
      [
        c.skipped > 0 && "#{count(c.skipped, "thing")} couldn't be added. There may be too many.",
        files != [] && "Files left out: #{Enum.join(files, ", ")}#{if more > 0, do: " and #{more} more"}.",
        run.moved_repeats > 0 && "#{count(run.moved_repeats, "to-do")} repeated on a weekday of the month, like the second Tuesday. Now the date repeats instead.",
        run.ended_repeats > 0 && "#{count(run.ended_repeats, "repeat")} had an end. Now they go on until you stop them."
      ],
      &(&1 == false)
    )
  end

  defp count(1, word), do: "1 #{word}"
  defp count(n, word), do: "#{n} #{word}s"
end
