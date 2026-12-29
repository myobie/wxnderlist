defmodule Wx.QueryWordsTest do
  @moduledoc "What typing a search offers and does: the cases in fixtures/query_typing.json, which WxCore passes too."
  use ExUnit.Case, async: true
  alias Wx.{ItemQuery, QueryTyping, QueryWords}

  @fixture Path.expand("../../../fixtures/query_typing.json", __DIR__) |> File.read!() |> Jason.decode!()
  @names %{
    lists: Enum.map(@fixture["names"]["lists"], &List.to_tuple/1),
    people: Enum.map(@fixture["names"]["people"], &List.to_tuple/1),
    tags: @fixture["names"]["tags"]
  }

  test "what a pill says" do
    for c <- @fixture["says"] do
      pill = ItemQuery.pill(c["pill"])
      assert {ItemQuery.label(pill, QueryWords.by_id(@names)), QueryWords.note(pill), QueryWords.symbol(pill)} == {c["label"], c["note"], c["symbol"]}
    end
  end

  test "typing offers pills, best first" do
    assert length(@fixture["offers"]) >= 24

    for c <- @fixture["offers"] do
      offers = QueryWords.suggestions(c["typed"], ItemQuery.parse(c["has"]), @names)
      first = List.first(offers, %{sure: false, rest: ""})
      assert {Enum.map(offers, &ItemQuery.token(&1.pill)), first.sure, first.rest} == {c["offers"], c["sure"], c["rest"]}, c["typed"]
    end
  end

  test "what the field does with what's typed, and Return" do
    for c <- @fixture["types"] do
      {query, left} = QueryTyping.type(ItemQuery.parse(c["has"]), c["text"])
      assert {ItemQuery.text(query), left} == {c["looks_for"], c["left"]}, inspect(c)
    end

    for c <- @fixture["enters"] do
      {query, text} = QueryTyping.type(ItemQuery.parse(c["has"]), c["text"])
      took = QueryTyping.enter(query, text, @names)
      {query, left} = took || {query, text}
      assert {ItemQuery.text(query), left, took != nil} == {c["looks_for"], c["left"], c["took"]}, inspect(c)
    end
  end
end
