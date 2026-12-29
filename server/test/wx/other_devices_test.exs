defmodule Wx.OtherDevicesTest do
  @moduledoc "What Settings says about your other devices (fixtures/other_devices.json, shared with the apps)."
  use ExUnit.Case, async: true

  @fixture Path.expand("../../../fixtures/other_devices.json", __DIR__) |> File.read!() |> Jason.decode!()

  for {c, i} <- Enum.with_index(@fixture["sign_in_cases"]) do
    @case c
    test "sign-in case #{i}: #{c["server"]}, guest: #{c["guest"]}" do
      assert Wx.OtherDevices.sign_in(@case["server"], @case["guest"]) == @case["text"]
    end
  end
end
