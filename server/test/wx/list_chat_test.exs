defmodule Wx.ListChatTest do
  @moduledoc "The rules of a list's chat, on the cases WxCore passes too: fixtures/list_chat.json and linked_text.json."
  use ExUnit.Case, async: true
  alias Wx.{LinkedText, ListChat, Mention}

  @fixture Path.expand("../../../fixtures/list_chat.json", __DIR__) |> File.read!() |> Jason.decode!()
  @linked Path.expand("../../../fixtures/linked_text.json", __DIR__) |> File.read!() |> Jason.decode!()

  test "what's unread" do
    for c <- @fixture["unread"] do
      messages = for [id, author] <- c["messages"], do: %{id: id, author_id: author}
      assert messages |> ListChat.unread("me", c["read_through"], c["joined"]) |> Enum.map(& &1.id) == c["unread"], c["name"]
    end
  end

  test "whether the add field's text is a message" do
    %{"names" => names, "cases" => cases} = @fixture["is_message"]
    for [typed, message] <- cases, do: assert(ListChat.message?(typed, names) == message, typed)
    for [typed, mode, message] <- @fixture["add_mode"], do: assert(ListChat.message?(typed, String.to_existing_atom(mode), names) == message, "#{mode}: #{typed}")

    # Turned back into a to-do, for this text only.
    assert ListChat.mode(:to_do, "@Claude hi") == :to_do
    assert ListChat.mode(:to_do, "") == :auto
    assert ListChat.mode(:message, "") == :message
  end

  test "what the agents asked in it are doing" do
    for c <- @fixture["status"] do
      messages = for [id, at] <- c["messages"], do: {id, at * 1000}
      work = Map.new(c["work"], fn {id, states} -> {id, Enum.map(states, &doing/1)} end)
      assert ListChat.statuses(messages, work, c["now"] * 1000) == Enum.map(c["status"], &doing/1), c["name"]
    end
  end

  defp doing([agent, "working", until]), do: {agent, {:working, until * 1000}}
  defp doing([agent, state]), do: {agent, Map.fetch!(%{"waiting" => :waiting, "not_picked_up" => :not_picked_up, "not_taken" => :not_taken, "answered" => :answered}, state)}

  test "what an empty chat offers to ask" do
    for c <- @fixture["questions"] do
      assert ListChat.questions(c["due"] && Date.from_iso8601!(c["due"]), Date.from_iso8601!(c["today"]), c["others"]) == c["questions"]
    end
  end

  test "who a message names" do
    %{"names" => names, "cases" => cases} = @fixture["mentions"]

    for [text, named] <- cases do
      assert(for({at, size} <- Mention.ranges(text, names), do: binary_part(text, at, size)) == named, text)
      spans = Wx.ChatPane.named(Wx.CommentText.spans(text), names)
      assert Enum.map_join(spans, & &1.text) == text
      assert for(%{mention: true} = s <- spans, do: s.text) == named
    end

    # One that's partly bold is drawn in its two parts.
    assert [%{text: "@Ben ", mention: true}, %{text: "Okafor", bold: true, mention: true}, %{text: " hi"}] = Wx.ChatPane.named(Wx.CommentText.spans("@Ben **Okafor** hi"), names)
  end

  test "what shows while it's closed" do
    now = 100_000

    for c <- @fixture["glance"] do
      has = c["has"]
      ms = &(has[&1] && has[&1] * 1000)
      latest = has["unread"] && %{user_id: "ben", words: "hi", at: 0}

      asked =
        with [state, since] <- has["asked"] do
          doing = if state == "working", do: {:working, (since + 600) * 1000}, else: elem(doing(["claude", state]), 1)
          %{agent_id: "claude", doing: doing, words: "Waiting", since: since * 1000}
        end

      sent = ms.("sent") && %{user_id: "me", words: "mine", at: ms.("sent")}
      got = ListChat.glance(latest, has["unread"] || 0, ms.("arrived"), asked, sent, now)

      shown =
        got &&
          %{"user" => got.user_id, "words" => if(got.open or has["pointing"], do: got.words), "unread" => got.unread, "status" => got.status, "live" => got.live_until && div(got.live_until, 1000), "changes" => got.changes_at && div(got.changes_at, 1000)}

      wanted = c["shows"] && Map.merge(%{"words" => nil, "unread" => 0, "status" => false, "live" => nil, "changes" => nil}, c["shows"])
      assert shown == wanted, c["name"]
    end
  end

  test "a message came in when it wasn't there at the first look" do
    known = ListChat.look(nil, "02", 1)
    assert ListChat.arrived(known, "02") == nil
    known = known |> ListChat.look("02", 2) |> ListChat.look("04", 3) |> ListChat.look("04", 4)
    assert ListChat.arrived(known, "04") == 3
    # Read, then the next one.
    known = known |> ListChat.look(nil, 5) |> ListChat.look("05", 6)
    assert ListChat.arrived(known, "05") == 6
    # Nothing was unread at the first look.
    assert nil |> ListChat.look(nil, 1) |> ListChat.look("02", 2) |> ListChat.arrived("02") == 2
  end

  test "bubbles in runs" do
    for c <- @fixture["bubbles"]["runs"] do
      runs = c["authors"] |> Enum.with_index() |> ListChat.runs(&elem(&1, 0))
      assert Enum.map(runs, &elem(hd(&1), 1)) == c["first"], c["name"]
      assert Enum.map(runs, &elem(List.last(&1), 1)) == c["last"], c["name"]
    end
  end

  test "a to-do's address is drawn as its title" do
    titles = @linked["titles"]

    for c <- @linked["pasted"] do
      # As it would be sent once the box had turned them into links.
      sent = LinkedText.spans(c["after"], %{})
      assert LinkedText.spans(c["text"], titles) |> Enum.map_join(& &1.text) == c["shown"] |> Wx.CommentText.plain(), c["text"]
      assert for(%{link: l} <- LinkedText.spans(c["text"], titles), do: l) == for(%{link: l} <- sent, do: l), c["text"]
    end

    assert LinkedText.ids(["wx://task/0193F2A0-0000-7000-8000-000000000001 and [x](wx://task/0193f2a0-0000-7000-8000-000000000001)", nil]) == ["0193f2a0-0000-7000-8000-000000000001"]
    assert LinkedText.line("**Bring**\nwx://task/0193f2a0-0000-7000-8000-000000000001", titles) == "Bring Buy firewood"
  end

  test "the to-dos \"@\" offers" do
    %{"titles" => titles, "names" => names, "cases" => cases} = @linked["offers"]
    for c <- cases, do: assert(c["typed"] |> LinkedText.offers(titles, names) |> Enum.map(&Enum.at(titles, &1)) == c["titles"], c["typed"])
  end
end
