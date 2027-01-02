# The UI is a function of state

Every screen shows exactly what a fresh launch would draw from the same data and the same selection. "State" is the local store (every table), explicit session state (selection, pending ticks, the open screen), and the time (the day, and the minute for relative times). A view keeps nothing of its own that changes what it shows.

## How each client follows it

- **Views get a value.** A to-do row draws from `TaskRowContent` (WxCore). It holds everything the row shows: the to-do, `TaskRowState` (checkbox, strike, pending tick), the list name, subtask progress, comment counts, unread, and the day its due label is relative to. Rows compare values: on the Mac the table diff, on iPhone SwiftUI's input comparison. So a row redraws exactly when what it shows changes, whether that's a comment, a rename or midnight. Comment rows use `CommentContent` the same way.
- **Time is state.** Both apps treat a new minute, a new day and clock or time-zone changes as a change: the Mac's `AppModel` posts `.storeDidChange`, and the iPhone's `Session` bumps `version`. Views then redraw only what differs. `RelativeTime` is never in the future ("just now" under a minute) and changes only once a minute. The web schedules a refresh for the user's local midnight and computes Today and due labels from the browser's day, not the server's. The Today widget stores a week of due dates and shows `snapshot.on(today)`, so it's right after midnight without the app running.
- **No control decides what it shows.** Clicks ask the model, and the control is redrawn from state. A failed write redraws everything: the Mac and iPhone post a change on failure, and the web bumps an `epoch` that's part of the affected controls' ids. So a checkbox, star or popup never keeps a clicked value the store doesn't have.
- **Pending UI state lives in the model.** "Ticked, written after a pause" is `PendingCompletions` in `AppModel` and `Session`, not view state. Its entries expire on their own.
- **Edit fields compare against where they started.** A title field remembers the value when editing began, writes only if you changed it, and writes to the item it was edited on. A rename that arrives while the field is untouched replaces what's shown, so leaving a field never reverts someone else's edit.
- **The selection names something that exists.** A deleted selected list falls back to the Inbox, which is what a fresh launch does. Selected to-dos that aren't shown aren't selected: Mac `reload()`, web `load/1` and `row_click`.
- **Windows and pages that show data observe it.** On the Mac: History, Sharing, the Activity popover, and Settings. Windows retitle and close with their subject, and all of them close on sign-out. On the web, everything rendered is assigned in `load/1`, which reruns on every change: no database reads at render time. Opening an item in the list that's shown, and writing on its page, rerun only `load_detail/1` (the item, its page, the rows' meta, the list as text, and on opening Activity's count), so typing stays quick; the write's own live change then reruns `load/1`. Presence changes recompute only who's here. Settings subscribes too. Changes outside the sync tree (devices, URLs, agents, security events) notify through `Wx.Api.Broadcast.user_changed/1`, and pending invitees hear about list renames and deletions.
- **Lists side by side are state too.** Which lists are open, in which order, is `AppModel.pages` on the Mac and the address on the web (`?beside=`). How wide they are is worked out from the window's width each time (`OpenListsLayout` in WxCore, `widths` in `pages.js` on the web), never kept. When they don't all fit, how far the row is scrolled is kept while the window is open, as a list's own scrolling is; a fresh launch starts at the first list.
- **So is a list's open chat.** On the Mac it's `AppModel.chatOpen`, one at a time in a window, beside the selected to-do; back and forward know it. The height you drag it to is the model's too (`AppModel.chatHeight`), for every window. On the Mac, the iPhone and the iPad it floats over its list: the button, a new message and the chat are one shape (`FloatingChat` in WxCore), and which of them it is comes from the state. Only how far it is on its way is the view's (`FloatingChatView`, `ChatMotion`). The chat's messages can be drawn before it opens (the pointer on the button, a finger on the faces): nothing shows, and nothing is marked read, until it's open. It's drawn from `ChatPane` (WxCore). A half-written message is the model's (`AppModel.chatDraft`), by list. What shows of it while it's closed is `ChatGlance` (WxCore), made from the store, the time, and session state: when the newest message came in while the list was open (`ChatArrivals`), whether the pointer is on it or it was pushed away, what was just sent from the add field, and whether notifications show (`PushSetting.shows`). On the Mac a list's chat can have a window of its own (`ChatWindowController`): the model knows which lists' chats do (`AppModel.chatWindow`), and the window is drawn as the card is. While the card is open its window is made ahead, in small steps, and dropped as the card closes: until the card is pulled out, the model doesn't know of it, nothing in it is marked read, and it's in no menu. `ListChatViewTests` compares the open chat with a fresh one after each change. On the iPhone and iPad an open chat is a place in the path (`Destination.chat`), after its list; what's on the screens is the path without it (`Session.screens`), so a to-do beside the list and the chat come and go without each other. On the iPhone it's small while a to-do is being added. What's half written, what came in, whether the card is pulled tall (until the app quits) and how tall it was dragged on an iPad (kept on the device) is `ChatSession`; `bin/ios-check state_chat` compares it with a fresh launch. `ChatSession` also keeps a comment or a to-do that's half written, by screen, until that screen is closed: folding or unfolding a phone draws the screens anew (`KeepsUnsent`). On Android it's `ChatSession` too, with which list's chat is open; how far it is on its way is `FloatingChat.Motion` (WxCore), and `bin/android-check chat` compares it with a fresh launch. On the web an open chat is in the address (`?chat=1`: the first open list's, `2` the second's), with or without a to-do, and drawn from `Wx.ChatPane` (its `glance` while it's closed). A click opens or closes it at once, and when the page's answer says something else, that counts. Only how far it is on its way is the script's (`floating_chat.js`), and the height you drag it to is the browser's (`localStorage`). `list_chat_live_test.exs` compares it with a fresh load.
- **So are an iPhone's lists at hand.** Which lists, and which were used last, is `Session.kept` (`KeptLists` in WxCore); which of the overview's stages is open is `Session.deck`. A swipe let go is "on its way to that card" (`DeckModel.going`) until the cards rest: the dots follow it at once, and the open list changes when they rest, or before anything else is done. Where every card is comes from one number for the pull and one for the swipe (`ListDeck` in WxCore), so a list and its card are the same view.
- **On a phone, the web shows one column.** Which one (the lists, a list or a to-do) is `AppLive.screen/2`, computed from the address and the data and drawn as `data-screen`; CSS shows that one. Nothing in the browser decides it, so a reload, a link and the browser's back show the same. Settings is the same, in a dialog over the lists that has the whole screen on a phone: `/app/settings` is the list of sections, and a section's address is that section (`WxWeb.SettingsPage`). `bin/web-phone-check` proves it in Chrome with touch.
- **Identity.** Sidebar items, activity rows and sharing panels are keyed by entity id, so state such as folder expansion follows the thing when it moves.

