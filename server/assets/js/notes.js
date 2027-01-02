import {attach as attachMentions} from "./mentions"
import {keepMessage} from "./chat"
import {link} from "./linked_text"
import {PHONE, onTop} from "./phone"
// The detail's and the add field's small hooks: clearing a form once what it
// submitted was written, the add field's + menu, uploads, the comment bar and
// growing fields. There's no separate note editor: every item opens as its page
// (drawn server-side).

// Clears a form's text inputs once what it submitted was written (quick add,
// comments); a failed write keeps the text so nothing typed is lost.
export const ResetOnSubmit = {
  mounted() {
    this.el.addEventListener("submit", () => { this.pending = true })
    // A tapped date suggestion takes its words out of the field.
    this.handleEvent("add_text", ({text, form}) => {
      if (form !== this.el.id) return
      const input = this.el.querySelector("input[name=title]")
      if (input) { input.value = text; input.focus() }
    })
    this.handleEvent("written", ({ok}) => {
      if (this.pending && ok) {
        this.el.querySelectorAll("input[type=text], input:not([type]), textarea").forEach(i => {
          i.value = ""
          i.dispatchEvent(new Event("input"))
        })
      }
      this.pending = false
    })
  }
}

// Sending clears a form's box at once; what was sent is kept until the write answers.
export function sending(hook, then = () => {}) {
  const field = () => hook.el.querySelector("textarea[name=text]")
  hook.el.addEventListener("submit", () => {
    const f = field()
    // (An edit stays in its box until it's saved.)
    if (!f || !f.value.trim() || f.editing) return
    const text = f.linked.markdown
    hook.sent = text
    // After LiveView has read the form (its submit listener is on the window, so it runs after this one).
    setTimeout(() => { if (f.linked.markdown === text) f.linked.set("") }, 0)
  })
  hook.handleEvent("written", ({ok}) => {
    const sent = hook.sent
    if (sent === undefined) return
    hook.sent = undefined
    if (ok) return then()
    const f = field()
    if (f) f.linked.set(f.value.trim() ? sent.trim() + "\n" + f.linked.markdown : sent.trim())
  })
}

// The comment box: sending clears it at once, as the iPhone does (WxCore CommentDraft): what was
// sent is kept until the write answers, and a failed one puts it back (before anything typed since).
// Once the new comment is drawn, the whole of it scrolls into view: its bottom above the box, or,
// taller than the room, its top under the title and pills.
export const CommentForm = {
  mounted() { sending(this, () => requestAnimationFrame(() => CommentForm.reveal(this.el.closest(".wx-card") || document))) },
  // The newest comment, all of it in the card's scroller (nothing moves when it already is).
  reveal(card) {
    const s = card.querySelector(".wx-card-body")
    const comments = card.querySelectorAll("#detail-comments .wx-comment")
    const c = comments[comments.length - 1]
    if (!s || !c) return
    const sr = s.getBoundingClientRect(), cr = c.getBoundingClientRect()
    const sticky = s.querySelector(".wx-detail-sticky")
    const above = sticky ? sticky.getBoundingClientRect().bottom - sr.top : 0
    if (cr.top >= sr.top + above - 1 && cr.bottom <= sr.bottom + 1) return
    const bottom = s.scrollTop + (cr.bottom - sr.bottom) + 12
    const top = s.scrollTop + (cr.top - sr.top) - above - 12
    s.scrollTop = Math.max(0, Math.min(top, bottom))
    s.dispatchEvent(new Event("scroll"))
  }
}

