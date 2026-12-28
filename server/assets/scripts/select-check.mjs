// A selection across blocks on a to-do's page (assets/js/page_select.js), in headless Chrome
// with real keys and a real mouse (bin/web-select-check seeds it and says what it's for).
import {execFileSync} from "node:child_process"
import {join} from "node:path"
import {open, sleep} from "./chrome.mjs"

const s = JSON.parse(process.argv[2])
let failed = 0
const check = (what, ok, detail) => {
  console.log((ok ? "ok    " : "FAIL  ") + what + (ok ? "" : `\n      ${JSON.stringify(detail)}`))
  if (!ok) failed++
}

const page = await open({width: 1400, height: 900})
const origin = new URL(s.server).origin
await page.send("Browser.grantPermissions", {origin, permissions: ["clipboardReadWrite", "clipboardSanitizedWrite"]})
// The clipboard is only for the page that has the focus: a headless window counts as having it.
await page.send("Emulation.setFocusEmulationEnabled", {enabled: true})

async function until(expression, ms = 60_000) {
  const end = Date.now() + ms
  for (;;) {
    const value = await page.run(expression)
    if (value && !value.exceptionDetails) return value
    if (Date.now() > end) return value
    await sleep(50)
  }
}

async function go(task) {
  await page.goto("about:blank")
  await until(`location.href === "about:blank"`)
  await page.goto(`${s.server}/app/tasks/${task}`)
  await until(`!!document.querySelector("[data-phx-main].phx-connected .wx-page textarea.wx-page-text")`)
  await sleep(300)
}

// A key as the keyboard sends it: ⌘ is "Meta", ⇧ "Shift". `commands`: the editing the browser does with it.
const MODS = {Alt: 1, Control: 2, Meta: 4, Shift: 8}
const CODES = {Tab: 9, Enter: 13, ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40, Backspace: 8, Delete: 46, Escape: 27}
async function press(combo, commands = []) {
  const parts = combo.split("+")
  const key = parts.pop()
  const modifiers = parts.reduce((m, p) => m | MODS[p], 0)
  const printable = key.length === 1 && !(modifiers & (MODS.Meta | MODS.Control))
  const code = key.length === 1 ? "Key" + key.toUpperCase() : key
  const text = printable ? key : key === "Enter" ? "\r" : undefined
  const vk = CODES[key] ?? key.toUpperCase().charCodeAt(0)
  await page.send("Input.dispatchKeyEvent", {type: text ? "keyDown" : "rawKeyDown", key, code, modifiers, windowsVirtualKeyCode: vk, text, commands})
  await page.send("Input.dispatchKeyEvent", {type: "keyUp", key, code, modifiers, windowsVirtualKeyCode: vk})
  await sleep(60)
}

const mouse = (type, x, y, buttons = 1) =>
  page.send("Input.dispatchMouseEvent", {type, x, y, button: type === "mouseMoved" && !buttons ? "none" : "left", buttons, clickCount: type === "mouseMoved" ? 0 : 1})

// What's drawn as selected: the words marked over each field, and the blocks shaded.
const DRAWN = `({marks: [...document.querySelectorAll(".wx-range-mark")].map(m => m.textContent),
  blocks: [...document.querySelectorAll(".wx-in-range")].map(b => b.dataset.pageKind),
  page: document.activeElement === document.querySelector(".wx-page")})`
const clipboard = () => page.run(`navigator.clipboard.readText()`)
const stored = task => execFileSync(s.wx, ["page", "show", task, "--raw"], {env: {...process.env, WX_HOME: s.home}, encoding: "utf8"})
  .split("\n").filter(l => l.trim()).map(l => JSON.parse(l))
const subtasks = task => JSON.parse(execFileSync(s.wx, ["show", task, "--json"], {env: {...process.env, WX_HOME: s.home}, encoding: "utf8"})).subtasks || []
const caretIn = field => page.run(`(() => { const f = document.querySelector(${JSON.stringify(field)}); f.focus(); return true })()`)

