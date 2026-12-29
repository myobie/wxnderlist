// A list's chat (WxWeb.ChatView): the bubbles' widths and corners, where it's scrolled to, what's been seen, the
// box to write in, and what shows beside the list's people while it's closed.
import {corners, maxWidth} from "./chat_bubbles"
import {sending} from "./notes"
import {PageBlock} from "./page"

// ── Bubbles ──

// A line that wraps leaves the box as wide as it may be: each bubble gets as wide as its longest line.
function fit(scroll) {
  const card = scroll.closest(".wx-chat"), most = maxWidth(card.clientWidth)
  if (!card.clientWidth) return
  scroll.style.setProperty("--most", `${most}px`)
  const runs = [...scroll.querySelectorAll(".wx-run")].map(run => [run, [...run.querySelectorAll(":scope > .wx-bubble")]])
  const all = runs.flatMap(([, bubbles]) => bubbles)
  for (const b of all) b.style.width = ""
  const range = document.createRange()
  const widths = new Map(all.map(b => {
    const text = b.querySelector(":scope > p.wx-comment-text")
    if (!text) return [b, b.getBoundingClientRect().width]
    range.selectNodeContents(text)
    const lines = [...range.getClientRects()].filter(r => r.width > 0)
    if (!lines.length) return [b, b.getBoundingClientRect().width]
    const style = getComputedStyle(b), pad = parseFloat(style.paddingLeft) + parseFloat(style.paddingRight)
    return [b, Math.min(most, Math.ceil(Math.max(...lines.map(r => r.right)) - Math.min(...lines.map(r => r.left)) + pad))]
  }))
  // A phone's bubbles are drawn 1.25 times as big.
  const big = all[0] && parseFloat(getComputedStyle(scroll).getPropertyValue("--chat")) || 1
  for (const [run, bubbles] of runs) {
    bubbles.forEach((b, i) => {
      const w = widths.get(b), c = corners(w, widths.get(bubbles[i - 1]), widths.get(bubbles[i + 1]))
      const [near, far] = [[c.nearTop, c.nearBottom], [c.farTop, c.farBottom]]
      const [left, right] = run.classList.contains("wx-mine") ? [far, near] : [near, far]
      if (b.querySelector(":scope > p.wx-comment-text")) b.style.width = `${w}px`
      b.style.borderRadius = [left[0], right[0], right[1], left[1]].map(r => `${r * big}px`).join(" ")
    })
  }
}

// ── The messages ──

const looking = () => document.visibilityState === "visible" && document.hasFocus()

export const Chat = {
  mounted() {
    fit(this.el)
    this.seenThrough = null
    this.heard = this.el.dataset.last
    this.open()
    this.sizes = new ResizeObserver(() => {
      const end = this.end
      fit(this.el)
      if (end) this.toEnd()
    })
    this.sizes.observe(this.el)
    this.end = this.atEnd()
    // (Where it is while its size is new says nothing: the resize, right after, needs the answer from before.)
    this.el.addEventListener("scroll", () => { if (this.el.clientHeight === this.height) this.end = this.atEnd(); this.height = this.el.clientHeight }, {passive: true})
    this.height = this.el.clientHeight
    document.fonts?.ready.then(() => { if (this.el.isConnected) { const end = this.end; fit(this.el); if (end) this.toEnd() } })
    this.look = () => this.seen()
    window.addEventListener("focus", this.look)
    document.addEventListener("visibilitychange", this.look)
    this.seen()
  },
  beforeUpdate() {
    this.was = {end: this.atEnd(), last: this.el.dataset.last, first: this.el.querySelector(".wx-bubble")?.id, below: this.el.scrollHeight - this.el.scrollTop}
  },
  updated() {
    fit(this.el)
    const {last, heard} = this.el.dataset, was = this.was
    const mine = last !== was.last && document.getElementById(`message-${last}`)?.closest(".wx-mine")
    if (was.end || mine) this.toEnd()
    // Earlier ones came in above: what was in view stays there.
    else if (this.el.querySelector(".wx-bubble")?.id !== was.first) this.el.scrollTop = this.el.scrollHeight - was.below
    if (heard && last > (this.heard || "")) {
      const say = document.getElementById(this.el.id.replace("chat-scroll", "chat-heard"))
      if (say) say.textContent = heard
    }
    this.heard = last
    this.end = this.atEnd()
    this.seen()
  },
  destroyed() {
    this.sizes.disconnect()
    window.removeEventListener("focus", this.look)
    document.removeEventListener("visibilitychange", this.look)
  },
  atEnd() { return this.el.scrollHeight - this.el.clientHeight - this.el.scrollTop < 24 },
  toEnd() { this.el.scrollTop = this.el.scrollHeight; this.end = true },
  // It opens at the first unread message; all read, at the end.
  open() {
    const first = this.el.dataset.firstUnread && document.getElementById(`message-${this.el.dataset.firstUnread}`)
    if (!first) return this.toEnd()
    this.el.scrollTop += first.getBoundingClientRect().top - this.el.getBoundingClientRect().top - 16
  },
  // Everything here is read once it's in front of you.
  seen() {
    const {firstUnread, last} = this.el.dataset
    if (!firstUnread || !last || this.seenThrough === last || !looking()) return
    this.seenThrough = last
    this.pushEvent("chat_seen", {through: last})
  },
}

