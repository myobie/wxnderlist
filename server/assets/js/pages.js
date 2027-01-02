// Lists open side by side (app.css, "Lists side by side"): the pages glide to their new places when
// one opens or closes, and come into view when they're past the edge.
import {PHONE} from "./phone"

// From rest, quick in the middle and soft at the end, as on the Mac (WxCore's Glide).
const share = t => t >= 1 ? 1 : (1 - (1 + 9 * t) * Math.exp(-9 * t)) / (1 - 10 * Math.exp(-9))
const STEPS = Array.from({length: 41}, (_, i) => share(i / 40))
const MOVE = {duration: 500, easing: `linear(${STEPS.map(p => p.toFixed(4)).join(", ")})`}
if (!CSS.supports("animation-timing-function", MOVE.easing)) MOVE.easing = "cubic-bezier(.3, .8, .25, 1)"
const places = el => (el.dataset.places || "").split(",")
const pageOf = (pages, place) => pages.querySelector(`:scope > [data-place="${CSS.escape(place)}"]`)
const adding = page => page?.querySelector("form.wx-add input[name=title]")

// What the page looked like before the change that's about to be drawn.
let before = null

const pagesOf = el => [...el.children].filter(c => c.matches(".wx-main, .wx-detail"))
// An open to-do is its list's: opened in another list, it's another page.
const detailOf = el => el.dataset.at === undefined ? null : `detail of ${places(el)[el.dataset.at]}`
const nameOf = page => page.matches(".wx-detail") ? detailOf(page.parentElement) : page.dataset.place
const reduced = () => matchMedia("(prefers-reduced-motion: reduce)").matches

