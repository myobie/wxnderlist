import AppKit
import WxCore

extension Notification.Name {
    /// The store changed (local edit, live update, or walk). Views reload.
    static let storeDidChange = Notification.Name("WxStoreDidChange")
    /// Only the writing on to-dos' pages, or sync's own notes, changed (`StoreChange`): nothing but the open
    /// page, History and the checks' waiting listens. Any other change posts `storeDidChange` instead.
    static let pagesDidChange = Notification.Name("WxPagesDidChange")
    /// A to-do was ticked or unticked before its write (AppModel.pendingCompletions).
    static let pendingCompletionsDidChange = Notification.Name("WxPendingCompletionsDidChange")
    /// The sidebar selection changed.
    static let selectionDidChange = Notification.Name("WxSelectionDidChange")
    /// The selected to-do(s) changed.
    static let taskSelectionDidChange = Notification.Name("WxTaskSelectionDidChange")
    static let syncStatusDidChange = Notification.Name("WxSyncStatusDidChange")
}

/// What the middle pane shows.
nonisolated enum Selection: Equatable, Sendable {
    case list(String)
    case smart(Store.SmartList)
    case search(String)
    /// A shared folder you're invited to and haven't answered (its folder membership's id):
    /// the window asks Accept or Decline, as for a list.
    case folderInvitation(String)
}

/// The app's one model: the engine, the store, and what's selected. Edits go
/// through `perform`, which runs them on the engine and asks for a sync soon.
final class AppModel {
    let account: Account
    /// What the account's server says about signing in (nil until Settings ▸ Account asked).
    var signInOptions: SignInOptions?
    let store: Store
    let engine: SyncEngine
    let transport: SocketTransport
    let coordinator: SyncCoordinator
    private var observer: StoreObserver?
    /// What the next post says changed (nil: none is on its way).
    private var changeToPost: StoreChange?
    /// The palette drawn with until the store changes (see `palette`).
    var paletteCache: Palette?
    /// Agents' statuses said to VoiceOver, once per change on each to-do.
    var agentAnnouncements = AgentAnnouncements()
    var systemAppearanceObserver: NSKeyValueObservation?

    private(set) var syncStatus: SyncCoordinator.Status = .syncing

    /// The filter pill chosen above a list or Today (session state, reset when the view changes).
    var itemFilter: ItemFilter = .all {
        didSet { if itemFilter != oldValue { NotificationCenter.default.post(name: .storeDidChange, object: self) } }
    }

    /// The open view, where it keeps what it's grouped by; nil in a search.
    var groupedView: GroupedView? {
        switch selection {
        case .list(let id)?: .list(id)
        case .smart(let kind)?: .smart(kind)
        default: nil
        }
    }

    /// Group by, as picked for the open view (saved for you, on every device and in every window);
    /// nil is the view's standard (Grouping.standard).
    var chosenGrouping: Grouping? { groupedView.flatMap { (try? store.chosenGrouping($0)) ?? nil } }

    /// The smart list open, for Grouping's choices (nil in a list).
    var groupingSmart: Store.SmartList? { groupedView?.smart }

    /// What the open view offers to group by (none in a search, or Completed).
    var groupingChoices: [Grouping] { groupedView == nil ? [] : Grouping.choices(smart: groupingSmart) }

    /// What the open view is grouped by.
    var grouping: Grouping {
        guard groupedView != nil else { return .ungrouped }
        return Grouping.applied(chosenGrouping, smart: groupingSmart, overdue: groupingOverdue)
    }

    /// Today groups by date while something in it is overdue (Grouping.standard).
    var groupingOverdue: Bool { groupingSmart == .today && Grouping.overdue((try? store.smartList(.today)) ?? []) }

    /// The Agents smart list's switcher: my agents' to-dos or everyone's (session state).
    var agentsScope: AgentsList.Scope = .mine {
        didSet { if agentsScope != oldValue { NotificationCenter.default.post(name: .storeDidChange, object: self) } }
    }

    /// Where you've been in this window (session state): back and forward.
    struct Place: Equatable {
        let selection: Selection
        let taskIDs: [String]
    }
    private(set) var backStack: [Place] = []
    private(set) var forwardStack: [Place] = []
    private var navigating = false
    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    /// Back: the place before this one (its list and selected item).
    func goBack() { travel(back: true) }
    func goForward() { travel(back: false) }

