defmodule WxWeb.CalendarTest do
  use WxWeb.ConnCase, async: true

  import Wx.SyncHelpers
  alias Wx.Api.Router

  defp secret(url), do: url |> URI.parse() |> Map.get(:path) |> String.replace_prefix("/calendar/", "")

  test "the feed has open to-dos with due dates from every list you're on, as all-day events", %{conn: conn} do
    ann = user!("ann")
    bob = user!("bob")
    trip = list!(ann, "Trip")
    shared = list!(bob, "Bob's, with commas; and semicolons")
    share!(bob, shared, ann)
    task!(ann, trip, "renew passport", %{"due_date" => "2026-12-03", "starred" => true})
    task!(ann, trip, "water plants", %{"due_date" => "2026-12-01", "recurrence_type" => "week", "recurrence_interval" => 2})
    task!(ann, trip, "change filters", %{"due_date" => "2026-12-04", "recurrence_type" => "month", "recurrence_interval" => 3, "recurrence_from" => "completed"})
    task!(ann, trip, "someday")
    task!(bob, shared, "book a table for the team dinner at the place by the river with the long name", %{"due_date" => "2026-12-05"})
    done = task!(ann, trip, "already done", %{"due_date" => "2026-12-02"})
    {:ok, _} = Router.call("PUT", "tasks/#{done.id}", %{"revision" => reload(done).revision, "completed" => true}, ann)
    private = list!(bob, "Bob only")
    task!(bob, private, "bob's secret", %{"due_date" => "2026-12-02"})

    {:ok, %{url: url}} = Router.call("POST", "calendar_feed", %{}, ann)
    conn = get(conn, "/calendar/#{secret(url)}")
    assert response_content_type(conn, :ics) =~ "text/calendar"
    body = response(conn, 200)

    assert String.starts_with?(body, "BEGIN:VCALENDAR\r\n")
    assert body =~ "SUMMARY:★ renew passport\r\n"
    assert body =~ "DTSTART;VALUE=DATE:20261203\r\nDTEND;VALUE=DATE:20261204\r\n"
    assert body =~ "RRULE:FREQ=WEEKLY;INTERVAL=2\r\n"
    # Counted from the day it's completed, only its next day is known: there, and not repeated.
    assert body =~ "SUMMARY:change filters\r\n" and length(Regex.scan(~r/RRULE/, body)) == 1
    assert body =~ "DESCRIPTION:In Bob's\\, with commas\\; and semicolons\r\n"
    refute body =~ "someday"
    refute body =~ "already done"
    refute body =~ "bob's secret"
    # Long lines fold at 75 octets.
    assert body |> String.split("\r\n") |> Enum.all?(&(byte_size(&1) <= 75))
    assert body =~ "\r\n "
    unfolded = String.replace(body, "\r\n ", "")
    assert unfolded =~ "SUMMARY:book a table for the team dinner at the place by the river with the long name\r\n"
  end

  test "a new URL replaces the old; revoked or MCP secrets don't work as feeds", %{conn: conn} do
    ann = user!("ann")
    {:ok, %{url: first}} = Router.call("POST", "calendar_feed", %{}, ann)
    {:ok, %{url: second}} = Router.call("POST", "calendar_feed", %{}, ann)
    assert response(get(conn, "/calendar/#{secret(first)}"), 404)
    assert response(get(build_conn(), "/calendar/#{secret(second)}"), 200)

    # An MCP secret isn't a calendar secret, and vice versa.
    {:ok, %{agent: agent}} = Wx.Agents.create(ann, nil, "claude")
    {:ok, %{url: mcp}} = Wx.McpUrls.create(agent, "connector")
    mcp_secret = mcp |> URI.parse() |> Map.get(:path) |> String.replace_prefix("/mcp/", "")
    assert response(get(build_conn(), "/calendar/#{mcp_secret}.ics"), 404)
    assert is_nil(Wx.McpUrls.user_for_secret(String.replace_suffix(secret(second), ".ics", ""), "mcp"))
    assert Wx.McpUrls.list(agent) |> length() == 1

    {:ok, _} = Router.call("DELETE", "calendar_feed", %{}, ann)
    assert response(get(build_conn(), "/calendar/#{secret(second)}"), 404)
  end
end
