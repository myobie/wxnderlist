import AppKit
import AuthenticationServices
import UniformTypeIdentifiers
import WxCore

/// The activity popover: what others did on your lists, as events (WxCore's
/// `ActivityFeed`), under days; invitations pinned above. Drawn from the store
/// on every change. Closing it marks everything read; in a window of its own, so does looking at it.
///
/// `ActivityLayout` holds its numbers. An
/// event is a sentence (avatar, who, what, where, when) with what it's about
/// nested under it as cards: a card per to-do, or for a comment its to-do and
/// the comment in a bubble. A timeline joins the day's events.
///
/// With `history`, it draws a to-do's or list's history the same way (the
/// History window): `ActivityFeed.items(history:)`, and each card's menu goes back.
final class ActivityViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    enum Row {
        case invitation(Store.ActivityItem, first: Bool)
        /// `first`: right under the title's divider.
        case day(ActivityFeed.Day, first: Bool)
        /// `joined`: another event of the same day follows (the timeline runs on to it).
        case event(ActivityFeed.Event, joined: Bool)
        case empty
    }

    typealias L = ActivityLayout
    static let width: CGFloat = 408

    let model: AppModel
    let table = NSTableView()
    let menuButton = NSButton()
    let titleLabel = ActivityText(labelWithString: String(localized: "Activity"))
    let divider = ActivityFill()
    var rows: [Row] = []
    /// Events opened with "Show N more" while the popover is up (session state, like a selection).
    var expanded: Set<String> = []

    /// A history drawn as the activity: what it's of, its entries (newest first), and going back from one.
    struct History {
        let subject: HistoryPanel.Subject
        var entries: [HistoryEntry] = []
        /// The server has answered once (until then the empty text says Loading…).
        var loaded = false
        /// An entry, and whether to put the whole list back to it.
        let restore: (HistoryEntry, _ wholeList: Bool) -> Void
    }
    var history: History?
    /// Puts the activity's material behind it: the activity, and a list's history popover
    /// (not a History window, which keeps the window's ground).
    var paintsGround: Bool
    /// In a window of its own (the activity torn off, a History window), it stays when something in it
    /// is clicked; a popover closes, as it covers what was opened.
    var staysOpen = false

    init(model: AppModel, history: History? = nil) {
        self.model = model
        self.history = history
        paintsGround = history == nil
        super.init(nibName: nil, bundle: nil)
        // While open, it follows the store.
        NotificationCenter.default.addObserver(self, selector: #selector(reloadIfOpen), name: .storeDidChange, object: model)
        for name in [NSApplication.didBecomeActiveNotification, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(markSeenInWindow), name: name, object: nil)
        }
    }

    @objc func reloadIfOpen() {
        guard isViewLoaded, view.window != nil else { return }
        reload()
        markSeenInWindow()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The ground: a system material behind the content, steadier than the popover's own (which
    /// let the desktop's detail through). `.sheet` unless `defaults write <bundle> ActivityMaterial`
    /// names another (menu, popover, windowBackground, contentBackground, hudWindow…), read at each open.
    override func viewDidAppear() {
        super.viewDidAppear()
        // A History window keeps the window's ground.
        guard paintsGround, let frame = view.window?.contentView?.superview else { return }
        let ground = (frame.subviews.first { $0 is ActivityMaterialView } as? ActivityMaterialView) ?? {
            let g = ActivityMaterialView(frame: frame.bounds)
            g.autoresizingMask = [.width, .height]
            g.blendingMode = .behindWindow
            g.state = .active
            frame.addSubview(g, positioned: .below, relativeTo: nil)
            return g
        }()
        ground.material = ActivityMaterialView.chosen
    }

    override func loadView() {
        // The title 13 semibold (as macOS's own popover headings), ⋯ at the right, a full-width divider at 39.
        let head = FlippedView()
        titleLabel.font = L.font(13, .semibold)
        titleLabel.frame = NSRect(x: L.margin - L.inset, y: 12, width: 200, height: 17)
        menuButton.image = NSImage.icon("ellipsis", String(localized: "Activity options"), pointSize: 17, weight: .regular)
        menuButton.isBordered = false
        menuButton.imagePosition = .imageOnly
        menuButton.target = self
        menuButton.action = #selector(showMenu)
        menuButton.toolTip = String(localized: "Activity options")
        menuButton.frame = NSRect(x: Self.width - 41, y: 8, width: 24, height: 24)
        divider.frame = NSRect(x: 0, y: L.headHeight - 1, width: Self.width, height: 1)
        for v in [titleLabel, menuButton, divider] { head.addSubview(v) }
        if history != nil {
            titleLabel.stringValue = String(localized: "History")
            menuButton.isHidden = true
        }

        table.addTableColumn(NSTableColumn(identifier: .init("row")))
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(open)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: L.bottomInset, right: 0)

        let root = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 560))
        for v in [head, scroll] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            // Below a window's title bar when it's torn off into one (its safe area); in the popover, at the top.
            head.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            head.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            head.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            head.heightAnchor.constraint(equalToConstant: L.headHeight),
            scroll.topAnchor.constraint(equalTo: head.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reload()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        if history == nil { markAllRead() }
    }

    @objc func markAllRead() {
        model.perform { try await $0.markActivityRead() }
    }

    // MARK: In a window of its own

    /// Whether someone is looking at it: its window shows on the screen, and Wx is the app in front.
    lazy var isLookedAt: () -> Bool = { [weak self] in
        NSApp.isActive && self?.view.window?.occlusionState.contains(.visible) == true
    }
    /// The newest thing when it was last marked, so nothing is marked twice.
    private var markedThrough: String?

    /// A window stays open, so what arrives while you look at it is seen then
    /// (the popover marks everything when it closes).
    @objc func markSeenInWindow() {
        guard history == nil, staysOpen, isViewLoaded, view.window != nil, isLookedAt(),
              ((try? model.store.unreadActivityCount()) ?? 0) > 0,
              let newest = try? model.store.activity(limit: 1).first?.id, newest != markedThrough else { return }
        markedThrough = newest
        markAllRead()
    }

    @objc func showMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: String(localized: "Mark All as Read"), action: #selector(markAllRead), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: "Notification Settings…"), action: #selector(openSettings), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: menuButton.bounds.maxY + 4), in: menuButton)
    }

    @objc func openSettings() {
        if !staysOpen { view.window?.performClose(nil) }
        SettingsWindowController.show(model: model)
    }

    @objc func reload() {
        // The popover's own material shows through: nothing here paints a ground, and the
        // colours are the system's (vibrant on the material, light or dark as the app is).
        // Every text in the panel in the theme's font (rounded, serif, mono or grotesk), as the to-do rows.
        L.themeFont = model.palette.appearance.font
        titleLabel.font = L.font(13, .semibold)
        titleLabel.textColor = .labelColor
        menuButton.contentTintColor = .secondaryLabelColor
        divider.color = .separatorColor

        let feed = history.map { ActivityFeed.build(ActivityFeed.items(history: $0.entries)) } ?? ActivityFeed.build((try? model.store.activity()) ?? [])
        var rows: [Row] = feed.invitations.enumerated().map { .invitation($1, first: $0 == 0) }
        for (n, day) in feed.days.enumerated() {
            rows.append(.day(day, first: n == 0))
            for (i, event) in day.events.enumerated() {
                rows.append(.event(event, joined: i < day.events.count - 1))
            }
        }
        self.rows = rows.isEmpty ? [.empty] : rows
        table.reloadData()
        // As tall as what's in it, up to the design's 746.
        let content = (0..<self.rows.count).reduce(CGFloat(0)) { $0 + tableView(table, heightOfRow: $1) }
        preferredContentSize = NSSize(width: Self.width, height: min(746, max(220, L.headHeight + content + L.bottomInset)))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func lines(_ e: ActivityFeed.Event) -> [ActivityFeed.Line] { expanded.contains(e.id) ? e.allLines : e.lines }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .invitation(_, let first): (first ? 12 : 2) + L.cardHeight
        case .day(_, let first): L.dayHeight(first: first)
        case .event(let e, _): L.event(e, lines: lines(e), width: Self.width, palette: model.palette).height
        case .empty: 120
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let palette = model.palette
        switch rows[row] {
        case .empty:
            let empty = ActivityText.secondary(history == nil ? String(localized: "Nothing new.") : history?.loaded == true ? String(localized: "Nothing yet.") : String(localized: "Loading…"), font: L.font(13))
            empty.alignment = .center
            return empty
        case .day(let day, let first):
            let row = FlippedView()
            let label = ActivityText.secondary(Self.dayText(day), font: L.font(13, .semibold))
            label.frame = NSRect(x: L.margin - L.inset, y: L.dayTop(first: first), width: Self.width - 2 * L.margin, height: 16)
            row.addSubview(label)
            return row
        case .invitation(let item, let first):
            return invitationRow(item, top: first ? 12 : 2, palette: palette)
        case .event(let e, let joined):
            return eventRow(e, joined: joined, palette: palette)
        }
    }

    // MARK: Drawing an event

    private func eventRow(_ e: ActivityFeed.Event, joined: Bool, palette: Palette) -> NSView {
        let shown = lines(e)
        let layout = L.event(e, lines: shown, width: Self.width, palette: palette)
        let row = FlippedView()
        row.toolTip = "\((e.actorID.map(model.member)?.plain ?? "")) \(e.verb) \(e.place)"

        // The timeline: under the avatar, on to the next avatar of the day.
        if joined {
            let line = ActivityFill(frame: NSRect(x: L.avatarX + L.avatar / 2 - 0.5, y: L.avatar + 8, width: 1, height: layout.height - L.avatar - 8 - 5))
            line.color = ActivityColors.line
            row.addSubview(line)
        }
        let avatar = AvatarView(model: model, size: L.avatar)
        avatar.userID = e.actorID
        row.addSubview(avatar)
        NSLayoutConstraint.activate([
            avatar.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: L.avatarX),
            avatar.topAnchor.constraint(equalTo: row.topAnchor),
        ])

        // When, at the right, the name's size; the sentence up to 8 before it. No unread dot (the bell's badge says what's new).
        let time = ActivityText.secondary(Self.timeText(e.time), font: L.font(12, L.timeWeight))
        time.alignment = .right
        let timeWidth = ceil(time.fittingSize.width)
        time.frame = NSRect(x: Self.width - L.margin - timeWidth + 2.5, y: L.textTop, width: timeWidth, height: 15)
        row.addSubview(time)
        let sentence = sentence(actor: e.actorID, via: e.via, verb: e.verb, place: placeInSentence(e), size: 12, palette: palette)
        sentence.frame = NSRect(x: L.textX - L.inset, y: L.textTop, width: time.frame.minX + L.inset - 8 - L.textX, height: 15)
        row.addSubview(sentence)

        for card in layout.cards {
            let view = ActivityTodoCard(title: card.line.text, done: card.line.done, palette: palette, detail: card.line.detail, box: card.line.taskID != nil)
            view.frame = card.frame
            let task = card.line.taskID
            view.onClick = { [weak self] in self?.openAndClose(list: e.listID, task: task) }
            view.menu = historyMenu(card.line)
            row.addSubview(view)
        }
        if let ref = layout.reference {
            // A comment: its to-do (box and title), then the comment in a bubble, joined by an elbow.
            // A message in a list's chat: the same, with the list and its icon.
            let line = shown.first
            let box = e.messageID == nil ? ActivityCheckbox(on: line?.done ?? false, palette: palette) : Self.listIcon()
            box.frame = ref.box
            row.addSubview(box)
            let title = ActivityText(wrappingLabelWithString: e.place)
            title.font = L.font(13)
            title.textColor = .labelColor
            // Two lines at most, the second ending in "…".
            title.maximumNumberOfLines = 2
            title.lineBreakMode = .byWordWrapping
            title.cell?.truncatesLastVisibleLine = true
            title.frame = ref.title.offsetBy(dx: -L.inset, dy: 0)
            title.frame.size.width += L.inset
            title.toolTip = e.place
            row.addSubview(title)
            let connector = ActivityConnector(frame: ref.connector)
            connector.color = ActivityColors.line
            row.addSubview(connector)
            let bubble = ActivityBubble(text: line?.text ?? "", palette: palette)
            bubble.frame = ref.bubble
            bubble.onClick = { [weak self] in self?.openEvent(e) }
            bubble.menu = line.flatMap { historyMenu($0) }
            row.addSubview(bubble)
        }
        if let link = layout.link {
            let control = ActivityLink(symbol: link.symbol, text: link.text, trailing: link.trailing, palette: palette, accent: false)
            control.frame = link.frame
            switch link.action {
            case .open: control.onClick = { [weak self] in self?.openEvent(e) }
            case .toggle: control.onClick = { [weak self] in self?.toggle(e) }
            }
            row.addSubview(control)
        }
        return row
    }

    /// A comment's to-do (or a message's list) is under it, so its sentence names no place.
    func placeInSentence(_ e: ActivityFeed.Event) -> String {
        [.commented, .mentioned, .answered].contains(e.kind) ? "" : e.place
    }

    /// Beside a list's name, where a to-do has its box.
    private static func listIcon() -> NSImageView {
        let icon = NSImageView(image: NSImage.icon("list.bullet", pointSize: 12, weight: .regular) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        icon.imageScaling = .scaleProportionallyDown
        icon.setAccessibilityElement(false)
        return icon
    }

    /// "Name verb place" on one line: three labels, so the verb is a plain grey label like every other
    /// grey text here (in one attributed field, an emoji in the place makes it draw darker).
    private func sentence(actor: String?, via: String? = nil, verb: String, place: String, size: CGFloat, palette: Palette) -> NSView {
        // An agent's name, then whose it is in grey ("Claude" Ann).
        let who = actor.map(model.member) ?? MemberName(name: model.userName(actor), isAgent: false, ownerName: nil)
        let text = ActivitySentence(name: who.name, owner: who.owner, via: via, verb: verb, place: place, size: size)
        if who.spoken != who.name {
            text.name.setAccessibilityLabel(who.spoken + (via.map { " via " + $0 } ?? ""))
        }
        return text
    }

    /// Pinned: a card like a to-do's, the avatar at the day's x, Join on the right.
    private func invitationRow(_ item: Store.ActivityItem, top: CGFloat, palette: Palette) -> NSView {
        let row = FlippedView()
        let card = ActivityTodoCard(title: "", done: false, palette: palette)
        card.frame = NSRect(x: 8, y: top, width: Self.width - 16, height: L.cardHeight)
        row.addSubview(card)
        let avatar = AvatarView(model: model, size: L.avatar)
        avatar.userID = item.actorID
        row.addSubview(avatar)
        NSLayoutConstraint.activate([
            avatar.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: L.avatarX),
            avatar.topAnchor.constraint(equalTo: row.topAnchor, constant: top + (L.cardHeight - L.avatar) / 2),
        ])
        let join = NSButton(title: String(localized: "Join"), target: self, action: #selector(join(_:)))
        join.isBordered = false
        join.wantsLayer = true
        join.layer?.cornerRadius = 12
        join.layer?.backgroundColor = ActivityColors.accent(palette).cgColor
        join.attributedTitle = NSAttributedString(string: String(localized: "Join"), attributes: [.font: L.font(12, .semibold), .foregroundColor: NSColor.white])
        join.tag = rows.firstIndex { if case .invitation(let i, _) = $0 { i.id == item.id } else { false } } ?? 0
        join.frame = NSRect(x: Self.width - L.margin - 48, y: top + (L.cardHeight - 24) / 2, width: 48, height: 24)
        row.addSubview(join)
        let verb = String(localized: "invited you to"), place = item.listTitle ?? item.text
        let text = sentence(actor: item.actorID, verb: verb, place: place, size: 12, palette: palette)
        text.frame = NSRect(x: L.textX, y: top + (L.cardHeight - 15) / 2, width: join.frame.minX - 8 - L.textX, height: 15)
        row.addSubview(text)
        row.toolTip = "\((item.actorID.map(model.member)?.plain ?? "")) \(verb) \(place)"
        // Right-click: Report or Block… whoever sent it.
        if let id = item.membershipID {
            let menu = NSMenu()
            let model = model
            if let report = ReportDialog.item(TaskListViewController.invitationPrompt(id, model: model), model: model, blocked: { model.leaveInvitation(id) }) {
                menu.addItem(report)
                row.menu = menu
            }
        }
        return row
    }

    static func timeText(_ time: ActivityFeed.Time) -> String {
        switch time {
        case .relative(let text): text
        }
    }

    static func dayText(_ day: ActivityFeed.Day) -> String {
        switch day.label {
        case .today: String(localized: "Today")
        case .yesterday: String(localized: "Yesterday")
        case .date: day.start.formatted(.dateTime.weekday(.wide).month(.wide).day())
        }
    }

    // MARK: Clicks

    /// A sentence opens the to-do it's on (comments), its list, or the list's chat.
    @objc func open() {
        let row = table.clickedRow
        guard row >= 0, row < rows.count, case .event(let e, _) = rows[row] else { return }
        openEvent(e)
    }

    func openEvent(_ e: ActivityFeed.Event) { openAndClose(list: e.listID, task: e.taskID, chat: e.messageID != nil) }

    func openAndClose(list: String?, task: String?, chat: Bool = false) {
        guard let list, model.list(list) != nil else { return }
        let app = NSApp.delegate as? AppDelegate
        // A chat in a window of its own comes forward.
        if chat, app?.showChatWindow(listID: list) == true {
            if !staysOpen { view.window?.performClose(nil) }
            return
        }
        // In a window of its own, the main window can be closed or behind others: it comes forward.
        if staysOpen, let app { return app.show(list: list, task: task, chat: chat, near: model) }
        if chat { model.open(chat: list) } else if let task { model.open(task, in: list) } else { model.selection = .list(list) }
        if !staysOpen { view.window?.performClose(nil) }
    }

    // MARK: Going back (a history)

    /// A history card's menu (right-click): Restore This Version, and in a list's, Restore List to Here….
    /// None on the newest entry: it's how things are now.
    func historyMenu(_ line: ActivityFeed.Line) -> NSMenu? {
        guard let history, let id = line.historyID, let i = history.entries.firstIndex(where: { $0.id == id }), i > 0 else { return nil }
        let menu = NSMenu()
        if history.entries[i].restorable {
            let item = menu.addItem(withTitle: String(localized: "Restore This Version"), action: #selector(restoreEntry(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.toolTip = String(localized: "Put it back the way it was after this change.")
        }
        if case .list = history.subject {
            let item = menu.addItem(withTitle: String(localized: "Restore List to Here…"), action: #selector(restoreList(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
        }
        return menu.items.isEmpty ? nil : menu
    }

    @objc func restoreEntry(_ sender: NSMenuItem) {
        guard let history, let entry = history.entries.first(where: { $0.id == sender.representedObject as? String }) else { return }
        history.restore(entry, false)
    }

    @objc func restoreList(_ sender: NSMenuItem) {
        guard let history, let entry = history.entries.first(where: { $0.id == sender.representedObject as? String }) else { return }
        history.restore(entry, true)
    }

    func toggle(_ e: ActivityFeed.Event) {
        if expanded.contains(e.id) { expanded.remove(e.id) } else { expanded.insert(e.id) }
        reload()
    }

    /// Join on a pinned invitation: what Accept in the sidebar does. A list opens; a folder's lists arrive.
    @objc func join(_ sender: NSButton) {
        guard sender.tag < rows.count, case .invitation(let item, _) = rows[sender.tag], let id = item.membershipID else { return }
        let model = model
        if let list = item.listID {
            model.perform({ try await $0.acceptInvite(membershipID: id) }, then: { model.selection = .list(list) })
            return
        }
        Task {
            do {
                try await model.engine.acceptFolderInvite(membershipID: id)
                try await model.engine.sync()
                await model.coordinator.nudge()
            } catch {
                model.present(error)
            }
        }
    }
}

/// The activity popover's numbers, and
/// where everything in an event goes. Row y is from the avatar's top; the
/// sentence's text starts 3 below it.
enum ActivityLayout {
    static let headHeight: CGFloat = 40, margin: CGFloat = 20, bottomInset: CGFloat = 7
    static let avatarX: CGFloat = 20, avatar: CGFloat = 24, textX: CGFloat = 56, textTop: CGFloat = 3
    static let cardHeight: CGFloat = 38, cardGap: CGFloat = 2, cardsTop: CGFloat = 22
    static let referenceTop: CGFloat = 25, referenceX: CGFloat = 83, referenceGap: CGFloat = 10
    static let bubblePadding: CGFloat = 10, bubbleLines = 3
    /// "N comments ›" and "Show N more": footnotes, 6 under the bubble or the last card, 13 high, lined
    /// up with what they belong to: the bubble's text (93), the cards' boxes (66).
    static let cardInset: CGFloat = 10
    static let noteGap: CGFloat = 6, noteHeight: CGFloat = 13
    /// From the bottom of one event to the next one's text (or the next day's name).
    static let eventGap: CGFloat = 16
    /// The time's weight: 450, between regular and medium.
    static let timeWeight = NSFont.Weight(0.1)

    /// The theme's font style, set as the panel reloads (the to-do rows draw with the same: `Palette.font`).
    nonisolated(unsafe) static var themeFont: Theme.Font = .grotesk
    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { Palette.font(themeFont, size, weight) }

    /// A day's name: 13 under the divider (the first) or 16 under the event above (whose row
    /// ends 13 under it); the next event's text 17 under the name.
    static func dayTop(first: Bool) -> CGFloat { first ? 13 : textTop }
    static func dayHeight(first: Bool) -> CGFloat { dayTop(first: first) + 16 + 17 - textTop - (first ? 1 : 0) }
    /// An NSTextField draws its text 2 in from its frame: frames start 2 left of where the text goes.
    static let inset: CGFloat = 2

    struct Card { let line: ActivityFeed.Line; let frame: NSRect }
    struct Reference { let box: NSRect; let title: NSRect; let connector: NSRect; let bubble: NSRect }
    struct Link {
        enum Action { case open, toggle }
        let symbol: String, text: String, trailing: String?, frame: NSRect, action: Action
    }
    struct Event { var cards: [Card] = []; var reference: Reference?; var link: Link?; var height: CGFloat = 0 }

    static func event(_ e: ActivityFeed.Event, lines: [ActivityFeed.Line], width: CGFloat, palette: Palette) -> Event {
        var out = Event()
        let right = width - margin
        var bottom = textTop + 15
        switch e.kind {
        case .commented, .mentioned, .answered:
            // The to-do (or the list): a 16 box (as on the cards) centred where the design has its 18, its title at 83 (up to two lines).
            let titleWidth = right - referenceX
            let titleHeight = min(32, ceil(NSAttributedString(string: e.place, attributes: [.font: font(13)])
                .boundingRect(with: NSSize(width: titleWidth, height: 100), options: [.usesLineFragmentOrigin]).height))
            let top = textTop + referenceTop
            let box = NSRect(x: textX + 1, y: top + 1, width: 16, height: 16)
            let title = NSRect(x: referenceX, y: top, width: titleWidth, height: max(16, titleHeight))
            let bubbleTop = top + max(16, titleHeight) + referenceGap
            let bubbleText = ActivityBubble.text(lines.first?.text ?? "", palette: palette)
            let textHeight = ceil(bubbleText.boundingRect(with: NSSize(width: right - referenceX - 2 * bubblePadding, height: 1000), options: [.usesLineFragmentOrigin]).height)
            let bubbleHeight = min(textHeight, CGFloat(bubbleLines) * ActivityBubble.lineHeight) + 2 * bubblePadding
            let bubble = NSRect(x: referenceX, y: bubbleTop, width: right - referenceX, height: bubbleHeight)
            // The elbow: from 6 under the box down, round into the bubble's first line, 4.5 short of it.
            let elbowY = bubbleTop + bubblePadding + ActivityBubble.lineHeight / 2
            let connector = NSRect(x: box.midX, y: box.maxY + 6, width: referenceX - 4.5 - box.midX, height: elbowY - box.maxY - 6)
            out.reference = Reference(box: box, title: title, connector: connector, bubble: bubble)
            bottom = bubble.maxY
            if e.comments > 0 || e.messageID != nil {
                let text = e.messageID != nil ? String(localized: "Chat") : e.comments == 1 ? String(localized: "1 comment") : String(localized: "\(e.comments) comments")
                out.link = Link(symbol: "bubble.left", text: text, trailing: "chevron.right",
                                frame: NSRect(x: referenceX + bubblePadding, y: bottom + noteGap, width: right - referenceX - bubblePadding, height: noteHeight), action: .open)
                bottom += noteGap + noteHeight
            }
        case .joined, .invited:
            break
        case .created, .completed, .assigned, .deleted, .changed:
            var y = textTop + cardsTop
            for line in lines {
                out.cards.append(Card(line: line, frame: NSRect(x: textX, y: y, width: right - textX, height: cardHeight)))
                bottom = y + cardHeight
                y = bottom + cardGap
            }
            if e.more > 0 {
                let open = lines.count > e.lines.count
                out.link = Link(symbol: open ? "chevron.up" : "chevron.down",
                                text: open ? String(localized: "Show less") : String(localized: "Show \(e.more) more"), trailing: nil,
                                frame: NSRect(x: textX + cardInset, y: bottom + noteGap, width: right - textX - cardInset, height: noteHeight), action: .toggle)
                bottom += noteGap + noteHeight
            }
        }
        // To the next avatar: 16 to its text, less the 3 its avatar starts above.
        out.height = bottom + eventGap - textTop
        return out
    }
}

/// A filled rectangle in a theme colour: the divider, the timeline.
final class ActivityFill: NSView {
    var color: NSColor = .separatorColor { didSet { needsDisplay = true } }
    override var allowsVibrancy: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        bounds.fill()
    }
}

/// The activity's colours on the popover's material. The system fills (quaternarySystemFill
/// and the like) are made for vibrant blending and are all but invisible in light, so
/// the shapes use the label colour (black in light, white in dark) at a low alpha, drawn
/// without vibrancy; the text keeps the system's vibrant label colours.
enum ActivityColors {
    static func label(light: CGFloat, dark: CGFloat) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: dark) : NSColor(white: 0, alpha: light) }
    }
    /// A card or bubble: 6% in light, 8% in dark (no outline).
    static let fill = label(light: 0.06, dark: 0.08)
    /// An empty box: a step darker than the card it's on (no outline).
    static let box = label(light: 0.08, dark: 0.14)
    /// The timeline and a comment's elbow.
    static let line = label(light: 0.12, dark: 0.18)

    /// The accent (Join): the theme's link colour where it stands out on the
    /// material (3:1 against it), else the secondary label colour (Classic's grey link on dark).
    static func accent(_ palette: Palette) -> NSColor {
        guard let c = palette.link.usingColorSpace(.sRGB) else { return .secondaryLabelColor }
        func lum(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let l = 0.2126 * lum(c.redComponent) + 0.7152 * lum(c.greenComponent) + 0.0722 * lum(c.blueComponent)
        let ground: CGFloat = palette.dark ? lum(0.17) : lum(0.96)
        let ratio = (max(l, ground) + 0.05) / (min(l, ground) + 0.05)
        return ratio >= 3 ? palette.link : .secondaryLabelColor
    }

    /// A to-do card or a comment's bubble: the fill alone, no outline. Done: at 60%.
    static func card(in bounds: NSRect, faded: Bool) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12)
        NSGraphicsContext.current?.saveGraphicsState()
        if faded { NSGraphicsContext.current?.cgContext.setAlpha(0.6) }
        fill.setFill()
        path.fill()
        NSGraphicsContext.current?.restoreGraphicsState()
    }
}

