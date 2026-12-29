// The to-do list's interactions on the web: clicks with modifier keys
// (⌘ toggles one in the selection, ⇧ selects a range), drag to reorder,
// drag onto a list in the sidebar to move, keyboard shortcuts, sounds.
import {PHONE} from "./phone"

// ⌘ on a Mac, Ctrl elsewhere: the page draws both names and CSS shows this platform's.
const isMac = /mac|iphone|ipad/i.test(navigator.userAgentData?.platform || navigator.platform || navigator.userAgent)
document.documentElement.dataset.platform = isMac ? "mac" : "other"

// A finger on a phone: no dragging there (a long press would start one over the scrolling,
// and nothing scrolls along under it). The list's Sort says the order.
const noDragging = e => {
  if (!matchMedia(PHONE).matches || !matchMedia("(pointer: coarse)").matches) return false
  e.preventDefault()
  return true
}

const isTyping = el => el && (el.tagName === "INPUT" || el.tagName === "TEXTAREA" || el.tagName === "SELECT" || el.isContentEditable)

// A row's menu stays in the window: drawn where the click was, it moves in from an edge it would cross.
export const RowMenu = {
  mounted() { this.fit() },
  updated() { this.fit() },
  fit() {
    const room = (at, size, window) => Math.max(8, Math.min(at, window - size - 8))
    this.el.style.left = room(parseInt(this.el.style.left), this.el.offsetWidth, window.innerWidth) + "px"
    this.el.style.top = room(parseInt(this.el.style.top), this.el.offsetHeight, window.innerHeight) + "px"
    this.el.querySelector("button")?.focus({preventScroll: true})
  },
}

// The to-dos being dragged, and the list (its Rows hook) they're dragged from: other lists that are
// open, and the sidebar, take them too.
let dragged = null
const dropMarks = ["wx-drop-before", "wx-drop-after", "wx-drop-section", "wx-drop-list"]
const clearRows = within => within.querySelectorAll(dropMarks.map(m => ".wx-main ." + m).join(",")).forEach(r => r.classList.remove(...dropMarks))

// A right-click on a row of the Trash opens its menu (WxWeb.TrashPage).
export const TrashRows = {
  mounted() {
    this.el.addEventListener("contextmenu", e => {
      const row = e.target.closest("[data-trashed]")
      // Words selected in an open item: the browser's menu, to copy them.
      if (!row || (e.target.closest(".wx-trash-read") && !getSelection().isCollapsed)) return
      e.preventDefault()
      this.pushEvent("trash_menu", {id: row.dataset.trashed, x: e.clientX, y: e.clientY})
    })
  },
}

