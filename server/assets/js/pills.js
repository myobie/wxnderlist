// The filter pills above a list. After a pick the server draws the new row, and this gets each pill
// there from what was on screen: a pill that stays is the same button, and its place, width, corners
// and colours change together. One that would pass a pill that stays fades out and in at its new place
// instead (`plan`). It only animates: the row is what the server drew. WxCore PillMoves is the same
// for the apps; fixtures/pill_moves.json.

export const times = {duration: 0.28, leaves: 0.08, comes: 0.16, curve: [0.45, 0, 0.2, 1]}
const MS = times.duration * 1000, OUT = times.leaves / times.duration, BACK = times.comes / times.duration, JUMP = (OUT + BACK) / 2
const EASE = `cubic-bezier(${times.curve})`

// What each pill does. A row: [{id, on}], left to right; the round × is always on.
export function plan(from, to) {
  const places = new Map(to.map((slot, i) => [slot.id, i])), out = {}
  for (const slot of to) if (!from.some(f => f.id === slot.id)) out[slot.id] = "comes"
  for (const slot of from) if (!places.has(slot.id)) out[slot.id] = "goes"
  // Of those that stay, the ones that keep their order travel: as many as can, picked ones first.
  const kept = from.filter(slot => places.has(slot.id)), place = i => places.get(kept[i].id)
  const weights = kept.map(slot => to[places.get(slot.id)].on ? 10_000 : slot.on ? 100 : 1), best = [...weights], before = []
  for (let i = 0; i < kept.length; i++) {
    for (let j = 0; j < i; j++) {
      if (place(j) < place(i) && best[j] + weights[i] > best[i]) [best[i], before[i]] = [best[j] + weights[i], j]
    }
  }
  for (const slot of kept) out[slot.id] = "refades"
  // As good either way: the one further right, which has the shorter way (tags are before kinds).
  for (let i = best.lastIndexOf(Math.max(...best)); i >= 0; i = before[i] ?? -1) out[kept[i].id] = "travels"
  return out
}

// The opacities a pill goes through, from the one it has now (none: it stays as it is).
export function fade(step, now) {
  const at = (opacity, offset) => ({opacity, offset})
  switch (step) {
    case "travels": return now >= 1 ? [] : [at(now, 0), at(1, 1)]
    case "refades": return [at(now, 0), at(0, OUT), at(0, BACK), at(1, 1)]
    case "comes": return now > 0 ? [at(now, 0), at(1, 1)] : [at(0, 0), at(0, BACK), at(1, 1)]
    case "goes": return [at(now, 0), at(0, OUT), at(0, 1)]
  }
}

const reduced = () => window.matchMedia("(prefers-reduced-motion: reduce)").matches
const LOOK = ["backgroundColor", "color", "paddingLeft", "paddingRight", "borderTopLeftRadius", "borderTopRightRadius", "borderBottomRightRadius", "borderBottomLeftRadius"]
const COLOURS = ["backgroundColor", "color"]

// A pill as it's on screen this moment, in the middle of a move too. Places are from the row's corner.
function seen(pill, row) {
  const box = pill.getBoundingClientRect(), style = getComputedStyle(pill), look = {}
  for (const key of LOOK) look[key] = style[key]
  return {left: box.left - row.left, top: box.top - row.top, width: box.width, height: box.height, opacity: Number(style.opacity), look}
}

const pick = (look, keys) => Object.fromEntries(keys.map(key => [key, look[key]]))
const moving = el => el.getAnimations().some(a => a.playState === "running" || a.playState === "paused")

// From `old` to what it is now.
function move(pill, step, old, now, slides) {
  const from = pick(old.look, slides ? LOOK : COLOURS), to = pick(now.look, slides ? LOOK : COLOURS)
  if (slides) {
    // Its width changes, but the pills after it are at their places already: its margin makes up for it.
    const margin = parseFloat(getComputedStyle(pill).marginRight) || 0
    from.transform = `translate(${old.left - now.left}px, ${old.top - now.top}px)`
    to.transform = "translate(0px, 0px)"
    from.marginRight = `${margin - (old.width - now.width)}px`
    to.marginRight = `${margin}px`
  }
  if (step === "refades") {
    // It changes while it can't be seen.
    pill.animate([{...from, offset: 0}, {...from, offset: JUMP}, {...to, offset: JUMP}, {...to, offset: 1}], MS)
  } else if (Object.keys(from).some(key => from[key] !== to[key])) {
    pill.animate([from, to], {duration: MS, easing: EASE})
  }
}

