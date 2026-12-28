defmodule Wx.Alerts do
  @moduledoc """
  `GET /_alerts`: is something wrong that someone should be emailed about? 200 `ok`, or 503
  with a line per problem. An uptime monitor checks it every few minutes and
  emails someone when it isn't 2xx (docs/operations.md).

  It needs no secret (a free uptime monitor may not send headers), so the body is only fixed
  phrases and small counts: never an address, an id or an error's text. It's worked out at
  most once every 30 seconds (`@cache_ms`) and that answer served meanwhile,
  so asking often costs nothing.

  The monitor reaches whichever machine Fly's proxy picks, so this machine asks every other
  one for its numbers (`local/0`, over the cluster with a 2,000 ms timeout). A machine that
  doesn't answer is unknown, not failing (one stopping or deploying isn't a problem by itself).

  What's wrong (the thresholds are the module attributes below; change them here):

  1. **Sign-in emails failing**: any `sign_in` email that failed in the last
     15 minutes (`@sign_in_error_minutes`) on any machine, or at least 3
     (`@sign_in_min_attempts`) tried in the last 30 minutes (`@sign_in_quiet_minutes`)
     and none sent. A broken mailer silently stops every new account.
  2. **Errors**: more than 20 (`@errors_max`) new errors (`Wx.Errors`) in the last
     5 minutes (`@errors_minutes`), all machines together. A few happen on a normal day.
  3. **Database waiting**: the p95 wait for a database connection over the last minute
     (`Wx.Status.queue/0`) above 250 ms (`@queue_p95_ms`) on any machine. Queries fail as
     500s past `DB_QUEUE_TARGET_MS` (1000 in production); a quarter of it is the warning.
     A machine counts once it has been up 3 minutes (`@queue_uptime_s`) and made at least
     200 queries in that minute (`@queue_min_queries`).
  4. **A machine low on memory or overloaded**: more than 3,000 MB (`@memory_mb`), or more
     than 200 processes waiting to run (`@run_queue_max`).
  5. **Rate limits counted per machine**: the shared Mnesia table can't be used, so a machine
     counts on its own (`Wx.Rates.fallback?/0`) until it can.
  6. **Assistants registered by the thousand**: more than 5,000 (`@assistants_max`) in the
     last day that nobody connected. Anyone may register one; past 10,000 the oldest go
     (docs/limits.md), which could be someone's who is still signing in.

  Counts are kept per minute in ETS on each machine (from the `[:wx, :email, :sent]` and
  `[:wx, :errors]` telemetry events), for the last hour; a restart starts them empty.
  """
  use GenServer

  @table :wx_alerts
  @keep_minutes 60

  # How long one answer is served before it's worked out again.
  @cache_ms 30_000
  # How long to wait for another machine's numbers.
  @node_timeout_ms 2_000

  # 1. Sign-in emails: any failure in this many minutes…
  @sign_in_error_minutes 15
  # …or at least this many tried in this many minutes, and none sent.
  @sign_in_min_attempts 3
  @sign_in_quiet_minutes 30
  # 2. More than this many new errors in this many minutes, all machines together.
  @errors_max 20
  @errors_minutes 5
  # 3. A machine's p95 wait for a database connection, over the last minute, above this.
  @queue_p95_ms 250
  # It opens its connections when it starts, so the first queries wait; and 200 is little more than a machine nobody uses.
  @queue_uptime_s 180
  @queue_min_queries 200
  # 4. A machine's memory, and its run queue (processes waiting for a scheduler), above these.
  @memory_mb 3_000
  @run_queue_max 200
  # 6. More than this many assistants registered in the last day that nobody connected.
  @assistants_max 5_000

  @doc "The thresholds, for tests and docs."
  def limits do
    %{
      sign_in_error_minutes: @sign_in_error_minutes,
      sign_in_min_attempts: @sign_in_min_attempts,
      sign_in_quiet_minutes: @sign_in_quiet_minutes,
      errors_max: @errors_max,
      errors_minutes: @errors_minutes,
      queue_p95_ms: @queue_p95_ms,
      memory_mb: @memory_mb,
      run_queue_max: @run_queue_max,
      assistants_max: @assistants_max
    }
  end

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, :set, write_concurrency: true])
    :telemetry.attach("wx-alerts-email", [:wx, :email, :sent], &__MODULE__.email_sent/4, nil)
    :telemetry.attach("wx-alerts-errors", [:wx, :errors], &__MODULE__.error_noted/4, nil)
    {:ok, %{cached: nil}}
  end

  @impl true
  def terminate(_reason, _state) do
    :telemetry.detach("wx-alerts-email")
    :telemetry.detach("wx-alerts-errors")
  end

  @doc false
  def email_sent(_event, _measurements, %{kind: "sign_in", result: result}, _config) when result in ["ok", "error"] do
    count(if(result == "ok", do: :sign_in_ok, else: :sign_in_error))
  end

  def email_sent(_event, _measurements, _meta, _config), do: :ok

  @doc false
  def error_noted(_event, _measurements, _meta, _config), do: count(:errors)

  @doc "Counts one of `what` (`:sign_in_ok`, `:sign_in_error`, `:errors`) in `minute`."
  def count(what, minute \\ minute()) do
    if :ets.whereis(@table) != :undefined, do: :ets.update_counter(@table, {what, minute}, 1, {{what, minute}, 0})
    :ok
  rescue
    _ -> :ok
  end

  @doc "The minute now (since the epoch)."
  def minute, do: div(System.system_time(:second), 60)

  @doc "This machine's numbers, as of `minute` (each window ends with it)."
  def local(minute \\ minute()) do
    if :ets.whereis(@table) != :undefined do
      :ets.select_delete(@table, [{{{:_, :"$1"}, :_}, [{:<, :"$1", minute - @keep_minutes}], [true]}])
    end

    %{
      sign_in_errors: sum(:sign_in_error, minute, @sign_in_error_minutes),
      sign_in_ok: sum(:sign_in_ok, minute, @sign_in_error_minutes),
      sign_in_quiet_errors: sum(:sign_in_error, minute, @sign_in_quiet_minutes),
      sign_in_quiet_ok: sum(:sign_in_ok, minute, @sign_in_quiet_minutes),
      errors: sum(:errors, minute, @errors_minutes),
      queue_p95_ms: queue_p95(),
      memory_mb: div(:erlang.memory(:total), 1_048_576),
      run_queue: :erlang.statistics(:total_run_queue_lengths),
      rates_alone: Wx.Rates.fallback?()
    }
  end

  # The last `minutes` minutes, `minute` the last of them.
  defp sum(what, minute, minutes) do
    if :ets.whereis(@table) == :undefined do
      0
    else
      @table
      |> :ets.select([{{{what, :"$1"}, :"$2"}, [{:>, :"$1", minute - minutes}, {:"=<", :"$1", minute}], [:"$2"]}])
      |> Enum.sum()
    end
  end

  defp queue_p95 do
    queue_wait(Wx.Status.queue())
  rescue
    _ -> nil
  end

  @doc """
  A machine's p95 wait for a database connection, or nil when it says nothing yet: one that just
  started is still opening its connections, and a few slow queries aren't a busy database.
  """
  def queue_wait(%{p95_ms: p95, queries: queries, uptime_s: up}), do: if(up >= @queue_uptime_s and queries >= @queue_min_queries, do: p95)

  @doc "Every machine's numbers; `:unknown` for one that didn't answer."
  def machines do
    others = Node.list()

    remote =
      others
      |> :erpc.multicall(__MODULE__, :local, [], @node_timeout_ms)
      |> Enum.map(fn
        {:ok, %{} = m} -> m
        _ -> :unknown
      end)

    # From the database, so one machine asks for all.
    [Map.put(local(), :assistants, assistants()) | remote]
  end

  # A database that doesn't answer isn't this alert's business.
  defp assistants do
    Wx.MCP.Client.waiting()
  rescue
    _ -> nil
  catch
    :exit, _ -> nil
  end

  @doc "`:ok`, or `{:error, [line]}`: what's wrong across `machines` (from `machines/0`)."
  def check(machines, limits \\ limits()) do
    known = Enum.filter(machines, &is_map/1)
    total = fn key -> known |> Enum.map(&(Map.get(&1, key) || 0)) |> Enum.sum() end

    sign_in_errors = total.(:sign_in_errors)
    quiet_ok = total.(:sign_in_quiet_ok)
    quiet_tried = quiet_ok + total.(:sign_in_quiet_errors)
    errors = total.(:errors)
    p95 = known |> Enum.map(& &1[:queue_p95_ms]) |> Enum.filter(&is_number/1) |> Enum.max(fn -> 0 end)

    reasons =
      [
        sign_in_errors > 0 &&
          "sign-in emails failing (#{sign_in_errors} #{plural(sign_in_errors, "error")}, #{total.(:sign_in_ok)} sent in the last #{limits.sign_in_error_minutes} minutes)",
        sign_in_errors == 0 && quiet_tried >= limits.sign_in_min_attempts && quiet_ok == 0 &&
          "sign-in emails failing (0 of #{quiet_tried} sent in the last #{limits.sign_in_quiet_minutes} minutes)",
        errors > limits.errors_max && "errors: #{errors} in the last #{limits.errors_minutes} minutes",
        p95 > limits.queue_p95_ms && "database waiting: p95 queue #{round(p95)} ms",
        Enum.any?(known, &((&1[:memory_mb] || 0) > limits.memory_mb)) && "a machine is low on memory",
        Enum.any?(known, &((&1[:run_queue] || 0) > limits.run_queue_max)) && "a machine is overloaded",
        Enum.any?(known, &(&1[:rates_alone] == true)) && "rate limits counted per machine (their shared table is down)",
        total.(:assistants) > limits.assistants_max && "assistants: #{total.(:assistants)} registered in the last day that nobody connected"
      ]
      |> Enum.filter(&is_binary/1)

    if reasons == [], do: :ok, else: {:error, reasons}
  end

  defp plural(1, word), do: word
  defp plural(_, word), do: word <> "s"

  @doc "The answer, worked out now: status and body."
  def evaluate do
    case check(machines()) do
      :ok -> {200, "ok"}
      {:error, reasons} -> {503, Enum.join(reasons, "\n") <> "\n"}
    end
  rescue
    _ -> {503, "couldn't check\n"}
  end

  @doc "The answer for `GET /_alerts`: the one worked out in the last #{div(@cache_ms, 1000)} seconds, or a new one."
  def answer do
    GenServer.call(__MODULE__, :answer, @node_timeout_ms + 5_000)
  catch
    :exit, _ -> {503, "couldn't check\n"}
  end

  @doc false
  # The cache: `cached` is nil or {at_ms, answer}. Returns {answer, cached}.
  def cached(cached, now_ms, fun) do
    case cached do
      {at, answer} when now_ms - at < @cache_ms -> {answer, cached}
      _ -> fun.() |> then(&{&1, {now_ms, &1}})
    end
  end

  @impl true
  def handle_call(:answer, _from, state) do
    {answer, cached} = cached(state.cached, System.monotonic_time(:millisecond), &evaluate/0)
    {:reply, answer, %{state | cached: cached}}
  end

end
