// Presence on a row (app_live.ex task_row/1): when someone else has the to-do open, a 22-point
// capsule in the checkbox's colour with a pair of eyes and their 16-point avatars. WxCore's
// PresenceCapsule: the same geometry and timing, passing the same cases (fixtures/presence-capsule.json,
// test/wx_web/presence_capsule_js_test.exs). Times are seconds; a capsule is what Wx.PresenceTimeline
// keeps for the to-do: who joined and left when, when it appeared and vanished.

export const G = {
  height: 22, eyesOnly: 23, avatarX: 22, avatarSide: 16, step: 13, firstAvatar: 18, separator: 1,
  eyeCenters: [7.5, 15.25], eyeY: 11, whiteWidth: 7, whiteHeight: 10.5, closedHeight: 1.5,
  pupilWidth: 3.85, pupilHeight: 6, closedWidth: 6, title: -0.575, glance: 1.175
}
export const T = {
  // The eyes alone (no room for avatars): they scale and fade in, opening, and out the same way.
  appear: 0.28, appearFade: 0.16, eyesOpenFrom: 0.08, eyesOpen: 0.16, eyesVanish: 0.22,
  // In with avatars: the capsule pops in as wide as they are, then widens for the eyes, which open.
  popIn: 0.24, popInFade: 0.12, widenFrom: 0.2, widen: 0.24, eyesShowFrom: 0.24, eyesShow: 0.1,
  inEyesOpenFrom: 0.32, inEyesOpen: 0.18, inDone: 0.5,
  // Out with avatars: the eyes shut, the capsule closes up to the avatars, they fade and shrink.
  shut: 0.12, closeUpFrom: 0.08, closeUp: 0.16, eyesHideFrom: 0.14, eyesHide: 0.08, fadeFrom: 0.22, fadeOut: 0.18,
  vanish: 0.4,
  join: 0.26, pop: 0.3, popFade: 0.12, leave: 0.24, leaveFade: 0.18, reducedFade: 0.15,
  glanceEnd: 0.18, closeFrom: 0.34, closed: 0.4, openFrom: 0.435, glanceDone: 0.54,
  glanceBack: 0.7, glanceBackDone: 0.88, secondBlink: 0.28,
  // Idle looks: one per 4-second slot of the clock, starting 0 to 2 s into it.
  slot: 4
}
// How much narrower the capsule is without its eyes (just the avatars, 3 points around them).
const eyesPart = 19

const clamp = x => Math.min(Math.max(x, 0), 1)
const mix = (a, b, t) => a + (b - a) * t
const easeOut = t => 1 - (1 - t) ** 3
const easeIn = t => t ** 3
const easeInOut = t => (t < 0.5 ? 4 * t ** 3 : 1 - (-2 * t + 2) ** 3 / 2)
// A small overshoot (the avatars' spring).
const easeOutBack = t => 1 + 2.2 * (t - 1) ** 3 + 1.2 * (t - 1) ** 2
const smoothstep = (a, b, x) => {
  const t = clamp((x - a) / (b - a))
  return t * t * (3 - 2 * t)
}

// The capsule's width with k avatars (0: the eyes alone).
export const width = k => (k <= 0 ? G.eyesOnly : G.eyesOnly + G.firstAvatar + G.step * (k - 1))

// How many of n avatars fit in `room` points: n down to 0 (eyes alone); -1 when not even the eyes do.
export const avatarsFitting = (n, room) => {
  for (let k = n; k >= 0; k--) if (width(k) <= room) return k
  return -1
}

// What the hover and screen readers say.
export const label = names => {
  if (names.length === 0) return ""
  if (names.length === 1) return `${names[0]} has it open`
  return `${names.slice(0, -1).join(", ")} and ${names[names.length - 1]} have it open`
}

const stays = (c, v) => v.left == null || v.left === c.vanished