function fades(pill, step, opacity) {
  const frames = fade(step, opacity)
  return frames.length ? pill.animate(frames, {duration: MS, fill: step === "goes" ? "forwards" : "none"}) : null
}

export const Pills = {
  mounted() {
    // A click on a pill: the next row is a move. A change nobody here picked is just drawn.
    this.el.addEventListener("click", e => {
      if (e.target.closest("[data-pill]")) this.picked = this.el.dataset.view
    }, true)
  },

  pills() { return [...this.el.querySelectorAll("[data-pill]")] },
  // Pills that have left the row, fading: under it, where LiveView leaves them alone.
  gone() { return this.el.querySelector("[data-pills-gone]") },
  // What the row shows; the same again is nothing to do.
  shows() { return this.pills().map(p => p.id + p.className).join() },
  button() { return this.el.querySelector(".wx-pill-group summary") },
  grouped() { return !!this.el.querySelector(".wx-grouped") },

  beforeUpdate() {
    const row = this.el.getBoundingClientRect(), button = this.button()
    this.was = {
      shows: this.shows(), view: this.el.dataset.view, grouped: this.grouped(), button: button && seen(button, row),
      pills: this.pills().map(p => ({id: p.id, on: p.classList.contains("wx-on") || p.id === "filter-clear", moving: moving(p), copy: p.cloneNode(true), ...seen(p, row)})),
    }
  },

  updated() {
    const {was} = this, gone = this.gone(), view = this.el.dataset.view
    this.was = null
    if (!was) return
    const pills = this.pills()
    if (was.view !== view) {
      for (const p of pills) p.getAnimations().forEach(a => a.cancel())
      gone?.replaceChildren()
      return
    }
    const row = this.el.getBoundingClientRect(), slides = !reduced(), button = this.button()
    // Group by: its colours change over the same time.
    if (button && was.button && this.grouped() !== was.grouped && !document.hidden) {
      button.getAnimations().forEach(a => a.cancel())
      move(button, "travels", was.button, seen(button, row), false)
    }
    if (was.shows === this.shows()) return
    const picked = this.picked === view || was.pills.some(p => p.moving)
    this.picked = null
    for (const p of pills) p.getAnimations().forEach(a => a.cancel())
    if (!picked || document.hidden || !gone) return gone?.replaceChildren()

    // One still fading out is picked up from there if it's back.
    const leaving = [...gone.children].map(p => ({id: p.dataset.id, on: false, ghost: p, ...seen(p, row)})).filter(p => p.opacity > 0)
    const there = [...was.pills.filter(p => p.opacity > 0), ...leaving].sort((a, b) => a.top - b.top || a.left - b.left)
    const steps = plan(there, pills.map(p => ({id: p.id, on: p.classList.contains("wx-on") || p.id === "filter-clear"})))
    const now = new Map(pills.map(p => [p.id, seen(p, row)]))
    for (const pill of pills) {
      const old = there.find(p => p.id === pill.id), at = now.get(pill.id)
      old?.ghost?.remove()
      if (!old) { fades(pill, "comes", 0); continue }
      // To another line of pills: it would go over others on the way.
      const step = !slides ? "travels" : Math.abs(old.top - at.top) > 1 ? "refades" : steps[pill.id]
      move(pill, step, old, at, slides)
      fades(pill, step, old.opacity)
    }
    for (const old of was.pills) {
      if (now.has(old.id) || old.opacity === 0) continue
      const pill = old.copy
      pill.dataset.id = old.id
      for (const name of ["id", "data-pill", "phx-click", "phx-value-id", "aria-pressed"]) pill.removeAttribute(name)
      pill.tabIndex = -1
      Object.assign(pill.style, old.look, {position: "absolute", margin: 0, maxWidth: "none", boxSizing: "border-box",
        left: `${old.left}px`, top: `${old.top}px`, width: `${old.width}px`, height: `${old.height}px`})
      gone.append(pill)
      fades(pill, "goes", old.opacity).finished.then(() => pill.remove(), () => {})
    }
  },
}
