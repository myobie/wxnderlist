// A list's chat over its list (WxWeb.ChatView): the button beside the list's name, which grows into a new message for a few
// seconds (ChatButton), and the chat it grows into (FloatingChat). Where everything is comes from floating.js, and which of the
// three it is from what the page says is open. A click moves at once; the page's answer comes while it's on its way.
import {MAC, PACES, PHONE as SMALL, Spring, face, macCard, macPreviewWidth, macSet, macTall, parts, phoneCard, phonePreview, shape, step} from "./floating"
import {copyOf} from "./pages"
import {PHONE} from "./phone"

const phone = () => matchMedia(PHONE).matches
const reduced = () => matchMedia("(prefers-reduced-motion: reduce)").matches
const sizes = () => phone() ? SMALL : MAC
const paces = () => phone() ? PACES.phone : PACES.mac
const px = (el, box) => Object.assign(el.style, Object.fromEntries(Object.entries(box).map(([k, v]) => [k, `${v}px`])))

// From the list's name to what comes under it on a phone, and the bar at the top.
const UNDER = 5, BAR = 52

// The buttons, by their open list, and the chat (one at a time).
const buttons = new Map()
let floating = null

const pageOf = place => document.querySelector(`.wx-pages > [data-place="${CSS.escape(place)}"]`)

// How wide the list's name is drawn, not its element.
function titleOf(page) {
  const title = page?.querySelector(".wx-header h1, .wx-header .wx-rename")
  if (!title) return null
  const range = document.createRange()
  range.selectNodeContents(title)
  const at = range.getBoundingClientRect()
  return at.width ? at : title.getBoundingClientRect()
}

const phoneTop = page => Math.max((titleOf(page)?.bottom ?? 0) + UNDER, BAR + 4)

// Faces, where they are at `open` and `v`. Each is cut by the next one over it (app.css).
function placeFaces(faces, writer, open, v, s) {
  faces.forEach((el, i) => {
    const extra = el.classList.contains("wx-extra"), at = face(extra ? 0 : i, {writes: el.dataset.user === writer, extra}, open, v, s)
    el.style.left = `${at.x}px`
    el.style.top = `${at.y}px`
    el.style.opacity = at.opacity
    el.style.setProperty("--size", `${at.size}px`)
    el.style.setProperty("--next", `${(s.face - s.overlap) * (1 - open - v) + (s.headerFace - s.headerOverlap) * open}px`)
  })
}

// Steps what moves, one frame at a time, until it rests.
class Loop {
  constructor(tick) { this.tick = tick; this.frame = null }
  go() {
    if (this.frame !== null) return
    let last = null
    const next = now => {
      this.frame = requestAnimationFrame(next)
      const seconds = last === null ? 1 / 60 : (now - last) / 1000
      last = now
      if (this.tick(seconds)) return
      cancelAnimationFrame(this.frame)
      this.frame = null
    }
    this.frame = requestAnimationFrame(next)
  }
  stop() { cancelAnimationFrame(this.frame); this.frame = null }
}

// ── The button, and a new message ──

