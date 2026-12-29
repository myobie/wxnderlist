// Lists open side by side (app.css, "Lists side by side"): the pages glide to their new places when
// one opens or closes, and come into view when they're past the edge.
import {PHONE} from "./phone"

const MOVE = {duration: 480, easing: "cubic-bezier(.3, .8, .25, 1)"}
const places = el => (el.dataset.places || "").split(",")
const pageOf = (pages, place) => pages.querySelector(`:scope > [data-place="${CSS.escape(place)}"]`)
const adding = page => page?.querySelector("form.wx-add input[name=title]")

// What the page looked like before the change that's about to be drawn.
let before = null

const pagesOf = el => [...el.children].filter(c => c.matches(".wx-main, .wx-detail"))
const nameOf = page => page.matches(".wx-detail") ? "detail" : page.dataset.place

// LiveView is about to change an element (app.js): when that's which lists are open, remember where they are.
export function pagesWillChange(from, to) {
  if (from.id !== "pages") return
  const was = places(from), will = places(to)
  if (from.dataset.places === to.dataset.places && from.dataset.at === to.dataset.at) return
  before = {was, several: was.length > 1, rects: new Map(), leaving: []}
  // The first list closed: what was beside it is drawn in its place, as it was.
  if (was[0] !== will[0] && was.indexOf(will[0]) > 0) {
    const page = pageOf(from, will[0])
    if (page) before.first = {scroll: page.scrollTop, adding: adding(page)?.value ?? ""}
  }
  // No motion without a page that stays, on a phone, or when one list only gets details.
  const stays = was.some(p => will.includes(p))
  if (!stays || (was.length < 2 && will.length < 2) || matchMedia(PHONE).matches || matchMedia("(prefers-reduced-motion: reduce)").matches) {
    before.still = true
    return
  }
  for (const page of pagesOf(from)) {
    const rect = page.getBoundingClientRect(), name = nameOf(page)
    if (!rect.width) continue
    before.rects.set(name, rect)
    if (name === "detail" ? to.dataset.at === undefined : !will.includes(name)) before.leaving.push(picture(page, rect))
  }
}

// A page that closes, as it looked: it can't be used, and nothing finds it by its id.
function picture(page, rect) {
  const copy = page.cloneNode(true)
  for (const el of [copy, ...copy.querySelectorAll("*")]) {
    for (const {name} of [...el.attributes]) if (name === "id" || name === "for" || name.startsWith("phx-") || name.startsWith("data-phx")) el.removeAttribute(name)
  }
  copy.inert = true
  copy.setAttribute("aria-hidden", "true")
  Object.assign(copy.style, {position: "fixed", left: `${rect.left}px`, top: `${rect.top}px`, width: `${rect.width}px`, height: `${rect.height}px`, margin: 0, borderRadius: getComputedStyle(page).borderRadius})
  return {copy, scroll: page.scrollTop}
}

// How wide the lists are, and the open to-do, in a room this wide (WxCore's OpenListsLayout): all as
// wide as each other while they fit, else as many whole ones as fit and a bit of the next.
// (JOINT: between a list and its open to-do.)
const GAP = 16, JOINT = 2, LIST = 280, EDGE = 32, DETAIL = [300, 520]
export function widths(width, count, open) {
  const details = open ? 1 : 0, least = open ? DETAIL[0] : 0
  const room = (n, peek) => width - GAP * (n + 1) - JOINT * details - peek
  const fits = (n, peek) => room(n, peek) >= n * LIST + least
  let shown = count, peek = 0
  if (!fits(count, 0)) {
    peek = EDGE
    while (shown > 1 && !fits(shown, peek)) shown--
    if (open && !fits(shown, peek)) peek = 0
  }
  // No room beside the list: the to-do has nearly all of it, and the list's edge shows.
  if (open && !fits(shown, peek)) return {list: Math.max(0, width - 2 * GAP), detail: Math.max(0, width - GAP - JOINT - EDGE)}
  const detail = open ? Math.min(DETAIL[1], Math.max(DETAIL[0], Math.round(room(shown, peek) / (shown + 1)))) : 0
  return {list: Math.max(0, Math.floor((room(shown, peek) - detail) / shown)), detail}
}

