// The detail page on the web: a to-do's page is a list of blocks
// (docs/architecture.md, ### page). Each text block is its own textarea,
// keyed by the block's id (PageText); subtasks, files, links and
// dividers are objects between them (PageBlock), a subtask's title its own
// field (its keys handled by Page, the page itself). The server draws everything; these hooks only hold
// what's being typed, the caret, an open / menu and a selected block.
//
// Focus tells the server where editing began ("begin_page"); typing saves
// after a pause ("save_page", the block's whole text), and leaving the field
// saves at once. The server writes only what changed since editing began,
// merged into the stored page (Wx.Pages.write_from), so someone else's edit
// that arrived meanwhile stays. The end field (data-end) is where writing
// after everything goes: its id is the text block its first save makes.
//
// What turns a line into something else ("page_line"): "[] " (at once: the
// subtask's block, the caret in its title; its row is made when it has one), "# ", "## ", "- ", "* ", "1. ",
// "> " (a style), "---" and Return (a divider), an address on its own and
// Return or paste (a link), and the / menu. Those redraw the page; the reply
// says where the caret goes.
//
// A subtask made by typing ("[] ", Return after "[ ] title", Return at the
// end of a subtask's title) is drawn here at once, before the server writes
// it (Page): the writing above stays, the new subtask (or the writing after
// it) appears and the caret moves into it, so what's typed next lands there.
// The event carries the ids drawn and is pushed from the page itself, which
// LiveView locks until the reply: nothing redraws the page meanwhile. The
// reply's redraw puts the server's blocks in place of the drawn ones, and
// what was typed into a drawn field moves into the real one with the caret.
// A write that fails draws the page from state, without them.

import {onTop} from "./phone"
import {attach} from "./page_select"

const subtaskPrefix = /^\s*(?:-\s*)?\[( |x|X)?\] $/
const subtaskLine = /^\s*(?:-\s*)?\[( |x|X)?\]\s+\S/
const emptySubtaskLine = /^\s*(?:-\s*)?\[( |x|X)?\]\s*$/
const stylePrefixes = {"# ": "heading", "## ": "subheading", "- ": "bullet", "* ": "bullet", "1. ": "number", "> ": "quote"}
const address = /^(?:(?:https?|mailto):\S+|[^\s@\/:]+@[^\s@\/:]+\.[a-z]{2,}|[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,}(?:\/\S*)?)$/i

// Items under items, in bullet and number lists: a tab at the line's start for each level
// (WxCore's PageIndent.swift, Wx.PageBlocks.items).
const nests = style => style === "bullet" || style === "number"
const levelOf = text => text.match(/^\t*/)[0].length
const deepest = 4
const bullets = ["•", "◦", "▪\uFE0E"]

// What's drawn before each line of a list: its level, and its bullet or number.
function markers(text, style) {
  const counts = []
  return text.split("\n").map(line => {
    const level = levelOf(line)
    counts.length = Math.min(counts.length, level + 1)
    while (counts.length <= level) counts.push(0)
    counts[level]++
    return {level, mark: style === "number" ? `${counts[level]}.` : bullets[level % 3]}
  })
}

// Text put in place of `start` to `end`, as typed (so the browser's undo has it).
function typeOver(el, start, end, text) {
  el.setSelectionRange(start, end)
  if (document.execCommand(text === "" ? "delete" : "insertText", false, text)) return
  el.setRangeText(text, start, end, "end")
  el.dispatchEvent(new Event("input", {bubbles: true}))
}

// The / menu: each with the shortcut that does the same, where there is one.
const menuItems = [
  {label: "Subtask", to: "subtask", hint: "[ ]"},
  {label: "Link", to: "link", hint: "paste"},
  {label: "Photo", to: "photo"},
  {label: "File", to: "file"},
  {label: "Email", to: "email"},
  {label: "Heading", to: "heading", hint: "#"},
  {label: "Subheading", to: "subheading", hint: "##"},
  {label: "Bulleted list", to: "bullet", hint: "-"},
  {label: "Numbered list", to: "number", hint: "1."},
  {label: "Quote", to: "quote", hint: ">"},
  {label: "Divider", to: "divider", hint: "---"},
]

