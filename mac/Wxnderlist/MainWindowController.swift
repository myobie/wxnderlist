import AppKit
import WxCore

/// The main window: sidebar, to-dos, detail, with a toolbar for search and sync status.
final class MainWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate, NSPopoverDelegate, ToastActions {
    let toast = ToastView()

    let model: AppModel
    let split = MainSplitViewController()
    let sidebar: SidebarViewController
    let tasks: TaskListViewController
    let detail: TaskDetailViewController
    /// The middle: the open list, or several side by side.
    let pages: ListPagesViewController
    var activeTasks: TaskListViewController { pages.activeTasks }
    private let detailRoom = NSViewController()
    /// The sync status: an icon (syncing, offline, a limit), its words the tooltip.
    let statusIcon = SyncStatusIcon()
    var detailItem: NSSplitViewItem!

    init(model: AppModel) {
        self.model = model
        sidebar = SidebarViewController(model: model)
        // Not loaded here: loading the sidebar early selects a list (a step of history).
        sidebar.headerAccessory = statusIcon
        tasks = TaskListViewController(model: model)
        detail = TaskDetailViewController(model: model)
        pages = ListPagesViewController(model: model, tasks: tasks, detail: detail)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = String(localized: "Wxnderlist")
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 720, height: 420)
        // The frame is saved under "Main", but only once the content is in (below): setting the
        // content shrinks the window, and saving before that saved the shrunken size every launch.
        super.init(window: window)
        window.delegate = self

        // A flat, themed window (the design): plain panes on the theme's ground,
        // a thin themed divider, no vibrancy.
        split.splitView = ThemedSplitView()
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        // The split takes a pane's first width from its view: the design's 248.
        sidebar.view.setFrameSize(NSSize(width: 248, height: 760))
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        // Its top row holds the toggle, the bell and back/forward: any narrower and back/forward go
        // into the toolbar's » menu.
        sidebarItem.minimumThickness = TaskListViewController.sidebarMinimum
        // First layout pins the sidebar at its maximum: start at the design's 248, relax once shown.
        sidebarItem.maximumThickness = 248
        self.sidebarItem = sidebarItem
        sidebarItem.holdingPriority = .init(260)
        let tasksItem = NSSplitViewItem(viewController: pages)
        tasksItem.minimumThickness = 360
        // A plain item (an inspector item draws its own hairline); it slides in via the animator.
        // The details are in this pane, or a page beside several open lists (`placeDetail`).
        detailRoom.view = NSView()
        detailRoom.addChild(detail)
        detailItem = NSSplitViewItem(viewController: detailRoom)
        detailItem.canCollapse = true
        detailItem.minimumThickness = 320
        // Narrow enough that the to-dos keep most of the window when it opens.
        detailItem.maximumThickness = 460
        detailItem.holdingPriority = .init(260)
        detailItem.isCollapsed = true
        split.sidebarItem = sidebarItem
        split.keysWithoutSidebar = { [weak self] in self?.activeTasks.table }
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(tasksItem)
        split.addSplitViewItem(detailItem)
        // Snapshots always start from the default layout; the key changed with the flat layout.
        let snapshot = Checks.running
        let hadLayout = UserDefaults.standard.object(forKey: "NSSplitView Subview Frames MainSplit.v2") != nil
        if !snapshot { split.splitView.autosaveName = "MainSplit.v2" }
        window.contentViewController = split
        // Setting the content view controller shrinks the window to fit: put back the size you
        // last left it at, or a roomy first size (sidebar, to-dos and the detail side by side), then
        // save it from here on.
        if snapshot || !window.setFrameUsingName("Main") {
            window.setContentSize(snapshot ? NSSize(width: 1180, height: 760) : Self.firstSize())
            window.center()
        }
        if !snapshot { window.setFrameAutosaveName("Main") }
        needsDefaultSidebarWidth = snapshot || !hadLayout