## The tests: "live equals fresh"

Each client has a test (an "oracle") that runs a scenario twice on the same data and compares:

| Client | Live run | Fresh run | Compared | Run with |
|---|---|---|---|---|
| Mac | the app open; changes made here, or as another device through the CLI signed in as the same user (`run:` action) | a relaunch on the same data folder, navigating to the same place | a dump of every visible view in every window (`ViewDump.swift`: labels with strikethrough, checkboxes, buttons, popups, fields, titles and subtitles), ordered by position | `make mac-check` (needs `bin/test-server start`, `make mac`) |
| iPhone | the app with a screen open (`route:` action); after it signals (`signal`), the CLI changes things as another device | a relaunch on the same data, straight to the same screen | simulator screenshots, pixel by pixel, with the status bar frozen | `bin/ios-check state_` (needs `bin/test-server start`, `make ios`) |
| Android | the app with a screen open (`WX_ROUTE`), after changes made there (`WX_ACTIONS`) or by the CLI as another device | a relaunch on the same data, straight to the same screen | uiautomator's dump of the app's window: every text and description, where it is and whether it's checked, ordered by position | `bin/android-check` (needs `bin/test-server start`, `bin/android run`) |
| Web | an open LiveView; changes from page events or other devices (`Wx.Api.Router`) | a fresh `live/2` of the same URL, with the same UI events replayed | the rendered HTML | `cd server && mix test test/wx_web/state_oracle_test.exs` |

