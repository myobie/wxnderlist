// The web app on a phone, in headless Chrome with a finger (bin/web-phone-check seeds it and says
// what it's for): what's on the screen, where Back goes, what fits and what can be tapped.
import {execFileSync} from "node:child_process"
import {join} from "node:path"
import {open, sleep} from "./chrome.mjs"

const s = JSON.parse(process.argv[2])
const list = `/app/lists/${s.list}`
let failed = 0
const check = (what, ok, detail) => {
  console.log((ok ? "ok    " : "FAIL  ") + what + (ok ? "" : `\n      ${JSON.stringify(detail)}`))
  if (!ok) failed++
}
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b)

const page = await open({width: 393, height: 700, touch: true, scale: 2})

// Runs `expression` until it's true (a page that loads, a patch that arrives): what it last was.
// A minute, for a busy Mac; what's right takes a moment.
async function until(expression, ms = 60_000) {
  const end = Date.now() + ms
  for (;;) {
    const value = await page.run(expression)
    if (value && !value.exceptionDetails) return value
    if (Date.now() > end) return value
    await sleep(50)
  }
}
const ready = () => until(`document.readyState === "complete" && (!document.querySelector("[data-phx-main]") || !!document.querySelector("[data-phx-main].phx-connected")) && document.styleSheets.length > 0`)
async function go(path) {
  // A page of its own: the same address again would only move the one that's open.
  await page.goto("about:blank")
  await until(`location.href === "about:blank"`)
  await page.goto(s.server + path)
  await until(`location.href !== "about:blank"`)
  if (!await ready()) throw new Error(`${path} didn't load`)
}
const place = selector => page.run(`(() => {
  const el = document.querySelector(${JSON.stringify(selector)})
  if (!el) return null
  el.scrollIntoView({block: "nearest"})
  const r = el.getBoundingClientRect()
  return {x: r.left + r.width / 2, y: r.top + r.height / 2}
})()`)
async function tap(selector) {
  // Where it stays: a list that still scrolls would move it from under the finger.
  let at = await place(selector), before
  do { before = at; await sleep(100); at = await place(selector) } while (!same(at, before))
  if (!at) throw new Error(`nothing to tap at ${selector}`)
  await page.send("Input.synthesizeTapGesture", {...at, gestureSourceType: "touch"})
}
// Which of the three is drawn, left to right, and the address without the server.
const drawn = `["wx-sidebar", "wx-main", "wx-detail"].filter(c => document.querySelector("." + c)?.offsetParent !== null && document.querySelector("." + c)?.checkVisibility())`
const screen = () => page.run(drawn)
const at = () => page.run("location.pathname + location.search")
const shows = async (what, columns, path) => {
  await until(`JSON.stringify(${drawn}) === ${JSON.stringify(JSON.stringify(columns))} && location.pathname + location.search === ${JSON.stringify(path)}`)
  const now = [await screen(), await at()]
  check(what, same(now, [columns, path]), now)
}

// What's drawn past the sides, or scrolls sideways (what its own box cuts off, like a long title, is neither).
const PAST = `(() => {
  const wide = innerWidth
  const cut = e => { for (let p = e.parentElement; p; p = p.parentElement) if (["hidden", "clip"].includes(getComputedStyle(p).overflowX) && p.getBoundingClientRect().right <= wide + 1) return true }
  const past = [...document.querySelectorAll("body *")].filter(e => {
    if (!e.checkVisibility({contentVisibilityAuto: true, visibilityProperty: true})) return false
    const r = e.getBoundingClientRect()
    if (r.width <= 1 || r.height <= 1) return false
    if (["auto", "scroll"].includes(getComputedStyle(e).overflowX) && e.tagName !== "TEXTAREA" && e.scrollWidth > e.clientWidth + 1) return true
    return (r.right > wide + 1 || r.left < -1) && !cut(e)
  }).map(e => e.tagName + "." + (e.className.baseVal ?? e.className) + "#" + e.id)
  return {page: document.documentElement.scrollWidth - wide, past: past.slice(0, 5)}
})()`
const fits = async what => {
  const r = await page.run(PAST)
  check(`${what}: nothing past the sides`, r?.page <= 0 && r.past.length === 0, r)
}