    private func travel(back: Bool) {
        // Places whose list is gone are skipped.
        while let place = back ? backStack.popLast() : forwardStack.popLast() {
            if case .list(let id) = place.selection, list(id) == nil { continue }
            if let here = selection {
                let current = Place(selection: here, taskIDs: selectedTaskIDs)
                if back { forwardStack.append(current) } else { backStack.append(current) }
            }
            navigating = true
            selection = place.selection
            selectedTaskIDs = place.taskIDs.filter { task($0) != nil }
            navigating = false
            NotificationCenter.default.post(name: .selectionDidChange, object: self)
            return
        }
    }

    /// A new account, just signed up: the first selection is where its to-dos are (the Welcome
    /// list; StartingPlace, as the web does), once its lists arrive. Session state: picking
    /// anything yourself ends it, and so does the first place it settles on.
    var startsNewAccount = false
    /// The selection is being set by repairSelection (not by the person).
    private var repairing = false

    var selection: Selection? {
        didSet {
            guard selection != oldValue else { return }
            if !repairing { startsNewAccount = false }
            if !navigating, let old = oldValue {
                backStack.append(Place(selection: old, taskIDs: selectedTaskIDs))
                if backStack.count > 100 { backStack.removeFirst() }
                forwardStack = []
            }
            if case .search = selection {} else { lastNonSearchSelection = selection }
            // Reopen where you were next time.
            switch selection {
            case .list(let id)?:
                UserDefaults.standard.set("list:" + id, forKey: "lastSelection")
                CommandBarPanel.opened(list: id)
            case .smart(let kind)?: UserDefaults.standard.set("smart:" + kind.rawValue, forKey: "lastSelection")
            default: break
            }
            selectedTaskIDs = []
            itemFilter = .all
            tellPresence()
            NotificationCenter.default.post(name: .selectionDidChange, object: self)
        }
    }
    private(set) var lastNonSearchSelection: Selection?

    var selectedTaskIDs: [String] = [] {
        didSet {
            guard selectedTaskIDs != oldValue else { return }
            NotificationCenter.default.post(name: .taskSelectionDidChange, object: self)
            tellPresence()
        }
    }

    /// Presence (ephemeral): who else has the open list open, and which item.
    var presence: ListPresence!
    var present: [ListPresence.Person] = [] {
        didSet {
            guard present != oldValue else { return }
            let listID: String? = { if case .list(let id) = selection { id } else { nil } }()
            here = here.updated(people: present.map { ($0.userID, $0.open) }, listID: listID, at: PresenceCapsuleView.now)
            NotificationCenter.default.post(name: .storeDidChange, object: self)
        }
    }

    /// Who has each to-do open, and since when (PresenceTimeline): the rows' capsules are drawn
    /// from it and the time. What has finished leaving is let go of when it has.
    private(set) var here = PresenceTimeline() {
        didSet { if here != oldValue { schedulePrune() } }
    }
    private var pruneTimer: Timer?

