defmodule Wx.OpenListsTest do
  use ExUnit.Case, async: true
  alias Wx.OpenLists

  @fixture Path.expand("../../../fixtures/open_lists.json", __DIR__) |> File.read!() |> Jason.decode!()

  test "opening and closing lists side by side (fixtures/open_lists.json, as WxCore)" do
    assert @fixture["most"] == OpenLists.most()

    for c <- @fixture["cases"] do
      open = c["open"]

      then =
        case c["do"] do
          "only" -> OpenLists.only(open, c["with"])
          "toggle" -> OpenLists.toggle(open, c["with"])
          "close" -> OpenLists.close(open, c["with"])
          "close_last" -> OpenLists.close_last(open)
          "keep" -> OpenLists.keep(open, &(&1 in c["existing"]))
        end

      assert then == c["then"], c["name"]
    end
  end

  test "an address can't hold a list twice, or more than fit" do
    assert OpenLists.new(~w(a a b b c d)) == ~w(a b c)
  end

  test "without room for all, the furthest from the one in use goes first" do
    assert OpenLists.out_first(3, 0) == [2, 1]
    assert OpenLists.out_first(3, 1) == [2, 0]
    assert OpenLists.out_first(3, 2) == [0, 1]
    assert OpenLists.out_first(2, 1) == [0]
  end
end