export const Rows = {
  mounted() {
    // A right-click (or a Mac's control-click, which some browsers follow with a click)
    // opens the browser's menu, never the to-do.
    let menuClick = false
    this.el.addEventListener("pointerdown", () => { menuClick = false })
    // A right-click on a row opens its menu (the server's: AppLive row_menu_items); in a field
    // or on a link, the browser's (to copy, paste, open in a new tab).
    this.el.addEventListener("contextmenu", e => {
      menuClick = true
      const row = e.target.closest("li[data-id]")
      if (!row || e.target.closest("input, textarea, select, a")) return
      e.preventDefault()
      this.pushEvent("row_menu", {id: row.dataset.id, x: e.clientX, y: e.clientY})
    })
    this.el.addEventListener("click", e => {
      if (menuClick || e.button !== 0) return
      if (e.target.closest("input, button, a, select, textarea")) return
      const row = e.target.closest("li[data-id]")
      if (!row) return
      this.pushEvent("row_click", {id: row.dataset.id, meta: e.metaKey || e.ctrlKey, shift: e.shiftKey})
    })
    // Drag to reorder: a line between two rows shows where the to-do goes
    // (above the first row, or below the last).
    const nextRow = row => {
      let next = row.nextElementSibling
      while (next && !next.matches("li[data-id]")) next = next.nextElementSibling
      return next
    }
    // Where a drop over this row goes: the id it lands before (null: the end),
    // and which edge of the row the line is on.
    const spot = (row, e) => {
      const rect = row.getBoundingClientRect()
      if (e.clientY < rect.top + rect.height / 2) return {before: row.dataset.id, edge: "wx-drop-before"}
      return {before: nextRow(row)?.dataset.id ?? null, edge: "wx-drop-after"}
    }
    const clear = () => clearRows(document)
    // To-dos from another open list: where they'd go here. A place between two rows, a section, or the
    // list as a whole where its order isn't one to change. `mark` is what shows it, null when they can't.
    const landing = e => {
      if (!dragged || dragged.rows === this || !this.el.dataset.takes) return null
      // A smart list has no place of its own to give them.
      const places = this.el.dataset.takes === "place"
      const section = e.target.closest("section[data-drops=true]"), row = e.target.closest("li[data-id]")
      const to = section ? {section: section.dataset.section} : {}
      if (places && row && (section ? this.el.dataset.reorderInGroup === "true" : this.el.dataset.reorder === "true")) {
        const {before, edge} = spot(row, e)
        return {el: row, mark: edge, to: before ? {...to, before} : to}
      }
      if (section) return {el: section, mark: "wx-drop-section", to}
      // Under the last row: at the end.
      const last = places && this.el.dataset.reorder === "true" && [...this.el.querySelectorAll("li[data-id]:not(.wx-done)")].pop()
      return last ? {el: last, mark: "wx-drop-after", to: nextRow(last) ? {before: nextRow(last).dataset.id} : {}} : {el: this.el, mark: "wx-drop-list", to}
    }
    // Over this row, a drop reorders: ungrouped where the list has an order to change, or grouped
    // within the dragged to-do's own section where that's allowed (data-reorder-in-group).
    const reorders = row => this.from
      ? this.el.dataset.reorderInGroup === "true" && row.closest("section[data-section]")?.dataset.section === this.from
      : this.el.dataset.reorder === "true"
    // Grouped: another section a dragged to-do can go to (it changes so it belongs there), or null.
    const sectionFor = e => {
      const section = e.target.closest("section[data-drops=true]")
      return this.from && section && section.dataset.section !== this.from ? section : null
    }
    this.el.addEventListener("dragstart", e => {
      if (noDragging(e)) return
      const row = e.target.closest("li[data-id]")
      if (!row) return
      e.dataTransfer.setData("application/x-wx-task", row.dataset.id)
      e.dataTransfer.effectAllowed = "move"
      this.dragging = row.dataset.id
      this.from = row.closest("section[data-section]")?.dataset.section ?? null
      // Dragging one of the selected to-dos takes them all, each from the section it's in.
      const rows = row.matches(".wx-multi") ? [...this.el.querySelectorAll("section li.wx-multi")] : [row]
      this.taken = rows.map(r => ({id: r.dataset.id, from: r.closest("section[data-section]")?.dataset.section}))
      const all = row.matches(".wx-multi") ? [...this.el.querySelectorAll("li.wx-multi")] : [row]
      dragged = {rows: this, ids: [...new Set(all.map(r => r.dataset.id))]}
      row.classList.add("wx-dragging")
    })
    this.el.addEventListener("dragend", e => {
      e.target.closest("li")?.classList.remove("wx-dragging")
      this.dragging = this.from = dragged = null
      clear()
    })
    this.el.addEventListener("dragover", e => {
      if (dragged && dragged.rows !== this) {
        const there = landing(e)
        clear()
        if (!there) return
        e.preventDefault()
        there.el.classList.add(there.mark)
        return
      }
      const section = sectionFor(e)
      if (section) {
        e.preventDefault()
        clear()
        section.classList.add("wx-drop-section")
        return
      }
      if (this.from) clear()
      const row = e.target.closest("li[data-id]")
      if (!row || !reorders(row)) return
      e.preventDefault()
      const {before, edge} = spot(row, e)
      clear()
      // No line where the drop wouldn't move it: on itself, or right next to it.
      const own = this.dragging && this.el.querySelector(`li[data-id="${this.dragging}"]`)
      if (row === own || before === this.dragging || (own && before === (nextRow(own)?.dataset.id ?? null))) return
      row.classList.add(edge)
    })
    // Leaving the rows (not just moving between them) takes the line away.
    this.el.addEventListener("dragleave", e => { if (!this.el.contains(e.relatedTarget)) clear() })
    this.el.addEventListener("drop", e => {
      if (dragged && dragged.rows !== this) {
        const there = landing(e)
        clear()
        if (!there) return
        e.preventDefault()
        this.pushEvent("take", {ids: dragged.ids, ...there.to})
        dragged = null
        return
      }
      const section = sectionFor(e)
      if (section) {
        e.preventDefault()
        clear()
        this.pushEvent("drop_in_group", {items: this.taken, to: section.dataset.section})
        return
      }
      const id = e.dataTransfer.getData("application/x-wx-task")
      const row = e.target.closest("li[data-id]")
      if (!row || !reorders(row)) return
      clear()
      if (!id) return
      e.preventDefault()
      const {before} = spot(row, e)
      if (row.dataset.id === id || before === id) return
      // Within its own section (grouped): before the one it lands above there (none: the section's end).
      if (this.from) return this.pushEvent("reorder_in_group", before ? {id, section: this.from, before} : {id, section: this.from})
      this.pushEvent("reorder", before ? {id, before} : {id})
    })
  }
}

