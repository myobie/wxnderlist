// A list's chat over its list, as WxCore's FloatingChat (core/Sources/WxCore/FloatingChat.swift): how big things are, where
// they are and how they move. Wide windows have the Mac's card, phones the iPhone's. fixtures/floating_chat.json has the
// cases both pass.

export const MAC = {button: 32, face: 20, overlap: 4, inset: 6, beforeIcon: 6, afterIcon: 8, icon: 20, count: 24, countPad: 6, countText: 11,
  preview: 32, previewFace: 20, previewInset: 6, previewCount: 24, header: 48, headerFace: 24, headerOverlap: 3, inside: 12, top: 22, bottom: 22, least: 440, most: 600}
export const PHONE = {button: 36, face: 24, overlap: 4, inset: 6, beforeIcon: 8, afterIcon: 8, icon: 20, count: 28, countPad: 8, countText: 13,
  preview: 52, previewFace: 32, previewInset: 9, previewCount: 36, header: 44, headerFace: 28, headerOverlap: 3, inside: 12, top: 26, bottom: 33, least: 300, most: 455}

const WIDEST_PREVIEW = 328, LEAST_PREVIEW = 150, MAC_WIDTH = 376, SIDE = 8, LEAST_SET = 240

// How fast a spring is, in seconds, and how little it swings past its end (1: not at all).
export const PACES = {
  mac: {opens: [0.26, 0.9], closes: [0.22, 1], preview: [0.28, 0.9]},
  phone: {opens: [0.30, 0.88], closes: [0.26, 1], preview: [0.30, 0.9]},
}

// How wide a wide window's new message is: as its words, up to what there's room for. null: no room for words.
// `count`: the count's whole width (0: none).
export function macPreviewWidth(words, count, room) {
  const most = Math.min(WIDEST_PREVIEW, room)
  if (most < LEAST_PREVIEW) return null
  return Math.min(MAC.previewInset + MAC.previewFace + 8 + Math.ceil(words) + (count > 0 ? 8 + count + 4 : 13), most)
}

// A box is {x, y, width, height, top, bottom}: from the top left of what it's in, and its corners.
// The open chat in its list, whose rows end `side` from both edges. `button`: where that ends, and its top. `title`: where
// the list's name ends. Beside the name if that fits, else under it.
export function macCard({width, height, side, button: [right, y], title, tall}) {
  const beside = right - MAC_WIDTH >= title + 16
  const at = beside ? y : y + MAC.button + 12
  const wide = beside ? MAC_WIDTH : Math.min(MAC_WIDTH, Math.max(0, width - 2 * side))
  return {x: (beside ? right : width - side) - wide, y: at, width: wide, height: Math.min(tall, Math.max(0, height - at - side)), top: MAC.top, bottom: MAC.bottom}
}

// How tall it is where there's room. `bare`: nobody has written yet. `set`: the height you dragged it to.
export function macTall(content, bare, set) {
  if (bare) return Math.min(content, MAC.most)
  return set == null ? Math.min(Math.max(content, MAC.least), MAC.most) : Math.max(LEAST_SET, set)
}

// The height to keep for a card dragged to `height`, in a list that has room for `most`.
export const macSet = (height, most) => Math.round(Math.max(LEAST_SET, Math.min(height, most)))

// A phone's: under the list's name (`top`), with the keyboard over the screen's last `keyboard`.
export function phoneCard({width, height, keyboard, top, content, box, bare, writing}) {
  const wanted = PHONE.header + content + box
  let tall
  if (writing && keyboard > 0) {
    const room = height - keyboard - SIDE - top
    tall = bare ? Math.min(wanted, room) : room
  } else tall = Math.min(Math.max(wanted, bare ? 0 : PHONE.least), phoneMost(height, top))
  return {x: SIDE, y: top, width: width - 2 * SIDE, height: Math.max(0, tall), top: PHONE.top, bottom: PHONE.bottom}
}

// (90: where a to-do is added, at the bottom.)
export const phoneMost = (height, top) => Math.min(PHONE.most, Math.round(height * 0.56), height - top - 90)

// A phone's new message, across the screen where the card would be.
export const phonePreview = (width, top) => ({x: SIDE, y: top, width: width - 2 * SIDE, height: PHONE.preview, top: PHONE.preview / 2, bottom: PHONE.preview / 2})

// The one shape between the button, a new message and the chat. `open`, `v`: how far it has grown into the chat, and into
// the message (0 to 1). A spring goes a little past its end; the corners don't.
export function shape(button, preview, card, open, v) {
  const rest = 1 - open - v, at = key => button[key] * rest + preview[key] * v + card[key] * open
  const width = Math.max(at("width"), 1), height = Math.max(at("height"), 1)
  const corner = key => Math.min(Math.max(0, at(key)), height / 2, width / 2)
  return {x: at("x"), y: at("y"), width, height, top: corner("top"), bottom: corner("bottom")}
}

// Where the `i`th face is as the button grows. `writes`: it's who wrote the new message. `extra`: it's only there for that.
export function face(i, {writes = false, extra = false}, open, v, s) {
  const rest = 1 - open - v
  const small = [s.inset + i * (s.face - s.overlap), (s.button - s.face) / 2, s.face]
  const large = [s.inside + i * (s.headerFace - s.headerOverlap), s.inside, s.headerFace]
  const said = writes ? [s.previewInset, (s.preview - s.previewFace) / 2, s.previewFace] : [s.previewInset + (s.previewFace - s.face) / 2, (s.preview - s.face) / 2, s.face]
  const [x, y, size] = small.map((n, k) => n * rest + said[k] * v + large[k] * open)
  return {x, y, size: Math.max(1, size), opacity: extra ? step(0.3, 0.9, v) : writes ? 1 : 1 - step(0.1, 0.75, v)}
}

// How much of each part shows on the way: the button's icon or count; the new message's words; the chat; its ⋯ and ×; the
// shadow. `chatY`: the chat comes down into its place by this much. `floats`: a new message has a shadow (a phone's).
export function parts(open, v, floats) {
  return {icon: 1 - step(0.02, 0.25, open + v), words: step(0.5, 0.95, v) * (1 - step(0, 0.3, open)), chat: step(0.05, 0.4, open),
    controls: step(0.45, 0.9, open), lift: step(0, 0.3, floats ? open + v : open), chatY: (1 - step(0.3, 1, open)) * -8}
}

// 0 up to `a`, 1 from `b`, and eased between.
export function step(a, b, x) {
  const t = Math.min(1, Math.max(0, (x - a) / (b - a)))
  return t * t * (3 - 2 * t)
}

// Turned round on its way, it keeps its speed.
export class Spring {
  constructor(value, pace) { this.value = this.target = value; this.speed = 0; this.pace = pace }
  get rests() { return this.value === this.target && this.speed === 0 }
  jump(to) { this.value = this.target = to; this.speed = 0 }
  move(seconds) {
    if (this.rests) return
    const [response, damping] = this.pace, w = 2 * Math.PI / response, h = Math.min(Math.max(0, seconds), 0.034) / 4
    for (let i = 0; i < 4; i++) {
      this.speed += (-w * w * (this.value - this.target) - 2 * damping * w * this.speed) * h
      this.value += this.speed * h
    }
    if (Math.abs(this.value - this.target) < 0.0006 && Math.abs(this.speed) < 0.01) this.jump(this.target)
  }
}
