defmodule Wx.TrashContentTest do
  @moduledoc "What the web's Trash says (fixtures/trash.json, the apps' words) and who may do what in it."
  use Wx.DataCase, async: false

  import Wx.SyncHelpers
  alias Wx.Api.Router
  alias Wx.{TrashContent, TrashWords}

  @fixture "../fixtures/trash.json" |> File.read!() |> Jason.decode!()

  defp put_limits(limits) do
    Application.put_env(:wxnderlist, :limits, Map.new(limits))
    on_exit(fn -> Application.delete_env(:wxnderlist, :limits) end)
  end

  defp api!(user, method, path, params) do
    {:ok, reply} = Router.call(method, path, params, user)
    reply
  end

  test "the words are the apps'" do
    for c <- @fixture["about"], do: assert(TrashWords.about(c["kind"], %{list: c["list"], count: c["count"], by: c["by"], days_left: c["days"]}) == c["text"])
    for c <- @fixture["delete"], do: assert(%{ask: c["ask"], message: c["message"], button: "Delete Now"} == TrashWords.deleting(c["kind"], c["title"], c["count"]))
    for c <- @fixture["empty_trash"], do: assert(%{ask: c["ask"], message: c["message"], button: "Empty Trash"} == TrashWords.emptying(c["mine"], c["others"]))
    for c <- @fixture["more"], do: assert(TrashWords.more(c["count"], c["listed"]) == c["text"])
    for c <- @fixture["nothing"], do: assert(TrashWords.nothing(c["days"]) == c["text"])
  end

  test "an open item's page reads as its blocks say" do
    lines = TrashContent.lines(@fixture["reading"]["blocks"], %{subtasks: [], files: [], links: []})
    assert Enum.map(lines, &Map.new(&1, fn {k, v} -> {to_string(k), v} end)) == @fixture["reading"]["lines"]
  end

  test "days left count down to the last day" do
    now = ~U[2026-12-20 12:00:00Z]
    assert TrashContent.days_left(~U[2026-12-10 12:00:00Z], 30, now) == 20
    assert TrashContent.days_left(~U[2026-12-20 11:59:59Z], 30, now) == 30
    assert TrashContent.days_left(~U[2026-11-20 12:00:01Z], 30, now) == 1
    assert TrashContent.days_left(~U[2026-12-10 12:00:00Z], nil, now) == nil
  end

  test "everyone in the list sees an item; editors put it back; only the owner deletes it for good" do
    [ann, ben, cat, dan] = Enum.map(~w(ann ben cat dan), &user!/1)
    list = list!(ann, "Trip")
    share!(ann, list, ben, "editor")
    share!(ann, list, cat, "viewer")
    milk = task!(ann, list, "Milk")
    api!(ann, "POST", "subtasks", %{"id" => Wx.UUIDv7.generate(), "task_id" => milk.id, "title" => "Oat", "position" => "a0"})
    api!(ben, "POST", "comments", %{"id" => Wx.UUIDv7.generate(), "task_id" => milk.id, "text" => "Two litres"})
    for u <- [ann, ben, cat, dan], do: refute(TrashContent.shown?(u, "auto"))
    api!(ben, "DELETE", "tasks/#{milk.id}", %{"revision" => Repo.reload!(milk).revision})

    for {user, by, put_back, delete} <- [{ann, ben.name, true, true}, {ben, "you", true, false}, {cat, ben.name, false, false}] do
      assert %{rows: [row], emptying: emptying} = TrashContent.make(user)
      assert row.about =~ "Trip · Deleted by #{by}"
      assert {row.title, row.put_back, row.delete, emptying != nil} == {"Milk", put_back, delete, delete}
      assert [%{kind: "subtask", text: "Oat", done: false}, %{kind: "comment", text: "Two litres"}] = TrashContent.reading(user, milk.id)
      assert TrashContent.shown?(user, "auto") and TrashContent.shown?(user, "show") and not TrashContent.shown?(user, "hide")
    end

    assert TrashContent.make(dan).rows == []
    assert TrashContent.reading(dan, milk.id) == []
    refute TrashContent.shown?(dan, "auto")
  end

  test "a deleted list or folder unfolds to the titles in it, and reads as them" do
    ann = user!("ann")
    list = list!(ann, "Trip")
    put_limits(trash_inside: 2)
    done = task!(ann, list, "Book", %{"position" => "a0"})
    task!(ann, list, "Socks", %{"position" => "a2"})
    task!(ann, list, "Pack", %{"position" => "a1"})
    api!(ann, "PUT", "tasks/#{done.id}", %{"revision" => Repo.reload!(done).revision, "completed" => true})
    api!(ann, "DELETE", "lists/#{list.id}", %{"revision" => Repo.reload!(list).revision})

    assert %{rows: [row]} = TrashContent.make(ann)
    assert Enum.map(row.inside, &{&1.title, &1.done}) == [{"Pack", false}, {"Socks", false}]
    assert row.more == "and 1 more"
    assert [%{kind: "subtask", text: "Pack", done: false}, %{text: "Socks"}, %{kind: "text", text: "and 1 more"}] = TrashContent.reading(row)

    put_limits(trash_inside: 100)
    assert %{rows: [%{more: nil, inside: inside}]} = TrashContent.make(ann)
    assert Enum.map(inside, &{&1.title, &1.done}) == [{"Pack", false}, {"Socks", false}, {"Book", true}]
  end

  test "a deleted list is one row, its owner's" do
    [ann, ben] = Enum.map(~w(ann ben), &user!/1)
    list = list!(ann, "Trip")
    share!(ann, list, ben, "editor")
    task!(ann, list, "Pack")
    api!(ann, "DELETE", "lists/#{list.id}", %{"revision" => Repo.reload!(list).revision})
    assert %{rows: [%{kind: "list", title: "Trip", about: "List with 1 to-do · Deleted by you" <> _, put_back: true, delete: true}]} = TrashContent.make(ann)
    assert TrashContent.make(ben).rows == []
  end
end
