// What's being written in a comment or a message, with to-dos in it by their titles: the field shows
// "Bring the Buy firewood list", and what's sent has the title as a link, `[Buy firewood](wx://task/<id>)`.
// Each link keeps its place as the text around it changes; a change inside a title makes it plain text.
// The same as WxCore's LinkedText (fixtures/linked_text.json), counted in UTF-16 units as the field's caret is.

const ID = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
const OURS = new RegExp(`^(?:wx|wxnderlist)://task/(${ID})/?$`, "i")
const oneLine = title => (title || "").split(/[\r\n]+/).filter(Boolean).join(" ").trim()

// The to-do an address is of: ours, or this server's own page of one (what the web's Copy Link gives).
function taskID(url, origin) {
  const ours = OURS.exec(url)
  if (ours) return ours[1].toLowerCase()
  if (!origin || !url.toLowerCase().startsWith(origin.toLowerCase() + "/app/")) return null
  const web = new RegExp(`^/app/(?:tasks/(${ID})/?$|lists/[^?#]*\\?(?:[^#]*&)?task=(${ID})(?:[&#]|$))`, "i").exec(url.slice(origin.length))
  return web ? (web[1] || web[2]).toLowerCase() : null
}

// The end of the `code` that starts here: nothing in it is read.
function code(text, i) {
  if (text[i] !== "`") return 0
  const m = /^`[^`\r\n]+`/.exec(text.slice(i))
  return m ? i + m[0].length : 0
}

// [words](address) at i, as Wx.CommentText reads it.
function labelled(text, i) {
  if (text[i] !== "[") return null
  const m = /^\[([^\]\r\n]+)\]\(/.exec(text.slice(i))
  if (!m) return null
  let k = i + m[0].length, depth = 0
  const from = k
  for (; k < text.length && !/\s/.test(text[k]); k++) {
    if (text[k] === "(") depth++
    else if (text[k] === ")" && depth-- === 0) return k > from ? {words: m[1], url: text.slice(from, k), end: k + 1} : null
  }
  return null
}

// The address at i without the punctuation after it (Wx.CommentText's), and where it ends.
function address(text, i) {
  const m = /^(?:wx|wxnderlist|https?):\/\/\S+/i.exec(text.slice(i))
  if (!m) return null
  let url = m[0]
  const more = (close, open) => url.endsWith(close) && url.split(close).length > url.split(open).length
  while (/[.,;:!?"']$/.test(url) || more(")", "(") || more("]", "[")) url = url.slice(0, -1)
  // Written as <wx://task/…>.
  if (text[i - 1] === "<" && url.endsWith(">")) url = url.slice(0, -1)
  return {url, end: i + url.length}
}

export class LinkedText {
  constructor(markdown = "") {
    this.links = []
    let out = "", i = 0
    while (i < markdown.length) {
      const end = code(markdown, i), link = !end && labelled(markdown, i), id = link && taskID(link.url)
      if (end) { out += markdown.slice(i, end); i = end; continue }
      if (id) {
        this.links.push({start: out.length, count: link.words.length, id})
        out += link.words
        i = link.end
        continue
      }
      out += markdown[i++]
    }
    this.text = out
  }

  // What's sent.
  get markdown() {
    let out = "", i = 0
    for (const {start, count, id} of this.links) {
      let title = this.text.slice(start, start + count)
      // A "]" would end the link's words early.
      if (title.includes("]")) title = title.replaceAll("[", "(").replaceAll("]", ")")
      out += this.text.slice(i, start) + `[${title}](wx://task/${id})`
      i = start + count
    }
    return out + this.text.slice(i)
  }

  // The text was changed to `next`, with the caret now at `caret`.
  edit(next, caret) {
    const a = this.text, b = next
    if (a === b) return
    const same = most => {
      let n = 0
      while (n < Math.min(most, a.length, b.length) && a[a.length - 1 - n] === b[b.length - 1 - n]) n++
      return n
    }
    // What follows the caret didn't change (typing, pasting, deleting). If it did (undo), any change is possible.
    const after = Math.max(0, b.length - caret)
    let suffix = same(after)
    if (suffix < after) suffix = same(b.length)
    let prefix = 0
    while (prefix < Math.min(a.length, b.length) - suffix && a[prefix] === b[prefix]) prefix++
    this.replaced(prefix, a.length - suffix, b.length - suffix - prefix)
    this.text = next
  }

  // Puts a to-do in place of start..end (what was typed to find it), a space after it. Where the caret goes.
  put(id, title, start, end) {
    const words = oneLine(title)
    if (!words) return end
    const spaced = this.text[end] === " "
    this.replaced(start, end, words.length + (spaced ? 0 : 1))
    this.text = this.text.slice(0, start) + words + (spaced ? "" : " ") + this.text.slice(end)
    this.add({start, count: words.length, id})
    return start + words.length + 1
  }

  // The to-dos whose address stands there (pasted).
  ids(origin) {
    return [...new Set([...this.addresses(origin)].map(a => a.id))]
  }

  // Turns those addresses into the to-dos' titles; one `titles` (by id) doesn't have stays. Copied together,
  // to-dos are "Title — address": those become the title once. Gives the caret after it.
  titleLinks(titles, caret = 0, origin) {
    for (;;) {
      const found = [...this.addresses(origin)].find(a => oneLine(titles[a.id]))
      if (!found) return caret
      const words = oneLine(titles[found.id]), named = words + " — "
      let {start, end} = found
      if (this.text.slice(0, start).endsWith(named)) start -= named.length
      if (this.text[start - 1] === "<" && this.text[end] === ">") { start--; end++ }
      this.replaced(start, end, words.length)
      this.text = this.text.slice(0, start) + words + this.text.slice(end)
      this.add({start, count: words.length, id: found.id})
      if (caret >= end) caret += words.length - (end - start)
      else if (caret > start) caret = start + words.length
    }
  }

  *addresses(origin) {
    const text = this.text
    for (let i = 0; i < text.length;) {
      const link = this.links.find(l => l.start === i && l.count > 0), end = code(text, i)
      if (link) { i += link.count; continue }
      if (end) { i = end; continue }
      const before = text[i - 1] || " "
      // (Not the address of a link that's being written: "[car](wx://…".)
      if (/[wh]/i.test(text[i]) && !/[\p{L}\p{N}./@]/u.test(before) && !(before === "(" && text[i - 2] === "]")) {
        const at = address(text, i), id = at && taskID(at.url, origin)
        if (id) { yield {start: i, end: at.end, id}; i = at.end; continue }
      }
      i++
    }
  }

  add(link) {
    this.links = [...this.links, link].sort((a, b) => a.start - b.start)
  }

  // start..end became `count` long: links after it move, one it reaches into is plain text now.
  replaced(start, end, count) {
    this.links = this.links.flatMap(link => {
      if (end <= link.start) return [{...link, start: link.start + count - (end - start)}]
      return start >= link.start + link.count ? [link] : []
    })
  }
}

