import AppKit
import WxCore

/// One row in the sidebar. Rebuilt from the store on every change; rows keep
/// their identity by `id` so selection and expansion survive reloads.
final class SidebarNode: Hashable {
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    enum Kind: Equatable {
        case inbox(ListRecord)
        case smart(Store.SmartList)
        case list(ListRecord)
        case privateFolder(PrivateFolderRecord)
        case sharedFolder(SharedFolderRecord)
        case invitation(Invite)
        case search
        case saved(SavedSearch)
        case trash
        case header
    }

    /// An invitation you haven't answered: a list (or folder) in the sidebar with a dot.
    /// Selecting a list invitation opens the list, which shows Accept and Decline.
    struct Invite: Equatable {
        let membershipID: String
        let title: String
        let from: String?
        let role: String
        let isFolder: Bool
        /// The list (nil for a folder).
        let listID: String?
    }

    let kind: Kind
    let title: String
    let count: Int
    let children: [SidebarNode]

    init(_ kind: Kind, title: String, count: Int = 0, children: [SidebarNode] = []) {
        self.kind = kind
        self.title = title
        self.count = count
        self.children = children
    }

    var id: String {
        switch kind {
        case .inbox(let l), .list(let l): "list:\(l.id)"
        case .smart(let s): "smart:\(s.rawValue)"
        case .privateFolder(let f): "folder:\(f.id)"
        case .sharedFolder(let f): "folder:\(f.id)"
        case .invitation(let i): "invite:\(i.membershipID)"
        case .search: "search"
        case .trash: "trash"
        case .saved(let s): "saved:\(s.id)"
        case .header: "header:lists"
        }
    }

    var selection: Selection? {
        switch kind {
        case .inbox(let l), .list(let l): .list(l.id)
        case .smart(let s): .smart(s)
        case .search: .search
        case .trash: .trash
        case .saved(let s): .saved(s.id)
        case .invitation(let i): i.isFolder ? .folderInvitation(i.membershipID) : i.listID.map { .list($0) }
        case .privateFolder, .sharedFolder, .header: nil
        }
    }

    /// A folder's lists, as they're in the sidebar.
    var lists: [Selection] { children.compactMap { if case .list = $0.kind { $0.selection } else { nil } } }

    var isFolder: Bool {
        switch kind {
        case .privateFolder, .sharedFolder: true
        default: false
        }
    }

    /// A list titled with an emoji first draws it as its icon (`ListRecord.emoji`).
    var emoji: String? {
        switch kind {
        case .list(let l): l.emoji
        case .saved(let s): s.emoji
        default: nil
        }
    }

    var symbol: String {
        switch kind {
        case .inbox: "tray"
        case .smart(let kind): kind.symbol
        case .list(let l): l.symbol
        // Folders: a chevron in the icon column, no folder icon (the design).
        case .privateFolder, .sharedFolder: "chevron.right"
        case .invitation(let i): i.isFolder ? "folder" : "list.bullet"
        case .search, .saved: "magnifyingglass"
        case .trash: TrashWords.symbol
        case .header: ""
        }
    }

    /// The other people in it (nil: only you and agents).
    var shared: ShareMark?
    /// The gap between the smart lists and yours (no title), not selectable.
    var isHeader: Bool { if case .header = kind { true } else { false } }

    static func == (a: SidebarNode, b: SidebarNode) -> Bool {
        a.kind == b.kind && a.title == b.title && a.count == b.count && a.children == b.children && a.shared == b.shared
    }
}

/// The sidebar's outline: no system disclosure triangle (a folder's own chevron shows
/// open or closed). The triangle is there but takes no room: hiding it with the delegate's
/// shouldShowOutlineCellForItem stops folders from closing at all on recent macOS.
final class SidebarOutlineView: NSOutlineView {
    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }

    /// A Shift or Command click opens a list beside the others, or closes it. True: it was one.
    var onBeside: ((_ row: Int) -> Bool)?
    /// An Option click on a folder opens its lists side by side. True: it was one.
    var onFolder: ((_ row: Int) -> Bool)?
    override func mouseDown(with event: NSEvent) {
        let held = event.modifierFlags.intersection([.shift, .command, .option, .control])
        if held == .shift || held == .command {
            let row = row(at: convert(event.locationInWindow, from: nil))
            if row >= 0, onBeside?(row) == true { return }
        }
        if held == .option {
            let row = row(at: convert(event.locationInWindow, from: nil))
            if row >= 0, onFolder?(row) == true { return }
        }
        super.mouseDown(with: event)
    }

    /// No system outline around the right-clicked row: the row draws its own ring (SidebarRowView).
    @objc(drawContextMenuHighlightForRow:) func drawContextMenuHighlight(forRow row: Int) {}

    /// To-dos dragged from a list draw themselves (DragLook: the list morphs them into cards).
    /// Restyled here, AppKit draws them from sidebar cells and a row apart.
    override func updateDraggingItemsForDrag(_ sender: NSDraggingInfo?) {
        if let sender, sender.draggingSource is TaskTableView {
            sender.draggingFormation = .none
            return
        }
        super.updateDraggingItemsForDrag(sender)
    }
}

