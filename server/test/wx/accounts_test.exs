defmodule Wx.AccountsTest do
  use Wx.DataCase, async: true

  import Wx.SyncHelpers
  alias Wx.Accounts

  test "renaming yourself reaches everyone you share a list or folder with" do
    ann = user!("ann")
    bob = user!("bob")
    cat = user!("cat")
    dee = user!("dee")
    list = list!(ann, "Groceries")
    share!(ann, list, bob)
    {:ok, %{value: folder}} = Wx.Folders.create_shared(ann, %{"id" => Wx.UUIDv7.generate(), "title" => "Home"})
    {:ok, %{value: invite}} = Wx.Folders.invite(ann, %{"id" => Wx.UUIDv7.generate(), "shared_folder_id" => folder.id, "email" => cat.email})
    {:ok, _} = Wx.Folders.update_membership(cat, invite.id, %{"revision" => invite.revision, "status" => "accepted"})

    ann = reload(ann)
    watched = [ann, root!(ann), root!(bob), root!(cat), root!(dee)]
    [_, ann_root, bob_root, cat_root, _dee_root] = watched

    assert_bumped(watched, [ann, ann_root, bob_root, cat_root], fn ->
      assert {:ok, %{value: %{name: "Annie"}}} = Accounts.update_profile(ann, ann.id, %{"revision" => ann.revision, "name" => "Annie"})
    end)
  end

  test "renaming yourself while you're invited reaches the people who invited you" do
    ann = user!("ann")
    bob = user!("bob")
    {:ok, %{value: folder}} = Wx.Folders.create_shared(ann, %{"id" => Wx.UUIDv7.generate(), "title" => "Home"})
    {:ok, _} = Wx.Folders.invite(ann, %{"id" => Wx.UUIDv7.generate(), "shared_folder_id" => folder.id, "email" => bob.email})
    bob = reload(bob)
    before = root!(ann).revision
    assert {:ok, _} = Accounts.update_profile(bob, bob.id, %{"revision" => bob.revision, "name" => "Bobby"})
    assert root!(ann).revision > before
  end

  test "you can only rename yourself, from the current revision" do
    ann = user!("ann")
    bob = user!("bob")
    assert {:error, :not_found} = Accounts.update_profile(ann, bob.id, %{"revision" => bob.revision, "name" => "x"})
    assert {:error, {:conflict, _}} = Accounts.update_profile(ann, ann.id, %{"revision" => 99, "name" => "x"})
  end

  test "profile pictures: upload, set, seen by co-members only" do
    ann = user!("ann")
    bob = user!("bob")
    eve = user!("eve")
    share!(ann, list!(ann, "Shared"), bob)

    assert {:error, {:invalid, _}} = Accounts.avatar_upload(ann, ann.id, "text/plain", 9)
    assert {:error, :not_found} = Accounts.avatar_upload(ann, bob.id, "image/png", 9)
    {:ok, %{key: key, upload_url: _}} = Accounts.avatar_upload(ann, ann.id, "image/png", 9)

    # Not uploaded yet, then uploaded.
    assert {:error, {:invalid, _}} = Accounts.update_profile(ann, ann.id, %{"revision" => reload(ann).revision, "avatar_key" => key})
    Wx.Storage.Memory.put(key, "png bytes")
    {:ok, %{value: updated}} = Accounts.update_profile(ann, ann.id, %{"revision" => reload(ann).revision, "avatar_key" => key})
    assert updated.avatar_key == key

    # Someone else's upload can't be claimed.
    assert {:error, {:invalid, _}} = Accounts.update_profile(bob, bob.id, %{"revision" => reload(bob).revision, "avatar_key" => key})

    assert {:ok, %{url: _}} = Accounts.avatar_url(bob, ann.id)
    assert {:error, :not_found} = Accounts.avatar_url(eve, ann.id)
  end
end
