defmodule Wx.UserEmailsTest do
  @moduledoc "More than one email per account: add by link, sign in and get invited with any, remove all but the last."
  use Wx.DataCase, async: false
  import Swoosh.TestAssertions
  import Wx.SyncHelpers
  alias Wx.{Repo, UserEmails, Api.Router}

  setup do
    {:ok, ann: user!("ann"), bob: user!("bob")}
  end

  defp add!(user, email) do
    assert {:ok, %{sent: true, link: "/account/emails/" <> token}} = UserEmails.start(user, email)
    assert {:ok, _, ^email} = UserEmails.confirm(user, token)
  end

  test "adding: a link to the new address; it's added only once it's confirmed, signed in as that account", %{ann: ann, bob: bob} do
    assert {:ok, %{sent: true, link: "/account/emails/" <> token}} = UserEmails.start(ann, "Ann@Work.example")
    assert_email_sent(to: "ann@work.example", subject: "Add this email to your Wxnderlist account")
    assert UserEmails.list(ann) == [%{email: ann.email, main: true}]

    assert {:ok, ann.id, "ann@work.example"} == UserEmails.peek(token)
    assert {:error, {:invalid, _}} = UserEmails.confirm(bob, token)
    assert {:ok, _, "ann@work.example"} = UserEmails.confirm(ann, token)
    assert UserEmails.list(ann) == [%{email: ann.email, main: true}, %{email: "ann@work.example", main: false}]
    # Confirming again changes nothing.
    assert {:ok, _, "ann@work.example"} = UserEmails.confirm(ann, token)
    assert length(UserEmails.list(ann)) == 2

    assert {:error, {:invalid, _}} = UserEmails.confirm(ann, "forged")
  end

  test "every email signs in and finds invitations", %{ann: ann, bob: bob} do
    add!(ann, "ann@work.example")
    assert Wx.Accounts.get_user_by_email("ANN@work.example").id == ann.id

    list = list!(bob, "Trip")
    {:ok, _} = Wx.Memberships.invite(bob, %{"id" => Wx.UUIDv7.generate(), "list_id" => list.id, "email" => "ann@work.example", "role" => "editor"})
    assert Enum.any?(Wx.Sync.Reads.memberships_for_user(ann), &(&1.list_id == list.id))
  end

  test "an email on another account can't be added; ten at most", %{ann: ann, bob: bob} do
    assert {:error, {:invalid, "That email is already on another account."}} = UserEmails.start(ann, bob.email)
    add!(bob, "bob@work.example")
    assert {:error, {:invalid, "That email is already on another account."}} = UserEmails.start(ann, "bob@work.example")
    assert {:error, {:invalid, _}} = UserEmails.start(ann, "not an email")

    for i <- 1..9, do: add!(ann, "ann#{i}@x.example")
    assert {:error, {:invalid, "An account can have 10 emails at most."}} = UserEmails.start(ann, "ann10@x.example")
  end

  test "removing: never the last; the main one hands over to the next", %{ann: ann} do
    assert {:error, {:invalid, "That's your only email: add another one first."}} = UserEmails.remove(ann, ann.email)
    add!(ann, "ann@work.example")
    add!(ann, "ann@home.example")

    assert {:ok, %{removed: "ann@home.example"}} = UserEmails.remove(ann, "ann@home.example")
    assert {:ok, %Wx.Sync.Result{}} = UserEmails.remove(ann, ann.email)
    ann = Repo.get!(Wx.User, ann.id)
    assert ann.email == "ann@work.example"
    assert UserEmails.list(ann) == [%{email: "ann@work.example", main: true}]
    assert Wx.Accounts.get_user_by_email(ann.email).id == ann.id
  end

  test "the API: list, add, remove", %{ann: ann} do
    assert {:ok, %{emails: [%{main: true}], max: 10, apple: false}} = Router.call("GET", "users/#{ann.id}/emails", %{}, ann)
    assert {:ok, %{sent: true}} = Router.call("POST", "users/#{ann.id}/emails", %{"email" => "ann@work.example"}, ann)
    assert {:error, 422, _} = Router.call("POST", "users/#{ann.id}/emails", %{"email" => "nope"}, ann)
    assert {:error, 422, _} = Router.call("DELETE", "users/#{ann.id}/emails", %{"email" => ann.email}, ann)
  end

  test "deleting the account frees its emails", %{ann: ann} do
    add!(ann, "ann@work.example")
    UserEmails.delete_all(ann.id)
    assert Wx.Accounts.get_user_by_email("ann@work.example") == nil
  end

  describe "a way to sign in added or removed is logged, and emailed" do
    defp log(user), do: user |> Wx.Security.events() |> Enum.map(&Wx.Security.describe/1)

    # Who's been told since last asked, by what it says first.
    defp told(said \\ []) do
      receive do
        {:email, %{subject: "A way to sign in" <> _, to: [{_, to}], text_body: text}} -> told([{to, text |> String.split("\n") |> hd()} | said])
        {:email, _} -> told(said)
      after
        0 -> Enum.sort(said)
      end
    end

    test "an email: the main one hears; one that's removed hears too, also when it was the main one", %{ann: ann} do
      add!(ann, "ann@work.example")
      assert told() == [{ann.email, "Added the email ann@work.example."}]
      # Confirming again says nothing twice.
      {:ok, %{link: "/account/emails/" <> token}} = UserEmails.start(ann, "ann@home.example")
      for _ <- 1..2, do: {:ok, _, _} = UserEmails.confirm(ann, token)
      assert told() == [{ann.email, "Added the email ann@home.example."}]

      {:ok, _} = UserEmails.remove(ann, "ann@home.example")
      assert told() == Enum.sort([{ann.email, "Removed the email ann@home.example."}, {"ann@home.example", "Removed the email ann@home.example."}])

      {:ok, _} = UserEmails.remove(ann, ann.email)
      said = "Removed the email #{ann.email}."
      assert told() == Enum.sort([{ann.email, said}, {"ann@work.example", said}])
      assert log(ann) == [said, "Removed the email ann@home.example", "Added the email ann@home.example", "Added the email ann@work.example"] |> Enum.map(&String.trim_trailing(&1, "."))

      # Refused: nothing happened, so nothing's said.
      {:error, _} = UserEmails.remove(Repo.get!(Wx.User, ann.id), "ann@work.example")
      assert told() == []
    end

    test "unlinking an Apple ID, unless its hidden address is the main email", %{ann: ann} do
      link = &(&1 |> Ecto.Changeset.change(apple_sub: "apple-#{&1.id}") |> Repo.update!())
      ann = link.(ann)
      assert {:ok, %{apple: false}} = Router.call("DELETE", "users/#{ann.id}/apple_link", %{}, ann)
      assert Repo.get!(Wx.User, ann.id).apple_sub == nil
      assert told() == [{ann.email, "Unlinked the Apple ID."}]
      assert log(ann) == ["Unlinked the Apple ID"]

      # Not linked: nothing to do, or to say.
      assert {:ok, %{apple: false}} = UserEmails.unlink_apple(Repo.get!(Wx.User, ann.id))
      assert told() == []

      hidden = link.(user!("pat")) |> Ecto.Changeset.change(email: "x1@privaterelay.appleid.com") |> Repo.update!()
      assert {:error, {:invalid, "Your primary email is one Apple hides" <> _}} = UserEmails.unlink_apple(hidden)
      assert Repo.get!(Wx.User, hidden.id).apple_sub
    end
  end
end