final class SidebarViewController: NSViewController, NSTextFieldDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let model: AppModel
    let outline = SidebarOutlineView()
    let profileLabel = NSTextField(labelWithString: "")
    let newListButton = NSButton(title: "", target: nil, action: nil)
    /// New List is built like a list's row: the + in the icon column, the words where list names start.
    let newListIcon = NSImageView()
    lazy var newListBaseline = newListLabel.firstBaselineAnchor.constraint(equalTo: newListIcon.centerYAnchor)
    let newListLabel = NSTextField(labelWithString: String(localized: "New List"))
    /// The design's key buttons beside New List: ⌘K (commands and search) and ? (shortcuts).
    let commandKey = KeyCapButton("⌘K", action: Selector(("showCommandBar:")), label: String(localized: "Search and commands"))
    let helpKey = KeyCapButton("?", action: Selector(("showKeyboardShortcuts:")), label: String(localized: "Keyboard shortcuts"))
    var drawnAppearance: WxCore.Appearance?
    /// Dark or light as last drawn: for System the setting stays the same when the Mac switches.
    var drawnDark: Bool?
    var nodes: [SidebarNode] = []
    var expanded: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "expandedFolders") ?? [])
    var reloading = false
    /// The selection whose folder was last opened to show it. A folder opens for a list
    /// once, when that list is chosen: closing it then stays closed (redraws don't reopen it).
    var revealed: Selection?

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Your picture and name, then `headerAccessory` (the window's sync status).
    let header = NSStackView()
    var headerAccessory: NSView?

    override func loadView() {
        let column = NSTableColumn(identifier: .init("main"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .plain
        outline.backgroundColor = .clear
        outline.rowSizeStyle = .custom
        outline.rowHeight = 36
        outline.intercellSpacing = NSSize(width: 0, height: 2)
        outline.selectionHighlightStyle = .none
        // A list in a folder: its icon under the folder name's first letter (the icon column, 18, and the gap, 8).
        outline.indentationPerLevel = 26
        outline.floatsGroupRows = false
        outline.dataSource = self
        outline.delegate = self
        outline.autosaveExpandedItems = false
        outline.target = self
        // A click on a folder opens or closes it (its chevron is where a list's icon goes).
        outline.action = #selector(clicked)
        outline.onBeside = { [weak self] row in
            guard let self, let selection = (outline.item(atRow: row) as? SidebarNode)?.selection else { return false }
            model.toggleBeside(selection)
            return true
        }
        outline.onFolder = { [weak self] row in
            guard let self, let node = outline.item(atRow: row) as? SidebarNode, node.isFolder else { return false }
            model.openAll(node.lists)
            return true
        }
        outline.registerForDraggedTypes([.wxTasks, .wxSidebarItem])
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        outline.setDraggingSourceOperationMask(.move, forLocal: true)

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false

        profileLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        profileLabel.lineBreakMode = .byTruncatingTail
        let avatar = AvatarView(model: model, size: 24)
        avatar.userID = model.me
        avatar.toolTip = String(localized: "Click to change your picture")
        avatar.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(changeAvatar)))
        avatar.toolTip = String(localized: "Change your picture…")
        avatar.isEditable = true
        // The avatar centres on the lists' icon column (18 wide, 18 in) and the name starts where theirs do.
        header.setViews([avatar, profileLabel] + (headerAccessory.map { [$0] } ?? []), in: .leading)
        profileLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        header.spacing = 5
        header.edgeInsets = NSEdgeInsets(top: 14, left: 15, bottom: 8, right: 12)

        newListButton.action = Selector(("newList:"))
        newListButton.isBordered = false
        newListButton.isTransparent = true
        newListButton.setAccessibilityLabel(String(localized: "New List"))
        newListIcon.image = SidebarCell.icon("plus")
        newListIcon.imageScaling = .scaleNone
        let footer = NSView()
        for v in [newListIcon, newListLabel, newListButton, commandKey, helpKey] {
            v.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(v)
        }
        NSLayoutConstraint.activate([
            footer.heightAnchor.constraint(equalToConstant: 52),
            newListIcon.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 17),
            newListIcon.widthAnchor.constraint(equalToConstant: 20),
            newListIcon.heightAnchor.constraint(equalToConstant: 20),
            newListIcon.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            newListLabel.leadingAnchor.constraint(equalTo: newListIcon.trailingAnchor, constant: 7),
            newListBaseline,
            newListButton.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 10),
            newListButton.trailingAnchor.constraint(equalTo: newListLabel.trailingAnchor, constant: 8),
            newListButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            newListButton.heightAnchor.constraint(equalToConstant: 34),
            helpKey.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -12),
            helpKey.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            commandKey.trailingAnchor.constraint(equalTo: helpKey.leadingAnchor, constant: -6),
            commandKey.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        ])

        let root = NSView()
        for v in [header, scroll, footer] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -4),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .storeDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(selectionMoved), name: .selectionDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(selectionMoved), name: .openListsDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(nameSavedSearch), name: .nameSavedSearch, object: model)
        reload()
    }

    @objc func reload() {
        let me = (try? model.store.fetch(UserRecord.self, id: model.me)) ?? nil
        profileLabel.stringValue = me?.name ?? model.account.email
        let palette = model.palette
        // Opaque over the sidebar's vibrancy: the design is flat, on the theme's ground.
        view.wantsLayer = true
        view.layer?.backgroundColor = palette.bgBase.cgColor
        profileLabel.textColor = palette.fgPrimary
        profileLabel.font = palette.font(15, .semibold)
        newListIcon.contentTintColor = palette.fgSecondary
        newListBaseline.constant = SidebarCell.baseline(palette.font(14, .medium))
        newListLabel.attributedStringValue = NSAttributedString(string: String(localized: "New List"), attributes: [.foregroundColor: palette.fgSecondary, .font: palette.font(14, .medium)])
        for key in [commandKey, helpKey] { key.draw(palette) }
        let new = buildNodes()
        // Redraw when the theme changes too: rows draw with its colours and font.
        // System follows the Mac: switching dark and light changes the colours, not the setting.
        let themeChanged = palette.appearance != drawnAppearance || palette.dark != drawnDark
        drawnAppearance = palette.appearance
        drawnDark = palette.dark
        guard new != nodes || themeChanged else { return }
        // A name being typed in place isn't redrawn under you: finish (or cancel) first.
        if renaming != nil { return }
        reloading = true
        nodes = new
        outline.reloadData()
        for node in nodes where node.isFolder && expanded.contains(node.id) { outline.expandItem(node) }
        reloading = false
        selectCurrent()
    }

    func buildNodes() -> [SidebarNode] {
        let store = model.store
        // Grouped queries for every list's count, and every list's and folder's shared mark.
        let openCounts = (try? store.openCounts()) ?? [:]
        let marks = (try? store.shareMarks()) ?? [:]
        func open(_ listID: String) -> Int { openCounts[listID] ?? 0 }
        func listNode(_ l: ListRecord) -> SidebarNode {
            let node = SidebarNode(.list(l), title: l.sidebarName, count: open(l.id))
            node.shared = marks[l.id]
            return node
        }

        var result: [SidebarNode] = []
        // Invitations you haven't answered: first among your lists, with a dot (SidebarCell).
        var invitations: [SidebarNode] = []
        for m in (try? store.myMemberships()) ?? [] where !m.isAccepted {
            let title = ((try? store.fetch(ListRecord.self, id: m.listID)) ?? nil)?.title ?? String(localized: "A shared list")
            invitations.append(SidebarNode(.invitation(.init(membershipID: m.id, title: title, from: m.invitedByID, role: m.role, isFolder: false, listID: m.listID)), title: title))
        }
        for m in (try? store.myFolderMemberships()) ?? [] where !m.isAccepted {
            let title = ((try? store.fetch(SharedFolderRecord.self, id: m.sharedFolderID)) ?? nil)?.title ?? String(localized: "A shared folder")
            invitations.append(SidebarNode(.invitation(.init(membershipID: m.id, title: title, from: m.invitedByID, role: m.role, isFolder: true, listID: nil)), title: title))
        }
        let items = (try? store.sidebar()) ?? []
        for case .list(let l, _) in items where l.isInbox { result.append(SidebarNode(.inbox(l), title: "Inbox", count: open(l.id))) }
        for (kind, count) in (try? store.visibleSmartLists()) ?? [] {
            result.append(SidebarNode(.smart(kind), title: kind.title, count: kind == .completed ? 0 : count))
        }
        result.append(SidebarNode(.search, title: String(localized: "Search")))
        for saved in (try? store.savedSearches()) ?? [] {
            result.append(SidebarNode(.saved(saved), title: saved.name, count: ((try? store.items(saved.query, completedToo: false)) ?? []).count { !$0.completed }))
        }
        if (try? store.showsTrash()) == true { result.append(SidebarNode(.trash, title: String(localized: "Trash"))) }
        if !invitations.isEmpty || items.contains(where: { if case .list(let l, _) = $0 { !l.isInbox } else { true } }) {
            result.append(SidebarNode(.header, title: String(localized: "Lists")))
        }
        result += invitations
        for item in items {
            switch item {
            case .list(let l, _) where !l.isInbox: result.append(listNode(l))
            case .privateFolder(let f, let lists):
                let children = lists.map(listNode)
                result.append(SidebarNode(.privateFolder(f), title: f.title, count: children.count, children: children))
            case .sharedFolder(let f, _, let lists):
                let children = lists.map(listNode)
                // With other people in it, as on the iPhone.
                let node = SidebarNode(.sharedFolder(f), title: f.title, count: children.count, children: children)
                node.shared = marks[f.id]
                result.append(node)
            default: break
            }
        }
        return result
    }

    @objc func selectCurrent() {
        // Nothing open, or a smart list the sidebar doesn't show (an empty one, opened from Settings): no row is lit.
        func none() {
            outline.deselectAll(nil)
            redrawCells()
        }
        guard let selection = model.selection else { return none() }
        func find(_ nodes: [SidebarNode]) -> SidebarNode? {
            for n in nodes {
                if n.selection == selection { return n }
                if let c = find(n.children) { return c }
            }
            return nil
        }
        guard let node = find(nodes) else { return none() }
        if revealed != selection, let parent = nodes.first(where: { $0.children.contains { $0 === node } }) { outline.expandItem(parent) }
        revealed = selection
        let row = outline.row(forItem: node)
        if row >= 0, outline.selectedRow != row {
            reloading = true
            outline.selectRowIndexes([row], byExtendingSelection: false)
            reloading = false
        }
        redrawCells()
    }

    /// It's open, alone or beside others.
    func isOpen(_ node: SidebarNode) -> Bool { node.selection.map { s in model.pages.contains { $0.selection == s } } ?? false }

    /// Re-colours visible cells (the open lists are drawn in the primary colour).
    func redrawCells() {
        let palette = model.palette
        for i in 0..<outline.numberOfRows {
            guard let node = outline.item(atRow: i) as? SidebarNode, let cell = outline.view(atColumn: 0, row: i, makeIfNecessary: false) as? SidebarCell else { continue }
            if node.id == renaming?.id { continue }
            cell.configure(node, palette: palette, current: isOpen(node),
                           hideCount: node.isFolder && expanded.contains(node.id), canAdd: canAddList(to: node))
            if let rowView = outline.rowView(atRow: i, makeIfNecessary: false) as? SidebarRowView {
                rowView.tint = palette.navFill
                rowView.ring = palette.borderSelected
                rowView.menuTarget = node.id == menuRingID
                rowView.open = isOpen(node)
            }
        }
    }

    /// A private folder always takes a new list; a shared one when you can write to it.
    func canAddList(to node: SidebarNode) -> Bool {
        switch node.kind {
        case .privateFolder: true
        case .sharedFolder(let f): canAddList(toSharedFolder: f.id)
        default: false
        }
    }

    @objc func clicked() {
        guard let node = outline.item(atRow: outline.clickedRow) as? SidebarNode else { return }
        if node.kind == .search { NotificationCenter.default.post(name: .typeSearch, object: model) }
        // The first of several open lists is the selected row already: a click still shows it alone.
        if let selection = node.selection, !model.beside.isEmpty { return model.openOnly(selection) }
        guard node.isFolder, NSApp.currentEvent?.clickCount ?? 1 == 1 else { return }
        toggle(node)
    }

    /// Opens or closes a folder, at once. Not through the outline's animator: closing a folder
    /// while the sidebar is scrolled down would leave the outline its open height and draw none of
    /// the rows in view.
    func toggle(_ node: SidebarNode) {
        outline.isItemExpanded(node) ? outline.collapseItem(node) : outline.expandItem(node)
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? SidebarNode)?.children.count ?? nodes.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? SidebarNode)?.children[index] ?? nodes[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? SidebarNode)?.isFolder ?? false
    }


    // MARK: Delegate

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        let cell = outlineView.makeView(withIdentifier: .init("SidebarCell"), owner: self) as? SidebarCell ?? SidebarCell()
        // Aimed at this controller, not the responder chain: that starts at the key window's
        // first responder, which may be the to-do list or another window, never reaching here.
        cell.sharedMark.target = self
        cell.addButton.target = self
        // A folder counts its lists while closed, and shows no count when open (the design).
        cell.configure(node, palette: model.palette, current: isOpen(node),
                       hideCount: node.isFolder && expanded.contains(node.id), canAdd: canAddList(to: node))
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let row = SidebarRowView()
        row.tint = model.palette.navFill
        row.ring = model.palette.borderSelected
        row.menuTarget = (item as? SidebarNode)?.id == menuRingID
        row.open = (item as? SidebarNode).map(isOpen) ?? false
        return row
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        (item as? SidebarNode)?.isHeader == true ? 30 : 36
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let node = item as? SidebarNode, !node.isHeader else { return false }
        return node.selection != nil
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !reloading, let node = outline.item(atRow: outline.selectedRow) as? SidebarNode else { return }
        guard let selection = node.selection else { return }
        model.openOnly(selection)
    }

    func outlineViewItemDidExpand(_ notification: Notification) { rememberExpansion(notification, true) }
    func outlineViewItemDidCollapse(_ notification: Notification) { rememberExpansion(notification, false) }

    func rememberExpansion(_ notification: Notification, _ isExpanded: Bool) {
        guard !reloading, let node = notification.userInfo?["NSObject"] as? SidebarNode else { return }
        if isExpanded { expanded.insert(node.id) } else { expanded.remove(node.id) }
        UserDefaults.standard.set(Array(expanded), forKey: "expandedFolders")
        outline.reloadItem(node, reloadChildren: false)
    }

    // MARK: Drag and drop: to-dos onto lists, lists around the sidebar and into folders

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? SidebarNode else { return nil }
        switch node.kind {
        case .list, .privateFolder, .sharedFolder:
            let p = NSPasteboardItem()
            p.setString(node.id, forType: .wxSidebarItem)
            return p
        default:
            return nil
        }
    }

    /// To-dos dragged over the sidebar are compact cards, stacked under the pointer (DragLook).
    /// The list sets that look as the pointer crosses in; this asks again once it rests, and
    /// AppKit by itself draws each from a sidebar cell, a thin strip with the title tiny in it.
    func outlineView(_ outlineView: NSOutlineView, updateDraggingItemsForDrag info: NSDraggingInfo) {
        guard info.draggingPasteboard.types?.contains(.wxTasks) == true else { return }
        info.draggingFormation = .none
        var cache: [String: NSImage] = [:]
        DragLook.applyCompact(pointer: outlineView.convert(info.draggingLocation, from: nil), flipped: outlineView.isFlipped, palette: model.palette, cache: &cache) { body in
            info.enumerateDraggingItems(options: [], for: outlineView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in body(item) }
        }
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        let types = info.draggingPasteboard.types ?? []
        if types.contains(.wxTasks) {
            // To-dos drop onto a list (not between rows).
            guard index == NSOutlineViewDropOnItemIndex, let node = item as? SidebarNode else { return [] }
            switch node.kind {
            case .list, .inbox: return .move
            // Drop to apply: onto Starred stars them, Today makes them due today, Assigned assigns you.
            case .smart(let kind) where SidebarViewController.applies(kind): return .link
            default: return []
            }
        }
        guard types.contains(.wxSidebarItem), let dragged = draggedNode(info) else { return [] }
        let target = item as? SidebarNode
        let firstMovable = nodes.firstIndex { if case .list = $0.kind { true } else { $0.isFolder } } ?? nodes.count
        // A list goes onto a folder (to its end), or between rows: at the top level, after
        // Inbox and the smart lists, or among a folder's lists. Private or shared alike,
        // wherever you may put it (into or out of a shared folder asks first).
        if case .list(let list) = dragged.kind {
            guard let target else { return index != NSOutlineViewDropOnItemIndex && index >= firstMovable && canDrop(list, in: .top) ? .move : [] }
            guard let home = home(of: target) else { return [] }
            return canDrop(list, in: home) ? .move : []
        }
        // Folders move at the top level only.
        return target == nil && index != NSOutlineViewDropOnItemIndex && index >= firstMovable ? .move : []
    }

    /// The place a folder row stands for, as somewhere to drop a list.
    func home(of node: SidebarNode) -> SyncEngine.SidebarHome? {
        switch node.kind {
        case .privateFolder(let f): .privateFolder(f.id)
        case .sharedFolder(let f): .sharedFolder(f.id)
        default: nil
        }
    }

    /// Whether you may move this list there: anywhere in your own sidebar, but into, out of
    /// or between shared folders only as the list's owner (or its shared folder's), and into
    /// a shared folder only where you can add lists. The same rules as Move to Shared Folder.
    func canDrop(_ list: ListRecord, in home: SyncEngine.SidebarHome) -> Bool {
        if list.isInbox { return false }
        if list.sharedFolderID == home.sharedFolderID { return true }
        let mine = ((try? model.store.memberships(ofList: list.id)) ?? []).first { $0.userID == model.me }
        guard mine?.role == "owner" || isFolderOwner(list.sharedFolderID) else { return false }
        return home.sharedFolderID.map(canAddList(toSharedFolder:)) ?? true
    }

    /// Moves a dropped list, asking first if that changes who can see it.
    func drop(_ list: ListRecord, in home: SyncEngine.SidebarHome, _ placement: SyncEngine.Placement) {
        let engine = model.engine, model = model, id = list.id
        Task {
            do {
                if try await engine.dropChangesAccess(list: id, to: home) {
                    guard try await confirmMove(list: id, toSharedFolder: home.sharedFolderID) else { return }
                }
                try await engine.dropList(id, in: home, placement)
                await model.coordinator.nudge()
            } catch {
                model.present(error)
            }
        }
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        let target = item as? SidebarNode
        // The list they came from stays as it looks until they've moved: its table shows their rows again first.
        ((info.draggingSource as? TaskTableView)?.delegate as? TaskListViewController)?.holdPicture()
        if let ids = info.draggingPasteboard.pasteboardItems?.compactMap({ $0.string(forType: .wxTasks) }), !ids.isEmpty,
            case .smart(let kind)? = target?.kind, Self.applies(kind)
        {
            apply(kind, to: ids)
            return true
        }
        if let ids = info.draggingPasteboard.pasteboardItems?.compactMap({ $0.string(forType: .wxTasks) }), !ids.isEmpty,
            case .list(let listID)? = target?.selection
        {
            drop(tasks: ids, onList: listID)
            return true
        }
        guard let dragged = draggedNode(info), let ref = sidebarRef(dragged) else { return false }
        if index == NSOutlineViewDropOnItemIndex {
            guard case .list(let list) = dragged.kind, let target, let home = home(of: target) else { return false }
            drop(list, in: home, .bottom)
            return true
        }
        let siblings = (target?.children ?? nodes).filter { $0.id != dragged.id }
        let placement: SyncEngine.Placement
        // Index counts the dragged row itself if it's above the drop point.
        let all = target?.children ?? nodes
        let adjusted = index - (all.prefix(index).contains { $0.id == dragged.id } ? 1 : 0)
        if adjusted < siblings.count, let next = sidebarRef(siblings[adjusted]) {
            placement = .before(next.id)
        } else if let last = siblings.last.flatMap(sidebarRef) {
            placement = .after(last.id)
        } else {
            placement = .bottom
        }
        // A list lands at the top level or in the folder it was dropped among.
        if case .list(let list) = dragged.kind {
            drop(list, in: target.flatMap(home(of:)) ?? .top, placement)
            return true
        }
        model.perform { try await $0.moveInSidebar(ref, placement) }
        return true
    }

    /// To-dos dropped on a list move there, undoable as one step.
    func drop(tasks ids: [String], onList listID: String) {
        let before = ids.compactMap(model.task).map { ($0.id, $0.listID) }.filter { $0.1 != listID }
        guard !before.isEmpty else { return }
        let model = model
        view.window?.undoManager?.registerUndo(withTarget: self) { _ in
            model.say(nil)
            model.perform { engine in for (id, old) in before { try await engine.moveTask(id, toList: old) } }
        }
        view.window?.undoManager?.setActionName(String(localized: "Move"))
        model.perform { engine in for (id, _) in before { try await engine.moveTask(id, toList: listID) } }
        model.sayMoved(before.map(\.0), to: listID)
    }

    static func applies(_ kind: Store.SmartList) -> Bool { [.starred, .today, .tomorrow, .assigned].contains(kind) }

    /// What dropping to-dos on a smart list means, undoable as one step.
    func apply(_ kind: Store.SmartList, to ids: [String]) {
        let tasks = ids.compactMap(model.task)
        let before = tasks.map { ($0.id, $0.starred, $0.dueDate, $0.assigneeID) }
        let model = model, me = model.me, due = kind.dueDate()
        view.window?.undoManager?.registerUndo(withTarget: self) { _ in
            model.perform { engine in
                for (id, starred, due, assignee) in before {
                    try await engine.updateTask(id) { r in
                        r.starred = starred
                        r.dueDate = due
                        r.assigneeID = assignee
                    }
                }
            }
        }
        view.window?.undoManager?.setActionName(kind == .starred ? "Star" : kind == .assigned ? "Assign" : "Set Due Date")
        model.perform { engine in
            for t in tasks {
                try await engine.updateTask(t.id) { r in
                    switch kind {
                    case .starred: r.starred = true
                    case .today, .tomorrow: r.dueDate = due
                    case .assigned: r.assigneeID = me
                    default: break
                    }
                }
            }
        }
    }

    func draggedNode(_ info: NSDraggingInfo) -> SidebarNode? {
        guard let id = info.draggingPasteboard.pasteboardItems?.first?.string(forType: .wxSidebarItem) else { return nil }
        func find(_ nodes: [SidebarNode]) -> SidebarNode? {
            for n in nodes {
                if n.id == id { return n }
                if let c = find(n.children) { return c }
            }
            return nil
        }
        return find(nodes)
    }

    func sidebarRef(_ node: SidebarNode) -> SyncEngine.SidebarItemRef? {
        switch node.kind {
        case .list(let l): .list(l.id)
        case .privateFolder(let f): .privateFolder(f.id)
        case .sharedFolder(let f): .sharedFolder(f.id)
        default: nil
        }
    }

    // MARK: Actions

    @objc func changeAvatar() { model.chooseAvatar(in: view.window) }

    @objc func goToSmartList(_ sender: NSMenuItem) {
        if sender.tag == 0 {
            if let inbox = (try? model.store.lists())?.first(where: \.isInbox) { model.selection = .list(inbox.id) }
        } else {
            model.selection = .smart([.assigned, .starred, .today, .tomorrow][sender.tag - 1])
        }
    }

    /// Sorts the sidebar A–Z once (WxCore's sortSidebarAlphabetically); dragging still works after.
    @objc func sortListsAlphabetically(_ sender: Any?) {
        model.perform { try await $0.sortSidebarAlphabetically() }
    }

    /// New List: made at once as "New List", then named in place.
    @objc func newList(_ sender: Any?) {
        let title = String(localized: "New List")
        model.perform { [weak self, weak model] engine in
            let list = try await engine.createList(title: title)
            await MainActor.run {
                model?.selection = .list(list.id)
                self?.renameInPlace(id: "list:\(list.id)")
            }
        }
    }

    // MARK: Naming in place

    /// The row being named in place (session state): its id and the name it started with.
    /// What's typed renames that row's list or folder, by id, whatever the cell shows by then.
    var renaming: NameEdit?
    /// The row whose right-click menu is open (SidebarNode.id), ringed until the menu closes.
    var menuRingID: String? {
        didSet {
            guard menuRingID != oldValue else { return }
            for i in 0..<outline.numberOfRows {
                guard let node = outline.item(atRow: i) as? SidebarNode else { continue }
                (outline.rowView(atRow: i, makeIfNecessary: false) as? SidebarRowView)?.menuTarget = node.id == menuRingID
            }
        }
    }

    @objc func nameSavedSearch(_ note: Notification) {
        if let id = note.userInfo?["id"] as? String { renameInPlace(id: "saved:" + id) }
    }

    @objc func selectionMoved() {
        reload()
        selectCurrent()
    }

    /// Starts naming a row in place once it's in the sidebar (it may arrive with the next store change).
    func renameInPlace(id: String, attempts: Int = 20) {
        guard let node = find(id: id, in: nodes), outline.row(forItem: node) >= 0,
              let cell = outline.view(atColumn: 0, row: outline.row(forItem: node), makeIfNecessary: true) as? SidebarCell,
              let field = cell.textField
        else {
            if attempts > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.renameInPlace(id: id, attempts: attempts - 1) } }
            return
        }
        // The whole title: a list's emoji icon is part of it (the row shows the rest).
        let title = switch node.kind {
        case .list(let l): l.title
        case .saved(let s): s.title
        default: node.title
        }
        renaming = NameEdit(id: id, original: title)
        field.stringValue = title
        field.isEditable = true
        field.isSelectable = true
        field.delegate = self
        view.window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func find(id: String, in nodes: [SidebarNode]) -> SidebarNode? {
        for n in nodes {
            if n.id == id { return n }
            if let c = find(id: id, in: n.children) { return c }
        }
        return nil
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let edit = renaming else { return }
        renaming = nil
        field.isEditable = false
        field.isSelectable = false
        defer { redrawCells() }
        // Empty or unchanged keeps the name it had; Esc keeps it too.
        let cancelled = (obj.userInfo?["NSTextMovement"] as? Int) == NSTextMovement.cancel.rawValue
        guard let title = edit.rename(to: field.stringValue, cancelled: cancelled),
              let node = find(id: edit.id, in: nodes) else { return }
        switch node.kind {
        case .list(let l): model.perform { try await $0.renameList(l.id, title: title) }
        case .saved(let s): model.perform { try await $0.updateSavedSearch(s.id, title: title) }
        case .privateFolder(let f): model.perform { try await $0.renamePrivateFolder(f.id, title: title) }
        case .sharedFolder(let f): model.perform { try await $0.renameSharedFolder(f.id, title: title) }
        default: break
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)), let edit = renaming {
            (control as? NSTextField)?.stringValue = edit.original
            view.window?.makeFirstResponder(outline)
            return true
        }
        return false
    }
}

