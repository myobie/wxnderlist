// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/wxnderlist"
import topbar from "../vendor/topbar"
import {AddField, AddMenu, CommentBar, CommentForm, DetailCard, GrowingField, ResetOnSubmit, TitleField, Uploaders, keepDraft} from "./notes"
import {Chat, ChatMessage, MessageForm} from "./chat"
import {ChatButton, FloatingChat, chatWillChange} from "./floating_chat"
import {Rows, RowMenu, TrashRows, Sidebar, Keys, Dialog, Idle, Toast} from "./interactions"
import {Page, PageText, PageBlock} from "./page"
import {WhenPopover, WhenGrid} from "./when"
import "./phone"
import "./theme_color"
import {AgentAvatar} from "./agent_avatar"
import {PresenceCapsule} from "./presence_capsule"
import {Pills} from "./pills"
import {QueryField} from "./query_field"
import {Pages, pagesWillChange} from "./pages"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
// ⌘K's field: ⌥↩ on the quick add row picks the list it goes to (instead of submitting).
const CommandField = {
  mounted() {
    this.el.addEventListener("keydown", e => {
      if (e.key !== "Enter" || !e.altKey) return
      e.preventDefault()
      e.stopImmediatePropagation()
      this.pushEvent("cmd_key", {key: "Enter", altKey: true})
    }, true)
  },
}

const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken, tz_offset: -new Date().getTimezoneOffset(), time_zone: Intl.DateTimeFormat().resolvedOptions().timeZone, languages: navigator.languages},
  uploaders: Uploaders,
  hooks: {...colocatedHooks, AddField, AddMenu, Chat, ChatButton, ChatMessage, FloatingChat, MessageForm, CommentBar, CommentForm, DetailCard, TitleField, ResetOnSubmit, Rows, RowMenu, TrashRows, Sidebar, Keys, Dialog, Idle, Toast, GrowingField, Page, PageText, PageBlock, WhenPopover, WhenGrid, AgentAvatar, PresenceCapsule, CommandField, Pills, Pages, QueryField},
  dom: {onBeforeElUpdated(from, to) { keepDraft(from, to); chatWillChange(from, to); return pagesWillChange(from, to) }},
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}


// The server rechecks ownership, folder access and the exact grant at approval.
const consent = document.querySelector("form.mcp-consent")
if (consent) {
  for (const picker of consent.querySelectorAll(".mcp-reconnect select")) {
    const showGrant = () => {
      for (const grant of picker.closest(".mcp-reconnect").querySelectorAll("[data-grant]")) {
        grant.hidden = picker.value !== grant.dataset.grant
      }
    }
    picker.addEventListener("change", () => {
      showGrant()
      if (!picker.value) return
      // Replacing a restricted grant should never silently restore a permission.
      const scopes = picker.selectedOptions[0].dataset.scopes.split(" ")
      for (const scope of ["wx:write", "wx:share"]) {
        if (!scopes.includes(scope)) consent.elements.namedItem(scope).checked = false
      }
    })
    window.addEventListener("pageshow", showGrant)
    showGrant()
  }
}