// When nothing in it moves any more but the idle looks.
export const settlesAt = (c, reduced) => {
  let at = c.appeared + (reduced ? T.reducedFade : T.inDone)
  if (c.vanished != null) at = Math.max(at, c.vanished + (reduced ? T.reducedFade : T.vanish))
  for (const v of c.viewers) {
    if (v.joined > c.appeared) at = Math.max(at, v.joined + (reduced ? T.reducedFade : T.glanceDone))
    if (!stays(c, v)) at = Math.max(at, v.left + (reduced ? T.reducedFade : T.leave))
  }
  const starts = arrivals(c)
  if (!reduced && starts.length) at = Math.max(at, starts[starts.length - 1] + T.glanceDone)
  return at
}

// When each arrival's look starts: the first viewer's once the capsule is in (it arrived while the
// list was open), each later viewer's as they join. In order. None for people already there (appeared 0).
const arrivals = c => [...(c.appeared > 0 ? [c.appeared + T.inDone] : []), ...c.viewers.map(v => v.joined).filter(j => j > c.appeared)]
  .sort((a, b) => a - b)

const duration = kind => ({
  arrival: T.glanceDone, glanceBlink: T.glanceDone, glance: T.glanceBackDone,
  blink: T.glanceDone - T.closeFrom, doubleBlink: T.secondBlink + T.glanceDone - T.closeFrom
})[kind]

// The to-do's seed for its idle looks (FNV-1a of its id's UTF-8), as WxCore's PresenceCapsule.seed.
export const seed = id => {
  let h = 2166136261
  for (const b of new TextEncoder().encode(id)) h = Math.imul(h ^ b, 16777619) >>> 0
  return h
}

// Slot k's number for this seed (a 32-bit mix, as WxCore's).
export const hash = (seed, k) => {
  let x = (seed ^ Math.imul(k, 0x9e3779b9)) >>> 0
  x = (x ^ (x >>> 16)) >>> 0
  x = Math.imul(x, 0x7feb352d) >>> 0
  x = (x ^ (x >>> 15)) >>> 0
  x = Math.imul(x, 0x846ca68b) >>> 0
  return (x ^ (x >>> 16)) >>> 0
}

// The idle looks starting from a to b: in slot k, one starts 0 to 2 s in, its kind from the same
// number. None before the capsule is in, during an arrival's look, or once it's leaving.
export const idleLooks = (c, seed, a, b) => {
  const arrived = arrivals(c)
  const looks = []
  for (let k = Math.floor(a / T.slot); k <= Math.floor(b / T.slot); k++) {
    const h = hash(seed, k)
    const start = k * T.slot + (h % 2001) / 1000
    if (start < a || start > b || start < c.appeared + T.inDone) continue
    if (c.vanished != null && start >= c.vanished) continue
    if (arrived.some(s => s <= start && start < s + T.glanceDone)) continue
    const r = (h >>> 12) % 20
    looks.push({ start, kind: r < 9 ? "glance" : r < 13 ? "glanceBlink" : r < 19 ? "blink" : "doubleBlink" })
  }
  return looks
}

// The looks that may still show at `now`: every arrival's and the idle ones of the last second.
const looksAt = (c, now, seed) =>
  [...arrivals(c).map(start => ({ start, kind: "arrival" })), ...(seed == null ? [] : idleLooks(c, seed, now - T.glanceBackDone, now))]
    .sort((a, b) => a.start - b.start)

// Until when it moves, if it moves at `now` (null: it's still).
export const movesUntil = (c, now, reduced, seed) => {
  let until = null
  const settles = settlesAt(c, reduced)
  if (now < settles) until = settles
  if (!reduced && seed != null) {
    for (const l of idleLooks(c, seed, now - T.glanceBackDone, now)) {
      const end = l.start + duration(l.kind)
      if (now < end) until = Math.max(until ?? end, end)
    }
  }
  return until
}

// When it next starts to move after `now` (null: not until someone comes or goes).
export const nextMove = (c, now, reduced, seed) => {
  if (now < settlesAt(c, reduced)) return now
  if (reduced || seed == null || c.vanished != null) return null
  return idleLooks(c, seed, now, now + 2 * T.slot).find(l => l.start > now)?.start ?? null
}