/// A sidebar row: icon, name, the shared mark and the count (the design's 14 pt
/// rows; the current list in the primary colour, semibold).
final class SidebarCell: NSTableCellView, ThemeDrawn {
    var drawnTheme: String?
    let count = NSTextField(labelWithString: "")
    /// The two people of a shared list or folder: clicking them opens the Share sheet.
    let sharedMark = NSButton()
    /// A folder's +: a new list in it. Shows while the folder is open, if you can add lists to it.
    let addButton = NSButton()
    var node: SidebarNode?
    var canAdd = false
    /// The mark sits just before the count. A folder showing its + holds a hidden one-digit count,
    /// so its mark stands where a one-digit count's row has it, in one column with theirs.
    /// The title's capitals sit on the row's middle, as the icon does.
    lazy var textBaseline = textField!.firstBaselineAnchor.constraint(equalTo: centerYAnchor)

    /// How far below the middle a line's baseline goes for its capitals to be centred there, to the half point.
    static func baseline(_ font: NSFont) -> CGFloat { font.capHeight.rounded() / 2 }

    lazy var countAfterMark = count.leadingAnchor.constraint(equalTo: sharedMark.trailingAnchor, constant: 8)
    /// The folder's + centred on the counts' last digit, so it stands in the numbers' column.
    lazy var addOnDigits = addButton.centerXAnchor.constraint(equalTo: trailingAnchor, constant: -20 - 4)