// The add field's + menu: Page starts the field with "/page " (what's added
// then is a page item, fixtures/mixed_add.json); Photo, Take Photo (phones) and
// Choose File all use the one file input LiveView knows, set up for what was
// chosen. "/" typed as the first thing in the field opens it too. Esc or a
// click elsewhere closes it.
export const AddMenu = {
  mounted() {
    // Each list that's open has its own (ids begin with the list's).
    const menu = () => this.el.querySelector("[id$=add-menu]")
    const button = () => this.el.querySelector(".wx-add-menu-button")
    const field = () => this.el.querySelector("[id$=add-form] input[name=title]")
    const setOpen = (open) => {
      if (!menu()) return
      menu().hidden = !open
      button()?.setAttribute("aria-expanded", String(open))
      if (open) [...menu().querySelectorAll("button")].find(b => b.offsetParent !== null)?.focus()
    }
    this.close = () => setOpen(false)
    let before = ""
    this.el.addEventListener("click", e => {
      // The bubble a message has in its place: a to-do after all.
      if (e.target.closest(".wx-add-to-do")) {
        this.pushEvent("add_mode", {mode: "to_do", text: field()?.value || ""})
        return field()?.focus()
      }
      if (e.target.closest(".wx-add-menu-button")) { setOpen(menu()?.hidden); return }
      const item = e.target.closest("[id$=add-menu] button")
      if (!item) return
      if (item.dataset.message !== undefined) {
        setOpen(false)
        this.pushEvent("add_mode", {mode: "message"})
        return field()?.focus()
      }
      if (item.dataset.page !== undefined) {
        setOpen(false)
        const f = field()
        if (f) { f.value = "/page " + f.value.replace(/^\/page\s*/i, ""); before = f.value; f.focus() }
        return
      }
      const input = this.el.querySelector("[id$=item-upload] input[type=file]")
      if (input) {
        if (item.dataset.accept) input.accept = item.dataset.accept; else input.removeAttribute("accept")
        if (item.dataset.capture) input.setAttribute("capture", item.dataset.capture); else input.removeAttribute("capture")
        input.click()
      }
      setOpen(false)
    })
    this.el.addEventListener("input", e => {
      if (e.target !== field()) return
      if (before === "" && e.target.value === "/" && menu()) {
        e.target.value = ""
        setOpen(true)
      }
      before = e.target.value
    })
    this.outside = e => { if (!this.el.contains(e.target)) this.close() }
    this.escape = e => { if (e.key === "Escape" && menu() && !menu().hidden) { e.preventDefault(); this.close(); field()?.focus() } }
    document.addEventListener("click", this.outside)
    document.addEventListener("keydown", this.escape)
  },
  destroyed() {
    document.removeEventListener("click", this.outside)
    document.removeEventListener("keydown", this.escape)
  }
}

// Uploads a file straight to storage with the signed URL the server made.
export const Uploaders = {
  Storage(entries, onViewError) {
    entries.forEach(entry => {
      const xhr = new XMLHttpRequest()
      onViewError(() => xhr.abort())
      xhr.onload = () => (xhr.status >= 200 && xhr.status < 300) ? entry.progress(100) : entry.error()
      xhr.onerror = () => entry.error()
      xhr.upload.addEventListener("progress", e => {
        if (e.lengthComputable) {
          const percent = Math.round((e.loaded / e.total) * 100)
          if (percent < 100) entry.progress(percent)
        }
      })
      xhr.open("PUT", entry.meta.url, true)
      xhr.setRequestHeader("Content-Type", entry.file.type || "application/octet-stream")
      xhr.send(entry.file)
    })
  }
}

// The comment bar's × (shown while a comment is being written): it leaves the box,
// what's typed stays. The press keeps the keys in the box (so the bar isn't drawn
// back to ⋯ under the pointer, which would open its menu); the click then lets go.
export const CommentBar = {
  mounted() {
    this.el.addEventListener("mousedown", e => {
      if (e.target.closest(".wx-comment-close")) e.preventDefault()
    })
    this.el.addEventListener("click", e => {
      if (!e.target.closest(".wx-comment-close")) return
      const field = this.el.querySelector(".wx-comment-form textarea")
      if (field) field.blur()
    })
  }
}

// A comment half written stays as it's typed when the page is drawn again: LiveView leaves only the
// focused field alone. Another to-do's box starts empty.
export function keepDraft(from, to) {
  if (from.id === "comment-text" && from.dataset.task === to.dataset.task) to.value = from.value
  if (from.id === "chat-text" && from.dataset.list === to.dataset.list) to.value = from.value
}

