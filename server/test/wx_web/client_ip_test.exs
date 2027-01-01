defmodule WxWeb.ClientIPTest do
  # Not async: it changes which header is trusted.
  use ExUnit.Case, async: false

  alias WxWeb.ClientIP

  setup do
    on_exit(fn -> Application.delete_env(:wxnderlist, :client_ip_header) end)
  end

  test "no trusted header: the connection's address, whatever headers say" do
    conn = %{Plug.Test.conn(:get, "/") | remote_ip: {1, 2, 3, 4}} |> Plug.Conn.put_req_header("fly-client-ip", "9.9.9.9")
    assert ClientIP.from_conn(conn) == {1, 2, 3, 4}
    assert ClientIP.from_connect_info(%{peer_data: %{address: {1, 2, 3, 4}}, x_headers: [{"x-real-ip", "9.9.9.9"}]}) == {1, 2, 3, 4}
  end

  test "a trusted header wins; a socket that can't see it knows no address (not the proxy's)" do
    Application.put_env(:wxnderlist, :client_ip_header, "Fly-Client-IP")
    conn = %{Plug.Test.conn(:get, "/") | remote_ip: {1, 2, 3, 4}} |> Plug.Conn.put_req_header("fly-client-ip", "9.9.9.9")
    assert ClientIP.from_conn(conn) == {9, 9, 9, 9}
    assert ClientIP.from_connect_info(%{peer_data: %{address: {1, 2, 3, 4}}, x_headers: []}) == nil

    Application.put_env(:wxnderlist, :client_ip_header, "x-real-ip")
    assert ClientIP.from_connect_info(%{peer_data: %{address: {1, 2, 3, 4}}, x_headers: [{"x-real-ip", "9.9.9.9"}]}) == {9, 9, 9, 9}
  end

  test "a proxy that adds to the header: the address it added, the last one, never what the visitor sent before it" do
    Application.put_env(:wxnderlist, :client_ip_header, "x-forwarded-for")
    from = fn headers -> ClientIP.from_conn(%{Plug.Test.conn(:get, "/") | remote_ip: {1, 2, 3, 4}, req_headers: headers}) end

    assert from.([{"x-forwarded-for", "8.8.8.8, 9.9.9.9"}]) == {9, 9, 9, 9}
    assert from.([{"x-forwarded-for", "8.8.8.8"}, {"x-forwarded-for", "9.9.9.9"}]) == {9, 9, 9, 9}
    # The last one is the proxy's: when it isn't an address, the ones before it still can't be trusted.
    assert from.([{"x-forwarded-for", "8.8.8.8, unknown"}]) == {1, 2, 3, 4}
    assert ClientIP.from_connect_info(%{x_headers: [{"x-forwarded-for", "8.8.8.8"}, {"x-forwarded-for", "7.7.7.7, 2001:db8::1"}]}) == {0x2001, 0xDB8, 0, 0, 0, 0, 0, 1}
  end
end