/// Clicked: the closure, not the table's row.
class ActivityClickable: NSView {
    var onClick: (() -> Void)?
    nonisolated override var isFlipped: Bool { true }
    /// Its fill composites over the material like any translucent colour (vibrant blending draws it opaque).
    override var allowsVibrancy: Bool { false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func resetCursorRects() { if onClick != nil { addCursorRect(bounds, cursor: .pointingHand) } }
}

/// The theme's checkbox, 18 (as the list's rows draw it).
final class ActivityCheckbox: NSView, DumpDescribed {
    let on: Bool, palette: Palette
    override var allowsVibrancy: Bool { false }
    init(on: Bool, palette: Palette) {
        self.on = on
        self.palette = palette
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    nonisolated override var isFlipped: Bool { true }
    /// Checked: the theme's box, as in the list. Empty: a fill a step darker than the card, no outline.
    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.width * 7 / 24
        guard !on else {
            palette.solidBase.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            palette.onSolid.setFill()
            return ThemeCheckbox.xPath(in: bounds).fill()
        }
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
        ActivityColors.box.setFill()
        box.fill()
    }
    var dumpDescription: String { on ? "checked" : "unchecked" }
}

/// A to-do under an event: a card 38 high, radius 12, its 16 box at 10 and its
/// title (13 medium) at 34 on one line. Done: the card at 60%, the box checked, the title struck through.
/// In a history, what changed follows the title in grey ("starred"), and a list's own line has no box.
final class ActivityTodoCard: ActivityClickable {
    let done: Bool, palette: Palette
    init(title: String, done: Bool, palette: Palette, detail: String? = nil, box hasBox: Bool = true) {
        self.done = done
        self.palette = palette
        super.init(frame: .zero)
        guard !title.isEmpty else { return }
        let box = ActivityCheckbox(on: done, palette: palette)
        box.frame = NSRect(x: 10, y: 11, width: 16, height: 16)
        box.autoresizingMask = []
        box.isHidden = !hasBox
        addSubview(box)
        let oneLine = NSMutableParagraphStyle()
        oneLine.lineBreakMode = .byTruncatingTail
        var attributes: [NSAttributedString.Key: Any] = [.font: ActivityLayout.font(13), .foregroundColor: done ? NSColor.secondaryLabelColor : NSColor.labelColor, .paragraphStyle: oneLine]
        if done {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attributes[.strikethroughColor] = NSColor.secondaryLabelColor
        }
        let text = NSMutableAttributedString(string: title, attributes: attributes)
        if let detail, !detail.isEmpty {
            text.append(NSAttributedString(string: "  " + detail, attributes: [.font: ActivityLayout.font(13), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: oneLine]))
        }
        let label = ActivityText(labelWithAttributedString: text)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.toolTip = detail.map { "\(title): \($0)" } ?? title
        label.autoresizingMask = [.width]
        label.frame = NSRect(x: 34 - ActivityLayout.inset, y: 10.5, width: 0, height: 17)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        if let label = subviews.last as? NSTextField { label.frame.size.width = bounds.width - 34 - 10 + ActivityLayout.inset }
    }
    override func draw(_ dirtyRect: NSRect) {
        ActivityColors.card(in: bounds, faded: done)
    }
}

/// A comment under its to-do: a bubble, radius 12, the text 13 regular (line 17) inside 10 of padding, up to three lines.
final class ActivityBubble: ActivityClickable {
    static let lineHeight: CGFloat = 17
    let palette: Palette