Things that can differ between two runs are normalized:
- relative times (and they're separately required never to be in the future);
- LiveView ids and CSRF tokens;
- the web's control epoch (in the ids of controls a failed write or a page redraw re-creates);
- the iPhone status bar, whose colour iOS samples from the content;
- glass-control rendering noise, under 48/255 per channel. Text differs by 100 or more.

Pure rules are unit-tested in WxCore:
- `CompletionTests` and `RowContentTests`: comments and renames change a row's value but not its to-do, and the day is part of the value;
- `WidgetDayTests`: midnight without the app, and a double tap;
- `RowsKeepNoStateTests`: fails if the iPhone's `TaskRow` gains `@State` beyond its animation triggers.

View state that a fresh launch doesn't have to match:
- text being typed;
- open sheets and popovers, and tabs;
- hover;
- the toast;
- "show completed", which is a saved preference;
- the web's dismissible error banner.

What the oracles don't cover:
- **System surfaces:** notification banners, the widget on the home screen and Spotlight. Their content comes from tested functions: `TaskRowContent`, `WidgetSnapshot.on` (Android's widgets: `WidgetFace`), and the notification id that includes the content.
- **Real midnight:** `RowContentTests` and `WidgetDayTests` cover the rules.
- **The web socket disconnect:** asserted as the broadcast on the token's topic, since LiveViewTest has no transport to close.
- **Server-fetched lists in open windows** (devices, MCP URLs, agents, history) refetch on each change and each minute. They aren't diffed against a fresh fetch.
- **The browser's own state on the web:** the web oracle compares the server's HTML, so what a JavaScript hook holds (text being typed, growing fields) isn't in it.
- **Screens without a scenario:** each oracle checks the scenarios it has (`state_*` in `bin/mac-check` and `bin/ios-check`, the cases in `bin/android-check`, the tests in `state_oracle_test.exs`).

## How state reaches the screen

The same pipeline on every client. Only the left column is state; everything to the right is recomputed from it.

```mermaid
flowchart LR
  subgraph state["State"]
    store[("Store<br/>Mac and iPhone: WxCore SQLite<br/>web: Postgres via Wx.Web")]
    session["Session state<br/>selection, PendingCompletions,<br/>open screen, show-completed"]
    clock["Time<br/>minute, local day"]
  end
  subgraph values["Values (compared, not kept)"]
    row["TaskRowContent.make<br/>(RowContent.swift)"]
    comment["CommentContent<br/>(RowContent.swift)"]
    assigns["AppLive load/1 assigns<br/>row_meta, today, sidebar, detail"]
  end
  subgraph views["Views"]
    mac["Mac: NSTableView diff of row values"]
    ios["iPhone: SwiftUI rows, input comparison"]
    web["Web: HEEx render of assigns"]
  end
  store --> row & comment & assigns
  session --> row & assigns
  clock --> row & comment & assigns
  row --> mac & ios
  comment --> mac & ios
  assigns --> web

  walk["sync walk, live update,<br/>local write, failed write,<br/>minute or day tick"] -. "Mac: .storeDidChange<br/>iPhone: Session.version += 1<br/>web: {:wx_change} → load/1" .-> values
```

### What a change redraws

Each commit to the Mac's and iPhone's store says what it can show (`StoreChange`, `core/Sources/WxCore/StoreChange.swift`), so typing on a page doesn't redraw the lists on every save:

| `StoreChange` | What was written | Mac | iPhone |
|---|---|---|---|
| `bookkeeping` | sync's notes only: revisions, what waits to be sent | `.pagesDidChange` | nothing redraws |
| `pages` | the writing on a to-do's, link's or file's page too | `.pagesDidChange` | `Session.pagesVersion` |
| `everything` | anything else, and a page item's writing (its row shows it) | `.storeDidChange` | `Session.version` |

The open page draws from both signals, and so does the Mac's History (it follows revisions). While a search is open, `pages` counts as `everything`: search looks in pages' text. Something new outside the page that shows a page's writing has to follow `.pagesDidChange` and `pagesVersion` too, or its kind has to count as `everything`.

Where each piece lives:

| Piece | Mac (AppKit) | iPhone (SwiftUI) | Web (LiveView) |
|---|---|---|---|
| Change signal | `Notification.Name.storeDidChange`, `.pagesDidChange` (`mac/Wxnderlist/AppModel.swift`) | `Session.version`, `pagesVersion` (`ios/Wxnderlist/AppState.swift`) | `{:wx_change, …}` → `queue_refresh/1` → `load/1` (`server/lib/wx_web/live/app_live.ex`) |
| Row value | `TaskRowContent` (`core/Sources/WxCore/RowContent.swift`) | same, built in `Session` (`AppState.swift`) | `Wx.Web.row_meta/1` and `@today` in `load/1` |
| Pending ticks | `AppModel.pendingCompletions` (`AppModel.swift`) | `Session.pendingCompletions` (`AppState.swift`) | none (ticks write at once) |
| A failed write redraws | posts `.storeDidChange` | bumps `version` | `write/2` bumps `epoch`, part of the affected controls' ids (`app_live.ex`) |
| Midnight | the clock posts a change | the clock bumps `version` | `schedule_midnight/1` (`app_live.ex`) |

### Edit fields

A field being typed in is the one place a view holds a value the store doesn't have. It notes what it started from, so it never writes a value nobody typed:

```mermaid
sequenceDiagram
  autonumber
  participant F as Title field
  participant M as Model / store
  participant O as Another device

  F->>F: begin editing: base = (task id, stored title)
  O->>M: rename to "B" (live update or walk)
  alt field untouched
    M->>F: shows "B", base becomes "B"
  else typed already
    Note over F: keeps what was typed
  end
  F->>F: end editing
  alt text != base
    F->>M: write the text, to the task in base (not the one now selected)
  else unchanged
    Note over F: write nothing
  end
  M->>F: show the stored title (a failed write shows the old one)
```

Mac: `TaskDetailViewController.titleBase` (`mac/Wxnderlist/TaskDetailViewController.swift`). iPhone: `TaskDetailView.titleBase` (`ios/Wxnderlist/TaskDetailView.swift`). Web: `begin_title` and `begin_subtask` in `server/lib/wx_web/live/app_live.ex`.

The Mac detail page (`mac/Wxnderlist/PageEditor.swift`) follows the same rule for a whole page:
- It remembers the page as it was when editing began.
- A save puts your changes on top of that, then merges them into the stored page. So an edit someone else made in the meantime stays.
- Only one save runs at a time, and each one starts from what the last one wrote.
- Opening a to-do never writes anything.

The iPhone detail page draws the page's blocks (`PageText.draw`, passing `fixtures/pages.json`) in one text view, with subtask boxes, tiles and dividers over it. The same rule holds:
- The first change notes the page as stored (`PageBase`), and my draft starts from it.
- A save writes the edits from that base to my draft (`PageText.edits(from:to:)`, then `SyncEngine.editPage(taskID:from:_:)`), merged into the stored page. The next save starts from what that one wrote, so nothing is added twice.
- Until the last save is written (and while there's typing not yet saved), the page draws my draft; then it draws from the store. `PageEditing` in `ios/Wxnderlist/PageView.swift`.
- The text view gets the page's lines with a count of the changes made when they were read. Lines older than what's been typed since aren't drawn, so they can't put typed letters back.

A page is a list of blocks ([architecture.md](architecture.md#page)), drawn by the same rules everywhere (`fixtures/pages.json`, `draws`; the server's `Wx.PageBlocks.draw/2`). The web detail page edits each text block as its own field, keyed by the block's id; subtasks, files, links and dividers are objects between them. Edits are page ops (`fixtures/pages.json`, `edits`; the server runs them in its NIF, `Wx.Automerge.page_apply/2`). The same rule holds:
- Beginning to type notes the page as stored (`PageBase`; the web's `begin_page`).
- A save applies my ops (`set_text` for typing; `split`, `insert`, `remove`, `set_style`… for a line that became a subtask, a heading, a divider or a link) to the page as it was then, and merges that document into the stored one (`SyncEngine.editPage`, `Wx.Pages.write_from`). The next save starts from my document, so nothing is added twice.
- While typing, and until the last save is written, the field shows what was typed; then it draws from the store. A change of the page's shape redraws the whole page from state (a new `epoch`), and the reply puts the caret back. Web: the textareas hold the typing, the / menu and a block selected by Backspace (`server/assets/js/page.js`); the server draws everything else.
- The end field (drawn when the page doesn't end in text) has an id made from the page's state (`end_block_id/2`), so a fresh load draws the same; its first save appends blocks for what's drawn above it, then a text block with that id, so the field typing carries on in is the same element.
- Web tests: `server/test/wx_web/detail_page_test.exs`, and the detail page scenarios in `state_oracle_test.exs`. The iPhone page: `bin/ios-check state_link_item_page_from_another_device` (a link item's page, a subtask added elsewhere).

## How each oracle works

All three do the same thing: get to a screen, change data while it's open, and compare what's shown with a fresh start on the same data and the same selection.

### Mac: `make mac-check` (`bin/mac-check`)

```mermaid
sequenceDiagram
  autonumber
  participant S as bin/mac-check oracle()
  participant CLI as wx CLI, profile "other" (same user)
  participant A1 as Mac app, run 1 (live)
  participant A2 as Mac app, run 2 (fresh)
  participant Srv as test server

  S->>CLI: wx login --dev (a second device of the same account)
  S->>A1: launch with WX_APP_HOME=home,<br/>WX_SNAPSHOT_ACTIONS = data actions + view actions,<br/>WX_SNAPSHOT_DUMP=live.txt
  A1->>Srv: sign in, sync
  A1->>CLI: "run:" actions shell out to the CLI (changes from another device)
  CLI->>Srv: writes
  Srv-->>A1: live updates
  A1->>S: ViewDump.dump() → live.txt, quit
  S->>A2: relaunch on the same WX_APP_HOME with only the view actions,<br/>WX_SNAPSHOT_DUMP=fresh.txt
  A2->>S: ViewDump.dump() → fresh.txt
  S->>S: live.txt == fresh.txt, line by line,<br/>and no relative time in the future
```

`ViewDump` (`mac/Wxnderlist/ViewDump.swift`) walks every window's view tree generically, so new screens are covered without new code: labels (with strikethrough), checkboxes, buttons, popups, fields, window titles and subtitles, siblings ordered by position. The scenarios are the `state_*` functions in `bin/mac-check`.

### iPhone: `bin/ios-check state_` (`bin/ios-check`)

```mermaid
sequenceDiagram
  autonumber
  participant S as bin/ios-check oracle()
  participant Sim as Simulator
  participant A1 as App, live run
  participant CLI as wx CLI (same user)
  participant A2 as App, fresh run

  S->>Sim: freeze the status bar (9:41, full battery)
  S->>A1: launch with WX_ROUTE and WX_ACTIONS<br/>("route:task:Milk · wait · signal · wait")
  A1->>A1: route opens the screen
  A1->>S: "signal" writes Documents/automation-signal
  S->>CLI: remote(cli): rename, comment, check a box…
  CLI-->>A1: arrives through the server while the screen is open
  A1->>S: screenshot live.png
  S->>A2: relaunch on the same data, straight to WX_ROUTE
  A2->>S: screenshot fresh.png
  S->>S: pixel diff below the status bar (150 rows),<br/>a pixel differs if a channel is off by more than 48/255
```

The automation actions are in `ios/Wxnderlist/Automation.swift`. Pixels, not a view dump, because SwiftUI has no public view tree to walk; the 48/255 tolerance absorbs glass-control noise while text differs by 100 or more.

### Android: `bin/android-check`

Each case signs a new account in with `wx` (a profile in the output folder) and makes what it needs there. Then it launches the app with WX_ extras on the intent (`am start --es`), which a debug build passes to `android/Sources/WxnderlistApp/Automation.swift` (Main.kt; a release ignores them): a development sign-in as the same person, the actions, then the route. When the screen shows what the case expects and two dumps a second apart agree, the CLI makes its change; when the screen has settled again, that's the live dump. The app is stopped and launched again straight to the route for the fresh dump. Relative times ("2m") are normalized. The dumps are kept in `<bin/test-server out>/android-check`.

### Web: `server/test/wx_web/state_oracle_test.exs`

```mermaid
sequenceDiagram
  autonumber
  participant T as ExUnit test
  participant V as live(conn, path)
  participant R as Wx.Api.Router (as another device)
  participant F as fresh live(conn, path)

  T->>V: mount, replay(ui): select a to-do, open a panel
  alt change on the page
    T->>V: render_click(view, event, params)
  else change from another device
    T->>R: Router.call(method, path, params, user)
    R-->>V: {:wx_change, …} on user:ID
  end
  T->>V: settle: render, sleep 150 ms (refreshes coalesce for 80 ms), render
  T->>F: mount the same path, replay(ui), settle
  T->>T: normalize both (LiveView ids, CSRF tokens, epoch in control ids,<br/>relative times) and compare, with a line diff on failure
  T->>T: refute any "in N seconds/minutes/hours"
```

`WxWeb.StateOracle` (`server/test/support/state_oracle.ex`) holds `replay/2`, `settle/1`, `assert_fresh/4` and `normalize/1`. The tests sign in with a real device token and put the token's socket id in the session, like a browser (`state_oracle_test.exs`).