// Presence: this tab is idle when it's hidden or nobody has touched it for five
// minutes; it tells the server when that changes (others see a yellow ring).
export const Idle = {
  mounted() {
    this.idle = false
    const set = idle => { if (idle !== this.idle) { this.idle = idle; this.pushEvent("idle", {idle}) } }
    const wake = () => {
      clearTimeout(this.timer)
      this.timer = setTimeout(() => set(true), 5 * 60 * 1000)
      if (!document.hidden) set(false)
    }
    this.wake = wake
    this.onVisible = () => document.hidden ? set(true) : wake()
    this.events = ["pointerdown", "keydown", "wheel", "pointermove"]
    this.events.forEach(e => window.addEventListener(e, wake, {passive: true}))
    document.addEventListener("visibilitychange", this.onVisible)
    wake()
  },
  reconnected() { if (this.idle) this.pushEvent("idle", {idle: true}) },
  destroyed() {
    clearTimeout(this.timer)
    this.events.forEach(e => window.removeEventListener(e, this.wake))
    document.removeEventListener("visibilitychange", this.onVisible)
  }
}

// A modal <dialog> (the dialog component): open as a modal, so the page behind
// dims and focus stays inside; Esc and a click on the backdrop ask the server to
// close it (data-close), which removes it.
export const Dialog = {
  mounted() {
    this.opener = document.activeElement
    if (!this.el.open) this.el.showModal()
    this.el.addEventListener("cancel", e => { e.preventDefault(); this.pushEvent(this.el.dataset.close, {}) })
    // A click on the dialog element itself (not its contents) is on the backdrop.
    this.el.addEventListener("click", e => { if (e.target === this.el) this.pushEvent(this.el.dataset.close, {}) })
  },
  updated() { if (!this.el.open) this.el.showModal() },
  // Settings gives the focus back to what opened it.
  destroyed() { if (this.el.matches(".wx-settings") && document.contains(this.opener)) this.opener.focus() }
}

