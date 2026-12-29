defmodule Wx.TrashTest do
  # Changes the limits, and whether sweeping is on.
  use Wx.DataCase, async: false

  import Ecto.Query
  import Wx.SyncHelpers
  alias Wx.{Folders, ListItems, Lists, Repo, Tasks, Trash, UUIDv7}
  alias Wx.Api.Router
  alias Wx.Sync.Reads

  defp put_limits(limits) do
    Application.put_env(:wxnderlist, :limits, Map.new(limits))
    on_exit(fn -> Application.delete_env(:wxnderlist, :limits) end)
  end

  defp delete!(user, task), do: elem(Tasks.delete(user, task.id, %{"revision" => reload(task).revision}), 1).value
  defp delete_list!(user, list), do: elem(Lists.delete(user, list.id, %{"revision" => reload(list).revision}), 1).value
  defp children(user, list, params), do: elem(Router.call("GET", "/lists/#{list.id}/children", params, user), 1).revisions
  defp ids(rows), do: rows |> Enum.map(& &1.id) |> Enum.sort()

  defp shared do
    [ann, bob, eve] = Enum.map(~w(ann bob eve), &user!/1)
    list = list!(ann, "Trip")
    share!(ann, list, bob)
    %{ann: ann, bob: bob, eve: eve, list: list}
  end

  defp subtask!(user, task) do
    {:ok, %{value: s}} = ListItems.create(user, :subtask, %{"id" => UUIDv7.generate(), "task_id" => task.id, "title" => "Socks", "position" => "a0"})
    s
  end

  defp folder!(user, title \\ "Home") do
    {:ok, %{value: f}} = Folders.create_shared(user, %{"id" => UUIDv7.generate(), "membership_id" => UUIDv7.generate(), "title" => title})
    f
  end

  defp list_in!(user, folder, title) do
    {:ok, %{value: l}} = Lists.create(user, %{"id" => UUIDv7.generate(), "title" => title, "shared_folder_id" => folder.id})
    l
  end

  describe "an item in the Trash" do
    test "says who put it there, and is sent only to an app that asks" do
      %{ann: ann, bob: bob, eve: eve, list: list} = shared()
      [kept, gone] = [task!(ann, list, "Pack"), task!(ann, list, "Old")]
      subtask = subtask!(ann, gone)
      assert delete!(bob, gone).deleted_by_id == bob.id

      # An app from before the Trash: exactly as if it were deleted.
      old = children(ann, list, %{})
      assert ids(old["tasks"]) == [kept.id]
      assert old["subtasks"] == []
      refute Map.has_key?(old, "trash")
      assert Reads.tasks_by_ids(ann, [gone.id]) == []
      assert ListItems.by_ids(ann, :subtask, [subtask.id]) == []

      # One that knows it, over the socket or HTTP.
      for trash <- [true, "true"] do
        new = children(ann, list, %{"trash" => trash})
        assert ids(new["tasks"]) == [kept.id]
        assert ids(new["trash"]) == [gone.id]
        assert ids(new["subtasks"]) == [subtask.id]
        {:ok, %{objects: [row]}} = Router.call("GET", "/tasks", %{"ids" => [gone.id], "trash" => trash}, ann)
        assert row.deleted_by_id == bob.id and is_binary(row.deleted_at)
        assert {:ok, %{objects: [%{id: _}]}} = Router.call("GET", "/subtasks", %{"ids" => [subtask.id], "trash" => trash}, ann)
      end

      # Someone who isn't in the list learns nothing.
      assert Enum.all?(children(eve, list, %{"trash" => true}), fn {_, rows} -> rows == [] end)
      assert {:ok, %{objects: []}} = Router.call("GET", "/tasks", %{"ids" => [gone.id], "trash" => true}, eve)
      assert {:ok, %{objects: []}} = Router.call("GET", "/subtasks", %{"ids" => [subtask.id], "trash" => true}, eve)
    end

    test "a subtask that was deleted by itself stays deleted" do
      %{ann: ann, list: list} = shared()
      task = task!(ann, list, "Pack")
      subtask = subtask!(ann, task)
      {:ok, _} = ListItems.delete(ann, :subtask, subtask.id, %{"revision" => subtask.revision})
      delete!(ann, task)
      assert children(ann, list, %{"trash" => true})["subtasks"] == []
    end

    test "put back, it's in its list again with nobody's name on it" do
      %{ann: ann, bob: bob, list: list} = shared()
      task = task!(ann, list, "Pack")
      delete!(ann, task)
      {:ok, %{value: back}} = Tasks.restore(bob, task.id)
      assert {back.deleted_at, back.deleted_by_id} == {nil, nil}
      assert children(ann, list, %{"trash" => true})["trash"] == []
    end

    test "the newest are sent when there are very many" do
      %{ann: ann, list: list} = shared()
      put_limits(trash_per_list: 2)
      [_, b, c] = for t <- ~w(a b c), do: delete!(ann, task!(ann, list, t))
      assert ids(children(ann, list, %{"trash" => true})["trash"]) == Enum.sort([b.id, c.id])
    end
  end

  describe "deleting an item for good" do
    test "takes everything in it, moves the list's revision and tells apps it's gone" do
      %{ann: ann, bob: bob, list: list} = shared()
      task = task!(ann, list, "Pack")
      subtask = subtask!(ann, task)
      delete!(bob, task)
      Phoenix.PubSub.subscribe(Wx.PubSub, Wx.Api.Broadcast.topic(bob.id))

      assert_bumped([list, Reads.user(ann), Reads.user(bob), root!(bob)], [list, Reads.user(ann), Reads.user(bob), root!(bob)], fn ->
        assert {:ok, _} = Router.call("DELETE", "/trash/tasks/#{task.id}", %{}, ann)
      end)

      id = task.id
      assert_receive {:wx_change, %{objects: [%{type: "task", id: ^id, gone: true}]}}
      refute Repo.get(Wx.Task, id)
      refute Repo.get(Wx.Subtask, subtask.id)
      # A device that was offline can't bring it back.
      assert Wx.DeletedAtSweeper.swept?(id)
      assert {:error, :not_found} = Tasks.restore(ann, id)
    end

    test "only an owner, and only from the Trash" do
      %{ann: ann, bob: bob, eve: eve, list: list} = shared()
      task = task!(bob, list, "Pack")
      assert {:error, {:invalid, _}} = Trash.delete_task(ann, task.id)
      delete!(bob, task)
      assert {:error, :forbidden} = Trash.delete_task(bob, task.id)
      assert {:error, :not_found} = Trash.delete_task(eve, task.id)
      assert {:error, :not_found} = Trash.delete_task(ann, "nonsense")
      assert Repo.get(Wx.Task, task.id)
    end
  end

  describe "a deleted list" do
    test "is one row in its owner's Trash, and comes back with its people and to-dos" do
      %{ann: ann, bob: bob, list: list} = shared()
      task = task!(ann, list, "Pack")
      delete!(ann, task!(ann, list, "Old"))
      before = Reads.personal(ann)
      delete_list!(ann, list)

      assert [%{type: "list", title: "Trip", count: 1, items: [%{title: "Pack", kind: "todo", done: false}], deleted_by_id: by}] = Trash.lists(ann)
      assert by == ann.id
      assert Trash.lists(bob) == []
      # That's how the owner's apps know to ask again.
      assert Reads.personal(ann) != before
      assert {:error, :not_found} = Trash.restore_list(bob, list.id)

      assert {:ok, %{value: %{deleted_at: nil}}} = Trash.restore_list(ann, list.id)
      assert Trash.lists(ann) == []
      assert Reads.personal(ann) == before
      for user <- [ann, bob], do: assert(ids(Reads.tasks_for_list(user, list.id)) == [task.id])
      assert membership!(bob, list).role == "editor"
      assert {:error, :not_found} = Trash.restore_list(ann, list.id)
    end

    test "someone who left before, whose account is gone, or who blocked the owner doesn't come back" do
      %{ann: ann, bob: bob, eve: eve, list: list} = shared()
      cat = user!("cat")
      for user <- [eve, cat], do: share!(ann, list, user)
      m = membership!(bob, list)
      {:ok, _} = Wx.Memberships.delete(bob, m.id, %{"revision" => m.revision})
      delete_list!(ann, list)
      :ok = Wx.Accounts.delete_account(eve)
      {:ok, _} = Wx.Blocks.create(cat, %{"id" => UUIDv7.generate(), "blocked_user_id" => ann.id})
      {:ok, _} = Trash.restore_list(ann, list.id)
      assert Enum.map(Reads.memberships_for_list(ann, list.id), & &1.user_id) == [ann.id]
    end

    test "in a shared folder, it's in the folder owner's Trash and goes back in the folder" do
      [ann, bob] = Enum.map(~w(ann bob), &user!/1)
      folder = folder!(ann)
      list = list_in!(ann, folder, "Shed")
      delete_list!(ann, list)
      assert [%{id: id}] = Trash.lists(ann)
      assert id == list.id
      assert Trash.lists(bob) == []
      {:ok, %{value: back}} = Trash.restore_list(ann, list.id)
      assert back.shared_folder_id == folder.id
      assert ids(Reads.lists_in_folder(ann, folder.id)) == [list.id]
    end

    test "comes back outside a private folder that was deleted meanwhile, and only when there's room" do
      ann = user!("ann")
      {:ok, %{value: folder}} = Folders.create_private(ann, %{"id" => UUIDv7.generate(), "title" => "Work"})
      list = list!(ann, "Plans")
      m = membership!(ann, list)
      {:ok, _} = Wx.Memberships.update(ann, m.id, %{"revision" => m.revision, "private_folder_id" => folder.id})
      delete_list!(ann, list)
      {:ok, _} = Folders.delete_private(ann, folder.id, %{"revision" => reload(folder).revision})
      put_limits(lists_per_person: 1)
      assert {:error, {:invalid, _}} = Trash.restore_list(ann, list.id)
      put_limits(lists_per_person: 10)
      {:ok, _} = Trash.restore_list(ann, list.id)
      assert membership!(ann, list).private_folder_id == nil
    end

    test "deleted for good, it's gone from every table and the owner's Trash" do
      %{ann: ann, bob: bob, list: list} = shared()
      task = task!(ann, list, "Pack")
      delete_list!(ann, list)
      before = Reads.personal(ann)
      assert {:error, :not_found} = Trash.delete_list(bob, list.id)
      assert {:ok, _} = Trash.delete_list(ann, list.id)
      refute Repo.get(Wx.List, list.id)
      refute Repo.get(Wx.Task, task.id)
      assert Trash.lists(ann) == []
      assert Reads.personal(ann) != before
    end

    test "a live list is never deleted for good, nor the Inbox" do
      ann = user!("ann")
      list = list!(ann, "Plans")
      for l <- [list, inbox!(ann)], do: assert({:error, :not_found} = Trash.delete_list(ann, l.id))
      assert Repo.get(Wx.List, list.id)
    end
  end

  describe "a deleted shared folder" do
    setup do
      ann = user!("ann")
      folder = folder!(ann)
      [shed, garden] = for t <- ~w(Shed Garden), do: list_in!(ann, folder, t)
      delete_list!(ann, shed)
      {:ok, _} = Folders.delete_shared(ann, folder.id, %{"revision" => reload(folder).revision})
      %{ann: ann, folder: folder, shed: shed, garden: garden}
    end

    test "comes back with the lists it had, not one deleted before", c do
      # (Shed was deleted before: it isn't the folder's to list.)
      assert [%{type: "shared_folder", title: "Home", count: 1, items: [%{title: "Garden", kind: "list"}]}] = Trash.lists(c.ann)
      {:ok, _} = Trash.restore_folder(c.ann, c.folder.id)
      assert ids(Reads.lists_in_folder(c.ann, c.folder.id)) == [c.garden.id]
      # That one is in the Trash by itself again.
      assert [%{type: "list", id: id}] = Trash.lists(c.ann)
      assert id == c.shed.id
    end

    test "deleted for good, takes all its lists", c do
      {:ok, _} = Trash.delete_folder(c.ann, c.folder.id)
      assert Trash.lists(c.ann) == []
      assert Repo.aggregate(from(l in Wx.List, where: l.id in ^[c.shed.id, c.garden.id]), :count) == 0
    end
  end

  test "Empty Trash takes only what's yours to delete" do
    %{ann: ann, bob: bob, list: list} = shared()
    bobs = list!(bob, "Bob's")
    share!(bob, bobs, ann)
    mine = delete!(ann, task!(ann, list, "Mine"))
    theirs = delete!(ann, task!(ann, bobs, "Theirs"))
    live = task!(ann, list, "Live")
    old = list!(ann, "Old")
    delete_list!(ann, old)

    assert {:ok, %{deleted: 2}} = Router.call("DELETE", "/trash", %{}, ann)
    refute Repo.get(Wx.Task, mine.id)
    refute Repo.get(Wx.List, old.id)
    assert Repo.get(Wx.Task, theirs.id)
    assert Repo.get(Wx.Task, live.id).deleted_at == nil
  end

  test "what the nightly job is about to take isn't shown; with the job off, nothing goes" do
    %{ann: ann, list: list} = shared()
    task = delete!(ann, task!(ann, list, "Pack"))
    Repo.update_all(from(t in Wx.Task, where: t.id == ^task.id), set: [deleted_at: DateTime.add(DateTime.utc_now(), -31, :day)])
    shown = fn -> children(ann, list, %{"trash" => true})["trash"] |> length() end
    refute Wx.DeletedAtSweeper.on?()
    assert {:ok, %{days: nil}} = Router.call("GET", "/trash", %{}, ann)
    assert shown.() == 1

    Application.put_env(:wxnderlist, :sweep_deleted_at, true)
    on_exit(fn -> Application.delete_env(:wxnderlist, :sweep_deleted_at) end)
    assert {:ok, %{days: 30}} = Router.call("GET", "/trash", %{}, ann)
    assert shown.() == 0
  end
end