export const Pages = {
  mounted() {
    this.size()
    this.sizes = new ResizeObserver(() => this.size())
    this.sizes.observe(document.documentElement)
    this.reveal(this.wanted())
    // A list that's partly past the edge comes in once a click in it is over.
    this.el.addEventListener("click", e => {
      const page = e.target.closest?.(".wx-main, .wx-detail")
      if (page?.parentElement === this.el) this.reveal([page], "smooth")
    })
    // Scrolled away, the list in use is one you see (not while a to-do is open, or something's being typed there).
    this.el.addEventListener("scroll", () => {
      clearTimeout(this.rested)
      this.rested = setTimeout(() => this.useOneInView(), 150)
    })
    // The list used last is the one keys and ⌘K are for.
    this.use = e => {
      const page = e.target.closest?.("[data-place]")
      if (!this.el.dataset.lists || !page || page.parentElement !== this.el || page.dataset.place === this.el.dataset.active) return
      this.pushEvent("use_list", {place: page.dataset.place})
    }
    this.el.addEventListener("pointerdown", this.use)
    this.el.addEventListener("focusin", this.use)
  },
  destroyed() {
    this.sizes.disconnect()
    clearTimeout(this.rested)
  },
  size() {
    const several = Number(this.el.dataset.lists) || 0
    if (!several) return
    const width = this.el.clientWidth
    this.el.style.setProperty("--list", `${widths(width, several, this.el.dataset.at !== undefined).list}px`)
    // (Known before a to-do opens: its fields measure themselves as they're drawn.)
    this.el.style.setProperty("--detail", `${widths(width, several, true).detail}px`)
  },
  // The open to-do with its list, else the list in use.
  wanted() {
    const at = this.el.dataset.at, lists = places(this.el)
    const list = pageOf(this.el, at === undefined ? this.el.dataset.active : lists[at])
    return [list, at === undefined ? null : this.el.querySelector(":scope > .wx-detail")].filter(Boolean)
  },
  // Scrolls no further than it takes for these to be whole; if they can't all be, the last one is.
  reveal(pages, behavior = "instant") {
    if (!this.el.dataset.lists || !pages.length || matchMedia(PHONE).matches) return
    const from = pages[0].offsetLeft - this.el.offsetLeft - GAP, last = pages.at(-1)
    const to = last.offsetLeft - this.el.offsetLeft + last.offsetWidth + GAP, room = this.el.clientWidth, at = this.el.scrollLeft
    if (from >= at - 1 && to <= at + room + 1) return
    if (matchMedia("(prefers-reduced-motion: reduce)").matches) behavior = "instant"
    if (from < at || to - from > room) return this.el.scrollTo({left: to - from > room ? to - room : from, behavior})
    // On to the first place it rests where all of them show.
    const stops = pagesOf(this.el).map(p => p.offsetLeft - this.el.offsetLeft - GAP).filter(x => x + room >= to - 1).sort((a, b) => a - b)
    this.el.scrollTo({left: stops[0] ?? from, behavior})
  },
  useOneInView() {
    const {lists, at, active} = this.el.dataset, page = lists && active && pageOf(this.el, active)
    if (!page || at !== undefined || page.contains(document.activeElement)) return
    const room = this.el.getBoundingClientRect()
    const whole = p => { const r = p.getBoundingClientRect(); return r.left >= room.left - 1 && r.right <= room.right + 1 }
    if (whole(page)) return
    const next = pagesOf(this.el).find(whole)
    if (next?.dataset.place) this.pushEvent("use_list", {place: next.dataset.place})
  },
  updated() {
    const was = before
    before = null
    if (!was) return
    this.size()
    this.reveal(this.wanted())
    if (was.first) {
      const main = this.el.querySelector(":scope > main"), field = adding(main)
      main.scrollTop = was.first.scroll
      if (field && field.value !== was.first.adding) {
        field.value = was.first.adding
        field.dispatchEvent(new Event("input", {bubbles: true}))
      }
    }
    if (was.still) return
    const edge = this.el.dataset.lists ? this.el.getBoundingClientRect().right : window.innerWidth
    const several = Boolean(this.el.dataset.lists)
    // The ones that open come in from the right together.
    const opened = pagesOf(this.el).filter(p => !was.rects.has(nameOf(p))).map(p => p.getBoundingClientRect().left)
    const first = Math.min(edge, ...opened)
    for (const page of pagesOf(this.el)) {
      const now = page.getBoundingClientRect()
      if (!now.width) continue
      const from = was.rects.get(nameOf(page)) ?? {left: edge + now.left - first, top: now.top, width: now.width, height: now.height}
      page.getAnimations().filter(a => a.id === "wx-page").forEach(a => a.cancel())
      const detail = page.matches(".wx-detail")
      // As wide as it was, growing or narrowing; the margin keeps the others where they'll be.
      const frame = (rect, transform) => ({transform, minWidth: `${rect.width}px`, maxWidth: `${rect.width}px`, marginRight: `${now.width - rect.width}px`, height: `${rect.height}px`, zIndex: 1})
      const start = frame(from, `translate(${from.left - now.left}px, ${from.top - now.top}px)`), end = frame(now, "translate(0, 0)")
      // A list alone has no corners; it gets them, or loses them, on the way.
      if (!detail && was.several !== several) { start.borderRadius = was.several ? "16px" : "0px"; end.borderRadius = several ? "16px" : "0px" }
      page.animate([start, end], {...MOVE, id: "wx-page"})
    }
    // What closed fades under the ones that take its room.
    if (!was.leaving.length) return
    const under = document.createElement("div")
    under.className = "wx-pages wx-leaving"
    under.dataset.lists = was.was.length
    document.getElementById("pages-leaving").append(under)
    for (const {copy, scroll} of was.leaving) {
      under.append(copy)
      copy.scrollTop = scroll
      copy.animate([{opacity: 1}, {opacity: 0}], {duration: MOVE.duration * .6, easing: "ease-out", fill: "forwards"}).finished.finally(() => under.remove())
    }
  },
}