// Things to tap: 21 over and under the middle is still them (44 in all), and 20 beside it (the chat's two are 42 apart, so 21 is where the
// next one starts), and fields whose letters Safari doesn't zoom to.
// `inside`: only a menu's (what's half under it isn't there to tap).
const TAPS = inside => `(() => {
  const small = [], fields = []
  for (const e of document.querySelector(${JSON.stringify(inside)}).querySelectorAll("button, a, summary, select, input, textarea")) {
    if (!e.checkVisibility({contentVisibilityAuto: true, visibilityProperty: true, opacityProperty: true}) || e.disabled) continue
    const name = e.tagName + "." + (e.className.baseVal ?? e.className) + "#" + e.id + " " + (e.getAttribute("aria-label") || e.textContent).trim().slice(0, 24)
    if (e.matches("textarea, select, input:not([type=checkbox], [type=radio], [type=file], [type=hidden])") && parseFloat(getComputedStyle(e).fontSize) < 16) fields.push(name)
    // Words in a sentence (a tag in a title, a link in a comment), and the writing itself, are as tall as their line.
    if (e.matches(".wx-tag, .wx-comment-text a, textarea, input:not([type=checkbox])") || e.closest(".wx-file-input")) continue
    // A box in a label is as big as the label.
    const r = (e.type === "checkbox" && e.closest("label") || e).getBoundingClientRect()
    if (r.width < 2 || r.top < 0 || r.bottom > innerHeight) continue
    // Half scrolled out, under the to-do's title or bar.
    const scroller = !e.closest(".wx-detail-sticky") && e.closest(".wx-card-body")
    if (scroller && (r.top < scroller.querySelector(".wx-detail-sticky").getBoundingClientRect().bottom || r.bottom > scroller.getBoundingClientRect().bottom)) continue
    const x = r.left + r.width / 2, y = r.top + r.height / 2
    const there = document.elementFromPoint(x, y)
    const hit = n => n && (e.contains(n) || n.contains(e) && n.tagName === "LABEL" || n.closest("label")?.contains(e))
    // Under something that's on top (a bar, a menu): not there to tap.
    if (!hit(there)) continue
    const reach = (dx, dy) => hit(document.elementFromPoint(Math.min(innerWidth - 1, Math.max(0, x + dx)), Math.min(innerHeight - 1, Math.max(0, y + dy))))
    if (![[0, -21], [0, 21], [-20, 0], [20, 0]].every(d => reach(...d))) small.push(name + " " + Math.round(r.width) + "x" + Math.round(r.height))
  }
  return {small, fields}
})()`
const tappable = async (what, inside = "body") => {
  // Not while the progress bar (topbar.js, its canvas 15 tall) is over the top.
  await until(`![...document.querySelectorAll("body > canvas")].some(c => c.checkVisibility())`)
  const r = await page.run(TAPS(inside))
  check(`${what}: things to tap are 44, fields don't zoom`, r && same(r, {small: [], fields: []}), r)
}
const inWindow = selector => page.run(`(() => {
  const e = document.querySelector(${JSON.stringify(selector)})
  if (!e?.checkVisibility({contentVisibilityAuto: true})) return null
  const r = e.getBoundingClientRect()
  return r.left >= -1 && r.top >= -1 && r.right <= innerWidth + 1 && r.bottom <= innerHeight + 1
})()`)
const opens = async (what, button, menu) => {
  await tap(button)
  await until(`document.querySelector(${JSON.stringify(menu)})?.checkVisibility({contentVisibilityAuto: true})`)
  await sleep(150)
  // (The chat grows out of its button: whole, and to be tapped, once it rests.)
  await until(`!document.querySelector(".wx-float.wx-shows") || document.querySelector(".wx-float .wx-rests")`)
  const ok = await inWindow(menu)
  check(`${what}: opens, all of it on the screen`, ok === true, ok)
  await fits(what)
  await tappable(what, menu)
}

