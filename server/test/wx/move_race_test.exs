defmodule Wx.MoveRaceTest do
  @moduledoc """
  Adding to a to-do while someone moves it, on two real connections (the usual
  test sandbox shares one). It commits, so it empties the test database after.
  """
  use ExUnit.Case, async: false

  import Ecto.Query
  import Wx.SyncHelpers
  alias Ecto.Adapters.SQL.Sandbox
  alias Wx.{ListItems, Repo, Task, Tasks, UUIDv7}

  setup do
    on_exit(fn ->
      true = Repo.config()[:database] =~ "test"
      Sandbox.unboxed_run(Repo, fn -> Repo.query!("TRUNCATE users, roots, shared_folders CASCADE") end)
    end)
  end

  test "a comment added during a move ends up in the to-do's new list" do
    Sandbox.unboxed_run(Repo, fn ->
      ann = user!("ann")
      from = list!(ann, "From")
      to = list!(ann, "To")
      task = task!(ann, from, "Bike")
      test = self()

      # A move that has the to-do and hasn't committed yet.
      mover =
        Elixir.Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            Repo.transaction(fn ->
              {:ok, _} = Tasks.update(ann, task.id, %{"revision" => task.revision, "list_id" => to.id})
              send(test, :moved)
              receive do: (:commit -> :ok)
            end)
          end)
        end)

      assert_receive :moved, 5_000

      comment =
        Elixir.Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            ListItems.create(ann, :comment, %{"id" => UUIDv7.generate(), "task_id" => task.id, "text" => "hello"})
          end)
        end)

      Process.sleep(300)
      send(mover.pid, :commit)
      {:ok, _} = Elixir.Task.await(mover)
      assert {:ok, _} = Elixir.Task.await(comment)

      assert Repo.get!(Task, task.id).list_id == to.id
      assert [to.id] == Repo.all(from c in Wx.Comment, where: c.task_id == ^task.id, select: c.list_id)
    end)
  end

  test "a private folder shared twice at once becomes one shared folder" do
    Sandbox.unboxed_run(Repo, fn ->
      ann = user!("ann")
      {:ok, %{value: private}} = Wx.Folders.create_private(ann, %{"id" => UUIDv7.generate(), "title" => "Home"})
      list = list!(ann, "House")
      m = Repo.get_by!(Wx.ListMembership, list_id: list.id, user_id: ann.id)
      {:ok, _} = Wx.Memberships.update(ann, m.id, %{"revision" => m.revision, "private_folder_id" => private.id})
      test = self()

      first =
        Elixir.Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            Repo.transaction(fn ->
              {:ok, _} = Wx.Folders.share_private(ann, private.id, %{})
              send(test, :shared)
              receive do: (:commit -> :ok)
            end)
          end)
        end)

      assert_receive :shared, 5_000
      second = Elixir.Task.async(fn -> Sandbox.unboxed_run(Repo, fn -> Wx.Folders.share_private(ann, private.id, %{}) end) end)
      # It waits for the first.
      refute Elixir.Task.yield(second, 300)
      send(first.pid, :commit)
      assert {:ok, :ok} = Elixir.Task.await(first)
      assert {:error, :not_found} = Elixir.Task.await(second)
      assert Repo.aggregate(Wx.SharedFolder, :count) == 1
    end)
  end
end
