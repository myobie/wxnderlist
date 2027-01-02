#if DEBUG
import AppKit
import Quartz
import WxCore

// What bin/mac-check drives the app with. Development builds only: none of it is in a release.

/// What `wait:N` waits for in a check: the app settled, at most N ms. Settled
/// is no edit being written, sync idle with nothing left to send, nothing changed (the store, sync)
/// for `quiet`, and at least `quiet` since the wait began (for the animation a
/// click starts); after a `run:` (another device's write), its change has
/// arrived too. Most waits end in a few hundred ms instead of their cap.
/// `sleep:N` still waits exactly N, for what a timer does (fades, delays).
@MainActor final class Settle {
    let model: AppModel
    private(set) var changes = 0
    private var lastChange = Date()
    private var observers: [NSObjectProtocol] = []
    let quiet: TimeInterval = 0.3

    init(model: AppModel) {
        self.model = model
        for name in [Notification.Name.storeDidChange, .pagesDidChange, .syncStatusDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: model, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.changes += 1
                    self?.lastChange = Date()
                    self?.resumeWaiting()
                }
            })
        }
        // The last of the work the app put off is done (Deferred).
        observers.append(NotificationCenter.default.addObserver(forName: .deferredDidFinish, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeWaiting() }
        })
    }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// `arrivedAfter`: a change count from before a `run:` step; its change must have come in.
    /// `root`: the server's root after a `run:`; the store's root reaching its revision means
    /// everything that run wrote is here (some change arriving isn't enough: four lists made
    /// one after another can come in two syncs).
    func wait(atMost limit: TimeInterval, arrivedAfter mark: Int?, root: RootRecord? = nil) async {
        let start = Date()
        while Date().timeIntervalSince(start) < limit {
            let idle: Bool = { if case .idle = model.syncStatus { true } else { Self.noServer } }()
            let sent = Self.noServer || !((try? model.store.hasPending()) ?? true)
            let reached = root.map { root in ((try? model.store.revision(of: .root, id: root.id)) ?? nil).map { $0 >= root.revision } ?? false } ?? true
            let arrived = (mark.map { changes > $0 } ?? true) && reached
            let ready = idle && sent && arrived && Deferred.count == 0 && model.writing == 0
            let calmAt = max(lastChange, start).addingTimeInterval(quiet)
            if ready, Date() >= calmAt { return }
            // Woken by the next change, or when it would be calm (if the rest already holds).
            let end = start.addingTimeInterval(limit)
            let until = ready ? min(calmAt, end) : end
            await nextChange(within: until.timeIntervalSinceNow)
        }
    }

    /// No server to wait for: changes stay here. WX_SNAPSHOT_OFFLINE=1, or after the step `offline`.
    static var noServer = ProcessInfo.processInfo.environment["WX_SNAPSHOT_OFFLINE"] == "1"

    /// After each step: what the step started has run (the main queue's work it queued,
    /// layout), nothing the app put off is left (Deferred), and sync is idle with nothing
    /// left to send. No fixed pause: it goes on as soon as that's true, checked again on
    /// each store, sync or Deferred change (at most `limit`).
    func step(atMost limit: TimeInterval = 10) async {
        await Self.drain()
        let start = Date()
        while Date().timeIntervalSince(start) < limit {
            // A check with no server (WX_SNAPSHOT_OFFLINE=1) has no sync to wait for: offline is settled.
            let idle: Bool = switch model.syncStatus {
            case .idle: true
            case .offline: Self.noServer
            default: false
            }
            let sent = Self.noServer || !((try? model.store.hasPending()) ?? true)
            if idle, sent, Deferred.count == 0 { break }
            if Date().timeIntervalSince(start) >= limit - 0.01 {
                // Never expected: says what held the step up.
                NSLog("snapshot: step unsettled after \(limit)s: sync \(model.syncStatus), unsent \(!sent), deferred \(Deferred.count)")
                Snapshot.unsettled.append("\(model.syncStatus) unsent:\(!sent) deferred:\(Deferred.count)")
                break
            }
            await nextChange(within: limit - Date().timeIntervalSince(start))
        }
        await Self.drain()
    }

    /// What `find` finds, as soon as it's there: tried now and again on each store, sync or
    /// Deferred change (at most `limit`). For a step naming what another device makes: it
    /// may come in after the step before settled.
    func until<T>(atMost limit: TimeInterval = 10, _ find: () -> T?) async -> T? {
        let start = Date()
        while true {
            await Self.drain()
            if let found = find() { return found }
            let left = limit - Date().timeIntervalSince(start)
            if left <= 0 { return nil }
            await nextChange(within: left)
        }
    }

    /// The main queue's work queued so far has run (twice: work it queues in turn), then layout and display.
    static func drain() async {
        for _ in 0..<2 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } }
        for window in NSApp.windows where window.isVisible { window.layoutIfNeeded(); window.displayIfNeeded() }
    }

    /// Returns at the next store or sync change (the observers above resume it), or after `seconds`.
    private func nextChange(within seconds: TimeInterval) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            waiting.append(c)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(max(0, seconds)))
                self?.resumeWaiting()
            }
        }
    }

    private var waiting: [CheckedContinuation<Void, Never>] = []

    fileprivate func resumeWaiting() {
        let all = waiting
        waiting = []
        all.forEach { $0.resume() }
    }
}

