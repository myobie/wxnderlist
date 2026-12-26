defmodule Wx.HistoryRestoreListTest do
  @moduledoc "Putting a list back the way it was at a moment leaves other lists alone."
  use Wx.DataCase, async: true

  import Wx.SyncHelpers
  alias Wx.Api.Router

  setup do
    ann = user!("ann")
    {:ok, ann: ann, here: list!(ann, "Here"), there: list!(ann, "There")}
  end

  defp change(user, task, params), do: {:ok, _} = Router.call("PUT", "tasks/#{task.id}", Map.put(params, "revision", reload(task).revision), user)

  # A moment after everything so far, and before everything after.
  defp moment do
    Process.sleep(5)
    at = DateTime.utc_now()
    Process.sleep(5)
    at
  end

  test "a to-do made since is deleted, unless it moved to another list", c do
    old = task!(c.ann, c.here, "old")
    at = moment()
    stayed = task!(c.ann, c.here, "stayed")
    moved = task!(c.ann, c.here, "moved")
    change(c.ann, moved, %{"list_id" => c.there.id})
    was = reload(moved)

    assert :ok = Wx.History.restore_list(c.ann, c.here.id, at)
    refute reload(old).deleted_at
    assert reload(stayed).deleted_at
    assert reload(moved) == was
  end

  test "a to-do that had moved away before then keeps what was changed in its new list", c do
    task = task!(c.ann, c.here, "first")
    change(c.ann, task, %{"list_id" => c.there.id})
    at = moment()
    change(c.ann, task, %{"title" => "changed there"})
    was = reload(task)

    assert :ok = Wx.History.restore_list(c.ann, c.here.id, at)
    assert reload(task) == was
  end

  test "a to-do that was in the list then, and has moved away since, comes back", c do
    task = task!(c.ann, c.here, "was here")
    at = moment()
    change(c.ann, task, %{"list_id" => c.there.id, "title" => "changed there"})

    assert :ok = Wx.History.restore_list(c.ann, c.here.id, at)
    assert %{title: "was here", list_id: list_id, deleted_at: nil} = reload(task)
    assert list_id == c.here.id
  end
end
