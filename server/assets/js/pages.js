// Lists open side by side (app.css, "Lists side by side"): the pages glide to their new places when
// one opens or closes. The page itself is already right; this only draws the way there.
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
  Object.assign(copy.style, {position: "fixed", left: `${rect.left}px`, top: `${rect.top}px`, width: `${rect.width}px`, height: `${rect.height}px`, margin: 0})
  return {copy, scroll: page.scrollTop}
}

export const Pages = {
  mounted() {
    // The list used last is the one keys and ⌘K are for.
    this.use = e => {
      const page = e.target.closest?.("[data-place]")
      if (!this.el.dataset.lists || !page || page.parentElement !== this.el || page.dataset.place === this.el.dataset.active) return
      this.pushEvent("use_list", {place: page.dataset.place})
    }
    this.el.addEventListener("pointerdown", this.use)
    this.el.addEventListener("focusin", this.use)
  },
  updated() {
    const was = before
    before = null
    if (!was) return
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
    for (const page of pagesOf(this.el)) {
      const now = page.getBoundingClientRect()
      if (!now.width) continue
      const from = was.rects.get(nameOf(page)) ?? {left: edge, top: now.top, width: now.width, height: now.height}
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
