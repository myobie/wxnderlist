defmodule Wx.MessagesTest do
  @moduledoc "A list's chat (Wx.Messages): who reads, writes, edits and deletes, how it syncs, and that it's off unless turned on."
  # Not async: LIST_CHAT is the app's setting.
  use Wx.DataCase, async: false

  import Swoosh.TestAssertions
  import Wx.SyncHelpers
  import Wx.SelfHostedHelpers, only: [setting: 2]
  alias Wx.{Backup, DeletedAtSweeper, Message, Repo, UUIDv7}
  alias Wx.Api.{Broadcast, Router}

  setup do
    setting(:list_chat, true)
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Weekend trip")
    share!(ann, list, bob)
    {:ok, ann: ann, bob: bob, list: list}
  end

  defp say(user, list, text, id \\ UUIDv7.generate()), do: Router.call("POST", "messages", %{"id" => id, "list_id" => list.id, "text" => text}, user)
  defp say!(user, list, text), do: elem({:ok, _} = say(user, list, text), 1).object

  defp read(user, list) do
    {:ok, %{revisions: %{"messages" => revisions}}} = Router.call("GET", "lists/#{list.id}/children", %{}, user)
    {:ok, %{revisions: alone}} = Router.call("GET", "messages/revisions", %{"list_id" => list.id}, user)
    assert Enum.sort_by(revisions, & &1.id) == alone
    {:ok, %{objects: messages}} = Router.call("GET", "messages", %{"ids" => Enum.map(revisions, & &1.id)}, user)
    Enum.map(messages, &{&1.author_id, &1.text})
  end

  defp become!(owner, user, list, role) do
    m = membership!(user, list)
    {:ok, _} = Router.call("PUT", "list_memberships/#{m.id}", %{"revision" => m.revision, "role" => role}, owner)
  end

  defp listen(user), do: Phoenix.PubSub.subscribe(Wx.PubSub, Broadcast.topic(user.id))

  test "two people write to each other, in order", c do
    say!(c.ann, c.list, "Who brings the tent?")
    message = say!(c.bob, c.list, "I do")

    assert %{type: "message", revision: 1, edited_at: nil, deleted_at: nil, list_id: list_id} = message
    assert list_id == c.list.id
    for who <- [c.ann, c.bob], do: assert(read(who, c.list) == [{c.ann.id, "Who brings the tent?"}, {c.bob.id, "I do"}])
  end

  test "a message bumps the list and everyone above it, and arrives live with its text", c do
    watched = Enum.map([c.list, membership!(c.ann, c.list), membership!(c.bob, c.list), c.ann, c.bob, root!(c.ann), root!(c.bob)], &reload/1)
    listen(c.bob)
    message = assert_bumped(watched, watched, fn -> say!(c.ann, c.list, "Hi") end)

    assert_receive {:wx_change, %{objects: objects, revisions: revisions}}
    assert [%{type: "message", text: "Hi", revision: 1}] = objects
    assert Enum.any?(revisions, &(&1.type == "list" and &1.id == c.list.id and &1.revision == reload(c.list).revision))

    # An edit carries the message's new revision too.
    {:ok, _} = Router.call("PUT", "messages/#{message.id}", %{"revision" => 1, "text" => "Hello"}, c.ann)
    assert_receive {:wx_change, %{objects: [%{text: "Hello", revision: 2}], revisions: revisions}}
    assert Enum.any?(revisions, &(&1 == %{type: "message", id: message.id, revision: 2}))
  end

  test "someone removed stops getting them; someone who never was in the list never does", c do
    first = say!(c.ann, c.list, "Hi")
    m = membership!(c.bob, c.list)
    {:ok, _} = Router.call("DELETE", "list_memberships/#{m.id}", %{"revision" => m.revision}, c.ann)
    listen(c.bob)
    second = say!(c.ann, c.list, "Only me now")

    for who <- [c.bob, user!("cat")] do
      assert read(who, c.list) == []
      assert {:ok, %{objects: []}} = Router.call("GET", "messages", %{"ids" => [first.id, second.id]}, who)
      assert {:error, 404, _} = say(who, c.list, "Hello?")
    end

    refute_receive {:wx_change, _}, 50
  end

  test "someone who can comment writes; someone who can only view reads", c do
    become!(c.ann, c.bob, c.list, "commenter")
    mine = say!(c.bob, c.list, "I can write")
    become!(c.ann, c.bob, c.list, "viewer")

    assert {:error, 403, _} = say(c.bob, c.list, "Not any more")
    assert {:error, 403, _} = Router.call("PUT", "messages/#{mine.id}", %{"revision" => 1, "text" => "x"}, c.bob)
    assert {:error, 403, _} = Router.call("DELETE", "messages/#{mine.id}", %{"revision" => 1}, c.bob)
    assert read(c.bob, c.list) == [{c.bob.id, "I can write"}]
  end

  test "an invitation shows the chat, and can't write in it until it's accepted", c do
    cat = user!("cat")
    say!(c.ann, c.list, "Hi")
    {:ok, _} = Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => c.list.id, "email" => cat.email, "role" => "editor"}, c.ann)
    assert read(cat, c.list) == [{c.ann.id, "Hi"}]
    assert {:error, _, _} = say(cat, c.list, "Hello")
  end

  test "only its author edits a message; its author or an owner deletes it", c do
    anns = say!(c.ann, c.list, "Ann's")
    bobs = say!(c.bob, c.list, "Bob's")
    edit = fn who, m, text -> Router.call("PUT", "messages/#{m.id}", %{"revision" => reload(struct(Message, id: m.id)).revision, "text" => text}, who) end
    delete = fn who, m -> Router.call("DELETE", "messages/#{m.id}", %{"revision" => reload(struct(Message, id: m.id)).revision}, who) end

    assert {:error, 403, _} = edit.(c.ann, bobs, "Changed")
    assert {:ok, %{object: %{text: "Better", edited_at: at}}} = edit.(c.bob, bobs, "Better")
    assert is_binary(at)

    assert {:error, 403, _} = delete.(c.bob, anns)
    assert {:ok, _} = delete.(c.ann, bobs)
    assert {:ok, _} = delete.(c.ann, anns)
    assert read(c.bob, c.list) == []
    # Gone is gone.
    assert {:error, 404, _} = edit.(c.bob, bobs, "Back")
  end

  test "a write from an old revision gets the message as it is now", c do
    m = say!(c.ann, c.list, "One")
    {:ok, _} = Router.call("PUT", "messages/#{m.id}", %{"revision" => 1, "text" => "Two"}, c.ann)
    assert {:error, 409, %{current: %{text: "Two", revision: 2}}} = Router.call("PUT", "messages/#{m.id}", %{"revision" => 1, "text" => "Three"}, c.ann)
  end

  test "sending one again makes no second one, and nobody else can use its id", c do
    id = UUIDv7.generate()
    assert {:ok, %{object: %{id: ^id}}} = say(c.ann, c.list, "Hi", id)
    assert {:ok, %{object: %{id: ^id, revision: 1}}} = say(c.ann, c.list, "Hi", id)
    assert {:error, 422, %{error: "id_taken"}} = say(c.bob, c.list, "Hi", id)
    assert length(read(c.ann, c.list)) == 1
  end

  test "it needs text, not too much, and a chat can be full", c do
    on_exit(fn -> Application.delete_env(:wxnderlist, :limits) end)
    Application.put_env(:wxnderlist, :limits, %{message_length: 5, messages_per_list: 1})
    assert {:error, 422, _} = say(c.ann, c.list, "  ")
    assert {:error, 422, _} = say(c.ann, c.list, "too long")
    m = say!(c.ann, c.list, "ok")
    assert {:error, 422, %{message: "This chat is full (at most 1)."}} = say(c.bob, c.list, "more")
    # Deleting one makes room.
    {:ok, _} = Router.call("DELETE", "messages/#{m.id}", %{"revision" => 1}, c.ann)
    assert {:ok, _} = say(c.bob, c.list, "more")
  end

  test "how far I've read is mine, and kept when a write leaves it out", c do
    m = say!(c.ann, c.list, "Hi")
    ann_before = root!(c.ann).revision
    {:ok, %{object: pref}} = Router.call("POST", "list_preferences", %{"id" => UUIDv7.generate(), "list_id" => c.list.id, "chat_read_through_id" => m.id}, c.bob)
    assert %{chat_read_through_id: id, sort: "shared"} = pref
    assert id == m.id

    # An app from before the chat changes the sort.
    {:ok, %{object: pref}} = Router.call("PUT", "list_preferences/#{pref.id}", %{"revision" => pref.revision, "sort" => "alpha"}, c.bob)
    assert {pref.sort, pref.chat_read_through_id} == {"alpha", m.id}

    later = say!(c.bob, c.list, "Hello")
    {:ok, %{object: pref}} = Router.call("PUT", "list_preferences/#{pref.id}", %{"revision" => pref.revision, "chat_read_through_id" => later.id}, c.bob)
    assert {pref.sort, pref.chat_read_through_id} == {"alpha", later.id}

    # Reading bumped nothing of Ann's (Bob's message did, once).
    assert root!(c.ann).revision == ann_before + 1
    assert {:ok, %{objects: []}} = Router.call("GET", "list_preferences", %{}, c.ann)
  end

  test "a deleted list's chat can't be read or written", c do
    m = say!(c.ann, c.list, "Hi")
    {:ok, _} = Router.call("DELETE", "lists/#{c.list.id}", %{"revision" => reload(c.list).revision}, c.ann)
    assert read(c.ann, c.list) == []
    assert {:error, 404, _} = say(c.ann, c.list, "Anyone?")
    assert {:error, 404, _} = Router.call("PUT", "messages/#{m.id}", %{"revision" => 1, "text" => "x"}, c.ann)
  end

  test "sweeping: a message deleted 30 days ago, and a list's whole chat with the list", c do
    ago = fn days -> DateTime.add(DateTime.utc_now(), -days * 86_400) end
    [old, recent, live] = for t <- ["old", "recent", "live"], do: say!(c.ann, c.list, t)
    there = fn -> Repo.all(from m in Message, where: m.list_id == ^c.list.id, order_by: m.id, select: m.text) end

    for {m, days} <- [{old, 31}, {recent, 29}], do: Repo.update_all(where(Message, id: ^m.id), set: [deleted_at: ago.(days)])
    assert %{items: 1} = DeletedAtSweeper.counts()
    assert %{items: 1, lists: 0} = DeletedAtSweeper.run()
    assert there.() == ["recent", "live"]
    # A device that was offline can't bring it back.
    assert {:error, 404, _} = say(c.ann, c.list, "old", old.id)

    Repo.update_all(where(Wx.List, id: ^c.list.id), set: [deleted_at: ago.(31)])
    assert %{lists: 1} = DeletedAtSweeper.run()
    assert there.() == []
    assert DeletedAtSweeper.swept?(live.id)
  end

  test "an export has the chat; a restored backup too, with others' messages named, read as far as before", c do
    say!(c.ann, c.list, "Who brings the tent?")
    read = say!(c.bob, c.list, "I do")
    say!(c.bob, c.list, "And the stove")
    {:ok, _} = Router.call("POST", "list_preferences", %{"id" => UUIDv7.generate(), "list_id" => c.list.id, "chat_read_through_id" => read.id}, c.ann)

    assert Enum.map(Wx.Export.for_user(c.ann).messages, & &1.text) == ["Who brings the tent?", "I do", "And the stove"]

    {:ok, zip, []} = Backup.export(c.ann)
    on_exit(fn -> File.rm(zip) end)
    cat = user!("cat")
    {:ok, counts} = Backup.restore(cat, zip)
    assert counts.messages == 3
    restored = Backup.account(cat)
    assert Enum.map(restored.messages, &{&1.author_id, &1.text}) == [{cat.id, "Who brings the tent?"}, {cat.id, "bob: I do"}, {cat.id, "bob: And the stove"}]
    assert [%{chat_read_through_id: id}] = restored.list_preferences
    assert id == Enum.at(restored.messages, 1).id

    # A server without chats says what it left out.
    setting(:list_chat, false)
    assert {:ok, %{note: "Left out: 3 messages. This server doesn't have list chats."}} = Backup.restore(user!("dan"), zip)
  end

  test "too many at once: 429", c do
    :ok = Wx.Rates.check(:message, [person: c.ann.id], amount: Wx.Rates.all().message.person.max)
    assert {:error, 429, %{message: "Too many messages" <> _}} =
             Router.request("POST", "messages", %{"id" => UUIDv7.generate(), "list_id" => c.list.id, "text" => "hi"}, c.ann)
  end

  describe "turned off" do
    test "there are no such routes, and a list's children don't mention it", c do
      m = say!(c.ann, c.list, "Hi")
      setting(:list_chat, false)
      assert {:error, 404, %{error: "no_route"}} = say(c.ann, c.list, "Hello")

      for {method, path} <- [{"GET", "messages"}, {"GET", "messages/revisions"}, {"PUT", "messages/#{m.id}"}, {"DELETE", "messages/#{m.id}"}],
          do: assert({:error, 404, %{error: "no_route"}} = Router.call(method, path, %{"list_id" => c.list.id, "revision" => 1}, c.ann))

      {:ok, %{revisions: revisions}} = Router.call("GET", "lists/#{c.list.id}/children", %{}, c.ann)
      refute Map.has_key?(revisions, "messages")
    end

    test "the apps are told when they connect only when it's on" do
      assert Wx.Messages.joined() == %{list_chat: true}
      setting(:list_chat, false)
      assert Wx.Messages.joined() == %{}
    end
  end

  test "someone else's message can be reported, with its text; never one you can't read", c do
    m = say!(c.ann, c.list, "something nasty")
    assert {:ok, %{sent: true}} = Router.request("POST", "reports", %{"kind" => "message", "message_id" => m.id, "note" => "Rude"}, c.bob)

    assert_email_sent(fn email ->
      assert email.subject == "Report: a message by ann"
      assert email.text_body =~ "A message in the chat of the list “Weekend trip” was reported."
      assert email.text_body =~ "The message:\nsomething nasty"
    end)

    assert {:error, 404, _} = Router.request("POST", "reports", %{"kind" => "message", "message_id" => m.id}, user!("cat"))
    assert {:error, 422, _} = Router.request("POST", "reports", %{"kind" => "message", "message_id" => m.id}, c.ann)
    refute_email_sent()
  end
end