// One look, s seconds in, starting with the pupils at `from`: glance, blink, look back.
const look = (s, from) => {
  if (s < T.glanceEnd) return { open: 1, gaze: mix(from, G.glance, easeInOut(s / T.glanceEnd)) }
  if (s < T.closeFrom) return { open: 1, gaze: G.glance }
  if (s < T.closed) return { open: 1 - easeIn((s - T.closeFrom) / (T.closed - T.closeFrom)), gaze: G.glance }
  if (s < T.openFrom) return { open: 0, gaze: G.glance }
  if (s < T.glanceDone) {
    const p = (s - T.openFrom) / (T.glanceDone - T.openFrom)
    return { open: easeOut(p), gaze: mix(G.glance, G.title, easeInOut(p)) }
  }
  return { open: 1, gaze: G.title }
}

// One blink, s seconds in: the look's shutting and opening.
const blink = s => (s < 0 || s >= T.glanceDone - T.closeFrom ? 1 : look(s + T.closeFrom, G.title).open)

const lookGaze = (kind, s, from) => {
  switch (kind) {
    case "arrival": case "glanceBlink": return look(s, from).gaze
    case "blink": case "doubleBlink": return from
    default:
      if (s < T.glanceEnd) return mix(from, G.glance, easeInOut(s / T.glanceEnd))
      if (s < T.glanceBack) return G.glance
      if (s < T.glanceBackDone) return mix(G.glance, G.title, easeInOut((s - T.glanceBack) / (T.glanceBackDone - T.glanceBack)))
      return G.title
  }
}

const lookOpen = (kind, s) => {
  switch (kind) {
    case "arrival": case "glanceBlink": return look(s, G.title).open
    case "glance": return 1
    case "blink": return blink(s)
    default: return Math.min(blink(s), blink(s - T.secondBlink))
  }
}

// Where the pupils are at `now`: the latest look started, from where the earlier ones had them then.
const gazeAt = (looks, now) => {
  const started = looks.filter(l => l.start <= now)
  if (!started.length) return G.title
  const last = started[started.length - 1]
  return lookGaze(last.kind, now - last.start, gazeAt(looks.filter(l => l.start < last.start), last.start))
}

// The eyes: openness (0 shut, 1 open) and where the pupils look (points from the white's centre).
// The latest look started leads the gaze, from wherever an earlier one had it; a blink under way finishes.
const eyesAt = (c, now, reduced, withAvatars, seed) => {
  if (reduced) return { open: 1, gaze: G.title }
  let open = withAvatars ? easeOut(clamp((now - c.appeared - T.inEyesOpenFrom) / T.inEyesOpen))
                         : easeOut(clamp((now - c.appeared - T.eyesOpenFrom) / T.eyesOpen))
  if (withAvatars && c.vanished != null) open = Math.min(open, 1 - easeInOut(clamp((now - c.vanished) / T.shut)))
  const all = looksAt(c, now, seed)
  for (const l of all) if (l.start <= now) open = Math.min(open, lookOpen(l.kind, now - l.start))
  return { open, gaze: gazeAt(all, now) }
}