/// `WX_SNAPSHOT=/path/file.png` renders the main window to a PNG after the
/// first sync and quits. Lets tests and agents see the UI without screen
/// recording permission. `WX_SNAPSHOT_SELECT=<smart list or list title>` picks
/// what to show first; `WX_SNAPSHOT_TASK=<title>` selects a to-do.
enum Snapshot {
    /// settingsClicksAfterSwitch: whether, the moment Appearance is chosen, the window is its size
    /// and General's controls have left it (no crossfade to click into).
    nonisolated(unsafe) static var settingsSwitchedAtOnce: Bool?
    /// Steps nobody handled (mac-check fails on any: a typo or a lost step).
    nonisolated(unsafe) static var unhandled: [String] = []
    /// Steps the app never settled after (Settle.step's limit): what held each up.
    nonisolated(unsafe) static var unsettled: [String] = []
    /// The detail's widths, each time a "widths" step measured them.
    nonisolated(unsafe) static var widths: [[String: Double]] = []
    /// The list's rows as the table has them, each time a "rowsNow" step read them: titles in
    /// order, a hidden one (being dragged) with "(hidden)" after it.
    nonisolated(unsafe) static var rowsSeen: [[String]] = []
    /// The page each `pageNow` step saw, with the step's name ("pages_seen").
    nonisolated(unsafe) static var pagesSeen: [[String: Any]] = []
    /// The pointer each "pagePointer" step saw ("hand", "arrow", "iBeam" or "other").
    nonisolated(unsafe) static var pointers: [String] = []
    /// The last "show" step: how the list it left went (the fade's seconds, the rows moving by themselves).
    nonisolated(unsafe) static var listSwitch: [String: Any] = [:]
    /// Under a check (WX_SNAPSHOT): every frame a presence capsule draws, as [time, width, scale, opacity,
    /// the first eye's white's height, its pupil's x],
    /// so a check can see it grow in and shrink away rather than only where it settles.
    nonisolated(unsafe) static var capsuleFrames: [[Double]]? = ProcessInfo.processInfo.environment["WX_SNAPSHOT"] == nil ? nil : []
    /// Under a check: each agent face's eyes drawn while its clock runs, [time, its window on screen].
    nonisolated(unsafe) static var agentEyeFrames: [[Double]]? = ProcessInfo.processInfo.environment["WX_SNAPSHOT"] == nil ? nil : []
    /// Each "dropInGroup" step: the row the drop lands under, or "refused".
    nonisolated(unsafe) static var groupDrops: [String] = []
    /// The rows ringed each time a "rowMenu" step opened the row menu.
    nonisolated(unsafe) static var menuRings: [[String]] = []
    /// The items of the last sidebar row menu a "sidebarMenu" step opened.
    nonisolated(unsafe) static var sidebarMenu: [String] = []
    /// Where the detail title's letters are drawn, each time a "titleInk" step looked.
    nonisolated(unsafe) static var titleInk: [[String: Any]] = []
    /// What the last activityMenu step's invitation menu offered, and each comment's menu (commentMenu).
    nonisolated(unsafe) static var reportMenu: [String] = []
    nonisolated(unsafe) static var activityRows: [Int] = []
    /// The capture panel as quickCaptureOpen saw it, and whether it was still open after a button.
    nonisolated(unsafe) static var quickCapture: [String: Any] = [:]
    nonisolated(unsafe) static var quickCaptureOpenAfter: Bool?
    nonisolated(unsafe) static var activityWindow: NSWindow?
    nonisolated(unsafe) static var commentMenus: [[String]] = []
    /// Each right-click menu a "menu" step opened, by "kind:name" (its items' titles, no separators).
    nonisolated(unsafe) static var menus: [String: [String]] = [:]
    static func scheduleIfRequested(_ controller: MainWindowController) {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["WX_SNAPSHOT"] else { return }
        let model = controller.model
        Task {
            await model.coordinator.syncNow()
            await Settle.drain()
            if let select = env["WX_SNAPSHOT_SELECT"] {
                if let kind = Store.SmartList(rawValue: select) {
                    model.selection = .smart(kind)
                } else if let list = (try? model.store.lists())?.first(where: { $0.title == select || ($0.isInbox && select == "Inbox") }) {
                    model.selection = .list(list.id)
                }
            }
            await Settle.drain()
            if let title = env["WX_SNAPSHOT_TASK"], let task = model.visibleTasks().open.first(where: { $0.title == title }) {
                model.selectedTaskIDs = [task.id]
                await Settle.drain()
            }
            // WX_SNAPSHOT_ACTIONS="select:Pack|map; toggleStarred:; add:buy milk tomorrow; wait:500"
            PageEditor.automated = true
            SnapshotDialogs.watchWindows()
            let settle = Settle(model: model)
            // The change count before the last `run:` (another device), until a wait sees its change.
            var awaitingRun: Int?
            for step in (env["WX_SNAPSHOT_ACTIONS"] ?? "").split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) where !step.isEmpty {
                let (verb, arg) = step.firstIndex(of: ":").map { (String(step[..<$0]), String(step[step.index(after: $0)...])) } ?? (step, "")
                // No real events here, so each page step is one undo step by hand (as a key press is for a person).
                // Steps that only select or look make none: an empty one would take a ⌘Z of its own.
                let noUndoStep = ["pageUndo", "pageRedo", "pageSelect", "pageSelectWords", "pageLineStart", "pageLineEnd", "pageNow", "pageLeave"]
                let pageUndo = verb.hasPrefix("page") && !noUndoStep.contains(verb) ? controller.detail.pageEditor?.textView.undoManager : nil
                pageUndo?.groupsByEvent = false
                pageUndo?.beginUndoGrouping()
                defer {
                    // Only if the group is still open (the text view may have closed it, and an unmatched end throws).
                    if let pageUndo, pageUndo.groupingLevel > 0 { pageUndo.endUndoGrouping() }
                    pageUndo?.groupsByEvent = true
                }
                if await Snapshot.dialogStep(verb, arg, controller, picturePath: path) {
                    await settle.step()
                    continue
                }
                switch verb {
                case "select":
                    let titles = arg.split(separator: "|").map(String.init)
                    let (open, done) = model.visibleTasks()
                    model.selectedTaskIDs = (open + done).filter { titles.contains($0.title) }.map(\.id)
                case "add":
                    // As typed in the add field with no date clicked.
                    model.addTask(arg, dates: .tapped(nil))
                    // With a server, sending it is what the step waits for. Offline, the to-do itself.
                    if Settle.noServer { _ = await settle.until { model.visibleTasks().0.contains { $0.title == arg } ? true : nil } }
                case "acceptInvites":
                    // What clicking Accept on each invitation does (without the alert).
                    for m in (try? model.store.myMemberships()) ?? [] where !m.isAccepted {
                        model.perform { try await $0.acceptInvite(membershipID: m.id) }
                    }
                case "setting":
                    let parts = arg.split(separator: "=", maxSplits: 1).map(String.init)
                    if parts.count == 2 { model.perform { try await $0.setSetting(parts[0], parts[1]) } }
                case "comment":
                    controller.detail.commentField.stringValue = arg
                    controller.detail.addComment()
                case "history":
                    // Open a to-do's history by title, or the list's with "list:<title>" (its ⋯: the popover;
                    // "listWindow:<title>" for the window the menus open).
                    if arg.hasPrefix("list:"), let list = (try? model.store.lists())?.first(where: { $0.title == String(arg.dropFirst(5)) }) {
                        if model.selection != .list(list.id) { model.selection = .list(list.id) }
                        controller.tasks.showCurrentListHistory()
                    } else if arg.hasPrefix("listWindow:"), let list = (try? model.store.lists())?.first(where: { $0.title == String(arg.dropFirst(11)) }) {
                        HistoryWindowController.show(model: model, .list(list.id), title: list.title)
                    } else if let task = model.visibleTasks().open.first(where: { $0.title == arg }) {
                        HistoryWindowController.show(model: model, .task(task.id), title: task.title)
                    }
                case "settings":
                    // Open Settings at a pane, by its name ("Appearance").
                    SettingsWindowController.show(model: model)
                    // Once it's on screen (as a click on a pane would be).
                    await settle.step()
                    SettingsWindowController.shared?.choose(pane: arg)
                case "intent":
                    _ = try? await AddToDoIntent(text: arg).perform()
                case "dropOn":
                    // Drop the selected to-dos on a smart list (drop to apply).
                    if let kind = Store.SmartList(rawValue: arg) { controller.sidebar.apply(kind, to: Array(model.selectedTaskIDs)) }
                case "service":
                    // What "Add to Wxnderlist" in the Services menu does with text (\n for new lines).
                    let text = arg.replacingOccurrences(of: "\\n", with: "\n")
                    let url = text.split(whereSeparator: \.isWhitespace).map(String.init).first { $0.hasPrefix("http") }
                    if let item = SharedInbox.Item.from(text: text == url ? nil : text, url: url) { ServicesProvider.add(item, model: model) }
                case "command":
                    // ⌘K, type the query, ↩: runs the top match on the selection.
                    CommandBarPanel.toggle(controller)
                    if let bar = CommandBarPanel.current {
                        bar.field.stringValue = arg
                        bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
                        bar.run(0)
                    }
                case "clickMargin":
                    // A click beside the to-dos, level with the first one: "left" or "right" margin.
                    let list = controller.tasks
                    list.view.layoutSubtreeIfNeeded()
                    let table = list.table
                    if table.numberOfRows > 0 {
                        let row = list.view.convert(table.rect(ofRow: 0), from: table)
                        let x = arg == "left" ? max(2, row.minX - 8) : min(list.view.bounds.maxX - 2, row.maxX + 8)
                        list.clicked(at: NSPoint(x: x, y: row.midY))
                    }
                case "captureEmail":
                    // What Services ▸ Capture to Wxnderlist adds for Mail's selected message: "subject|sender|message-id".
                    let p = arg.components(separatedBy: "|")
                    if p.count == 3 { ServicesProvider.add(SharedInbox.Item.email(subject: p[0], sender: p[1], messageID: p[2]), model: model) }
                case "quickCapture":
                    // The capture keys' panel, prefilled with a page ("title|address"), then Return.
                    let p = arg.components(separatedBy: "|")
                    let item = SharedInbox.Item.from(text: nil, url: p.count > 1 ? p[1] : nil, pageTitle: p[0])
                    QuickCapturePanel.show(model: model, item: item)
                    QuickCapturePanel.current?.add()
                case "quickCaptureOpen":
                    // The capture keys' panel with a page ("title|address"), left open (its preview fetched).
                    let p = arg.components(separatedBy: "|")
                    QuickCapturePanel.show(model: model, item: SharedInbox.Item.from(text: nil, url: p.count > 1 ? p[1] : nil, pageTitle: p[0]))
                    if let panel = QuickCapturePanel.current {
                        _ = await settle.until(atMost: 5) { panel.about.stringValue.isEmpty ? nil : true }
                        Snapshot.quickCapture = Self.quickCaptureReport(panel)
                    }
                case "quickCaptureShot":
                    // The open capture panel at 2× into a PNG.
                    if let content = QuickCapturePanel.current?.contentView { Self.shot(content, to: arg) }
                case "quickCaptureButton":
                    // A click on the panel's Add or Cancel.
                    if let panel = QuickCapturePanel.current {
                        (arg == "Add" ? panel.addButton : panel.cancelButton).performClick(nil)
                        Snapshot.quickCaptureOpenAfter = QuickCapturePanel.current?.isVisible ?? false
                    }
                case "addLink":
                    // + ▸ Add Link… on the open to-do: "address" or "address|title".
                    let parts = arg.split(separator: "|", maxSplits: 1).map(String.init)
                    controller.detail.addLink(parts[0], title: parts.count > 1 ? parts[1] : nil)
                case "openDue":
                    // Clicks the detail's When (a to-do's page) or Due date (the other kinds).
                    let detail = controller.detail
                    detail.showDuePlan(detail.whenChip)
                case "pickDueDay":
                    // Clicks a day in the open due popover's month (yyyy-MM-dd, or "+N" days from today).
                    let day = arg.hasPrefix("+") ? Store.localDate(addingDays: Int(arg.dropFirst()) ?? 0) : arg
                    if let grid = (DueDatePopover.shown?.contentViewController as? DueDatePopover)?.month,
                       let cell = grid.days.first(where: { $0.day == day }) {
                        cell.performClick(nil)
                    }
                case "whenEditor":
                    // Flips Remind me's switch ("remind") in the open When popover.
                    if arg == "remind", let when = DueDatePopover.shown?.contentViewController as? DueDatePopover {
                        when.remindRow.performClick(nil)
                    }
                case "snooze":
                    // As its notification's button ("Milk=snooze-1-hour").
                    let of = arg.split(separator: "=").map(String.init)
                    if of.count == 2, let snooze = Snooze(rawValue: of[1]), let t = (try? model.store.fetchAll(TaskRecord.self))?.first(where: { $0.title == of[0] }), let r = (try? model.store.reminder(forTask: t.id)) ?? nil {
                        Notifications.shared.snooze(r.id, snooze)
                    }
                case "whenRepeat":
                    // Picks in Repeat to-do's menu in the open When popover ("week:2", "" for Never).
                    (DueDatePopover.shown?.contentViewController as? DueDatePopover)?.pickRepeat(value: arg)
                case "whenFrom":
                    // Picks in Counts from's menu under it ("due" or "completion").
                    if let due = DueDatePopover.shown?.contentViewController as? DueDatePopover {
                        due.fromMenu.selectItem(at: arg == "completion" ? 2 : 1)   // after the pull-down's title
                        due.pickFrom(due.fromMenu)
                    }
                case "openCommand":
                    // ⌘K and type, without running anything.
                    CommandBarPanel.toggle(controller)
                    if let bar = CommandBarPanel.current {
                        bar.field.stringValue = arg
                        bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
                    }
                case "commandRun":
                    // In the open bar: runs or opens the result with this id (command:drill:move, add:Milk…).
                    if let bar = CommandBarPanel.current, let i = bar.shown.firstIndex(where: { $0.id == arg }) { bar.run(i) }
                case "openCommandLabel":
                    // In the open bar: runs the result drawn with this label (a list in a drill-in).
                    if let bar = CommandBarPanel.current, let i = bar.shown.firstIndex(where: { bar.parts($0).text == arg }) { bar.run(i) }
                case "commandKey":
                    // In the open bar: esc, backspace, down, or optreturn (⌥↩ on the chosen row).
                    if let bar = CommandBarPanel.current, let editor = bar.field.currentEditor() as? NSTextView {
                        switch arg {
                        case "optreturn": bar.optionReturn(bar.chosen)
                        case "esc": _ = bar.control(bar.field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
                        case "backspace": _ = bar.control(bar.field, textView: editor, doCommandBy: #selector(NSResponder.deleteBackward(_:)))
                        case "down": _ = bar.control(bar.field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:)))
                        default: break
                        }
                    }
                case "clickOutside":
                    // A click on the window behind the bar (it takes key; the bar closes).
                    if let window = controller.window, let bar = CommandBarPanel.current,
                       let click = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 40, y: 40), modifierFlags: [],
                                                      timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                      eventNumber: 0, clickCount: 1, pressure: 1) {
                        _ = bar.handle(click: click)
                    }
                case "clickScrim":
                    CommandBarPanel.current?.scrim?.onClick?()
                case "filter":
                    // A list's filter pill (all, todos, pages, links, file:PDF, tag:home, tag:home|links).
                    model.itemFilter = ItemFilter(id: arg)
                case "agentsScope":
                    // The Agents smart list's switcher (mine, everyone).
                    model.agentsScope = AgentsList.Scope(rawValue: arg) ?? .mine
                case "group":
                    // Group by, picked from the ⋯ menu's Group By for the open view (none, list, tag, date, person, agent, status).
                    let label = Grouping(rawValue: arg)?.label ?? arg
                    if !Self.chooseFromListMenu(controller, path: ["Group By", label]) { Snapshot.unhandled.append(step) }
                case "groupPill":
                    // Group by, picked from the round button's menu as a click would (none, tag, date, added…): unhandled with no pill.
                    let tasks = controller.tasks
                    let label = Grouping(rawValue: arg)?.label ?? arg
                    let chosen = tasks.groupPill.isHidden ? nil : tasks.groupingMenu(title: "").items.first { $0.title == label }
                    if let chosen, let action = chosen.action { NSApp.sendAction(action, to: chosen.target, from: chosen) } else { Snapshot.unhandled.append(step) }
                case "listMenu":
                    // Picks from the ⋯ menu as a click would ("Sort By>Alphabetically", "Delete List…"),
                    // a confirmation answered yes.
                    let path = arg.split(separator: ">").map(String.init)
                    Prompt.automatedAnswer = true
                    let done = Self.chooseFromListMenu(controller, path: path)
                    Prompt.automatedAnswer = nil
                    if !done { Snapshot.unhandled.append(step) }
                case "openItsList":
                    // Clicks the open item's list pill.
                    let detail = controller.detail
                    if detail.listChip.isHidden { Snapshot.unhandled.append(step) } else { detail.listChip.performClick(nil) }
                case "pressPill":
                    // Clicks a filter pill as the mouse does, by its tag or kind (tag:home, links), or the × (clear).
                    controller.tasks.filterBar.views.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == arg }?.performClick(nil)
                case "scrollPills":
                    // Scrolls the filter pills this far along (as far as they go), as a trackpad does.
                    let strip = controller.tasks.filterScroll
                    let end = max(0, (strip.documentView?.frame.width ?? 0) - strip.contentView.bounds.width)
                    strip.contentView.scroll(to: NSPoint(x: min(Double(arg) ?? 0, end), y: 0))
                    strip.reflectScrolledClipView(strip.contentView)
                case "tap", "tapTwice":
                    // Clicks a visible to-do's checkbox, as the mouse does: the button
                    // toggles itself, then its action runs (TaskCell.toggleCompleted).
                    // tapTwice: a second click right after, well inside the pause before the write
                    // (two tap steps could be further apart: each waits for sync to go quiet).
                    let table = controller.tasks.table
                    for (i, row) in controller.tasks.rows.enumerated() {
                        guard case .task(let t) = row, t.title == arg,
                              let cell = table.view(atColumn: 0, row: i, makeIfNecessary: true) as? TaskCell else { continue }
                        // One step, one ⌘Z, as for a click (no real events here to group it).
                        let undo = controller.window?.undoManager
                        undo?.groupsByEvent = false
                        undo?.beginUndoGrouping()
                        cell.check.performClick(nil)
                        undo?.endUndoGrouping()
                        if verb == "tapTwice" {
                            await Settle.drain()
                            cell.check.performClick(nil)
                        }
                        break
                    }
                case "clickTag":
                    // A click on a #tag, on whatever is drawn there: in a row's title, or the open detail's ("detail|#home").
                    guard let window = controller.window else { break }
                    let parts = arg.split(separator: "|", maxSplits: 1).map(String.init)
                    var spot: NSPoint?
                    if parts.first == "detail" {
                        let field = controller.detail.titleField
                        spot = field.tagRects.first { $0.tag == parts.last }.map { field.convert(NSPoint(x: $0.rect.midX, y: $0.rect.midY), to: nil) }
                    } else if let i = controller.tasks.rows.firstIndex(where: { if case .task(let t) = $0 { t.title == parts.first } else { false } }),
                              let cell = controller.tasks.table.view(atColumn: 0, row: i, makeIfNecessary: true) as? TaskCell {
                        // Where it's drawn, whatever the row thinks.
                        spot = Hashtags.rects(in: cell.title).first { $0.tag == parts.last }.flatMap { hit in
                            cell.title.superview.map { $0.convert(NSPoint(x: hit.rect.midX, y: hit.rect.midY), to: nil) }
                        }
                    }
                    guard let spot else { Snapshot.unhandled.append(step); break }
                    await click(spot, in: window)
                case "tapStar":
                    // Clicks a visible to-do's star, as the mouse does (TaskCell.toggleStarred), one ⌘Z step.
                    let table = controller.tasks.table
                    for (i, row) in controller.tasks.rows.enumerated() {
                        guard case .task(let t) = row, t.title == arg,
                              let cell = table.view(atColumn: 0, row: i, makeIfNecessary: true) as? TaskCell else { continue }
                        let undo = controller.window?.undoManager
                        undo?.groupsByEvent = false
                        undo?.beginUndoGrouping()
                        cell.star.performClick(nil)
                        undo?.endUndoGrouping()
                        break
                    }
                case "run":
                    // Another device: a shell command (bin/mac-check runs the wx CLI signed in
                    // as the same user), so changes arrive over sync while the app is open.
                    if awaitingRun == nil { awaitingRun = settle.changes }
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/bin/sh")
                    process.arguments = ["-c", arg]
                    try? process.run()
                    process.waitUntilExit()
                    if process.terminationStatus != 0 { NSLog("snapshot: run failed (\(process.terminationStatus)): \(arg)") }
                case "focusTitle":
                    // Click into the open to-do's title (as if to edit it).
                    controller.window?.makeFirstResponder(controller.detail.titleField)
                case "keysTitle":
                    // Click into the title, select it all and type over it key by key.
                    controller.window?.makeFirstResponder(controller.detail.titleField)
                    if let editor = controller.window?.firstResponder as? NSTextView {
                        editor.selectAll(nil)
                        for ch in arg { editor.insertText(String(ch), replacementRange: editor.selectedRange()) }
                    }
                case "quitWhileTyping":
                    // Someone types a few words into the to-do's title and its page, ticks it,
                    // and presses ⌘Q at once: no step settles in between (the app's own quit does).
                    if let report = env["WX_SNAPSHOT_REPORT"] { writeReport(controller, to: report) }
                    controller.window?.makeFirstResponder(controller.detail.titleField)
                    if let editor = controller.window?.firstResponder as? NSTextView {
                        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                        editor.insertText(" " + arg, replacementRange: editor.selectedRange())
                    }
                    if let page = controller.detail.pageEditor {
                        let view = page.isEndShown ? page.endView : page.textView
                        controller.window?.makeFirstResponder(view)
                        view.insertText(arg, replacementRange: view.selectedRange())
                    }
                    controller.tasks.toggleCompleted(nil)
                    // From the run loop, as ⌘Q is: inside a main-queue job its wait would stall the queue.
                    RunLoop.main.perform { NSApp.terminate(nil) }
                    // The app quits once what was typed and ticked is written and sent.
                    try? await Task.sleep(for: .seconds(30))
                case "completeSelected":
                    // ⌘↩ on the rows: completes the selected to-dos (TaskTableView's keyDown sends this).
                    controller.tasks.toggleCompleted(nil)
                case "arrow":
                    // ↓ or ↑ as the keyboard sends it, to the rows (NSTableView moves the selection).
                    let down = arg == "down"
                    if let window = controller.window, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                                    windowNumber: window.windowNumber, context: nil, characters: String(UnicodeScalar(down ? NSDownArrowFunctionKey : NSUpArrowFunctionKey)!),
                                                                                    charactersIgnoringModifiers: String(UnicodeScalar(down ? NSDownArrowFunctionKey : NSUpArrowFunctionKey)!), isARepeat: false, keyCode: down ? 125 : 126) {
                        window.makeFirstResponder(controller.tasks.table)
                        window.sendEvent(event)
                    }
                case "esc":
                    // Esc as the keyboard sends it, to whatever has the keys.
                    if let window = controller.window, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                                    windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
                        window.sendEvent(event)
                    }
                case "scrollLists":
                    // Two fingers sideways over the open lists: "300" pulls them that far and lets go.
                    controller.pages.grab()
                    controller.pages.pull(by: Double(arg) ?? 0)
                    controller.pages.letGo(speed: 0)
                case "beside", "openFolder":
                    // A Shift-click on a row in the sidebar: that list opens beside the others, or closes.
                    // openFolder: an Option click on a folder: its lists open side by side.
                    let outline = controller.sidebar.outline
                    if let window = controller.window, let row = (0..<outline.numberOfRows).first(where: { (outline.item(atRow: $0) as? SidebarNode)?.title == arg }) {
                        outline.scrollRowToVisible(row)
                        let rect = outline.rect(ofRow: row)
                        // (To the outline itself: a window in the background, as in the checks, keeps clicks to itself.)
                        if let event = NSEvent.mouseEvent(with: .leftMouseDown, location: outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil), modifierFlags: verb == "beside" ? .shift : .option, timestamp: ProcessInfo.processInfo.systemUptime,
                                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { outline.mouseDown(with: event) }
                    }
                case "besideSelect", "besideDrop":
                    // "Groceries|Milk" selects a to-do in one of the open lists; besideDrop drops the selected there, above that one.
                    let parts = arg.components(separatedBy: "|")
                    if let page = controller.pages.pages.first(where: { $0.titleLabel.stringValue == parts[0] }) {
                        let row = page.rows.firstIndex { if case .task(let t) = $0 { t.title == parts.dropFirst().first } else { false } }
                        if verb == "besideDrop" { page.take(controller.activeTasks.model.selectedTaskIDs, above: row ?? -1) }
                        else if let row {
                            controller.window?.makeFirstResponder(page.table)
                            page.table.selectRowIndexes([row], byExtendingSelection: false)
                        }
                    }
                case "sidebarMenu":
                    // A sidebar row's right-click menu: "Groceries" lists its items (sidebar_menu);
                    // "Groceries|Leave Folder…" picks one, its confirmation answered yes.
                    let parts = arg.components(separatedBy: "|")
                    let outline = controller.sidebar.outline
                    if let node = (0..<outline.numberOfRows).compactMap({ outline.item(atRow: $0) as? SidebarNode }).first(where: { $0.title == parts[0] }) {
                        let menu = NSMenu()
                        controller.sidebar.fill(menu, for: node)
                        Snapshot.sidebarMenu = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
                        if parts.count > 1, let item = menu.items.first(where: { $0.title == parts[1] }), let action = item.action {
                            Prompt.automatedAnswer = true
                            NSApp.sendAction(action, to: item.target, from: item)
                            Prompt.automatedAnswer = nil
                        }
                    }
                case "typeTitle":
                    // Click into the title (unless it's being edited) and type at its end key by key (what was there stays).
                    if controller.detail.titleField.currentEditor() == nil { controller.window?.makeFirstResponder(controller.detail.titleField) }
                    if let editor = controller.window?.firstResponder as? NSTextView {
                        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                        for ch in arg { editor.insertText(String(ch), replacementRange: editor.selectedRange()) }
                    }
                case "lineBreakTitle":
                    // Option-Return in the title where the cursor is (a line break in the title).
                    if let editor = controller.window?.firstResponder as? NSTextView {
                        editor.doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
                    }
                case "keyTitle":
                    // Return or Esc in the title, through the field editor as a key press goes.
                    if let editor = controller.window?.firstResponder as? NSTextView {
                        editor.doCommand(by: arg == "esc" ? #selector(NSResponder.cancelOperation(_:)) : #selector(NSResponder.insertNewline(_:)))
                    }
                case "keysComment":
                    // Types into the comment box key by key, as a person does (\n is Option-Return).
                    controller.window?.makeFirstResponder(controller.detail.commentField)
                    if let editor = controller.window?.firstResponder as? NSTextView {
                        for (i, line) in arg.components(separatedBy: "\\n").enumerated() {
                            if i > 0 { _ = controller.detail.control(controller.detail.commentField, textView: editor, doCommandBy: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))) }
                            for ch in line { editor.insertText(String(ch), replacementRange: editor.selectedRange()) }
                        }
                    }
                case "answers":
                    // Confirmations from here on: yes or no, without an alert.
                    Prompt.automatedAnswer = arg == "yes"
                case "offerAgent":
                    // In the open to-do's Assign popover, an agent offered ("Add Robin…").
                    if let id = controller.detail.task?.id {
                        let popover = AssignPopover(model: model, taskID: id)
                        _ = popover.view
                        if let button = popover.offers.first(where: { $0.offer.title == arg })?.button { popover.pickOffer(button) } else { Snapshot.unhandled.append(step) }
                    }
                case "keyComment":
                    // return, shift-return, tab, down or up as the keyboard sends it, to the comment box (through
                    // the app's queue and the window, as a key press goes: anything that takes the key first, takes it).
                    let keys: [String: (String, UInt16, NSEvent.ModifierFlags)] = [
                        "return": ("\r", 36, []), "shift-return": ("\r", 36, [.shift]), "tab": ("\t", 48, []),
                        "down": (String(UnicodeScalar(NSDownArrowFunctionKey)!), 125, [.numericPad, .function]),
                        "up": (String(UnicodeScalar(NSUpArrowFunctionKey)!), 126, [.numericPad, .function]),
                    ]
                    if let (characters, code, flags) = keys[arg], let window = controller.window,
                       let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, characters: characters,
                                                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) {
                        // Posted to the queue, as the keyboard's are, so NSApp.currentEvent is this key
                        // (Shift-Return is a plain Return to the field; only the event says Shift).
                        NSApp.postEvent(event, atStart: false)
                    }
                case "tabComment":
                    // Tab in the comment box (it takes the first @-mention offered).
                    if let editor = controller.window?.firstResponder as? NSTextView {
                        _ = controller.detail.control(controller.detail.commentField, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:)))
                    }
                case "activityInWindow":
                    // The activity list torn off into a window of its own: the window the popover detaches to
                    // (detachableWindow(for:); AppKit's drag follows the real pointer, which a check can't move).
                    // It must follow the store there too, and start below the title bar.
                    if let window = controller.detachableWindow(for: controller.activityPopover) {
                        window.orderFront(nil)
                        Snapshot.activityWindow = window
                    }
                case "activityRows":
                    // How many rows the activity list draws now (reported in order as activity_rows_seen).
                    let shown = (Snapshot.activityWindow?.contentViewController ?? controller.activityPopover.contentViewController) as? ActivityViewController
                    Snapshot.activityRows.append(shown?.table.numberOfRows ?? -1)
                case "activityClick":
                    // A click on the activity about this to-do, in its window when it's torn off, else in the popover.
                    let shown = (Snapshot.activityWindow?.contentViewController ?? controller.activityPopover.contentViewController) as? ActivityViewController
                    let event = shown?.rows.lazy.compactMap { row -> ActivityFeed.Event? in
                        guard case .event(let e, _) = row, let id = e.taskID, model.task(id)?.title == arg else { return nil }
                        return e
                    }.first
                    if let shown, let event { shown.openAndClose(list: event.listID, task: event.taskID) } else { Snapshot.unhandled.append(step) }
                case "diagnosticReport":
                    // Help ▸ Send Diagnostic Report…, chosen from the menu (answer:Send|Done presses its buttons).
                    if let help = NSApp.helpMenu, let i = help.items.firstIndex(where: { $0.title == DiagnosticReport.menuTitle }) {
                        help.performActionForItem(at: i)
                    } else {
                        Snapshot.unhandled.append(step)
                    }
                case "reportInvitation":
                    // Report or Block… under the open invitation (its button's click).
                    controller.tasks.reportInvitation()
                case "activityMenu":
                    // The open activity's invitation row, right-clicked: its items (report_menu), and the one named picked.
                    let table = (controller.activityPopover.contentViewController as? ActivityViewController)?.table
                    let menus = (0..<(table?.numberOfRows ?? 0)).compactMap { table?.view(atColumn: 0, row: $0, makeIfNecessary: true)?.menu }
                    Snapshot.reportMenu = menus.first?.items.map(\.title) ?? []
                    if let item = menus.first?.items.first(where: { $0.title == arg }) as? ClosureMenuItem { item.fire() }
                case "commentMenu":
                    // Each comment's right-click menu, by author (report_menus); "Report Comment…" picks it on the first that has it.
                    let comments = controller.detail.commentsStack.arrangedSubviews.compactMap { $0 as? CommentView }
                    Snapshot.commentMenus = comments.map { $0.contextMenu().items.filter { !$0.isSeparatorItem }.map(\.title) }
                    if !arg.isEmpty, let item = comments.lazy.compactMap({ $0.contextMenu().items.first { $0.title == arg } as? ClosureMenuItem }).first { item.fire() }
                case "reportPerson":
                    // Report or Block… in the open sharing sheet's ⋯ menu for this person (what the item calls).
                    if let state = SharingWindowController.open.last?.state, let row = state.sheet.rows.first(where: { $0.name == arg }), row.reportable {
                        state.report(row)
                    }
                case "unblock":
                    // Settings ▸ Account ▸ Blocked People: Unblock beside this name.
                    if let settings = SettingsWindowController.shared,
                       let row = BlockedPeople.rows(model.store).first(where: { $0.name == arg }),
                       let button = SnapshotDialogs.buttons(in: settings.account.blockedStack).first(where: { $0.identifier?.rawValue == row.id }) {
                        button.performClick(nil)
                    }
                case "clickBubble":
                    // A click on the latest-comment bubble (it scrolls to the comments).
                    controller.detail.scrollToComments()
                case "clickCommentLink":
                    // A real click (down and up) on the first comment, 12 in from its text's left on its first line
                    // (where a comment that starts with a link has it): the field editor follows the link.
                    let comments = controller.detail.commentsStack.arrangedSubviews.compactMap { $0 as? CommentView }
                    if let field = comments.first?.text, let window = controller.window {
                        let spot = field.convert(NSPoint(x: 12, y: field.isFlipped ? 9 : field.bounds.maxY - 9), to: nil)
                        let event = { (type: NSEvent.EventType) in
                            NSEvent.mouseEvent(with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                        }
                        // A click brings the app forward and makes the window key, first.
                        NSApp.activate(ignoringOtherApps: true)
                        window.makeKeyAndOrderFront(nil)
                        if let down = event(.leftMouseDown), let up = event(.leftMouseUp) {
                            // The up waits in the queue for the text view's tracking after the down.
                            NSApp.postEvent(up, atStart: false)
                            window.sendEvent(down)
                        }
                    }
                case "focusListTitle":
                    // Click the list's name (it edits in place); nameInPlace then types and presses Return.
                    controller.window?.makeFirstResponder(controller.tasks.titleLabel)
                case "endEditing":
                    // Click away: whatever's being edited ends.
                    controller.window?.makeFirstResponder(controller.tasks.table)
                case "activity":
                    // Opens the activity list (already open: stays open, so a scenario can repeat the step).
                    if !controller.activityPopover.isShown { controller.showActivity(nil) }
                case "share":
                    // The sharing sheet for a list by title, on the window showing it
                    // (once the list is here; with no window to hang from it opens as a window).
                    if let list = await settle.until({ (try? model.store.lists())?.first(where: { $0.title == arg }) }) {
                        SharingWindowController.show(model: model, target: .list(list))
                    }
                case "search": model.search(arg)
                case "trash": model.selection = .trash
                case "trashOpen", "trashFold", "trashPutBack", "trashDelete":
                    // A row's own action, once it's there.
                    if let row = await settle.until({ controller.tasks.trashView?.rootView.content.rows.first { $0.title == arg } }), let shown = controller.tasks.trashView?.rootView {
                        verb == "trashOpen" ? shown.toggle(row.id) : verb == "trashFold" ? shown.fold(row.id) : verb == "trashPutBack" ? shown.putBack(row) : shown.delete(row)
                    }
                case "openChat": model.chatOpen = true
                case "trashEmpty": controller.tasks.emptyButton.performClick(nil)
                case "saveSearch": model.saveSearch()
                case "savedSearch":
                    // Opens a saved search, by its name.
                    if let saved = await settle.until({ (try? model.store.savedSearches())?.first(where: { $0.name == arg }) }) { model.selection = .saved(saved.id) }
                case "settingsEdit":
                    // Settings ▸ Lists: the pencil of a smart list ("today") or a saved search (its name), or "new".
                    if let pane = SettingsWindowController.shared?.lists {
                        let button = NSButton()
                        if arg == "new" { pane.addNew() }
                        else if Store.SmartList(rawValue: arg) != nil { button.identifier = .init(arg); pane.editSmart(button) }
                        else if let saved = (try? model.store.savedSearches())?.first(where: { $0.name == arg }) { button.identifier = .init(saved.id); pane.editSaved(button) }
                    }
                case "typeSearch":
                    // Typed into the search field, a letter at a time ("⏎" is Return).
                    let field = controller.tasks.queryField
                    controller.window?.makeFirstResponder(field.field)
                    await settle.step()
                    for letter in arg {
                        if letter == "⏎" { field.field.currentEditor()?.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
                        else { field.field.currentEditor()?.insertText(String(letter)) }
                    }
                case "foldSection":
                    // A click on a group's heading (by its title): its rows hide, or show again.
                    let tasks = controller.tasks
                    for case .header(let title, _, let fold?) in tasks.rows where title == arg { tasks.foldSection(fold.section) }
                case "addTyped":
                    // Return in the add field: adds what's in it.
                    controller.tasks.addTask()
                case "plusPage":
                    // The add field's + ▸ Page (or "/" ▸ Page), with arg typed: it only fills the field.
                    controller.tasks.addField.stringValue = arg
                    controller.tasks.typePage(nil)
                case "newPage":
                    // File ▸ New Page, with what's typed (arg) as its title.
                    controller.tasks.addField.stringValue = arg
                    controller.tasks.newPage(nil)
                case "newFolder": controller.sidebar.newFolder(nil)
                case "toggleFolder":
                    // A click on a folder's row (by title): it opens or closes.
                    if let node = controller.sidebar.nodes.first(where: { $0.isFolder && $0.title == arg }) { controller.sidebar.toggle(node) }
                case "newList": controller.sidebar.newList(nil)
                case "newListInFolder":
                    // The + on a folder's row (by title): a new list in it, named in place.
                    let outline = controller.sidebar.outline
                    if let node = (0..<outline.numberOfRows).compactMap({ outline.item(atRow: $0) as? SidebarNode }).first(where: { $0.isFolder && $0.title == arg }) {
                        let item = NSMenuItem()
                        item.representedObject = node
                        controller.sidebar.newListInFolder(item)
                    } else {
                        Snapshot.unhandled.append(step)
                    }
                case "keys":
                    // Types into whatever is being edited, key by key, where the cursor is (selected text is typed over).
                    if let editor = controller.window?.firstResponder as? NSTextView {
                        for ch in arg { editor.insertText(String(ch), replacementRange: editor.selectedRange()) }
                    } else {
                        Snapshot.unhandled.append(step)
                    }
                case "key":
                    // Return, Tab or Esc in whatever is being edited, through the field editor as a key press goes.
                    let command: Selector = switch arg {
                    case "esc": #selector(NSResponder.cancelOperation(_:))
                    case "tab": #selector(NSResponder.insertTab(_:))
                    default: #selector(NSResponder.insertNewline(_:))
                    }
                    if let editor = controller.window?.firstResponder as? NSTextView {
                        editor.doCommand(by: command)
                    } else {
                        Snapshot.unhandled.append(step)
                    }
                case "nameInPlace":
                    // Types a name into the row being named in place, and presses Return.
                    if let field = controller.window?.firstResponder as? NSTextView, let editing = field.delegate as? NSTextField {
                        editing.stringValue = arg
                        controller.window?.makeFirstResponder(nil)
                    }
                case "clickRow", "clickEmpty":
                    // A plain click on a row (by title; "Title@2" its second row, grouped by tag) or below the rows
                    // (TaskTableView.click, as mouseDown uses).
                    let parts = arg.split(separator: "@").map(String.init)
                    let nth = parts.count == 2 ? Int(parts[1]) ?? 1 : 1
                    let matches = controller.tasks.rows.indices.filter { if case .task(let t) = controller.tasks.rows[$0] { t.title == parts.first } else { false } }
                    let index = verb == "clickRow" && matches.count >= nth ? matches[nth - 1] : nil
                    controller.tasks.table.click(row: index ?? -1)
                case "menu":
                    // Any right-click menu: "row|Milk", "sidebar|Trip", "comment|its text", "page|a block's title"
                    // records its items (menus["row:Milk"]); a third part ("row|Milk|Delete") picks that one,
                    // a confirmation answered yes.
                    let parts = arg.components(separatedBy: "|")
                    guard parts.count >= 2 else { Snapshot.unhandled.append(step); break }
                    var menu: NSMenu?
                    var closed: (() -> Void)?
                    switch parts[0] {
                    case "row":
                        let tasks = controller.tasks
                        let index = tasks.rows.firstIndex(where: { if case .task(let t) = $0 { t.title == parts[1] } else { false } }) ?? -1
                        if let rowMenu = tasks.table.menu, index >= 0 {
                            tasks.prepareRowMenu(rowMenu, clickedRow: index)
                            menu = rowMenu
                            closed = { tasks.menuDidClose(rowMenu) }
                        }
                    case "sidebar":
                        let outline = controller.sidebar.outline
                        if let node = (0..<outline.numberOfRows).compactMap({ outline.item(atRow: $0) as? SidebarNode }).first(where: { $0.title == parts[1] }) {
                            let m = NSMenu()
                            controller.sidebar.fill(m, for: node)
                            menu = m
                        }
                    case "comment":
                        menu = controller.detail.commentsStack.arrangedSubviews.compactMap { $0 as? CommentView }
                            .first { $0.text.stringValue == parts[1] }?.contextMenu()
                    case "page":
                        menu = controller.detail.pageEditor?.menu(titled: parts[1])
                    default:
                        break
                    }
                    guard let menu else { Snapshot.unhandled.append(step); break }
                    Snapshot.menus["\(parts[0]):\(parts[1])"] = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
                    closed?()
                    guard parts.count > 2 else { break }
                    guard let item = menu.items.first(where: { $0.title == parts[2] }) else { Snapshot.unhandled.append(step); break }
                    Prompt.automatedAnswer = true
                    if let item = item as? ClosureMenuItem { item.fire() } else if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
                    Prompt.automatedAnswer = nil
                case "menuBar":
                    // The menu bar, as a click goes: each menu made (menuNeedsUpdate) and validated on the
                    // way. "To-Do>Move to List>Groceries" chooses that item; "To-Do" (a menu) records its
                    // items in menus["bar:To-Do"], a disabled one in brackets.
                    // Whoever takes an item without a target: the window's first responder on up, as AppKit
                    // looks when the window is key (it needn't be here), and whether it's enabled.
                    @MainActor func taker(_ item: NSMenuItem) -> AnyObject? {
                        guard let action = item.action else { return nil }
                        if let target = item.target { return target }
                        var responder = controller.window?.firstResponder
                        while let r = responder, !r.responds(to: action) { responder = r.nextResponder }
                        if let responder { return responder }
                        return [controller.window, controller.window?.delegate, controller, NSApp.delegate].compactMap { $0 as AnyObject? }.first { $0.responds(to: action) }
                    }
                    @MainActor func enabled(_ item: NSMenuItem) -> Bool {
                        if item.hasSubmenu { return true }
                        guard let to = taker(item) else { return false }
                        return (to as? NSMenuItemValidation)?.validateMenuItem(item) ?? true
                    }
                    @MainActor func made(_ menu: NSMenu) -> [NSMenuItem] {
                        menu.delegate?.menuNeedsUpdate?(menu)
                        return menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }
                    }
                    var menu = NSApp.mainMenu, chosen: NSMenuItem?
                    for name in arg.split(separator: ">").map(String.init) {
                        guard let open = menu else { chosen = nil; break }
                        // Validated first: it can change a title (Complete or Uncomplete).
                        chosen = made(open).first { item in _ = enabled(item); return item.title == name }
                        menu = chosen?.submenu
                    }
                    if chosen == nil {
                        Snapshot.unhandled.append(step)
                    } else if let menu {
                        // Validation sets some titles (Complete or Uncomplete), so it comes first.
                        Snapshot.menus["bar:" + arg] = made(menu).map { item in enabled(item) ? item.title : "(\(item.title))" }
                    } else if let chosen, enabled(chosen), let action = chosen.action {
                        NSApp.sendAction(action, to: taker(chosen), from: chosen)
                    } else {
                        Snapshot.unhandled.append(step)
                    }
                case "rowMenu":
                    // Right-clicks a row (by title) and chooses from its menu ("Move to List>Groceries" for a
                    // submenu), as NSMenu does: menuNeedsUpdate, validation, menuDidClose, then the action.
                    let parts = arg.split(separator: "|", maxSplits: 1).map(String.init)
                    let tasks = controller.tasks
                    let index = tasks.rows.firstIndex(where: { if case .task(let t) = $0 { t.title == parts[0] } else { false } }) ?? -1
                    guard parts.count == 2, let menu = tasks.table.menu else { Snapshot.unhandled.append(step); break }
                    tasks.prepareRowMenu(menu, clickedRow: index)
                    // The rows ringed while the menu is open (the one it acts on alone, with nothing selected).
                    var ringed: [String] = []
                    tasks.table.enumerateAvailableRowViews { view, row in
                        if (view as? TaskRowView)?.menuTarget == true, case .task(let t) = tasks.rows[row] { ringed.append(t.title) }
                    }
                    Snapshot.menuRings.append(ringed)
                    var items = menu.items, chosen: NSMenuItem?
                    for name in parts[1].split(separator: ">").map(String.init) {
                        chosen = items.first { $0.title == name }
                        items = chosen?.submenu?.items ?? []
                    }
                    let ready = chosen.map { item in item.action != nil && (item.target as? NSMenuItemValidation)?.validateMenuItem(item) != false } ?? false
                    tasks.menuDidClose(menu)
                    guard let chosen, ready, let action = chosen.action else {
                        NSLog("snapshot: no usable \(parts[1]) in the row menu: \(menu.items.map(\.title))")
                        Snapshot.unhandled.append(step)
                        break
                    }
                    let undo = controller.window?.undoManager
                    undo?.groupsByEvent = false
                    undo?.beginUndoGrouping()
                    NSApp.sendAction(action, to: chosen.target, from: chosen)
                    undo?.endUndoGrouping()
                case "openURL":
                    // Hands a URL to the app as macOS does when a link is clicked elsewhere (application(_:open:)).
                    // "{Milk}" is replaced by the id of the to-do titled Milk, "{list:Trip}" by a list's.
                    var text = arg
                    for t in (try? model.store.fetchAll(TaskRecord.self)) ?? [] { text = text.replacingOccurrences(of: "{\(t.title)}", with: t.id) }
                    for l in (try? model.store.lists()) ?? [] { text = text.replacingOccurrences(of: "{list:\(l.title)}", with: l.id) }
                    guard let url = URL(string: text), let delegate = NSApp.delegate as? AppDelegate else { Snapshot.unhandled.append(step); break }
                    delegate.application(NSApp, open: [url])
                case "typeComment":
                    // Types into the comment box (a literal \\n is a new line) without sending.
                    let field = controller.detail.commentField
                    field.stringValue = arg.replacingOccurrences(of: "\\n", with: "\n")
                    controller.detail.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
                case "settingsAtOnce":
                    // Opens Settings and picks a pane in the same instant (before it has appeared).
                    SettingsWindowController.show(model: model)
                    SettingsWindowController.shared?.choose(pane: arg)
                case "back": model.goBack()
                case "hideSidebar": controller.sidebarItem.isCollapsed = true
                case "scrollSidebar":
                    // Scrolls the sidebar to its last row (as a person with many lists does).
                    let outline = controller.sidebar.outline
                    outline.scrollRowToVisible(outline.numberOfRows - 1)
                case "watched":
                    // The window animates its changes as the key window does (Motion.watched): a person's
                    // looking at it. The checks' app is never key.
                    Motion.watched = true
                case "scrollTasks":
                    // Scrolls the list so this row ("top", "bottom", or a to-do's title) is at the top of
                    // the view (as far as it goes), as a person does in a long list.
                    let tasks = controller.tasks, table = tasks.table
                    let row = arg == "top" ? 0 : arg == "bottom" ? table.numberOfRows - 1
                        : tasks.rows.firstIndex { if case .task(let t) = $0 { t.title == arg } else { false } } ?? 0
                    if let scroll = table.enclosingScrollView, row >= 0 {
                        let clip = scroll.contentView
                        let top = arg == "bottom" ? table.frame.maxY : table.rect(ofRow: row).minY
                        let y = min(max(top - clip.contentInsets.top, -clip.contentInsets.top),
                                    max(-clip.contentInsets.top, table.frame.height + clip.contentInsets.bottom - clip.bounds.height))
                        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
                        scroll.reflectScrolledClipView(clip)
                    }
                case "dropOnList":
                    // Drops dragged to-dos on a list in the sidebar, as its drop does ("Bread,Eggs|Groceries").
                    // "…|Groceries|end": and the drag ends at once, as AppKit ends it right after the drop
                    // (the move lands while the list draws the drag's end).
                    let parts = arg.split(separator: "|").map(String.init)
                    let titles = Set(parts[0].split(separator: ",").map(String.init))
                    let ids = controller.tasks.rows.compactMap { if case .task(let t) = $0, titles.contains(t.title) { t.id } else { nil } }
                    guard parts.count >= 2, !ids.isEmpty, let list = (try? model.store.lists())?.first(where: { $0.title == parts[1] || ($0.isInbox && parts[1] == "Inbox") })
                    else { Snapshot.unhandled.append(step); break }
                    controller.sidebar.drop(tasks: ids, onList: list.id)
                    if parts.count == 3 { controller.tasks.draggingEnded() }
                case "clickToast":
                    guard let window = controller.window, !controller.toast.isHidden else { Snapshot.unhandled.append(step); break }
                    await click(controller.toast.convert(NSPoint(x: controller.toast.bounds.midX, y: controller.toast.bounds.midY), to: nil), in: window)
                case "dropInGroup":
                    // Drops dragged to-dos on another section of a grouped list, as its drop does ("Paint,Fence|#errands",
                    // or from one heading: "#home>Paint|#errands").
                    let parts = arg.split(separator: "|").map(String.init)
                    guard parts.count == 2 else { Snapshot.unhandled.append(step); break }
                    let tasks = controller.tasks, from = parts[0].contains(">") ? String(parts[0].split(separator: ">")[0]) : nil
                    let titles = (from == nil ? parts[0] : String(parts[0].split(separator: ">")[1])).split(separator: ",").map(String.init)
                    var heading = "", target: Int?, ids: [String] = []
                    for (i, row) in tasks.rows.enumerated() {
                        if case .header(let title, _, _) = row { heading = title; if title == parts[1] { target = i } }
                        if case .task(let t) = row, titles.contains(t.title), from == nil || from == heading {
                            _ = tasks.tableView(tasks.table, pasteboardWriterForRow: i)
                            ids.append(t.id)
                        }
                    }
                    guard let target, !ids.isEmpty, let section = tasks.section(ofRow: target) else { Snapshot.unhandled.append(step); break }
                    // Where the gap would open ("# heading" or the title above it), then the drop.
                    let landing = tasks.landingRow(ids, in: section)
                    Snapshot.groupDrops.append(landing.map { tasks.rows[$0 - 1] }.map { if case .task(let t) = $0 { t.title } else if case .header(let h, _, _) = $0 { "# " + h } else { "" } } ?? "refused")
                    if landing != nil { tasks.move(ids, toSection: section) }
                    tasks.draggingEnded()
                case "dropWithinGroup":
                    // Drops a to-do within its own section, above another there ("Paint|Fence") or at the
                    // section's end ("Paint|end"), as its drop does: refused (groupDrops) where that isn't allowed.
                    let parts = arg.split(separator: "|").map(String.init)
                    let tasks = controller.tasks
                    guard parts.count == 2, let from = tasks.rows.firstIndex(where: { if case .task(let t) = $0 { t.title == parts[0] } else { false } }),
                          case .task(let moving) = tasks.rows[from], let section = moving.section else { Snapshot.unhandled.append(step); break }
                    _ = tasks.tableView(tasks.table, pasteboardWriterForRow: from)
                    let inSection = tasks.rows.indices.filter { if case .task(let t) = tasks.rows[$0] { t.section == section } else { false } }
                    let above = parts[1] == "end" ? (inSection.last ?? from) + 1
                        : tasks.rows.firstIndex(where: { if case .task(let t) = $0 { t.title == parts[1] && t.section == section } else { false } })
                    guard let above else { Snapshot.unhandled.append(step); break }
                    if tasks.reordersWithin([moving.id], section) { tasks.reorder([moving.id], inSection: section, droppedAbove: above) } else { Snapshot.groupDrops.append("refused") }
                    tasks.draggingEnded()
                case "forward": model.goForward()
                case "newWindow":
                    // File ▸ New Window, then show a list there (its own selection).
                    let app = NSApp.delegate as? AppDelegate
                    let list = (try? model.store.lists())?.first(where: { $0.title == arg || ($0.isInbox && arg == "Inbox") })
                    app?.openWindow(showing: list.map { .list($0.id) })
                case "openDetail":
                    // Double-click an item: its detail as a window of its own.
                    if let task = model.visibleTasks().open.first(where: { $0.title == arg }) {
                        (NSApp.delegate as? AppDelegate)?.openDetailWindow(taskID: task.id)
                    }
                case "invitePerson":
                    // Picks someone from the open sharing sheet's suggestions (by address) and invites them, as Invite People does.
                    if let sheet = SharingWindowController.open.first,
                       let picked = sheet.state.suggestions.first(where: { $0.kind == .person(email: arg) }) {
                        _ = await sheet.state.invite([InviteTokens.token(for: picked)], role: "editor")
                    }
                case "inviteEmail":
                    // Invites an address from the open sharing sheet, as typing it in Invite People's To: does.
                    if let state = SharingWindowController.open.first?.state {
                        _ = await state.invite([.email(arg)], role: "editor")
                    }
                case "cancelInvitation":
                    // Waiting to Join's Cancel Invitation for an address, in the open sharing sheet.
                    if let state = SharingWindowController.open.first?.state, let invitation = state.waiting.first(where: { $0.email == arg }) {
                        state.cancelWaiting(invitation)
                    } else { Snapshot.unhandled.append(step) }
                case "inviteLink":
                    // The open sharing sheet's link: new (Anyone with the Link, or Reset Link…), off, or a role (editor, commenter, viewer).
                    if let state = SharingWindowController.open.first?.state {
                        switch arg {
                        case "new": if state.anyoneCanJoin { state.resetLink() } else { state.setAnyoneCanJoin(true) }
                        case "off": state.setAnyoneCanJoin(false)
                        default: state.setLinkRole(arg)
                        }
                    }
                case "addText":
                    // Text in the add field without focusing it (as if typed, then clicked away).
                    controller.tasks.addField.stringValue = arg
                    controller.tasks.drawAddChips()
                case "clickDate":
                    // The add field's first date chip.
                    if let chip = controller.tasks.drawnChips.first(where: { if case .date = $0 { true } else { false } }) { controller.tasks.click(chip) }
                case "addMenu":
                    // The add field's … menu, choosing by what it says ("Today", "Star", "Remove Date (Today)").
                    let tasks = controller.tasks
                    if let chip = tasks.addMenu.first(where: { tasks.menuTitle($0) == arg }) { tasks.click(chip) }
                case "assignNew":
                    // The Assign chip's menu, choosing this person by name.
                    if let listID = controller.tasks.assignListID,
                       let person = TaskDetailViewController.assignable(inList: listID, model: model).first(where: { $0.name == arg }) {
                        controller.tasks.addChoices.assigneeID = person.id
                        controller.tasks.drawAddChips()
                    }
                case "submitAdd": controller.tasks.addTask()
                case "focusAdd":
                    // Puts typing in the add field, as a click there does.
                    controller.window?.makeFirstResponder(controller.tasks.addField)
                case "showCompleted":
                    if !controller.tasks.showCompleted { controller.tasks.toggleShowCompleted(nil) }
                case "agentsRefresh":
                    // Settings ▸ Agents: read your agents again (made since launch).
                    await Agents.shared?.refresh()
                case "agentAdd":
                    // Settings ▸ Agents ▸ Add Agent ▸ An agent, named this (claude and chatgpt: Claude, ChatGPT), ▸ Make.
                    let name = ["claude": "Claude", "chatgpt": "ChatGPT"][arg] ?? arg
                    if let pane = SettingsWindowController.shared?.agentsPane {
                        pane.choose(.add)
                        await pane.make(name: name)
                    }
                case "agentConnect":
                    // Connect App, with the steps for claude, chatgpt or other.
                    if let assistant = ConnectAssistant(rawValue: arg) { SettingsWindowController.shared?.agentsPane.connect(assistant) }
                case "agentConfirm":
                    // The buttons in place: delete, disconnect, signIn (Revoke or Disconnect a sign-in method), or cancel.
                    let pane = SettingsWindowController.shared?.agentsPane
                    switch arg {
                    case "delete": await pane?.deleteNow()
                    case "disconnect": await pane?.disconnectNow()
                    case "signIn": await pane?.signOutNow()
                    case "place": await pane?.placeNow()
                    default: pane?.cancelConfirm()
                    }
                case "agentPlace":
                    // Its lists and folders: one it's on (its ×) or one from + (agentPlace:Trip); agentConfirm:place answers.
                    if let pane = SettingsWindowController.shared?.agentsPane, let id = pane.chosenAgent?.id,
                       let place = (pane.places(id) + pane.placesToAdd(id)).first(where: { $0.title == arg }) { pane.ask(place: place.id) }
                case "agentsEnd":
                    // Scrolls the agent's page to its end.
                    if let pane = SettingsWindowController.shared?.agentsPane, let last = pane.detail.arrangedSubviews.last { last.scrollToVisible(last.bounds) }
                case "agentNewToken":
                    await SettingsWindowController.shared?.agentsPane.newToken()
                case "agentRevoke":
                    // Revoke… (or Disconnect…) beside its first sign-in method; agentConfirm:signIn answers.
                    if let pane = SettingsWindowController.shared?.agentsPane, let id = pane.chosenAgent?.signIns.first?.id,
                       let button = pane.parts["signIn.\(id)"] as? NSButton { button.performClick(nil) }
                case "agentDelete":
                    // Delete Agent (it asks in place; agentConfirm:delete answers).
                    SettingsWindowController.shared?.agentsPane.deletePressed()
                case "agentChoose":
                    // Clicks a row in the sidebar by name (the nth with that name: Claude#2), or Connect App or Add Agent.
                    if let pane = SettingsWindowController.shared?.agentsPane {
                        let before = pane.table.selectedRow
                        pane.choose(named: arg)
                        _ = before
                    }
                case "agentCopyPrompt":
                    // Copy Setup Prompt, or with url: Connect App's Copy.
                    let pane = SettingsWindowController.shared?.agentsPane
                    if arg == "url" { pane?.copyAddress() } else {
                        pane?.copyPrompt()
                    }
                case "settingsClick":
                    // In Settings ▸ Appearance: "theme:Mint" is a mouse click on the middle of that card, sent
                    // through the window; "font:Serif" and "appearance:Dark" choose from that pop-up's menu.
                    Self.chooseInSettings(arg)
                    if let settings = SettingsWindowController.shared, let window = settings.window,
                       let point = Self.settingsPoint(arg, settings) {
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                                NSApp.postEvent(event, atStart: false)
                            }
                        }
                        await settle.step()
                    }
                case "settingsClicksAfterSwitch":
                    // Where each card is ("theme:Mint|theme:Rosé Pine") with Appearance shown,
                    // then General, then Appearance again and at once a click on each, as someone who clicks
                    // as soon as the pane is there (Settings must be open on Appearance).
                    if let settings = SettingsWindowController.shared, let window = settings.window,
                       let tabs = window.contentViewController as? NSTabViewController {
                        let points = arg.split(separator: "|").compactMap { Self.settingsPoint(String($0), settings) }
                        settings.choose(pane: "General")
                        await settle.step()
                        let general = tabs.tabViewItems[tabs.selectedTabViewItemIndex].viewController?.view
                        settings.choose(pane: "Appearance")
                        let pane = tabs.tabViewItems[tabs.selectedTabViewItemIndex].viewController?.view
                        Self.settingsSwitchedAtOnce = general?.window == nil && pane?.window === window
                            && pane.map { abs(window.contentLayoutRect.height - $0.fittingSize.height) <= 1 } == true
                        for point in points {
                            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                                    NSApp.postEvent(event, atStart: false)
                                }
                            }
                        }
                        await settle.step()
                    }
                case "pickTheme":
                    // Settings ▸ Appearance: a click on a theme's card (Settings must be open there).
                    // Scrolled to first, as someone would to reach it.
                    if let card = SettingsWindowController.shared?.themeGrid.cards.first(where: { $0.theme.name == arg }) {
                        card.scrollToVisible(card.bounds)
                        await settle.step()
                        card.performClick(nil)
                    }
                case "settingsClose":
                    // The window's close button.
                    SettingsWindowController.shared?.window?.performClose(nil)
                case "pageType":
                    // Types into the page at the cursor (if it isn't in the page yet: at the end, after
                    // everything when the page doesn't end with writing); \n presses Return.
                    if let page = controller.detail.pageEditor {
                        let responder = controller.window?.firstResponder
                        if responder !== page.textView, responder !== page.endView {
                            if page.isEndShown {
                                controller.window?.makeFirstResponder(page.endView)
                            } else {
                                controller.window?.makeFirstResponder(page.textView)
                                page.textView.setSelectedRange(NSRange(location: page.storage.length, length: 0))
                            }
                        }
                        // A literal \s is a space (steps are trimmed).
                        for (i, piece) in arg.replacingOccurrences(of: "\\s", with: " ").components(separatedBy: "\\n").enumerated() {
                            let view = (controller.window?.firstResponder as? NSTextView) ?? page.textView
                            if i > 0 { view.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
                            // A character at a time, as typed (a space or "/" can turn a line into something).
                            for ch in piece {
                                let now = (controller.window?.firstResponder as? NSTextView) ?? page.textView
                                now.insertText(String(ch), replacementRange: now.selectedRange())
                                // What a key starts (it runs on the main queue next) happens first.
                                await Settle.drain()
                            }
                            await Settle.drain()
                        }
                    }
                case "pageTab", "pageBacktab":
                    ((controller.window?.firstResponder as? NSTextView) ?? controller.detail.pageEditor?.textView)?
                        .doCommand(by: verb == "pageTab" ? #selector(NSResponder.insertTab(_:)) : #selector(NSResponder.insertBacktab(_:)))
                case "pageReturn":
                    ((controller.window?.firstResponder as? NSTextView) ?? controller.detail.pageEditor?.textView)?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                case "pagePaste":
                    // Pastes text into the page at the cursor (a lone address becomes a link; \\n a new line).
                    if let page = controller.detail.pageEditor {
                        if controller.window?.firstResponder !== page.textView {
                            controller.window?.makeFirstResponder(page.textView)
                            page.textView.setSelectedRange(NSRange(location: page.storage.length, length: 0))
                        }
                        page.paste(arg.replacingOccurrences(of: "\\n", with: "\n"))
                    }
                case "pageDrop":
                    // Drops a file (a path) at the page's cursor, or its end.
                    controller.detail.pageEditor?.embedFiles([URL(fileURLWithPath: arg)])
                case "pageSelect":
                    // Clicks a block on the page by its title (it's selected).
                    if let page = controller.detail.pageEditor, let id = page.blockID(titled: arg) {
                        controller.window?.makeFirstResponder(page.textView)
                        page.select(id)
                        if page.selectedBlock != id { Snapshot.unhandled.append("\(step) (selected, then not)") }
                    } else {
                        Snapshot.unhandled.append("\(step) (no such block)")
                    }
                case "pageLineStart":
                    // Puts the cursor at the start of the line after a block (by its title), or of a line of writing.
                    if let page = controller.detail.pageEditor {
                        controller.window?.makeFirstResponder(page.textView)
                        page.placeCaret(atStartOfLineAfter: arg)
                    }
                case "pageDelete":
                    // The Backspace key in the page.
                    controller.detail.pageEditor?.textView.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
                case "pageLineEnd":
                    // Puts the cursor at the end of a line of writing or a subtask's title, by its words.
                    if let page = controller.detail.pageEditor {
                        controller.window?.makeFirstResponder(page.textView)
                        page.placeCaret(atEndOf: arg)
                    }
                case "pageArrow":
                    // An arrow key in the page (from the end's writing when the keys aren't in it yet): up, down, left, right.
                    if let page = controller.detail.pageEditor {
                        if ![page.textView, page.endView].contains(controller.window?.firstResponder) { page.focusEnd() }
                        let keys = ["up": #selector(NSResponder.moveUp(_:)), "down": #selector(NSResponder.moveDown(_:)),
                                    "left": #selector(NSResponder.moveLeft(_:)), "right": #selector(NSResponder.moveRight(_:))]
                        if let key = keys[arg] { (controller.window?.firstResponder as? NSTextView)?.doCommand(by: key) }
                    }
                case "pageForwardDelete":
                    // The forward Delete key (fn-Delete) in the page.
                    controller.detail.pageEditor?.textView.doCommand(by: #selector(NSResponder.deleteForward(_:)))
                case "promptText":
                    // What the next text prompts (Rename…, Edit Address…) are answered with.
                    Prompt.automatedText = arg
                case "pageMenu":
                    // Picks an item from a block's right-click menu: "title|item".
                    let parts = arg.split(separator: "|", maxSplits: 1).map(String.init)
                    if parts.count == 2, let page = controller.detail.pageEditor, let menu = page.menu(titled: parts[0]),
                       let index = menu.items.firstIndex(where: { $0.title == parts[1] }) {
                        menu.performActionForItem(at: index)
                    }
                case "pageSlash":
                    // Picks an item from the / menu on the current line.
                    controller.detail.pageEditor?.chooseSlash(arg)
                case "pageMove":
                    // Moves a block (by its title) to before a line (by its title; nothing after the |: to the end).
                    let parts = arg.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    if parts.count == 2 { controller.detail.pageEditor?.moveBlock(titled: parts[0], before: parts[1]) }
                case "pageUndo":
                    // As Edit ▸ Undo does it: whoever answers from the page up.
                    if !(controller.detail.pageEditor?.textView.tryToPerform(Selector(("undo:")), with: nil) ?? false) { Snapshot.unhandled.append(step) }
                case "pageTap":
                    // Clicks a subtask's box on the page (or after it), by its title.
                    if let page = controller.detail.pageEditor, let key = page.childKey(titled: arg) {
                        page.toggle(key)
                    }
                case "pagePointer":
                    // Moves the pointer over a subtask's box or its title on the page ("Taxi|box",
                    // "Taxi|title"), or a tile's picture ("Grout|picture"), as the mouse does, and
                    // reports the cursor shown ("pointers").
                    let parts = arg.split(separator: "|").map(String.init)
                    if parts.count == 2, let page = controller.detail.pageEditor, let window = controller.window,
                       let point = parts[1] == "box" ? page.subtaskBoxPoint(of: parts[0]) : parts[1] == "picture" ? page.picturePoint(of: parts[0]) : page.titlePoint(of: parts[0]),
                       let moved = NSEvent.mouseEvent(with: .mouseMoved, location: page.textView.convert(point, to: nil), modifierFlags: [],
                                                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                      context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
                        NSApp.activate(ignoringOtherApps: true)
                        window.makeKeyAndOrderFront(nil)
                        page.textView.mouseMoved(with: moved)
                        let cursor = NSCursor.current
                        Snapshot.pointers.append(cursor == .pointingHand ? "hand" : cursor == .arrow ? "arrow" : cursor == .iBeam ? "iBeam" : "other")
                    } else {
                        Snapshot.unhandled.append(step)
                    }
                case "pageFocusEnd":
                    // A click on the card beside the writing (TaskDetailViewController.mouseDown): writing starts at the end.
                    controller.detail.pageEditor?.focusEnd()
                case "pageClick":
                    // Clicks a block's title on the page once, through the window, as the mouse does
                    // (the window picks the first responder, then the page handles the click).
                    if let page = controller.detail.pageEditor, let window = controller.window,
                       let point = page.titlePoint(of: arg) {
                        let at = page.textView.convert(point, to: nil)
                        func mouse(_ type: NSEvent.EventType) -> NSEvent? {
                            NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                        }
                        // The up is already queued when the down is handled (the page tracks the mouse until it).
                        // A click brings the app forward and makes the window key, first.
                        NSApp.activate(ignoringOtherApps: true)
                        window.makeKeyAndOrderFront(nil)
                        if let down = mouse(.leftMouseDown), let up = mouse(.leftMouseUp) {
                            NSApp.postEvent(up, atStart: false)
                            window.sendEvent(down)
                        }
                    }
                case "dropOnDetail":
                    // Drops on the detail as an app would: "file|path" (Finder), "link|address" (Safari:
                    // a URL and its text), through PageDrop as a real drop goes; then measures the
                    // widths at once, before anything settles.
                    let parts = arg.split(separator: "|", maxSplits: 1).map(String.init)
                    if parts.count == 2, let page = controller.detail.pageEditor {
                        let pasteboard = NSPasteboard(name: NSPasteboard.Name("wx-check-drop-\(UUID().uuidString)"))
                        pasteboard.clearContents()
                        if parts[0] == "file" {
                            pasteboard.writeObjects([URL(fileURLWithPath: parts[1]) as NSURL])
                        } else if let url = URL(string: parts[1]) {
                            pasteboard.writeObjects([url as NSURL])
                            pasteboard.setString(parts[1], forType: .string)
                        }
                        _ = PageDrop.perform(pasteboard, on: page, at: nil)
                        Snapshot.widths.append(controller.detail.widths())
                        pasteboard.releaseGlobally()
                    }
                case "pageSelectWords":
                    // Selects words on the page, as a drag over them does: "from…to" (the first
                    // "from" through the first "to" after it), or just the words (\s is a space).
                    if let page = controller.detail.pageEditor {
                        let text = page.storage.string as NSString
                        let ends = arg.replacingOccurrences(of: "\\s", with: " ").components(separatedBy: "…")
                        let start = text.range(of: ends[0])
                        if start.location != NSNotFound {
                            var end = NSMaxRange(start)
                            if ends.count == 2 {
                                let to = text.range(of: ends[1], range: NSRange(location: start.location, length: text.length - start.location))
                                if to.location != NSNotFound { end = NSMaxRange(to) }
                            }
                            controller.window?.makeFirstResponder(page.textView)
                            page.textView.setSelectedRange(NSRange(location: start.location, length: end - start.location))
                        }
                    }
                case "format":
                    // Presses B, I or U on the format bar (bold, italic, underline).
                    if let name = PageMark.Name(rawValue: arg) { controller.detail.pageEditor?.formatBar.press(name) }
                case "formatHover":
                    // Points at an option on the format bar ("style", "bold"…): its tip shows above it.
                    controller.detail.pageEditor?.formatBar.hover(named: arg)
                case "fullScreen":
                    // The window in full screen, as View ▸ Enter Full Screen, once macOS has finished its slide.
                    if let window = controller.window, !window.styleMask.contains(.fullScreen) {
                        NSApp.activate(ignoringOtherApps: true)
                        window.makeKeyAndOrderFront(nil)
                        let entered = Task { for await _ in NotificationCenter.default.notifications(named: NSWindow.didEnterFullScreenNotification, object: window).map({ _ in true }) { return } }
                        let limit = Task { try? await Task.sleep(for: .seconds(10)); entered.cancel() }
                        window.toggleFullScreen(nil)
                        await entered.value
                        limit.cancel()
                    }
                case "screen", "screenWithStyleMenu":
                    // A picture of the window as it is on screen, panels and glass too (the pull
                    // requests' pictures): `screencapture` of the window's frame, at the screen's scale.
                    // With the style menu: it opens, the picture is taken, then it closes.
                    if let window = controller.window, let top = NSScreen.screens.first?.frame.maxY {
                        // In front, so nothing else on the screen is in the picture.
                        NSApp.activate(ignoringOtherApps: true)
                        window.orderFrontRegardless()
                        try? await Task.sleep(for: .milliseconds(500))
                        let f = window.frame
                        let process = Process()
                        process.executableURL = URL(fileURLWithPath: "/bin/sh")
                        let region = "\(Int(f.minX)),\(Int(top - f.maxY)),\(Int(f.width)),\(Int(f.height))"
                        process.arguments = ["-c", (verb == "screen" ? "" : "sleep 0.8; ") + "screencapture -x -o -R\(region) \"$0\"", arg]
                        try? process.run()
                        if verb == "screen" { process.waitUntilExit() } else { controller.detail.pageEditor?.formatBar.openStyleMenu(closingAfter: 1.6) }
                    }
                case "formatStyle":
                    // Picks a style under the format bar's ¶ by its title.
                    controller.detail.pageEditor?.formatBar.chooseStyle(arg)
                case "pageKey":
                    // A key with ⌘ in the page, as typed: "b", "i", "u".
                    if let page = controller.detail.pageEditor, let window = controller.window,
                       let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, characters: arg, charactersIgnoringModifiers: arg, isARepeat: false, keyCode: 0) {
                        _ = page.textView.performKeyEquivalent(with: event)
                    }
                case "clickLatestComment":
                    // Clicks the newest comment's bubble over the controls (it scrolls to the comments).
                    guard let window = controller.window, !controller.detail.latestBubble.isHidden else { Snapshot.unhandled.append(step); break }
                    let bubble = controller.detail.latestBubble
                    await click(bubble.convert(NSPoint(x: bubble.bounds.midX, y: bubble.bounds.midY), to: nil), in: window)
                case "openOwnFile":
                    // Clicks a file item's file above its page.
                    controller.detail.itemPreview.click()
                case "dragStart":
                    // A drag of these rows starts: AppKit asks for each one's pasteboard item ("Bread,Eggs").
                    let titles = Set(arg.split(separator: ",").map(String.init))
                    let tasks = controller.tasks
                    for i in tasks.rows.indices { if case .task(let t) = tasks.rows[i], titles.contains(t.title) { _ = tasks.tableView(tasks.table, pasteboardWriterForRow: i) } }
                    tasks.draggingBegan()
                case "hideRows":
                    // Hides rows as a drag in the list does while they're dragged ("Bread,Eggs").
                    let titles = Set(arg.split(separator: ",").map(String.init))
                    let rows = controller.tasks.rows
                    controller.tasks.table.hideRows(at: IndexSet(rows.indices.filter { if case .task(let t) = rows[$0] { titles.contains(t.title) } else { false } }), withAnimation: [])
                case "hideRowAt":
                    // AppKit hiding a row by its place (the drag's row, "2"), late: after the drag ended.
                    if let i = Int(arg), i < controller.tasks.table.numberOfRows { controller.tasks.table.hideRows(at: IndexSet(integer: i), withAnimation: []) }
                case "dragEnded":
                    // A drag from the list ends (dropped anywhere, or let go).
                    controller.tasks.draggingEnded()
                case "dropItemOnDetail":
                    // Drops list items on the open page as a drag from the list does ("Bread,Eggs").
                    let titles = Set(arg.split(separator: ",").map(String.init))
                    let ids = controller.tasks.rows.compactMap { if case .task(let t) = $0, titles.contains(t.title) { t.id } else { nil } }
                    if let page = controller.detail.pageEditor, !ids.isEmpty {
                        let pasteboard = NSPasteboard(name: NSPasteboard.Name("wx-check-drop-\(UUID().uuidString)"))
                        pasteboard.clearContents()
                        pasteboard.writeObjects(ids.map { id in
                            let item = NSPasteboardItem()
                            item.setString(id, forType: .wxTasks)
                            return item
                        })
                        _ = PageDrop.perform(pasteboard, on: page, at: nil)
                        pasteboard.releaseGlobally()
                    }
                case "dragTo":
                    // Drags rows in the list and drops them as a drag does: "Bread|0" drops Bread above
                    // row 0 ("Bread,Eggs|end": at the end).
                    let parts = arg.split(separator: "|").map(String.init)
                    let rows = controller.tasks.rows
                    let ids = parts[0].split(separator: ",").compactMap { title in
                        rows.lazy.compactMap { if case .task(let t) = $0, t.title == String(title) { t.id } else { nil } }.first
                    }
                    if parts.count == 2, !ids.isEmpty {
                        controller.tasks.reorder(ids, droppedAbove: parts[1] == "end" ? rows.count : Int(parts[1]) ?? 0)
                    }
                case "windowWidth":
                    // The window this wide (as narrow as it'll go), its left edge where it is.
                    if let window = controller.window {
                        var frame = window.frame
                        frame.size.width = Double(arg) ?? frame.width
                        window.setFrame(frame, display: true)
                        window.contentView?.layoutSubtreeIfNeeded()
                    }
                case "sidebarWidth":
                    // Drags the sidebar's divider so it's this wide (as far as it'll go: its minimum).
                    let split = controller.split.splitView
                    split.setPosition(Double(arg) ?? 248, ofDividerAt: 0)
                    split.layoutSubtreeIfNeeded()
                case "detailWidth":
                    // Drags the detail's divider so the pane is this wide (as far as it'll go).
                    let split = controller.split.splitView
                    split.setPosition(split.bounds.width - (Double(arg) ?? 320) - split.dividerThickness, ofDividerAt: 1)
                    split.layoutSubtreeIfNeeded()
                case "titleInk":
                    // Where the detail title's letters are now, shown or edited (reported in order as "title_ink").
                    Snapshot.titleInk.append(Self.titleInk(controller.detail))
                case "titleShot":
                    // The detail's header at 2× into a PNG (pictures for a pull request): titleShot:<path>.
                    Self.shot(controller.detail.header, to: arg)
                case "rowsNow":
                    // The list's rows as the table has them now (reported in order as "rows_seen").
                    let tasks = controller.tasks
                    Snapshot.rowsSeen.append(tasks.rows.indices.map { i in
                        let title = if case .task(let t) = tasks.rows[i] { t.title } else { "-" }
                        return tasks.table.hiddenRowIndexes.contains(i) ? title + " (hidden)" : title
                    } + (tasks.table.numberOfRows == tasks.rows.count ? [] : ["table has \(tasks.table.numberOfRows) rows"]))
                case "pageNow":
                    // The page as it's drawn now, under a name (reported in order as "pages_seen").
                    Snapshot.pagesSeen.append(Snapshot.page(controller).merging(["name": arg]) { _, name in name })
                case "widths":
                    // Measures the detail's widths now (reported in order as "widths").
                    Snapshot.widths.append(controller.detail.widths())
                case "quickLookFollows":
                    // What the Quick Look panel does when the window it follows is key (it isn't while
                    // the screen is locked, as it is for checks run from afar): the first responder up
                    // the chain that accepts control of the panel gets it.
                    if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
                        // Only responders that answer (it's an informal protocol: calling it on one
                        // that doesn't is undefined, and crashed the app later).
                        let accepts = #selector(NSObject.acceptsPreviewPanelControl(_:))
                        var responder = controller.window?.firstResponder
                        while let r = responder, !(r.responds(to: accepts) && r.acceptsPreviewPanelControl(panel)) { responder = r.nextResponder }
                        responder?.beginPreviewPanelControl(panel)
                    }
                case "unplacedSubtask":
                    // A subtask of the selected to-do that no block on its page places, as an older
                    // client or an import makes (wx subtask add places its subtasks on the page now).
                    if let id = model.selectedTaskIDs.first {
                        model.perform { _ = try await $0.addSubtask(to: id, title: arg) }
                    }
                case "pageLeave":
                    // Clicks away from the page (what was typed is saved).
                    controller.window?.makeFirstResponder(controller.tasks.table)
                    controller.detail.pageEditor?.saveNow()
                case "wait":
                    // After another device's writes: the server's root now, which the app's own sync must reach.
                    let root = awaitingRun == nil ? nil : try? await model.engine.serverRoot()
                    await settle.wait(atMost: Double(Int(arg) ?? 300) / 1000, arrivedAfter: awaitingRun, root: root)
                    awaitingRun = nil
                case "offline":
                    // From here on nothing is sent or fetched, for checks of what the app does by itself.
                    await model.engine.setOffline(true)
                    Settle.noServer = true
                case "sleep":
                    try? await Task.sleep(for: .milliseconds(Int(arg) ?? 300))
                case "acceptInvitation": controller.tasks.acceptInvitation()
                case "show":
                    // As soon as it's here: a list another device just made may come in after the step before settled.
                    if let selection = await settle.until(atMost: 3, { () -> Selection? in
                        if let kind = Store.SmartList(rawValue: arg) { return .smart(kind) }
                        if let list = (try? model.store.lists())?.first(where: { $0.title == arg || ($0.isInbox && arg == "Inbox") }) { return .list(list.id) }
                        // A list you're invited to (not among your lists until you accept).
                        if let m = ((try? model.store.myMemberships()) ?? []).first(where: { m in !m.isAccepted && model.list(m.listID)?.title == arg }) { return .list(m.listID) }
                        // A shared folder you're invited to.
                        if let m = ((try? model.store.myFolderMemberships()) ?? []).first(where: { m in
                            !m.isAccepted && ((try? model.store.fetch(SharedFolderRecord.self, id: m.sharedFolderID)) ?? nil)?.title == arg
                        }) { return .folderInvitation(m.id) }
                        return nil
                    }) {
                        controller.tasks.view.layer?.removeAnimation(forKey: kCATransition)
                        model.selection = selection
                        // What moves as the list is switched: the whole list's fade (its seconds), and any row sliding on its own.
                        let tasks = controller.tasks
                        Snapshot.listSwitch = ["fade": tasks.view.layer?.animation(forKey: kCATransition)?.duration ?? 0,
                                               "rows_moving": tasks.table.subviews.filter { $0 is NSTableRowView && !($0.layer?.animationKeys() ?? []).isEmpty }.count,
                                               "rows": tasks.table.numberOfRows]
                    }
                default:
                    // Any other verb is a menu action sent through the responder chain, focused on the to-dos.
                    controller.window?.makeFirstResponder(controller.tasks.table)
                    // Not NSApp.sendAction: a window opened from a terminal may not be key.
                    let responder = controller.window?.firstResponder ?? controller.tasks.table
                    // No real events here, so group each step by hand (one ⌘Z = one step, as for a person).
                    let undo = controller.window?.undoManager
                    undo?.groupsByEvent = false
                    let grouped = !verb.hasPrefix("undo")
                    if grouped { undo?.beginUndoGrouping() }
                    defer { if grouped { undo?.endUndoGrouping() } }
                    if !responder.tryToPerform(Selector(verb + ":"), with: nil) {
                        NSLog("snapshot: nobody handled \(verb)")
                        Snapshot.unhandled.append(verb)
                    }
                }
                await settle.step()
            }
            await model.coordinator.syncNow()
            await Settle.drain()
            // A dump is compared with a fresh launch's (the state oracles), which has no
            // "Syncing…" once settled; it stays up 2 seconds after a sync starts, so wait
            // for it to go (Offline and limits stay). Only then: other checks look at what
            // lasts a moment (a highlight).
            let statusDeadline = Date().addingTimeInterval(MainWindowController.SyncStatus.minimumShown + 1)
            while env["WX_SNAPSHOT_DUMP"] != nil, controller.statusIcon.text == String(localized: "Syncing…"), Date() < statusDeadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if let report = env["WX_SNAPSHOT_REPORT"] { writeReport(controller, to: report) }
            if let dump = env["WX_SNAPSHOT_DUMP"] { try? ViewDump.dump().write(toFile: dump, atomically: true, encoding: .utf8) }
            write(controller, to: path)
            exit(0)
        }
    }

    /// Settings: the window's content is at least as tall as the pane shown (nil when closed).
    static func settingsFits() -> Bool? {
        guard let window = SettingsWindowController.shared?.window, window.isVisible,
              let tabs = window.contentViewController as? NSTabViewController,
              let pane = tabs.tabViewItems[safe: tabs.selectedTabViewItemIndex]?.viewController else { return nil }
        let height = window.contentLayoutRect.height
        return abs(height - pane.preferredContentSize.height) <= 1 && abs(height - pane.view.fittingSize.height) <= 1
    }

    /// The middle of a theme's card in Settings ▸ Appearance, in window coordinates ("theme:Mint").
    static func settingsPoint(_ choice: String, _ settings: SettingsWindowController) -> NSPoint? {
        guard choice.hasPrefix("theme:"), let card = settings.themeGrid.cards.first(where: { $0.theme.name == choice.dropFirst(6) }) else { return nil }
        return card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil)
    }

    /// Chooses an item of a Settings pop-up as its menu does ("font:Serif"): selected, and its action sent.
    static func chooseInSettings(_ choice: String) {
        let parts = choice.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let popup = SettingsWindowController.shared?.controls[parts[0]] as? NSPopUpButton,
              popup.window?.isVisible == true, let menu = popup.menu, case let i = popup.indexOfItem(withTitle: parts[1]), i >= 0 else { return }
        menu.performActionForItem(at: i)
    }

    /// The shown Settings pane's labels not on their control's line: "label: off by N" for each
    /// grid row whose label's baseline is more than a point from its control's first baseline.
    static func settingsMisaligned() -> [String] {
        guard let window = SettingsWindowController.shared?.window, window.isVisible,
              let tabs = window.contentViewController as? NSTabViewController,
              let pane = tabs.tabViewItems[safe: tabs.selectedTabViewItemIndex]?.viewController else { return [] }
        pane.view.layoutSubtreeIfNeeded()
        func grids(_ view: NSView) -> [NSGridView] { (view as? NSGridView).map { [$0] } ?? view.subviews.flatMap(grids) }
        func baseline(_ view: NSView) -> CGFloat? {
            // The first line of text in it: a label, a pop-up's title, a button's, a field's.
            guard view.firstBaselineOffsetFromTop > 0 else { return nil }
            return view.convert(NSPoint(x: 0, y: view.isFlipped ? view.firstBaselineOffsetFromTop : view.bounds.height - view.firstBaselineOffsetFromTop), to: nil).y
        }
        var out: [String] = []
        for grid in grids(pane.view) where grid.numberOfColumns >= 2 {
            for i in 0..<grid.numberOfRows where !grid.row(at: i).isHidden {
                guard let label = grid.cell(atColumnIndex: 0, rowIndex: i).contentView as? NSTextField, !label.isEditable,
                      !label.stringValue.isEmpty,
                      let control = grid.cell(atColumnIndex: 1, rowIndex: i).contentView,
                      control is NSControl,
                      let a = baseline(label), let b = baseline(control) else { continue }
                if abs(a - b) > 1 { out.append("\(label.stringValue) off by \(Int((a - b).rounded()))") }
            }
        }
        return out
    }

    /// The WCAG contrast ratio of two colours (1…21; text wants 4.5, big or bold 3).
    static func contrast(_ a: NSColor, _ b: NSColor) -> Double {
        func lum(_ c: NSColor) -> Double {
            guard let c = c.usingColorSpace(.sRGB) else { return 0 }
            func ch(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * ch(c.redComponent) + 0.7152 * ch(c.greenComponent) + 0.0722 * ch(c.blueComponent)
        }
        let (x, y) = (lum(a), lum(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// Settings ▸ Agents as drawn: which inline rows show (read from the grid), and what they hold,
    /// with secrets reduced to their shape (a connector URL's server, that a token is there).
    static func agentsPane() -> [String: Any] {
        guard let settings = SettingsWindowController.shared else { return [:] }
        let tabs = settings.window?.contentViewController as? NSTabViewController
        var pane = settings.agentsPane.snapshot()
        pane["window_open"] = settings.window?.isVisible ?? false
        pane["pane"] = tabs.flatMap { $0.tabViewItems[safe: $0.selectedTabViewItemIndex]?.label } ?? ""
        pane["prompt"] = redacted(pane["prompt"] as? String ?? "")
        return pane
    }

    /// What Copy put on the check's own pasteboard (Checks.pasteboard), secrets redacted.
    static func clipboard() -> String {
        redacted(Checks.pasteboard.string(forType: .string) ?? "")
    }

    /// A token after `--token ` becomes <token>, a connector URL's secret <secret>: their shape stays, never their value.
    static func redacted(_ text: String) -> String {
        // A bare token (New Token copies one): only that it was one.
        if text.wholeMatch(of: /[A-Za-z0-9_-]{20,}/) != nil { return "<token>" }
        return text.replacing(/--token [^\s`]+/, with: "--token <token>").replacing(/\/mcp\/[A-Za-z0-9_-]+/, with: "/mcp/<secret>")
    }

    /// `WX_SNAPSHOT_REPORT=/path/report.json`: what each visible to-do row shows,
    /// read from the views themselves (the checkbox's state, the title's
    /// strikethrough), next to what the store says. For bin/mac-check.
    static func writeReport(_ controller: MainWindowController, to path: String) {
        let table = controller.tasks.table
        let tasksInView = Self.tasksInView(controller.tasks)
        var rows: [String: Any] = [:]
        for (i, row) in controller.tasks.rows.enumerated() {
            guard case .task = row, let cell = table.view(atColumn: 0, row: i, makeIfNecessary: true) as? TaskCell else { continue }
            let title = cell.title.attributedStringValue
            let struck = title.length > 0 && title.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) != nil
            let stored = cell.record.flatMap { controller.model.task($0.id) }
            let tags = Hashtags.ranges(in: title.string)
            let tagInTheme = tags.allSatisfy { r in
                (title.attribute(.foregroundColor, at: r.location, effectiveRange: nil) as? NSColor) == controller.model.palette.link
            }
            rows[title.string] = [
                "tags": tags.count,
                "tags_in_theme": tagInTheme,
                "tag_targets": cell.tagRects.count,
                "checkbox": cell.check.state == .on,
                "struck": struck,
                "completed": stored?.completed ?? false,
                "links": cell.links.isHidden ? 0 : Int(cell.links.text) ?? -1,
                // An agent assigned: what its face says ("Ann's Claude, working"), and its eyes' status.
                "agent": cell.content?.agent?.label ?? "",
                "agent_status": cell.assignee.agentStatus?.rawValue ?? "",
                // The assignee's avatar: "" (none), "agent" (the hexagon), "picture" or "initials".
                "assignee": cell.assignee.isHidden ? "" : cell.content?.agent != nil ? "agent" : (cell.assignee.hasPicture ? "picture" : "initials"),
                "index": i,
                "hidden": table.hiddenRowIndexes.contains(i),
                // What sits after the title, left to right as drawn ("comments", "assignee", "date: Friday").
                "accessories": cell.indicators.arrangedSubviews.filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }.map { v -> String in
                    v === cell.assignee ? "assignee" : v === cell.date ? "date: " + cell.date.stringValue : v === cell.comments ? "comments" : v === cell.links ? "links" : v === cell.chip ? "subtasks" : "here"
                },
            ]
        }
        // The row menu for the selection (what right-clicking shows).
        let menu = NSMenu()
        controller.tasks.menuNeedsUpdate(menu)
        let rowMenu = controller.model.selectedTaskIDs.isEmpty ? [] : menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        let sidebar = controller.sidebar.nodes.map(\.title)
        let one = controller.model.selectedTaskIDs.count == 1
        let axis = one ? controller.detail.iconAxis() : [:]
        // View ▸ Sort List as it shows now: the visible items, the checked one marked "✓".
        let sortMenu = NSMenu()
        for value in ListSort.values {
            let item = sortMenu.addItem(withTitle: value, action: #selector(TaskListViewController.setSort(_:)), keyEquivalent: "")
            item.representedObject = value
        }
        let hiddenRows: Int = controller.tasks.table.hiddenRowIndexes.count
        // The words an empty Inbox or smart list draws (EmptyState), as drawn: "" when none.
        var emptyState = ""
        for row in 0..<table.numberOfRows {
            let label = table.view(atColumn: 0, row: row, makeIfNecessary: true)?.subviews.first { $0.identifier?.rawValue == "empty-state" }
            if let label = label as? NSTextField { emptyState = label.stringValue }
        }
        var related: [String] = []
        if let open = controller.detail.task, let items = try? controller.model.store.relatedItems(to: open.id) {
            related = items.map(\.title)
        }
        let sortItems: [String] = sortMenu.items.compactMap { item in
            _ = controller.tasks.validateMenuItem(item)
            return item.isHidden ? nil : item.title + (item.state == .on ? " ✓" : "")
        }
        if let data = try? JSONSerialization.data(withJSONObject: Self.more(controller).merging(["rows": rows, "trash": controller.tasks.trashView?.rootView.dumpText.components(separatedBy: "\n"), "trashed": controller.detailItem.isCollapsed ? [] : controller.detail.trashed?.rootView.dumpText.components(separatedBy: "\n") ?? [], "pages": controller.pages.report, "filter_bar": controller.tasks.filterReport, "list_menu": controller.tasks.listMenuReport, "group_pill": controller.tasks.groupReport, "list_history_shown": controller.tasks.listHistoryShown, "row_lines": controller.tasks.rowLines, "selected_rows": controller.tasks.selectedRowLines, "detail_axis": axis, "detail_writing": controller.detail.writingAxis(), "row_menu": rowMenu, "chat_shown": controller.model.openChat != nil, "sidebar": sidebar, "sidebar_rows": (0..<controller.sidebar.outline.numberOfRows).compactMap { (controller.sidebar.outline.item(atRow: $0) as? SidebarNode)?.title },
            // Each row's icon: a list's emoji, else its symbol's name.
            "sidebar_icons": Dictionary((0..<controller.sidebar.outline.numberOfRows).compactMap { controller.sidebar.outline.item(atRow: $0) as? SidebarNode }.map { ($0.title, $0.emoji ?? $0.symbol) }, uniquingKeysWith: { a, _ in a }),
                                                                   "sort_menu": sortItems,
                                                                   // The list's to-dos in view as drawn, and any in view it didn't draw (tasksInView).
                                                                   "tasks_in_view": tasksInView.drawn, "tasks_undrawn": tasksInView.undrawn,
                                                                   // The to-dos whose rows are in view (what should be drawn there), top to bottom.
                                                                   "task_rows_in_view": tasksInView.rows,
                                                                   "animates": Motion.animates(in: controller.window),
                                                                   "detail_window_titles_hidden": NSApp.windows.filter { $0.windowController is DetailWindowController }.map { $0.titleVisibility == .hidden },
                                                                   "settings_fits": Self.settingsFits(),
                                                                   "palette_dark": controller.model.palette.dark,
                                                                   // Each window and panel on screen: whether it draws dark (its effective appearance).
                                                                   "windows_dark": Dictionary(NSApp.windows.filter(\.isVisible).map { window in
                                                                       ((window.title.isEmpty ? String(describing: type(of: window)) : window.title) + (window.isSheet ? " (sheet)" : ""),
                                                                        window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
                                                                   }, uniquingKeysWith: { a, b in a && b }),
                                                                   "settings_switched_at_once": Self.settingsSwitchedAtOnce as Any,
                                                                   "theme_card_fonts": Array(Set(SettingsWindowController.shared?.themeGrid.cards.map(\.fontChoice) ?? [])),
                                                                   "theme_cards_ringed": SettingsWindowController.shared?.themeGrid.cards.filter(\.selected).map(\.theme.name) ?? [],
                                                                   "theme_cards_in_view": SettingsWindowController.shared?.themeGrid.cards.filter { $0.visibleRect.height >= $0.bounds.height - 1 }.map(\.theme.name) ?? [],
                                                                   "settings_misaligned": Self.settingsMisaligned(),
                                                                   // Whether a field in Settings is being typed in (none is, until it's clicked).
                                                                   "settings_editing": SettingsWindowController.shared?.window?.firstResponder is NSTextView,
                                                                   "command_bar": Self.commandBar(),
                                                                   "due_popover": Self.duePopover(),
                                                                   "comment_box_height": Double(controller.detail.commentWellHeight.constant),
                                                                   // Where the design's measured pieces of the detail are (check_detail_matches_latest).
                                                                   "detail_latest": one ? controller.detail.latestLayout() : [:],
                                                                   "page": Self.page(controller),
                // Rows of the list hidden (a drag hides its rows while they're dragged; none after).
                "hidden_rows": hiddenRows,
                // Where dragged to-dos turn into compact cards (DragLook.nextPlace): the sidebar's
                // right edge, and the sidebar's widest row and the list's first row either side of it.
                "drag_edge": MainActor.assumeIsolated { () -> [String: Double] in
                    let outline = controller.sidebar.outline, table = controller.tasks.table
                    var edge: [String: Double] = [:]
                    if let x = controller.tasks.sidebarEdge() { edge["edge"] = Double(x) }
                    if outline.numberOfRows > 0 { edge["sidebar_row_max_x"] = Double(outline.convert(outline.rect(ofRow: 0), to: nil).maxX) }
                    if table.numberOfRows > 0 { edge["list_row_min_x"] = Double(table.convert(table.rect(ofRow: 0), to: nil).minX) }
                    return edge
                },
                // The open item's related items (linked to it), by title.
                "related": related,
                // How much of the first row's drag picture is drawn (0: it vanishes while dragged).
                "drag_image_drawn": controller.tasks.dragPicture(row: 0).map { TaskListViewController.drawnShare($0.image) } ?? -1,
                                                                   "widths": Self.widths, "pointers": Self.pointers, "rows_seen": Self.rowsSeen, "pages_seen": Self.pagesSeen,
                                                                   // What a click at the middle of the detail's checkbox lands on.
                                                                   "detail_check_hit": {
                                                                       let check = controller.detail.check
                                                                       guard one, !check.isHiddenOrHasHiddenAncestor, let content = controller.window?.contentView else { return "" }
                                                                       let spot = content.convert(NSPoint(x: check.bounds.midX, y: check.bounds.midY), from: check)
                                                                       guard let hit = content.hitTest(content.superview.map { content.convert(spot, to: $0) } ?? spot) else { return "nothing" }
                                                                       if hit === check || hit.isDescendant(of: check) { return "checkbox" }
                                                                       let d = controller.detail
                                                                       let named: [(String, NSView)] = [("when", d.whenChip), ("who", d.whoChip), ("preview", d.itemPreview)]
                                                                       let name = named.first { hit === $0.1 || hit.isDescendant(of: $0.1) }?.0 ?? "\(type(of: hit))"
                                                                       return "\(name) (hidden: \(hit.isHiddenOrHasHiddenAncestor), frame \(hit.convert(hit.bounds, to: content)))"
                                                                   }(),
                                                                   // Points between the to-do list's vertical scroller and the window's right edge.
                                                                   "scroller_gap": controller.tasks.table.enclosingScrollView?.verticalScroller.map { s in
                                                                       Double(controller.tasks.view.bounds.maxX - controller.tasks.view.convert(s.frame, from: s.superview).maxX)
                                                                   } ?? -1,
                                                                   "unhandled_steps": Snapshot.unhandled,
                                                                   "unsettled_steps": Snapshot.unsettled,
                                                                   "group_drops": Snapshot.groupDrops,
                                                                   "list_switch": Snapshot.listSwitch,
                                                                   "capsule_frames": Snapshot.capsuleFrames ?? [], "agent_eye_frames": Snapshot.agentEyeFrames ?? [],
                                                                   "alerts_or_sheets": SnapshotDialogs.visibleAlertsOrSheets(),
                                                                   "alerts_or_sheets_seen": SnapshotDialogs.alertsOrSheetsSeen,
                                                                   "agents_pane": Self.agentsPane(),
                                                                   "clipboard": Self.clipboard(),
                                                                   "sign_in_steps": Checks.signInSteps,
                                                                   // Help ▸ Send Diagnostic Report…: the text it showed, the code it got or why not.
                                                                   "diagnostic": ["text": DiagnosticDialog.lastText as Any, "code": DiagnosticDialog.lastCode as Any, "problem": DiagnosticDialog.lastProblem as Any],
                                                                   "dialogs": SnapshotDialogs.seen.map { ["title": $0.title, "text": $0.text, "pressed": $0.pressed, "field": $0.field, "stalled": $0.stalled] },
                                                                   "selection": controller.model.title, "table_rows": table.numberOfRows,
                                                                   "empty_state": emptyState, "can_go_back": controller.model.canGoBack, "back_stack": controller.model.backStack.map { "\($0.selection) \($0.taskIDs.count)" },
                                                                   "can_go_forward": controller.model.canGoForward,
                                                                   "selected": controller.model.selectedTaskIDs.compactMap { controller.model.task($0)?.title },
                                                                   "detail_open": !controller.detailItem.isCollapsed,
                                                                   "starred": controller.model.visibleTasks().open.filter(\.starred).map(\.title),
                                                                   // The open sharing sheet: who was just emailed an invitation (nil: nobody).
                                                                   "share_emailed": SharingWindowController.open.last?.state.emailed as Any,
                                                                   "share_waiting": (SharingWindowController.open.last?.state.waiting ?? []).map { $0.email + ($0.canCancel ? "" : " (can't cancel)") },
                                                                   "share_link": (SharingWindowController.open.last?.state.link ?? nil)?.url as Any,
                                                                   "kinds": Dictionary(controller.model.visibleTasks().open.map { ($0.title, $0.kind.rawValue) }, uniquingKeysWith: { a, _ in a })] as [String: Any], uniquingKeysWith: { a, _ in a }), options: [.sortedKeys, .prettyPrinted]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    static func write(_ controller: MainWindowController, to path: String) {
        // WX_SNAPSHOT_WINDOW=settings captures the Settings window instead.
        let which = ProcessInfo.processInfo.environment["WX_SNAPSHOT_WINDOW"]
        let settings = which == "settings" ? SettingsWindowController.shared?.window
            : which == "history" ? HistoryWindowController.open.last?.window
            : which == "command" ? CommandBarPanel.current
            : which == "due" ? DueDatePopover.shown?.contentViewController?.view.window
            : which == "dueCalendar" ? (DueDatePopover.shown?.contentViewController as? DueDatePopover)?.dayPopover?.contentViewController?.view.window
            : which == "activity" ? controller.activityPopover.contentViewController?.view.window
            : which == "activityWindow" ? Snapshot.activityWindow
            : which == "listHistory" ? HistoryPanel.shown?.contentViewController?.view.window
            : which == "share" ? SharingWindowController.open.last?.window : nil
        guard let window = settings ?? controller.window else { return }
        if which == "activity" || which == "listHistory", let content = window.contentView { return writeOnMaterial(content, to: path) }
        writeWindow(window, to: path)
    }

    /// The activity popover: its content (which paints no ground) over a stand-in for the
    /// popover's material, which a cached display can't draw (it came out opaque, and the
    /// translucent fills on it replaced it instead of tinting it).
    static func writeOnMaterial(_ view: NSView, to path: String) {
        view.layoutSubtreeIfNeeded()
        guard let content = view.bitmapImageRepForCachingDisplay(in: view.bounds),
              let out = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: content.pixelsWide, pixelsHigh: content.pixelsHigh, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return }
        view.cacheDisplay(in: view.bounds, to: content)
        out.size = content.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        // The popover material over a plain desktop: about 96% white in light, 17% in dark.
        let dark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        NSColor(white: dark ? 0.17 : 0.96, alpha: 1).setFill()
        NSRect(origin: .zero, size: content.size).fill()
        content.draw(in: NSRect(origin: .zero, size: content.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        try? out.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    static func writeWindow(_ window: NSWindow, to path: String) {
        guard let view = window.contentView?.superview ?? window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let content = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: content)
        // Vibrant areas (the sidebar) come out transparent; put the window color behind them.
        guard let out = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: content.pixelsWide, pixelsHigh: content.pixelsHigh, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return }
        out.size = content.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: content.size).fill()
        }
        content.draw(in: NSRect(origin: .zero, size: content.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        drawCaret(in: window)
        NSGraphicsContext.restoreGraphicsState()
        try? out.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// The caret, which a cached display doesn't draw (it blinks on its own), where the text view
    /// with the keys puts it: pictures of the page show where typing goes.
    static func drawCaret(in window: NSWindow) {
        guard let view = window.firstResponder as? NSTextView, view.isEditable, !view.isHiddenOrHasHiddenAncestor,
              view.selectedRange().length == 0 else { return }
        let screen = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
        guard screen.height > 0 else { return }
        let rect = window.convertFromScreen(screen)
        view.insertionPointColor.setFill()
        NSRect(x: rect.minX, y: rect.minY, width: 2, height: rect.height).fill()
    }
}

extension Snapshot {
    /// The torn-off activity window, in window points (y up): where its title bar ends (the content
    /// layout rect's top), its close button, and its first line (the "Activity" heading) and first row.
    @MainActor static func activityWindowGeometry() -> [String: Any] {
        guard let window = activityWindow, let vc = window.contentViewController as? ActivityViewController else { return [:] }
        window.contentView?.layoutSubtreeIfNeeded()
        func box(_ r: NSRect) -> [Double] { [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)] }
        let close = window.standardWindowButton(.closeButton).map { $0.convert($0.bounds, to: nil) } ?? .zero
        let title = vc.titleLabel.convert(vc.titleLabel.bounds, to: nil)
        let firstRow = vc.table.numberOfRows > 0 ? vc.table.convert(vc.table.rect(ofRow: 0), to: nil) : .zero
        return ["title_bar_bottom": Double(window.contentLayoutRect.maxY), "close": box(close), "first_line": box(title),
                "first_row": box(firstRow), "first_line_text": vc.titleLabel.stringValue, "visible": window.isVisible]
    }

    /// The ⌘K bar: whether it's showing, its rows and its measures.
    static func commandBar() -> [String: Any] {
        guard let bar = CommandBarPanel.current, bar.isVisible else { return ["open": false] }
        let sections: [String] = bar.rows.compactMap { if case .header(let title) = $0 { title } else { nil } }
        let folders: [String] = bar.rows.compactMap { if case .folder(let title) = $0 { title } else { nil } }
        return ["open": true, "rows": bar.shown.count, "height": bar.card.frame.height, "width": bar.card.frame.width,
                "chosen": bar.chosen, "scrim": bar.scrim?.isVisible ?? false,
                "row_height": bar.table.rowHeight, "sections": sections, "folders": folders,
                "fits": bar.fits, "drill": bar.drill ?? "", "ids": bar.shown.map(\.id),
                "labels": bar.shown.map { bar.parts($0).text }, "scrolls": bar.table.frame.height > bar.scroll.frame.height + 2]
    }
}

extension Snapshot {
    /// The sidebar as it looks: the titles of the cells whose middles are in view, top to bottom
    /// (where the cells really are, not where the outline says their rows go), and the rows whose
    /// middles are in view that no cell there shows (the outline didn't draw them).
    static func sidebarInView(_ outline: NSOutlineView) -> (drawn: [String], undrawn: [String]) {
        guard let clip = outline.enclosingScrollView?.contentView else { return ([], []) }
        let visible = outline.convert(clip.documentVisibleRect, from: clip)
        func cells(in view: NSView) -> [SidebarCell] { view.subviews.flatMap { ($0 as? SidebarCell).map { [$0] } ?? cells(in: $0) } }
        let drawn = cells(in: outline)
            .filter { !$0.isHiddenOrHasHiddenAncestor && $0.alphaValue > 0.01 && $0.node != nil }
            .map { (cell: $0, frame: $0.convert($0.bounds, to: outline)) }
            .filter { visible.contains(NSPoint(x: visible.midX, y: $0.frame.midY)) }
            .sorted { $0.frame.midY < $1.frame.midY }
            .compactMap { $0.cell.node?.title }
        let undrawn = (0..<outline.numberOfRows).compactMap { row -> String? in
            guard visible.contains(NSPoint(x: visible.midX, y: outline.rect(ofRow: row).midY)), let node = outline.item(atRow: row) as? SidebarNode else { return nil }
            return drawn.contains(node.title) ? nil : node.title
        }
        return (drawn, undrawn)
    }

    /// The list's to-dos in view (their middles inside it) as drawn, top to bottom, and any in view
    /// it didn't draw where its row is (no cell, a hidden or faded one, or one left somewhere else).
    /// Read before anything asks the table to make views (the report's rows do), which would draw them.
    static func tasksInView(_ list: TaskListViewController) -> (drawn: [String], undrawn: [String], rows: [String]) {
        let table = list.table
        guard let clip = table.enclosingScrollView?.contentView else { return ([], [], []) }
        let visible = table.convert(clip.documentVisibleRect, from: clip)
        func cells(in view: NSView) -> [TaskCell] { view.subviews.flatMap { ($0 as? TaskCell).map { [$0] } ?? cells(in: $0) } }
        func shows(_ cell: TaskCell) -> Bool {
            var view: NSView? = cell
            while let v = view, v !== table { if v.isHidden || v.alphaValue < 0.99 { return false }; view = v.superview }
            return cell.record != nil
        }
        let drawn = cells(in: table).filter(shows)
            .map { (cell: $0, frame: $0.convert($0.bounds, to: table)) }
            .filter { visible.contains(NSPoint(x: visible.midX, y: $0.frame.midY)) }
            .sorted { $0.frame.midY < $1.frame.midY }
            .compactMap { $0.cell.record?.title }
        let inView = list.rows.indices.filter { row in
            row < table.numberOfRows && !table.hiddenRowIndexes.contains(row) && visible.contains(NSPoint(x: visible.midX, y: table.rect(ofRow: row).midY))
        }
        let undrawn = inView.compactMap { row -> String? in
            guard case .task(let t) = list.rows[row] else { return nil }
            guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TaskCell, shows(cell), cell.record?.id == t.id,
                  abs(cell.convert(cell.bounds, to: table).midY - table.rect(ofRow: row).midY) < 1 else { return t.title }
            return nil
        }
        let rows = inView.compactMap { row -> String? in if case .task(let t) = list.rows[row] { t.title } else { nil } }
        return (drawn, undrawn, rows)
    }

    /// The detail page: whether it's showing, what it draws in order (and after
    /// More of the report, kept apart from the main one (one literal that size is too much for the type checker).
    static func editingReport(_ controller: MainWindowController) -> String {
        guard let editor = controller.window?.firstResponder as? NSTextView, let field = editor.delegate as? NSTextField else { return "" }
        if field === controller.tasks.titleLabel { return "list title" }
        if field.superview is SidebarCell { return "sidebar" }
        return "other"
    }

    static func more(_ controller: MainWindowController) -> [String: Any] {
        [
            // Every list's whole title in the store (the sidebar's rows show only the top level).
            "list_titles": ((try? controller.model.store.lists()) ?? []).map(\.title).sorted(),
            // What has the keys: the list's title, a sidebar row's name, or something else.
            "editing": editingReport(controller),
            "header_heights": headerHeights(controller),
            // The font setting as the palette reads it ("theme" or a font).
            "font_choice": controller.model.palette.appearance.fontChoice,
            "toolbar": controller.window?.toolbar?.items.map(\.itemIdentifier.rawValue) ?? [],
            // What the toolbar shows (the rest is in its » menu), and the sidebar's width.
            "toolbar_visible": controller.window?.toolbar?.visibleItems?.map(\.itemIdentifier.rawValue) ?? [],
            "sidebar_width": Double(controller.sidebar.view.frame.width),
            // The sidebar's rows in view (their middles inside it) as drawn, and any in view it didn't draw.
            "sidebar_in_view": sidebarInView(controller.sidebar.outline).drawn,
            "sidebar_undrawn": sidebarInView(controller.sidebar.outline).undrawn,
            "window_width": Double(controller.window?.frame.width ?? 0),
            "add_ink_left": inkLeft(controller.tasks.addField),
            // The add field's link card: the address it's for and its frame ("" and []: none).
            "add_link_card": controller.tasks.linkCard.isHidden ? "" : controller.tasks.linkCard.address ?? "",
            "add_link_card_frame": controller.tasks.linkCard.isHidden ? [] : [Double(controller.tasks.linkCard.frame.height)],
            // Whether rows can be dragged to reorder here.
            "can_reorder": controller.tasks.canReorder,
            // The list's header in the window's top row: whether a click there reaches it (not the
            // toolbar), and whether it's level with the toolbar's controls.
            "full_screen": controller.window?.styleMask.contains(.fullScreen) == true,
            "below_toolbar": Double(controller.tasks.view.safeAreaInsets.top),
            "header_clicks": headerClicks(controller),
            "detail_width": Double(controller.detail.view.frame.width),
            // The list's header row and the detail's checkbox: each one's centre, down from the window's top.
            "header_centers": headerCenters(controller),
            // How far below the window's top edge the list's title starts.
            "list_title_top": Double((controller.window?.contentView?.bounds.height ?? 0)
                - controller.tasks.titleLabel.convert(controller.tasks.titleLabel.bounds, to: nil).maxY),
            // Back and forward end inside the sidebar (not over the list's title).
            "nav_in_sidebar": controller.sidebarItem.isCollapsed ? false
                : controller.forwardButton.convert(controller.forwardButton.bounds, to: nil).maxX <= controller.sidebar.view.convert(controller.sidebar.view.bounds, to: nil).maxX,
            // Back and forward are in the toolbar (not its » menu): in a window, on its row.
            "nav_shown": controller.forwardButton.window != nil && controller.backButton.window != nil,
            // The add field's chips (✓ when set) and what's left typed.
            "add_chips": controller.tasks.drawnChips.map { let l = controller.tasks.chipLabel($0); return (l.set ? "✓" : "") + l.title },
            "add_field": controller.tasks.addField.stringValue,
            // Each chip as drawn: its words, whether it's offered (dashed) or chosen (filled), and
            // for a chosen one how its words stand out from its fill (WCAG contrast ratio).
            "add_chip_looks": controller.tasks.chipBar.arrangedSubviews.compactMap { $0 as? AddChipButton }.map { b -> [String: Any] in
                let ink = b.contentTintColor ?? .black
                let fill = b.layer?.backgroundColor.flatMap(NSColor.init(cgColor:)) ?? .clear
                return ["title": b.attributedTitle.string.trimmingCharacters(in: .whitespaces), "dashed": b.dashed != nil,
                        "filled": fill.alphaComponent > 0.5, "contrast": fill.alphaComponent > 0.5 ? Self.contrast(ink, fill) : 0]
            },
            // The … menu (empty: no … button).
            "add_menu": controller.tasks.chipBar.arrangedSubviews.contains { $0.accessibilityIdentifier() == "add-more" }
                ? controller.tasks.addMenu.map(controller.tasks.menuTitle) : [],
            "sidebar_hover": sidebarHover(controller),
            "menu_rings": Snapshot.menuRings,
            // The activity list: open, torn off into a window of its own, the rows it draws, and the bell.
            "activity": [
                "shown": controller.activityPopover.isShown, "detached": controller.activityPopover.isDetached,
                "rows": (controller.activityPopover.contentViewController as? ActivityViewController)?.table.numberOfRows ?? 0,
                "bell": controller.activityButton.identifier?.rawValue ?? "",
                "detaches": controller.popoverShouldDetach(controller.activityPopover), "others_detach": controller.popoverShouldDetach(NSPopover()),
            ] as [String: Any],
            "report_menu": Snapshot.reportMenu,
            "activity_rows_seen": Snapshot.activityRows,
            "activity_window": activityWindowGeometry(),
            // The open popover's heading: how far its top is below the popover's top (12 in the design).
            "activity_popover_title_top": (controller.activityPopover.contentViewController as? ActivityViewController).map { vc -> Double in
                let label = vc.titleLabel.convert(vc.titleLabel.bounds, to: vc.view)
                return Double(vc.view.isFlipped ? label.minY : vc.view.bounds.maxY - label.maxY)
            } ?? -1,
            "quick_capture": Snapshot.quickCapture,
            "quick_capture_open_after": Snapshot.quickCaptureOpenAfter.map { $0 as Any } ?? NSNull(),
            "comment_menus": Snapshot.commentMenus,
            "menus": Snapshot.menus,
            // Settings ▸ Blocked people as the store has them, and as Settings draws them.
            "blocks": BlockedPeople.rows(controller.model.store).map { ["name": $0.name, "email": $0.email ?? ""] },
            "blocked_people_drawn": SettingsWindowController.shared.map { SnapshotDialogs.textFields(in: $0.account.blockedStack).map(\.stringValue) } ?? [],
            // Links clicked in comments (recorded, not opened).
            "comment_links_clicked": CommentTextField.clicked,
            "sidebar_menu": Snapshot.sidebarMenu,
            "confirmed": Prompt.automatedAsked,
            "title_ink": Snapshot.titleInk,
            // What each list window's sync status says ("" when it's gone).
            "sync_statuses": NSApp.windows.compactMap { ($0.windowController as? MainWindowController)?.statusIcon.text },
            "sync_icon": ["text": controller.statusIcon.text, "symbol": controller.statusIcon.symbol,
                          "tooltip": controller.statusIcon.toolTip ?? "", "visible": controller.statusIcon.alphaValue > 0.5,
                          // No glass button around it.
                          "bordered": controller.window?.toolbar?.items.first { $0.view === controller.statusIcon }?.isBordered ?? false] as [String: Any],
            // What Copy Link left on mac-check's own pasteboard, and the toast showing.
            "pasteboard": [
                "string": TaskLinks.pasteboard.string(forType: .string) ?? "",
                "url": TaskLinks.pasteboard.string(forType: .URL) ?? "",
                "url_name": TaskLinks.pasteboard.string(forType: TaskLinks.urlName) ?? "",
            ],
            "toast": controller.toast.isHidden ? "" : controller.toast.toast?.message ?? "",
            "ids": Dictionary(((try? controller.model.store.fetchAll(TaskRecord.self)) ?? []).map { ($0.title, $0.id) }, uniquingKeysWith: { a, _ in a }),
        ]
    }

    /// Where a field's text starts as drawn, in points from its left edge: the first column of
    /// its picture with ink in it (the field draws no background; focused, its editor is in it).
    static func inkLeft(_ field: NSView) -> Double {
        field.layoutSubtreeIfNeeded()
        guard let rep = field.bitmapImageRepForCachingDisplay(in: field.bounds) else { return -1 }
        field.cacheDisplay(in: field.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / max(field.bounds.width, 1)
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.4 {
                return Double((CGFloat(x) / scale * 10).rounded() / 10)
            }
        }
        return -1
    }

    /// Where the detail title's letters are drawn, in the header's coordinates (y down from its
    /// top), at 2×: its left edge, and each line's top and bottom of ink. Letters only: dark,
    /// unsaturated pixels (not the selection's tint or the insertion point's colour). The
    /// header is drawn as the window would, the field editor and all while editing.
    static func titleInk(_ detail: TaskDetailViewController) -> [String: Any] {
        let header = detail.header, field = detail.titleField
        // The field's height as it stands, before this lays anything out (a height still waiting
        // for a layout would be drawn for a frame).
        let fieldNow = Double(field.frame.height)
        // While editing: the top of what the field shows of its editor (more than 0: scrolled, its first line cut off).
        let editorScrolled = (field.currentEditor() as? NSTextView).map { Double($0.visibleRect.minY) }
        header.layoutSubtreeIfNeeded()
        let bounds = header.bounds
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return [:] }
        rep.size = bounds.size
        header.cacheDisplay(in: bounds, to: rep)
        let area = header.convert(field.bounds, from: field).insetBy(dx: 0, dy: -6)
        let flipped = header.isFlipped
        // The field's columns, its rows and a little more (in pixels, y down).
        let x0 = max(0, Int(area.minX * 2)), x1 = min(rep.pixelsWide, Int(area.maxX * 2))
        let top = flipped ? area.minY : bounds.height - area.maxY
        let y0 = max(0, Int(top * 2)), y1 = min(rep.pixelsHigh, Int((top + area.height) * 2))
        var rows: [Int] = [], left = Int.max
        for y in y0..<y1 {
            var inked = false
            for x in x0..<x1 {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let hi = max(c.redComponent, c.greenComponent, c.blueComponent), lo = min(c.redComponent, c.greenComponent, c.blueComponent)
                if c.alphaComponent > 0.5, hi < 0.45, hi - lo < 0.12 { inked = true; left = min(left, x) }
            }
            if inked { rows.append(y) }
        }
        // Rows of ink one after another are a line's letters.
        var lines: [[Double]] = []
        for y in rows {
            if let last = lines.last, Int(last[1] * 2) >= y - 1 { lines[lines.count - 1][1] = Double(y + 1) / 2 } else { lines.append([Double(y) / 2, Double(y + 1) / 2]) }
        }
        return ["editing": field.currentEditor() != nil, "left": left == Int.max ? -1 : Double(left) / 2, "lines": lines,
                "header": Double(header.frame.height), "height": Double(detail.titleHeight.constant), "field_now": fieldNow,
                "editor_top": editorScrolled ?? 0,
                "field": [Double(area.minX), Double(top + 6), Double(area.width), Double(area.height - 12)]]
    }

    /// A view drawn at 2× into a PNG.
    /// The capture panel: its preview, buttons (the default and the cancel one) and the list.
    static func quickCaptureReport(_ panel: QuickCapturePanel) -> [String: Any] {
        ["site": panel.previewRow.isHidden ? "" : panel.site.stringValue, "description": panel.about.stringValue,
         "picture": panel.picture.image.map { "\($0.size.width)x\($0.size.height)" } ?? "",
         "default_button": panel.addButton.title, "default_key": panel.addButton.keyEquivalent == "\r",
         "cancel_button": panel.cancelButton.title, "cancel_key": panel.cancelButton.keyEquivalent == "\u{1b}",
         "list": panel.lists.titleOfSelectedItem ?? "",
         "hints": SnapshotDialogs.textFields(in: panel.contentView ?? NSView()).map(\.stringValue).filter { $0.contains("esc") || $0.contains("↩") }]
    }

    static func shot(_ view: NSView, to path: String) {
        view.layoutSubtreeIfNeeded()
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// The list's Share, ⋯ and first avatar: their heights as drawn (all 32; 0 when not shown).
    static func headerHeights(_ controller: MainWindowController) -> [String: Double] {
        headerHeightsOf(controller)
    }

    /// For each of the list's header controls: does a click at its middle land on it (the window's
    /// own hit-testing, from the frame view, as a real click would), and is it in the toolbar's row.
    /// Chooses an item of the list's ⋯ menu by its titles (a submenu's: ["Group By", "Tag"]), as
    /// NSMenu does: validation, then the action to its target. False when there's no such item.
    @discardableResult
    static func chooseFromListMenu(_ controller: MainWindowController, path: [String]) -> Bool {
        let tasks = controller.tasks
        guard !tasks.menuButton.isHidden else { return false }
        var items = tasks.openingListMenu().items, chosen: NSMenuItem?
        for name in path {
            chosen = items.first { $0.title == name }
            items = chosen?.submenu?.items ?? []
        }
        guard let chosen, let action = chosen.action else { return false }
        if let target = chosen.target as? NSMenuItemValidation, !target.validateMenuItem(chosen) { return false }
        return NSApp.sendAction(action, to: chosen.target, from: chosen)
    }

    static func headerClicks(_ controller: MainWindowController) -> [String: [String: Bool]] {
        let tasks = controller.tasks
        guard let window = controller.window, let frame = window.contentView?.superview else { return [:] }
        let toolbarBottom = window.contentLayoutRect.maxY
        var out: [String: [String: Bool]] = [:]
        for (name, view) in [("title", tasks.titleLabel as NSView), ("more", tasks.menuButton), ("share", tasks.shareButton)] where !view.isHidden {
            let mid = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            let hit = frame.hitTest(frame.convert(mid, from: nil))
            out[name] = ["reaches": hit.map { $0 === view || $0.isDescendant(of: view) } ?? false,
                         "in_top_row": mid.y > toolbarBottom]
        }
        return out
    }

    static func headerCenters(_ controller: MainWindowController) -> [String: Double] {
        guard let height = controller.window?.contentView?.bounds.height else { return [:] }
        let tasks = controller.tasks, check = controller.detail.check
        var out: [String: Double] = [:]
        for (name, view) in [("title", tasks.titleLabel as NSView), ("more", tasks.menuButton), ("share", tasks.shareButton),
                             ("people", tasks.people), ("checkbox", check)] where !view.isHidden && view.window != nil && !view.isHiddenOrHasHiddenAncestor {
            out[name] = Double(height - view.convert(view.bounds, to: nil).midY)
        }
        return out
    }

    static func headerHeightsOf(_ controller: MainWindowController) -> [String: Double] {
        let tasks = controller.tasks
        let chat = tasks.floating
        return ["share": tasks.shareButton.isHidden ? 0 : Double(tasks.shareButton.frame.height),
                "more": tasks.menuButton.isHidden ? 0 : Double(tasks.menuButton.frame.height),
                "chat": chat.isHidden || chat.button.isHidden ? 0 : Double(chat.button.frame.height)]
    }

    /// Sidebar rows with their + showing: whether a shared mark shows, and whether it's clear of the +.
    static func sidebarHover(_ controller: MainWindowController) -> [String: [String: Bool]] {
        let outline = controller.sidebar.outline
        var out: [String: [String: Bool]] = [:]
        for row in 0..<outline.numberOfRows {
            guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell,
                  let node = cell.node, !cell.addButton.isHidden else { continue }
            cell.layoutSubtreeIfNeeded()
            let clear = cell.sharedMark.isHidden || !cell.sharedMark.frame.intersects(cell.addButton.frame)
            out[node.title] = ["shared": !cell.sharedMark.isHidden, "clear": clear]
        }
        return out
    }

    /// Whether each subtask row on the page (the untitled one on the empty last line too) is drawn
    /// whole, as the page's text view draws itself: ink 1.5 inside its left edge and 1.5 under its
    /// top, on its middle lines. [left, top] per row; a row cut off, or not drawn, has no ink there.
    static func rowInk(_ page: PageEditor) -> [[Bool]] {
        let view = page.textView
        guard let layout = view.layoutManager as? PageLayoutManager, view.bounds.width > 0, view.bounds.height > 0 else { return [] }
        var boxes: [NSRect] = []
        // The lines with a newline or words (the empty last line is measured on its own below).
        for p in page.paragraphs() where p.info?.kind == .subtask && (p.range.length > 0 || p.enclosing.length > 0) {
            if let box = layout.subtaskRowBox(range: p.range, enclosing: p.enclosing) { boxes.append(box) }
        }
        let text = page.storage.string as NSString
        if let last = page.lastLineInfo, last.kind == .subtask, text.length == 0 || text.hasSuffix("\n") {
            let end = NSRange(location: text.length, length: 0)
            if let box = layout.subtaskRowBox(range: end, enclosing: end, font: page.font(last)) { boxes.append(box) }
        }
        return ink(view, boxes.map { NSPoint(x: PageEmbedDrawing.markCentre, y: PageLayoutManager.subtaskMarkY($0)) })
    }

    /// The same for the subtasks after the page (not placed on it): each row as drawn, `rowOut`
    /// past its cell on each side, 1 in from its top and bottom.
    static func leftoverRowInk(_ page: PageEditor) -> [[Bool]] {
        let view = page.leftovers
        guard page.isLeftoverShown, let layout = view.layoutManager as? PageLayoutManager else { return [] }
        let boxes = page.paragraphs(page.leftoverStorage).filter { $0.info?.kind == .subtask }.compactMap { layout.subtaskRowBox(range: $0.range, enclosing: $0.enclosing) }
        return ink(view, boxes.map { NSPoint(x: PageEmbedDrawing.markCentre, y: PageLayoutManager.subtaskMarkY($0)) })
    }

    /// The tops of the subtask rows on the page and after it (window coordinates, top down): one
    /// spacing for rows typed in and rows added elsewhere.
    static func rowTops(_ page: PageEditor) -> [Double] {
        var out: [Double] = []
        for (view, storage) in [(page.textView, page.storage), (page.leftovers, page.leftoverStorage)] where !view.isHidden {
            guard let layout = view.layoutManager as? PageLayoutManager else { continue }
            for p in page.paragraphs(storage) where p.info?.kind == .subtask && p.range.length > 0 {
                guard let box = layout.subtaskRowBox(range: p.range, enclosing: p.enclosing) else { continue }
                let o = view.textContainerOrigin
                let r = view.convert(box.offsetBy(dx: o.x, dy: o.y), to: page)
                out.append(Double(page.isFlipped ? r.minY : page.bounds.height - r.maxY))
            }
        }
        return out
    }

    /// Whether `view`, drawn into a bitmap, has ink at each point (a subtask's box, drawn whole:
    /// its centre and 6 in from its left and top; points in its container's coordinates).
    static func ink(_ view: NSTextView, _ points: [NSPoint]) -> [[Bool]] {
        guard !points.isEmpty, view.bounds.width > 0, view.bounds.height > 0, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return [] }
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        func inked(_ p: NSPoint) -> Bool {
            // The view is flipped (y down), as the bitmap's rows are.
            let x = Int(p.x * scale), y = Int(p.y * scale)
            guard x >= 0, y >= 0, x < rep.pixelsWide, y < rep.pixelsHigh else { return false }
            return (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5
        }
        let origin = view.textContainerOrigin
        return points.map { c in
            let p = NSPoint(x: c.x + origin.x, y: c.y + origin.y)
            return [inked(NSPoint(x: p.x - 6, y: p.y)), inked(NSPoint(x: p.x, y: p.y - 6))]
        }
    }

    /// the text), whether the placeholder shows, and the page's text as stored.
    static func page(_ controller: MainWindowController) -> [String: Any] {
        guard let page = controller.detail.pageEditor, !page.isHiddenOrHasHiddenAncestor else { return ["open": false] }
        let stored = ((try? controller.model.store.page(forTask: page.taskID)) ?? nil)
        return ["open": true, "blocks": page.lines(of: page.textView), "leftovers": page.isLeftoverShown ? page.lines(of: page.leftovers) : [],
                "row_ink": rowInk(page), "leftover_row_ink": leftoverRowInk(page), "row_tops": rowTops(page),
                "end": page.isEndShown, "selected": page.selectedTitle ?? "", "slash_menu": page.slashMenuShown, "placeholder": !page.placeholder.isHidden, "text": page.storage.string,
                // How far the hint's middle is from the caret's (on screen), when both show: the hint is on the caret's line.
                "hint_caret_dy": { () -> Double? in
                    let view: NSTextView = page.window?.firstResponder === page.endView ? page.endView : page.textView
                    guard !page.placeholder.isHidden, let window = page.window, window.firstResponder === view else { return nil }
                    let caret = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
                    let hint = window.convertToScreen(page.placeholder.convert(page.placeholder.bounds, to: nil))
                    return Double(hint.midY - caret.midY)
                }() as Any,
                // What the empty last line shows (a line made something, nothing typed on it yet).
                "empty_mark": PageEditor.emptyLineMark(page.lastLineInfo).map { "\($0)" } ?? "", "exists": stored != nil, "stored": stored?.plainText ?? "",
                // The caret's top on screen (points, y up), in whichever of the page's views has it: how far Return moves it.
                "caret_y": { () -> Double? in
                    let view: NSTextView = page.window?.firstResponder === page.endView ? page.endView : page.textView
                    guard page.window?.firstResponder === view else { return nil }
                    return Double(view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil).maxY)
                }() as Any,
                // Where the caret is, if the page's text has it: whether it's in view in the detail's scroll.
                "caret_in_view": { () -> Bool? in
                    let view: NSTextView = page.window?.firstResponder === page.endView ? page.endView : page.textView
                    guard page.window?.firstResponder === view, let scroll = view.enclosingScrollView else { return nil }
                    var rect = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
                    rect = view.window?.convertFromScreen(rect) ?? rect
                    let inClip = scroll.contentView.convert(rect, from: nil)
                    return scroll.contentView.bounds.insetBy(dx: -1, dy: -1).contains(inClip)
                }() as Any,
                // The links drawn in the page's text (what a click opens).
                "links": { var out: [String] = []
                    page.textView.textStorage?.enumerateAttribute(.link, in: NSRange(location: 0, length: page.textView.textStorage?.length ?? 0)) { v, _, _ in
                        if let url = v as? URL { out.append(url.absoluteString) } }
                    return out }(),
                "stored_kinds": stored?.blocks.map { $0.kind.rawValue + ($0.style.map { "." + $0.rawValue } ?? "") } ?? [],
                "chips": controller.detail.chipsRow.isHidden ? [] : [controller.detail.whenChip.text, controller.detail.whoChip.text],
                "quick_look": quickLook(),
                "page_writing": controller.detail.pageEditor.map { [$0.textView, $0.endView].contains(controller.window?.firstResponder) } ?? false,
                // Files and web pages drawn as tiles (as on the iPhone): whether each one's picture is in.
                "tiles": page.tileReport,
                "tile_layout": page.tileLayout,
                "hovered": page.hoveredTitle,
                "format_bar": ["shown": page.formatBar.isShown, "on": page.formatBar.marksOn, "options": page.formatBar.options, "tip": page.formatBar.tipShown],
                // A file item's own file, above the page ("": none shown).
                "own_file": controller.detail.itemPreview.isHidden || controller.detail.task?.kind == .link ? "" : controller.detail.itemPreview.toolTip ?? "",
                // Each stored mark with the words it covers: "bold:Grout".
                "marks": (stored?.blocks ?? []).flatMap { b in
                    (b.marks ?? []).map { m in m.name.rawValue + ":" + String(String.UnicodeScalarView((b.text ?? "").unicodeScalars.dropFirst(m.start).prefix(m.end - m.start))) }
                }]
    }

    /// A click at a point in the window, on whatever is there.
    static func click(_ spot: NSPoint, in window: NSWindow) async {
        let events = [NSEvent.EventType.leftMouseDown, .leftMouseUp].compactMap {
            NSEvent.mouseEvent(with: $0, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        // Through the app's queue: a table takes the clicks on its rows' text only while a mouse down is the
        // app's current event. Then to what's there, as in the key window (a check's never is, and in another
        // the first click only brings it forward). The up is waiting: a table follows the mouse until it comes.
        guard events.count == 2 else { return }
        // An up nothing followed goes to the view that had the down, as a window sends it.
        let under = window.contentView?.superview?.hitTest(spot)
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { event in
            if event.type == .leftMouseUp { under?.mouseUp(with: event); return nil }
            NSApp.postEvent(events[1], atStart: true)
            under?.mouseDown(with: event)
            return nil
        }
        NSApp.postEvent(events[0], atStart: false)
        try? await Task.sleep(for: .milliseconds(300))
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    /// The Quick Look panel: nil when it isn't showing, else the names of what it shows
    /// (the item it draws, then its data source's, whoever controls it: [] is "No items selected").
    static func quickLook() -> [String: Any]? {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else { return nil }
        let items = panel.dataSource.map { source in
            (0..<source.numberOfPreviewItems(in: panel)).compactMap { source.previewPanel(panel, previewItemAt: $0)?.previewItemURL?.lastPathComponent }
        } ?? []
        return ["showing": panel.currentPreviewItem?.previewItemURL?.lastPathComponent ?? "", "items": items,
                "controller": panel.currentController.map { String(describing: type(of: $0)) } ?? ""]
    }
}

extension Snapshot {
    /// The When popover: showing, its size, the month's due and today days, Repeat to-do's and Remind me's values.
    static func duePopover() -> [String: Any] {
        guard let popover = DueDatePopover.shown, popover.isShown, let due = popover.contentViewController as? DueDatePopover else { return ["open": false] }
        let days = due.month.days.filter { !$0.isHidden }
        // Custom…'s editor, in the repeat card's coordinates: whether "Every" shows whole, and where the
        // weekday circles start and end against the labels' column and the card's right.
        var custom: [String: Any] = ["shown": !due.repeatEditor.isHidden]
        if !due.repeatEditor.isHidden, let card = due.repeatEditor.superview?.superview {
            due.view.layoutSubtreeIfNeeded()
            let label = due.everyLabel.convert(due.everyLabel.bounds, to: card)
            let first = due.dayButtons[0].convert(due.dayButtons[0].bounds, to: card)
            let last = due.dayButtons[6].convert(due.dayButtons[6].bounds, to: card)
            let unit = due.unitMenu.convert(due.unitMenu.bounds, to: card)
            custom.merge(["every_whole": due.everyLabel.frame.width + 0.5 >= due.everyLabel.intrinsicContentSize.width,
                          "label_left": label.minX, "days_left": first.minX, "days_right": last.maxX, "unit_right": unit.maxX,
                          "card_width": card.bounds.width, "unit_bordered": due.unitMenu.isBordered]) { $1 }
        }
        return ["open": true, "custom": custom, "width": due.view.frame.width, "height": due.view.frame.height,
                "due_days": days.filter(\.isDue).map(\.day), "today_days": days.filter(\.isToday).map(\.day),
                "days": days.count, "repeat": due.repeatValue,
                "counts_from": due.fromLine.isHidden ? "" : due.fromMenu.accessibilityValue() as? String ?? "", "remind": due.remindRow.value,
                "remind_note": due.zoneLine.isHidden ? "" : due.zoneNote.stringValue]
    }
}
#endif