        let toolbar = NSToolbar(identifier: "Main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        applyTheme()
        NotificationCenter.default.addObserver(self, selector: #selector(applyTheme), name: .storeDidChange, object: model)

        syncStatusChanged()
        putDetailInPane()
        pages.onDetail = { [weak self] in self?.placeDetail(inPages: $0) }
        pages.paneCard = { [weak self] in
            guard let self, !detailItem.isCollapsed, detail.view.window != nil else { return nil }
            return detail.card.convert(detail.card.bounds, to: nil)
        }
        pages.paneWidth = { [weak self] in self?.lastPaneWidth ?? 380 }
        pages.onSidebarShown = { [weak self] shown in self?.placeNavigation(sidebarShown: shown) }

        NotificationCenter.default.addObserver(self, selector: #selector(taskSelectionChanged), name: .taskSelectionDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(syncStatusChanged), name: .syncStatusDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged), name: .selectionDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged), name: .openListsDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(updateActivityBadge), name: .storeDidChange, object: model)
        // The subtitle names the selection: a rename shows at once.
        NotificationCenter.default.addObserver(self, selector: #selector(drawSubtitle), name: .storeDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(showToast(_:)), name: .showToast, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(searchFor(_:)), name: .searchFor, object: model)
        // The toast floats over the bottom of the to-do list.
        toast.target = self
        toast.translatesAutoresizingMaskIntoConstraints = false
        pages.view.addSubview(toast)
        NSLayoutConstraint.activate([
            toast.centerXAnchor.constraint(equalTo: pages.view.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: pages.view.bottomAnchor, constant: -14),
            toast.leadingAnchor.constraint(greaterThanOrEqualTo: pages.view.leadingAnchor, constant: 16),
        ])
        activityButton.bezelStyle = .texturedRounded
        activityButton.isBordered = false
        // The same 32-point hit area as the other toolbar icons.
        activityButton.translatesAutoresizingMaskIntoConstraints = false
        activityButton.widthAnchor.constraint(equalToConstant: 32).isActive = true
        activityButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        activityButton.target = self
        activityButton.action = #selector(showActivity(_:))
        updateActivityBadge()
        taskSelectionChanged()  // the split view restores a saved state; match it to the selection
        // Snapshots (mac-check) start in the Inbox, not where an earlier run left off.
        // A new account starts where its to-dos are (AppModel.startsNewAccount), not where an earlier account was.
        if model.startsNewAccount { model.repairSelection() }
        if model.selection == nil, !snapshot, !model.startsNewAccount, let saved = UserDefaults.standard.string(forKey: "lastSelection") {
            model.openAgain([saved] + (UserDefaults.standard.stringArray(forKey: "lastBeside") ?? []))
        }
        if model.selection == nil, !model.startsNewAccount, let inbox = (try? model.store.lists())?.first(where: \.isInbox) { model.selection = .list(inbox.id) }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The window's size the first time it opens: 1400×880, or less on a small screen.
    static func firstSize() -> NSSize {
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        return NSSize(width: min(1400, screen.width * 0.9), height: min(880, screen.height * 0.9))
    }

    /// The design's sidebar width on a first launch (once the window is on screen and laid out).
    var needsDefaultSidebarWidth = false
    var sidebarItem: NSSplitViewItem!

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        split.splitView.layoutSubtreeIfNeeded()
        if needsDefaultSidebarWidth { split.splitView.setPosition(248, ofDividerAt: 0) }
        needsDefaultSidebarWidth = false
        sidebarItem.maximumThickness = 320
    }

    /// The theme's ground behind everything, and light or dark controls to match.
    @objc func applyTheme() {
        let palette = model.palette
        let name: NSAppearance.Name = palette.dark ? .darkAqua : .aqua
        if window?.appearance?.name != name { window?.appearance = NSAppearance(named: name) }
        window?.backgroundColor = palette.bgBase
        (split.splitView as? ThemedSplitView)?.color = palette.borderSubtle
        (split.splitView as? ThemedSplitView)?.ground = palette.bgBase
        tintToolbar()
    }

    /// The top row's icons in the theme's colours: `fg.secondary`, an arrow with nowhere to go
    /// `fg.tertiary`; the bell is red while something's new.
    func tintToolbar() {
        let palette = model.palette
        for button in [sidebarButton, backButton, forwardButton] {
            button.contentTintColor = button.isEnabled ? palette.fgSecondary : palette.fgTertiary
        }
        activityButton.contentTintColor = activityButton.identifier?.rawValue == "bell.badge.fill" ? .systemRed : palette.fgSecondary
    }

    /// The detail pane is open while one to-do is selected, an item of the Trash is open, or the list's chat is.
    @objc func taskSelectionChanged() {
        // It slides in (and out); in snapshots and with Reduce Motion it just appears.
        detailPane.follow(animated: slides?() ?? (window?.isKeyWindow == true && !Motion.reduced && !Checks.running))
    }
    /// Whether the pane slides, for tests (their windows are never key).
    var slides: (() -> Bool)?
    private lazy var detailPane = DetailPane(item: detailItem) { [weak self] in
        guard let self else { return false }
        return model.showsDetail && !pages.detailInPages
    }
    private var lastPaneWidth: CGFloat?

    /// Beside several lists the details are a page; beside one they're in the window's pane.
    private func placeDetail(inPages: Bool) {
        if inPages {
            if !detailItem.isCollapsed { lastPaneWidth = detailRoom.view.frame.width }
        } else {
            pages.releaseDetail()
            putDetailInPane()
        }
        // At once: the lists move in the room that's left.
        detailPane.follow(animated: false)
        split.splitView.layoutSubtreeIfNeeded()
        if !inPages, !detailItem.isCollapsed, let lastPaneWidth {
            split.splitView.setPosition(split.splitView.bounds.width - lastPaneWidth - split.splitView.dividerThickness, ofDividerAt: 1)
            split.splitView.layoutSubtreeIfNeeded()
        }
    }

    private func putDetailInPane() {
        let host = detailRoom.view
        detail.view.removeFromSuperview()
        detail.view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(detail.view)
        NSLayoutConstraint.activate([
            detail.view.topAnchor.constraint(equalTo: host.topAnchor),
            detail.view.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            detail.view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            detail.view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
    }

    @objc func drawSubtitle() {
        let title = model.activePage.title
        if window?.subtitle != title { window?.subtitle = title }
    }

    @objc func selectionChanged() {
        drawSubtitle()
        drawNavigation()
    }

    @objc func syncStatusChanged() {
        switch model.syncStatus {
        case .syncing:
            // Shown for 2 seconds at least; another sync meanwhile extends it (no flicker).
            syncShownUntil = Date().addingTimeInterval(SyncStatus.minimumShown)
            showStatus(String(localized: "Syncing…"), symbol: SyncStatusIcon.syncing)
        case .idle:
            hideStatusSoon()
        case .offline(let why):
            // Only when the server can't be reached (WxCore's UserFacingError decides).
            syncShownUntil = .distantPast
            showStatus(String(localized: "Offline"), symbol: SyncStatusIcon.offline, detail: why)
        case .failed(let why):
            // The server could be reached, but the sync failed: it's tried again by itself.
            syncShownUntil = .distantPast
            showStatus(String(localized: "Couldn't sync"), symbol: SyncStatusIcon.couldntSync, detail: why)
        case .limited(let why):
            // Too many at once: nothing is lost, the rest goes later.
            syncShownUntil = .distantPast
            showStatus(why, symbol: SyncStatusIcon.limited)
        }
    }

    enum SyncStatus {
        /// Under the checks (WX_SNAPSHOT) neither: a step goes on the moment sync is idle,
        /// and what's drawn then is what a fresh launch draws (no "Syncing…" lingering).
        static let automated = Checks.running
        static let minimumShown: TimeInterval = automated ? 0 : 2
        static let fade: TimeInterval = automated ? 0 : 0.1
    }

    func showStatus(_ text: String, symbol: String, detail: String? = nil) {
        hideWork?.cancel()
        hideWork = nil
        statusIcon.show(text, symbol: symbol, detail: detail)
        guard statusIcon.alphaValue < 1 else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.reduced ? 0 : SyncStatus.fade
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            statusIcon.animator().alphaValue = 1
        }
    }

    /// Fades "Syncing…" out once it's been up its 2 seconds (from the last sync that started).
    func hideStatusSoon() {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, case .idle = self.model.syncStatus else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = Motion.reduced ? 0 : SyncStatus.fade
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                self.statusIcon.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self, case .idle = self.model.syncStatus else { return }
                self.statusIcon.clear()
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, syncShownUntil.timeIntervalSinceNow), execute: work)
    }

    @objc func syncNow(_ sender: Any?) { Task { await model.coordinator.syncNow() } }

    // Sidebar commands work wherever focus is.
    @objc func newList(_ sender: Any?) { sidebar.newList(sender) }
    @objc func newFolder(_ sender: Any?) { sidebar.newFolder(sender) }
    @objc func sortListsAlphabetically(_ sender: Any?) { sidebar.sortListsAlphabetically(sender) }
    @objc func newSharedFolder(_ sender: Any?) { sidebar.newSharedFolder(sender) }
    @objc func shareList(_ sender: Any?) { sidebar.shareList(sender) }
    @objc func goToSmartList(_ sender: NSMenuItem) { sidebar.goToSmartList(sender) }
    @objc func newTask(_ sender: Any?) { activeTasks.newTask(sender) }
    @objc func showSettings(_ sender: Any?) { SettingsWindowController.show(model: model) }
    @objc func exportData(_ sender: Any?) { Exporter.run(model: model) }
    @objc func importData(_ sender: Any?) { Importer.importFiles(model: model) }
    @objc func downloadBackup(_ sender: Any?) { Importer.downloadBackup(model: model) }
    @objc func importReminders(_ sender: Any?) { Importer.importReminders(model: model) }

    let activityPopover = NSPopover()
    /// The activity list torn off into a window of its own (detachableWindow(for:)), while it's open.
    var activityWindow: NSWindow?
    /// "Syncing…" stays up until then (2 seconds after the last sync started).
    var syncShownUntil = Date.distantPast
    var hideWork: DispatchWorkItem?
    static let historyButton = NSUserInterfaceItemIdentifier("wx.history")
    /// Back and forward, in the toolbar: plain arrows (← →).
    var backButton: NSButton {
        if let b = objc_getAssociatedObject(self, &navigationKey) as? NSButton { return b }
        let b = Self.iconButton("arrow.left", String(localized: "Back"), target: self, action: #selector(goBack(_:)))
        b.identifier = Self.historyButton
        objc_setAssociatedObject(self, &navigationKey, b, .OBJC_ASSOCIATION_RETAIN)
        return b
    }
    var forwardButton: NSButton {
        if let b = objc_getAssociatedObject(self, &forwardKey) as? NSButton { return b }
        let b = Self.iconButton("arrow.right", String(localized: "Forward"), target: self, action: #selector(goForward(_:)))
        b.identifier = Self.historyButton
        objc_setAssociatedObject(self, &forwardKey, b, .OBJC_ASSOCIATION_RETAIN)
        return b
    }
    let activityButton = NSButton()
    /// The split view controller answers toggleSidebar: (as the standard item did).
    lazy var sidebarButton = Self.iconButton("sidebar.left", String(localized: "Show or hide the sidebar"), target: nil, action: #selector(NSSplitViewController.toggleSidebar(_:)))

    @objc func showActivity(_ sender: Any?) {
        // Torn off into its own window: the bell brings it forward, or closes it when it's in front already.
        if let window = activityWindow, window.isVisible {
            return window.isKeyWindow ? window.performClose(nil) : window.makeKeyAndOrderFront(nil)
        }
        if activityPopover.isOnScreen {
            // Torn off into its own window: the bell brings it forward, or closes it when it's in front already.
            if activityPopover.isDetached, let window = activityPopover.contentViewController?.view.window, !window.isKeyWindow {
                return window.makeKeyAndOrderFront(nil)
            }
            return activityPopover.close()
        }
        activityPopover.contentViewController = ActivityViewController(model: model)
        // Stays open while you look elsewhere (another app); a click in the window closes it.
        activityPopover.animates = Motion.animates(in: window)
        activityPopover.behavior = .semitransient
        activityPopover.delegate = self
        activityPopover.show(relativeTo: activityButton.bounds, of: activityButton, preferredEdge: .minY)
    }

    /// Dragged away, the activity list becomes a window of its own (it keeps following the store
    /// there: ActivityViewController reloads while its view has a window). Other popovers stay put.
    func popoverShouldDetach(_ popover: NSPopover) -> Bool { popover === activityPopover }

    /// The window it's torn off into: a titled one ("Activity", its title bar see-through over the
    /// list's own heading) whose content starts below the title bar, so the close button never sits
    /// on the first line (AppKit's own torn-off popover put it over "Activity"). A list of its own,
    /// as AppKit asks: the popover's stays the popover's.
    func detachableWindow(for popover: NSPopover) -> NSWindow? {
        guard popover === activityPopover else { return nil }
        let size = activityPopover.contentViewController?.view.frame.size ?? NSSize(width: ActivityViewController.width, height: 500)
        let window = Self.activityWindow(model: model, size: size)
        activityWindow = window
        NotificationCenter.default.addObserver(self, selector: #selector(activityWindowWillClose(_:)), name: NSWindow.willCloseNotification, object: window)
        return window
    }

    static func activityWindow(model: AppModel, size: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: true)
        window.title = String(localized: "Activity")
        // The list says "Activity" itself, under the bar.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: ActivityViewController.width, height: 220)
        let activity = ActivityViewController(model: model)
        activity.staysOpen = true
        window.contentViewController = activity
        window.setContentSize(size)
        return window
    }

    /// The bell catches up once the torn-off list closes.
    @objc func activityWindowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: notification.object)
        if (notification.object as? NSWindow) === activityWindow { activityWindow = nil }
        DispatchQueue.main.async { [weak self] in self?.updateActivityBadge() }
    }

    /// The bell catches up once the activity list closes (a torn-off one too).
    func popoverDidClose(_ notification: Notification) {
        if (notification.object as? NSPopover) === activityPopover { updateActivityBadge() }
    }

    @objc func updateActivityBadge() {
        // While the activity list is open you're looking at it: the bell waits
        // (changing it re-lays out its toolbar item, which would close the list). Torn off into its
        // own window there's nothing to close, so the bell follows.
        guard !activityPopover.isShown else { return }
        let unread = (try? model.store.unreadActivityCount()) ?? 0
        // Only when it changes: re-setting the image re-lays out the toolbar item,
        // which closes a popover pointing at it (the open activity list).
        let symbol = unread > 0 ? "bell.badge.fill" : "bell"
        if activityButton.identifier?.rawValue != symbol {
            activityButton.identifier = .init(symbol)
            activityButton.image = NSImage.icon(symbol, "Activity")
            tintToolbar()
        }
        let tip = unread > 0 ? "\(unread) new" : "Activity"
        if activityButton.toolTip != tip { activityButton.toolTip = tip }
    }

    /// ⌘F: search lives in the ⌘K bar.
    @objc func focusSearch(_ sender: Any?) { CommandBarPanel.toggle(self) }

    @objc func showToast(_ note: Notification) {
        if let new = note.userInfo?["toast"] as? Toast { toast.show(new, palette: model.palette) } else if [.working, .moved].contains(toast.toast?.kind) { toast.dismiss() }
    }

    @objc func toastClicked(_ sender: Any?) {
        let clicked = toast.toast
        toast.dismiss()
        if let clicked, clicked.kind == .moved { model.follow(clicked) } else { window?.undoManager?.undo() }
    }

    /// Search for something (a tapped #tag): its results.
    @objc func searchFor(_ note: Notification) {
        guard let q = note.userInfo?["query"] as? String else { return }
        model.search(q)
    }

    // MARK: Toolbar

    static let status = NSToolbarItem.Identifier("status")
    static let navigation = NSToolbarItem.Identifier("navigation")
    static let activity = NSToolbarItem.Identifier("activity")
    static let sidebarToggle = NSToolbarItem.Identifier("sidebarToggle")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // Everything is in the sidebar's top row: the sidebar toggle, the bell, back and forward. The
        // list's side is empty, so the list's header goes up into that row. The sync status ends the
        // sidebar's account row (SidebarViewController.header): this row has no room for it. Search is
        // in ⌘K. No flexible space: with the sidebar hidden it would push the arrows into the
        // toolbar's » menu.
        [Self.sidebarToggle, Self.activity, Self.navigation, .sidebarTrackingSeparator]
    }

    /// A toolbar button that's just its icon (no glass or bezel), with a 32-point
    /// hit area so it's as easy to click as a bordered one (the design: quiet chrome).
    static func iconButton(_ symbol: String, _ label: String, target: AnyObject?, action: Selector) -> NSButton {
        let button = NSButton(image: NSImage.icon(symbol, label, pointSize: 15)!, target: target, action: action)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        // Its colour is tintToolbar()'s, a disabled one's too: AppKit doesn't dim it further.
        (button.cell as? NSButtonCell)?.imageDimsWhenDisabled = false
        button.toolTip = label
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 32).isActive = true
        button.heightAnchor.constraint(equalToConstant: 32).isActive = true
        return button
    }

    /// A toolbar item that is its view alone: no glass behind it.
    static func plainItem(_ id: NSToolbarItem.Identifier, _ view: NSView, label: String) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.view = view
        item.label = label
        item.isBordered = false
        return item
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case Self.sidebarToggle:
            return Self.plainItem(id, sidebarButton, label: String(localized: "Sidebar"))
        case Self.activity:
            return Self.plainItem(id, activityButton, label: String(localized: "Activity"))
        case Self.navigation:
            let stack = NSStackView(views: [backButton, forwardButton])
            stack.spacing = 0
            // A little narrower than the other icons: they share the sidebar's row.
            for b in [backButton, forwardButton] { b.constraints.first { $0.firstAttribute == .width }?.constant = 28 }
            drawNavigation()
            return Self.plainItem(id, stack, label: String(localized: "Back/Forward"))
        case Self.status:
            // Just the icon: no glass button around it (an empty one would show while idle).
            return Self.plainItem(id, statusIcon, label: String(localized: "Sync Status"))
        default:
            return nil
        }
    }
}


