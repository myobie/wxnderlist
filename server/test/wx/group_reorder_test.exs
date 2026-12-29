defmodule Wx.GroupReorderTest do
  @moduledoc "The same cases as WxCore (fixtures/group_reorder.json)."
  use ExUnit.Case, async: true

  @fixture Path.expand("../../../fixtures/group_reorder.json", __DIR__) |> File.read!() |> Jason.decode!()

  test "which views allow dragging within a group" do
    for c <- @fixture["allowed"] do
      assert Wx.GroupReorder.allowed?(c["smart"], c["sort"], c["grouping"]) == c["allowed"], inspect(c)
    end
  end

  test "which views let a to-do change groups" do
    for c <- @fixture["between"], do: assert(Wx.GroupReorder.between?(c["smart"]) == c["between"], inspect(c))
  end

  test "where a drop within a group lands" do
    for c <- @fixture["placement"] do
      want =
        case c["placement"] do
          %{"before" => id} -> {:before, id}
          %{"after" => id} -> {:after, id}
          nil -> nil
        end

      assert Wx.GroupReorder.placement(c["section"], c["dragged"], c["above"]) == want, c["name"]
    end
  end
end
