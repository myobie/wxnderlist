defmodule Wx.AlertsTest do
  # Not async: it counts errors in Wx.Errors, which every test shares.
  use WxWeb.ConnCase, async: false

  alias Wx.Alerts

  # Counts go in a minute far from now, so other tests' sign-ins and errors (counted in the
  # real minute) never reach these windows.
  setup do
    %{m: Alerts.minute() + 1_000_000 + System.unique_integer([:positive])}
  end

  defp quiet, do: %{sign_in_errors: 0, sign_in_ok: 0, sign_in_quiet_errors: 0, sign_in_quiet_ok: 0, errors: 0, queue_p95_ms: 1.0}

  defp counted(what, minute, n), do: for(_ <- 1..n, do: Alerts.count(what, minute))

  test "well: ok, and a machine that doesn't answer is unknown, not failing", %{m: m} do
    assert Alerts.check([Alerts.local(m)]) == :ok
    assert Alerts.check([quiet(), :unknown]) == :ok
    assert Alerts.check([:unknown]) == :ok
  end

  test "sign-in emails: any failure in the last 15 minutes", %{m: m} do
    Alerts.count(:sign_in_ok, m)
    assert Alerts.check([Alerts.local(m)]) == :ok

    Alerts.count(:sign_in_error, m - 14)
    assert {:error, ["sign-in emails failing (1 error, 1 sent in the last 15 minutes)"]} = Alerts.check([Alerts.local(m)])

    # Across machines.
    assert {:error, ["sign-in emails failing (3 errors, 0 sent in the last 15 minutes)"]} =
             Alerts.check([%{quiet() | sign_in_errors: 1}, %{quiet() | sign_in_errors: 2}, :unknown])

    # Older than 15 minutes, with a sign-in sent since: well again.
    assert Alerts.check([Alerts.local(m + 1)]) == :ok
  end

  test "sign-in emails: 3 tried in the last 30 minutes and none sent", %{m: m} do
    counted(:sign_in_error, m - 20, 2)
    assert Alerts.check([Alerts.local(m)]) == :ok

    Alerts.count(:sign_in_error, m - 25)
    assert {:error, ["sign-in emails failing (0 of 3 sent in the last 30 minutes)"]} = Alerts.check([Alerts.local(m)])

    Alerts.count(:sign_in_ok, m - 29)
    assert Alerts.check([Alerts.local(m)]) == :ok
  end

  test "sign-in emails are counted from Wx.Mailer's telemetry event; other kinds aren't" do
    before = Alerts.local()
    :telemetry.execute([:wx, :email, :sent], %{count: 1}, %{kind: "sign_in", result: "error"})
    :telemetry.execute([:wx, :email, :sent], %{count: 1}, %{kind: "invitation", result: "error"})
    :telemetry.execute([:wx, :email, :sent], %{count: 1}, %{kind: "sign_in", result: "ok"})
    now = Alerts.local()
    # At least (other tests may sign in meanwhile), and the invitation isn't a sign-in.
    assert now.sign_in_errors >= before.sign_in_errors + 1
    assert now.sign_in_ok >= before.sign_in_ok + 1
  end

  test "errors: more than 20 new in the last 5 minutes, all machines together", %{m: m} do
    counted(:errors, m - 4, 20)
    counted(:errors, m - 5, 30)
    assert Alerts.check([Alerts.local(m)]) == :ok

    Alerts.count(:errors, m)
    assert {:error, ["errors: 21 in the last 5 minutes"]} = Alerts.check([Alerts.local(m)])
    assert {:error, ["errors: 21 in the last 5 minutes"]} = Alerts.check([%{quiet() | errors: 11}, %{quiet() | errors: 10}])
  end

  test "Wx.Errors counts as it records" do
    before = Alerts.local().errors
    Wx.Errors.note_log("a test error")
    assert Alerts.local().errors >= before + 1
  after
    Wx.Errors.clear()
  end

  test "database waiting: a machine's p95 queue over 250 ms" do
    assert Alerts.check([%{quiet() | queue_p95_ms: 250.0}, %{quiet() | queue_p95_ms: nil}]) == :ok
    assert {:error, ["database waiting: p95 queue 400 ms"]} = Alerts.check([quiet(), %{quiet() | queue_p95_ms: 399.6}])
  end

  test "very many assistants registered in the last day that nobody connected" do
    register = fn -> {:ok, _} = Wx.MCP.Client.register(%{"redirect_uris" => ["https://many.example/cb"]}) end
    limits = Map.put(Alerts.limits(), :assistants_max, 2)
    for _ <- 1..3, do: register.()
    [client | _] = Wx.Repo.all(Wx.MCP.Client)
    # Only this number: other tests' errors are in this machine's others.
    now = fn -> [Map.put(quiet(), :assistants, hd(Alerts.machines()).assistants)] end
    import Ecto.Query, only: [from: 2]
    one = from(c in Wx.MCP.Client, where: c.id == ^client.id)

    assert {:error, ["assistants: 3 registered in the last day that nobody connected"]} = Alerts.check(now.(), limits)
    assert Alerts.check(now.()) == :ok

    # Connected ones and older ones don't count.
    Wx.MCP.Client.connected(client.id)
    assert Alerts.check(now.(), limits) == :ok
    Wx.Repo.update_all(one, set: [connected: false, used_at: DateTime.add(DateTime.utc_now(), -25, :hour)])
    assert Alerts.check(now.(), limits) == :ok
  end

  test "a machine low on memory or overloaded" do
    assert {:error, ["a machine is low on memory"]} = Alerts.check([quiet(), Map.put(quiet(), :memory_mb, 3_500)])
    assert {:error, ["a machine is overloaded"]} = Alerts.check([Map.put(quiet(), :run_queue, 900)])
    assert Alerts.check([Map.merge(quiet(), %{memory_mb: 400, run_queue: 3})]) == :ok
    assert {:error, ["rate limits counted per machine (their shared table is down)"]} =
             Alerts.check([quiet(), Map.put(quiet(), :rates_alone, true)])
    # This machine's own numbers are in what it reports.
    assert %{memory_mb: mb, run_queue: q, rates_alone: false} = Alerts.local()
    assert is_integer(mb) and is_integer(q)
  end

  test "a machine that just started, or one hardly used, doesn't say the database is waiting" do
    busy = %{p95_ms: 333.0, queries: 5_000, uptime_s: 3_600}
    assert Alerts.queue_wait(busy) == 333.0
    assert Alerts.queue_wait(%{busy | uptime_s: 60}) == nil
    assert Alerts.queue_wait(%{busy | queries: 61}) == nil
    assert Alerts.queue_wait(%{busy | p95_ms: nil}) == nil
    assert %{uptime_s: up, queries: n} = Wx.Status.queue()
    assert is_integer(up) and is_integer(n)
    assert Alerts.check([%{quiet() | queue_p95_ms: Alerts.queue_wait(%{busy | uptime_s: 60})}]) == :ok
  end

  test "every problem at once, a line each" do
    assert {:error, [_, _, _]} = Alerts.check([%{quiet() | sign_in_errors: 1, errors: 42, queue_p95_ms: 900.0}])
  end

  test "the body never holds an address or an error's text" do
    for _ <- 1..25, do: Wx.Errors.note_log("boom: couldn't email alice@example.com about 0190f5a2-1111-7000-8000-000000000000")
    :telemetry.execute([:wx, :email, :sent], %{count: 1}, %{kind: "sign_in", result: "error"})

    {503, body} = Alerts.evaluate()
    assert body =~ "sign-in emails failing"
    assert body =~ "errors: "
    refute body =~ "@"
    refute body =~ "alice"
    refute body =~ "boom"
    refute body =~ "0190f5a2"
    # Only the fixed phrases, with numbers in them.
    for line <- String.split(body, "\n", trim: true) do
      assert line =~ ~r/^(sign-in emails failing \((\d+ errors?, \d+ sent in the last \d+ minutes|0 of \d+ sent in the last \d+ minutes)\)|errors: \d+ in the last \d+ minutes|database waiting: p95 queue \d+ ms)$/
    end
  after
    Wx.Errors.clear()
  end

  test "the answer is worked out at most every 30 seconds" do
    first = fn -> {200, "ok"} end
    second = fn -> {503, "errors: 99 in the last 5 minutes\n"} end

    {answer, cached} = Alerts.cached(nil, 1_000, first)
    assert answer == {200, "ok"}
    assert {{200, "ok"}, ^cached} = Alerts.cached(cached, 30_999, second)
    assert {{503, _}, {31_000, {503, _}}} = Alerts.cached(cached, 31_000, second)
  end

  test "GET /_alerts answers without a secret, as plain text, and never caches", %{conn: conn} do
    conn = get(conn, "/_alerts")
    assert conn.status in [200, 503]
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert ["text/plain" <> _] = get_resp_header(conn, "content-type")
    if conn.status == 200, do: assert(conn.resp_body == "ok")

    # The same answer again within 30 seconds, even with something new wrong.
    for _ <- 1..25, do: Wx.Errors.note_log("another test error")
    again = get(build_conn(), "/_alerts")
    assert {again.status, again.resp_body} == {conn.status, conn.resp_body}
  after
    Wx.Errors.clear()
  end
end