/// The split view with the design's divider: 1.5 px in the theme's line colour.
final class ThemedSplitView: NSSplitView {
    var color: NSColor = .separatorColor { didSet { if color != oldValue { needsDisplay = true } } }
    /// The pointer is over the sidebar's divider (it shows only then: it's for resizing).
    var hoveringDivider = false {
        didSet { if hoveringDivider != oldValue { needsDisplay = true } }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    /// The sidebar's divider, with a few points either side to find it by.
    var sidebarDividerZone: NSRect? {
        guard arrangedSubviews.count > 1, let sidebar = arrangedSubviews.first, !isSubviewCollapsed(sidebar) else { return nil }
        return NSRect(x: sidebar.frame.maxX - 4, y: bounds.minY, width: dividerThickness + 8, height: bounds.height)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        hoveringDivider = sidebarDividerZone?.contains(point) ?? false
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoveringDivider = false
    }

    /// The panes' ground: the gap before the detail pane is filled with it (no line there).
    var ground: NSColor = .windowBackgroundColor { didSet { if ground != oldValue { needsDisplay = true } } }
    // Drawn by hand below (only the sidebar's).
    override var dividerColor: NSColor { .clear }
    override var dividerThickness: CGFloat { 1.5 }

    /// Only the sidebar's divider is drawn: the detail card is plainly its own
    /// pane, so no line before it (the design).
    /// The ground behind the panes, so no sliver of window shows between them.
    override func draw(_ dirtyRect: NSRect) {
        ground.setFill()
        dirtyRect.fill()
        super.draw(dirtyRect)
    }

    override func drawDivider(in rect: NSRect) {
        let sidebarDivider = arrangedSubviews.first.map { rect.minX <= $0.frame.maxX + 2 } ?? true
        (sidebarDivider && hoveringDivider ? color : ground).setFill()
        rect.fill()
    }
}


extension MainWindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(goBack(_:)): model.canGoBack
        case #selector(goForward(_:)): model.canGoForward
        case #selector(showMoveTo(_:)): model.activePage.selectedTaskIDs.count == 1
        default: true
        }
    }
}

