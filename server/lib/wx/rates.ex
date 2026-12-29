defmodule Wx.Rates do
  @moduledoc """
  Rate limits against abuse (docs/limits.md, "Rate limits"). Each action has a
  window and a most, per person and per network (and per address, for sign-in
  emails). The defaults are in fixtures/rates.json. A server changes some with RATE_LIMITS
  (`parse/1`, read at start), which sets `config :wxnderlist, :rates,
  %{action => %{scope => %{seconds:, max:}}}` (tests set that themselves).

  `check(action, who)` says `:ok` or `{:error, {:rate_limited, action, retry_after}}`.
  `who` is a keyword list of scopes (`person: user_id, network: ip, email: address`);
  scopes with no rule or a nil value are skipped. One Mnesia transaction counts
  every scope at once: if any is full, nothing is counted.

  Counts live in a RAM Mnesia table keyed by `{window_start, action, scope}`.
  Scope values are hashed, so the table holds no addresses. If that table can't be
  used (Mnesia not running, the table gone), each machine counts in an ETS table of
  its own with the same limits, until the Mnesia table works again (checked every
  #{div(30_000, 1000)} seconds). Meanwhile `/_alerts` says so (`fallback?/0`, `Wx.Alerts`).

  This process makes the table at boot and drops finished windows every few
  minutes. When another machine of the cluster connects (DNSCluster, on Fly),
  the newer of the two drops its own counts and takes a copy of the older one's
  table, so every machine shares one set of counts (`join/2`).
  """

  use GenServer
  require Logger

  @table :wx_rates
  @local :wx_rates_local
  @sweep_every :timer.minutes(5)
  @recheck_every :timer.seconds(30)

  @fixture_path Path.expand("../../../fixtures/rates.json", __DIR__)
  @external_resource @fixture_path
  @rates @fixture_path
         |> File.read!()
         |> Jason.decode!()
         |> Map.new(fn {action, scopes} ->
           {String.to_atom(action),
            Map.new(scopes, fn {scope, %{"seconds" => s, "max" => m}} -> {String.to_atom(scope), %{seconds: s, max: m}} end)}
         end)

  @doc """
  RATE_LIMITS: JSON shaped like fixtures/rates.json, with only what's different, such as
  `{"comment": {"person": {"max": 100}}}`. What it leaves out keeps its default. Returns
  `{:ok, rules}` for the config, or `{:error, message}`: a mistake mustn't quietly leave a
  server with other limits than its owner thinks.
  """
  def parse(json) do
    case Jason.decode(json) do
      {:ok, %{} = actions} -> {:ok, Map.new(actions, &action/1)}
      _ -> {:error, "RATE_LIMITS isn't a JSON object."}
    end
  catch
    message -> {:error, "RATE_LIMITS: " <> message}
  end

  defp action({name, %{} = scopes}) do
    {action, defaults} = Enum.find(@rates, fn {a, _} -> to_string(a) == name end) || throw("there's no limit called #{inspect(name)}.")

    {action,
     Map.new(scopes, fn {scope, change} ->
       {kind, default} = Enum.find(defaults, fn {k, _} -> to_string(k) == scope end) || throw("#{name} has no #{inspect(scope)} limit.")
       {kind, rule(change, default, "#{name}, #{scope}")}
     end)}
  end

  defp action({name, _}), do: throw("#{name} needs an object, like {\"person\": {\"max\": 100}}.")

  defp rule(change, default, where) do
    ok? = is_map(change) and change != %{} and Enum.all?(change, fn {k, v} -> k in ["seconds", "max"] and is_integer(v) and v > 0 end)
    if ok?, do: %{seconds: change["seconds"] || default.seconds, max: change["max"] || default.max}, else: throw("#{where} takes \"max\" and \"seconds\", whole numbers above 0.")
  end

  @doc "Takes RATE_LIMITS into the config when the server starts. A mistake in it stops the start."
  def configure(json \\ System.get_env("RATE_LIMITS")) do
    if is_binary(json) and String.trim(json) != "" do
      case parse(json) do
        {:ok, rules} -> Application.put_env(:wxnderlist, :rates, rules)
        {:error, message} -> raise message
      end
    end

    :ok
  end

  @doc "Every action's rules, with overrides from config."
  def all do
    Map.merge(@rates, Application.get_env(:wxnderlist, :rates, %{}), fn _action, rules, override -> Map.merge(rules, override) end)
  end

  @doc """
  Counts one (or `amount`) of `action` for every scope in `who`, unless one is full.
  Options: `amount:` (default 1; bytes for uploads); for tests, `now:` (unix seconds)
  and `table:` (another Mnesia table).
  """
  def check(action, who, opts \\ []) do
    amount = Keyword.get(opts, :amount, 1)
    table = Keyword.get(opts, :table, @table)
    now = Keyword.get(opts, :now) || System.system_time(:second)
    rules = Map.get(all(), action, %{})

    scopes =
      for {kind, value} <- who, value != nil, rule when rule != nil <- [rules[kind]] do
        start = div(now, rule.seconds) * rule.seconds
        {{start, action, {kind, hash(value)}}, rule, start + rule.seconds}
      end

    if scopes == [] or amount <= 0, do: :ok, else: count(table, action, scopes, amount, now)
  end

  defp count(table, action, scopes, amount, now) do
    result =
      :mnesia.transaction(fn ->
        counted = for {key, rule, ends} <- scopes, do: {key, rule, ends, current(table, key)}

        case for({_key, rule, ends, n} <- counted, n + amount > rule.max, do: ends - now) do
          [] ->
            for {key, _rule, ends, n} <- counted, do: :mnesia.write({table, key, n + amount, ends})
            :ok

          waits ->
            {:full, Enum.max(waits)}
        end
      end)

    case result do
      {:atomic, :ok} -> :ok
      {:atomic, {:full, wait}} -> {:error, {:rate_limited, action, max(wait, 1)}}
      # The table can't be used (no table, Mnesia not running): count on this machine instead.
      {:aborted, reason} -> count_here(table, action, scopes, amount, now, reason)
    end
  catch
    :exit, reason -> count_here(table, action, scopes, amount, now, reason)
  end

  # The fallback: the same check in this machine's ETS table. Concurrent checks can each
  # pass a scope's last place at once; close enough for while it lasts.
  defp count_here(table, action, scopes, amount, now, reason) do
    if :ets.whereis(@local) == :undefined do
      # Not even the fallback's table (this process isn't running): allow rather than block.
      :ok
    else
      fall_back(table, reason)
      keys = for {key, rule, ends} <- scopes, do: {{table, key}, rule, ends}

      case for({key, rule, ends} <- keys, local_count(key) + amount > rule.max, do: ends - now) do
        [] ->
          for {key, _rule, ends} <- keys, do: :ets.update_counter(@local, key, {2, amount}, {key, 0, ends})
          :ok

        waits ->
          {:error, {:rate_limited, action, max(Enum.max(waits), 1)}}
      end
    end
  end

  defp local_count(key) do
    case :ets.lookup(@local, key) do
      [{^key, n, _ends}] -> n
      [] -> 0
    end
  end

  defp fall_back(table, reason) do
    if :ets.insert_new(@local, {{:fallback, table}, System.system_time(:second)}) do
      Logger.error("rate limits: the shared table #{inspect(table)} can't be used (#{inspect(reason)}); counting on this machine until it can")
    end
  end

  @doc "Whether this machine is counting on its own, because the shared table can't be used (for `Wx.Alerts`)."
  def fallback?(table \\ @table), do: :ets.whereis(@local) != :undefined and :ets.member(@local, {:fallback, table})

  @doc """
  When counting on this machine: back to the shared table if it works again (making it if
  Mnesia runs but the table is gone). `:ok`, or `:still_down`.
  """
  def recheck(table \\ @table) do
    if fallback?(table) do
      if table == @table, do: setup(table)

      case usable?(table) do
        true ->
          :ets.delete(@local, {:fallback, table})
          :ets.match_delete(@local, {{table, :_}, :_, :_})
          Logger.info("rate limits: the shared table #{inspect(table)} works again")
          :ok

        false ->
          :still_down
      end
    else
      :ok
    end
  end

  defp usable?(table) do
    :mnesia.table_info(table, :where_to_read) not in [:nowhere, nil]
  catch
    :exit, _ -> false
  end

  defp current(table, key) do
    case :mnesia.read(table, key, :write) do
      [{^table, ^key, n, _ends}] -> n
      [] -> 0
    end
  end

  defp hash(value) when is_tuple(value), do: value |> network() |> :erlang.term_to_binary() |> hash()
  defp hash(value), do: :crypto.hash(:sha256, to_string(value)) |> binary_part(0, 16)

  @doc """
  What counts as one network: an IPv4 address, or an IPv6 /64, which one home or phone usually
  has to itself (otherwise each of its addresses would have limits of its own).
  """
  def network({0, 0, 0, 0, 0, 0xFFFF, a, b}), do: {div(a, 256), rem(a, 256), div(b, 256), rem(b, 256)}
  def network({a, b, c, d, _, _, _, _}), do: {a, b, c, d, 0, 0, 0, 0}
  def network(ip), do: ip

  @doc "A 429 reply's body: what there were too many of, in plain words, and when to try again."
  def reply(action, retry_after), do: %{error: "rate_limited", message: message(action, retry_after), retry_after: retry_after}

  def message(:invitation, wait), do: "Too many invitations at once. Try again #{wait(wait)}."
  def message(:invite_link, wait), do: "Too many invite links at once. Try again #{wait(wait)}."
  def message(:invite_link_join, wait), do: "Too many invite links opened at once. Try again #{wait(wait)}."
  def message(:report, wait), do: "Too many reports at once. Try again #{wait(wait)}."
  def message(:diagnostic, wait), do: "Too many diagnostic reports at once. Try again #{wait(wait)}."
  def message(:comment, wait), do: "Too many comments at once. Try again #{wait(wait)}."
  def message(:message, wait), do: "Too many messages at once. Try again #{wait(wait)}."
  def message(:task, wait), do: "Too many new to-dos at once. Try again #{wait(wait)}."
  def message(:upload_bytes, wait), do: "Too much uploaded for now. Try again #{wait(wait)}."
  def message(:sign_in_email, wait), do: "Too many sign-in emails. Try again #{wait(wait)}."
  def message(:sign_in_code, wait), do: "Too many sign-in codes tried at once. Try again #{wait(wait)}."
  def message(:sign_in_link, wait), do: "Too many sign-in links opened at once. Try again #{wait(wait)}."
  def message(_action, wait), do: "Too many at once. Try again #{wait(wait)}."

  defp wait(seconds) when seconds <= 90, do: "in a minute"
  defp wait(seconds) when seconds < 3600, do: "in #{div(seconds + 59, 60)} minutes"
  defp wait(seconds) when seconds <= 5400, do: "in an hour"
  defp wait(seconds), do: "in #{div(seconds + 3599, 3600)} hours"

  # ── Who's asking ─────────────────────────────────────────────────────────

  @doc "Remembers the network a request came from, for checks further down (`client_ip/0`)."
  def put_client_ip(ip), do: Process.put(:wx_client_ip, ip)
  def client_ip, do: Process.get(:wx_client_ip)

  # ── The table and its sweeper ────────────────────────────────────────────

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Drops windows that have ended. Returns how many."
  def sweep(now \\ System.system_time(:second), table \\ @table) do
    spec = [{{table, :"$1", :_, :"$2"}, [{:"=<", :"$2", now}], [:"$1"]}]

    case :mnesia.transaction(fn ->
           keys = :mnesia.select(table, spec, :write)
           Enum.each(keys, &:mnesia.delete({table, &1}))
           length(keys)
         end) do
      {:atomic, n} -> n
      {:aborted, _} -> 0
    end
  catch
    :exit, _ -> 0
  after
    if :ets.whereis(@local) != :undefined do
      :ets.select_delete(@local, [{{{:_, :_}, :_, :"$1"}, [{:"=<", :"$1", now}], [true]}])
    end
  end

  @impl true
  def init(_opts) do
    :persistent_term.put({__MODULE__, :started}, System.system_time(:microsecond))
    :ets.new(@local, [:named_table, :public, :set, write_concurrency: true, read_concurrency: true])
    setup()
    _ = :net_kernel.monitor_nodes(true)
    for other <- Node.list(), do: send(self(), {:nodeup, other})
    schedule()
    Process.send_after(self(), :recheck, @recheck_every)
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    sweep()
    schedule()
    {:noreply, state}
  end

  def handle_info({:nodeup, other}, state) do
    join(other)
    {:noreply, state}
  end

  def handle_info({:nodedown, _}, state), do: {:noreply, state}

  def handle_info(:recheck, state) do
    recheck()
    Process.send_after(self(), :recheck, @recheck_every)
    {:noreply, state}
  end

  @doc "When this machine's rate counting started (the older machine's table wins a join)."
  def started, do: :persistent_term.get({__MODULE__, :started}, nil)

  @doc """
  Shares counts with `other`. The newer machine (by when its counting started,
  then by name) drops its table, joins the older one's Mnesia and takes a RAM
  copy of its table. The older one does nothing: the newer one comes to it.
  If joining fails, this machine counts on its own again.
  """
  def join(other, table \\ @table) do
    theirs = :erpc.call(other, __MODULE__, :started, [], 5_000)

    cond do
      theirs == nil ->
        :ok

      other in :mnesia.system_info(:running_db_nodes) ->
        :ok

      {started(), node()} < {theirs, other} ->
        :ok

      true ->
        _ = :mnesia.delete_table(table)

        with {:ok, [_ | _]} <- :mnesia.change_config(:extra_db_nodes, [other]),
             {:atomic, :ok} <- add_copy(table),
             :ok <- :mnesia.wait_for_tables([table], 5_000) do
          Logger.info("rate limits: sharing counts with #{other}")
          :ok
        else
          error ->
            Logger.warning("rate limits: couldn't join #{other} (#{inspect(error)}); counting here alone")
            setup(table)
            error
        end
    end
  catch
    kind, reason ->
      Logger.warning("rate limits: couldn't join #{other} (#{inspect({kind, reason})})")
      :error
  end

  defp add_copy(table) do
    case :mnesia.add_table_copy(table, node(), :ram_copies) do
      {:aborted, {:already_exists, ^table, _}} -> {:atomic, :ok}
      other -> other
    end
  end

  defp schedule, do: Process.send_after(self(), :sweep, @sweep_every)

  @doc "Makes the table (RAM only: nothing on disk, so a read-only release filesystem is fine)."
  def setup(table \\ @table) do
    case :mnesia.create_table(table, attributes: [:key, :count, :ends], ram_copies: [node()]) do
      {:atomic, :ok} -> :ok
      {:aborted, {:already_exists, ^table}} -> :ok
      {:aborted, reason} -> Logger.warning("rate limits off: no Mnesia table (#{inspect(reason)})")
    end

    :mnesia.wait_for_tables([table], 5_000)
  catch
    :exit, reason -> Logger.warning("rate limits off: Mnesia isn't running (#{inspect(reason)})")
  end
end