// The sidebar, as on the Mac: to-dos dropped on a list move there; dropped on
// Starred, Today or Assigned to me they're starred, due today or yours. Lists
// and folders drag to reorder (a line shows where): among their own group
// (the top level, or a folder's lists), a list from a private folder out to the
// top level, or a list onto the middle of a private folder to file it there.
export const Sidebar = {
  mounted() {
    // A Shift-click (or Shift+Return) on a list opens it beside the others, or closes it; a right-click
    // has its menu. On a phone there's one list at a time.
    const place = e => !matchMedia(PHONE).matches && e.target.closest("a[data-place]")?.dataset.place
    const beside = e => e.shiftKey && !e.metaKey && !e.ctrlKey && !e.altKey && place(e)
    // Shift would select the words up to here.
    this.el.addEventListener("mousedown", e => { if (beside(e)) e.preventDefault() })
    // An Option-click on a folder opens its lists side by side.
    this.el.addEventListener("click", e => {
      const folder = e.altKey && !matchMedia(PHONE).matches && e.target.closest(".wx-folder")
      if (folder) this.pushEvent("open_folder", {id: folder.dataset.sidebarId})
    })
    this.el.addEventListener("click", e => {
      if (!beside(e)) return
      e.preventDefault()
      this.pushEvent("toggle_beside", {place: place(e)})
    })
    this.el.addEventListener("contextmenu", e => {
      // A saved search has a menu too, and isn't opened beside others.
      const saved = !matchMedia(PHONE).matches && e.target.closest("a[data-saved]")?.dataset.saved
      if (!place(e) && !saved) return
      e.preventDefault()
      this.pushEvent("nav_menu", {place: saved ? "saved:" + saved : place(e), x: e.clientX, y: e.clientY})
    })
    const TASK = "application/x-wx-task", ITEM = "application/x-wx-sidebar"
    const marks = ["wx-drop-target", "wx-drop-before", "wx-drop-after", "wx-drop-into"]
    const clear = () => this.el.querySelectorAll(marks.map(m => "." + m).join(",")).forEach(el => el.classList.remove(...marks))
    // What a drop here would do: the row to mark, its mark, and the event to send (null: nothing).
    const plan = e => {
      const types = e.dataTransfer.types
      if (types.includes(TASK)) {
        const list = e.target.closest("[data-list-id]")
        if (list) return {el: list, mark: "wx-drop-target", event: "drop_on_list", params: {list_id: list.dataset.listId}}
        const smart = e.target.closest("[data-smart]")
        if (smart) return {el: smart, mark: "wx-drop-target", event: "drop_on_smart", params: {kind: smart.dataset.smart}}
        return null
      }
      if (!types.includes(ITEM) || !this.dragging) return null
      const row = e.target.closest("[data-sidebar-id]")
      if (!row || row === this.dragging) return null
      const d = this.dragging.dataset, r = row.dataset
      const rect = row.getBoundingClientRect()
      const y = (e.clientY - rect.top) / rect.height
      if (r.sidebarKind === "private_folder" && d.sidebarKind === "list" && !d.sidebarGroup.startsWith("shared:") && y > 0.25 && y < 0.75)
        return {el: row, mark: "wx-drop-into", event: "sidebar_into_folder", params: {id: d.sidebarId, folder: r.sidebarId}}
      const fits = r.sidebarGroup === d.sidebarGroup || (r.sidebarGroup === "top" && d.sidebarKind === "list" && d.sidebarGroup.startsWith("folder:"))
      if (!fits) return null
      const edge = y < 0.5 ? "before" : "after"
      return {el: row, mark: "wx-drop-" + edge, event: "sidebar_move",
              params: {kind: d.sidebarKind, id: d.sidebarId, target_kind: r.sidebarKind, target: r.sidebarId, edge}}
    }
    this.el.addEventListener("dragstart", e => {
      if (noDragging(e)) return
      const row = e.target.closest && e.target.closest("[data-sidebar-id]")
      if (!row) return
      e.dataTransfer.setData(ITEM, row.dataset.sidebarId)
      e.dataTransfer.effectAllowed = "move"
      this.dragging = row
      row.classList.add("wx-dragging")
    })
    this.el.addEventListener("dragend", () => {
      this.dragging?.classList.remove("wx-dragging")
      this.dragging = null
      clear()
    })
    this.el.addEventListener("dragover", e => {
      const p = plan(e)
      clear()
      if (!p) return
      e.preventDefault()
      p.el.classList.add(p.mark)
    })
    this.el.addEventListener("dragleave", e => { if (!this.el.contains(e.relatedTarget)) clear() })
    this.el.addEventListener("drop", e => {
      const p = plan(e)
      clear()
      if (!p) return
      e.preventDefault()
      if (p.event === "drop_on_list" || p.event === "drop_on_smart") {
        const id = e.dataTransfer.getData(TASK)
        if (id) this.pushEvent(p.event, {id, ids: dragged?.ids ?? [id], ...p.params})
      } else {
        this.pushEvent(p.event, p.params)
      }
    })
  }
}