export const ChatButton = {
  mounted() {
    this.button = this.el.querySelector("button")
    this.v = new Spring(0, paces().preview)
    this.wide = new Spring(0, paces().preview)
    this.loop = new Loop(seconds => this.move(seconds))
    // (Before LiveView hears of the click: what moves starts at once.)
    this.button.addEventListener("click", () => floating?.ask(this.place))
    // The pointer on a new message keeps it there.
    this.button.addEventListener("pointerenter", e => { if (e.pointerType === "mouse") { this.pointed = this.v.target === 1; this.read() } })
    this.button.addEventListener("pointerleave", () => { this.pointed = false; this.read() })
    this.again = () => this.read({still: true})
    this.sizes = new ResizeObserver(this.again)
    this.register()
    this.scrolled = () => { if (this.v.value && phone()) this.draw() }
    this.page?.addEventListener("scroll", this.scrolled, {passive: true})
    this.read({still: true})
    floating?.follow(this)
    document.fonts?.ready.then(() => { if (this.el.isConnected) this.read({still: true}) })
  },
  beforeUpdate() {
    // A message on its way out goes with its words.
    const said = this.button.querySelector(".wx-chat-new")
    if (said && !said.classList.contains("wx-kept")) this.kept = {said: said.cloneNode(true), writer: this.writer(), extra: this.button.querySelector(".wx-extra")?.cloneNode(true)}
  },
  updated() {
    const list = this.list
    this.register()
    if (list !== this.list) { this.kept = null; this.pointed = false; this.v.jump(0) }
    this.read({still: list !== this.list})
    floating?.follow(this)
  },
  destroyed() {
    this.loop.stop()
    this.sizes.disconnect()
    this.page?.removeEventListener("scroll", this.scrolled)
    if (buttons.get(this.place) === this) buttons.delete(this.place)
  },
  register() {
    if (this.place && buttons.get(this.place) === this) buttons.delete(this.place)
    this.page = this.el.closest("[data-place]")
    this.place = this.page?.dataset.place
    this.list = this.el.dataset.list
    buttons.set(this.place, this)
    this.sizes.disconnect()
    for (const el of this.page?.querySelectorAll(".wx-header, .wx-header h1") ?? []) this.sizes.observe(el)
  },
  faces() { return [...this.button.querySelectorAll(".wx-chat-face")] },
  writer() { return this.button.querySelector(".wx-writes")?.dataset.user ?? this.kept?.writer },
  // What's drawn, from the page: whether the words show, and how wide they make it.
  read({still = false} = {}) {
    const s = sizes(), own = this.button.querySelector(".wx-chat-new:not(.wx-kept)")
    this.button.removeAttribute("style")
    this.button.classList.remove("wx-grows", "wx-lifts")
    this.el.style.width = ""
    this.rest = this.button.offsetWidth
    this.el.style.width = `${this.rest}px`
    let width = null
    if (own && (this.el.dataset.open !== undefined || this.pointed) && floating?.wants !== this.place) width = phone() ? 0 : this.width(own)
    this.v.target = width === null ? 0 : 1
    this.v.pace = this.wide.pace = paces().preview
    if (width !== null) {
      this.wide.target = width
      if (this.v.value === 0 || still) this.wide.jump(width)
    }
    if (still && !this.loop.frame || reduced()) { this.v.jump(this.v.target); this.wide.jump(this.wide.target) }
    if (this.v.value && !own && this.kept) this.keep()
    this.draw()
    if (!this.v.rests || !this.wide.rests) this.loop.go()
  },
  // The words that are gone from the page, while they go.
  keep() {
    const {said, extra, writer} = this.kept
    said.classList.add("wx-kept")
    if (!said.isConnected) this.button.append(said)
    if (extra && !this.faces().some(f => f.dataset.user === writer)) this.button.querySelector(".wx-chat-faces").append(extra)
  },
  // (null: no room beside the list's name.)
  width(said) {
    const words = said.querySelector(".wx-chat-words > span"), count = said.querySelector("b")
    this.button.classList.add("wx-measures")
    const wide = words.getBoundingClientRect().width, counted = count?.getBoundingClientRect().width ?? 0
    this.button.classList.remove("wx-measures")
    return macPreviewWidth(wide, counted, this.el.getBoundingClientRect().right - (titleOf(this.page)?.right ?? 0) - 16)
  },
  move(seconds) {
    this.v.move(seconds)
    this.wide.move(seconds)
    this.draw()
    if (!this.v.rests || !this.wide.rests) return true
    if (this.v.value === 0 && this.kept) { this.button.querySelectorAll(".wx-kept").forEach(e => e.remove()); if (this.kept.extra?.isConnected) this.kept.extra.remove(); this.kept = null; this.draw() }
    return false
  },
  // The button, and the new message it grows into, as boxes on the page.
  boxes() {
    const s = sizes(), at = this.el.getBoundingClientRect(), y = at.top + (at.height - s.button) / 2
    const small = {x: at.right - this.rest, y, width: this.rest, height: s.button, top: s.button / 2, bottom: s.button / 2}
    const said = phone() ? phonePreview(document.documentElement.clientWidth, phoneTop(this.page))
      : {x: at.right - this.wide.value, y, width: this.wide.value, height: s.preview, top: s.preview / 2, bottom: s.preview / 2}
    return {small, said, at}
  },
  draw() {
    const v = this.v.value, s = sizes()
    if (!this.el.isConnected) return
    if (v === 0) {
      this.button.removeAttribute("style")
      this.button.classList.remove("wx-grows", "wx-lifts")
      for (const f of this.faces()) for (const key of ["left", "top", "opacity", "--size", "--next"]) f.style.removeProperty(key)
      return
    }
    const {small, said, at} = this.boxes(), box = shape(small, said, small, 0, v), p = parts(0, v, phone())
    this.button.classList.add("wx-grows")
    this.button.classList.toggle("wx-lifts", phone())
    px(this.button, {left: box.x - at.left, top: box.y - at.top, width: box.width, height: box.height, borderRadius: box.top})
    drawParts(this.button, p, v, said.width, s)
    placeFaces(this.faces(), this.writer(), 0, v, s)
  },
}