// The capsule `now`: its width, scale and opacity (about its centre), the eyes' opacity, the two eyes,
// and each avatar drawn (its left edge from the capsule's, its scale and opacity about its own centre).
// At most `max` avatars of those staying (the first ones); the rest give way. `seed` turns the idle
// looks on (null: off).
export const frame = (c, now, reduced, max = Infinity, seed = null) => {
  let shown = 0
  const avatars = []
  let x = G.avatarX, total = 0
  for (const v of c.viewers) {
    if (stays(c, v) && shown >= max) continue
    if (stays(c, v)) shown++
    const withCapsule = v.joined <= c.appeared
    const joining = withCapsule ? 1 : reduced ? 1 : easeOut(clamp((now - v.joined) / T.join))
    let weight = joining, scale = 1
    let opacity = withCapsule ? 1 : clamp((now - v.joined) / (reduced ? T.reducedFade : T.popFade))
    if (!withCapsule && !reduced) scale = 0.4 + 0.6 * easeOutBack(clamp((now - v.joined) / T.pop))
    if (!stays(c, v)) {
      const gone = now - v.left
      if (gone >= (reduced ? T.reducedFade : T.leave)) continue
      weight = Math.min(weight, reduced ? 0 : 1 - easeInOut(clamp(gone / T.leave)))
      const fade = clamp(gone / (reduced ? T.reducedFade : T.leaveFade))
      opacity = Math.min(opacity, 1 - fade)
      if (!reduced) scale = Math.min(scale, 1 - 0.5 * easeIn(fade))
    }
    avatars.push({ user: v.user, x, scale, opacity })
    x += G.step * weight
    total += weight
  }
  const withAvatars = !reduced && shown > 0
  let eyesWeight = 1, eyesOpacity = 1, scale, opacity
  if (reduced) {
    scale = 1
    opacity = clamp((now - c.appeared) / T.reducedFade)
    if (c.vanished != null) opacity = Math.min(opacity, 1 - clamp((now - c.vanished) / T.reducedFade))
  } else if (withAvatars) {
    const t = now - c.appeared
    scale = 0.6 + 0.4 * easeOutBack(clamp(t / T.popIn))
    opacity = clamp(t / T.popInFade)
    eyesWeight = easeInOut(clamp((t - T.widenFrom) / T.widen))
    eyesOpacity = clamp((t - T.eyesShowFrom) / T.eyesShow)
    if (c.vanished != null) {
      const o = now - c.vanished
      eyesWeight = Math.min(eyesWeight, 1 - easeInOut(clamp((o - T.closeUpFrom) / T.closeUp)))
      eyesOpacity = Math.min(eyesOpacity, 1 - clamp((o - T.eyesHideFrom) / T.eyesHide))
      const q = clamp((o - T.fadeFrom) / T.fadeOut)
      scale = Math.min(scale, 1 - 0.4 * easeIn(q))
      opacity = Math.min(opacity, 1 - q)
    }
  } else {
    scale = 0.6 + 0.4 * easeOutBack(clamp((now - c.appeared) / T.appear))
    opacity = clamp((now - c.appeared) / T.appearFade)
    if (c.vanished != null) {
      const q = clamp((now - c.vanished) / T.eyesVanish)
      scale = Math.min(scale, 1 - 0.4 * easeIn(q))
      opacity = Math.min(opacity, 1 - q)
    }
  }
  const shift = eyesPart * (1 - eyesWeight)
  const w = G.eyesOnly + G.firstAvatar * Math.min(total, 1) + G.step * Math.max(total - 1, 0) - shift
  for (const a of avatars) a.x -= shift
  const { open, gaze } = eyesAt(c, now, reduced, withAvatars, reduced ? null : seed)
  const eyes = G.eyeCenters.map(centre => {
    const cx = centre - shift
    return {
      cx, cy: G.eyeY,
      whiteWidth: G.whiteWidth, whiteHeight: mix(G.closedHeight, G.whiteHeight, open), whiteOpacity: smoothstep(0, 0.3, open),
      pupilX: cx + gaze * open, pupilWidth: mix(G.closedWidth, G.pupilWidth, open), pupilHeight: mix(G.closedHeight, G.pupilHeight, open)
    }
  })
  return { width: w, scale, opacity, eyesOpacity, eyes, avatars }
}

const reducedQuery = typeof window === "undefined" ? null : window.matchMedia?.("(prefers-reduced-motion: reduce)")

