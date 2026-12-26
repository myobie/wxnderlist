defmodule Wx.ImportMicrosoftTest do
  use ExUnit.Case, async: true
  alias Wx.Import.Microsoft

  @dir Path.expand("../../../fixtures/imports/microsoft", __DIR__)
  defp value(name), do: @dir |> Path.join(name) |> File.read!() |> Jason.decode!() |> Map.fetch!("value")

  test "a list and its to-dos in the shape every importer produces" do
    [tasks, trip, mail] = value("lists.json")
    assert Enum.map([tasks, trip, mail], &Microsoft.wanted?/1) == [true, true, false]
    assert %{"inbox" => true} = Microsoft.list(tasks, [])

    %{"title" => "Trip", "inbox" => false, "tasks" => [bags, train, club]} = Microsoft.list(trip, value("trip.json"))
    assert bags["title"] == "Pack bags #Red-category #home" and bags["starred"]
    # Midnight on June 2 in Tokyo.
    assert bags["due_date"] == "2099-06-02" and bags["remind_at"] == "2099-06-01T00:30:00Z"
    assert %{"recurrence_type" => "week", "recurrence_interval" => 2, "recurrence_days" => [1, 5]} = bags
    assert bags["checklist"] == [{"Passport", false}, {"Socks", true}]
    assert bags["links"] == [%{"url" => "https://example.com/hotel", "title" => "The hotel"}]
    assert train["completed"] and train["completed_at"] == "2026-11-02T09:30:00Z"
    refute club["completed"] or club["starred"]
    assert club["note"] == "Ask Ben & Ann\n- cash\n- card"
    # The second Tuesday: monthly, from the day it's due.
    assert %{"recurrence_type" => "month", "recurrence_days" => nil, "due_date" => "2099-06-09"} = club
    assert Microsoft.changes(value("trip.json")) == %{moved_repeats: 1, ended_repeats: 1}
    assert length(Microsoft.list(trip, value("trip.json"), completed: false)["tasks"]) == 2
  end

  test "the day a to-do is due, whichever zone's midnight Microsoft sends" do
    due = fn at, zone -> Microsoft.due_date(%{"dateTime" => at, "timeZone" => zone}) end
    assert due.("2026-12-26T00:00:00.0000000", "UTC") == "2026-12-26"
    assert due.("2026-12-25T15:00:00.0000000", "UTC") == "2026-12-26" # Tokyo
    assert due.("2026-12-25T11:00:00.0000000", "UTC") == "2026-12-26" # Auckland, in its summer
    assert due.("2026-12-26T10:00:00.0000000", "UTC") == "2026-12-26" # Honolulu
    assert due.("2026-12-25T18:30:00.0000000", "UTC") == "2026-12-26" # Delhi
    assert due.("2026-12-25T12:00:00.0000000", "UTC") == "2026-12-26" # Fiji
    assert due.("2026-12-26T08:00:00.0000000", "UTC") == "2026-12-26" # Los Angeles
    # In a zone of its own, the day it says.
    assert due.("2026-12-26T00:00:00.0000000", "Tokyo Standard Time") == "2026-12-26"
    assert Microsoft.due_date(nil) == nil and due.("soon", "UTC") == nil
  end

  test "times in other zones, and ones we don't know" do
    at = fn at, zone -> Microsoft.instant(%{"dateTime" => at, "timeZone" => zone}) end
    assert at.("2026-12-26T09:00:00.0000000", "Asia/Tokyo") == "2026-12-26T00:00:00Z"
    assert at.("2026-12-26T09:00:00", "Nowhere Standard Time") == "2026-12-26T09:00:00Z"
    assert at.("later", "UTC") == nil and Microsoft.instant(nil) == nil
  end

  test "repeats: on the day it's due anyway is plain weekly; a kind we don't know is none" do
    repeat = fn pattern -> Microsoft.task(%{"title" => "x", "dueDateTime" => %{"dateTime" => "2026-12-28T00:00:00", "timeZone" => "UTC"}, "recurrence" => %{"pattern" => pattern}}) end
    assert %{"recurrence_type" => "week", "recurrence_days" => nil} = repeat.(%{"type" => "weekly", "interval" => 1, "daysOfWeek" => ["monday"]})
    assert %{"recurrence_type" => "week", "recurrence_days" => [2]} = repeat.(%{"type" => "weekly", "interval" => 1, "daysOfWeek" => ["tuesday"]})
    assert %{"recurrence_type" => "day", "recurrence_interval" => 3} = repeat.(%{"type" => "daily", "interval" => 3})
    assert %{"recurrence_type" => "year"} = repeat.(%{"type" => "absoluteYearly", "interval" => 1, "month" => 12, "dayOfMonth" => 28})
    refute Map.has_key?(repeat.(%{"type" => "lunar", "interval" => 1}), "recurrence_type")
  end

  test "an HTML note as text" do
    assert Microsoft.plain("<div>One<br>Two</div>\n<div>&lt;b&gt; &#39;q&#39; &#x2013; &unknown;</div><script>no()</script>") == "One\nTwo\n<b> 'q' – &unknown;"
  end
end