// A message: its actions on a right-click (page.js), or held on a touch screen, where Safari has no right-click.
export const ChatMessage = {
  mounted() {
    PageBlock.mounted.call(this)
    let timer, from, held = false
    const stop = () => clearTimeout(timer)
    this.el.addEventListener("touchstart", e => {
      stop()
      held = false
      if (e.touches.length !== 1 || e.target.closest(".wx-page-menu")) return
      from = e.touches[0]
      timer = setTimeout(() => { held = true; this.open(from.clientX, from.clientY) }, 450)
    }, {passive: true})
    this.el.addEventListener("touchmove", e => {
      const at = e.touches[0]
      if (Math.hypot(at.clientX - from.clientX, at.clientY - from.clientY) > 10) stop()
    }, {passive: true})
    this.el.addEventListener("touchcancel", stop)
    // (Letting go isn't a tap: that would close them again.)
    this.el.addEventListener("touchend", e => { stop(); if (held) e.preventDefault(); held = false })
    this.stop = stop
  },
  destroyed() { this.stop(); PageBlock.destroyed.call(this) },
}

// ── The box ──

// What's being written, by list: it's there again when the chat is opened again.
const drafts = new Map()

export const MessageForm = {
  mounted() {
    sending(this)
    const field = this.el.querySelector("textarea")
    this.field = field
    // (Once the field itself is ready: notes.js, GrowingField.)
    queueMicrotask(() => this.fill())
    // (Sending empties it; one that couldn't be sent comes back before anything typed since: notes.js, sending.)
    field.addEventListener("wx:write", e => {
      field.linked?.set(e.detail.text)
      field.focus()
    })
    // Esc closes the chat, as on the Mac (while names are offered, only them: mentions.js). What's typed is kept.
    field.addEventListener("keydown", e => {
      if (e.key !== "Escape" || e.defaultPrevented || e.isComposing) return
      e.preventDefault()
      e.stopPropagation()
      // (While a message is edited, it only stops that.)
      this.pushEvent(field.editing ? "stop_editing" : "close_chat", {})
    })
    // The keys go to the box, but a phone's keyboard waits for a tap.
    if (!field.disabled && matchMedia("(hover: hover) and (pointer: fine)").matches) field.focus({preventScroll: true})
  },
  updated() {
    const {list, edit} = this.field.dataset
    if (this.field.list !== list || this.field.editing !== edit) this.fill()
  },
  // What the box is for (its list, or the message being edited), and the words of that.
  fill() {
    const field = this.field, {list, edit, editText} = field.dataset
    field.list = list
    field.editing = edit
    field.linked?.set(edit ? editText : drafts.get(list) || "")
  },
}

// (An edit isn't a draft: what was half written is there again after it.)
export function keepMessage(field, markdown) {
  if (field.id !== "chat-text" || field.editing || !field.list) return
  if (markdown) drafts.set(field.list, markdown)
  else drafts.delete(field.list)
}

// ── Beside the list's people ──

// Without room for some words between the list's name and its people, it stays small (as on the Mac).
const LEAST = 150, MOST = 380

export const ChatGlance = {
  mounted() {
    this.fit = () => {
      const header = this.el.closest(".wx-header"), actions = this.el.parentElement
      if (!header || getComputedStyle(header).display === "contents") return this.el.removeAttribute("data-tight")
      const others = [...actions.children].filter(c => c !== this.el && c.offsetWidth > 0)
      const taken = others.reduce((w, c) => w + c.getBoundingClientRect().width, 0) + 8 * others.length
      const title = header.querySelector("h1, .wx-rename"), range = document.createRange()
      if (title) range.selectNodeContents(title)
      const named = title ? Math.min(range.getBoundingClientRect().width, header.clientWidth / 2) : 0
      const room = header.clientWidth - named - 28 - taken
      this.el.style.setProperty("--room", `${Math.max(0, Math.min(MOST, room))}px`)
      this.el.toggleAttribute("data-tight", room < LEAST)
    }
    this.sizes = new ResizeObserver(this.fit)
    this.sizes.observe(this.el.closest(".wx-header") || this.el.parentElement)
    this.fit()
  },
  updated() { this.fit() },
  destroyed() { this.sizes.disconnect() },
}