// What's on the button besides its faces. `wide`: how wide the new message will be.
function drawParts(el, p, v, wide, s) {
  el.style.setProperty("--icon", p.icon)
  el.style.setProperty("--words", p.words)
  el.style.setProperty("--lift", p.lift)
  el.style.setProperty("--more", 1 - step(0.1, 0.75, v))
  const said = el.querySelector(".wx-chat-words"), count = el.querySelector(".wx-chat-new b"), first = s.previewInset + s.previewFace + (s === MAC ? 8 : 10)
  if (said) said.style.width = `${Math.max(0, wide - first - (count ? count.offsetWidth + (s === MAC ? 12 : 20) : s === MAC ? 13 : 16))}px`
}

// ── The chat ──

const HEIGHT = "wx-chat-height"
// The chat that's on its way out, as it looked.
let leaving = null

// LiveView is about to change an element (app.js): when the chat goes from the page, it closes with what was in it.
export function chatWillChange(from, to) {
  if (from.id !== "chat-float") return
  const was = from.querySelector("#chat-card"), will = to.querySelector("#chat-card")
  if (!was || !floating?.open.value || (will && will.dataset.list === was.dataset.list)) return
  leaving = {copy: copyOf(was), scroll: was.querySelector(".wx-chat-scroll")?.scrollTop ?? 0}
}

