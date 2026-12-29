defmodule Wx.UserItemsTest do
  use Wx.DataCase, async: true

  import Wx.SyncHelpers
  alias Wx.{UserItems, UUIDv7}

  test "settings: create, update, one per key, only known keys, only yours" do
    ann = user!("ann")
    bob = user!("bob")
    params = %{"id" => UUIDv7.generate(), "key" => "badge", "value" => "inbox"}

    watched = [reload(ann), root!(ann), reload(bob), root!(bob)]
    [_, _, _, _] = watched

    {:ok, %{value: setting}} = UserItems.create(ann, :setting, params)
    assert setting.value == "inbox"
    assert root!(bob).revision == Enum.at(watched, 3).revision

    {:ok, %{value: updated}} = UserItems.update(ann, :setting, setting.id, %{"revision" => setting.revision, "value" => "off"})
    assert updated.value == "off"

    assert {:error, {:invalid, _}} = UserItems.create(ann, :setting, %{"id" => UUIDv7.generate(), "key" => "badge", "value" => "x"})
    assert {:error, {:invalid, _}} = UserItems.create(ann, :setting, %{"id" => UUIDv7.generate(), "key" => "nope", "value" => "x"})
    assert {:error, :not_found} = UserItems.update(bob, :setting, setting.id, %{"revision" => updated.revision, "value" => "x"})
    assert [%{key: "badge"}] = UserItems.list(ann, :setting)
    assert UserItems.list(bob, :setting) == []
  end

  test "setting values are checked against fixtures/settings.json" do
    ann = user!("ann")
    create = fn key, value -> UserItems.create(ann, :setting, %{"id" => UUIDv7.generate(), "key" => key, "value" => value}) end

    assert {:ok, _} = create.("smart_list.all", "auto")
    assert {:error, {:invalid, _}} = create.("smart_list.today", "true")
    assert {:error, {:invalid, _}} = create.("sounds", "yes")
    assert {:ok, _} = create.("activity_read_at", "2026-11-27T10:00:00Z")
    assert {:error, {:invalid, _}} = create.("activity_read_at", "yesterday")

    for {key, values} <- Wx.Setting.allowed(), is_list(values), do: assert(is_binary(key) and values != [])
  end

  test "what a smart list looks for is its own, or a query" do
    ann = user!("ann")
    create = fn key, value -> UserItems.create(ann, :setting, %{"id" => UUIDv7.generate(), "key" => key, "value" => value}) end

    assert {:ok, %{value: row}} = create.("smart_query.today", "?due:today who:me")
    for value <- ["auto", "?", "?" <> String.duplicate("a", 500)], do: assert(Wx.Setting.changeset(row, %{"value" => value}).valid?)
    for value <- ["due:today", "", "?a\nb", "?" <> String.duplicate("a", 501)], do: assert({:error, {:invalid, _}} = create.("smart_query.all", value))
    assert {:ok, _} = create.("smart_query.agents", "?assigned:my-agents is:starred")
    assert {:error, {:invalid, _}} = create.("smart_query.elsewhere", "auto")
  end

  test "a saved search is a setting with its own key" do
    ann = user!("ann")
    key = "saved_search." <> UUIDv7.generate()
    create = fn key, value -> UserItems.create(ann, :setting, %{"id" => UUIDv7.generate(), "key" => key, "value" => value}) end
    value = fn change -> Jason.encode!(Map.merge(%{"title" => "🏡 Home", "query" => "who:me milk", "position" => "a0"}, change)) end

    assert {:ok, %{value: row}} = create.(key, value.(%{}))
    assert {:error, {:invalid, _}} = create.("saved_search.one", value.(%{}))

    for bad <- [%{"title" => ""}, %{"title" => String.duplicate("a", 256)}, %{"query" => ""}, %{"query" => String.duplicate("a", 501)}, %{"position" => 1}, %{"more" => "x"}] do
      assert {:error, {:invalid, _}} = create.("saved_search." <> UUIDv7.generate(), value.(bad))
    end

    assert {:error, {:invalid, _}} = create.("saved_search." <> UUIDv7.generate(), "not json")

    assert {:ok, %{value: renamed}} = UserItems.update(ann, :setting, row.id, %{"revision" => row.revision, "value" => value.(%{"title" => "Shop"})})
    assert Jason.decode!(renamed.value)["title"] == "Shop"

    for _ <- 2..Wx.Setting.saved_searches(), do: assert({:ok, _} = create.("saved_search." <> UUIDv7.generate(), value.(%{})))
    assert {:error, {:invalid, _}} = create.("saved_search." <> UUIDv7.generate(), value.(%{}))
    assert {:error, {:invalid, _}} = UserItems.write_settings(ann, [%{"id" => UUIDv7.generate(), "key" => "saved_search." <> UUIDv7.generate(), "value" => value.(%{})}])

    # Deleting one makes room.
    assert {:ok, _} = UserItems.delete(ann, :setting, renamed.id, %{"revision" => renamed.revision})
    assert {:ok, _} = create.("saved_search." <> UUIDv7.generate(), value.(%{}))
  end

  test "every choice has a label for each value the server accepts" do
    choices = ["new_todo_position", "start_week", "badge", "font", "appearance"] ++ for("smart_list." <> _ = key <- Map.keys(Wx.Setting.allowed()), do: key)

    for key <- choices do
      assert Enum.sort(for {_, value} <- Wx.Setting.options(key), do: value) == Enum.sort(Wx.Setting.allowed()[key]), key
    end
  end
end
