defmodule WxWeb.RequestSizeTest do
  @moduledoc "A request has room for the biggest page (docs/limits.md: 2 MB, in Base64, and 2 MB of plain text), and no more than 8 MB."
  use WxWeb.ConnCase, async: true

  defp send_json(bytes) do
    body = Jason.encode!(%{token: "short", padding: String.duplicate("a", bytes)})
    build_conn() |> put_req_header("content-type", "application/json") |> post("/api/sign_in/agent", body)
  end

  test "5 MB of JSON is read; 9 MB isn't" do
    # Read, and answered: that token is too short.
    assert send_json(5_000_000) |> json_response(422)
    assert_error_sent 413, fn -> send_json(9_000_000) end
  end
end