try {
  await page.cookie(s.cookie, s.server)

  // ⌘A twice: the field's words, then the whole page. ⌘C copies it as Markdown; ⌘X cuts it.
  await go(s.all)
  await caretIn("textarea.wx-page-text")
  await press("Meta+a", ["selectAll"])
  const once = await page.run(`(() => { const f = document.activeElement; return {start: f.selectionStart, end: f.selectionEnd, length: f.value.length, marks: document.querySelectorAll(".wx-range-mark").length} })()`)
  check("⌘A once selects the block's words", once.start === 0 && once.end === once.length && once.marks === 0, once)
  await press("Meta+a")
  const twice = await page.run(DRAWN)
  check("⌘A twice selects the whole page", twice.page && twice.marks[0] === "Intro words" && twice.marks.at(-1) === "After text" && twice.blocks.includes("subtask") && twice.blocks.includes("divider"), twice)
  await page.shot(join(s.out, "web-select-all.png"))
  await page.run(`navigator.clipboard.writeText("")`)
  await press("Meta+c")
  await until(`navigator.clipboard.readText().then(t => t !== "")`, 10_000)
  const copied = await clipboard()
  check("⌘C copies the page as Markdown", copied === "Intro words\n\n[ ] Pack bags\n\n---\n\nAfter text", copied)
  await page.run(`navigator.clipboard.writeText("")`)
  await press("Meta+x")
  await until(`navigator.clipboard.readText().then(t => t !== "")`, 10_000)
  const cut = await clipboard()
  await until(`document.querySelectorAll(".wx-subtask").length === 0`, 10_000)
  const left = stored(s.all).filter(b => b.kind !== "text" || b.text !== "")
  check("⌘X copies it and deletes it all, the subtask's row too", cut === copied && left.length === 0 && subtasks(s.all).length === 0, {cut, left, subtasks: subtasks(s.all)})

  // Shift and the arrows carry the selection out of a field, across a subtask and a divider; Backspace deletes it as one.
  await go(s.keys)
  await page.run(`(() => { const f = document.querySelector("textarea.wx-page-text"); f.focus(); f.setSelectionRange(6, 6) })()`)
  for (let i = 0; i < 5; i++) await press("Shift+ArrowRight")
  const native = await page.run(`(() => { const f = document.activeElement; return f.value.slice(f.selectionStart, f.selectionEnd) })()`)
  check("Shift+→ inside a field selects its words", native === "words", native)
  await press("Shift+ArrowRight")
  await press("Shift+ArrowDown")
  await press("Shift+ArrowDown")
  for (let i = 0; i < 4; i++) await press("Shift+ArrowLeft")
  const across = await page.run(DRAWN)
  check("Shift+→ and ↓ at a field's end carry it across the blocks", across.page && JSON.stringify(across.marks) === JSON.stringify(["words", "Pack bags", "After "]) && across.blocks.join() === "subtask,divider", across)
  await page.shot(join(s.out, "web-select-keys.png"))
  await press("Backspace")
  await until(`document.querySelectorAll(".wx-subtask").length === 0`, 10_000)
  await sleep(300)
  const after = stored(s.keys)
  const focus = await page.run(`(() => { const f = document.activeElement; return {value: f.value, caret: f.selectionStart} })()`)
  check("Backspace deletes it all at once, the writing joined", after.length === 1 && after[0].text === "Intro text" && subtasks(s.keys).length === 0, after)
  check("the caret is where the selection began", focus.value === "Intro text" && focus.caret === 6, focus)

  // Dragging the mouse out of a field carries the selection on; typing replaces it.
  await go(s.mouse)
  const at = await page.run(`(() => {
    const t = [...document.querySelectorAll("textarea.wx-page-text")].filter(f => f.value)
    const a = t[0].getBoundingClientRect(), b = t.at(-1).getBoundingClientRect()
    return {x0: a.left + 8, y0: a.top + a.height / 2, x1: b.right - 4, y1: b.top + b.height / 2}
  })()`)
  await mouse("mouseMoved", at.x0, at.y0, 0)
  await mouse("mousePressed", at.x0, at.y0)
  for (let i = 1; i <= 10; i++) await mouse("mouseMoved", at.x0 + (at.x1 - at.x0) * i / 10, at.y0 + (at.y1 - at.y0) * i / 10)
  await mouse("mouseReleased", at.x1, at.y1)
  await sleep(100)
  const dragged = await page.run(DRAWN)
  check("a drag past a field's end selects into the blocks below", dragged.page && dragged.marks[0] === "Hello there" && dragged.marks.at(-1) === "Last line here" && dragged.blocks.join() === "subtask,link", dragged)
  await page.shot(join(s.out, "web-select-mouse.png"))
  await page.run(`navigator.clipboard.writeText("")`)
  await press("Meta+c")
  await until(`navigator.clipboard.readText().then(t => t !== "")`, 10_000)
  const dragCopy = await clipboard()
  check("⌘C copies what was dragged over", dragCopy === "Hello there\n\n[ ] Pack bags\nhttps://example.com/gate\n\nLast line here", dragCopy)
  await press("Z")
  await until(`document.querySelectorAll(".wx-page-link").length === 0`, 10_000)
  await sleep(300)
  const typed = stored(s.mouse)
  const field = await page.run(`(() => { const f = document.activeElement; return {value: f.value, caret: f.selectionStart} })()`)
  check("typing replaces it all: the rows go, the letter stays", typed.length === 1 && typed[0].text === "Z" && subtasks(s.mouse).length === 0, typed)
  check("the caret is after the letter", field.value === "Z" && field.caret === 1, field)

  // Tab in a list puts an item under the one above (fixtures/pages.json `keys`; page.js).
  await go(s.list)
  const list = () => page.run(`(() => {
    const f = document.activeElement, g = f.parentElement.querySelector(".wx-page-gutter")
    return {value: f.value, from: f.selectionStart, to: f.selectionEnd, marks: g ? [...g.children].map(li => li.textContent) : null,
      left: g ? [...g.children].map(li => Math.round(li.getBoundingClientRect().left - g.getBoundingClientRect().left)) : null}
  })()`)
  const same = (now, value, from, to = from) => now.value === value && now.from === from && now.to === to
  const put = (from, to = from) => page.run(`(() => { const f = document.querySelector(".wx-style-bullet textarea"); f.focus(); f.setSelectionRange(${from}, ${to}); return true })()`)
  await put(9)
  await press("Tab")
  let now = await list()
  check("Tab puts the caret's bullet under the one above", same(now, "Fruit\n\tApples\nPears", 10) && now.marks.join("") === "•◦•" && now.left.join() === "0,24,0", now)
  await press("Tab")
  now = await list()
  check("Tab again goes deeper", same(now, "Fruit\n\t\tApples\nPears", 11) && now.marks.join("") === "•▪\uFE0E•", now)
  await press("Shift+Tab")
  now = await list()
  check("Shift+Tab takes it back a level", same(now, "Fruit\n\tApples\nPears", 10), now)
  await put(13)
  await press("Enter")
  now = await list()
  check("Return makes the next one as deep", same(now, "Fruit\n\tApples\n\t\nPears", 15), now)
  await press("Enter")
  now = await list()
  check("Return on it while it's empty takes it a level up", same(now, "Fruit\n\tApples\n\nPears", 14), now)
  await press("x")
  await put(6)
  await sleep(60)
  now = await list()
  check("the caret goes to the words, not before the bullet", now.from === 7, now)
  await press("ArrowLeft")
  now = await list()
  check("← from the words goes to the line above", now.from === 5, now)
  await put(7)
  await press("Backspace")
  now = await list()
  check("Backspace at the words takes it a level up", same(now, "Fruit\nApples\nx\nPears", 6), now)
  await put(6, 14)
  await press("Tab")
  now = await list()
  check("Tab with several selected moves them all, still selected", same(now, "Fruit\n\tApples\n\tx\nPears", 7, 16), now)
  await page.shot(join(s.out, "web-list-levels.png"))
  await page.run(`document.activeElement.blur()`)
  await sleep(800)
  const levels = stored(s.list).filter(b => b.text)
  check("the levels are saved", levels.length === 1 && levels[0].text === "Fruit\n\tApples\n\tx\nPears", levels)
  // Backspace takes the last item's letter, then its line; Return after that is an item again.
  await go(s.joined)
  await put(5)
  for (let i = 0; i < 2; i++) { await press("Backspace"); await sleep(400) }
  await press("Enter")
  await press("x")
  await page.run(`document.activeElement.blur()`)
  await sleep(800)
  const joined = stored(s.joined).filter(b => b.text)
  check("Return after Backspace joined a line to a bullet makes a bullet", joined.length === 1 && joined[0].style === "bullet" && joined[0].text === "One\nx", joined)
  await go(s.long)
  const rows = await page.run(`(() => {
    const f = document.querySelector(".wx-style-number textarea"), li = [...f.parentElement.querySelectorAll(".wx-page-gutter li")].map(l => l.getBoundingClientRect())
    return {marks: [...f.parentElement.querySelectorAll(".wx-page-gutter li")].map(l => l.textContent), tall: li.map(r => Math.round(r.height)), field: f.getBoundingClientRect().height}
  })()`)
  check("numbers count within their level, each beside its line when one wraps", rows.marks.join() === "1.,1.,2.,2." && rows.tall[1] > rows.tall[0] && Math.abs(rows.tall.reduce((a, b) => a + b) + 4 - rows.field) <= 1, rows)
  await page.shot(join(s.out, "web-list-numbers.png"))
} finally {
  page.close()
}
process.exit(failed ? 1 : 0)
