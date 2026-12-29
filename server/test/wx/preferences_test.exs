defmodule Wx.PreferencesTest do
  use Wx.DataCase, async: true

  import Wx.SyncHelpers
  alias Wx.{Preferences, UUIDv7}

  test "a personal sort bumps only its owner" do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Groceries")
    share!(ann, list, bob)
    watched = Enum.map([list, ann, bob, root!(ann), root!(bob)], &reload/1)
    [list, ann, bob, ann_root, _bob_root] = watched

    pref =
      assert_bumped(watched, [bob, root!(bob)] |> Enum.map(&reload/1), fn ->
        {:ok, %{value: pref}} =
          Preferences.create(bob, %{"id" => UUIDv7.generate(), "list_id" => list.id, "sort" => "alpha"})

        pref
      end)

    assert pref.sort == "alpha"
    _ = {ann, ann_root}

    {:ok, %{value: pref}} =
      Preferences.update(bob, pref.id, %{"revision" => pref.revision, "sort" => "manual", "manual_order" => [UUIDv7.generate()]})

    assert pref.sort == "manual"
    assert [%{id: id}] = Preferences.for_user(bob)
    assert id == pref.id
    assert Preferences.for_user(ann) == []
  end

  test "you need to see a list to have a preference for it, and only yours can be edited" do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Private")

    assert {:error, :not_found} =
             Preferences.create(bob, %{"id" => UUIDv7.generate(), "list_id" => list.id, "sort" => "alpha"})

    {:ok, %{value: pref}} = Preferences.create(ann, %{"id" => UUIDv7.generate(), "list_id" => list.id, "sort" => "recent"})
    assert {:error, :not_found} = Preferences.update(bob, pref.id, %{"revision" => pref.revision, "sort" => "alpha"})
    assert {:error, {:invalid, _}} = Preferences.update(ann, pref.id, %{"revision" => pref.revision, "sort" => "sideways"})
  end

  describe "Group By" do
    setup do
      ann = user!("ann")
      %{ann: ann, list: list!(ann, "Groceries")}
    end

    defp pref!(user, list, params) do
      {:ok, %{value: pref}} = Preferences.create(user, Map.merge(%{"id" => UUIDv7.generate(), "list_id" => list.id}, params))
      pref
    end

    test "is kept apart from the sort and my own order", %{ann: ann, list: list} do
      order = [UUIDv7.generate()]
      pref = pref!(ann, list, %{"sort" => "manual", "manual_order" => order})
      assert pref.group_by == nil

      {:ok, %{value: pref}} = Preferences.update(ann, pref.id, %{"revision" => pref.revision, "group_by" => "tag"})
      assert {pref.group_by, pref.sort, pref.manual_order} == {"tag", "manual", order}

      # A write that leaves it out (an app from before it) keeps it; null clears it.
      {:ok, %{value: pref}} = Preferences.update(ann, pref.id, %{"revision" => pref.revision, "sort" => "alpha", "manual_order" => []})
      assert {pref.group_by, pref.sort} == {"tag", "alpha"}
      {:ok, %{value: pref}} = Preferences.update(ann, pref.id, %{"revision" => pref.revision, "group_by" => nil})
      assert {pref.group_by, pref.sort} == {nil, "alpha"}
    end

    test "takes what a list offers, None too, and nothing else; the database agrees", %{ann: ann, list: list} do
      pref =
        Enum.reduce(Wx.Grouping.choices(nil), pref!(ann, list, %{}), fn by, pref ->
          {:ok, %{value: pref}} = Preferences.update(ann, pref.id, %{"revision" => pref.revision, "group_by" => by})
          assert pref.group_by == by
          pref
        end)

      # Smart lists alone group by list.
      for by <- ["list", "sideways"], do: assert({:error, {:invalid, _}} = Preferences.update(ann, pref.id, %{"revision" => pref.revision, "group_by" => by}))
    end

    test "is each member's own in a shared list", %{ann: ann, list: list} do
      bob = user!("bob")
      share!(ann, list, bob)
      {:ok, _} = Wx.Web.set_grouping(ann, {:list, list.id}, "date")
      {:ok, _} = Wx.Web.set_grouping(bob, {:list, list.id}, "person")
      assert {Wx.Web.chosen_grouping(ann, {:list, list.id}), Wx.Web.chosen_grouping(bob, {:list, list.id})} == {"date", "person"}
    end

    test "a sort picked on the web keeps it, and it keeps the sort", %{ann: ann, list: list} do
      {:ok, _} = Wx.Web.set_grouping(ann, {:list, list.id}, "date")
      assert Wx.Web.list_sort(ann, list.id) == "shared"
      {:ok, _} = Wx.Web.set_sort(ann, list.id, "alpha")
      assert Wx.Web.chosen_grouping(ann, {:list, list.id}) == "date"
      {:ok, _} = Wx.Web.set_grouping(ann, {:list, list.id}, "none")
      assert Wx.Web.list_sort(ann, list.id) == "alpha"
    end
  end

  test "a smart list's Group By setting takes what it offers, and auto for its default" do
    kinds = for "group_by." <> kind <- Map.keys(Wx.Setting.allowed()), do: kind
    offering = for "smart_list." <> kind <- Map.keys(Wx.Setting.allowed()), Wx.Grouping.choices(kind) != [], kind != "trash", do: kind
    assert Enum.sort(kinds) == Enum.sort(offering)

    for kind <- kinds do
      assert Enum.sort(Wx.Setting.allowed()["group_by." <> kind]) == Enum.sort(["auto" | Wx.Grouping.choices(kind)])
      assert Wx.Setting.default("group_by." <> kind) == "auto"
      assert Wx.Grouping.applied("auto", kind) == Wx.Grouping.standard(kind)
    end
  end
end
