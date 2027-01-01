defmodule WxWeb.DeviceNameTest do
  @moduledoc "The name a device gives itself when it signs in: kept, shown in Settings and emailed, so it's short, and words."
  use WxWeb.ConnCase, async: false

  import Ecto.Query
  import Wx.SyncHelpers
  alias Wx.{Repo, SignIn}

  setup do
    before = Application.get_env(:wxnderlist, :try_without_account)
    Application.put_env(:wxnderlist, :try_without_account, true)
    on_exit(fn -> if is_nil(before), do: Application.delete_env(:wxnderlist, :try_without_account), else: Application.put_env(:wxnderlist, :try_without_account, before) end)
    :ok
  end

  defp kept(%{"user_id" => id}) do
    name = Repo.one!(from t in Wx.ApiToken, where: t.user_id == ^id, select: t.name)
    logged = Repo.one!(from e in Wx.Security.Event, where: e.user_id == ^id and e.kind == "signed_in", select: e.detail)["device"]
    assert name == logged
    name
  end

  defp send!(path, body), do: build_conn() |> put_req_header("content-type", "application/json") |> post(path, Jason.encode!(body)) |> json_response(200)

  # Every way in that takes a name: a code, a link, and no account.
  defp ways(device) do
    for way <- [:code, :link, :try] do
      user = user!("ann")

      case way do
        :code -> {:ok, code} = SignIn.code_for(user); send!("/api/sign_in/verify", %{email: user.email, code: code, device: device})
        :link -> {:ok, %{link: link}} = SignIn.for_device(user); send!("/api/sign_in/link", %{token: link |> String.split("/") |> List.last(), device: device})
        :try -> send!("/api/try", %{device: device})
      end
      |> kept()
    end
  end

  test "a name is kept as it is, and cut when it's endless" do
    assert ways("Ann’s iPhone") == List.duplicate("Ann’s iPhone", 3)
    assert ways(String.duplicate("é", 5000)) == List.duplicate(String.duplicate("é", 100), 3)
    assert ways("Ann's\r\n\0 Mac") == List.duplicate("Ann's Mac", 3)
  end

  test "what isn't words is no name, and the sign-in works" do
    for odd <- [%{"a" => 1}, ["x"], 5, "", " \n"], do: assert(ways(odd) == [nil, nil, nil])
  end
end
