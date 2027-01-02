defmodule WxWeb.BackupApiTest do
  @moduledoc "GET /api/backup downloads the account; POST /api/backup restores it into another (what `wx backup` uses)."
  use WxWeb.ConnCase, async: false

  import Wx.SyncHelpers

  defp authed(token), do: build_conn() |> put_req_header("authorization", "Bearer #{token}")

  test "a backup downloaded from one account restores into another" do
    ann = user!("ann")
    list = list!(ann, "Garden")
    task!(ann, list, "Plant bulbs")

    zip = authed(Wx.Accounts.issue_token(ann)) |> get("/api/backup") |> response(200)
    assert <<"PK", _::binary>> = zip

    carol = user!("carol")

    reply =
      authed(Wx.Accounts.issue_token(carol))
      |> put_req_header("content-type", "application/zip")
      |> post("/api/backup", zip)
      |> json_response(200)

    assert reply["restored"]["lists"] == 1
    assert reply["restored"]["tasks"] == 1
    assert Wx.Backup.account(carol).tasks |> Enum.map(& &1.title) == ["Plant bulbs"]
  end

  test "a backup bigger than a restore takes is refused while it's read" do
    Application.put_env(:wxnderlist, :max_backup_upload_bytes, 20_000_000)
    on_exit(fn -> Application.delete_env(:wxnderlist, :max_backup_upload_bytes) end)
    carol = user!("carol")

    reply =
      authed(Wx.Accounts.issue_token(carol))
      |> put_req_header("content-type", "application/zip")
      |> post("/api/backup", :binary.copy(<<0>>, 25_000_000))
      |> json_response(413)

    assert reply["message"] == "That backup is over 20 MB."
  end

  test "it needs a signed-in user" do
    assert build_conn() |> get("/api/backup") |> json_response(401)
  end

  test "a backup sent while another of yours is being restored isn't read" do
    ann = user!("ann")
    test = self()

    busy =
      spawn_link(fn ->
        Wx.Backup.alone(ann, fn ->
          send(test, :busy)
          receive do: (:done -> :ok)
        end)
      end)

    assert_receive :busy
    # Read, it would be over the limit (413).
    Application.put_env(:wxnderlist, :max_backup_upload_bytes, 1_000)
    on_exit(fn -> Application.delete_env(:wxnderlist, :max_backup_upload_bytes) end)
    reply = authed(Wx.Accounts.issue_token(ann)) |> put_req_header("content-type", "application/zip") |> post("/api/backup", :binary.copy(<<0>>, 2_000))
    assert json_response(reply, 429)["error"] == "busy"
    send(busy, :done)
  end
end
