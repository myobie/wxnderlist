// How a chat's bubbles sit together, as WxCore's ChatBubbles (fixtures/list_chat.json, `bubbles`).

export const CORNER = 12, JOINED = 6

// The widest a bubble gets in a chat this wide.
export const maxWidth = chat => Math.max(120, chat - 72)

// Tighter corners where a bubble is joined to the one above or below in its run (their widths, null for none).
// `near` is the side its run lines up on. At the bottom, on that side, it's always tight.
export function corners(width, above, below) {
  const far = other => other != null && width <= other + 1 ? JOINED : CORNER
  return {nearTop: above == null ? CORNER : JOINED, nearBottom: JOINED, farTop: far(above), farBottom: far(below)}
}
