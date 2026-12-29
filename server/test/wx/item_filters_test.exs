defmodule Wx.ItemFiltersTest do
  @moduledoc """
  The filter pills above a list: its tags, then its kinds; a picked one alone, narrowed
  once more by one of the other sort. The same cases as WxCore (fixtures/item_filters.json).
  """
  use ExUnit.Case, async: true

  @fixture Path.expand("../../../fixtures/item_filters.json", __DIR__) |> File.read!() |> Jason.decode!()

  test "every case in the shared fixture" do
    for c <- @fixture["cases"] do
      items = c["items"] |> Enum.with_index() |> Enum.map(fn {i, n} -> Map.merge(i, %{"id" => "t#{n}"}) end)
      counted = for i <- items, (i["completed"] || false) == (c["view"] == "completed"), do: %{id: i["id"], kind: i["kind"], title: i["title"]}
      types = for i <- items, i["file"], into: %{}, do: {i["id"], i["file"]}
      bar = Wx.Web.item_bar(counted, types, c["chosen"])
      assert Enum.map(bar.pills, &[&1.id, &1.label, &1.count, &1.pick]) == c["pills"], c["name"]
      assert for(p <- bar.pills, p.on, do: p.id) == c["on"], c["name"]
      assert bar.selected == c["selected"], c["name"]
    end
  end

  test "adding with a tag picked adds the tag (the shared fixture's adding cases)" do
    for c <- @fixture["adding"] do
      assert Wx.Web.adding_with_filter(c["title"], c["chosen"]) == c["adds"], c["name"]
    end
  end

  test "a tag picked shows only its items" do
    items = [%{id: "1", kind: "todo", title: "Milk #shop"}, %{id: "2", kind: "todo", title: "Call Sam"}, %{id: "3", kind: "page", title: "List #Shop"}]
    assert Enum.filter(items, &Wx.Web.item_matches?(&1, "tag:shop", %{})) |> Enum.map(& &1.id) == ["1", "3"]
    assert Enum.filter(items, &Wx.Web.item_matches?(&1, "tag:shop|pages", %{})) |> Enum.map(& &1.id) == ["3"]
    assert Enum.count(items, &Wx.Web.item_matches?(&1, "all", %{})) == 3
  end

  test "lists and smart lists have pills, but Agents (as WxCore's ItemFilter.filters)" do
    assert Wx.Web.item_pills?({:list, "l1"})
    for kind <- ~w(today tomorrow assigned starred all completed), do: assert(Wx.Web.item_pills?({:smart, kind}), kind)
    refute Wx.Web.item_pills?({:smart, "agents"})
    refute Wx.Web.item_pills?({:search, "milk"})
  end
end
