defmodule WxWeb.PresenceCapsuleJsTest do
  @moduledoc "assets/js/presence_capsule.js draws the capsule WxCore draws: fixtures/presence-capsule.json's frames, run in node."
  use ExUnit.Case, async: true

  @fixture Path.expand("../../../fixtures/presence-capsule.json", __DIR__) |> File.read!() |> Jason.decode!()
  @module Path.expand("../../assets/js/presence_capsule.js", __DIR__)

  defp run(script) do
    node = System.find_executable("node") || flunk("node is needed for the web's JS (bin/setup-mac installs it)")
    {out, 0} = System.cmd(node, ["--input-type=module", "-e", "import * as P from #{Jason.encode!("file://" <> @module)}\n" <> script], env: [{"NODE_NO_WARNINGS", "1"}])
    Jason.decode!(out)
  end

  defp close?(a, b) when is_number(a) and is_number(b), do: abs(a - b) < 0.0001
  defp close?(a, b) when is_map(a) and is_map(b), do: Map.keys(a) == Map.keys(b) and Enum.all?(a, fn {k, v} -> close?(v, b[k]) end)
  defp close?(a, b) when is_list(a) and is_list(b), do: length(a) == length(b) and Enum.all?(Enum.zip(a, b), fn {x, y} -> close?(x, y) end)
  defp close?(a, b), do: a == b

  test "the frames, when each settles, what fits and the labels" do
    got =
      run("""
      const f = #{Jason.encode!(Map.take(@fixture, ~w(capsules frames settles fit labels)))}
      console.log(JSON.stringify({
        frames: f.frames.map(s => P.frame(f.capsules[s.capsule], s.t, s.reduced, s.max ?? Infinity, s.seed)),
        settles: f.settles.map(s => P.settlesAt(f.capsules[s.capsule], s.reduced)),
        fit: f.fit.map(c => P.avatarsFitting(c.n, c.room)),
        labels: f.labels.map(c => P.label(c.names)),
        widths: [P.width(0), P.width(1), P.width(2)]
      }))
      """)

    for {s, frame} <- Enum.zip(@fixture["frames"], got["frames"]) do
      assert close?(frame, s["frame"]), "#{s["capsule"]} at #{s["t"]}: #{inspect(frame)}"
    end

    assert close?(got["settles"], Enum.map(@fixture["settles"], & &1["at"]))
    assert got["fit"] == Enum.map(@fixture["fit"], & &1["avatars"])
    assert got["labels"] == Enum.map(@fixture["labels"], & &1["label"])
    assert got["widths"] == [@fixture["geometry"]["eyes_only"], 41, 54]
  end

  test "the seeds, each slot's number, the idle looks, and when it moves" do
    got =
      run("""
      const f = #{Jason.encode!(Map.take(@fixture, ~w(capsules seeds hashes idle moves)))}
      console.log(JSON.stringify({
        seeds: f.seeds.map(c => P.seed(c.id)),
        hashes: f.hashes.map(c => P.hash(c.seed, c.k)),
        idle: f.idle.map(c => P.idleLooks(f.capsules[c.capsule], c.seed, c.from, c.to)),
        moves: f.moves.map(m => [P.movesUntil(f.capsules[m.capsule], m.t, m.reduced, m.seed), P.nextMove(f.capsules[m.capsule], m.t, m.reduced, m.seed)])
      }))
      """)

    assert got["seeds"] == Enum.map(@fixture["seeds"], & &1["seed"])
    assert got["hashes"] == Enum.map(@fixture["hashes"], & &1["hash"])
    assert close?(got["idle"], Enum.map(@fixture["idle"], & &1["looks"]))
    assert close?(got["moves"], Enum.map(@fixture["moves"], &[&1["moves_until"], &1["next_move"]]))
  end
end