// The sidebar folders' ⋯ menus: Esc closes one (the focus back on its ⋯), as
// does a click outside it or anything done from it (a button, a form sent).
const closeFolderMenu = (menu, focus) => {
  menu.removeAttribute("open")
  if (focus) menu.querySelector("summary")?.focus()
}
document.addEventListener("keydown", e => {
  const menu = e.key === "Escape" && e.target.closest?.("details.wx-folder-more[open]")
  if (!menu) return
  e.preventDefault()
  e.stopPropagation()
  closeFolderMenu(menu, true)
}, true)
document.addEventListener("click", e => {
  document.querySelectorAll("details.wx-folder-more[open]").forEach(menu => {
    if (!menu.contains(e.target)) closeFolderMenu(menu, false)
    else if (e.target.closest(".wx-menu button[type=button]")) setTimeout(() => closeFolderMenu(menu, false), 0)
  })
})
document.addEventListener("submit", e => {
  const menu = e.target.closest?.("details.wx-folder-more[open]")
  if (menu) setTimeout(() => closeFolderMenu(menu, false), 0)
})
// One open at a time; one near the bottom of the window opens upwards.
document.addEventListener("toggle", e => {
  if (!e.target.matches?.("details.wx-folder-more[open]")) return
  document.querySelectorAll("details.wx-folder-more[open]").forEach(m => { if (m !== e.target) m.removeAttribute("open") })
  const menu = e.target.querySelector(".wx-menu")
  e.target.classList.toggle("wx-up", e.target.getBoundingClientRect().bottom + 30 + menu.offsetHeight > window.innerHeight)
}, true)

// Browsers have navigator.clipboard only on https (and localhost). A self-hosted server on plain
// http copies the older way, from a field that's there for a moment.
// The topmost open dialog, or the page: what's outside it is dimmed, and can't be selected.
function front() {
  const open = document.querySelectorAll("dialog[open]")
  return open[open.length - 1] || document.body
}
function copyText(value) {
  if (navigator.clipboard) return navigator.clipboard.writeText(value)
  const field = document.createElement("textarea")
  field.value = value
  field.style.cssText = "position: fixed; opacity: 0"
  front().appendChild(field)
  field.select()
  document.execCommand("copy")
  field.remove()
}

// Copy buttons: JS.dispatch("wx:copy", to: input) copies the input's value (invite
// links); JS.dispatch("wx:copy") on an element with data-copy copies that text
// (a link's address, a list as text). Synchronous with the click, as Safari asks.
window.addEventListener("wx:copy", e => {
  const value = e.target.dataset.copy ?? e.target.value
  copyText(value)
  if (e.target.dataset.copy === undefined) e.target.select?.()
  // A copy from a menu closes the menu.
  else e.target.closest("details.wx-more[open]")?.removeAttribute("open")
  // data-copied: a moment's note that it worked (Copy Link's "Copied").
  if (e.target.dataset.copied) {
    const holder = document.getElementById("copied-note")
    const note = document.createElement("div")
    note.className = "wx-toast wx-copied"
    const icon = document.createElement("span")
    icon.className = "icon-checkmark wx-toast-icon"
    const words = document.createElement("span")
    words.className = "wx-toast-words"
    words.textContent = e.target.dataset.copied
    note.append(icon, words)
    // Over the list, as the other messages; over a dialog, in the window's middle.
    const main = document.querySelector("dialog[open]") ? null : (e.target.closest(".wx-main") ?? document.querySelector(".wx-main"))?.getBoundingClientRect()
    if (main?.width) note.style.left = `${main.left + main.width / 2}px`
    holder.replaceChildren(note)
    // A popover: the browser draws it over any open dialog.
    note.popover = "manual"
    note.showPopover?.()
    setTimeout(() => note.remove(), 2000)
  }
})