/// The window's sidebar, to-dos and details.
final class MainSplitViewController: NSSplitViewController {
    weak var sidebarItem: NSSplitViewItem?
    /// What takes the keys when the sidebar hides with them.
    var keysWithoutSidebar: (() -> NSView?)?

    /// The keys leave the sidebar before it hides: AppKit would give them to the next field, and typing would change it.
    override func toggleSidebar(_ sender: Any?) {
        if let sidebarItem, !sidebarItem.isCollapsed, let window = view.window,
           let focused = window.firstResponder as? NSView, focused.isDescendant(of: sidebarItem.viewController.view) {
            window.makeFirstResponder(keysWithoutSidebar?())
        }
        super.toggleSidebar(sender)
    }
}

extension MainWindowController {
    @objc func goBack(_ sender: Any?) { model.goBack() }
    @objc func goForward(_ sender: Any?) { model.goForward() }

    /// To-Do ▸ Move… (⇧⌘M): the command bar's Move to, for the selected to-do (type a list's name).
    @objc func showMoveTo(_ sender: Any?) {
        if CommandBarPanel.current?.isVisible != true { CommandBarPanel.toggle(self) }
        CommandBarPanel.current?.open(drill: "move")
    }

    /// Back and forward end the sidebar's row; with the sidebar hidden they start the list's side
    /// (left in the sidebar's, they go into the toolbar's » menu).
    func placeNavigation(sidebarShown: Bool) {
        guard let toolbar = window?.toolbar,
              let at = toolbar.items.firstIndex(where: { $0.itemIdentifier == Self.navigation }),
              let separator = toolbar.items.firstIndex(where: { $0.itemIdentifier == .sidebarTrackingSeparator }) else { return }
        let inSidebar = at < separator
        guard inSidebar != sidebarShown else { return }
        toolbar.removeItem(at: at)
        let separatorNow = toolbar.items.firstIndex { $0.itemIdentifier == .sidebarTrackingSeparator } ?? separator
        toolbar.insertItem(withItemIdentifier: Self.navigation, at: sidebarShown ? separatorNow : separatorNow + 1)
    }

