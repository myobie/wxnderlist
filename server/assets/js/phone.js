// The web app on a phone (app.css, On a phone): the keyboard's room, and Back.

// What app.css calls a phone.
export const PHONE = "(max-width: 699px), (max-height: 500px) and (pointer: coarse)"

// Shows `el` over everything (the browser's top layer), or puts it back. Inside something that
// scrolls, Safari cuts off what's fixed at the scroller's edges, and draws the rest of the page over it.
export const onTop = (el, show) => {
  if (!el?.showPopover) return
  if (show) {
    if (!el.popover) el.popover = "manual"
    if (!el.matches(":popover-open")) el.showPopover()
  } else if (el.popover) {
    if (el.matches(":popover-open")) el.hidePopover()
    el.removeAttribute("popover")
  }
}

// The keyboard covers the page without making it smaller (Safari moves the page up instead,
// and its top goes out of sight). While it's up, the app is as tall as what's left, so its
// top stays and the field being typed in is above the keys: --app-h is that height, --kb
// what's covered under it (for the sheets along the bottom).
const seen = window.visualViewport
if (seen) {
  const root = document.documentElement
  const stay = () => { if (root.classList.contains("wx-keyboard") && seen.offsetTop > 0 && document.querySelector(".wx-app")) window.scrollTo(0, 0) }
  const fit = () => {
    // Zoomed in by hand: leave it alone.
    const covered = seen.scale > 1.01 ? 0 : Math.round(root.clientHeight - seen.height)
    const up = covered > 120 && matchMedia("(pointer: coarse)").matches
    root.classList.toggle("wx-keyboard", up)
    if (!up) {
      root.style.removeProperty("--app-h")
      root.style.removeProperty("--kb")
      return
    }
    root.style.setProperty("--app-h", `${seen.height}px`)
    root.style.setProperty("--kb", `${covered}px`)
    // The app and its sheets never need the page moved up: they're already above the keys.
    stay()
    document.activeElement?.scrollIntoView?.({block: "nearest"})
  }
  seen.addEventListener("resize", fit)
  seen.addEventListener("scroll", stay)
}

// Back goes up one: the to-do's list, or the lists. When that's also where the browser's back
// goes, it is the browser's back (the next swipe goes one further, not here again); opened from
// a link, there's nothing behind, and the link's own replace goes up.
window.addEventListener("click", e => {
  const link = e.target.closest?.("a.wx-back")
  if (!link || e.metaKey || e.ctrlKey || e.shiftKey || e.button !== 0) return
  const nav = window.navigation
  if (!nav?.currentEntry || nav.entries()[nav.currentEntry.index - 1]?.url !== link.href) return
  e.preventDefault()
  e.stopImmediatePropagation()
  history.back()
}, true)
