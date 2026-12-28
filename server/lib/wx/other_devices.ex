defmodule Wx.OtherDevices do
  @moduledoc """
  Where to get Wxnderlist for your other devices (fixtures/other_devices.json), for Settings ▸ Support Us,
  or Other Devices where there are no tips.
  """

  # Shared with the apps (read at compile time).
  @fixture_path Path.expand("../../../fixtures/other_devices.json", __DIR__)
  @external_resource @fixture_path
  @fixture @fixture_path |> File.read!() |> Jason.decode!()

  @makers_path Path.expand("../../../fixtures/makers.json", __DIR__)
  @external_resource @makers_path
  @makers @makers_path |> File.read!() |> Jason.decode!()

  @doc "Who makes Wxnderlist, as at the bottom of the website: `line` and `people`."
  def makers, do: @makers

  def heading, do: @fixture["heading"]
  def all, do: @fixture["devices"]
  def get(id), do: Enum.find(all(), &(&1["id"] == id))

  # The hosted server, under each of its names.
  @hosted ["https://app.wxlist.app", "https://app.wxnderlist.app"]

  @doc "The line under the devices: how to get to your lists there, on the server at `server` (its origin)."
  def sign_in(_server, true), do: "Add your email in Account first, to sign in there and see your lists."
  def sign_in(server, false) when server in @hosted, do: "Sign in with the same email and your lists are there."
  def sign_in(server, false), do: "Sign in to #{address(server)} with the same email and your lists are there."

  defp address(server), do: String.replace(server, ~r{^https?://}, "")
end
