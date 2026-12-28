defmodule WxWeb.PillsJsTest do
  @moduledoc "assets/js/pills.js moves the filter pills as WxCore PillMoves does: fixtures/pill_moves.json, run in node."
  use ExUnit.Case, async: true

  @fixture Path.expand("../../../fixtures/pill_moves.json", __DIR__) |> File.read!() |> Jason.decode!()
  @module Path.expand("../../assets/js/pills.js", __DIR__)

  defp run(script) do
    node = System.find_executable("node") || flunk("node is needed for the web's JS (bin/setup-mac installs it)")
    {out, 0} = System.cmd(node, ["--input-type=module", "-e", "import * as P from #{Jason.encode!("file://" <> @module)}\n" <> script], env: [{"NODE_NO_WARNINGS", "1"}])
    Jason.decode!(out)
  end

  defp row(text), do: for(id <- String.split(text), do: %{id: String.trim_trailing(id, "*"), on: String.ends_with?(id, "*")})

  test "what each pill does, and the times" do
    cases = for c <- @fixture["cases"], do: %{from: row(c["from"]), to: row(c["to"])}
    got = run("console.log(JSON.stringify({plans: #{Jason.encode!(cases)}.map(c => P.plan(c.from, c.to)), times: P.times}))")

    for {c, plan} <- Enum.zip(@fixture["cases"], got["plans"]), step <- ~w(travels refades comes goes) do
      assert Enum.sort(for({id, ^step} <- plan, do: id)) == Enum.sort(String.split(c[step])), "#{c["name"]}: #{step}"
    end

    assert got["times"] == @fixture["times"]
  end

  test "a fade starts from what's seen" do
    got = run("console.log(JSON.stringify(['travels', 'refades', 'comes', 'goes'].map(s => [0, 0.4, 1].map(now => P.fade(s, now)))))")

    for {step, fades} <- Enum.zip(~w(travels refades comes goes), got), {now, frames} <- Enum.zip([0, 0.4, 1], fades), {step, now} != {"travels", 1} do
      assert %{"opacity" => ^now, "offset" => 0} = hd(frames)
      assert List.last(frames)["opacity"] == if(step == "goes", do: 0, else: 1)
    end
  end
end