    func showAdd() {
        // On an open folder you can add lists to, in the counts' place.
        addButton.isHidden = !canAdd
        count.isHidden = !addButton.isHidden
    }


    convenience init() {
        self.init(frame: .zero)
        identifier = .init("SidebarCell")
        let image = NSImageView()
        image.imageScaling = .scaleNone
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingTail
        // One line, truncated: a long name never wraps under itself.
        text.maximumNumberOfLines = 1
        text.cell?.usesSingleLineMode = true
        text.cell?.wraps = false
        count.alignment = .right
        sharedMark.isBordered = false
        sharedMark.imagePosition = .imageOnly
        // Named for what a click does; its tooltip says who.
        sharedMark.image = Self.icon(ShareMark.symbol, String(localized: "Share…"))
        sharedMark.action = #selector(SidebarViewController.shareFromMark(_:))
        addButton.image = Self.icon("plus", String(localized: "New List in Folder"))
        addButton.imagePosition = .imageOnly
        addButton.isBordered = false
        addButton.toolTip = String(localized: "New List in Folder")
        addButton.action = #selector(SidebarViewController.newListInFolder(_:))
        addButton.isHidden = true
        imageView = image
        textField = text
        for v in [image, text, sharedMark, count, addButton] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        count.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -1),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 20),
            image.heightAnchor.constraint(equalToConstant: 20),
            text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 7),
            textBaseline,
            sharedMark.leadingAnchor.constraint(greaterThanOrEqualTo: text.trailingAnchor, constant: 4),
            sharedMark.centerYAnchor.constraint(equalTo: centerYAnchor),
            sharedMark.widthAnchor.constraint(equalToConstant: 20),
            sharedMark.heightAnchor.constraint(equalToConstant: 20),
            countAfterMark,
            count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            count.centerYAnchor.constraint(equalTo: centerYAnchor),
            addOnDigits,
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 20),
            addButton.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    /// One line, cut short with an ellipsis.
    static let truncatingTail: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    /// One of our own icons at its own size, 20 by 20 (16 for the shared mark); Today and the other smart lists have their own.
    static func icon(_ name: String, _ description: String? = nil) -> NSImage? {
        NSImage.icon(name, description, side: name.hasSuffix(".16") ? 16 : nil, smartList: true)
    }

    /// An emoji as an icon, the size of the symbols beside it.
    static func emojiImage(_ emoji: String) -> NSImage {
        NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let text = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: 14)])
            let size = text.size()
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            return true
        }
    }

    func configure(_ node: SidebarNode, palette: Palette, current: Bool, hideCount: Bool = false, canAdd: Bool = false) {
        drawnTheme = palette.signature
        self.node = node
        // The + shows on an open folder you can add lists to (hideCount is true exactly when
        // it's open); a closed one shows its count.
        self.canAdd = node.isFolder && canAdd && hideCount
        addButton.contentTintColor = palette.fgSecondary
        // The counts' last digit is centred half a digit in from their right edge (20 points in).
        addOnDigits.constant = -20 - ("0" as NSString).size(withAttributes: [.font: palette.font(13, .medium)]).width / 2
        showAdd()
        let titleFont = node.isHeader ? palette.font(13, .semibold) : palette.font(14, current ? .semibold : .medium)
        // The field's own font too, not only the string's: a single-line field draws by its own
        // font's line, and with another font there the text sits a point too high.
        textField?.font = titleFont
        // A section's title sits lower, nearer the lists under it.
        textBaseline.constant = Self.baseline(titleFont) + (node.isHeader ? 2.5 : 0)
        if node.isHeader {
            imageView?.image = nil
            textField?.attributedStringValue = NSAttributedString(string: node.title, attributes: [
                .font: titleFont, .foregroundColor: palette.buttons,
            ])
            count.stringValue = ""
            sharedMark.isHidden = true
            return
        }
        if node.isFolder {
            // Open: the chevron points down. hideCount is true exactly when the folder is open.
            imageView?.image = Self.icon(hideCount ? "chevron.down" : "chevron.right", hideCount ? String(localized: "Open folder") : String(localized: "Closed folder"))
        } else if let emoji = node.emoji {
            imageView?.image = Self.emojiImage(emoji)
        } else {
            imageView?.image = Self.icon(node.symbol)
        }
        imageView?.contentTintColor = current ? palette.navText : palette.navIcon
        // An attributed string's own paragraph style wins over the field's line break mode: without
        // one, a long name is clipped mid-letter with no ellipsis.
        textField?.attributedStringValue = NSAttributedString(string: node.title, attributes: [
            .font: titleFont, .foregroundColor: current ? palette.navText : palette.fgPrimary,
            .paragraphStyle: Self.truncatingTail,
        ])
        if case .invitation = node.kind {
            // New: a dot in the theme's colour instead of a count.
            count.attributedStringValue = NSAttributedString(string: "●", attributes: [.font: palette.font(10, .medium), .foregroundColor: current ? palette.navText : palette.link])
            count.setAccessibilityLabel(String(localized: "New invitation"))
        } else {
            count.attributedStringValue = NSAttributedString(string: self.canAdd ? "0" : node.count > 0 && !hideCount ? "\(node.count)" : "", attributes: [
                .font: palette.font(13, .medium), .foregroundColor: current ? palette.navCount : palette.fgSecondary,
            ])
            count.setAccessibilityLabel(nil)
        }
        sharedMark.isHidden = node.shared == nil
        sharedMark.toolTip = node.shared?.label
        sharedMark.contentTintColor = current ? palette.navCount : palette.fgSecondary
    }
}

