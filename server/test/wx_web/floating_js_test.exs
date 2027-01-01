defmodule WxWeb.FloatingJsTest do
  @moduledoc """
  The web's floating.js places and moves a list's chat as WxCore's FloatingChat: fixtures/floating_chat.json, run in
  node. The web has no finger pulling the chat open or shut, no small card while a to-do is added and no window of its
  own, so those groups are only for the apps. The look is app.css's, and the count `WxWeb.ChatView`'s.
  """
  use ExUnit.Case, async: true

  @cases Path.expand("../../../fixtures/floating_chat.json", __DIR__) |> File.read!() |> Jason.decode!()
  @phone_only ~w(pad_preview_width pad_card phone_handle hold drag opens handle folds)

  # What's wrong with a group's cases: the script gives [words, got, wanted] for each, and a number may be 0.00001 off.
  defp wrong(script) do
    node = System.find_executable("node") || flunk("node is needed for the web's JS (bin/setup-mac installs it)")
    url = "file://" <> Path.expand("../../assets/js/floating.js", __DIR__)

    script = """
    import * as M from #{Jason.encode!(url)}
    import {readFileSync} from "node:fs"
    const f = JSON.parse(readFileSync(#{Jason.encode!(Path.expand("../../../fixtures/floating_chat.json", __DIR__))}))
    const camel = o => Object.fromEntries(Object.entries(o).map(([k, v]) => [k.replace(/_(.)/g, (_, c) => c.toUpperCase()), v]))
    const box = ([x, y, width, height, top, bottom]) => ({x, y, width, height, top, bottom}), list = b => [b.x, b.y, b.width, b.height, b.top, b.bottom]
    const sizes = c => c.layout === "mac" ? M.MAC : M.PHONE
    const same = (a, b) => Array.isArray(b) ? a.length === b.length && b.every((n, i) => same(a[i], n)) : typeof b === "number" && typeof a === "number" ? Math.abs(a - b) <= 0.00001 : a === b
    const all = []
    #{script}
    console.log(JSON.stringify({checked: all.length, wrong: all.filter(([, got, wanted]) => !same(got, wanted))}))
    """

    {out, 0} = System.cmd(node, ["--input-type=module", "-e", script], env: [{"NODE_NO_WARNINGS", "1"}])
    %{"checked" => checked, "wrong" => wrong} = Jason.decode!(out)
    assert checked > 0
    wrong
  end

  test "every group is checked here, by the page's own tests, or is only the apps'" do
    here = ~w(sizes mac_preview_width mac_card mac_tall mac_set phone_card phone_preview shape face parts step paces spring)
    assert Enum.sort(Map.keys(@cases)) == Enum.sort(~w(comment constants look count button_width pull) ++ here ++ @phone_only)
  end

  test "how big things are, and how fast" do
    assert [] == wrong("""
           for (const [name, own] of [["mac", M.MAC], ["phone", M.PHONE]]) {
             const wanted = camel(f.sizes[name])
             for (const key of new Set([...Object.keys(wanted), ...Object.keys(own)])) all.push([`${name} ${key}`, own[key], wanted[key]])
             for (const [key, pace] of Object.entries(M.PACES[name])) all.push([`${name} ${key}`, pace, f.paces[name][key]])
           }
           """)
  end

  test "where a wide window's card and its new message are" do
    assert [] == wrong("""
           for (const c of f.mac_preview_width.cases) all.push([c.name, M.macPreviewWidth(c.words, c.count, c.room), c.width])
           for (const c of f.mac_card.cases) all.push([c.name, list(M.macCard(c)), c.box])
           for (const c of f.mac_tall.cases) all.push([c.name, M.macTall(c.content, c.bare, c.set), c.tall])
           for (const c of f.mac_set.cases) all.push([c.name, M.macSet(c.height, c.most), c.set])
           """)
  end

  # (The web's isn't pulled tall.)
  test "where a phone's card and its new message are" do
    assert [] == wrong("""
           for (const c of f.phone_card.cases) if (c.tall === 0) all.push([c.name, list(M.phoneCard({...c, box: c.box_height})), c.box])
           for (const c of f.phone_handle.cases) all.push([c.name, M.phoneMost(c.height, c.top), c.most])
           for (const c of f.phone_preview.cases) all.push([c.width, list(M.phonePreview(c.width, c.top)), c.box])
           """)
  end

  test "what's between them" do
    assert [] == wrong("""
           for (const c of f.shape.cases) for (const [open, v, is] of c.mixes) all.push([[c.name, open, v], list(M.shape(box(c.button), box(c.preview), box(c.card), open, v)), is])
           for (const c of f.face.cases) for (const [open, v, is] of c.mixes) {
             const at = M.face(c.index, c, open, v, sizes(c))
             all.push([[c.layout, c.index, open, v], [at.x, at.y, at.size, at.opacity], is])
           }
           for (const c of f.parts.cases) {
             const p = M.parts(c.open, c.preview, c.preview_floats)
             all.push([[c.open, c.preview], [p.icon, p.words, p.chat, p.controls, p.lift, p.chatY], c.parts])
           }
           for (const c of f.step.cases) all.push([c.at, M.step(c.from, c.to, c.at), c.is])
           """)
  end

  # (A spring may rest a frame earlier or later.)
  test "how it moves, also turned round on its way" do
    assert [] == wrong("""
           const pace = name => { const [who, what] = name.split(" "); return f.paces[who][what] }
           for (const c of f.spring.cases) {
             const s = new M.Spring(c.from, pace(c.turns[0].pace)), last = c.turns.at(-1)
             s.speed = c.speed ?? 0
             let rested = null
             for (let frame = 0; frame <= c.rests + 2; frame++) {
               for (const t of c.turns) if (t.frame === frame) { s.target = t.target; s.pace = pace(t.pace) }
               const wanted = c.frames.find(([at]) => at === frame)
               if (wanted) all.push([[c.name, frame], [s.value, s.speed], wanted.slice(1)])
               if (s.rests && rested === null && last.frame <= frame) rested = frame
               s.move(1 / c.fps)
             }
             all.push([[c.name, "rests", rested], rested !== null && Math.abs(rested - c.rests) <= 1, true], [c.name, s.value, last.target])
           }
           """)
  end
end
