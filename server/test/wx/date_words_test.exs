defmodule Wx.DateWordsTest do
  @moduledoc "Dates in the person's languages: the words, the synced `languages` setting, and who reads it."
  use WxWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Wx.SyncHelpers
  alias Wx.{Repo, Web}

  test "which languages are read" do
    assert Wx.DateWords.known(["de-DE", "en-US", "fr_CA", "ja", "DE"]) == ["de", "fr"]
    assert Wx.DateWords.known([]) == []
  end

  test "a browser adds its languages to the setting, only when there's a new one" do
    ann = user!("ann")
    row = fn -> Repo.get_by(Wx.Setting, user_id: ann.id, key: "languages") end

    Web.adopt_languages(ann, ["en-US", "ja"])
    assert row.() == nil

    Web.adopt_languages(ann, ["fr-FR", "en"])
    Web.adopt_languages(ann, ["de-DE"])
    assert Web.languages(ann) == ["de", "fr"]

    revision = row.().revision
    for l <- [["fr-CA"], [], nil, "de", [1]], do: Web.adopt_languages(ann, l)
    assert row.().revision == revision
  end

  test "MCP and the web read dates in them; a page keeps its title", %{conn: conn} do
    ann = user!("ann")
    inbox = inbox!(ann)
    session = conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session(:token, Wx.Accounts.issue_token(ann, "Web"))
    {:ok, view, _} = session |> put_connect_params(%{"tz_offset" => 0, "languages" => ["de-DE", "en"]}) |> live("/app")
    assert Web.languages(ann) == ["de"]
    tomorrow = Date.add(Date.utc_today(), 1)

    view |> form("#add-form", %{"title" => "Mama anrufen morgen"}) |> render_change()
    assert view |> element("#add-suggestion") |> render() =~ "Tomorrow"
    view |> form("#add-form", %{"title" => "Mama anrufen morgen"}) |> render_submit()
    assert Repo.get_by!(Wx.Task, title: "Mama anrufen", list_id: inbox.id).due_date == tomorrow

    view |> form("#add-form", %{"title" => "/page Thu, 25. Dec"}) |> render_submit()
    assert %{kind: "page", due_date: nil} = Repo.get_by!(Wx.Task, title: "Thu, 25. Dec", list_id: inbox.id)

    body = %{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: "add_task", arguments: %{list: "Inbox", title: "Müll rausbringen morgen"}}}

    conn
    |> put_req_header("authorization", "Bearer #{Wx.Accounts.issue_token(ann, "agent")}")
    |> put_req_header("content-type", "application/json")
    |> post("/mcp", Jason.encode!(body))
    |> json_response(200)

    assert Repo.get_by!(Wx.Task, title: "Müll rausbringen", list_id: inbox.id).due_date == tomorrow
  end
end