/// The current list: a rounded tint (the design draws no system highlight).
final class SidebarRowView: NSTableRowView {
    var tint: NSColor = .clear { didSet { needsDisplay = true } }
    /// Right-clicked: its menu is open and acts on this row.
    var menuTarget = false { didSet { if menuTarget != oldValue { needsDisplay = true } } }
    var ring: NSColor = .clear { didSet { needsDisplay = true } }
    /// Its list is open: the first is the outline's selected row, and those beside it look the same.
    var open = false { didSet { if open != oldValue { needsDisplay = true } } }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        if open, !isSelected { drawSelection(in: dirtyRect) }
    }

    /// The design: the theme's nav tint, radius 8, 34 high with 2 between rows, 10 in from the sidebar's edges.
    var pill: NSRect { bounds.insetBy(dx: 10, dy: 1) }

    override func drawSelection(in dirtyRect: NSRect) {
        tint.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 8, yRadius: 8).fill()
    }

    /// The right-clicked row's ring, as a to-do's (TaskRowView) and the add field's while you type in it.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard menuTarget else { return }
        let path = NSBezierPath(roundedRect: pill.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
        path.lineWidth = 2
        ring.setStroke()
        path.stroke()
    }
    override var selectionHighlightStyle: NSTableView.SelectionHighlightStyle { get { .regular } set {} }
    override var isEmphasized: Bool { get { false } set {} }
}