export const GrowingField = {
  mounted() {
    const fit = () => {
      this.el.style.height = "auto"
      this.el.style.height = this.el.scrollHeight + "px"
    }
    this.el.addEventListener("input", fit)
    // A comment's or a message's to-dos are by their titles.
    const sent = this.el.form?.querySelector("input[name=linked]"), chat = this.el.id === "chat-text"
    const ask = (event, payload, then) => this.pushEvent(event, chat ? {...payload, chat} : payload, then)
    if (sent) this.el.linked = link(this.el, sent, ask, markdown => keepMessage(this.el, markdown))
    this.of = this.el.dataset.task
    // A comment's @-mentions: its list of names takes the keys first while it shows.
    const list = this.el.dataset.mentions && this.el.form && this.el.form.querySelector(".wx-mentions")
    const mentions = list && attachMentions(this.el, list, agent => ask("ask_agent", {agent, for: "mention"}), sent ? todosFor(ask, this.el) : {})
    const mentionKeys = mentions ? mentions.keys : () => false
    if (mentions) this.handleEvent("mention", ({name}) => mentions.mention(name))
    this.el.addEventListener("keydown", e => {
      if (mentionKeys(e)) return
      if (e.key === "Enter" && !e.shiftKey && !e.isComposing) {
        e.preventDefault()
        if (this.el.value.trim() !== "") this.el.form.requestSubmit()
      }
    })
    fit()
  },
  updated() {
    // (Another to-do's box starts empty.)
    if (this.el.linked && this.of !== this.el.dataset.task) this.el.linked.set("")
    this.of = this.el.dataset.task
    this.el.dispatchEvent(new Event("input"))
  }
}

// "@" finds the list's to-dos too (mentions.js).
const todosFor = (ask, field) => ({
  todos: (query, then) => ask("task_offers", {query}, ({tasks}) => then(tasks)),
  put: (id, title, start, end) => field.linked.put(id, title, start, end),
})

// The add field: "@" at its start offers who a message is to (that's what makes it one); in a message, anywhere, and
// the to-dos too. Only a message has its to-dos by their titles.
export const AddField = {
  mounted() {
    const form = this.el.form, ask = (event, payload, then) => this.pushEvent(event, payload, then)
    const writes = () => form.classList.contains("wx-add-message")
    this.el.linked = link(this.el, form.querySelector("input[name=linked]"), (event, payload, then) => writes() && ask(event, payload, then))
    const {todos, put} = todosFor(ask, this.el)
    const mentions = attachMentions(this.el, form.querySelector(".wx-mentions"), () => {}, {
      todos: (query, then) => writes() && todos(query, then), put, when: t => this.el.dataset.mentions && !form.dataset.toDo && (t.start === 0 || writes()),
    })
    this.el.addEventListener("keydown", e => mentions.keys(e))
  }
}

// The detail's title: it wraps and grows with what's typed, but it's one line of
// text: Return saves (the form's submit), a pasted line break becomes a space.
export const TitleField = {
  mounted() {
    this.fit = () => {
      this.el.style.height = "auto"
      this.el.style.height = this.el.scrollHeight + "px"
    }
    this.el.addEventListener("input", () => {
      if (this.el.value.includes("\n")) {
        const at = this.el.selectionStart
        this.el.value = this.el.value.replace(/\r?\n/g, " ")
        this.el.setSelectionRange(at, at)
      }
      this.fit()
    })
    this.el.addEventListener("keydown", e => {
      if (e.key === "Enter" && !e.isComposing) {
        e.preventDefault()
        this.el.form.requestSubmit()
      }
    })
    this.fit()
    // Fonts arrive after the first layout; measure again once they have.
    document.fonts?.ready.then(() => this.fit())
  },
  updated() { this.fit() }
}