    private func schedulePrune() {
        pruneTimer?.invalidate()
        guard let at = here.nextPrune else { return }
        pruneTimer = Timer.scheduledTimer(withTimeInterval: max(at - PresenceCapsuleView.now, 0) + 0.005, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.here = self.here.pruned(at: PresenceCapsuleView.now)
                NotificationCenter.default.post(name: .storeDidChange, object: self)
            }
        }
    }

    /// Tells the list's other copies what this one has open.
    func tellPresence() {
        let listID: String? = { if case .list(let id) = selection { id } else { nil } }()
        here = here.opened(listID: listID, at: PresenceCapsuleView.now)
        let taskID = selectedTaskIDs.count == 1 ? selectedTaskIDs[0] : nil
        let presence = presence
        Task { await presence?.open(listID: listID, taskID: taskID) }
    }

    init(account: Account) throws {
        self.account = account
        store = try Store(path: Account.storePath)
        transport = SocketTransport(baseURL: URL(string: account.server)!, token: account.token, userID: account.userID)
        engine = try SyncEngine(store: store, transport: transport, userID: account.userID)
        coordinator = SyncCoordinator(engine: engine, transport: transport)
        // A change the server refused is put back as the server has it: say why (a theme an older
        // server doesn't know, say), instead of it just jumping back.
        let engineForRefusals = engine, toastFor = WeakModel(self)
        Task {
            await engineForRefusals.setRefusalHandler { refusal in
                DispatchQueue.main.async {
                    guard let model = toastFor.model else { return }
                    NotificationCenter.default.post(name: .showToast, object: model, userInfo: ["message": refusal.message])
                }
            }
        }
        #if DEBUG
        // WX_SYNC_LOG=1 logs every push, reply and live update (for debugging sync).
        if Checks.env["WX_SYNC_LOG"] != nil {
            let engine = engine
            Task { await engine.setLogger { NSLog("sync %@", $0) } }
        }
        #endif
        observer = store.observeChanges { [weak self] change in
            DispatchQueue.main.async { self?.storeChanged(change) }
        }
        presence = ListPresence(transport: transport, me: account.userID) { [weak self] people in
            DispatchQueue.main.async { self?.present = people }
        }
        watchIdle()
        watchSystemAppearance()
        startClock()
    }

    /// Presence: this Mac is idle when the app isn't in front or nobody has
    /// touched the keyboard or mouse for five minutes (others see a yellow ring).
    private var idleTimer: Timer?
    func watchIdle() {
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkIdle() }
            }
        }
        idleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIdle() }
        }
        checkIdle()
    }

    func checkIdle() {
        guard let presence else { return }
        let untouched = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let idle = !NSApp.isActive || untouched > 5 * 60
        Task { await presence.setIdle(idle) }
    }

    /// Another window's model: the same account, store, engine and sync (and the
    /// same presence), with its own selection, filter and completions in progress.
    init(windowOf primary: AppModel) {
        account = primary.account
        store = primary.store
        transport = primary.transport
        engine = primary.engine
        coordinator = primary.coordinator
        self.primary = primary
        observer = store.observeChanges { [weak self] change in
            DispatchQueue.main.async { self?.storeChanged(change) }
        }
        presence = primary.presence
        present = primary.present
        NotificationCenter.default.addObserver(forName: .storeDidChange, object: primary, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let primary = self.primary else { return }
                self.present = primary.present
            }
        }
        // Only the first window's model hears the coordinator: a window's own follows it.
        watchSystemAppearance()
        syncStatus = primary.syncStatus
        NotificationCenter.default.addObserver(forName: .syncStatusDidChange, object: primary, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let primary = self.primary else { return }
                self.syncStatus = primary.syncStatus
                NotificationCenter.default.post(name: .syncStatusDidChange, object: self)
            }
        }
        startClock()
    }

    /// For a window's own model: the first window's (nil for the first itself).
    private(set) weak var primary: AppModel?

    /// Time is state too: due labels ("Today"), smart lists (Today, Week) and
    /// relative times ("5 minutes ago") depend on it. A new minute or a new
    /// day is posted like any other change, and views redraw what differs.
    private func startClock() {
        let center = NotificationCenter.default
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.storeChanged() }
            }
        }
        let now = Date()
        let nextMinute = (now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + 60
        let timer = Timer(fire: Date(timeIntervalSinceReferenceDate: nextMinute + 0.5), interval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.storeChanged() }
        }
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    private var clock: Timer?

    func start() {
        Task {
            await coordinator.onStatus { [weak self] status in
                DispatchQueue.main.async {
                    self?.syncStatus = status
                    if case .idle = status { self?.adoptTimeZone() }
                    NotificationCenter.default.post(name: .syncStatusDidChange, object: self)
                }
            }
            let model = WeakModel(self)
            await coordinator.onRestoredServer { restored in
                RestoredServerQuestion.askSoon(model, restored: restored)
            }
            await coordinator.start()
        }
    }

    /// After a finished sync (so a zone another device wrote is in the store):
    /// the device's time zone becomes the synced `time_zone` setting when it
    /// differs, so the server reckons "today" (MCP, repeats) where you are.
    /// Its languages too, for reading dates.
    private func adoptTimeZone() {
        let engine = engine, coordinator = coordinator
        Task {
            let zone = try? await engine.adoptTimeZone(), languages = try? await engine.adoptLanguages()
            if zone == true || languages == true { await coordinator.nudge() }
        }
    }

    func stop() async {
        clock?.invalidate()
        observer?.cancel()
        // Sync belongs to the first window's model.
        if primary == nil { await coordinator.stop() }
    }

    /// Coalesces bursts of commits (a walk writes many) into one reload per run loop turn.
    func storeChanged(_ change: StoreChange = .everything) {
        let queued = changeToPost != nil
        changeToPost = max(changeToPost ?? change, change)
        guard !queued else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let change = changeToPost else { return }
            changeToPost = nil
            // Search looks in pages' text, so its results can change with it.
            var searching = false
            if case .search? = selection { searching = true }
            if change < .everything, !(searching && change == .pages) {
                NotificationCenter.default.post(name: .pagesDidChange, object: self)
                return
            }
            applyAppAppearance()
            paletteCache = nil
            AppIcon.draw(palette)
            repairSelection()
            Latency.start("redraw")
            NotificationCenter.default.post(name: .storeDidChange, object: self)
            Latency.end("redraw")
        }
    }

    /// The selection is UI state, but it must name something that exists: a
    /// list that was deleted, left or taken away falls back to the Inbox, the
    /// same as a fresh launch with that list remembered. No selection at all
    /// (the window opened before the Inbox was in the store, as on a first
    /// sync) becomes the Inbox as soon as it arrives.
    func repairSelection() {
        let places = startsNewAccount ? StartingPlace.lists(in: store) : []
        if let id = StartingPlace.forNewAccount(places) {
            if selection != .list(id) {
                repairing = true
                selection = .list(id)
                repairing = false
            }
            // Nothing to do anywhere so far (the first sync is still coming): keep looking.
            if StartingPlace.isFinal(places) { startsNewAccount = false }
            return
        }
        let missing: Bool = switch selection {
        case nil: true
        case .list(let id)?: list(id) == nil
        default: false
        }
        guard missing else { return }
        let inbox = (try? store.lists())?.first(where: \.isInbox).map { Selection.list($0.id) }
        if inbox != selection { selection = inbox }
    }

    /// Runs an edit on the engine, then nudges a sync. Errors are shown on the
    /// main window. `then` runs afterwards on the main actor, worked or not.
    /// Edits being written (perform). Not Deferred: the checks' steps don't wait for them, only their `wait` does.
    private(set) var writing = 0

    /// What's being typed is written now (every field ends editing; open pages save), and
    /// then this waits for what the app has put off for a moment (Deferred: page saves, a
    /// tick in its short pause) and for edits being written. At most 3 seconds. Quitting and opening a
    /// sign-in link use it before the last sync, so nothing typed or ticked just before is lost.
    func finishEditing() async {
        for window in NSApp.windows { window.makeFirstResponder(nil) }
        NotificationCenter.default.post(name: .finishEditing, object: nil)
        for _ in 0..<60 { guard Deferred.count > 0 || writing > 0 else { break }; try? await Task.sleep(for: .milliseconds(50)) }
    }

    func perform(_ edit: @escaping @Sendable (SyncEngine) async throws -> Void, then: (() -> Void)? = nil) {
        let engine = engine, coordinator = coordinator
        // Counted until it's written: quitting waits for it (finishEditing).
        writing += 1
        Task {
            defer {
                writing -= 1
                if writing == 0 { NotificationCenter.default.post(name: .deferredDidFinish, object: nil) }
            }
            do {
                try await edit(engine)
                await coordinator.nudge()
            } catch {
                DiagnosticLog.shared.record("edit", error: error)
                present(error)
                // Nothing changed in the store, but a control may show what was
                // clicked (a popup, a checkbox): redraw everything from state.
                storeChanged()
            }
            then?()
        }
    }

    private(set) var actionStarts = ActionMotion.Starts()

    func feedback(_ actions: [ActionMotion.Action]) {
        guard let first = actions.first else { return }
        switch first {
        case .check: NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        case .star: NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        if !Motion.reduced { actionStarts.begin(actions) }
    }

    private(set) var singleStarID: String?
    private var awaitingStarDraw: Date?

    /// The haptic happens on click. Start the visual clock only when the store
    /// supplies the starred value, once across the row and detail controls.
    func starStart(_ id: String) -> Date? {
        if singleStarID == id, let requested = awaitingStarDraw {
            awaitingStarDraw = nil
            // A later sync or navigation shouldn't replay a stale click.
            if !Motion.reduced && Date().timeIntervalSince(requested) < 1 {
                actionStarts.begin(.star(id))
            }
        }
        return actionStarts.start(.star(id))
    }

    /// Stars or unstars, and with `undo` (the window's) Edit ▸ Undo takes it back, with Redo:
    /// the row's star, the detail's and the menus all the same.
    func changeStars(_ ids: [String], to value: Bool, undo: UndoManager?) {
        changeStars(ids, to: value)
        guard let undo else { return }
        undo.registerUndo(withTarget: self) { $0.changeStars(ids, to: !value, undo: undo) }
        undo.setActionName(value ? String(localized: "Star") : String(localized: "Unstar"))
    }

    func changeStars(_ ids: [String], to value: Bool) {
        let changed = value ? ids.filter { task($0)?.starred == false } : []
        singleStarID = ids.count == 1 ? changed.first : nil
        awaitingStarDraw = singleStarID != nil && !Motion.reduced ? Date() : nil
        feedback(changed.map(ActionMotion.Action.star))
        perform { engine in for id in ids { try await engine.updateTask(id) { $0.starred = value } } }
    }

    /// To-dos ticked and about to be written. With the stored to-dos, the only
    /// input to how a row looks (`TaskRowState`); cells keep no state of their own.
    var pendingCompletions = PendingCompletions() {
        didSet { if pendingCompletions != oldValue { NotificationCenter.default.post(name: .pendingCompletionsDidChange, object: self) } }
    }

    /// Ticks these to-dos now and writes them after `pause`, unless a tick is
    /// cancelled (or re-ticked) first. The row checkbox, ⌘D and the menu use this.
    func beginCompleting(_ ids: [String], pause: TimeInterval) {
        // Only to-dos complete (a selection may include pages, links and files).
        let ids = ids.filter { task($0)?.kind ?? .todo == .todo }
        guard !ids.isEmpty else { return }
        feedback(ids.map(ActionMotion.Action.check))
        var tokens: [String: Int] = [:]
        for id in ids { tokens[id] = pendingCompletions.begin(id) }
        Deferred.after(pause, DispatchWorkItem { [weak self] in
            guard let self else { return }
            let current = ids.filter { id in tokens[id].map { self.pendingCompletions.isCurrent(id, token: $0) } ?? false }
            guard !current.isEmpty else { return }
            perform({ engine in for id in current { try await engine.completeTask(id, true) } },
                    then: { [weak self] in current.forEach { self?.pendingCompletions.end($0) } })
        })
    }

    /// Reopens these to-dos now (and drops any tick not yet written).
    func reopen(_ ids: [String]) {
        ids.forEach { pendingCompletions.end($0) }
        perform { engine in for id in ids { try await engine.completeTask(id, false) } }
    }

    /// A tap on one to-do's checkbox: tick, untick a tick not written yet, or reopen. With
    /// `undo` (the window's), Edit ▸ Undo takes back a tick or a reopen, as for ⌘D.
    @discardableResult
    func tapComplete(_ task: TaskRecord, pause: TimeInterval, undo: UndoManager? = nil) -> CompletionTap {
        let tap = CompletionTap(task: task, pending: pendingCompletions)
        switch tap {
        case .complete:
            beginCompleting([task.id], pause: pause)
            registerCompletionUndo([task.id], done: true, with: undo)
        case .cancel: pendingCompletions.end(task.id)
        case .reopen:
            reopen([task.id])
            registerCompletionUndo([task.id], done: false, with: undo)
        case .notATodo: break
        }
        return tap
    }

    /// Undo for completing (`done`) or reopening these to-dos, and its redo, however it was
    /// done: the checkbox, ⌘D, a menu. Undone, a tick still in its pause is simply dropped.
    func registerCompletionUndo(_ ids: [String], done: Bool, with undo: UndoManager?) {
        guard let undo else { return }
        undo.registerUndo(withTarget: self) { model in
            if done { model.reopen(ids) } else { model.beginCompleting(ids, pause: 0) }
            model.registerCompletionUndo(ids, done: !done, with: undo)
        }
        undo.setActionName(done ? String(localized: "Complete") : String(localized: "Uncomplete"))
    }

    func present(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = String(localized: "That didn't work")
        alert.informativeText = describe(error)
        if let window = NSApp.mainWindow { alert.beginSheetModal(for: window) } else { Dialog.show { alert.runModal() } }
    }

    /// WxCore's one rule for what people are told (the iPhone uses it too).
    func describe(_ error: Error) -> String { UserFacingError.words(for: error) }

    // MARK: Reads used by several views

    var me: String { account.userID }

    /// Tells VoiceOver when an agent's status on a to-do changes (rows call this as they're drawn).
    func announceAgentStatus(task: String, face: AgentFace?) {
        guard let words = agentAnnouncements.update(task: task, face: face) else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    func userName(_ id: String?) -> String {
        guard let id else { return "" }
        if id == me { return "Me" }
        return ((try? store.fetch(UserRecord.self, id: id)) ?? nil)?.name ?? "Someone"
    }

    /// A member's name as drawn (MemberName): an agent's with whose it is after it; "Someone" when unknown.
    func member(_ id: String) -> MemberName {
        store.memberName(id) ?? MemberName(name: userName(id), isAgent: false, ownerName: nil)
    }

    func list(_ id: String) -> ListRecord? { (try? store.fetch(ListRecord.self, id: id)) ?? nil }

    func task(_ id: String) -> TaskRecord? { (try? store.fetch(TaskRecord.self, id: id)) ?? nil }

    var title: String {
        switch selection {
        case .list(let id): list(id).map { $0.isInbox ? "Inbox" : $0.title } ?? ""
        case .smart(let kind): kind.title
        case .search(let q): "Search: \(q)"
        case .folderInvitation(let id):
            ((try? store.myFolderMemberships()) ?? []).first { $0.id == id }
                .flatMap { ((try? store.fetch(SharedFolderRecord.self, id: $0.sharedFolderID)) ?? nil)?.title } ?? String(localized: "A shared folder")
        case nil: ""
        }
    }

    /// The list a new to-do goes into: the selected list, or the Inbox from a smart list.
    var listForNewTasks: String? {
        if case .list(let id) = selection { return id }
        return (try? store.lists())?.first(where: \.isInbox)?.id
    }

    /// The to-dos the middle pane shows, open and completed.
    /// The selected list (every list holds pages, links and files beside to-dos).
    var currentMixedList: ListRecord? {
        if case .list(let id) = selection, let list = list(id) { list } else { nil }
    }

    /// The open view has filter pills (WxCore `ItemFilter.filters`): a list, or Today.
    var hasFilterPills: Bool {
        switch selection {
        case .list?: currentMixedList != nil
        case .smart(let kind)?: ItemFilter.filters(smart: kind)
        default: false
        }
    }

    /// The items the filter pills count: a list's, or Today's; nil where there are no pills.
    func filterItems() -> [TaskRecord]? {
        guard hasFilterPills else { return nil }
        switch selection {
        case .list(let id)?: return (try? store.tasks(inList: id)) ?? []
        case .smart(let kind)?: return (try? store.smartList(kind)) ?? []
        default: return nil
        }
    }

    func visibleTasks() -> (open: [TaskRecord], completed: [TaskRecord]) {
        let all: [TaskRecord]
        switch selection {
        case .list(let id): all = (try? store.sortedTasks(inList: id)) ?? []
        case .smart(.completed): return ([], (try? store.smartList(.completed)) ?? [])
        case .smart(.agents): all = (try? store.agentsList(agentsScope)) ?? []
        case .smart(let kind): all = (try? store.smartList(kind)) ?? []
        // "#tag" finds to-dos tagged with it (in titles, pages or comments); other text searches everything.
        case .search(let q) where q.hasPrefix("#") && !q.contains(" "): all = (try? store.tagged(q)) ?? []
        case .search(let q): all = ((try? store.search(q)) ?? []).map(\.task)
        case .folderInvitation, nil: all = []
        }
        // The filter pill (session state) in a list or Today; All elsewhere.
        let filter = hasFilterPills ? ItemFilter.applied(itemFilter, for: all, store: store) : .all
        let filtered = filter == .all ? all : all.filter { filter.matches($0, store: store) }
        return (filtered.filter { !$0.completed }, Store.newestCompletedFirst(filtered.filter(\.completed)))
    }
}

/// The model, weakly, for a handler the engine calls from elsewhere.
final class WeakModel: @unchecked Sendable {
    weak var model: AppModel?
    init(_ model: AppModel) { self.model = model }
}

extension MemberName {
    /// The name in `color`, then (an agent's) whose it is in `ownerColor`, one space apart:
    /// "Claude for Wx" Ann. `ownerFont` defaults to the regular weight of `font`'s size.
    func attributed(font: NSFont, color: NSColor, ownerColor: NSColor, ownerFont: NSFont? = nil) -> NSAttributedString {
        let text = NSMutableAttributedString(string: name, attributes: [.font: font, .foregroundColor: color])
        if let owner {
            text.append(NSAttributedString(string: " " + owner, attributes: [
                .font: ownerFont ?? NSFontManager.shared.convert(font, toNotHaveTrait: .boldFontMask), .foregroundColor: ownerColor,
            ]))
        }
        return text
    }
}
