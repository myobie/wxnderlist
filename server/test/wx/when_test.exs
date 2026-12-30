defmodule Wx.WhenTest do
  @moduledoc "The When editor's rules: the cases in fixtures/when.json (WxCore passes the same ones)."
  use ExUnit.Case, async: true

  alias Wx.{Reminder, ReminderRule, When}

  @fixture Path.expand("../../../fixtures/when.json", __DIR__) |> File.read!() |> Jason.decode!()

  defp date(nil), do: nil
  defp date(s), do: Date.from_iso8601!(s)
  defp time(s), do: Time.from_iso8601!(s <> ":00")
  defp utc(s), do: s |> DateTime.from_iso8601() |> elem(1)

  test "shortcuts" do
    for c <- @fixture["shortcuts"] do
      got = When.shortcuts(date(c["today"]))
      assert {got.tomorrow, got.next_week} == {date(c["tomorrow"]), date(c["next_week"])}, c["name"]
      assert got.today == date(c["today"])
    end
  end

  test "months: the first day shown and how many weeks" do
    for c <- @fixture["months"] do
      month = date(c["month"] <> "-01")
      assert When.first_shown(month, c["start_week"]) == date(c["first_shown"]), "#{c["month"]} #{c["start_week"]}"
      weeks = When.weeks(month, c["start_week"])
      assert length(weeks) == c["weeks"], "#{c["month"]} #{c["start_week"]}"
      assert Enum.all?(weeks, &(length(&1) == 7))
    end
  end

  test "repeat labels" do
    for c <- @fixture["repeat_labels"] do
      assert When.repeat_label(c["type"], c["interval"], c["days"]) == c["label"], inspect(c)
    end
  end

  test "a repeat written out (week:2:mon,thu), as the assistants give it" do
    for c <- @fixture["repeat_text"]["cases"] do
      expected = if c["invalid"], do: :error, else: {:ok, {c["type"], c["interval"], c["days"]}}
      assert When.parse_repeat(c["text"]) == expected, c["text"]
    end
  end

  test "the Repeat menu's Custom… editor" do
    for c <- @fixture["custom_repeat"] do
      from = %{type: c["from"]["type"], interval: c["from"]["interval"], days: c["from"]["days"]}
      to = c["to"] && %{type: c["to"]["type"], interval: c["to"]["interval"], days: c["to"]["days"]}

      case c["action"] do
        "shown" -> assert When.custom_shown?(from) == c["shown"], c["name"]
        "start" -> assert When.custom_start(from, date(c["due"]), date(c["today"])) == to, c["name"]
        "unit" -> assert When.custom_unit(from, c["unit"], date(c["due"]), date(c["today"])) == to, c["name"]
        "toggle" -> assert When.custom_toggle(from, c["day"]) == to, c["name"]
        "interval" -> assert When.custom_every(from, c["interval"]) == to, c["name"]
      end
    end
  end

  test "a repeat's next due date" do
    for c <- @fixture["next_dates"] do
      assert Wx.Repeat.next_date(date(c["from"]), c["type"], c["interval"], c["days"]) == date(c["next"]), c["name"]
    end
  end

  test "a repeating to-do's next due date, counted from its due date or from the day it's completed" do
    for c <- @fixture["next_due"] do
      task = %{due_date: date(c["due"]), recurrence_type: c["type"], recurrence_interval: c["interval"], recurrence_days: c["days"], recurrence_from: c["from"]}
      assert Wx.Repeat.next_due(task, date(c["completed_on"])) == date(c["next"]), c["name"]
    end
  end

  # Every kind of repeat, done on every day around two leap years: what must always hold.
  test "counted from completion, the next one is after the day it was done, whatever it was due" do
    repeats = for({type, n} <- [{"day", 1}, {"day", 45}, {"week", 1}, {"week", 3}, {"month", 1}, {"month", 11}, {"year", 1}], do: {type, n, nil}) ++ [{"week", 1, [1]}, {"week", 2, [3, 7]}, {"week", 1, [1, 2, 3, 4, 5, 6, 7]}]

    for {type, n, days} <- repeats, done <- Date.range(~D[2027-12-20], ~D[2029-01-10]) do
      repeat = %{recurrence_type: type, recurrence_interval: n, recurrence_days: days, recurrence_from: "completed", due_date: nil}
      next = Wx.Repeat.next_due(repeat, done)
      what = inspect({type, n, days, done, next})
      assert Date.compare(next, done) == :gt, what
      # When it was due doesn't matter; done on its due date, both ways agree.
      for due <- [~D[2020-01-31], Date.add(done, 100)], do: assert(Wx.Repeat.next_due(%{repeat | due_date: due}, done) == next, what)
      assert Wx.Repeat.next_due(%{repeat | due_date: done, recurrence_from: nil}, done) == next, what
      if days, do: assert(Date.day_of_week(next) in days, what)
    end
  end

  test "relative reminders resolve in the named zone (DST gaps and repeats)" do
    for c <- @fixture["reminder_rules"] do
      at = ReminderRule.resolve(date(c["due"]), c["day_offset"], time(c["local_time"]), c["time_zone"])
      assert DateTime.compare(at, utc(c["remind_at"])) == :eq, "#{c["name"]}: #{at}"
    end
  end

  test "carried to a repeat's next to-do" do
    for c <- @fixture["carry"] do
      r =
        case c["mode"] do
          "relative" -> %Reminder{mode: "relative", day_offset: c["day_offset"], local_time: time(c["local_time"]), time_zone: c["time_zone"]}
          "fixed" -> %Reminder{mode: "fixed", remind_at: utc(c["remind_at"]), time_zone: c["time_zone"]}
        end

      assert Wx.Repeat.next_date(date(c["due"]), c["recurrence_type"], c["recurrence_interval"]) == date(c["next_due"]), c["name"]
      got = ReminderRule.carry(r, date(c["next_due"]), c["recurrence_type"], c["recurrence_interval"], "UTC")
      assert DateTime.compare(got.remind_at, utc(c["next_remind_at"])) == :eq, "#{c["name"]}: #{got.remind_at}"
      assert got.mode == c["mode"]
    end
  end

  test "summaries" do
    for c <- @fixture["summaries"] do
      r =
        case c["reminder"] do
          nil -> nil
          %{"mode" => "relative"} = r -> %{mode: "relative", day_offset: r["day_offset"], local_time: r["local_time"]}
          %{"mode" => "fixed"} = r -> %{mode: "fixed", local_date: date(r["local_date"]), local_time: r["local_time"]}
        end

      assert When.summary(r, date(c["due"]), c["recurrence_type"], c["recurrence_interval"], date(c["today"] || "2026-12-12")) == c["text"], c["name"]
    end
  end

  test "switch_on" do
    for c <- @fixture["switch_on"] do
      want =
        case c["reminder"] do
          %{"mode" => "relative"} = r -> %{mode: "relative", day_offset: r["day_offset"], local_time: Time.from_iso8601!(r["local_time"] <> ":00")}
          %{"mode" => "fixed"} = r -> %{mode: "fixed", local_date: date(r["local_date"]), local_time: Time.from_iso8601!(r["local_time"] <> ":00")}
        end

      assert When.switch_on(date(c["due"]), date(c["today"]), Time.from_iso8601!(c["now"] <> ":00")) == want, c["name"]
    end
  end

  test "following a due date: relative moves, fixed stays, no due date makes relative fixed" do
    rel = %Reminder{mode: "relative", day_offset: -1, local_time: ~T[18:00:00], time_zone: "Europe/Berlin", remind_at: ~U[2026-12-13 17:00:00.000000Z]}
    assert %{remind_at: at} = ReminderRule.follow(rel, ~D[2026-12-21])
    assert DateTime.compare(at, ~U[2026-12-20 17:00:00Z]) == :eq
    assert ReminderRule.follow(rel, ~D[2026-12-14]) == nil
    assert %{mode: "fixed", remind_at: same} = ReminderRule.follow(rel, nil)
    assert same == rel.remind_at
    assert ReminderRule.follow(%{rel | mode: "fixed"}, ~D[2026-12-21]) == nil
  end
end