// The detail card: one scroll view (title and pills sticky, the controls pinned).
// - The comments start just below the fold (--fold is the scroll view's height),
//   so on arrival only the newest comment's bubble shows above the controls;
//   it shows while the comments are below what's in view (data-comments="below")
//   and a click on it scrolls to them, clear of the sticky title and pills.
// - Its menus (the pills', + and ⋯) close on Esc or a click outside them.
export const DetailCard = {
  mounted() {
    this.scroller = () => this.el.querySelector(".wx-card-body")
    this.measure = () => {
      const s = this.scroller()
      if (!s) return
      const sticky = s.querySelector(".wx-detail-sticky")
      const above = s.querySelector(".wx-detail-above")
      // With comments, what's above them is at least as tall as the rest of the view.
      if (above && this.el.querySelector("#detail-comments")) {
        const top = above.getBoundingClientRect().top - s.getBoundingClientRect().top + s.scrollTop
        this.el.style.setProperty("--above-min", Math.max(0, s.clientHeight - top) + "px")
      } else {
        this.el.style.removeProperty("--above-min")
      }
      this.el.style.setProperty("--sticky-h", ((sticky ? sticky.offsetHeight : 0) + 14) + "px")
      this.check()
    }
    this.check = () => {
      const s = this.scroller()
      const comments = this.el.querySelector("#detail-comments")
      if (!s || !comments) return this.el.removeAttribute("data-comments")
      const below = comments.getBoundingClientRect().top >= s.getBoundingClientRect().bottom - 8
      this.el.setAttribute("data-comments", below ? "below" : "seen")
    }
    // At the end of the comments, it stays there when the card's height changes (a phone's
    // keyboard comes or goes): what's above them grows with it, and would push them out of view.
    this.onScroll = () => {
      const s = this.scroller()
      // While the height is new, where it is says nothing about whether it was at the end: the
      // resize, right after, needs the answer from before.
      if (s.clientHeight === this.settled) this.atEnd = s.scrollTop > 0 && s.scrollHeight - s.clientHeight - s.scrollTop < 24
      this.check()
    }
    this.listen = () => {
      const s = this.scroller()
      if (s === this.scrolling) return
      this.scrolling?.removeEventListener("scroll", this.onScroll)
      s?.addEventListener("scroll", this.onScroll, {passive: true})
      // Its own height changes without the card's too (the message field grows).
      if (this.scrolling) this.resize.unobserve(this.scrolling)
      if (s) this.resize.observe(s)
      this.scrolling = s
    }
    this.el.addEventListener("click", e => {
      if (e.target.closest(".wx-latest-comment")) {
        e.preventDefault()
        this.el.querySelector("#detail-comments")?.scrollIntoView({block: "start", behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth"})
      }
    })
    this.closeMenus = except => this.el.querySelectorAll("details.wx-chip[open], details.wx-plus[open], details.wx-more[open]").forEach(d => { if (d !== except) d.removeAttribute("open") })
    // When and Who on a phone: a sheet over a dimmed page; a tap beside the sheet (on the dimmed page) closes it.
    this.sheets = () => this.el.querySelectorAll("details.wx-chip").forEach(d => onTop(d.querySelector(".wx-chip-menu"), d.open && matchMedia(PHONE).matches))
    this.el.addEventListener("toggle", () => this.sheets(), true)
    this.el.addEventListener("click", e => { if (e.target.matches(".wx-chip-menu")) this.closeMenus(null) })
    this.outside = e => this.closeMenus(e.target.closest?.("details"))
    // Esc with a menu open closes only the menu (not the detail, as Keys would).
    this.escape = e => {
      if (e.key !== "Escape" || !this.el.querySelector("details.wx-chip[open], details.wx-plus[open], details.wx-more[open]")) return
      e.stopPropagation()
      this.closeMenus(null)
    }
    document.addEventListener("click", this.outside)
    document.addEventListener("keydown", this.escape)
    this.resized = () => {
      const atEnd = this.atEnd, s = this.scroller()
      this.measure()
      this.sheets()
      if (atEnd && s && this.el.querySelector("#detail-comments")) { s.scrollTop = s.scrollHeight; this.check() }
      this.settled = s?.clientHeight
    }
    this.resize = new ResizeObserver(this.resized)
    // The window's too: it can change twice before the card is measured, ending as tall as it was
    // but scrolled to the top.
    window.addEventListener("resize", this.resized)
    this.resize.observe(this.el)
    this.listen()
    this.measure()
  },
  updated() {
    this.listen()
    this.measure()
    this.sheets()
  },
  destroyed() {
    this.resize?.disconnect()
    window.removeEventListener("resize", this.resized)
    document.removeEventListener("click", this.outside)
    document.removeEventListener("keydown", this.escape)
  }
}
