defmodule WxWeb.SearchLiveTest do
  @moduledoc """
  Searches on the web: the field with its pills and keys, saving one, the sidebar's saved searches, and changing what
  a smart list shows. After each, an open page is what a fresh one shows.
  """
  use WxWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Wx.SyncHelpers
  import WxWeb.StateOracle
  alias Wx.{ItemQuery, Repo, Web}

  defp sign_in(user), do: Plug.Test.init_test_session(build_conn(), %{token: Wx.Accounts.issue_token(user, "Web")})

  setup do
    ann = user!("ann")
    ben = user!("ben")
    home = list!(ann, "Home")
    trip = list!(ann, "Paris trip")
    share!(ann, home, ben)
    today = Date.to_iso8601(Date.utc_today())
    task!(ann, home, "Milk #shop", %{"due_date" => today})
    task!(ann, home, "Paint", %{"assignee_id" => ben.id, "starred" => true, "due_date" => today})
    task!(ann, trip, "Tickets", %{"starred" => true})
    done = task!(ann, trip, "Milk run")
    {:ok, _} = Web.update(ann, Wx.Task, "tasks", done.id, %{"completed" => true})
    %{conn: sign_in(ann), ann: ann, ben: ben, home: home, trip: trip}
  end

  defp type(view, text), do: view |> element("#query-field") |> render_hook("query_type", %{"text" => text})
  defp key(view, key, text), do: view |> element("#query-field") |> render_hook("query_key", %{"key" => key, "text" => text})
  defp pills(view), do: ~r/data-pill="([^"]+)"/ |> Regex.scan(render(view), capture: :all_but_first) |> List.flatten()
  defp offers(view), do: ~r/<li id="query-offer-\d+"[^>]*>.*?<span>([^<]*)<\/span>/s |> Regex.scan(render(view), capture: :all_but_first) |> List.flatten()
  defp rows(view), do: ~r/data-id="([^"]+)"/ |> Regex.scan(render(view), capture: :all_but_first) |> List.flatten() |> Enum.map(&Repo.get!(Wx.Task, &1).title) |> Enum.sort()
  defp saved!(user, title, query), do: with({:ok, id} <- Web.add_saved_search(user, title, ItemQuery.parse(query)), do: id)

  test "typing finds, offers pills, and Return, arrows, Tab and Backspace work them", %{conn: conn, trip: trip} do
    {:ok, view, _} = live(conn, "/app/search")
    assert render(view) =~ "Look for words"
    view |> element("#query-field") |> render_hook("query_focus", %{"text" => ""})
    assert hd(offers(view)) == "Me"

    # A word finds, completed ones too, folded.
    type(view, "milk")
    assert_patch(view, "/app/search?q=milk")
    assert offers(view) == []
    assert rows(view) == ["Milk #shop"]
    assert has_element?(view, ".wx-show-completed")

    # Return takes what was surely meant, and what was typed before it stays.
    type(view, "milk today")
    assert offers(view) == ["Due today"]
    assert_reply_text(view, key(view, "Enter", "milk today"), "milk ")
    assert pills(view) == ["due:today"]
    assert_patch(view, "/app/search?q=due%3Atoday+milk")

    # A list's name may be a word: Return leaves it, ↓ and Return take it.
    key(view, "Enter", "paris")
    assert pills(view) == ["due:today"]
    type(view, "pari")
    key(view, "ArrowDown", "pari")
    assert has_element?(view, "#query-offer-0.wx-on")
    key(view, "Enter", "pari")
    assert pills(view) == ["due:today", "list:#{trip.id}"]
    assert render(view) =~ "Nothing found."

    # Backspace at the start takes the last pill off; × any.
    key(view, "Backspace", "")
    assert pills(view) == ["due:today"]
    assert rows(view) == ["Milk #shop", "Paint"]
    view |> element("#query-field [data-pill='due:today'] button") |> render_click()
    assert pills(view) == []

    # Tab takes the first; Esc hides the offers, then leaves the field.
    type(view, "ben")
    assert offers(view) == ["Assigned to ben", "Added by ben"]
    key(view, "Tab", "ben")
    assert rows(view) == ["Paint"]
    type(view, "sta")
    key(view, "Escape", "sta")
    assert offers(view) == []

    # A click on an offer.
    type(view, "sta")
    view |> element("#query-offer-0") |> render_click()
    assert List.last(pills(view)) == "is:starred"
    view |> element("#query-field") |> render_hook("query_blur", %{})
    assert_fresh(view, conn, "/app/search?" <> URI.encode_query(%{q: Enum.join(pills(view), " ")}))
  end

  defp assert_reply_text(view, _html, text), do: assert(has_element?(view, "#query[value='#{text}']"))

  test "the browser's side: letters typed while an answer was on its way stay" do
    node = System.find_executable("node") || flunk("node is needed for the web's JS (bin/setup-mac installs it)")
    module = Path.expand("../../assets/js/query_field.js", __DIR__)
    script = """
    import {after} from #{Jason.encode!("file://" <> module)}
    console.log(JSON.stringify([after("due:today ", "due:today ", ""), after("milk me oat", "milk me", "milk "), after("bread", "milk", ""), after("", "", "")]))
    """

    {out, 0} = System.cmd(node, ["--input-type=module", "-e", script], env: [{"NODE_NO_WARNINGS", "1"}])
    assert Jason.decode!(out) == ["", "milk oat", nil, ""]
  end

  test "a search for what's completed shows it", %{conn: conn} do
    {:ok, view, _} = live(conn, "/app/search?q=is:completed")
    assert rows(view) == ["Milk run"]
    refute has_element?(view, ".wx-show-completed")
    refute has_element?(view, "#empty-state")
  end

  test "Save Search puts it in the sidebar, open and ready to be named; then it's renamed, changed and deleted", %{conn: conn, ann: ann} do
    {:ok, view, _} = live(conn, "/app/search?q=is:starred")
    assert has_element?(view, "#query-save", "Save Search")
    view |> element("#query-save") |> render_click()
    [%{id: id, title: "Starred"}] = Web.saved_searches(ann)
    assert_patch(view, "/app/saved/#{id}")
    view |> element("#rename-list") |> render_submit(%{"title" => "🏡 Best"})
    assert has_element?(view, "#saved-#{id}.wx-active .wx-nav-emoji", "🏡")
    assert has_element?(view, "#saved-#{id} .wx-grow", "Best")
    assert has_element?(view, "#saved-#{id} .wx-count", "2")
    assert_fresh(view, conn, "/app/saved/#{id}")

    # Changed: the rows follow; × takes it back, Save keeps it.
    refute has_element?(view, "#query-save")
    type(view, "tick")
    assert rows(view) == ["Tickets"]
    view |> element("#query-clear") |> render_click()
    assert rows(view) == ["Paint", "Tickets"]
    type(view, "tick")
    assert [%{query: %{words: ""}}] = Web.saved_searches(ann)
    view |> element("#query-save", "Save") |> render_click()
    assert [%{title: "🏡 Best", query: %{words: "tick"}}] = Web.saved_searches(ann)
    refute has_element?(view, "#query-save")
    assert_fresh(view, conn, "/app/saved/#{id}")

    # Right-click ▸ Rename and Delete.
    render_hook(view, "nav_menu", %{"place" => "saved:" <> id, "x" => 10, "y" => 10})
    view |> element("#nav-menu-#{id} button", "Rename") |> render_click()
    assert has_element?(view, "#rename-list")
    view |> element("#rename-list") |> render_submit(%{"title" => "Mine"})
    assert [%{title: "Mine"}] = Web.saved_searches(ann)
    render_hook(view, "nav_menu", %{"place" => "saved:" <> id, "x" => 10, "y" => 10})
    view |> element("#nav-menu-#{id} button", "Delete") |> render_click()
    assert Web.saved_searches(ann) == []
    assert_patch(view, "/app")
    refute has_element?(view, "#saved-#{id}")
  end

  test "saved, renamed, changed and deleted on another device, an open page follows", %{conn: conn, ann: ann, ben: ben} do
    {:ok, view, _} = live(conn, "/app")
    id = saved!(ann, "Best", "is:starred")
    other = saved!(ann, "Later", "due:none")
    saved!(ben, "Ben's", "milk")
    html = assert_fresh(view, conn, "/app")
    assert html =~ "Best" and html =~ "Later" and not (html =~ "Ben&#39;s")
    assert {a, b} = {:binary.match(html, "saved-#{id}"), :binary.match(html, "saved-#{other}")}
    assert a < b

    view |> element("#saved-#{id}") |> render_click()
    {:ok, _} = Web.update_saved_search(ann, id, title: "🏡 Best", query: ItemQuery.parse("is:starred who:me"))
    {:ok, _} = Web.update(ann, Wx.Task, "tasks", Repo.get_by!(Wx.Task, title: "Paint").id, %{"starred" => false})
    assert_fresh(view, conn, "/app/saved/#{id}")
    assert pills(view) == ["is:starred", "who:me"]
    assert has_element?(view, "#saved-#{id} .wx-count", "1")

    {:ok, _} = Web.delete_saved_search(ann, id)
    settle(view)
    assert_patch(view, "/app")
    assert {:error, {:live_redirect, %{to: "/app"}}} = live(conn, "/app/saved/#{id}")
  end

  test "a smart list's search is changed on its page: Save, Use Default, and what stays", %{conn: conn, ann: ann} do
    path = "/app/smart/starred"
    {:ok, view, _} = live(conn, path)
    refute has_element?(view, "#query-field")
    view |> element("#edit-query") |> render_click()
    assert pills(view) == ["is:starred"]
    refute has_element?(view, "#add-form")
    assert has_element?(view, "#query-save", "Done")

    type(view, "tick")
    assert rows(view) == ["Tickets"]
    assert has_element?(view, "#query-save", "Save")
    # Leaving forgets it.
    view |> element("#smart-today") |> render_click()
    view |> element("#smart-starred") |> render_click()
    assert rows(view) == ["Paint", "Tickets"]
    refute has_element?(view, "#query-field")

    view |> element("#edit-query") |> render_click()
    key(view, "Enter", "me")
    view |> element("#query-save") |> render_click()
    assert Web.setting(ann, "smart_query.starred", "auto") == "?is:starred who:me"
    refute has_element?(view, "#query-field")
    assert_fresh(view, conn, path)

    # From the sidebar's menu, on another page.
    {:ok, view, _} = live(conn, "/app")
    render_hook(view, "nav_menu", %{"place" => "starred", "x" => 10, "y" => 10})
    view |> element("#nav-menu-starred button", "Edit What It Shows") |> render_click()
    assert pills(view) == ["is:starred", "who:me"]
    view |> element("#query-default") |> render_click()
    assert pills(view) == ["is:starred"]
    view |> element("#query-save") |> render_click()
    assert Web.setting(ann, "smart_query.starred", "?") == "auto"

    # Completed keeps what's completed.
    {:ok, view, _} = live(conn, "/app/smart/completed")
    view |> element("#edit-query") |> render_click()
    refute has_element?(view, "[data-pill='is:completed'] button")
    key(view, "Backspace", "")
    assert pills(view) == ["is:completed"]
    # Esc with nothing changed is done with it.
    key(view, "Escape", "")
    refute has_element?(view, "#query-field")
  end
end
