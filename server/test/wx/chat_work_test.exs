defmodule Wx.ChatWorkTest do
  @moduledoc "An agent asked in a list's chat (Wx.ChatWork): its queue, picking up, answering, over the API and MCP."
  # Not async: LIST_CHAT is the app's setting.
  use Wx.DataCase, async: false

  import Wx.SyncHelpers
  import Wx.SelfHostedHelpers, only: [setting: 2]
  alias Wx.{AgentWork, Agents, ChatWork, MCP, UUIDv7}
  alias Wx.Api.{Broadcast, Router}

  setup do
    setting(:list_chat, true)
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Weekend trip")
    share!(ann, list, bob)
    {:ok, %{agent: claude}} = Agents.create(ann, "Claude")
    add!(ann, list, claude)
    {:ok, ann: ann, bob: bob, list: list, claude: claude}
  end

  defp add!(owner, list, agent, role \\ "editor") do
    {:ok, _} = Router.call("POST", "list_memberships", %{"id" => UUIDv7.generate(), "list_id" => list.id, "agent_id" => agent.id, "role" => role}, owner)
  end

  defp say!(user, list, text, more \\ %{}) do
    {:ok, %{object: m}} = Router.call("POST", "messages", Map.merge(%{"id" => UUIDv7.generate(), "list_id" => list.id, "text" => text}, more), user)
    m
  end

  defp waiting(agent), do: agent |> reload() |> ChatWork.waiting() |> Enum.map(& &1.message.text)
  defp claim(user, agent, message), do: Router.call("POST", "agents/#{agent.id}/claims", %{"message_id" => message.id}, user)

  @fixture Path.expand("../../../fixtures/list_chat.json", __DIR__) |> File.read!() |> Jason.decode!() |> Map.fetch!("agent_state")

  test "fixtures/list_chat.json: where an agent is with a message (WxCore passes the same cases)" do
    time = fn s -> {:ok, t, 0} = DateTime.from_iso8601(s); t end
    %{"agent" => a, "message" => m, "names" => names} = @fixture

    for c <- @fixture["cases"] do
      agent = %{id: a["id"], name: a["name"], owner_id: a["owner"], pickup_from: c["pickup_from"], may_write: c["may_write"]}
      author = if c["author"] == "claude-a", do: a["id"], else: c["author"]
      message = %{id: m["id"], author_id: author, text: c["text"], created_at: time.(m["at"]), picked_up: if(c["picked_up"], do: %{a["id"] => c["picked_up"]}, else: %{})}
      said = Enum.map(c["said"], &%{answers_id: &1["answers"], created_at: time.(&1["at"])})
      assert to_string(ChatWork.state(message, agent, names, said, time.(c["now"]))) == c["state"], c["name"]
    end
  end

  @activity Path.expand("../../../fixtures/list_chat.json", __DIR__) |> File.read!() |> Jason.decode!() |> Map.fetch!("activity")

  test "fixtures/list_chat.json: which messages are in someone's activity (WxCore passes the same cases)" do
    [ann, ben] = for name <- ["Ann Avery", "Ben Okafor"], do: user!(name)
    agents = for {name, owner} <- [{"Claude", ann}, {"Garden", ben}], do: elem(Agents.create(owner, name), 1).agent
    who = Map.new(Enum.zip(~w(ann ben claude garden), [ann, ben | agents]))

    for c <- @activity do
      list = list!(ann, "Weekend trip")
      share!(ann, list, ben)
      add!(ann, list, who["claude"])
      {:ok, _} = Router.call("PUT", "list_memberships/#{Wx.Sync.Reads.membership_in_list(ben, list.id).id}", %{"revision" => Wx.Sync.Reads.membership_in_list(ben, list.id).revision, "can_invite" => true}, ann)
      add!(ben, list, who["garden"])

      ids =
        for m <- c["messages"], reduce: [] do
          ids ->
            [author, text | more] = m
            more = List.first(more) || %{}
            Process.sleep(2)
            said = say!(who[author], list, text, if(more["answers"], do: %{"answers_id" => Enum.at(ids, more["answers"])}, else: %{}))
            if by = more["picked_up"], do: {:ok, _} = claim(who[by], who[by], said)
            ids ++ [said.id]
        end

      shown = for i <- Wx.Web.activity(ann), i.list_id == list.id, i[:message_id], do: [Enum.find_index(ids, &(&1 == i.message_id)), to_string(i.kind)]
      assert Enum.reverse(shown) == c["shows"], c["name"]
    end
  end

  test "activity: a message says its to-dos by title, and reading the chat, not writing in it, marks it seen", c do
    task = task!(c.ann, c.list, "Book the hut")
    message = say!(c.bob, c.list, "@ann can you do wx://task/#{task.id}?")
    chat = fn -> for i <- Wx.Web.activity(c.ann), i[:message_id], do: {i.kind, i.text, i.list_title, i.unread} end
    assert chat.() == [{:mentioned, "@ann can you do Book the hut?", "Weekend trip", true}]

    preference = Wx.Web.list_preference(c.ann, c.list.id)
    path = if preference, do: {"PUT", "list_preferences/#{preference.id}"}, else: {"POST", "list_preferences"}
    {:ok, _} = Router.call(elem(path, 0), elem(path, 1), %{"id" => UUIDv7.generate(), "list_id" => c.list.id, "revision" => preference && preference.revision, "chat_read_through_id" => message.id}, c.ann)
    assert chat.() == [{:mentioned, "@ann can you do Book the hut?", "Weekend trip", false}]

    setting(:list_chat, false)
    assert chat.() == []
  end

  test "activity reads what I asked only in the chats where an agent answered no message by name", c do
    other = list!(c.ann, "Groceries")
    for i <- 1..5, do: say!(c.ann, other, "@nobody #{i}")
    say!(c.ann, c.list, "@claude where to?")
    say!(c.claude, c.list, "To the lake.")
    test = self()
    :telemetry.attach("messages-read", [:wx, :repo, :query], fn _, _, meta, _ -> if self() == test, do: send(test, {:read, meta.source, meta.result}) end, nil)
    on_exit(fn -> :telemetry.detach("messages-read") end)
    assert [%{kind: :answered, text: "To the lake."} | _] = Wx.Web.activity(c.ann)
    refute Enum.any?(read(), &(inspect(&1) =~ "@nobody"))
  end

  defp read do
    receive do
      {:read, "messages", {:ok, %{rows: rows}}} -> [rows | read()]
      {:read, _, _} -> read()
    after
      0 -> []
    end
  end

  test "each message that asks it waits until it's picked up; the answer to one leaves the other", c do
    snacks = say!(c.ann, c.list, "@Claude plan the snacks")
    tent = say!(c.ann, c.list, "@Claude who brings the tent?")
    say!(c.ann, c.list, "I'll drive")
    assert waiting(c.claude) == [snacks.text, tent.text]

    # The to-do part of the queue is as it was: older wx reads it and expects a to-do in every item.
    {:ok, reply} = Router.call("GET", "agents/me/inbox", %{}, c.claude)
    assert reply.waiting == []
    assert [%{message_id: id, list: "Weekend trip", author: "ann", text: "@Claude plan the snacks"}, _] = reply.chat
    assert id == snacks.id

    Phoenix.PubSub.subscribe(Wx.PubSub, Broadcast.topic(c.bob.id))
    assert {:ok, %{object: %{picked_up: picked_up}}} = claim(c.claude, c.claude, snacks)
    assert {:ok, _, 0} = DateTime.from_iso8601(picked_up[c.claude.id])
    # Everyone in the chat sees it, live.
    assert_receive {:wx_change, %{objects: [%{type: "message", picked_up: ^picked_up, revision: 2}]}}
    assert {:error, 409, %{error: "claimed"}} = claim(c.claude, c.claude, snacks)

    answer = say!(c.claude, c.list, "Bagels and fruit.", %{"answers_id" => snacks.id})
    assert answer.answers_id == snacks.id
    assert waiting(c.claude) == [tent.text]

    # A message that names none answers everything before it.
    say!(c.claude, c.list, "Bob has a tent.")
    assert waiting(c.claude) == []
    assert {:error, 422, %{error: "not_waiting"}} = claim(c.claude, c.claude, tent)
  end

  test "picking up bumps the list and everyone above it", c do
    message = say!(c.ann, c.list, "@Claude plan the snacks")
    watched = Enum.map([c.list, membership!(c.ann, c.list), membership!(c.bob, c.list), c.ann, c.bob, root!(c.ann), root!(c.bob)], &reload/1)
    assert_bumped(watched, watched, fn -> {:ok, _} = claim(c.claude, c.claude, message) end)
  end

  test "it takes work from its owner only, unless it's set to anyone; everyone on the list can tell", c do
    say!(c.bob, c.list, "@Claude plan the snacks")
    assert waiting(c.claude) == []

    seen = fn -> {:ok, %{objects: [u]}} = Router.call("GET", "users", %{"ids" => [c.claude.id]}, c.bob); u end
    assert seen.().pickup_from == "owner"
    list = reload(c.list)
    {:ok, _} = Router.call("PUT", "agents/#{c.claude.id}", %{"pickup_from" => "anyone"}, c.ann)
    assert waiting(c.claude) == ["@Claude plan the snacks"]
    assert seen.().pickup_from == "anyone"
    assert reload(c.list).revision > list.revision
    # The same again changes nothing.
    list = reload(c.list)
    {:ok, _} = Router.call("PUT", "agents/#{c.claude.id}", %{"pickup_from" => "anyone"}, c.ann)
    assert reload(c.list).revision == list.revision
    # A person has no such setting, and an agent can't change its own.
    assert {:ok, %{objects: [%{pickup_from: nil}]}} = Router.call("GET", "users", %{"ids" => [c.ann.id]}, c.bob)
    me = reload(c.claude)
    Router.call("PUT", "users/#{me.id}", %{"revision" => me.revision, "name" => "Claude", "pickup_from" => "owner"}, me)
    assert reload(c.claude).pickup_from == "anyone"
  end

  test "an agent that can only read the list isn't asked", c do
    {:ok, %{agent: robin}} = Agents.create(c.ann, "Robin")
    add!(c.ann, c.list, robin, "viewer")
    message = say!(c.ann, c.list, "@Robin plan the snacks")
    assert waiting(robin) == []
    assert {:error, 422, _} = claim(robin, robin, message)
  end

  test "two agents asked at once each pick it up", c do
    {:ok, %{agent: robin}} = Agents.create(c.ann, "Robin")
    add!(c.ann, c.list, robin)
    message = say!(c.ann, c.list, "@Claude and @Robin, any ideas?")
    {:ok, _} = claim(c.claude, c.claude, message)
    assert waiting(robin) == [message.text]
    {:ok, %{object: %{picked_up: both}}} = claim(robin, robin, message)
    assert both |> Map.keys() |> Enum.sort() == Enum.sort([c.claude.id, robin.id])
  end

  test "only the agent and its owner claim; the owner sees only lists they're in", c do
    message = say!(c.ann, c.list, "@Claude plan the snacks")
    assert {:error, _, _} = claim(c.bob, c.claude, message)
    {:ok, %{chat: [_]}} = Router.call("GET", "agents/#{c.claude.id}/work_queue", %{}, c.ann)
    assert {:ok, _} = claim(c.ann, c.claude, message)
  end

  test "a deleted message isn't waiting, and an answer names only a message in the same chat", c do
    message = say!(c.ann, c.list, "@Claude plan the snacks")
    {:ok, _} = Router.call("DELETE", "messages/#{message.id}", %{"revision" => 1}, c.ann)
    assert waiting(c.claude) == []
    other = list!(c.ann, "Garden")
    there = say!(c.ann, other, "Water the beans")
    assert say!(c.ann, c.list, "Yes", %{"answers_id" => there.id}).answers_id == nil
    assert say!(c.ann, c.list, "Yes", %{"answers_id" => "nonsense"}).answers_id == nil
  end

  test "over MCP: see it in the queue, claim it, read the chat, answer", c do
    say!(c.bob, c.list, "I'm bringing Zoe, she's allergic to nuts")
    message = say!(c.ann, c.list, "@Claude plan the snacks")
    {:ok, %{waiting: [], chat: [item]}} = MCP.call("work_queue", %{}, c.claude)
    assert item.message_id == message.id and item.at =~ ~r/Z$/

    assert {:ok, %{claimed: "@Claude plan the snacks"}} = MCP.call("claim", %{"message" => message.id}, c.claude)
    assert {:error, "Someone else" <> _} = MCP.call("claim", %{"message" => message.id}, c.claude)
    assert {:error, "Give task and trigger" <> _} = MCP.call("claim", %{}, c.claude)

    assert {:ok, %{list: "Weekend trip", more: false, messages: [%{author: "bob"}, asked]}} = MCP.call("chat", %{"list" => "Weekend trip"}, c.claude)
    assert {:ok, %{more: true, messages: [^asked]}} = MCP.call("chat", %{"list" => c.list.id, "limit" => 1}, c.claude)
    assert {:ok, %{more: false, messages: [%{author: "bob"}]}} = MCP.call("chat", %{"list" => c.list.id, "before" => asked.id}, c.claude)

    assert {:error, "No message" <> _} = MCP.call("message", %{"list" => c.list.id, "text" => "Fruit", "answers" => UUIDv7.generate()}, c.claude)
    {:ok, %{message: answer, added_message: id}} = MCP.call("message", %{"list" => c.list.id, "text" => "Fruit, no nuts.", "answers" => message.id}, c.claude)
    assert %{author: "Claude", answers: answers, text: "Fruit, no nuts."} = answer
    assert answers == message.id

    fixture = Path.expand("../../../fixtures/mcp_tools.json", __DIR__) |> File.read!() |> Jason.decode!()
    keys = fn map -> map |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort() end
    assert keys.(answer) == Enum.sort(fixture["shapes"]["message"]) and keys.(item) == Enum.sort(fixture["shapes"]["chat_item"])

    assert {:ok, _} = MCP.call("update_message", %{"message" => id, "text" => "Fruit and bagels."}, c.claude)
    assert {:error, "Choose one of your own" <> _} = MCP.call("update_message", %{"message" => message.id, "text" => "No"}, c.claude)
    assert {:ok, _} = MCP.call("delete_message", %{"message" => id}, c.claude)
    # Its answer deleted, it's picked up and not answered: not waiting again.
    assert waiting(c.claude) == []
  end

  test "without chats: no tools for them, nothing in the queue, and the instructions as they were", c do
    names = fn -> {:ok, %{tools: tools}} = tools(c.claude); Enum.map(tools, & &1.name) end
    chat = ~w(chat message update_message delete_message)
    message = say!(c.ann, c.list, "@Claude plan the snacks")
    assert chat -- names.() == []
    assert MCP.instructions() =~ "claim's message"
    assert Agents.prompts(c.claude).schedule =~ "chat message"

    setting(:list_chat, false)
    assert Enum.all?(chat, &(&1 not in names.()))
    refute MCP.instructions() =~ "chat"
    refute Agents.prompts(c.claude).schedule =~ "chat"
    assert MCP.call("work_queue", %{}, c.claude) == {:ok, %{waiting: []}}
    assert {:error, "This server has no chats" <> _} = MCP.call("chat", %{"list" => c.list.id}, c.claude)
    assert {:error, "This server has no chats" <> _} = MCP.call("message", %{"list" => c.list.id, "text" => "Hi"}, c.claude)
    assert {:error, _} = MCP.call("claim", %{"message" => message.id}, c.claude)
    {:ok, reply} = Router.call("GET", "agents/me/work_queue", %{}, c.claude)
    refute Map.has_key?(reply, :chat)
    assert AgentWork.waiting(c.claude) == []
  end

  test "the chat's instructions are wx mcp's (fixtures/mcp_instructions_chat.txt)" do
    assert MCP.chat_instructions() == File.read!(Path.expand("../../../fixtures/mcp_instructions_chat.txt", __DIR__))
  end

  defp tools(user) do
    %{result: result} = MCP.handle(%{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"}, user)
    {:ok, result}
  end
end
