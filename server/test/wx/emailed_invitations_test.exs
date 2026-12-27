defmodule Wx.EmailedInvitationsTest do
  @moduledoc """
  Inviting an address with no account (Wx.InviteLinks.or_email/4): it's emailed a link of its own,
  used once, for 30 days, with the role asked for; at most so many a day from one person and to one address.
  """
  use Wx.DataCase, async: false
  use Oban.Testing, repo: Wx.Repo

  import Wx.SyncHelpers
  alias Wx.{InviteLink, InviteLinks, Repo, UUIDv7}
  alias Wx.Api.Router

  defp invite(by, list, email, role \\ "editor"),
    do: Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => list.id, "email" => email, "role" => role}, by)

  # The emailed invitation's email, as the job sends it, and the token in its link.
  defp sent do
    [job] = all_enqueued(worker: Wx.Notify.EmailJob)
    email = Wx.Notify.build(job.args)
    [_, token] = Regex.run(~r{/join/([A-Za-z0-9_-]+)}, email.text_body)
    {email, token}
  end

  defp member(user, list), do: Repo.one(from m in Wx.ListMembership, where: m.list_id == ^list.id and m.user_id == ^user.id and is_nil(m.deleted_at))

  test "the address is emailed its own link; whoever opens it joins with the role asked for, once" do
    ann = user!("ann")
    list = list!(ann, "Groceries")
    assert {:ok, %{emailed: "new.person@example.com"}} = invite(ann, list, " New.Person@Example.com ", "viewer")

    {email, token} = sent()
    assert email.to == [{"", "new.person@example.com"}]
    assert email.subject == "#{ann.name} invited you to “Groceries” on Wxnderlist"
    assert email.text_body =~ "It works once, for 30 days."
    assert {:ok, %{kind: "list", title: "Groceries"}} = InviteLinks.peek(token)

    # They sign up (with another address, even) and join.
    bob = user!("bob")
    assert {:ok, %{list_id: id}} = InviteLinks.join(bob, token)
    assert id == list.id
    assert %{status: "accepted", role: "viewer"} = member(bob, list)
    assert Repo.one!(from l in InviteLink, where: l.email == "new.person@example.com").used_at

    # Once: it doesn't work again, for anyone.
    assert {:error, :not_found} = InviteLinks.peek(token)
    assert {:error, :not_found} = InviteLinks.join(user!("cy"), token)
  end

  test "it stops working after 30 days, and when the inviter may no longer invite there" do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Trip")
    share!(ann, list, bob, "admin")
    {:ok, _} = invite(bob, list, "old@example.com")
    {:ok, _} = invite(bob, list, "later@example.com")
    [old, later] = for e <- ~w(old@example.com later@example.com), do: Repo.one!(from l in InviteLink, where: l.email == ^e)
    [old_token, later_token] = for l <- [old, later], do: InviteLinks.emailed_url(l) |> String.split("/join/") |> List.last()

    Repo.update_all(from(l in InviteLink, where: l.id == ^old.id), set: [created_at: DateTime.add(DateTime.utc_now(), -31 * 24 * 60 * 60)])
    assert {:error, :not_found} = InviteLinks.peek(old_token)
    assert {:ok, _} = InviteLinks.peek(later_token)
    # Swept with what's past use (it held an address).
    Wx.DeletedAtSweeper.run()
    refute Repo.get(InviteLink, old.id)
    assert Repo.get(InviteLink, later.id)

    # Bob leaves: his invitation goes with him.
    m = member(bob, list)
    {:ok, _} = Router.call("DELETE", "list_memberships/#{m.id}", %{"revision" => m.revision}, bob)
    assert {:error, :not_found} = InviteLinks.peek(later_token)
  end

  test "the list's own invite link is apart: making or turning it off leaves emailed ones, and they never show as it" do
    ann = user!("ann")
    list = list!(ann, "Trip")
    {:ok, _} = invite(ann, list, "friend@example.com")
    {_email, token} = sent()
    assert {:ok, nil} = InviteLinks.get(ann, %{"list_id" => list.id})

    {:ok, %{link: link}} = Router.call("POST", "invite_links", %{"list_id" => list.id}, ann)
    {:ok, _} = Router.call("DELETE", "invite_links/#{link.id}", %{}, ann)
    assert {:ok, _} = InviteLinks.peek(token)
  end

  test "nobody but the person emailed gets its link: not the one who sent it, by changing its role or any other way" do
    ann = user!("ann")
    list = list!(ann, "Trip")
    {:ok, _} = invite(ann, list, "friend@example.com")
    {_email, token} = sent()
    {:ok, %{emailed: [%{id: id}]}} = Router.call("GET", "invite_links/emailed", %{"list_id" => list.id}, ann)

    assert {:error, 404, _} = Router.call("PUT", "invite_links/#{id}", %{"role" => "viewer"}, ann)
    assert Repo.get!(InviteLink, id).role == "editor"
    assert %{token: nil, url: nil} = InviteLinks.json(Repo.get!(InviteLink, id))
    assert {:ok, _} = InviteLinks.peek(token)

    # The list's shared link still changes its role, and shows itself.
    {:ok, %{link: link}} = Router.call("POST", "invite_links", %{"list_id" => list.id}, ann)
    assert {:ok, %{link: %{role: "viewer", token: shared}}} = Router.call("PUT", "invite_links/#{link.id}", %{"role" => "viewer"}, ann)
    assert is_binary(shared)
  end

  test "at most so many a day from one person, and to one address; not an address, not sent" do
    Application.put_env(:wxnderlist, :limits, %{emailed_invitations_per_day: 2, emailed_invitations_per_address_per_day: 1})
    on_exit(fn -> Application.delete_env(:wxnderlist, :limits) end)
    ann = user!("ann")
    cy = user!("cy")
    list = list!(ann, "Trip")
    cys = list!(cy, "Cy's")

    assert {:ok, _} = invite(ann, list, "a@example.com")
    assert {:error, 422, %{message: "a@example.com was invited several times today" <> _}} = invite(cy, cys, "a@example.com")
    assert {:ok, _} = invite(ann, list, "b@example.com")
    assert {:error, 422, %{message: "You've emailed many invitations today" <> _}} = invite(ann, list, "c@example.com")
    # Another person has their own count.
    assert {:ok, _} = invite(cy, cys, "c@example.com")

    assert {:error, 422, %{message: "That isn't an email address."}} = invite(cy, cys, "not an address")
    assert length(all_enqueued(worker: Wx.Notify.EmailJob)) == 3
  end

  test "only someone who may invite there can: a viewer can't, and a guest can't" do
    ann = user!("ann")
    vic = user!("vic")
    list = list!(ann, "Trip")
    share!(ann, list, vic, "viewer")
    assert {:error, 403, _} = invite(vic, list, "x@example.com")
    assert all_enqueued(worker: Wx.Notify.EmailJob) == []
  end
end
