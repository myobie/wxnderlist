defmodule Wx.MemberCapTest do
  use Wx.DataCase, async: true

  import Wx.SyncHelpers
  alias Wx.{Memberships, UUIDv7}
  alias Wx.Api.Router

  # Every write to a list bumps each member, so a list (or shared folder) has at most 100
  # members, invitations still waiting included.
  test "a list stops at 100 members, waiting invitations included; invite links too" do
    ann = user!("ann")
    list = list!(ann, "Big")

    for i <- 1..99 do
      guest = user!("guest#{i}")
      {:ok, _} = Memberships.invite(ann, %{"id" => UUIDv7.generate(), "list_id" => list.id, "email" => guest.email})
    end

    late = user!("late")
    assert {:error, 422, %{message: "A list can have at most 100 members."}} =
             Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => list.id, "email" => late.email}, ann)

    # Joining by an invite link goes through the same invite, so it's refused the same way.
    {:ok, %{link: %{token: token}}} = Router.call("POST", "invite_links", %{"list_id" => list.id}, ann)
    assert {:error, 422, %{message: "A list can have at most 100 members."}} = Wx.InviteLinks.join(late, token)

    # Taking back one invitation makes room again.
    m = Wx.Repo.one(Ecto.Query.from(m in Wx.ListMembership, where: m.list_id == ^list.id and m.status == "pending", limit: 1))
    {:ok, _} = Router.call("DELETE", "list_memberships/#{m.id}", %{"revision" => m.revision}, ann)
    assert {:ok, _} = Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => list.id, "email" => late.email}, ann)
  end

  test "saving a to-do or a list as it was writes nothing and bumps no one" do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "House")
    share!(ann, list, bob)
    task = task!(ann, list, "Paint")
    root = fn u -> Wx.Repo.get!(Wx.Root, Wx.Repo.get!(Wx.User, u.id).root_id).revision end
    before = {reload(task).revision, reload(list).revision, root.(ann), root.(bob)}

    assert {:ok, %{object: %{title: "Paint"}}} = Router.call("PUT", "tasks/#{task.id}", %{"revision" => reload(task).revision, "title" => "Paint"}, ann)
    assert {:ok, %{object: %{title: "House"}}} = Router.call("PUT", "lists/#{list.id}", %{"revision" => reload(list).revision, "title" => "House"}, ann)
    assert {reload(task).revision, reload(list).revision, root.(ann), root.(bob)} == before

    # A real change still bumps everyone.
    {:ok, _} = Router.call("PUT", "tasks/#{task.id}", %{"revision" => reload(task).revision, "title" => "Paint the fence"}, ann)
    assert root.(bob) > elem(before, 3)
  end

  test "saving a membership as it was writes nothing and bumps no one" do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "House")
    share!(ann, list, bob)
    {:ok, %{object: folder}} = Router.call("POST", "shared_folders", %{"id" => Wx.UUIDv7.generate(), "title" => "Home"}, ann)
    root = fn u -> Wx.Repo.get!(Wx.Root, Wx.Repo.get!(Wx.User, u.id).root_id).revision end

    for {path, m, by} <- [
          {"list_memberships", Wx.Repo.get_by!(Wx.ListMembership, list_id: list.id, user_id: bob.id), ann},
          {"folder_memberships", Wx.Repo.get_by!(Wx.FolderMembership, shared_folder_id: folder.id), ann}
        ] do
      before = {reload(m).revision, root.(ann), root.(bob)}
      assert {:ok, %{object: %{id: _}}} = Router.call("PUT", "#{path}/#{m.id}", %{"revision" => reload(m).revision, "role" => m.role}, by)
      assert {reload(m).revision, root.(ann), root.(bob)} == before
    end
  end

  test "deleting an account acts as the person leaving, then puts the previous actor back" do
    ann = user!("ann")
    bob = user!("bob")
    shared = list!(bob, "Bob's")
    share!(bob, shared, ann)
    # Something else happens in this process first, as Bob.
    {:ok, _} = Router.call("POST", "lists", %{"id" => UUIDv7.generate(), "title" => "Bob's other", "membership_id" => UUIDv7.generate()}, bob)
    assert Process.get(:wx_actor).id == bob.id

    :ok = Wx.Accounts.delete_account(ann)

    assert Process.get(:wx_actor).id == bob.id
    assert Wx.Repo.get_by!(Wx.ListMembership, list_id: shared.id, user_id: ann.id).deleted_at
  end

  test "the cap counts only live members and waiting invitations" do
    member = fn status, deleted -> %{status: status, deleted_at: deleted} end
    full = for _ <- 1..100, do: member.("accepted", nil)
    assert {:error, {:invalid, _}} = Memberships.under_member_cap(full)
    gone = List.replace_at(full, 0, member.("accepted", DateTime.utc_now()))
    assert :ok = Memberships.under_member_cap(gone)
  end
end
