defmodule Wx.Import.MicrosoftRun do
  @moduledoc """
  One person's import from Microsoft To Do, from signing in to its summary: a process of its
  own, one a person anywhere in the cluster. It holds the access Microsoft gave us in memory,
  never stored, and drops it as soon as the import ends.

  What the screen shows is `state/1`; each change is broadcast to `topic/1` as
  `{:microsoft_import, state}`:

  - `%{phase: :looking}`: reading their lists.
  - `%{phase: :ready, lists: [%{id, title, inbox, open, completed}], unread: ["Title"]}`: they
    choose. `unread` are lists Microsoft wouldn't give us.
  - `%{phase: :importing, done: n, total: n}`
  - `%{phase: :done, counts: …, moved_repeats: n, ended_repeats: n}`
  - `%{phase: :failed, message: "…"}`

  A restart of the server ends it; what was already made stays.
  """
  use GenServer, restart: :temporary
  require Logger
  alias Wx.Import.{Common, Microsoft, MicrosoftAPI}

  # How long it waits for someone to choose, or to come back and read the summary.
  @idle :timer.minutes(30)

  def topic(user_id), do: "microsoft_import:#{user_id}"
  defp name(user_id), do: {:global, {__MODULE__, user_id}}

  @doc "Starts reading their lists with what Microsoft sent back. An import being written is left alone (`:busy`)."
  def start(user, code, redirect_uri, verifier) do
    case state(user.id) do
      %{phase: :importing} ->
        {:error, :busy}

      _ ->
        forget(user.id)
        arg = %{user: user, sign_in: fn -> MicrosoftAPI.token(code, redirect_uri, verifier) end}

        case DynamicSupervisor.start_child(Wx.Import.Runs, {__MODULE__, arg}) do
          {:ok, _} -> :ok
          {:error, {:already_started, _}} -> {:error, :busy}
        end
    end
  end

  def start_link(arg), do: GenServer.start_link(__MODULE__, arg, name: name(arg.user.id))

  @doc "Where their import is, or nil."
  def state(user_id), do: call(user_id, :state)

  @doc "Brings over the lists chosen, by id."
  def import(user_id, list_ids, completed?), do: call(user_id, {:import, list_ids, completed?})

  @doc "Drops the import and Microsoft's access. One being written goes on."
  def forget(user_id), do: call(user_id, :forget)

  defp call(user_id, message) do
    GenServer.call(name(user_id), message)
  catch
    :exit, _ -> nil
  end

  @impl true
  def init(%{user: user, sign_in: sign_in}), do: {:ok, %{user: user, token: nil, found: [], work: nil, shown: %{phase: :looking}}, {:continue, {:look, sign_in}}}

  @impl true
  def handle_continue({:look, sign_in}, s) do
    # In a task: whoever asks what's happening is answered meanwhile.
    {:noreply, work(s, fn _ -> look(sign_in) end)}
  end

  # The access is a function that gives it, so no crash report or inspect shows it.
  defp look(sign_in) do
    with {:ok, token} <- sign_in.(),
         {:ok, lists} <- MicrosoftAPI.lists(token) do
      lists
      |> Enum.filter(&Microsoft.wanted?/1)
      |> Enum.reduce_while({[], []}, fn list, {found, unread} ->
        case MicrosoftAPI.tasks(token, list["id"]) do
          {:ok, tasks} -> {:cont, {[{list, tasks} | found], unread}}
          # Refused, or too long: the other lists still come.
          {:error, reason} = error when reason == :too_many or is_tuple(reason) -> {:cont, {found, [{list, error} | unread]}}
          error -> {:halt, error}
        end
      end)
      |> case do
        {[], [{_, error} | _]} -> error
        {found, unread} when is_list(found) -> {:found, fn -> token end, Enum.reverse(found), for({list, _} <- Enum.reverse(unread), do: title(list))}
        error -> error
      end
    end
  end

  defp title(list), do: list["displayName"] || "Microsoft To Do"

  @impl true
  def handle_call(:state, _from, s), do: {:reply, s.shown, s}
  def handle_call(:forget, _from, %{shown: %{phase: :importing}} = s), do: {:reply, :busy, s}
  def handle_call(:forget, _from, s), do: {:stop, :normal, :ok, s}

  def handle_call({:import, ids, completed?}, _from, %{shown: %{phase: :ready}} = s) do
    chosen = for {list, tasks} <- s.found, list["id"] in ids, do: {list, tasks}

    if chosen == [] do
      {:reply, {:error, :nothing_chosen}, s}
    else
      total = chosen |> Enum.map(fn {_, tasks} -> if completed?, do: length(tasks), else: Enum.count(tasks, &(not Microsoft.completed?(&1))) end) |> Enum.sum()
      {user, token} = {s.user, s.token}
      s = s |> show(%{phase: :importing, done: 0, total: total}) |> work(&write(user, token, chosen, completed?, &1))
      {:reply, :ok, %{s | token: nil, found: []}}
    end
  end

  def handle_call({:import, _, _}, _from, s), do: {:reply, {:error, :not_ready}, s}

  defp write(user, token, chosen, completed?, run) do
    lists =
      for {list, tasks} <- chosen do
        Microsoft.list(list, tasks, completed: completed?, files: &files(token, list["id"], &1))
      end

    progress = fn counts -> send(run, {:progress, counts.tasks}) end

    with {:ok, counts} <- Common.write(user, %{"lists" => lists}, progress) do
      {:written, Map.merge(%{phase: :done, counts: counts}, chosen |> Enum.flat_map(&elem(&1, 1)) |> Microsoft.changes())}
    end
  end

  # What a to-do has attached is asked for when its turn comes to be written (`Common` calls `fetch`
  # then): asking for all of them first would keep someone waiting with nothing shown.
  defp files(_token, _list_id, %{"hasAttachments" => has}) when has != true, do: []

  defp files(token, list_id, %{"id" => task_id}) do
    fn ->
      case MicrosoftAPI.files(token.(), list_id, task_id) do
        {:ok, files} ->
          for f <- files do
            %{name: f["name"] || "File", content_type: f["contentType"], size: f["size"], fetch: &MicrosoftAPI.file_to(token.(), list_id, task_id, f["id"], &1)}
          end

        _ ->
          :unknown
      end
    end
  end

  defp work(s, fun) do
    run = self()
    %{ref: ref} = Task.Supervisor.async_nolink(Wx.RequestSupervisor, fn -> fun.(run) end)
    %{s | work: ref}
  end

  @impl true
  def handle_info({:progress, n}, %{shown: %{phase: :importing} = shown} = s), do: {:noreply, show(s, %{shown | done: n})}

  def handle_info({ref, result}, %{work: ref} = s) do
    Process.demonitor(ref, [:flush])
    s = %{s | work: nil}

    case result do
      {:found, token, found, unread} -> {:noreply, show(%{s | token: token, found: found}, %{phase: :ready, lists: Enum.map(found, &listed/1), unread: unread})}
      {:written, done} -> {:noreply, show(s, done)}
      error -> {:noreply, fail(s, error)}
    end
  end

  def handle_info({:DOWN, ref, _, _, _}, %{work: ref} = s), do: {:noreply, fail(%{s | work: nil}, :crashed)}
  # Still the phase that was waiting: nobody came.
  def handle_info({:idle, phase}, %{shown: %{phase: phase}} = s), do: {:stop, :normal, s}
  def handle_info(_, s), do: {:noreply, s}

  defp listed({list, tasks}) do
    completed = Enum.count(tasks, &Microsoft.completed?/1)
    %{id: list["id"], title: title(list), inbox: list["wellknownListName"] == "defaultList", open: length(tasks) - completed, completed: completed}
  end

  defp fail(s, error) do
    Logger.warning("Microsoft To Do import failed while #{s.shown.phase}: #{inspect(error)}")
    made = if s.shown.phase == :importing and s.shown.done > 0, do: " #{s.shown.done} to-dos were already imported; they're in your lists.", else: ""
    show(%{s | token: nil, found: []}, %{phase: :failed, message: said(error) <> made})
  end

  defp said({:error, :sign_in}), do: "Microsoft didn't accept the sign-in. Try again."
  defp said({:error, :signed_out}), do: "Microsoft's sign-in ran out. Sign in again."
  defp said({:error, :too_many}), do: "One of your lists is too long to import."
  defp said({:error, {:status, 403}}), do: "Microsoft didn't let us read your to-dos. A work or school account may need its administrator to allow it."
  defp said({:error, _}), do: "Microsoft To Do isn't answering. Try again in a while."
  defp said(_), do: "The import stopped partway."

  defp show(s, shown) do
    Phoenix.PubSub.broadcast(Wx.PubSub, topic(s.user.id), {:microsoft_import, shown})
    if shown.phase in [:ready, :done, :failed], do: Process.send_after(self(), {:idle, shown.phase}, @idle)
    %{s | shown: shown}
  end
end
