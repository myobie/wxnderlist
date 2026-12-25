defmodule Wx.QuickAddTest do
  use ExUnit.Case, async: true

  @fixtures Path.expand("../../../fixtures/quick_add.json", __DIR__) |> File.read!() |> Jason.decode!()

  test "passes the shared fixtures (same cases as WxCore.QuickAdd)" do
    {:ok, now, 0} = DateTime.from_iso8601(@fixtures["now"])

    for c <- @fixtures["cases"] do
      got = Wx.QuickAdd.parse(c["input"], now, 0, languages: c["languages"] || [])

      expected = %Wx.QuickAdd{
        title: c["title"],
        due_date: c["due_date"],
        remind_at: c["remind_at"],
        recurrence_type: c["recurrence_type"],
        recurrence_interval: c["recurrence_interval"],
        recurrence_days: c["recurrence_days"],
        starred: c["starred"] || false,
        tags: c["tags"] || []
      }

      assert got == expected, "#{c["input"]}: #{inspect(got)}"
    end
  end

  test "offers dates to tap, and adds only what was tapped (same cases as WxCore)" do
    {:ok, now, 0} = DateTime.from_iso8601(@fixtures["now"])

    for c <- @fixtures["suggestions"] do
      case Wx.QuickAdd.suggestion(c["input"], now, 0, c["languages"] || []) do
        nil ->
          assert c["label"] == nil, "#{c["input"]}: no suggestion"

        {label, quick} ->
          assert {label, quick.title} == {c["label"], c["title"]}, c["input"]
          # Tapped: the field's words added with those dates are the full reading less its star.
          added = Wx.QuickAdd.adding(quick.title, quick, now, 0)
          full = Wx.QuickAdd.parse(c["input"], now, 0, languages: c["languages"] || [])
          assert added == %{full | title: added.title, tags: added.tags}, c["input"]
      end
    end

    for c <- @fixtures["adding"] do
      assert Wx.QuickAdd.adding(c["input"], nil, now, 0) ==
               %Wx.QuickAdd{title: c["title"], starred: c["starred"] || false, tags: c["tags"] || []},
             c["input"]
    end
  end

  test "Today and Tomorrow for what's typed keep its words" do
    now = ~U[2026-11-26 23:30:00Z]
    # An hour ahead of UTC it's already the 27th.
    assert [{"Today", %{title: "buy milk", due_date: "2026-11-27"}}, {"Tomorrow", %{due_date: "2026-11-28"}}] =
             Wx.QuickAdd.quick_dates("buy milk", now, 3600)
  end
end
