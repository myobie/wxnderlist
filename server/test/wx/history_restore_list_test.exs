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

  test "someone only invited can't put it back, and nobody can over and over", c do
    bob = user!("bob")
    params = %{"id" => Wx.UUIDv7.generate(), "list_id" => c.here.id, "email" => bob.email, "role" => "editor"}
    {:ok, _} = Router.call("POST", "list_memberships", params, c.ann)
    assert {:error, :not_found} = Wx.History.restore_list(bob, c.here.id, moment())

    restore = fn -> Router.request("POST", "lists/#{c.here.id}/restore", %{"at" => DateTime.to_iso8601(moment())}, c.ann) end
    replies = for _ <- 1..21, do: restore.()
    assert Enum.all?(Enum.take(replies, 20), &match?({:ok, _}, &1))
    assert {:error, 429, %{retry_after: _}} = List.last(replies)
  end

  test "a to-do's history has its newest entries, up to the most asked for", c do
    task = task!(c.ann, c.here, "first")
    for text <- ~w(one two), do: {:ok, _} = Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "text" => text}, c.ann)
    {:ok, all} = Wx.History.for_task(c.ann, task.id)
    assert length(all) == 3
    assert {:ok, newest} = Wx.History.for_task(c.ann, task.id, 2)
    assert Enum.map(newest, & &1.id) == all |> Enum.take(2) |> Enum.map(& &1.id)
  end
end