    /// The arrows are on only when there's somewhere to go.
    func drawNavigation() {
        backButton.isEnabled = model.canGoBack
        forwardButton.isEnabled = model.canGoForward
        tintToolbar()
    }
}

nonisolated(unsafe) private var navigationKey = 0
nonisolated(unsafe) private var forwardKey = 0

/// The mouse's back and forward buttons (3 and 4) go back and forward, in any window of ours.
enum MouseNavigation {
    nonisolated(unsafe) static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseUp) { event in
            guard event.buttonNumber == 3 || event.buttonNumber == 4,
                  let main = event.window?.windowController as? MainWindowController else { return event }
            if event.buttonNumber == 3 { main.model.goBack() } else { main.model.goForward() }
            return nil
        }
    }
}


/// The toolbar's sync status as an icon: arrows turning while syncing, a crossed-out
/// cloud when offline, a cloud with a mark at a limit. The words ("Syncing…", "Offline",
/// the limit's message) are its tooltip and accessibility label; nothing when synced.
final class SyncStatusIcon: NSImageView {
    static let syncing = "arrow.triangle.2.circlepath"
    static let offline = "icloud.slash"
    static let couldntSync = SyncIndicator.couldntSync("").symbol
    static let limited = "exclamationmark.icloud"

    /// What it says ("" when nothing shows). For the checks, and the accessibility label.
    private(set) var text = ""
    /// The symbol showing ("" when none).
    private(set) var symbol = ""

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        symbolConfiguration = .init(pointSize: 13, weight: .regular)
        contentTintColor = .secondaryLabelColor
        imageScaling = .scaleNone
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 22).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, symbol: String, detail: String? = nil) {
        let changed = image?.accessibilityDescription != text
        self.text = text
        self.symbol = symbol
        toolTip = detail.map { "\(text): \($0)" } ?? text
        guard changed else { return }
        image = NSImage.icon(symbol, text)
        removeAllSymbolEffects(animated: false)
        // Turning while it syncs (still, with Reduce Motion).
        if symbol == Self.syncing, !Motion.reduced { addSymbolEffect(.rotate, options: .repeating) }
    }

    func clear() {
        text = ""
        symbol = ""
        toolTip = nil
        removeAllSymbolEffects(animated: false)
        image = nil
    }
}