    static func text(_ text: String, palette: Palette) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: text, attributes: [.font: ActivityLayout.font(13), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
    }

    init(text: String, palette: Palette) {
        self.palette = palette
        super.init(frame: .zero)
        let label = ActivityText(labelWithAttributedString: Self.text(text, palette: palette))
        label.maximumNumberOfLines = ActivityLayout.bubbleLines
        label.cell?.wraps = true
        label.cell?.truncatesLastVisibleLine = true
        label.toolTip = text
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let p = ActivityLayout.bubblePadding
        // A label's text sits 2 in from its frame.
        subviews.first?.frame = bounds.insetBy(dx: p - ActivityLayout.inset, dy: p)
    }
    override func draw(_ dirtyRect: NSRect) {
        ActivityColors.card(in: bounds, faded: false)
    }
}

/// From a comment's to-do down and round (radius 8) into the bubble: 1 wide.
final class ActivityConnector: NSView {
    var color: NSColor = .separatorColor
    override var allowsVibrancy: Bool { false }
    nonisolated override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath()
        let x: CGFloat = 0.5, r: CGFloat = 8
        path.move(to: NSPoint(x: x, y: 0))
        path.line(to: NSPoint(x: x, y: bounds.maxY - 0.5 - r))
        path.curve(to: NSPoint(x: x + r, y: bounds.maxY - 0.5), controlPoint1: NSPoint(x: x, y: bounds.maxY - 0.5 - r * 0.45),
                   controlPoint2: NSPoint(x: x + r * 0.45, y: bounds.maxY - 0.5))
        path.line(to: NSPoint(x: bounds.maxX, y: bounds.maxY - 0.5))
        path.lineWidth = 1
        color.setStroke()
        path.stroke()
    }
}

