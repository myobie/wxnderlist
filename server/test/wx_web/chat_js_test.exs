defmodule WxWeb.ChatJsTest do
  @moduledoc """
  The web's chat_bubbles.js and linked_text.js do as WxCore's ChatBubbles and LinkedText:
  fixtures/list_chat.json and fixtures/linked_text.json, run in node.
  """
  use ExUnit.Case, async: true

  @fixtures Path.expand("../../../fixtures", __DIR__)
  @bubbles @fixtures |> Path.join("list_chat.json") |> File.read!() |> Jason.decode!() |> Map.fetch!("bubbles")
  @linked @fixtures |> Path.join("linked_text.json") |> File.read!() |> Jason.decode!()

  defp run(module, script) do
    node = System.find_executable("node") || flunk("node is needed for the web's JS (bin/setup-mac installs it)")
    url = "file://" <> Path.expand("../../assets/js/#{module}", __DIR__)
    {out, 0} = System.cmd(node, ["--input-type=module", "-e", "import * as M from #{Jason.encode!(url)}\n" <> script], env: [{"NODE_NO_WARNINGS", "1"}])
    Jason.decode!(out)
  end

  defp each(key, body), do: run("linked_text.js", "const f = #{Jason.encode!(@linked)}\nconsole.log(JSON.stringify(f.#{key}.map(c => { #{body} })))")

  test "bubbles: corners and the widest" do
    got = run("chat_bubbles.js", """
    const f = #{Jason.encode!(@bubbles)}
    const list = c => [c.nearTop, c.nearBottom, c.farTop, c.farBottom]
    console.log(JSON.stringify({corners: f.corners.map(c => list(M.corners(c.width, c.above, c.below))), widths: f.max_width.map(([chat]) => [chat, M.maxWidth(chat)])}))
    """)

    assert got["corners"] == Enum.map(@bubbles["corners"], & &1["corners"])
    assert got["widths"] == @bubbles["max_width"]
  end

  test "what's sent shows by its titles, and is sent the same again" do
    got = each("sent", "const t = new M.LinkedText(c.sent); return [t.text, t.links.length, t.markdown]")
    assert got == Enum.map(@linked["sent"], &[&1["shown"], &1["links"], &1["sent"]])
  end

  test "links keep their place as the text changes" do
    got = each("edits", "const t = new M.LinkedText(c.sent); t.edit(c.to, c.caret); return t.markdown")
    assert got == Enum.map(@linked["edits"], & &1["after"])
  end

  test "pasted addresses become titles" do
    got = each("pasted", "const t = new M.LinkedText(); t.edit(c.text, c.caret); const caret = t.titleLinks(f.titles, c.caret); return [t.text, t.markdown, caret]")
    assert got == Enum.map(@linked["pasted"], &[&1["shown"], &1["after"], &1["caret_after"]])
  end

  test "a picked to-do takes the place of what was typed" do
    got = each("put", ~s|const t = new M.LinkedText(c.sent); const caret = t.put("0193f2a0-0000-7000-8000-000000000001", c.title, c.start, c.end); return [t.markdown, caret]|)
    assert got == Enum.map(@linked["put"], &[&1["after"], &1["caret"]])
  end

  test "this server's own address of a to-do is a link to it too, another's isn't" do
    id = "0193f2a0-0000-7000-8000-000000000001"

    got = run("linked_text.js", """
    const of = text => { const t = new M.LinkedText(); t.edit(text, 0); t.titleLinks(#{Jason.encode!(@linked["titles"])}, 0, "https://lists.example.com"); return t.text }
    console.log(JSON.stringify(["https://lists.example.com/app/tasks/#{id}.", "https://lists.example.com/app/lists/x?task=#{id}", "https://example.com/app/tasks/#{id}"].map(of)))
    """)

    assert got == ["Buy firewood.", "Buy firewood", "https://example.com/app/tasks/#{id}"]
  end
end