export const FloatingChat = {
  mounted() {
    floating = this
    this.shape = this.el.querySelector("#chat-shape")
    this.over = this.el.querySelector("#chat-over")
    this.ground = this.el.querySelector("#chat-ground")
    this.open = new Spring(0, paces().opens)
    this.tall = new Spring(0, paces().opens)
    this.none = new Spring(0, paces().preview)
    this.loop = new Loop(seconds => this.move(seconds))
    this.place = null
    this.place = this.wants = this.el.dataset.place ?? null
    this.sizes = new ResizeObserver(() => this.measure())
    this.again = () => { if (this.place) { this.measure(); this.draw() } }
    window.addEventListener("resize", this.again)
    for (const change of ["resize", "scroll"]) window.visualViewport?.addEventListener(change, this.again)
    document.addEventListener("scroll", this.scrolled = e => { if (this.place && e.target.matches?.(".wx-main, .wx-pages")) this.draw() }, {capture: true, passive: true})
    document.addEventListener("pointerdown", this.pressed = e => { this.from = e.target }, true)
    document.addEventListener("click", this.beside = e => this.clicked(e), true)
    document.addEventListener("keydown", this.keys = e => this.key(e))
    this.el.addEventListener("focusin", this.again)
    this.el.addEventListener("focusout", this.again)
    this.el.addEventListener("click", e => { if (e.target.closest("#chat-close")) this.close() })
    this.handle()
    if (this.place) {
      this.cover()
      this.watch()
      this.open.jump(1)
      this.measure({still: true})
      this.rest()
    }
    this.draw()
  },
  updated() {
    this.sync()
    this.watch()
    const card = this.card()
    if (card && !this.had && this.open.value > 0.4 && !reduced()) card.animate([{opacity: 0}, {opacity: 1}], {duration: 120})
    this.had = Boolean(card)
    if (leaving) {
      this.over.querySelector(".wx-chat")?.remove()
      if (this.open.value > 0 && !card) {
        this.over.prepend(leaving.copy)
        const scroll = leaving.copy.querySelector(".wx-chat-scroll")
        if (scroll) scroll.scrollTop = leaving.scroll
      }
      leaving = null
    } else if (card) this.over.querySelector(".wx-chat")?.remove()
    this.measure()
    this.draw()
  },
  disconnected() { this.asked = null },
  destroyed() {
    this.loop.stop()
    this.sizes.disconnect()
    clearTimeout(this.late)
    window.removeEventListener("resize", this.again)
    for (const change of ["resize", "scroll"]) window.visualViewport?.removeEventListener(change, this.again)
    document.removeEventListener("scroll", this.scrolled, {capture: true})
    document.removeEventListener("pointerdown", this.pressed, true)
    document.removeEventListener("click", this.beside, true)
    document.removeEventListener("keydown", this.keys)
    if (floating === this) floating = null
  },

  card() { return this.shape.querySelector("#chat-card") },
  button() { return buttons.get(this.place) },

  // ── What's open ──

  // You opened or closed it: it moves now, and the page says the same in a moment. (If it doesn't, what it says counts.)
  ask(place) {
    this.asked = {place}
    clearTimeout(this.late)
    this.late = setTimeout(() => { this.asked = null; this.sync() }, 4000)
    this.turn(place)
  },
  sync() {
    const says = this.el.dataset.place ?? null
    if (this.asked && this.asked.place !== says) return
    this.asked = null
    this.turn(says)
  },
  turn(place) {
    if (place === this.wants) return
    const was = this.wants
    this.wants = place
    if (place) this.returns = false
    if (place && place !== this.place) {
      // (Another list's: that one just goes.)
      if (this.place) this.end()
      this.place = place
      this.cover()
      this.open.jump(0)
      this.tall.jump(0)
    }
    if (!place) this.leave()
    this.open.target = place ? 1 : 0
    this.open.pace = place ? paces().opens : paces().closes
    const button = this.button()
    if (button) { button.read(); button.v.target = 0; button.v.pace = this.open.pace }
    this.watch()
    this.measure()
    if (reduced()) {
      const fades = was === null || place === null
      const fade = fades && this.el.animate([{opacity: place ? 0 : 1}, {opacity: place ? 1 : 0}], {duration: 150, fill: place ? "none" : "forwards"})
      if (place) { this.open.jump(1); this.rest(); return this.draw() }
      return fade.finished.then(() => { fade.cancel(); if (!this.wants) this.end() }, () => {})
    }
    this.draw()
    this.loop.go()
  },
  // The keys go back to the button, once it's there again.
  leave() {
    if (!this.el.contains(document.activeElement)) return
    document.activeElement.blur()
    this.returns = true
  },
  close({beside = false} = {}) {
    if (!this.wants) return
    this.ask(null)
    if (!beside && back()) return
    this.pushEvent("close_chat", {beside})
  },
  // Beside it, a click closes it, and then does what it does there. What lies over the page isn't beside it.
  clicked(e) {
    if (!this.wants || this.el.contains(e.target) || !e.isTrusted) return
    // (Words selected in it, and the mouse let go beside it: that began in it.)
    if (e.detail && this.el.contains(this.from)) return
    if (e.target.closest?.("dialog, .wx-scrim, .wx-command-bar, .wx-toasts, .wx-menu, #copied-note")) return
    // (Another list's button: that one opens in its place.)
    if (e.target.closest?.(".wx-chat-button")) return
    this.close({beside: true})
  },
  // Esc closes it wherever the keys go, but first what's open over it.
  key(e) {
    if (e.key !== "Escape" || e.defaultPrevented || e.isComposing || !this.wants) return
    if (document.querySelector("dialog[open], .wx-command-bar, .wx-row-menu, details.wx-more[open], .wx-app .wx-page-menu:not([hidden])")) return
    e.preventDefault()
    e.stopPropagation()
    this.close()
  },

  // ── The button's faces, over the chat ──

  // The button lies under the card until it's closed again: these are its faces, its icon and its words.
  cover() {
    const button = this.button()
    this.over.replaceChildren()
    if (!button) return
    button.el.classList.add("wx-covered")
    for (const part of button.button.children) this.over.append(copyOf(part))
  },
  // The button changed: someone came or left.
  follow(button) {
    if (button !== this.button() || !this.place) return
    const chat = this.over.querySelector(".wx-chat")
    this.cover()
    if (chat) this.over.prepend(chat)
    this.draw()
  },

  // ── Moving ──

  move(seconds) {
    this.open.move(seconds)
    this.tall.move(seconds)
    const button = this.button()
    if (button) { button.v.move(seconds); button.wide.move(seconds) }
    this.draw()
    const glides = (pageOf(this.place)?.getAnimations() ?? []).some(a => a.playState === "running")
    if (!this.open.rests || !this.tall.rests || (button && !button.v.rests) || glides) return true
    this.rest()
    return false
  },
  rest() {
    if (!this.wants) return this.end()
    this.shape.classList.add("wx-rests")
  },
  // Closed: the button is there again.
  end() {
    this.loop.stop()
    this.over.replaceChildren()
    this.button()?.el.classList.remove("wx-covered")
    this.open.jump(0)
    this.tall.jump(0)
    const button = this.button()
    this.place = null
    this.el.classList.remove("wx-shows")
    button?.read()
    if (this.returns && document.activeElement === document.body) button?.button.focus({preventScroll: true, focusVisible: false})
    this.returns = false
  },

  // ── Where things are ──

  watch() {
    this.sizes.disconnect()
    if (!this.place) return
    const card = this.card(), page = pageOf(this.place)
    for (const el of [page, page?.querySelector(".wx-header h1"), ...(card?.querySelectorAll(".wx-chat-messages, .wx-chat-empty, #chat-form") ?? [])]) if (el) this.sizes.observe(el)
  },
  // How tall everything in it is: [the messages, the box], with the room around them. null: it isn't here yet.
  content() {
    const card = this.card()
    if (!card) return null
    const inside = card.querySelector(".wx-chat-messages, .wx-chat-empty"), form = card.querySelector("#chat-form")
    card.style.setProperty("--box", `${form.offsetHeight}px`)
    const room = getComputedStyle(inside.parentElement === card ? inside : inside.parentElement), pads = inside.matches(".wx-chat-empty") ? 0 : parseFloat(room.paddingTop) + parseFloat(room.paddingBottom)
    return inside.offsetHeight + pads
  },
  kept() { const h = parseFloat(localStorage.getItem(HEIGHT)); return h > 0 ? h : null },
  // The card in its place, on the page, if it were `tall` (null: as tall as it wants to be).
  box(tall) {
    const page = pageOf(this.place), bare = this.el.dataset.bare !== undefined, content = this.content()
    if (phone()) {
      const height = document.documentElement.clientHeight, seen = window.visualViewport, covered = seen ? Math.round(height - seen.height) : 0
      const writing = this.el.contains(document.activeElement) && document.activeElement.matches("textarea")
      // (Safari moves the page up under its keyboard: it stays between the screen's top and the keyboard.)
      const over = writing && covered > 120, moved = over ? seen.offsetTop : 0
      const box = phoneCard({width: document.documentElement.clientWidth, height, keyboard: over ? Math.max(1, covered - moved) : 0, top: Math.max(phoneTop(page), moved + 8), content: (content ?? this.was ?? 1000) - (content === null ? 0 : SMALL.header), box: 0, bare: bare && content !== null, writing})
      return tall === null ? box : {...box, height: tall}
    }
    const at = page.getBoundingClientRect(), slot = (this.button()?.el ?? page.querySelector(".wx-header .wx-share, .wx-header .wx-more"))?.getBoundingClientRect()
    const wanted = tall ?? macTall(content ?? MAC.least, bare && content !== null, this.kept())
    const middle = slot ? slot.top + slot.height / 2 : at.top + 44
    // (Its list scrolled meanwhile: it stays where it was.)
    const box = macCard({width: at.width, height: at.height, side: parseFloat(getComputedStyle(page).paddingLeft), button: [(slot?.right ?? at.right) - at.left, middle - MAC.button / 2 - at.top + page.scrollTop],
      title: (titleOf(page)?.right ?? at.left) - at.left, tall: wanted})
    return {...box, x: box.x + at.left, y: box.y + at.top}
  },
  measure({still = false} = {}) {
    if (!this.place || !pageOf(this.place) || (!this.wants && this.tall.value)) return
    const wanted = this.box(null).height
    if (wanted === this.tall.target && !still) return
    this.tall.pace = paces().opens
    this.tall.target = wanted
    if (still || this.held || this.tall.value === 0 || this.open.value < 0.3 || reduced()) this.tall.jump(wanted)
    else this.loop.go()
    this.draw()
  },
  // Draws it where the springs are.
  draw() {
    const page = this.place && pageOf(this.place)
    if (this.place && !page) this.end()
    this.el.classList.toggle("wx-shows", Boolean(this.place))
    if (!this.place || !page.offsetWidth) return this.el.classList.toggle("wx-shows", false)
    const button = this.button(), s = sizes(), o = this.open.value, v = button?.v.value ?? 0, card = this.box(this.tall.value)
    let from
    if (button) from = button.boxes()
    else {
      // Nobody else on the list: it comes out of where the button would be.
      const at = (page.querySelector(".wx-header .wx-share") ?? page.querySelector(".wx-header .wx-more"))?.getBoundingClientRect() ?? {right: card.x + card.width, top: card.y, width: s.button}
      const small = {x: at.right - at.width, y: at.top, width: at.width, height: s.button, top: s.button / 2, bottom: s.button / 2}
      from = {small, said: small}
    }
    const box = shape(from.small, from.said, card, o, v), p = parts(o, v, phone()), turned = o === 1 && v === 0
    this.el.style.setProperty("--alone", button ? 1 : step(0, 0.25, o))
    this.el.style.setProperty("--chat-shows", p.chat)
    this.el.style.setProperty("--controls", p.controls)
    for (const el of [this.ground, this.shape, this.over]) {
      px(el, {left: box.x, top: box.y, width: box.width, height: box.height})
      el.style.borderRadius = `${box.top}px ${box.top}px ${box.bottom}px ${box.bottom}px`
    }
    this.ground.style.setProperty("--lift", p.lift)
    if (!turned) this.shape.classList.remove("wx-rests")
    this.shape.classList.toggle("wx-low", card.height < 300)
    // The chat is where it is when it's open, all along: the shape only uncovers it.
    for (const chat of this.el.querySelectorAll(".wx-chat")) px(chat, {left: card.x - box.x, top: card.y - box.y + p.chatY, width: card.width, height: card.height})
    const faces = [...this.over.querySelectorAll(".wx-chat-face")]
    if (button) {
      drawParts(this.over, p, v, from.said.width, s)
      placeFaces(faces, button.writer(), o, v, s)
      const end = face(Math.max(0, faces.filter(f => !f.classList.contains("wx-extra")).length - 1), {}, o, v, s)
      this.over.style.setProperty("--end", `${end.x + end.size}px`)
      this.over.style.setProperty("--middle", `${end.y + end.size / 2}px`)
    }
  },

  // ── How tall you want it ──

  // The card's bottom edge, dragged: kept on this device. A double-click: as tall as its messages again.
  handle() {
    const on = e => e.target.closest?.("#chat-height"), now = () => this.tall.value
    const set = height => {
      const most = Math.floor(this.box(100000).height)
      localStorage.setItem(HEIGHT, macSet(height, most))
      const el = this.card()?.querySelector("#chat-height")
      el?.setAttribute("aria-valuemax", most)
      el?.setAttribute("aria-valuenow", macSet(height, most))
      this.measure()
    }
    this.el.addEventListener("pointerdown", e => {
      const el = on(e)
      if (!el || e.button) return
      e.preventDefault()
      el.setPointerCapture(e.pointerId)
      const from = {y: e.clientY, height: now()}
      const move = e => { this.held = true; set(from.height + e.clientY - from.y) }
      const end = () => { this.held = false; el.removeEventListener("pointermove", move) }
      el.addEventListener("pointermove", move)
      el.addEventListener("lostpointercapture", end, {once: true})
    })
    this.el.addEventListener("dblclick", e => { if (on(e)) { localStorage.removeItem(HEIGHT); this.measure() } })
    this.el.addEventListener("keydown", e => {
      const by = on(e) && {ArrowDown: 40, ArrowUp: -40}[e.key]
      if (!by) return
      e.preventDefault()
      e.stopPropagation()
      set(now() + by)
    })
  },
}

// Closed with ×, or Esc: when the browser's back is the same list without its chat, it's that, and the chat isn't left behind
// in what Back goes through. (Only as far as this page goes: from before a reload, LiveView would draw it all again.)
const loaded = window.navigation?.currentEntry?.index
function back() {
  const nav = window.navigation, at = nav?.currentEntry?.index
  if (!at || at <= loaded) return false
  const without = location.href.replace(/([?&])chat=\d+(&?)/, (_, before, after) => after ? before : "")
  if (nav.entries()[at - 1]?.url !== without) return false
  history.back()
  return true
}