/// "Show 5 more" and "2 comments ›": footnotes, 11 regular, 10 symbols 4 apart, 13 high; Show more
/// in the accent (secondary where the theme's is too faint), the comments secondary.
final class ActivityLink: ActivityClickable {
    init(symbol: String, text: String, trailing: String?, palette: Palette, accent: Bool) {
        super.init(frame: .zero)
        let note = true
        let colour = accent ? ActivityColors.accent(palette) : NSColor.secondaryLabelColor
        let iconSize: CGFloat = note ? 10 : 15, gap: CGFloat = note ? 4 : 6
        func icon(_ name: String) -> NSImageView {
            let view = NSImageView(image: NSImage.icon(name, pointSize: note ? 9 : 12, weight: note ? .medium : .semibold) ?? NSImage())
            view.contentTintColor = colour
            view.imageScaling = .scaleNone
            return view
        }
        let height: CGFloat = note ? 13 : 16
        let lead = icon(symbol)
        lead.frame = NSRect(x: 0, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
        addSubview(lead)
        let label = accent ? ActivityText(labelWithString: text) : ActivityText.secondary(text, font: ActivityLayout.font(11))
        label.font = note ? ActivityLayout.font(11) : ActivityLayout.font(13, .medium)
        label.textColor = colour
        let width = ceil(label.fittingSize.width)
        let x = iconSize + gap - ActivityLayout.inset
        label.frame = NSRect(x: x, y: 0, width: width, height: height)
        addSubview(label)
        if let trailing {
            let tail = icon(trailing)
            tail.frame = NSRect(x: x + width + gap - 2, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
            addSubview(tail)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Under the popover's content, its arrow included.
final class ActivityMaterialView: NSVisualEffectView {
    static let materials: [String: NSVisualEffectView.Material] = [
        "sheet": .sheet, "menu": .menu, "popover": .popover, "windowBackground": .windowBackground,
        "contentBackground": .contentBackground, "hudWindow": .hudWindow, "underWindowBackground": .underWindowBackground,
        "headerView": .headerView, "sidebar": .sidebar,
    ]
    static var chosen: NSVisualEffectView.Material {
        UserDefaults.standard.string(forKey: "ActivityMaterial").flatMap { materials[$0] } ?? .sheet
    }
}

/// Every text in the activity: a plain label, vibrant on the material like the symbols beside it.
/// Grey text (verbs, times, day names, footnotes, done titles, the empty state) is
/// `ActivityText.secondary`, so it is one colour drawn one way everywhere.
final class ActivityText: NSTextField {
    static func secondary(_ string: String, font: NSFont) -> ActivityText {
        let label = ActivityText(labelWithString: string)
        label.font = font
        label.textColor = .secondaryLabelColor
        return label
    }
}

/// "Name verb place": the name and the place primary, the verb grey (`ActivityText.secondary`), 4 apart;
/// the place truncates first, then the verb.
final class ActivitySentence: NSView {
    let name: ActivityText, verb: ActivityText, place: ActivityText?
    nonisolated override var isFlipped: Bool { true }
    /// `owner`: an agent's, whose it is, after `name` in grey and the regular weight ("Claude" Ann);
    /// `via`: after that, as the name ("via ChatGPT").
    init(name: String, owner: String? = nil, via: String? = nil, verb: String, place: String, size: CGFloat) {
        self.name = ActivityText(labelWithString: name)
        self.name.font = ActivityLayout.font(size, .semibold)
        self.name.textColor = .labelColor
        if owner != nil || via != nil {
            let text = NSMutableAttributedString(string: name, attributes: [.font: ActivityLayout.font(size, .semibold), .foregroundColor: NSColor.labelColor])
            if let owner { text.append(NSAttributedString(string: " " + owner, attributes: [.font: ActivityLayout.font(size), .foregroundColor: NSColor.secondaryLabelColor])) }
            if let via { text.append(NSAttributedString(string: " via " + via, attributes: [.font: ActivityLayout.font(size, .semibold), .foregroundColor: NSColor.labelColor])) }
            self.name.attributedStringValue = text
        }
        self.verb = ActivityText.secondary(verb, font: ActivityLayout.font(size))
        self.place = place.isEmpty ? nil : ActivityText(labelWithString: place)
        self.place?.font = ActivityLayout.font(size)
        self.place?.textColor = .labelColor
        super.init(frame: .zero)
        for label in [self.name, self.verb] + (self.place.map { [$0] } ?? []) {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            addSubview(label)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        // Each label's text sits 2 in from its frame: frames overlap by 4 so the words are a space apart.
        var x: CGFloat = 0
        for label in [name, verb] + (place.map { [$0] } ?? []) {
            let width = min(ceil(label.fittingSize.width), max(0, bounds.width - x))
            label.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width - 4 + 3.5
        }
    }
}


final class SettingsWindowController: NSWindowController {
    static var shared: SettingsWindowController?
    let model: AppModel
    var controls: [String: NSControl] = [:]
    /// Account: its parts, and what the server last said about the account (AccountPane).
    let account = AccountParts()
    private var accountChanged: NSObjectProtocol?
    /// Settings ▸ Lists: smart lists and saved searches, and what each looks for (ListsPane.swift).
    lazy var lists = ListsPane(model: model) { [weak self] in self?.refitPane(of: $0) }
    lazy var themeGrid = ThemeGrid(model: model)
    lazy var appIcons = AppIconRow(model: model)
    // Settings ▸ Agents: its own pane (AgentsPaneController), drawn from Agents' state and this window's session.
    lazy var agentsPane = AgentsPaneController(model: model)
    /// Settings ▸ Support Us, or Other Devices without tips (SupportPane.swift).
    lazy var supportPane = SupportPaneController(server: model.account.server) { [weak self] in self?.isGuest == true }
    /// Notifications ▸ Push notifications: this Mac's state and the one thing to do about it (PushSetting).
    let pushStatus = NSTextField(labelWithString: "")
    let pushButton = NSButton(title: "", target: nil, action: nil)
    var pushAction: PushSetting.Action?

    static func show(model: AppModel) {
        if shared?.model !== model { shared = SettingsWindowController(model: model) }
        shared?.showWindow(nil)
        shared?.window?.makeKeyAndOrderFront(nil)
        shared?.loadSupport()
    }

    /// Opens the pane named so.
    func choose(pane: String) {
        guard let tabs = window?.contentViewController as? NSTabViewController, let i = tabs.tabViewItems.firstIndex(where: { $0.label == pane }) else { return }
        tabs.selectedTabViewItemIndex = i
    }

    /// Settings ▸ Agents, at this agent (how to start it).
    func choose(agent id: String) {
        choose(pane: "Agents")
        agentsPane.choose(.agent(id))
    }

    /// Settings ▸ Agents ▸ Add Agent, for this list or folder (New Agent… in its Share sheet).
    func addAgent(to place: AgentPlace) {
        choose(pane: "Agents")
        agentsPane.add(to: place)
    }

    init(model: AppModel) {
        self.model = model
        // The standard Mac settings window: a toolbar of panes, each sized to
        // its contents (the window resizes as you switch).
        let tabs = SettingsTabs()
        tabs.tabStyle = .toolbar
        // No animation: the pane and its size are there at once, as under the checks. During a crossfade
        // (which lets clicks through) the old pane's controls are still in the window, and a click
        // can land on one of them.
        tabs.transitionOptions = []
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.title = String(localized: "Settings")
        super.init(window: window)

        func add(_ view: NSView, _ title: String, _ symbol: String) {
            let controller = NSViewController()
            controller.view = view
            controller.title = title
            view.layoutSubtreeIfNeeded()
            controller.preferredContentSize = view.fittingSize
            let item = NSTabViewItem(viewController: controller)
            item.label = title
            item.image = NSImage.settingsTab(symbol, title)
            tabs.addTabViewItem(item)
        }
        add(generalPane(), String(localized: "General"), "slider.horizontal.3")
        add(ScrollingPane(lists.view), String(localized: "Lists"), "list.bullet")
        add(appearancePane(), String(localized: "Appearance"), "swatchpalette")
        add(notificationsPane(), String(localized: "Notifications"), "bell")
        // Your agents: Claude or ChatGPT as members of your lists, in a sidebar with + and −, the chosen
        // one's settings beside it. The iPhone has a list you tap into.
        do {
            let item = NSTabViewItem(viewController: agentsPane)
            item.label = String(localized: "Agents")
            item.image = NSImage.settingsTab("hexagon", item.label)
            tabs.addTabViewItem(item)
        }
        add(accountPane(), String(localized: "Account"), "person.crop.circle")
        supportPane.resized = { [weak self] in self?.refitPane(of: $0) }
        window.center()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .storeDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(agentsReload), name: Agents.didChange, object: nil)
        // A device signed in or out, an email added: not in the store, so the server says so.
        accountChanged = NotificationCenter.default.addObserver(forName: .wxAccountChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.window?.isVisible == true { self?.loadAccount() } }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(settingsWillClose(_:)), name: NSWindow.willCloseNotification, object: window)
        // Push notifications: after a change here, and on coming back from System Settings.
        NotificationCenter.default.addObserver(self, selector: #selector(pushChanged), name: .pushDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(pushChanged), name: NSWindow.didBecomeKeyNotification, object: window)
        reload()
        agentsReload()
        loadAccount(options: true)
    }

    // MARK: Settings ▸ Agents

    @objc func agentsReload() { agentsPane.reload() }

    func copy(_ text: String) {
        Checks.pasteboard.clearContents()
        Checks.pasteboard.setString(text, forType: .string)
    }

    static func describe(_ error: Error) -> String { UserFacingError.words(for: error) }

    /// Closing Settings ends what it showed once: reopened, it starts afresh.
    @objc func settingsWillClose(_ note: Notification) {
        agentsPane.reset()
        supportPane.reset()
        lists.reset()
        closeSheet()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc func reload() {
        drawAccount()
        // Emails and devices are the server's to say: asked again while Settings shows.
        if window?.isVisible == true { loadAccount() }
        for (key, control) in controls {
            if key == "name" {
                if control.currentEditor() == nil { control.stringValue = ((try? model.store.fetch(UserRecord.self, id: model.me)) ?? nil)?.name ?? "" }
                continue
            }
            // A pop-up is an NSButton too, so it's looked for first.
            if let popup = control as? SettingPopUp { popup.redraw() }
            else if let box = control as? NSButton { box.state = (try? model.store.setting(key)) == "true" ? .on : .off }
        }
        refreshPush()
        themeGrid.draw(selected: model.palette.appearance.theme.name, dark: model.palette.dark, fontChoice: model.palette.appearance.fontChoice)
        appIcons.draw(AppIcon.choice, theme: model.palette.appearance.theme, dark: model.palette.dark)
        lists.reload()
    }

    @objc func pushChanged() { refreshPush() }

    @objc func pushButtonPressed() {
        guard let pushAction else { return }
        Notifications.perform(pushAction, transport: model.transport)
    }

    /// Redraws Push notifications from the system's permission, the server and this Mac's choice.
    func refreshPush() {
        let transport = model.transport
        Task { @MainActor in
            let permission = await Notifications.permission()
            let serverOn = await transport.pushOn
            let registered = await transport.pushRegistered
            let (status, action) = PushSetting.state(permission: permission, serverOn: serverOn, wanted: PushSetting.wanted, registered: registered, failure: Notifications.pushFailure)
            pushStatus.stringValue = Notifications.words(status)
            pushAction = action
            pushButton.isHidden = action == nil
            if let action { pushButton.title = Notifications.title(action) }
            refitPane(of: pushStatus)
        }
    }

    @objc func previewSound() { Sounds.preview(model.palette.appearance.sound) }

    @objc func pickCaptureHotKey(_ sender: NSPopUpButton) {
        GlobalHotKey.choiceID = sender.selectedItem?.representedObject as? String ?? "off"
        GlobalHotKey.apply { (NSApp.delegate as? AppDelegate)?.model }
    }

    @objc func toggleSnapshots(_ sender: NSButton) { SharedInbox.snapshotsOn = sender.state == .on }

    @objc func allowReadingSelections(_ sender: NSButton) {
        _ = Capture.canReadSelections(prompt: true)
    }

    @objc func toggled(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        let value = sender.state == .on ? "true" : "false"
        model.perform { try await $0.setSetting(key, value) }
    }

    @objc func picked(_ sender: NSPopUpButton) {
        guard let key = sender.identifier?.rawValue, let value = sender.selectedItem?.representedObject as? String else { return }
        model.perform { try await $0.setSetting(key, value) }
    }

    @objc func renamed(_ sender: NSTextField) {
        let name = sender.stringValue.trimmingCharacters(in: .whitespaces)
        let stored = ((try? model.store.fetch(UserRecord.self, id: model.me)) ?? nil)?.name ?? ""
        // Emptied, or as it was: the stored name, and nothing to save.
        guard !name.isEmpty, name != stored else { sender.stringValue = stored; return }
        model.perform { try await $0.rename(to: name) }
    }

    @objc func exportData(_ sender: Any?) { Exporter.run(model: model) }

    @objc func downloadBackup() { Importer.downloadBackup(model: model) }

    @objc func importData() { Importer.importFiles(model: model) }


    @objc func changePicture() { model.chooseAvatar(in: window) }

    /// Self-hosting: sign out here and sign in to another server.
    @objc func switchServer() {
        guard Prompt.confirm(String(localized: "Sign in to another server?"),
                             message: String(localized: "This Mac forgets your lists here (anything not synced yet is lost) and asks for the other server's address."),
                             button: String(localized: "Sign Out and Switch"))
        else { return }
        window?.close()
        (NSApp.delegate as? AppDelegate)?.forgetAndSignIn(toAnotherServer: true)
    }

    /// Makes a calendar feed URL and opens it in Calendar (webcal://).
    @objc func subscribeCalendar() {
        guard Prompt.confirm(String(localized: "Subscribe to your to-dos in Calendar?"),
                             message: String(localized: "To-dos with due dates appear as all-day events. Subscribing again replaces the previous link."),
                             button: "Subscribe") else { return }
        let model = model
        Task {
            do {
                let url = try await model.engine.calendarFeedURL()
                var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
                parts?.scheme = "webcal"
                if let webcal = parts?.url { NSWorkspace.shared.open(webcal) }
            } catch {
                model.present(error)
            }
        }
    }

    /// A guest adds an email: the account and everything in it stay.
    @objc func addEmail() {
        let model = model
        Task {
            guard let email = await Dialog.run({ Prompt.text(String(localized: "Add your email"), message: String(localized: "Keeps your lists, and lets you share them and use other devices. We'll email you a code."), placeholder: "you@example.com") }) else { return }
            do {
                let sent = try await model.engine.requestEmailCode(email)
                // Dialog.run: shown from inside this Task, it would hold the app up until it closes.
                let message = sent.message ?? String(localized: "We sent a code to \(email).")
                guard let code = await Dialog.run({ Prompt.text(String(localized: "Enter the code from your email"), message: message, placeholder: "123456", initial: sent.devCode ?? "") }) else { return }
                try await model.engine.addEmail(email, code: code)
                var account = model.account
                account.email = email
                try? account.save()
                window?.close()
            } catch { model.present(error) }
        }
    }

    /// The pane's size follows its rows (an email added or removed).
    func refitPane(of view: NSView) {
        guard let tabs = window?.contentViewController as? SettingsTabs,
              let pane = tabs.tabViewItems.compactMap(\.viewController).first(where: { $0.isViewLoaded && view.isDescendant(of: $0.view) }) else { return }
        let container = pane.view
        container.layoutSubtreeIfNeeded()
        pane.preferredContentSize = container.fittingSize
        if tabs.tabViewItems[safe: tabs.selectedTabViewItemIndex]?.viewController === pane { tabs.fitSelectedPane() }
    }

    @objc func deleteAccount() {
        let isGuest = ((try? model.store.me()) ?? nil)?.isGuest == true
        guard Prompt.confirm(DeleteAccountQuestion.title,
                             message: DeleteAccountQuestion.message(isGuest: isGuest) + " Export first if you want a copy.",
                             button: isGuest ? "Delete Account" : "Continue") else { return }
        let model = model
        Task {
            do {
                if isGuest {
                    try await model.engine.deleteGuestAccount()
                    window?.close()
                    (NSApp.delegate as? AppDelegate)?.forgetAndSignIn()
                    return
                }
                // A code from your email confirms it (a device left signed in can't delete you).
                let sent = try await model.engine.requestAccountDeletion()
                guard let code = await Dialog.run({ Prompt.text(String(localized: "Enter the code from your email"),
                                                                message: "We sent a code to \(sent.email). Entering it deletes your account.",
                                                                placeholder: "123456", initial: sent.devCode ?? "") }),
                      !code.isEmpty else { return }
                try await model.engine.deleteAccount(code: code)
                window?.close()
                (NSApp.delegate as? AppDelegate)?.forgetAndSignIn()
            } catch {
                model.present(error)
            }
        }
    }
}

enum Exporter {
    static func run(model: AppModel) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Wxnderlist Export.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let export = try await model.engine.export()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(export).write(to: url)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                model.present(error)
            }
        }
    }
}


/// Someone's own server was put back from a backup (WxCore's RestoredServer): nothing syncs
/// until they choose. Exporting asks again after.
@MainActor
enum RestoredServerQuestion {
    static var asking = false

    /// From the run loop, not the main queue: a dialog that runs inside a block of that queue
    /// holds up everything else on it, also after its answer.
    nonisolated static func askSoon(_ model: WeakModel, restored: String) {
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                if let model = model.model { ask(model, restored: restored) }
            }
        }
    }

    private static func ask(_ model: AppModel, restored: String) {
        // Asked on each try to connect: once at a time, and not after an answer.
        guard !asking, (NSApp.delegate as? AppDelegate)?.model === model, (try? RestoredServer.asks(model.store, restored: restored)) == true else { return }
        asking = true
        defer { asking = false }
        while true {
            let alert = NSAlert()
            alert.messageText = RestoredServer.title
            alert.informativeText = RestoredServer.message
            alert.addButton(withTitle: RestoredServer.exportButton)
            alert.addButton(withTitle: RestoredServer.signOutButton)
            alert.addButton(withTitle: RestoredServer.keepGoingButton)
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                export(model)
            case .alertSecondButtonReturn:
                (NSApp.delegate as? AppDelegate)?.forgetAndSignIn()
                return
            case .alertThirdButtonReturn:
                let coordinator = model.coordinator
                Task {
                    do { try await coordinator.keepGoing(afterRestore: restored) } catch { model.present(error) }
                }
                return
            default:
                return  // the app is quitting: asked again next time
            }
        }
    }

