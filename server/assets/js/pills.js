// The filter pills above a list. A pick (or the ×) redraws the row; this moves what stays from
// where it was, a quarter of a second in all: the others fade out, the picked pill slides to its
// place, then the × fades in. It only animates: the row is what the server drew.
const reduced = () => window.matchMedia("(prefers-reduced-motion: reduce)").matches

const pills = el => [...el.querySelectorAll("[data-pill]")]

export const Pills = {
  beforeUpdate() {
    const row = this.el.getBoundingClientRect()
    this.was = new Map(pills(this.el).map(p => {
      const r = p.getBoundingClientRect(), look = getComputedStyle(p)
      return [p.id, {left: r.left - row.left, top: r.top - row.top, width: r.width, height: r.height,
        fill: look.backgroundColor, ink: look.color, ghost: p.cloneNode(true)}]
    }))
  },

  updated() {
    const was = this.was
    this.was = null
    const now = pills(this.el)
    if (!was || !this.el.animate || (now.length === was.size && now.every(p => was.has(p.id)))) return
    const row = this.el.getBoundingClientRect(), slides = !reduced()
    for (const p of now) {
      const old = was.get(p.id)
      if (!old) { p.animate([{opacity: 0}, {opacity: 1}], {duration: 140, delay: 110, fill: "backwards"}); continue }
      const r = p.getBoundingClientRect(), look = getComputedStyle(p)
      const from = {backgroundColor: old.fill, color: old.ink}, to = {backgroundColor: look.backgroundColor, color: look.color}
      if (slides) {
        from.transform = `translate(${old.left - (r.left - row.left)}px, ${old.top - (r.top - row.top)}px)`
        to.transform = "none"
      }
      p.animate([from, to], {duration: 250, easing: "cubic-bezier(.22,.8,.3,1)"})
    }
    // What's gone fades where it was: a copy beside the app, out of the row and of what's read aloud.
    const host = this.el.closest(".wx-app")
    if (!host) return
    for (const [id, old] of was) {
      if (now.some(p => p.id === id)) continue
      const ghost = old.ghost
      ghost.removeAttribute("id")
      ghost.removeAttribute("phx-click")
      ghost.setAttribute("aria-hidden", "true")
      ghost.tabIndex = -1
      Object.assign(ghost.style, {position: "fixed", margin: 0, pointerEvents: "none", left: `${row.left + old.left}px`, top: `${row.top + old.top}px`,
        width: `${old.width}px`, height: `${old.height}px`})
      host.append(ghost)
      ghost.animate([{opacity: 1}, {opacity: 0}], {duration: 100, fill: "forwards"}).finished.finally(() => ghost.remove())
    }
  },
}
