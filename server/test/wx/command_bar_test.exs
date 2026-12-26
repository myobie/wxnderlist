defmodule Wx.CommandBarTest do
  @moduledoc "The command bar matches fixtures/command_bar.json and command_search.json (shared with WxCore)."
  use ExUnit.Case, async: true

  @fixture Path.expand("../../../fixtures/command_bar.json", __DIR__) |> File.read!() |> Jason.decode!()
  @lists for [id, title, inbox] <- @fixture["lists"], do: %{id: id, title: title, is_inbox: inbox}

  defp selected(nil), do: nil

  defp selected(s),
    do: %{title: s["title"], kind: s["kind"], completed: s["completed"], starred: s["starred"], list_id: "l1", due_date: s["due"]}

  defp context(c, extra \\ %{}) do
    Map.merge(
      %{selected: selected(c["selected"]), lists: @lists, themes: @fixture["themes"], sound_on: Map.get(c, "sound_on", true),
        here: c["here"], clipboard: c["clipboard"], recent_lists: c["recent_lists"] || []},
      extra
    )
  end

  test "typed queries, as in the shared fixture" do
    for c <- @fixture["cases"] do
      shown = Wx.CommandBar.matches(c["query"], Wx.CommandBar.commands(context(c)))
      assert Enum.map(shown, &elem(&1, 0)) == c["ids"], inspect(c["query"])
      assert Enum.map(shown, &elem(&1, 1)) == c["labels"], inspect(c["query"])
    end
  end

  test "the empty bar, as in the shared fixture" do
    for c <- @fixture["defaults"] do
      assert Enum.map(Wx.CommandBar.defaults(context(c)), &Wx.CommandBar.result_id/1) == c["results"], inspect(c["here"])
      assert Wx.CommandBar.name(Wx.CommandBar.add_to(context(c))) == c["add_to"]
    end
  end

  test "drill-ins, as in the shared fixture" do
    for d <- @fixture["drills"] do
      shown = Wx.CommandBar.drill(d["drill"], context(d, %{appearance: d["appearance"] || "system", font: d["font"] || "theme"}))
      assert Enum.map(shown, &elem(&1, 0)) == d["ids"], d["drill"]
      assert Enum.map(shown, &elem(&1, 1)) == d["labels"], d["drill"]
      if hints = d["hints"], do: assert(Enum.map(shown, &elem(&1, 3)) == hints, d["drill"])
    end
  end

  test "drill-ins as drawn, lists in their folders, as in the shared fixture" do
    groups = for [folder, ids] <- @fixture["groups"], do: {folder && %{title: folder}, Enum.map(ids, fn id -> Enum.find(@lists, &(&1.id == id)) end)}

    for d <- @fixture["drill_sections"] do
      shown = Wx.CommandBar.drill_sections(d["drill"], d["query"], context(d, %{groups: groups}))
      got = for {title, folder?, results} <- shown, do: [title, folder?, Enum.map(results, fn {:command, c} -> elem(c, 0) end)]
      assert got == d["sections"], "#{d["drill"]} #{d["query"]}"
    end
  end

  @search Path.expand("../../../fixtures/command_search.json", __DIR__) |> File.read!() |> Jason.decode!()

  test "commands and search together, with their sections, as in the shared fixture" do
    c = %{lists: [%{id: "l0", title: "Inbox", is_inbox: true}], themes: @search["themes"], sound_on: true}
    commands = Wx.CommandBar.commands(c)
    lists = for [id, title] <- @search["lists"], do: {id, title}

    for case_ <- @search["cases"] do
      hits = for h <- case_["hits"], [id | _] = @search["hit_pool"][h], do: %{task_id: id}
      results = Wx.CommandBar.results(case_["query"], commands, Wx.CommandBar.defaults(c), lists, hits)
      assert Enum.map(results, &Wx.CommandBar.result_id/1) == case_["results"], inspect(case_["query"])

      if want = case_["sections"] do
        got = for {title, rs} <- Wx.CommandBar.sections(case_["query"], results, [], c), do: [title, length(rs)]
        assert got == want, inspect(case_["query"])
      end
    end
  end

  test "web_commands: the web's own (new folder, completed, share, activity, settings)" do
    ids = fn completed, share -> Wx.CommandBar.web_commands(completed, share) |> Enum.map(&elem(&1, 0)) end
    assert ids.(false, false) == ~w(new-folder completed activity settings)
    assert ids.(false, true) == ~w(new-folder completed share rename-list activity settings)
    assert "Hide completed to-dos" in (Wx.CommandBar.web_commands(true, false) |> Enum.map(&elem(&1, 1)))
  end
end