    /// What this Mac has, not the server (Exporter asks the server).
    static func export(_ model: AppModel) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = RestoredServer.fileName
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.store.export(to: url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

/// Settings panes: the window fits each pane, resizing (animated, top edge
/// fixed) as you switch.
final class SettingsTabs: NSTabViewController {
    /// Each pane sizes the window to its contents. The window follows this
    /// controller's preferred size (it's the content view controller), so that's
    /// what changes; the window's top edge stays put.
    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        fitSelectedPane()
        endEditing()
    }

    /// Nothing is being typed in: a pane opens with no field chosen, and a click beside one leaves it.
    func endEditing() { view.window?.makeFirstResponder(nil) }

    override func mouseDown(with event: NSEvent) { endEditing() }

    /// Always from the pane that's selected now (a pane picked before the window
    /// appeared, then the window appearing, must still end at that pane's size).
    func fitSelectedPane() {
        guard tabViewItems.indices.contains(selectedTabViewItemIndex),
              let size = tabViewItems[selectedTabViewItemIndex].viewController?.preferredContentSize, size.height > 0 else { return }
        let wanted = NSSize(width: max(size.width, 420), height: size.height)
        let top = view.window?.frame.maxY
        if preferredContentSize != wanted { preferredContentSize = wanted }
        if let window = view.window, let top, abs(window.contentLayoutRect.height - wanted.height) > 1 {
            window.setContentSize(wanted)
            window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        fitSelectedPane()
        endEditing()
        // And once more after the appearing settles (it can apply the first pane's size late).
        DispatchQueue.main.async { [weak self] in self?.fitSelectedPane() }
    }
}

/// Settings ▸ Account ▸ Link Apple ID: Apple's sheet, then its token for the server.
@MainActor
final class AppleLinker: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    let window: NSWindow?
    let ask: AppleAsk
    /// Apple's token (nil: none), the ask's secret, and Apple's authorization code (for revoking it with the account).
    let done: (String?, String, String?) -> Void

    init(window: NSWindow?, server: String, done: @escaping (String?, String, String?) -> Void) {
        self.window = window
        ask = AppleAsk(server: server)
        self.done = done
    }

    func start() {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = [.email]
        request.nonce = ask.nonce
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        controller.performRequests()
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { window ?? NSWindow() }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        let credential = authorization.credential as? ASAuthorizationAppleIDCredential
        let token = credential?.identityToken.flatMap { String(data: $0, encoding: .utf8) }
        done(token, ask.secret, credential?.authorizationCode.flatMap { String(data: $0, encoding: .utf8) })
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        done(nil, ask.secret, nil)
    }
}