// Puts the caret where a reply says, once the page has redrawn.
function focusFromReply(reply) {
  if (!reply || !reply.focus) return
  requestAnimationFrame(() => {
    const el = document.getElementById(reply.focus)
    if (!el) return
    el.focus()
    if (typeof el.setSelectionRange === "function") {
      const at = reply.caret === "end" || reply.caret == null ? el.value.length : Math.min(reply.caret, el.value.length)
      el.setSelectionRange(at, at)
    }
  })
}

// The line the caret is on: its index, its text, where it starts.
function caretLine(el) {
  const upto = el.value.slice(0, el.selectionStart)
  const index = upto.split("\n").length - 1
  const start = upto.lastIndexOf("\n") + 1
  const end = el.value.indexOf("\n", start)
  return {index, start, text: el.value.slice(start, end === -1 ? undefined : end), lines: el.value.split("\n")}
}

// A UUIDv7 (ids are made by clients): 48 bits of milliseconds, then random.
export function uuidv7() {
  const b = crypto.getRandomValues(new Uint8Array(16))
  let ms = Date.now()
  for (let i = 5; i >= 0; i--) { b[i] = ms % 256; ms = Math.floor(ms / 256) }
  b[6] = (b[6] & 0x0f) | 0x70
  b[8] = (b[8] & 0x3f) | 0x80
  const h = Array.from(b, x => x.toString(16).padStart(2, "0")).join("")
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`
}

// A copy of a drawn block for something not written yet: every id in it
// renamed ("page-sub-<old>" → "page-sub-opt-<new>", data-id the new row id),
// without hooks, menus or LiveView bindings (it's only a place to type
// until the server's own block replaces it).
function draft(el, oldId, newId) {
  const copy = el.cloneNode(true)
  const all = [copy, ...copy.querySelectorAll("*")]
  all.forEach(node => {
    for (const attr of Array.from(node.attributes)) {
      if (attr.name.startsWith("phx-") || attr.name.startsWith("data-phx")) node.removeAttribute(attr.name)
      else if (attr.name === "id") node.id = node.id.replace("opt-" + oldId, oldId).replace(oldId, "opt-" + newId)
      else if (attr.value.includes(oldId)) node.setAttribute(attr.name, attr.value.split(oldId).join(newId))
    }
  })
  copy.querySelectorAll(".wx-page-menu, .wx-page-more, .wx-sub-action, .wx-page-x, .wx-page-gutter").forEach(n => n.remove())
  copy.classList.remove("wx-done", "wx-selected")
  copy.dataset.draft = "1"
  return copy
}

function clearSelected() {
  document.querySelectorAll(".wx-page-block.wx-selected").forEach(b => b.classList.remove("wx-selected"))
}

export const PageText = {
  mounted() {
    const el = this.el
    this.timer = null
    // The text last sent (or drawn): a save sends only a change from it.
    this.sent = el.value
    this.selected = null
    this.menu = null
    this.grow()
    this.gutter()
    // Its lines wrap differently at another width: the bullets move with them.
    if (window.ResizeObserver) {
      this.sized = new ResizeObserver(() => this.gutter())
      this.sized.observe(el)
    }
    // The caret is never among the tabs before an item's words.
    this.settle = () => {
      if (document.activeElement !== el || !nests(el.dataset.style) || el.selectionStart !== el.selectionEnd) return
      const line = caretLine(el)
      const words = line.start + levelOf(line.text)
      if (el.selectionStart < words) el.setSelectionRange(words, words)
    }
    document.addEventListener("selectionchange", this.settle)

    this.save = () => {
      clearTimeout(this.timer)
      this.timer = null
      if (el.value === this.sent) return
      this.sent = el.value
      this.pushEvent("save_page", {block: el.dataset.block, end: el.dataset.end === "1", text: el.value})
    }

    // A line becomes a subtask, a style, a divider or a link.
    this.line = (to, index, extra = {}) => {
      clearTimeout(this.timer)
      this.timer = null
      const text = el.value
      this.sent = text
      this.closeMenu()
      if (to === "subtask") return this.drawSubtask(text, index, extra)
      this.pushEvent("page_line", {block: el.dataset.block, end: el.dataset.end === "1", text, line: index, to, ...extra}, reply => {
        // A subtask splits the block: it keeps the lines above. The redraw
        // leaves this field alone while it has the focus, so it's set here
        // (else the "[] " line would stay in the writing).
        if (to === "subtask" && reply && reply.focus && el.value === text) {
          el.value = this.sent = text.split("\n").slice(0, index).join("\n")
          this.grow()
          this.gutter()
        }
        focusFromReply(reply)
      })
    }

    el.addEventListener("focus", () => this.pushEvent("begin_page", {block: el.dataset.block}))
    el.addEventListener("blur", () => {
      this.save()
      this.unselect()
      setTimeout(() => this.closeMenu(), 150)
      this.pushEvent("end_page", {block: el.dataset.block})
    })

    el.addEventListener("input", e => {
      this.grow()
      this.gutter()
      if (this.menu) this.filterMenu()
      if (e.inputType === "insertText" && e.data === " " && this.typedPrefix()) return
      if (e.inputType === "insertText" && e.data === "/") {
        const line = caretLine(el)
        if (line.text === "/") this.openMenu()
      }
      clearTimeout(this.timer)
      this.timer = setTimeout(this.save, 600)
    })

    el.addEventListener("paste", e => {
      const raw = e.clipboardData && e.clipboardData.getData("text/plain") || ""
      const pasted = raw.trim()
      const line = caretLine(el)
      if (line.text.trim() === "" && address.test(pasted)) return setTimeout(() => this.line("link", caretLine(el).index), 0)
      if (!/[\r\n]/.test(pasted)) return
      // Lines of Markdown: the server makes them blocks at the caret (Wx.PageBlocks.pasting),
      // or says they're plain lines, which go in here as they are.
      e.preventDefault()
      const start = el.selectionStart, end = el.selectionEnd
      clearTimeout(this.timer)
      this.timer = null
      this.closeMenu()
      const payload = {block: el.dataset.block, end: el.dataset.end === "1", before: el.value.slice(0, start), after: el.value.slice(end), pasted: raw}
      this.pushEvent("page_paste", payload, reply => {
        if (!reply || reply.plain) {
          el.setRangeText(raw, start, end, "end")
          el.dispatchEvent(new Event("input", {bubbles: true}))
          return
        }
        if (typeof reply.text === "string" && document.activeElement === el) {
          el.value = this.sent = reply.text
          this.grow()
          this.gutter()
        }
        focusFromReply(reply)
      })
    })

    el.addEventListener("keydown", e => this.keydown(e))
  },

  // The line `index` of `text` as a subtask, drawn now (see the top): this
  // field keeps the lines above, the subtask follows, then a field with the
  // lines after; the caret goes into the subtask's title ("[] ", extra.focus
  // "row") or the field after (Return after "[ ] title").
  drawSubtask(text, index, extra) {
    const el = this.el
    const page = el.closest(".wx-page")
    const template = page && page.querySelector(".wx-subtask:not([data-draft])")
    const lines = text.split("\n")
    const parts = splitForSubtask(lines, index)
    const row = uuidv7(), afterId = uuidv7()
    const payload = {block: el.dataset.block, end: el.dataset.end === "1", text, line: index, to: "subtask", row, after_id: afterId, ...extra}
    if (!page) return this.pushEvent("page_line", payload, focusFromReply)

    const wrap = el.closest(".wx-page-textwrap")
    const subtask = template ? draft(template, template.dataset.row, row) : blankSubtask(row)
    const title = subtask.querySelector("input[name=title]")
    title.value = parts.title
    title.setAttribute("value", parts.title)
    const box = subtask.querySelector("input[type=checkbox]")
    if (box) box.checked = parts.done
    subtask.classList.toggle("wx-done", parts.done)
    const after = draft(wrap, el.dataset.block, afterId)
    const afterField = after.querySelector("textarea")
    afterField.removeAttribute("data-end")
    afterField.removeAttribute("placeholder")
    afterField.value = parts.after
    wrap.after(subtask, after)

    el.value = this.sent = parts.before
    this.grow()
    this.gutter()
    afterField.style.height = "auto"
    afterField.style.height = afterField.scrollHeight + "px"

    page.dispatchEvent(new CustomEvent("wx:page-push", {detail: {
      event: "page_line", payload,
      drafts: [{el: title, id: "page-sub-title-" + row}, {el: afterField, id: "page-text-" + afterId}]
    }}))
    const target = extra.focus === "row" ? title : afterField
    target.focus()
    const at = extra.focus === "row" ? target.value.length : 0
    target.setSelectionRange(at, at)
  },

  // "[] " or a style's prefix typed at the start of a line.
  typedPrefix() {
    const el = this.el
    if (el.selectionStart !== el.selectionEnd) return false
    const line = caretLine(el)
    const before = el.value.slice(line.start, el.selectionStart)

    if (subtaskPrefix.test(before)) {
      // The subtask's block at once, the caret in its title (the line's words, if it has some).
      this.line("subtask", line.index, {focus: "row"})
      return true
    }

    const style = stylePrefixes[before]
    const current = el.dataset.style
    if (style && (!current || (current === "bullet" && style !== "bullet"))) {
      this.line(style, line.index)
      return true
    }
    return false
  },

  keydown(e) {
    const el = this.el

    // A block selected by Backspace (or ← or ↑): Backspace or Delete again deletes it, Return
    // makes an empty line above it; any other key leaves it.
    if (this.selected) {
      if (e.key === "Enter") {
        e.preventDefault()
        const {kind, id} = this.selected
        this.unselect()
        this.save()
        this.pushEvent("page_write_above", {kind, id}, focusFromReply)
        return
      }
      if (e.key === "Backspace" || e.key === "Delete") {
        e.preventDefault()
        const {kind, id} = this.selected
        this.unselect()
        this.pushEvent("page_delete", {kind, id}, focusFromReply)
        return
      }
      if (!["Shift", "Meta", "Control", "Alt"].includes(e.key)) this.unselect()
    }

    if (this.menu && this.menuKey(e)) return
    if (e.isComposing) return

    if (nests(el.dataset.style)) {
      if (e.key === "Tab" && !e.metaKey && !e.altKey && !e.ctrlKey) {
        e.preventDefault()
        this.indent(e.shiftKey ? -1 : 1)
        return
      }
      const line = caretLine(el)
      const level = levelOf(line.text)
      const atWords = el.selectionStart === el.selectionEnd && el.selectionStart <= line.start + level
      if (level > 0 && el.selectionStart === el.selectionEnd) {
        if (e.key === "Backspace" && atWords) {
          e.preventDefault()
          this.indent(-1)
          return
        }
        if (e.key === "Enter" && !e.shiftKey && !subtaskLine.test(line.text) && !emptySubtaskLine.test(line.text)) {
          // The next item is as deep; an empty one goes a level up.
          e.preventDefault()
          if (line.text.length === level) this.indent(-1)
          else typeOver(el, el.selectionStart, el.selectionStart, "\n" + "\t".repeat(level))
          return
        }
        if (e.key === "ArrowLeft" && atWords && !e.shiftKey && !e.metaKey && !e.altKey) {
          // Past the tabs: the end of the line above, or the block above.
          e.preventDefault()
          if (line.start > 0) el.setSelectionRange(line.start - 1, line.start - 1)
          else this.selectPrevious()
          return
        }
      }
    }
    if (el.selectionStart !== el.selectionEnd) return

    if (["ArrowLeft", "ArrowUp"].includes(e.key) && !e.shiftKey && !e.metaKey && !e.altKey && el.selectionStart === 0 && this.selectPrevious()) {
      e.preventDefault()
      return
    }

    if (e.key === "Backspace" && el.selectionStart === 0) {
      if (this.selectPrevious()) {
        e.preventDefault()
        return
      }
      if (["heading", "subheading", "quote"].includes(el.dataset.style)) {
        e.preventDefault()
        this.save()
        this.pushEvent("page_style", {block: el.dataset.block, style: null}, focusFromReply)
      }
      return
    }

    if (e.key !== "Enter" || e.shiftKey) return
    const line = caretLine(el)
    const trimmed = line.text.trim()

    if (subtaskLine.test(line.text)) {
      e.preventDefault()
      this.line("subtask", line.index)
    } else if (emptySubtaskLine.test(line.text) && trimmed !== "") {
      // Return on an empty subtask line: back to writing.
      e.preventDefault()
      el.value = el.value.slice(0, line.start) + el.value.slice(line.start + line.text.length)
      el.setSelectionRange(line.start, line.start)
      this.grow()
      this.save()
    } else if (trimmed === "---") {
      e.preventDefault()
      this.line("divider", line.index)
    } else if (address.test(trimmed)) {
      e.preventDefault()
      this.line("link", line.index)
    } else if (["bullet", "number", "quote"].includes(el.dataset.style) && line.text === "" && line.index === line.lines.length - 1) {
      // Return on an empty last item ends the list (or quote).
      e.preventDefault()
      clearTimeout(this.timer)
      this.sent = el.value
      this.pushEvent("page_end_list", {block: el.dataset.block, text: el.value}, focusFromReply)
    }
  },

  // Tab and Shift+Tab: the caret's item, or each one in the selection, a level deeper or less.
  indent(by) {
    const el = this.el
    let from = el.selectionStart, to = el.selectionEnd
    const start = el.value.lastIndexOf("\n", from - 1) + 1
    // A line the selection only touches with its end isn't in it.
    let last = to
    const lastStart = el.value.lastIndexOf("\n", to - 1) + 1
    if (lastStart > start && to <= lastStart + levelOf(el.value.slice(lastStart))) last = lastStart - 1
    const stop = el.value.indexOf("\n", last)
    const end = stop === -1 ? el.value.length : stop
    const was = el.value.slice(start, end)
    let at = start
    let [a, b] = [from, to]
    const now = was.split("\n").map(text => {
      const level = levelOf(text)
      const step = by > 0 ? (level < deepest ? 1 : 0) : (level > 0 ? -1 : 0)
      // The ends stay where they were in the words.
      if (from > at || at === start) a += step
      if (to > at || at === start) b += step
      at += text.length + 1
      return step > 0 ? "\t" + text : step < 0 ? text.slice(1) : text
    }).join("\n")
    if (now === was) return
    typeOver(el, start, end, now)
    a = Math.max(start, a)
    el.setSelectionRange(a, Math.max(a, b))
    this.settle()
  },

  // Selects the block drawn just before this field (its ring); false if there's none.
  selectPrevious() {
    const prev = this.el.dataset.prevDom && document.getElementById(this.el.dataset.prevDom)
    if (!prev) return false
    clearSelected()
    prev.classList.add("wx-selected")
    this.selected = {kind: this.el.dataset.prevKind, id: this.el.dataset.prevId}
    return true
  },

  unselect() {
    this.selected = null
    clearSelected()
  },

  // ── The / menu ──
  openMenu() {
    this.closeMenu()
    const menu = document.createElement("div")
    menu.className = "wx-menu wx-slash-menu"
    menu.setAttribute("role", "listbox")
    menu.id = this.el.id + "-slash"
    this.el.parentElement.appendChild(menu)
    this.menu = {el: menu, index: 0, items: menuItems}
    this.filterMenu()
  },

  closeMenu() {
    if (this.menu) this.menu.el.remove()
    this.menu = null
  },

  filterMenu() {
    const line = caretLine(this.el)
    if (!line.text.startsWith("/")) return this.closeMenu()
    const q = line.text.slice(1).toLowerCase()
    const items = menuItems.filter(i => i.label.toLowerCase().includes(q))
    if (items.length === 0) return this.closeMenu()
    this.menu.items = items
    this.menu.index = Math.min(this.menu.index, items.length - 1)
    this.menu.el.replaceChildren(...items.map((item, i) => {
      const b = document.createElement("button")
      b.type = "button"
      b.textContent = item.label
      if (item.hint) {
        const hint = document.createElement("kbd")
        hint.textContent = item.hint
        b.appendChild(hint)
      }
      b.setAttribute("role", "option")
      if (i === this.menu.index) b.classList.add("wx-active")
      b.addEventListener("mousedown", ev => { ev.preventDefault(); this.pick(item) })
      return b
    }))
  },

  menuKey(e) {
    const m = this.menu
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault()
      m.index = (m.index + (e.key === "ArrowDown" ? 1 : m.items.length - 1)) % m.items.length
      this.filterMenu()
      return true
    }
    if (e.key === "Enter" || e.key === "Tab") {
      e.preventDefault()
      this.pick(m.items[m.index])
      return true
    }
    if (e.key === "Escape") {
      e.preventDefault()
      this.closeMenu()
      return true
    }
    return false
  },

  // The / line goes; then what was picked.
  pick(item) {
    const el = this.el
    const line = caretLine(el)
    const replace = text => {
      el.value = el.value.slice(0, line.start) + text + el.value.slice(line.start + line.text.length)
      el.setSelectionRange(line.start + text.length, line.start + text.length)
      this.grow()
    }
    this.closeMenu()

    switch (item.to) {
      case "subtask":
        // As "[] ": the line becomes the subtask's block, the caret in its title.
        replace("")
        this.line("subtask", line.index, {focus: "row"})
        break
      case "link": {
        const url = window.prompt("Address")
        replace("")
        if (url && url.trim()) this.line("link", line.index, {url: url.trim()})
        else this.save()
        break
      }
      case "email": {
        const to = window.prompt("Email address")
        replace("")
        if (to && to.trim()) this.line("link", line.index, {url: "mailto:" + to.trim().replace(/^mailto:/i, "")})
        else this.save()
        break
      }
      case "photo":
      case "file":
        replace("")
        this.save()
        document.querySelector("#file-upload input[type=file]")?.click()
        break
      default:
        replace("")
        this.line(item.to, line.index)
    }
  },

  // Redrawn from the server (not while typing: LiveView leaves a focused field alone).
  updated() {
    if (document.activeElement !== this.el) this.sent = this.el.value
    this.grow()
    this.gutter()
  },

  destroyed() {
    this.closeMenu()
    this.sized?.disconnect()
    document.removeEventListener("selectionchange", this.settle)
  },

  grow() {
    this.el.style.height = "auto"
    this.el.style.height = this.el.scrollHeight + "px"
  },

  // A list's markers, one a line, each as tall as its line is drawn (a long one wraps).
  gutter() {
    const el = this.el
    const gutter = el.parentElement.querySelector(".wx-page-gutter")
    if (!gutter) return
    const tall = lineHeights(el)
    gutter.replaceChildren(...markers(el.value, el.dataset.style).map(({level, mark}, i) => {
      const li = document.createElement("li")
      li.textContent = mark
      li.style.setProperty("--level", level)
      li.style.height = tall[i] + "px"
      return li
    }))
  },
}

// How tall each line of a field is drawn: its words in a copy of the field that isn't seen.
function lineHeights(el) {
  const css = getComputedStyle(el)
  const copy = document.createElement("div")
  copy.setAttribute("aria-hidden", "true")
  for (const p of ["font", "lineHeight", "letterSpacing", "tabSize", "paddingLeft", "paddingRight", "boxSizing", "overflowWrap", "wordBreak"]) copy.style[p] = css[p]
  Object.assign(copy.style, {position: "absolute", visibility: "hidden", left: "0", top: "0", width: el.clientWidth + "px", whiteSpace: "pre-wrap"})
  for (const text of el.value.split("\n")) {
    const line = document.createElement("div")
    line.textContent = text === "" ? "\u200b" : text
    copy.append(line)
  }
  el.parentElement.append(copy)
  const tall = Array.from(copy.children, line => line.getBoundingClientRect().height)
  copy.remove()
  return tall
}

// A subtask, file, link or divider on the page: its actions on
// right-click (the menu the server draws inside it), and from its ⋯ where
// there's no mouse.
export const PageBlock = {
  mounted() {
    this.menu = () => this.el.querySelector(":scope > .wx-page-menu")
    this.close = () => {
      const menu = this.menu()
      if (menu) { onTop(menu, false); menu.hidden = true }
      document.removeEventListener("click", this.close)
      document.removeEventListener("keydown", this.escape)
    }
    // (Only the menu: what it lies over stays open.)
    this.escape = e => { if (e.key === "Escape") { e.preventDefault(); this.close() } }

    // Write Above, in the menu.
    this.el.addEventListener("wx:write-above", e => this.pushEvent("page_write_above", e.detail, focusFromReply))

    this.open = (x, y) => {
      const menu = this.menu()
      document.querySelectorAll(".wx-page-menu").forEach(m => { onTop(m, false); m.hidden = true })
      menu.hidden = false
      onTop(menu, matchMedia("(hover: none)").matches)
      // All of it in the window.
      const room = (at, size, window) => Math.max(8, Math.min(at, window - size - 8))
      menu.style.left = room(x, menu.offsetWidth, window.innerWidth) + "px"
      menu.style.top = room(y, menu.offsetHeight, window.innerHeight) + "px"
      setTimeout(() => {
        document.addEventListener("click", this.close)
        document.addEventListener("keydown", this.escape)
      }, 0)
    }
    this.el.addEventListener("contextmenu", e => {
      if (!this.menu()) return
      e.preventDefault()
      this.open(e.clientX, e.clientY)
    })
    this.el.addEventListener("click", e => {
      const more = e.target.closest(".wx-page-more")
      if (!more || !this.menu()?.hidden) return
      const at = more.getBoundingClientRect()
      this.open(at.left, at.bottom)
    })
  },

  destroyed() {
    document.removeEventListener("click", this.close)
    document.removeEventListener("keydown", this.escape)
  },
}

// What "[ ] title" on line `index` becomes: the writing above and below it,
// and the subtask's title and tick (as Wx.PageBlocks.subtask_line reads it).
export function splitForSubtask(lines, index) {
  const raw = lines[index] || ""
  const m = raw.match(/^\s*(?:-\s*)?\[( |x|X)?\]\s*(.*)$/)
  return {
    before: lines.slice(0, index).join("\n"),
    after: lines.slice(index + 1).join("\n"),
    title: m ? m[2].trim() : raw.trim(),
    done: !!(m && m[1] && m[1].toLowerCase() === "x"),
  }
}

// A subtask's block to type in when the page has none to copy.
function blankSubtask(row) {
  const div = document.createElement("div")
  div.className = "wx-page-block wx-subtask"
  div.id = "page-sub-opt-" + row
  div.dataset.draft = "1"
  div.innerHTML = `<input type="checkbox" aria-label="Toggle"><form class="wx-grow"><input name="title" aria-label="Subtask" data-page-sub="1"></form>`
  div.querySelector("input[name=title]").id = "page-sub-title-opt-" + row
  div.querySelector("input[name=title]").dataset.id = row
  return div
}

// The page (the blocks' container). Pushes the events that change its
// shape while it's drawn ahead of the server (see the top), so LiveView
// locks it until each reply, then moves what was typed into drafts into
// the server's fields. A subtask's title: Return at its end starts the
// next subtask (drawn at once); Return on an emptied title, or Backspace at
// its start, turns it back into writing.
export const Page = {
  mounted() {
    // A selection across blocks (page_select.js).
    attach(this)
    // Drafts waiting for their real field: {el: the draft's field, id: the real field's id, start}.
    this.drafts = []
    this.el.addEventListener("wx:page-push", e => this.push(e.detail))
    this.el.addEventListener("keydown", e => {
      const el = e.target
      if (!(el instanceof HTMLInputElement) || !el.matches("input[data-page-sub]")) return
      if (e.isComposing || el.selectionStart !== el.selectionEnd) return
      if (e.key === "Enter" && !e.shiftKey && el.selectionStart === el.value.length) {
        e.preventDefault()
        if (el.value.trim() === "") return this.push({event: "page_subtask_return", payload: {id: el.dataset.id, title: el.value}, focus: true})
        this.nextSubtask(el)
      } else if (e.key === "Backspace" && el.selectionStart === 0) {
        e.preventDefault()
        this.push({event: "page_subtask_unwrap", payload: {id: el.dataset.id, title: el.value}, focus: true})
      }
    })
  },

  // Return at the end of a subtask's title: the next one drawn below it, the caret in it.
  nextSubtask(el) {
    const block = el.closest(".wx-subtask")
    const row = uuidv7()
    const next = draft(block, el.dataset.id, row)
    const title = next.querySelector("input[name=title]")
    title.value = ""
    title.setAttribute("value", "")
    const box = next.querySelector("input[type=checkbox]")
    if (box) box.checked = false
    block.after(next)
    this.push({event: "page_subtask_return", payload: {id: el.dataset.id, title: el.value, next: row}, drafts: [{el: title, id: "page-sub-title-" + row}]})
    title.focus()
  },

  updated() {
    this.redrawRange()
  },

  destroyed() {
    this.detach()
  },

  push({event, payload, drafts = [], focus = false}) {
    // What each draft started with: only what's typed after is moved over.
    this.drafts.push(...drafts.map(d => ({...d, start: d.el.value})))
    this.pushEvent(event, payload, reply => {
      this.settle()
      if (focus) focusFromReply(reply)
    })
  },

  // Each draft the redraw has replaced: what was typed in it goes into the
  // server's field (which saves it as typing would), and the caret too if
  // it was there. A draft with no field to go to (the write failed) is
  // dropped: the page shows what the server has.
  settle() {
    this.drafts = this.drafts.filter(({el: draftEl, id: realId, start}) => {
      if (draftEl.isConnected) return true
      const real = document.getElementById(realId)
      const active = document.activeElement
      const lostFocus = !active || active === document.body
      if (real && draftEl.value !== real.value && draftEl.value !== start) {
        real.value = draftEl.value
        real.dispatchEvent(new Event("input", {bubbles: true}))
      }
      if (real && lostFocus && draftEl.dataset.focused === "1") {
        real.focus()
        const at = Math.min(draftEl.dataset.caret == null ? real.value.length : +draftEl.dataset.caret, real.value.length)
        real.setSelectionRange(at, at)
      }
      return false
    })
  },
}

// Where the caret is in each draft, and whether it has it (read after the redraw takes it away).
for (const type of ["focusin", "input", "keyup", "mouseup"]) {
  document.addEventListener(type, e => {
    const el = e.target
    if (el && el.closest && el.closest("[data-draft]") && typeof el.selectionStart === "number") {
      el.dataset.focused = "1"
      el.dataset.caret = el.selectionStart
    }
  }, true)
}
document.addEventListener("focusout", e => {
  const el = e.target
  if (el && el.closest && el.closest("[data-draft]") && e.relatedTarget) el.dataset.focused = "0"
})
