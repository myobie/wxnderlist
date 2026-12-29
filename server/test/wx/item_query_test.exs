defmodule Wx.ItemQueryTest do
  @moduledoc """
  What a search's pills find, and the smart lists made of them: the cases in fixtures/item_queries.json
  (WxCore passes the same ones), looked up in the database.
  """
  use WxWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Wx.SyncHelpers
  alias Wx.{ItemQuery, Repo, Web}

  @fixture Path.expand("../../../fixtures/item_queries.json", __DIR__) |> File.read!() |> Jason.decode!()
  @today Date.from_iso8601!(@fixture["today"])

  defp setting!(user, key, value), do: {:ok, _} = Wx.Api.Router.call("POST", "settings", %{"id" => Web.new_id(), "key" => key, "value" => value}, user)

  # The fixture's people, lists and items, and their ids by the names it uses.
  defp world! do
    ann = user!("ann")
    ben = user!("ben")
    {:ok, bot} = Wx.Agents.create_identity(ann, "Bot", nil)
    {:ok, bens_bot} = Wx.Agents.create_identity(ben, "Ben's bot", nil)
    home = list!(ann, "Home")
    trip = list!(ann, "Trip")
    ids = %{"ann" => ann.id, "ben" => ben.id, "bot" => bot.id, "bens-bot" => bens_bot.id, "home" => home.id, "trip" => trip.id}

    items =
      Map.new(@fixture["items"], fn {name, item} ->
        title = Enum.join([name | Enum.map(item["tags"], &"##{&1}")], " ")
        task = task!(ann, %{"home" => home, "trip" => trip}[item["list"]], title)

        set = [
          assignee_id: ids[item["assignee"]],
          created_by_id: ids[item["by"]],
          due_date: item["due"] && Date.from_iso8601!(item["due"]),
          starred: item["starred"],
          completed: item["completed"],
          kind: item["kind"]
        ]

        Repo.update_all(from(t in Wx.Task, where: t.id == ^task.id), set: set)
        {task.id, name}
      end)

    %{ann: ann, ids: ids, items: items, lists: [home.id, trip.id]}
  end

  # The page draws a change a moment after it arrives.
  defp eventually(check, tries \\ 100) do
    cond do
      check.() -> true
      tries == 0 -> false
      true -> Process.sleep(20) && eventually(check, tries - 1)
    end
  end

  # The query with real ids for the fixture's names.
  defp real(text, ids), do: Regex.replace(~r/(?<=assigned:|by:|list:)[\w-]+/, text, &Map.get(ids, &1, &1))

  defp found(world, text) do
    from(t in Wx.Task, where: t.list_id in ^world.lists)
    |> ItemQuery.narrow(ItemQuery.parse(real(text, world.ids)), world.ann, world.lists, @today)
    |> Repo.all()
    |> Enum.map(&(world.items[&1.id] || &1.title))
    |> Enum.sort()
  end

  test "the fixture's cases: what each query finds" do
    world = world!()
    assert length(@fixture["cases"]) >= 25
    for c <- @fixture["cases"], do: assert(found(world, c["query"]) == Enum.sort(c["finds"]), "#{c["query"]}: #{inspect(found(world, c["query"]))}")
  end

  test "how a query is kept, what it says, and what a smart list looks for" do
    for c <- @fixture["written"] do
      query = ItemQuery.parse(c["typed"])
      assert {ItemQuery.text(query), length(query.pills)} == {c["kept"], c["pills"]}, c["typed"]
      assert ItemQuery.parse(ItemQuery.text(query)) == query
    end

    names = Map.merge(@fixture["names"]["people"], @fixture["names"]["lists"])
    for c <- @fixture["said"], do: assert(ItemQuery.describe(ItemQuery.parse(c["query"]), names) == c["says"])
    for c <- @fixture["smart"], do: assert(ItemQuery.text(ItemQuery.smart(c["kind"], c["setting"])) == c["looks_for"], inspect(c))
  end

  test "words narrow it too, and what's no id, or can't be a tag, finds nothing" do
    world = world!()
    assert found(world, "who:me mil") == ["milk"]
    assert found(world, "due:today milk paint") == []
    assert found(world, "50% _") == []
    assert found(world, "assigned:nobody-we-know") == []
    assert found(world, "list:abcdefghijklmnop") == []
    assert found(world, "tag:.*") == []
    assert found(world, "tag:a(b") == []
  end

  test "someone's changed smart lists and counts follow, and only theirs" do
    world = world!()
    ann = world.ann
    titles = fn user, kind -> user |> Web.tasks({:smart, kind}, @today) |> Enum.map(&(&1.title |> String.split() |> hd())) |> Enum.sort() end
    assert titles.(ann, "today") == ~w(milk paint rent)
    assert Web.smart_search(ann, "today", %{}) == nil

    setting!(ann, "smart_query.today", "?due:today who:me")
    assert titles.(ann, "today") == ~w(milk rent)
    assert Web.smart_counts(ann, ~w(today starred), @today) == [{"today", 2}, {"starred", 2}]
    assert {"today", 2} in Web.visible_smart_lists(ann, @today)
    assert Web.smart_search(ann, "today", %{}) == "Due today, Me"

    setting!(ann, "smart_query.agents", "?assigned:my-agents due:tomorrow")
    assert titles.(ann, "agents") == ["tickets"]
    assert ann |> Web.agents_tasks("everyone", @today) |> length() == 1

    share!(ann, Repo.get!(Wx.List, world.ids["home"]), Repo.get!(Wx.User, world.ids["ben"]))
    assert titles.(Repo.get!(Wx.User, world.ids["ben"]), "today") == ~w(milk paint rent)
  end

  test "the web says what a changed smart list shows, and draws it when the change arrives" do
    ann = user!("ann")
    list = list!(ann, "Home")
    task!(ann, list, "Milk", %{"starred" => true, "assignee_id" => ann.id})
    task!(ann, list, "Bread", %{"starred" => true, "kind" => "page"})
    conn = Plug.Test.init_test_session(build_conn(), %{token: Wx.Accounts.issue_token(ann, "Web")})
    {:ok, view, _} = live(conn, "/app/smart/starred")
    assert render(view) =~ "Bread"
    refute has_element?(view, "#smart-search")

    setting!(ann, "smart_query.starred", "?is:starred assigned:me list:#{list.id}")
    assert eventually(fn -> has_element?(view, "#smart-search") end)
    assert view |> element("#smart-search") |> render() =~ "Shows: Starred, Assigned to me, In Home"
    refute render(view) =~ "Bread"
  end
end