// A message that goes by itself: after data-seconds, as a click on it does.
export const Toast = {
  mounted() { this.wait() },
  updated() { if (this.el.textContent !== this.words) this.wait() },
  destroyed() { clearTimeout(this.timer) },
  wait() {
    clearTimeout(this.timer)
    this.words = this.el.textContent
    this.timer = setTimeout(() => this.js().exec(this.el.getAttribute("phx-click")), this.el.dataset.seconds * 1000)
  },
}

// Download All (⋯ on an item with several files): each in a frame of its own. As links, each
// would stop the one before it.
window.addEventListener("wx:download-all", e => {
  for (const address of e.target.dataset.files.split(" ")) {
    const frame = document.createElement("iframe")
    frame.hidden = true
    frame.src = address
    document.body.appendChild(frame)
    setTimeout(() => frame.remove(), 60_000)
  }
  e.target.closest("details.wx-more[open]")?.removeAttribute("open")
})

// Keyboard shortcuts (see the ? panel); ignored while typing.
export const Keys = {
  mounted() {
    this.onKey = e => {
      // Settings is over the lists: its keys are its own.
      if (document.querySelector("dialog.wx-settings[open]")) return
      // ⌘K on a Mac, Ctrl+K elsewhere: the command bar, from anywhere (even while typing).
      if ((isMac ? e.metaKey : e.ctrlKey) && !e.altKey && !e.shiftKey && (e.key === "k" || e.key === "K")) {
        e.preventDefault()
        return this.pushEvent("key", {key: "command_bar"})
      }
      if (isTyping(document.activeElement)) {
        if (e.key === "Escape") document.activeElement.blur()
        return
      }
      // ⌘↩: complete the selected to-do.
      if ((e.metaKey || e.ctrlKey) && e.key === "Enter") {
        e.preventDefault()
        return this.pushEvent("key", {key: "complete"})
      }
      // ⌘⌫ on a Mac, Ctrl+Backspace elsewhere (or with Delete): delete the selected to-dos, asked first.
      // Plain Backspace and Delete do nothing to them.
      if ((isMac ? e.metaKey : e.ctrlKey) && !e.altKey && !e.shiftKey && (e.key === "Backspace" || e.key === "Delete")) {
        e.preventDefault()
        return this.pushEvent("key", {key: "delete"})
      }
      if (e.metaKey || e.ctrlKey || e.altKey) return
      // Tab nests the selected to-do under the one above (only with one selected).
      if (e.key === "Tab" && !e.shiftKey && document.querySelector(".wx-task.wx-selected")) {
        e.preventDefault()
        return this.pushEvent("key", {key: "Tab"})
      }
      // Esc closes an open menu, and only that.
      if (e.key === "Escape") {
        if (e.defaultPrevented || document.querySelector(".wx-row-menu")) return
        const menu = [...document.querySelectorAll("details.wx-more[open]")].pop()
        if (menu) {
          e.preventDefault()
          menu.removeAttribute("open")
          return menu.querySelector("summary")?.focus()
        }
      }
      const keys = ["j", "k", "x", "s", "e", "n", "/", "?", "Escape", "ArrowUp", "ArrowDown"]
      if (!keys.includes(e.key)) return
      e.preventDefault()
      this.pushEvent("key", {key: e.key})
    }
    window.addEventListener("keydown", this.onKey)
    // Focus a field; one inside a closed menu (the sidebar's New List) opens it first.
    this.handleEvent("focus", ({selector}) => {
      const el = document.querySelector(selector)
      if (!el) return
      // New List or New Folder (⌘K) on a phone, with the sidebar not shown: there first.
      if (el.closest("#sidebar") && !el.closest("#sidebar").offsetParent) {
        window.addEventListener("phx:page-loading-stop", () => {
          el.closest("details:not([open])")?.setAttribute("open", "")
          el.focus()
        }, {once: true})
        return this.js().patch("/app")
      }
      el.closest("details:not([open])")?.setAttribute("open", "")
      el.focus()
    })
    this.handleEvent("completing", ({id}) => {
      if (matchMedia("(prefers-reduced-motion: reduce)").matches) return
      // Every row of it: grouped by tag, one to-do can show in two sections.
      this.el.querySelectorAll(`li[data-id="${CSS.escape(id)}"]`).forEach(row => {
        if (!row.classList.contains("wx-done")) row.setAttribute("phx-remove", this.el.dataset.completeExit)
      })
    })
    this.handleEvent("action-motion", ({id, action}) => {
      if (matchMedia("(prefers-reduced-motion: reduce)").matches) return
      const target = action === "star" ? "button.wx-on" : "input[type=checkbox]:checked"
      this.el.querySelectorAll(`${target}[phx-value-id="${CSS.escape(id)}"]`).forEach(control => {
        control.classList.add("wx-acting")
        Promise.allSettled(control.getAnimations({subtree: true}).map(a => a.finished))
          .then(() => control.classList.remove("wx-acting"))
      })
    })
    this.handleEvent("sound", ({name}) => play(name, this.el.dataset.sound))
    this.handleEvent("open", ({url}) => window.open(url, "_blank", "noopener"))
    // Click a control (⌘K's Add file… opens the add bar's file picker).
    this.handleEvent("click", ({selector}) => document.querySelector(selector)?.click())
  },
  destroyed() { window.removeEventListener("keydown", this.onKey) }
}

