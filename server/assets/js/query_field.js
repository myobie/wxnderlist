// A search's field (WxWeb.QueryField). The server reads what's typed and draws the pills and the offers; this
// sends what's typed, and the keys the field uses, always with the text they're about. An answer that
// changes the text keeps letters typed since.
const WAIT = 80

export const QueryField = {
  mounted() {
    this.input = this.el.querySelector("input")
    this.sent = this.input.value
    this.input.addEventListener("input", e => { if (!e.isComposing) this.type() })
    this.input.addEventListener("compositionend", () => this.type())
    this.input.addEventListener("focus", () => this.send("query_focus"))
    this.input.addEventListener("blur", () => { this.flush(); this.pushEvent("query_blur", {}) })
    this.input.addEventListener("keydown", e => this.key(e))
    // A click on an offer or a pill's × keeps the field; what's typed gets there before it.
    this.el.addEventListener("mousedown", e => {
      if (e.target === this.input) return
      e.preventDefault()
      this.flush()
      this.input.focus()
    })
    // What's left in the field when it wasn't this that asked (a click on an offer, ×, Use Default).
    this.handleEvent("query_text", ({id, text}) => {
      if (id !== this.input.id) return
      this.input.value = this.sent = text
      this.input.setSelectionRange(text.length, text.length)
    })
    if (this.el.dataset.focus) this.input.focus()
  },
  destroyed() { clearTimeout(this.timer) },

  type() {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.flush(), WAIT)
  },
  flush() {
    clearTimeout(this.timer)
    this.timer = null
    if (this.input.value !== this.sent) this.send("query_type")
  },
  send(event, params = {}) {
    clearTimeout(this.timer)
    this.timer = null
    const text = this.input.value
    this.sent = text
    this.pushEvent(event, {...params, text}, reply => this.answer(text, reply))
  },
  answer(text, reply) {
    if (reply.blur) this.input.blur()
    if (typeof reply.text !== "string" || reply.text === text) return
    const now = after(this.input.value, text, reply.text)
    if (now === null) return
    const caret = this.input.selectionStart === this.input.value.length
    this.input.value = now
    if (now === reply.text) this.sent = now
    else this.type()
    if (caret) this.input.setSelectionRange(now.length, now.length)
  },
  key(e) {
    if (e.isComposing || e.metaKey || e.ctrlKey || e.altKey) return
    const open = this.el.querySelector("[role=listbox]") !== null
    const atStart = this.input.selectionStart === 0 && this.input.selectionEnd === 0
    const takes = {
      Enter: true, ArrowDown: true, ArrowUp: open, Escape: true,
      Tab: open && !e.shiftKey && this.input.value.trim() !== "",
      Backspace: atStart && this.el.querySelector("[data-pill]") !== null,
    }
    if (!takes[e.key]) return
    e.preventDefault()
    e.stopPropagation()
    this.send("query_key", {key: e.key})
  },
}

// What the field says once the server has made `answer` of `sent`, with whatever was typed after it.
// Null: it says something else by now, and stays.
export function after(now, sent, answer) {
  if (!now.startsWith(sent)) return null
  const more = now.slice(sent.length)
  return answer.endsWith(" ") || answer === "" ? answer + more.trimStart() : answer + more
}
