defmodule Wx.ListGroupsTest do
  @moduledoc "Choosing a list, in the sidebar's folders: fixtures/list_groups.json, shared with WxCore."
  use ExUnit.Case, async: true

  @cases Path.expand("../../../fixtures/list_groups.json", __DIR__) |> File.read!() |> Jason.decode!() |> Map.fetch!("cases")

  test "as in the shared fixture" do
    for {c, n} <- Enum.with_index(@cases) do
      items =
        for {item, i} <- Enum.with_index(c["sidebar"]), item != "l0" do
          case item do
            [id, lists] -> {if(rem(i + n, 2) == 0, do: :private_folder, else: :shared_folder), %{id: id}, Enum.map(lists, &{%{id: &1}, 0})}
            id -> {:list, %{id: id}, 0}
          end
        end

      groups = Wx.ListGroups.groups(%{inbox: {%{id: "l0"}, 0}, items: items}, c["without"])
      assert Enum.map(groups, fn {folder, lists} -> [folder && folder.id, Enum.map(lists, & &1.id)] end) == c["groups"], c["name"]
    end
  end
end