// A short "tick" when a to-do is completed (Web Audio; no files).
let audio
// The theme's completion sounds, as the design synthesizes them: a few notes,
// each an oscillator with a 12 ms rise and an exponential fall (Wx.Theme.sounds).
const SOUNDS = {
  pop: {type: "sine", notes: [784, 1175], gap: 0.06, len: 0.18, vol: 0.14},
  paper: {type: "triangle", notes: [523, 392], gap: 0.05, len: 0.12, vol: 0.12},
  typewriter: {type: "square", notes: [1760, 2637], gap: 0.03, len: 0.04, vol: 0.05},
  synth: {type: "sawtooth", notes: [440, 659, 880], gap: 0.06, len: 0.16, vol: 0.05},
  wood: {type: "sine", notes: [330, 495], gap: 0.05, len: 0.1, vol: 0.2},
  arcade: {type: "square", notes: [659, 988, 1319], gap: 0.05, len: 0.08, vol: 0.05},
  chime: {type: "sine", notes: [1047, 1319, 1568], gap: 0.08, len: 0.5, vol: 0.08},
  pencil: {type: "triangle", notes: [1568], gap: 0, len: 0.06, vol: 0.08}
}

// Settings: a theme just chosen plays its sound, and ▶ plays the one in use.
window.addEventListener("phx:theme-sound", e => play("complete", e.detail.sound))
window.addEventListener("wx:play", e => play("complete", e.detail.sound))

function play(name, themeSound) {
  try {
    audio = audio || new AudioContext()
    const sp = SOUNDS[name === "complete" ? (themeSound || "pop") : "pop"]
    const t0 = audio.currentTime + 0.01
    sp.notes.forEach((f, k) => {
      const o = audio.createOscillator(), g = audio.createGain()
      o.type = sp.type
      o.frequency.value = f
      const t = t0 + k * sp.gap
      g.gain.setValueAtTime(0.0001, t)
      g.gain.exponentialRampToValueAtTime(sp.vol, t + 0.012)
      g.gain.exponentialRampToValueAtTime(0.0001, t + sp.len)
      o.connect(g).connect(audio.destination)
      o.start(t)
      o.stop(t + sp.len + 0.03)
    })
  } catch (_) {}
}
