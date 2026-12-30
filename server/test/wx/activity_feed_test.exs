defmodule Wx.ActivityFeedTest do
  @moduledoc """
  The activity popover's events: the cases in fixtures/activity_feed.json
  (WxCore passes the same ones), and the assigned and joined items
  `Wx.Web.activity/2` adds for them. History drawn the same way:
  fixtures/history_feed.json, and `Wx.History` entries through it.
  """
  use WxWeb.ConnCase, async: true

  import Wx.SyncHelpers
  alias Wx.{ActivityFeed, Web}

  @fixture Path.expand("../../../fixtures/activity_feed.json", __DIR__) |> File.read!() |> Jason.decode!()
  @history_fixture Path.expand("../../../fixtures/history_feed.json", __DIR__) |> File.read!() |> Jason.decode!()
  @kinds %{"created" => :created, "completed" => :completed, "commented" => :commented, "mentioned" => :mentioned, "answered" => :answered, "assigned" => :assigned, "joined" => :joined, "invited" => :invited}

  defp utc!(s) do
    {:ok, at, 0} = DateTime.from_iso8601(s)
    at
  end

  defp item(i) do
    %{
      kind: Map.fetch!(@kinds, i["kind"]),
      actor_id: i["actor"],
      at: utc!(i["at"]),
      task_id: i["task"],
      list_id: i["list"],
      message_id: i["message"],
      text: i["text"],
      task_title: i["task_title"],
      list_title: i["list_title"],
      unread: i["unread"],
      task_done: i["task_done"] || false,
      task_comments: i["task_comments"] || 0
    }
  end

  test "the fixture's cases" do
    assert length(@fixture["cases"]) >= 7

    for c <- @fixture["cases"] do
      feed = c["items"] |> Enum.map(&item/1) |> ActivityFeed.build(utc!(c["now"]), c["time_zone"])

      invitations = Enum.map(feed.invitations, &%{"actor" => &1.actor_id, "where" => &1.list_title, "unread" => &1.unread})
      assert invitations == c["invitations"], c["name"]

      days =
        for d <- feed.days do
          events =
            for {e, n} <- Enum.with_index(d.events) do
              want = c["days"] |> Enum.find(%{}, &(&1["day"] == Date.to_iso8601(d.date))) |> Map.get("events", []) |> Enum.at(n, %{})

              %{
                "actor" => e.actor_id,
                "kind" => Atom.to_string(e.kind),
                "verb" => e.verb,
                "where" => e.place,
                "time" => e.time,
                "unread" => e.unread,
                "lines" => Enum.map(e.lines, & &1.text),
                "more" => e.more
              }
              |> then(&if(Map.has_key?(want, "done"), do: Map.put(&1, "done", Enum.map(e.lines, fn l -> l.task_done end)), else: &1))
              |> then(&if(Map.has_key?(want, "comments"), do: Map.put(&1, "comments", e.comments), else: &1))
              |> then(&if(Map.has_key?(want, "message"), do: Map.put(&1, "message", e.message_id), else: &1))
            end

          %{"day" => Date.to_iso8601(d.date), "label" => Atom.to_string(d.label), "events" => events}
        end

      assert days == c["days"], c["name"]
    end
  end

  test "being assigned a to-do and someone joining a list are activity; your own assignments aren't" do
    anna = user!("anna")
    me = user!("me")
    max = user!("max")
    kitchen = list!(anna, "Kitchen")
    share!(anna, kitchen, me)
    share!(anna, kitchen, max)

    plumber = task!(anna, kitchen, "Call the plumber")
    mine = task!(me, kitchen, "Order paint")
    theirs = task!(anna, kitchen, "Pick handles")

    assign = fn by, task, to ->
      {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{task.id}", %{"revision" => reload(task).revision, "assignee_id" => to.id}, by)
    end

    assign.(anna, plumber, me)
    assign.(me, mine, me)
    assign.(anna, theirs, max)

    items = Web.activity(me)
    assert [%{actor_id: actor, task_title: "Call the plumber", list_title: "Kitchen"}] = Enum.filter(items, &(&1.kind == :assigned))
    assert actor == anna.id
    assert [max.id] == for(i <- items, i.kind == :joined, do: i.actor_id)

    feed = Web.activity_feed(me)
    verbs = for d <- feed.days, e <- d.events, do: {e.kind, e.verb, e.place}
    assert {:assigned, "assigned you in", "Kitchen"} in verbs
    assert {:joined, "joined", "Kitchen"} in verbs
  end

  # An entry as Wx.History.for_list/2 gives it (the API sends the same as JSON).
  defp entry(e) do
    %{
      id: e["id"],
      entity: e["entity"],
      action: e["action"],
      actor_id: e["actor_id"],
      via: e["via"],
      at: utc!(e["at"]),
      task_id: e["task_id"],
      list_id: e["list_id"],
      text: e["text"],
      change: e["change"],
      title: e["title"],
      changes: Enum.map(e["changes"], &%{field: &1["field"], from: &1["from"], to: &1["to"]}),
      task_title: e["task_title"],
      list_title: e["list_title"],
      task_done: e["task_done"],
      task_comments: e["task_comments"]
    }
  end

  test "history: the fixture's cases draw as the activity does" do
    assert length(@history_fixture["cases"]) >= 5

    for c <- @history_fixture["cases"] do
      feed = c["history"] |> Enum.map(&entry/1) |> ActivityFeed.from_history() |> ActivityFeed.build(utc!(c["now"]), c["time_zone"])
      assert feed.invitations == []

      days =
        for d <- feed.days do
          events =
            for {e, n} <- Enum.with_index(d.events) do
              want = c["days"] |> Enum.find(%{}, &(&1["day"] == Date.to_iso8601(d.date))) |> Map.get("events", []) |> Enum.at(n, %{})

              %{
                "actor" => e.actor_id,
                "kind" => Atom.to_string(e.kind),
                "verb" => e.verb,
                "where" => e.place,
                "time" => e.time,
                "unread" => e.unread,
                "lines" => Enum.map(e.lines, & &1.text),
                "more" => e.more,
                "details" => Enum.map(e.lines, & &1.detail),
                "restorable" => Enum.map(e.lines, & &1.restorable)
              }
              |> then(&if(Map.has_key?(want, "via"), do: Map.put(&1, "via", e.via), else: &1))
              |> then(&if(Map.has_key?(want, "done"), do: Map.put(&1, "done", Enum.map(e.lines, fn l -> l.task_done end)), else: &1))
              |> then(&if(Map.has_key?(want, "comments"), do: Map.put(&1, "comments", e.comments), else: &1))
            end

          %{"day" => Date.to_iso8601(d.date), "label" => Atom.to_string(d.label), "events" => events}
        end

      assert days == c["days"], c["name"]
    end
  end

  test "history: a list's entries name their to-dos and list as they are now, and draw as events" do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Groceries")
    share!(ann, list, bob)
    eggs = task!(ann, list, "Egs")
    milk = task!(ann, list, "Milk")
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{eggs.id}", %{"revision" => reload(eggs).revision, "title" => "Eggs"}, bob)
    {:ok, _} = Wx.Api.Router.call("PUT", "tasks/#{milk.id}", %{"revision" => reload(milk).revision, "completed" => true}, bob)
    {:ok, _} = Wx.Api.Router.call("POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => milk.id, "text" => "Got it"}, bob)

    {:ok, entries} = Wx.History.for_list(ann, list.id)
    renamed = Enum.find(entries, &(&1.entity == "task" and &1.action == "updated" and &1.task_id == eggs.id))
    assert renamed.task_title == "Eggs" and renamed.list_title == "Groceries" and renamed.title == "Eggs"
    assert renamed.change == "renamed the to-do from “Egs” to “Eggs”"
    assert Enum.find(entries, &(&1.entity == "comment")).title == "Got it"

    feed = Web.history_feed(ann, entries)
    events = for d <- feed.days, e <- d.events, do: {e.actor_id, e.kind, e.verb, e.place, Enum.map(e.all_lines, &{&1.text, &1[:detail]})}

    assert [
             {bob.id, :commented, "commented", "Milk", [{"Got it", nil}]},
             {bob.id, :completed, "completed in", "Groceries", [{"Milk", nil}]},
             {bob.id, :changed, "made a change in", "Groceries", [{"Eggs", "renamed the to-do from “Egs” to “Eggs”"}]},
             # (The test helpers write as nobody: "Someone".)
             {nil, :created, "added 2 in", "Groceries", [{"Milk", nil}, {"Eggs", nil}]},
             {nil, :changed, "made a change in", "Groceries", [{"Groceries", "created the list"}]}
           ] == events
  end
end