// An open to-do comes out from under its list's right edge and goes back in there, as wide as it is all the way:
// it's cut off at the edge (how much of it: `cut`), and what's out of it moves along. Narrow, it fades, so that no thin
// strip is left (WxCore's OpenListsLayout.seen).
const cutOff = cut => `inset(-4px -4px -4px ${cut}px)`
const cutOf = page => parseFloat(getComputedStyle(page).clipPath.match(/^inset\(\S+ \S+ \S+ (-?[\d.]+)px/)?.[1] ?? 0)
const seen = out => { const x = Math.min(1, Math.max(0, (out - 12) / 84)); return x * x * (3 - 2 * x) }
function slide(page, width, from, to) {
  page.animate(STEPS.map(p => ({opacity: seen(width - (from.cut + (to.cut - from.cut) * p))})), {duration: MOVE.duration, id: "wx-page"})
  return page.animate([from, to].map(({by, cut}) => ({transform: `translateX(${by}px)`, clipPath: cutOff(cut)})), {...MOVE, id: "wx-page", fill: "forwards"})
}
// The ones on their way back in.
let closing = []

// LiveView is about to change an element (app.js): when that's which lists are open, remember where they are.
export function pagesWillChange(from, to) {
  if (from.id !== "pages") return
  const was = places(from), will = places(to)
  if (from.dataset.places === to.dataset.places && from.dataset.at === to.dataset.at) return
  before = {was, several: was.length > 1, rects: new Map(), leaving: [], detail: detailOf(from)}
  // The first list closed: what was beside it is drawn in its place, as it was.
  if (was[0] !== will[0] && was.indexOf(will[0]) > 0) {
    const page = pageOf(from, will[0])
    if (page) before.first = {scroll: page.scrollTop, adding: adding(page)?.value ?? ""}
  }
  // No motion without a page that stays, on a phone, or when one list only gets details.
  const stays = was.some(p => will.includes(p))
  if (!stays || (was.length < 2 && will.length < 2) || matchMedia(PHONE).matches || reduced()) {
    before.still = true
    return
  }
  for (const page of pagesOf(from)) {
    const rect = page.getBoundingClientRect(), name = nameOf(page)
    if (!rect.width) continue
    const detail = page.matches(".wx-detail"), cut = detail ? Math.max(0, cutOf(page)) : 0
    before.rects.set(name, {left: rect.left, top: rect.top, right: rect.right, width: rect.width, height: rect.height, cut})
    if (detail ? name !== detailOf(to) : !will.includes(name)) before.leaving.push({...picture(page, rect), name, rect, cut})
  }
  // One that's still on its way in comes out again from there, or goes on.
  for (const {name, copy, scroll} of closing) {
    const rect = copy.getBoundingClientRect(), cut = Math.max(0, cutOf(copy))
    if (name === detailOf(to)) before.rects.set(name, {left: rect.left, top: rect.top, right: rect.right, width: rect.width, height: rect.height, cut})
    else before.leaving.push({copy, scroll, name, rect, cut})
  }
}

// Something as it looks: it can't be used, and nothing finds it by its id.
export function copyOf(el) {
  const copy = el.cloneNode(true)
  for (const el of [copy, ...copy.querySelectorAll("*")]) {
    for (const {name} of [...el.attributes]) if (name === "id" || name === "for" || name.startsWith("phx-") || name.startsWith("data-phx")) el.removeAttribute(name)
  }
  copy.inert = true
  copy.setAttribute("aria-hidden", "true")
  return copy
}

// A page that closes.
function picture(page, rect) {
  const copy = copyOf(page)
  Object.assign(copy.style, {position: "absolute", width: `${rect.width}px`, height: `${rect.height}px`, margin: 0, borderRadius: getComputedStyle(page).borderRadius})
  const card = copy.querySelector(".wx-card")
  if (card) card.style.borderRadius = getComputedStyle(page.querySelector(".wx-card")).borderRadius
  return {copy, scroll: (page.querySelector(".wx-card-body") ?? page).scrollTop}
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
    clearTimeout(this.moving)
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
    // Where they go is measured without the move under way.
    for (const page of pagesOf(this.el)) page.getAnimations().filter(a => a.id === "wx-page").forEach(a => a.cancel())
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
    const detail = this.el.querySelector(":scope > .wx-detail"), name = detailOf(this.el)
    if (was.still) {
      // With Reduce Motion nothing slides: it fades in at its place.
      if (reduced() && this.el.dataset.lists && detail && name !== was.detail) detail.animate([{opacity: 0}, {opacity: 1}], {duration: 150, id: "wx-page"})
      return
    }
    const edge = this.el.dataset.lists ? this.el.getBoundingClientRect().right : window.innerWidth
    const several = Boolean(this.el.dataset.lists)
    // The ones that open come in from the right together.
    const opened = pagesOf(this.el).filter(p => !was.rects.has(nameOf(p))).map(p => p.getBoundingClientRect().left)
    const first = Math.min(edge, ...opened)
    // Pages on their way would pull the row to where they are now: it holds still until they've arrived.
    this.el.style.scrollSnapType = "none"
    clearTimeout(this.moving)
    this.moving = setTimeout(() => this.el.style.scrollSnapType = "", MOVE.duration + 50)
    const starts = new Map(), ends = new Map()
    for (const page of pagesOf(this.el)) {
      const now = page.getBoundingClientRect()
      if (!now.width) continue
      ends.set(nameOf(page), now)
      if (page === detail && (name !== was.detail || was.rects.get(name)?.cut)) continue
      const from = was.rects.get(nameOf(page)) ?? {left: edge + now.left - first, top: now.top, width: now.width, height: now.height}
      starts.set(nameOf(page), from.left + from.width)
      // As wide as it was, growing or narrowing; the margin keeps the others where they'll be.
      const frame = (rect, transform) => ({transform, minWidth: `${rect.width}px`, maxWidth: `${rect.width}px`, marginRight: `${now.width - rect.width}px`, height: `${rect.height}px`, zIndex: 1})
      const start = frame(from, `translate(${from.left - now.left}px, ${from.top - now.top}px)`), end = frame(now, "translate(0, 0)")
      // A list alone has no corners; it gets them, or loses them, on the way.
      if (page !== detail && was.several !== several) { start.borderRadius = was.several ? "16px" : "0px"; end.borderRadius = several ? "16px" : "0px" }
      page.animate([start, end], {...MOVE, id: "wx-page"})
    }
    // One that opens comes out of its list, from where it is if it was on its way back in.
    if (detail && (name !== was.detail || was.rects.get(name)?.cut)) {
      const now = ends.get(name), from = was.rects.get(name), edge = from?.right ?? starts.get(places(this.el)[this.el.dataset.at])
      if (now?.width && edge !== undefined) slide(detail, now.width, {by: edge - now.right, cut: from?.cut ?? now.width}, {by: 0, cut: 0}).finished.then(a => a.cancel(), () => {})
    }
    // What closed goes back into its list, or with its list fades under the ones that take its room.
    document.getElementById("pages-leaving").replaceChildren()
    closing = []
    if (!was.leaving.length) return
    const room = several ? this.el.getBoundingClientRect() : {left: 0, top: 0, width: window.innerWidth, height: window.innerHeight}
    const under = document.createElement("div")
    under.className = "wx-pages wx-leaving"
    under.dataset.lists = was.was.length
    Object.assign(under.style, {left: `${room.left}px`, top: `${room.top}px`, width: `${room.width}px`, height: `${room.height}px`})
    document.getElementById("pages-leaving").append(under)
    for (const {copy, scroll, name, rect, cut} of was.leaving) {
      Object.assign(copy.style, {left: `${rect.left - room.left}px`, top: `${rect.top - room.top}px`})
      copy.getAnimations().forEach(a => a.cancel())
      under.append(copy);
      (copy.querySelector(".wx-card-body") ?? copy).scrollTop = scroll
      const list = pagesOf(this.el).find(p => p !== detail && name === `detail of ${p.dataset.place}`)
      if (list) closing.push({name, copy, scroll})
      const move = list ? slide(copy, rect.width, {by: 0, cut}, {by: ends.get(nameOf(list)).right - rect.right, cut: rect.width})
        : copy.animate([{opacity: 1}, {opacity: 0}], {duration: MOVE.duration * .6, easing: "ease-out", fill: "forwards"})
      move.finished.then(() => { copy.remove(); closing = closing.filter(c => c.copy !== copy) }, () => {})
    }
  },
}
