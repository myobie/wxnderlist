defmodule Wx.InvitedEmailTest do
  @moduledoc "Inviting someone by another of their emails shows only that one until they accept, everywhere a person's email is sent."
  use Wx.DataCase, async: false
  import Wx.SyncHelpers
  alias Wx.{Repo, User, UserEmails, UUIDv7}
  alias Wx.Api.Router

  @typed "ann@work.example"

  setup do
    ann = user!("ann")
    Repo.insert!(%Wx.UserEmail{id: UUIDv7.generate(), user_id: ann.id, email: @typed, inserted_at: DateTime.utc_now()})
    {:ok, ann: ann, bob: user!("bob"), eve: user!("eve")}
  end

  defp target(by, "list_memberships"), do: {"list_id", list!(by, "Trip").id}

  defp target(by, "folder_memberships") do
    {:ok, %{object: folder}} = Router.call("POST", "shared_folders", %{"id" => UUIDv7.generate(), "title" => "Family", "membership_id" => UUIDv7.generate()}, by)
    {"shared_folder_id", folder.id}
  end

  defp invite!(by, path, {key, id}, email) do
    {:ok, %{object: m}} = Router.call("POST", path, %{"id" => UUIDv7.generate(), key => id, "email" => email, "role" => "editor"}, by)
    m
  end

  defp accept!(who, path, m) do
    {:ok, %{object: m}} = Router.call("PUT", "#{path}/#{m.id}", %{"revision" => m.revision, "status" => "accepted"}, who)
    m
  end

  # What an app holds for a person after its next walk.
  defp email(viewer, person) do
    {:ok, %{objects: [user]}} = Router.call("GET", "users", %{"ids" => [person.id]}, viewer)
    user.email
  end

  for path <- ["list_memberships", "folder_memberships"] do
    describe path do
      test "the typed address until it's accepted, then the main one, for everyone who's in it", %{ann: ann, bob: bob, eve: eve} do
        target = target(bob, unquote(path))
        accept!(eve, unquote(path), invite!(bob, unquote(path), target, eve.email))

        # Typed as people type.
        m = invite!(bob, unquote(path), target, " Ann@Work.example")
        refute inspect(m) =~ ann.email
        assert email(bob, ann) == @typed
        assert email(eve, ann) == @typed
        assert email(ann, ann) == ann.email
        # Whoever asked is shown as before, and so is everyone who accepted.
        assert email(ann, bob) == bob.email
        assert email(bob, eve) == eve.email

        m = accept!(ann, unquote(path), m)
        assert email(bob, ann) == ann.email
        assert email(eve, ann) == ann.email

        # Nothing is kept once it's accepted, and a second invitation hides nothing they already see.
        schema = if unquote(path) == "list_memberships", do: Wx.ListMembership, else: Wx.FolderMembership
        assert Repo.get!(schema, m.id).invited_email == nil
        invite!(bob, "list_memberships", {"list_id", list!(bob, "Work").id}, @typed)
        assert email(bob, ann) == ann.email
      end

      test "live: a new name reaches whoever invited them with the typed address, and the main one only once it's accepted", %{ann: ann, bob: bob} do
        m = invite!(bob, unquote(path), target(bob, unquote(path)), @typed)
        Phoenix.PubSub.subscribe(Wx.PubSub, "user:#{bob.id}")
        rename = fn name -> {:ok, _} = Router.call("PUT", "users/#{ann.id}", %{"revision" => reload(ann).revision, "name" => name}, ann) end

        rename.("Ann A")
        assert_received {:wx_change, %{objects: [%{type: "user", name: "Ann A", email: @typed}]}}

        {:ok, %{objects: [m]}} = Router.call("GET", unquote(path), %{"ids" => [m.id]}, ann)
        accept!(ann, unquote(path), m)
        rename.("Ann Avery")
        assert_received {:wx_change, %{objects: [%{type: "user", name: "Ann Avery", email: email}]}}
        assert email == ann.email
      end

      test "taken back, blocked: still only the typed address", %{ann: ann, bob: bob} do
        m = invite!(bob, unquote(path), target(bob, unquote(path)), @typed)
        {:ok, _} = Router.call("DELETE", "#{unquote(path)}/#{m.id}", %{"revision" => m.revision}, bob)
        {:ok, _} = Router.call("POST", "blocks", %{"id" => UUIDv7.generate(), "blocked_user_id" => ann.id}, bob)
        {:ok, reply} = Router.call("GET", "blocks", %{}, bob)
        assert inspect(reply) =~ @typed
        refute inspect(reply) =~ ann.email
      end
    end
  end

  test "two invitations to two addresses: the newest", %{ann: ann, bob: bob} do
    invite!(bob, "list_memberships", target(bob, "list_memberships"), ann.email)
    assert email(bob, ann) == ann.email
    invite!(bob, "folder_memberships", target(bob, "folder_memberships"), @typed)
    assert email(bob, ann) == @typed
  end

  test "someone invited to a folder isn't named among who'd gain access to a list moved there", %{bob: bob} do
    {_, folder} = target = target(bob, "folder_memberships")
    invite!(bob, "folder_memberships", target, @typed)
    {:ok, reply} = Router.call("GET", "lists/#{list!(bob, "Trip").id}/access_change", %{"shared_folder_id" => folder}, bob)
    assert reply.gains == []
  end

  test "an invitation from before addresses were kept: the only email there is, else none", %{ann: ann, bob: bob, eve: eve} do
    target = target(bob, "list_memberships")
    invite!(bob, "list_memberships", target, @typed)
    invite!(bob, "list_memberships", target, eve.email)
    Repo.update_all(Wx.ListMembership, set: [invited_email: nil])
    assert email(bob, ann) == ""
    assert email(bob, eve) == eve.email
  end

  test "joining by link shows the main email, and deleting the account forgets what was typed", %{ann: ann, bob: bob, eve: eve} do
    m = invite!(bob, "list_memberships", target(bob, "list_memberships"), @typed)
    :ok = Wx.Accounts.delete_account(reload(ann))
    assert Repo.get!(Wx.ListMembership, m.id).invited_email == nil
    refute Repo.get_by(User, email: ann.email)

    {key, id} = target(bob, "list_memberships")
    {:ok, %{link: link}} = Router.call("POST", "invite_links", %{key => id, "role" => "editor"}, bob)
    {:ok, _} = Wx.InviteLinks.join(eve, link.token)
    assert email(bob, eve) == eve.email
  end

  test "people already in a list cost one query, as before", %{bob: bob, eve: eve} do
    list = list!(bob, "Trip")
    share!(bob, list, eve)
    {people, queries} = count_queries(fn -> Wx.Sync.Reads.users_by_ids(bob, [bob.id, eve.id]) end)
    assert {length(people), queries} == {2, 1}
  end

  test "only people's emails are looked at, never an agent's", %{bob: bob} do
    assert [%User{email: "x"}] = UserEmails.as_seen_by([%User{id: UUIDv7.generate(), kind: "agent", email: "x"}], bob.id)
  end
end