const LISTS = ["wx-sidebar"], LIST = ["wx-main"], TODO = ["wx-detail"]

try {
  await page.cookie(s.cookie, s.server)

  // One thing at a time, by tapping; Back, and the browser's back.
  await go("/app")
  await shows("/app shows the lists", LISTS, "/app")
  await tappable("the lists")
  await tap(`#nav-${s.list}`)
  await shows("a tap on a list shows the list", LIST, list)
  await tappable("a list")
  const row = `#t-${s.task}`
  await page.run(`document.querySelector(".wx-main").scrollTop = 120`)
  await tap(`${row} .wx-task-title`)
  await shows("a tap on a to-do shows the to-do", TODO, `${list}?task=${s.task}`)
  await tappable("a to-do")
  await tap("#back-to-list")
  await shows("Back goes to the list", LIST, list)
  const scrolled = await page.run(`document.querySelector(".wx-main").scrollTop`)
  check("the list is where it was", Math.abs(scrolled - 120) < 60 && scrolled > 0, scrolled)
  await page.run("history.back()")
  await shows("the browser's back goes on to the lists (Back left nothing behind)", LISTS, "/app")
  await page.run("history.forward()")
  await shows("and forward to the list", LIST, list)
  await tap("#back-to-lists")
  await shows("Back goes to the lists", LISTS, "/app")

  // A link opens what it names, and Back goes up from there.
  await go(`/app/tasks/${s.task}`)
  await shows("a to-do's link shows the to-do", TODO, `${list}?task=${s.task}`)
  await page.send("Page.reload")
  await sleep(300)
  await ready()
  await shows("a reload shows the same", TODO, `${list}?task=${s.task}`)
  await tap("#back-to-list")
  await shows("Back goes to its list", LIST, list)
  await tap("#back-to-lists")
  await shows("then to the lists", LISTS, "/app")
  await go(`/app/smart/starred?task=${s.task}`)
  await tap("#back-to-list")
  await shows("from a smart list's to-do, back to the smart list", LIST, "/app/smart/starred")
  await go(`/app?q=van`)
  await shows("a search shows its results", LIST, "/app?q=van")

  // Another device's changes, while the list is open: what a fresh load has.
  const device = (...args) => execFileSync(s.wx, [...args, "-p", "ben"], {env: {...process.env, WX_HOME: s.home}, stdio: "pipe", timeout: 60_000})
  const TEXT = `document.querySelector("#wx-app").dataset.screen + "\\n" + document.querySelector("#wx-app").innerText`
  await go(list)
  await sleep(500)
  device("add", s.title, "Label the cables", "--star")
  device("done", s.task)
  await until(`document.querySelector("#rows").innerText.includes("Label the cables") && !document.querySelector("#t-${s.task}")`)
  // A ticked to-do folds away before it goes.
  await until(`!document.querySelector(".wx-finishing")`)
  await sleep(500)
  const live = await page.run(TEXT)
  await go(list)
  await sleep(500)
  const fresh = await page.run(TEXT)
  check("a change from another device shows as a fresh load has it", live === fresh && live.includes("Label the cables") && !live.includes("Compare three quotes"), {live, fresh})
  device("done", s.task, "--undo")

  // Menus and sheets.
  await go(list)
  await opens("the list's menu", ".wx-header-actions .wx-more summary", ".wx-header-actions .wx-menu")
  await go(list)
  await opens("Group by", "#group-by summary", "#group-by .wx-menu")
  await go(list)
  await opens("the add menu", ".wx-add-menu-button", "#add-menu")
  await go(list)
  // (Where the list has a chat, the people are its button, and sharing is in the ⋯.)
  const chat = await page.run(`!!document.querySelector(".wx-chat-button")`)
  if (chat) {
    await opens("the chat", ".wx-chat-button", "#chat-card")
    await shows("it's over the list, and in the address", LIST, `${list}?chat=1`)
    await page.run("history.back()")
    check("the browser's back closes it", await until(`!document.querySelector(".wx-float.wx-shows") && !location.search`))
    await tap(".wx-header-actions .wx-more summary")
  }
  await opens("sharing", chat ? "#menu-share" : ".wx-share", "dialog.wx-share-sheet")
  // Over the sheet and over the dimmed page beside it.
  for (const y of [650, 150]) await page.send("Input.synthesizeScrollGesture", {x: 190, y, yDistance: -140, gestureSourceType: "touch"})
  const moved = await page.run(`document.querySelector(".wx-main").scrollTop + scrollY`)
  check("the list behind a sheet doesn't scroll", moved === 0, moved)
  await go("/app")
  await opens("activity", ".wx-bell", "#activity")
  await go("/app")
  await opens("a folder's menu", ".wx-folder-more summary", ".wx-folder-more .wx-menu")
  await go("/app")
  await opens("New List", ".wx-new-button", ".wx-new-pop")
  await go("/app")
  await opens("search", ".wx-key-button", ".wx-command-bar")
  await tap(".wx-cmd-close")
  check("Cancel closes it", await until(`!document.querySelector(".wx-command-bar")`))

  const todo = `${list}?task=${s.task}`
  for (const [what, button, menu] of [["When", "#when-chip summary", "#when-menu"], ["Who", "#who-chip summary", ".wx-who-menu"],
      ["the to-do's +", ".wx-plus summary", ".wx-plus-menu"], ["the to-do's menu", ".wx-card-foot .wx-more summary", ".wx-card-foot .wx-more .wx-menu"],
      ["a subtask's ⋯", ".wx-subtask .wx-page-more", ".wx-subtask .wx-page-menu"]]) {
    await go(todo)
    await opens(what, button, menu)
    // Drawn over everything (the top layer): inside the to-do's scroller Safari would cut them off.
    if (["When", "Who", "a subtask's ⋯"].includes(what)) {
      const top = await page.run(`document.querySelector(${JSON.stringify(menu)}).matches(":popover-open")`)
      check(`${what}: over everything`, top === true, top)
    }
    if (what === "When") {
      await page.send("Input.synthesizeTapGesture", {x: 190, y: 30, gestureSourceType: "touch"})
      check("a tap beside When closes it", await until(`!document.querySelector("#when-chip").open`))
      await shows("and nothing under it is tapped", TODO, todo)
      await tap(button)
      await tap(".wx-when-day[aria-pressed=false]:not(.wx-when-out)")
      check("a day picked sets it, and the sheet stays", await until(`document.querySelector("#when-menu").matches(":popover-open") && !!document.querySelector(".wx-when-due")`))
    }
  }
  await go(todo)
  await tap("#latest-comment")
  await until(`document.querySelector("#detail-card").dataset.comments === "seen"`)
  await page.run(`new Promise(done => {
    const s = document.querySelector("#detail-scroll")
    let last = -1
    const still = () => { if (s.scrollTop === last) done(); else { last = s.scrollTop; setTimeout(still, 150) } }
    still()
  })`)
  await tappable("the comments")
  // As tall as the keyboard leaves, and back.
  const seen = `(() => { const c = document.querySelector(".wx-comment:last-child").getBoundingClientRect(), s = document.querySelector("#detail-scroll").getBoundingClientRect(); return c.top >= s.top && c.bottom <= s.bottom + 1 })()`
  for (const h of [380, 700, 380, 700, 380, 700]) {
    await page.size(393, h)
    check(`the last comment stays in view, ${h} tall`, await until(`innerHeight === ${h} && ${seen}`))
  }
  await opens("a comment's ⋯", ".wx-comment:last-child .wx-page-more", ".wx-comment:last-child .wx-page-menu")

  // Every main screen, on phones from the smallest to a large one, and an iPad's window at half.
  const pages = [["the lists", "/app", LISTS], ["a list", list, LIST], ["the Inbox", `/app/lists/${s.inbox}`, LIST], ["an invitation", `/app/lists/${s.invited}`, LIST],
    ["Starred", "/app/smart/starred", LIST], ["a to-do", todo, TODO]]
  const others = [["Settings", "/app/settings"], ...["account", "devices", "notifications", "general", "smart-lists", "appearance", "calendar", "import", "blocked"].map(name => [`Settings, ${name}`, `/app/settings/${name}`]),
    ["Agents", "/app/settings/agents"], ["Add an agent", "/app/settings/agents/new"], ["an agent", `/app/settings/agents/${s.agent}`], ["an invite link", s.join]]
  for (const [w, h] of [[320, 568], [393, 700], [440, 800], [678, 900], [844, 390]]) {
    await page.size(w, h)
    for (const [what, path, columns] of pages) {
      await go(path)
      await shows(`${w} wide, ${what}: alone`, columns, path)
      const full = await page.run(`document.querySelector(".${columns[0]}").getBoundingClientRect().width`)
      check(`${w} wide, ${what}: as wide as the screen`, full === w, full)
      await fits(`${w} wide, ${what}`)
      if (w === 393) await page.shot(join(s.out, `web-phone-${what.replaceAll(" ", "-")}.png`))
    }
    for (const [what, path] of others) {
      await go(path)
      await fits(`${w} wide, ${what}`)
      if (w === 393) await tappable(what)
    }
  }
  await page.size(393, 700)
  const alone = async (what, shown, hidden) => check(what, await until(`!!document.querySelector("${shown}")?.offsetParent && !document.querySelector("${hidden}")?.offsetParent`))
  await go("/app/settings")
  await alone("Settings is the list of its sections", ".wx-sections-nav", ".wx-section")
  await tap("#nav-account")
  await alone("a section opens instead of the list", "#section-account", ".wx-sections-nav")
  await tap("#back-to-settings")
  await alone("and back to the list", ".wx-sections-nav", ".wx-section")
  await tap("#nav-agents")
  await alone("another section", "#agents-list", ".wx-sections-nav")
  await tap(`#nav-agent-${s.agent}`)
  await alone("an agent opens instead of the agents", "#agents-detail", "#agents-list")
  await tap("#back-to-section")
  await alone("and back to the agents", "#agents-list", "#agents-detail")
  await page.run("history.back()")
  await alone("the browser's back goes back too", "#agents-detail", "#agents-list")
  await tap("#close-settings")
  check("closing Settings shows the lists", await until(`!document.querySelector("#settings") && !!document.querySelector("#sidebar")?.offsetParent && location.pathname === "/app"`))

  // Between a phone and a window with room for three: the to-do takes the lists' place.
  for (const [w, h] of [[740, 1000], [820, 1100]]) {
    await page.size(w, h)
    await go(list)
    await shows(`${w} wide: the lists and the list`, ["wx-sidebar", "wx-main"], list)
    await fits(`${w} wide, a list`)
    await go(todo)
    await shows(`${w} wide: the list and the to-do`, ["wx-main", "wx-detail"], todo)
    await fits(`${w} wide, a to-do`)
    await tap("#back-to-list")
    await shows(`${w} wide: Back brings the lists again`, ["wx-sidebar", "wx-main"], list)
  }
  await page.size(1400, 850)
  await go(todo)
  await shows("a wide window has all three", ["wx-sidebar", "wx-main", "wx-detail"], todo)
  const extra = await page.run(`[...document.querySelectorAll(".wx-back, .wx-phone-only")].filter(e => e.checkVisibility()).length`)
  check("and no Back", extra === 0, extra)

  // Signed out.
  await page.send("Network.clearBrowserCookies")
  for (const w of [320, 393]) {
    await page.size(w, 568)
    await go("/sign_in")
    await fits(`${w} wide, sign-in`)
    await tappable(`${w} wide, sign-in`)
  }
} catch (error) {
  check("the check ran to its end", false, String(error.stack || error))
} finally {
  page.close()
}
console.log(`screenshots in ${s.out}`)
process.exit(failed ? 1 : 0)
