defmodule Wx.ToastTest do
  @moduledoc "The small message at the bottom: fixtures/toast.json, shared with WxCore."
  use ExUnit.Case, async: true

  @cases Path.expand("../../../fixtures/toast.json", __DIR__) |> File.read!() |> Jason.decode!()

  test "its words" do
    for c <- @cases["undo"], do: assert(Wx.Toast.undo(c["count"]) == c["words"])
    for c <- @cases["completed"], do: assert(Wx.Toast.sentence("Completed", c["titles"]) == c["message"])
    for c <- @cases["deleted"], do: assert(Wx.Toast.sentence("Deleted", c["titles"]) == c["message"])

    for c <- @cases["moved"] do
      assert Wx.Toast.moved(c["list"]) == c["words"]
      assert "#{Wx.Toast.sentence("Moved", c["titles"])} to #{c["list"]}" == c["message"]
    end
  end

  test "how long it stays" do
    for c <- @cases["seconds"], do: assert(Wx.Toast.seconds(String.to_existing_atom(c["kind"]), c["words"]) == c["seconds"], c["words"])
  end
end