// The row's capsule: data-capsule is the timeline's capsule (times in the server's seconds) and
// data-now the server's time when it drew it, so the browser's clock only measures what's passed
// since; data-task seeds its idle looks. Frames only while it moves (requestAnimationFrame), then one
// timeout until it next does: nothing at all while the page is hidden or the row off screen, drawn
// again when they're back. --wx-here-max (app.css, container queries on the row's width) says how
// many avatars there's room for: drawn again when the row's width changes.
export const PresenceCapsule = {
  mounted() {
    this.read()
    this.resized = new ResizeObserver(() => this.run())
    this.resized.observe(this.el.closest(".wx-task") || this.el.parentElement)
    this.seen = new IntersectionObserver(entries => {
      this.offscreen = !entries[entries.length - 1].isIntersecting
      this.run()
    })
    this.seen.observe(this.el)
    this.onChange = () => this.run()
    reducedQuery?.addEventListener?.("change", this.onChange)
    document.addEventListener("visibilitychange", this.onChange)
    this.run()
  },
  updated() { this.read(); this.run() },
  destroyed() {
    this.stop()
    this.resized?.disconnect()
    this.seen?.disconnect()
    reducedQuery?.removeEventListener?.("change", this.onChange)
    document.removeEventListener("visibilitychange", this.onChange)
  },
  read() {
    this.capsule = JSON.parse(this.el.dataset.capsule)
    this.serverNow = Number(this.el.dataset.now)
    this.drawnAt = performance.now()
    this.seed = this.el.dataset.task ? seed(this.el.dataset.task) : null
  },
  stop() {
    cancelAnimationFrame(this.frame)
    clearTimeout(this.wake)
  },
  run() {
    this.stop()
    // Read once here (it's called again when the row's width changes): reading it each frame lays the page out.
    const max = this.max()
    const tick = () => {
      const now = this.serverNow + (performance.now() - this.drawnAt) / 1000
      const reduced = !!reducedQuery?.matches
      this.draw(frame(this.capsule, now, reduced, max, this.seed))
      if (document.hidden || this.offscreen) return
      if (movesUntil(this.capsule, now, reduced, this.seed) != null) { this.frame = requestAnimationFrame(tick); return }
      const next = nextMove(this.capsule, now, reduced, this.seed)
      if (next != null) this.wake = setTimeout(() => { this.frame = requestAnimationFrame(tick) }, Math.max(0, (next - now) * 1000))
    }
    tick()
  },
  max() {
    const v = parseInt(getComputedStyle(this.el).getPropertyValue("--wx-here-max"), 10)
    return Number.isNaN(v) ? Infinity : v
  },
  draw(f) {
    const el = this.el
    const width = `${f.width}px`
    if (el.style.width !== width) el.style.width = width
    el.style.opacity = f.opacity
    el.style.transform = f.scale === 1 ? "" : `scale(${f.scale})`
    const svg = el.querySelector(".wx-here-eyes")
    if (svg) {
      const shift = f.eyes[0].cx - G.eyeCenters[0]
      svg.style.transform = shift === 0 ? "" : `translateX(${shift.toFixed(3)}px)`
      svg.style.opacity = f.eyesOpacity === 1 ? "" : f.eyesOpacity
    }
    el.querySelectorAll(".wx-eye").forEach((g, i) => {
      const e = f.eyes[i]
      const [white, pupil] = g.children
      white.setAttribute("ry", (e.whiteHeight / 2).toFixed(3))
      white.setAttribute("opacity", e.whiteOpacity.toFixed(3))
      pupil.setAttribute("cx", (e.pupilX - (e.cx - G.eyeCenters[i])).toFixed(3))
      pupil.setAttribute("rx", (e.pupilWidth / 2).toFixed(3))
      pupil.setAttribute("ry", (e.pupilHeight / 2).toFixed(3))
      // Shut, a line in fg.primary (the pupil's own colour on a light theme, the whites' on a dark one).
      pupil.style.fill = e.whiteOpacity >= 1 ? "" : `color-mix(in srgb, var(--wx-eye-pupil) ${(e.whiteOpacity * 100).toFixed(1)}%, var(--fg-primary))`
    })
    const drawn = new Map(f.avatars.map(a => [a.user, a]))
    el.querySelectorAll(".wx-here-avatar").forEach(a => {
      const d = drawn.get(a.dataset.user)
      a.hidden = !d
      if (!d) return
      a.style.left = `${d.x}px`
      a.style.opacity = d.opacity
      a.style.transform = d.scale === 1 ? "" : `scale(${d.scale})`
    })
  }
}