// Keeps a field's LinkedText: what's typed in `field`, and in `sent` (a hidden input, sent with it) the text with
// its links. A pasted address is its to-do's title once `ask("link_titles", …)` has answered.
export function link(field, sent, ask, changed = () => {}) {
  let linked = new LinkedText()
  const write = () => { sent.value = linked.links.length ? linked.markdown : "" }
  const show = caret => {
    field.value = linked.text
    if (document.activeElement === field) field.setSelectionRange(caret, caret)
    write()
    field.dispatchEvent(new Event("input", {bubbles: true}))
  }
  const type = () => {
    linked.edit(field.value, field.selectionStart ?? field.value.length)
    write()
    changed(linked.markdown)
    const ids = linked.ids(location.origin)
    if (ids.length === 0 || ids.every(id => link.none.has(id))) return
    ask("link_titles", {ids}, ({titles}) => {
      ids.filter(id => !titles[id]).forEach(id => link.none.add(id))
      const text = linked.text, caret = linked.titleLinks(titles, field.selectionStart ?? 0, location.origin)
      if (linked.text !== text) show(caret)
    })
  }
  field.addEventListener("input", type)
  if (field.value) type()
  return {
    get markdown() { return linked.markdown },
    set(markdown) { linked = new LinkedText(markdown); show(linked.text.length) },
    put(id, title, start, end) { show(linked.put(id, title, start, end)) },
  }
}
// Ids asked about that aren't to-dos you can see (they stay addresses, and aren't asked again).
link.none = new Set()
