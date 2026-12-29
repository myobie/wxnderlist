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
          "all" -> OpenLists.all(open, c["with"])
          "beside" -> OpenLists.beside(open, c["with"])
          "close" -> OpenLists.close(open, c["with"])
          "close_last" -> OpenLists.close_last(open)
          "keep" -> OpenLists.keep(open, &(&1 in c["existing"]))
        end

      assert then == c["then"], c["name"]
    end
  end

  test "an address can't hold a list twice, or more than there may be" do
    assert OpenLists.new(~w(a a b b c d)) == ~w(a b c d)
    assert OpenLists.new(Enum.to_list(0..20)) == Enum.to_list(0..11)
  end
end
