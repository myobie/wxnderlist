// A list's chat (WxWeb.ChatView): the bubbles' widths and corners, where it's scrolled to, what's been seen and the
// box to write in. Where it is over its list: floating_chat.js.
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
      this.height = this.el.clientHeight
      this.edges()
    })
    this.sizes.observe(this.el)
    this.end = this.atEnd()
    // (Where it is while its size is new says nothing: the resize, right after, needs the answer from before.)
    this.el.addEventListener("scroll", () => { if (this.el.clientHeight === this.height) this.end = this.atEnd(); this.height = this.el.clientHeight }, {passive: true})
    this.el.addEventListener("scroll", () => this.edges(), {passive: true})
    this.el.parentElement.querySelector(".wx-chat-latest").addEventListener("click", () => this.el.scrollTo({top: this.el.scrollHeight, behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "instant" : "smooth"}))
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
    if (last !== was.last && !was.end && !mine) this.missed = true
    this.heard = last
    this.end = this.atEnd()
    this.edges()
    this.seen()
  },
  destroyed() {
    this.sizes.disconnect()
    window.removeEventListener("focus", this.look)
    document.removeEventListener("visibilitychange", this.look)
  },
  atEnd() { return this.el.scrollHeight - this.el.clientHeight - this.el.scrollTop < 24 },
  toEnd() { this.el.scrollTop = this.el.scrollHeight; this.end = true },
  // The blur at the top and the bottom comes in as messages go under it, and the arrow once the newest is out of sight.
  edges() {
    const {scrollTop, scrollHeight, clientHeight} = this.el, left = scrollHeight - clientHeight - scrollTop, share = n => Math.min(1, Math.max(0, n / 36))
    const chat = this.el.parentElement, latest = chat.querySelector(".wx-chat-latest"), away = left >= 60
    chat.style.setProperty("--over-top", share(scrollTop))
    chat.style.setProperty("--over-end", share(left))
    if (!away) this.missed = false
    latest.classList.toggle("wx-on", away)
    latest.classList.toggle("wx-missed", Boolean(this.missed))
    latest.tabIndex = away ? 0 : -1
  },
  // It opens at the first unread message; all read, at the end.
  open() {
    const first = this.el.dataset.firstUnread && document.getElementById(`message-${this.el.dataset.firstUnread}`)
    if (!first) return this.toEnd()
    this.el.scrollTop += first.getBoundingClientRect().top - this.el.getBoundingClientRect().top - parseFloat(getComputedStyle(this.el).paddingTop)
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
    // Esc closes the chat (floating_chat.js; while names are offered, only them: mentions.js), and what's typed is kept.
    // While a message is edited, it only stops that.
    field.addEventListener("keydown", e => {
      if (e.key !== "Escape" || e.defaultPrevented || e.isComposing || !field.editing) return
      e.preventDefault()
      e.stopPropagation()
      this.pushEvent("stop_editing", {})
    })
    // The keys go to the box, but a phone's keyboard waits for a tap.
    // (A frame later: LiveView first gives them back to the button, which is under the chat now.)
    if (!field.disabled && matchMedia("(hover: hover) and (pointer: fine)").matches) requestAnimationFrame(() => field.focus({preventScroll: true}))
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
