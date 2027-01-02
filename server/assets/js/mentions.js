// @-mention auto-complete for the comment field: the rules are WxCore's Mention.typing,
// offers and complete (core/Sources/WxCore/Mention.swift), so a pick writes "@Whole Name ",
// which is the mention a comment finds (Wx.Mention.in_comment).

// The mention being typed at the caret: an "@" at a word's start, then up to 40 characters on the line.
export function typing(text, caret) {
  const chars = Array.from(text.slice(0, caret))
  for (let i = chars.length - 1; i >= 0 && chars.length - i <= 41; i--) {
    const c = chars[i]
    if (c === "\n") return null
    if (c === "@") {
      if (i > 0 && /[\p{L}\p{N}]/u.test(chars[i - 1])) return null
      return {start: chars.slice(0, i).join("").length, query: chars.slice(i + 1).join("")}
    }
  }
  return null
}

// The names a query could be: a name it starts, or (no space yet) a name with a word it starts.
export function offers(query, names) {
  const q = query.toLowerCase()
  return names.filter(name => {
    const n = name.toLowerCase()
    return n.startsWith(q) || (!q.includes(" ") && n.split(" ").some(w => w.startsWith(q)))
  })
}

// In a list with no agents, the ones a query could mean (WxCore's AgentOffer.typed): one of yours by its
// name, or making one ("agent"). `all`: Wx.AgentOffers'.
export function agentOffers(query, all) {
  return all.filter(o => o.id ? offers(query, [o.name]).length > 0 : "agent".startsWith(query.toLowerCase()))
}

// The text with the mention typed replaced by "@Name ", and where the caret goes.
export function complete(text, t, name) {
  const end = t.start + 1 + t.query.length
  const rest = text.slice(end)
  const inserted = "@" + name + (rest.startsWith(" ") ? "" : " ")
  return {text: text.slice(0, t.start) + inserted + rest, caret: t.start + inserted.length + (rest.startsWith(" ") ? 1 : 0)}
}

// Wires a textarea (data-mentions: the names, JSON; data-mention-owners: for an agent's name, whose
// it is and what a screen reader says, Wx.MemberName) to its list (an element to fill).
// After the names, in a list with no agents, those it could get (data-agent-offers): picking one calls
// `ask`, and once it's on the list the "mention" event (its name) writes the mention.
// `todos` (query, then) finds the list's to-dos it could be, after the names; `put` writes a picked one.
// `when` (typing): whether to offer anything there.
// Returns a keydown handler that takes Up, Down, Return, Tab and Esc while the list shows.
export function attach(field, list, ask = () => {}, {todos, put, when = () => true} = {}) {
  let shown = [], at = 0, t = null, asked = null
  const agents = () => { try { return JSON.parse(field.dataset.agentOffers || "[]") } catch { return [] } }
  const names = () => { try { return JSON.parse(field.dataset.mentions || "[]") } catch { return [] } }
  const owners = () => { try { return JSON.parse(field.dataset.mentionOwners || "{}") } catch { return {} } }
  // The focus stays in the field; `aria-activedescendant` says which name is chosen (a screen reader reads it).
  const say = () => shown.length === 0 ? field.removeAttribute("aria-activedescendant") : field.setAttribute("aria-activedescendant", `${list.id}-${at}`)
  const hide = () => { shown = []; list.hidden = true; list.replaceChildren(); say() }
  const draw = () => {
    const whose = owners()
    list.replaceChildren(...shown.map((name, i) => {
      const li = document.createElement("li")
      li.textContent = name.title || name
      if (name.task) {
        // The row's checkbox, small.
        const box = document.createElement("i")
        box.className = "wx-mention-box"
        li.prepend(box)
      }
      // An agent: whose it is after its name, dimmer ("Claude for Wx" Ann).
      const m = whose[name]
      if (m && m.owner) {
        const owner = document.createElement("span")
        owner.className = "wx-owner"
        owner.textContent = " " + m.owner
        li.append(owner)
      }
      if (m && m.spoken) li.setAttribute("aria-label", m.spoken)
      li.id = `${list.id}-${i}`
      li.setAttribute("role", "option")
      li.setAttribute("aria-selected", String(i === at))
      li.classList.toggle("wx-on", i === at)
      li.addEventListener("mousedown", e => { e.preventDefault(); pick(name) })
      return li
    }))
    list.hidden = shown.length === 0
    say()
  }
  const pick = name => {
    if (name.task) {
      const {start, query} = t
      hide()
      return put(name.task, name.title, start, start + 1 + query.length)
    }
    if (name.title) {
      asked = t
      hide()
      return ask(name.id || "")
    }
    write(name)
  }
  const write = name => {
    const done = complete(field.value, t, name)
    field.value = done.text
    field.setSelectionRange(done.caret, done.caret)
    hide()
    field.dispatchEvent(new Event("input", {bubbles: true}))
  }
  const look = () => {
    t = typing(field.value, field.selectionStart)
    if (t && !when(t)) t = null
    const now = t, people = t ? [...offers(t.query, names()), ...agentOffers(t.query, agents())].slice(0, 6) : []
    // (The to-dos shown stay until the new ones are here, so the list doesn't jump.)
    shown = [...people, ...(t && t.query ? shown.filter(o => o.task) : [])]
    at = 0
    draw()
    if (!t || !t.query.trim() || !todos) return
    todos(t.query, tasks => {
      if (t !== now) return
      const chosen = shown[at]
      shown = [...people, ...tasks.map(({id, title}) => ({task: id, title}))]
      at = Math.max(0, shown.findIndex(o => o === chosen || (o.task && o.task === chosen?.task)))
      draw()
    })
  }
  field.addEventListener("input", look)
  field.addEventListener("click", look)
  field.addEventListener("blur", hide)
  // The agent asked about is on the list: its name goes where the @ was being typed, if that's still there.
  const mention = name => {
    if (!asked) return
    const still = field.value.slice(asked.start, asked.start + 1 + asked.query.length) === "@" + asked.query
    t = still ? asked : {start: field.value.length, query: ""}
    asked = null
    field.focus()
    write(name)
  }
  const keys = e => {
    if (shown.length === 0) return false
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      at = (at + (e.key === "ArrowDown" ? 1 : shown.length - 1)) % shown.length
      draw()
    } else if ((e.key === "Enter" || e.key === "Tab") && !e.isComposing) {
      pick(shown[at])
    } else if (e.key === "Escape") {
      hide()
    } else {
      return false
    }
    e.preventDefault()
    e.stopPropagation()
    return true
  }
  return {keys, mention}
}