/// Small modal prompts until each gets a proper sheet.
enum Prompt {
    static func text(_ title: String, message: String, placeholder: String = "", initial: String = "") -> String? {
        if let automatedText { automatedAsked.append(title); return automatedText.isEmpty ? nil : automatedText }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let field = NSTextField(string: initial)
        field.placeholderString = placeholder
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    /// Automation (mac-check): answers the next confirmations without an alert, and keeps what they asked.
    static var automatedAnswer: Bool?
    static var automatedAsked: [String] = []
    /// Automation (mac-check): what the next text prompts are answered with ("": cancelled).
    static var automatedText: String?

    static func confirm(_ title: String, message: String, button: String) -> Bool {
        if let automatedAnswer { automatedAsked.append(title); return automatedAnswer }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}


/// A small key-cap button (the sidebar's ⌘K and ?), drawn in the theme.
final class KeyCapButton: NSButton {
    private let text: String

    init(_ text: String, action: Selector, label: String) {
        self.text = text
        super.init(frame: .zero)
        self.action = action
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 7
        toolTip = label
        setAccessibilityLabel(label)
        heightAnchor.constraint(equalToConstant: 26).isActive = true
        widthAnchor.constraint(greaterThanOrEqualToConstant: 26).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func draw(_ palette: Palette) {
        layer?.backgroundColor = palette.bgRaised.cgColor
        attributedTitle = .keys(text, font: palette.font(11, .semibold), color: palette.fgSecondary, tuck: 2)
    }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: max(26, size.width + 14), height: 26)
    }
}
