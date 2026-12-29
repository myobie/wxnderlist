defmodule Wx.AccountLifecycleTest do
  use Wx.DataCase, async: true

  import Ecto.Query
  import Wx.SyncHelpers
  alias Wx.{Accounts, ListMembership, Repo, Tasks, UUIDv7}
  alias Wx.Sync.Reads

  describe "restore" do
    test "brings back a deleted to-do and bumps the list for everyone" do
      ann = user!("ann")
      bob = user!("bob")
      list = list!(ann, "Trip")
      share!(ann, list, bob)
      task = task!(ann, list, "Pack")
      {:ok, _} = Tasks.delete(ann, task.id, %{"revision" => task.revision})

      assert_bumped([reload(list), Reads.user(bob)], [list, Reads.user(bob)], fn ->
        assert {:ok, %{value: restored}} = Tasks.restore(bob, task.id)
        assert restored.deleted_at == nil
      end)

      # Again (the first answer was lost): the same to-do, and nothing moves.
      assert_bumped([list], [], fn -> assert({:ok, %{value: %{deleted_at: nil}, users: []}} = Tasks.restore(ann, task.id)) end)
      assert {:error, :not_found} = Tasks.restore(user!("eve"), task.id)
    end

    test "only people who can edit the list" do
      ann = user!("ann")
      bob = user!("bob")
      eve = user!("eve")
      list = list!(ann, "Trip")
      share!(ann, list, bob, "viewer")
      task = task!(ann, list, "Pack")
      {:ok, _} = Tasks.delete(ann, task.id, %{"revision" => task.revision})

      assert {:error, :forbidden} = Tasks.restore(bob, task.id)
      assert {:error, _} = Tasks.restore(eve, task.id)
      assert {:error, :not_found} = Tasks.restore(ann, UUIDv7.generate())
    end
  end

  describe "export" do
    test "includes what the user can see and nothing else" do
      ann = user!("ann")
      bob = user!("bob")
      shared = list!(ann, "Shared")
      share!(ann, shared, bob)
      task!(ann, shared, "Visible")
      task!(ann, list!(ann, "Private"), "Hidden")

      export = Wx.Export.for_user(bob)
      titles = Enum.map(export.tasks, & &1.title)
      assert "Visible" in titles
      refute "Hidden" in titles
      assert Enum.any?(export.lists, &(&1.title == "Shared"))
      assert export.user.id == bob.id
      Jason.encode!(export)
    end
  end

  describe "delete account" do
    test "owned lists go to the heir; lists nobody else is on are deleted; the user can't sign in" do
      ann = user!("ann")
      bob = user!("bob")
      cat = user!("cat")
      shared = list!(ann, "Shared")
      share!(ann, shared, cat, "viewer")
      share!(ann, shared, bob, "editor")
      solo = list!(ann, "Solo")
      bobs = list!(bob, "Bob's")
      share!(bob, bobs, ann)
      {:ok, token} = {:ok, Accounts.issue_token(ann)}

      assert :ok = Accounts.delete_account(ann)

      # Bob (editor) inherits over Cat (viewer), even though Cat joined first.
      owner = ListMembership |> where([m], m.list_id == ^shared.id and m.role == "owner" and is_nil(m.deleted_at)) |> Repo.one!()
      assert owner.user_id == bob.id
      assert reload(solo).deleted_at
      assert is_nil(reload(bobs).deleted_at)
      refute Reads.readable_list?(ann, bobs.id)
      refute Reads.readable_list?(ann, shared.id)
      assert Accounts.user_for_token(token_string(token)) == nil
      assert reload(ann).deleted_at

      # The email is free again.
      assert {:ok, _} = Accounts.create_user(%{"name" => "Ann 2", "email" => ann.email})
    end

    test "shared folders are handed off or deleted the same way" do
      ann = user!("ann")
      bob = user!("bob")
      {:ok, %{value: kept}} = Wx.Folders.create_shared(ann, %{"id" => UUIDv7.generate(), "title" => "Kept"})
      {:ok, %{value: gone}} = Wx.Folders.create_shared(ann, %{"id" => UUIDv7.generate(), "title" => "Gone"})

      {:ok, %{value: m}} =
        Wx.Folders.invite(ann, %{"id" => UUIDv7.generate(), "shared_folder_id" => kept.id, "email" => bob.email, "role" => "editor"})

      {:ok, _} = Wx.Folders.update_membership(bob, m.id, %{"revision" => m.revision, "status" => "accepted"})

      assert :ok = Accounts.delete_account(ann)
      assert is_nil(reload(kept).deleted_at)
      assert reload(gone).deleted_at
      assert Repo.get!(Wx.FolderMembership, m.id).role == "owner"
    end
  end

  defp token_string(%{token: t}), do: t
  defp token_string(t) when is_binary(t), do: t
  defp token_string({t, _}), do: t
end
