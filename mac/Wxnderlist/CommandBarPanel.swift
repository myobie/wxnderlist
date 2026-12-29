import AppKit
import WxCore

/// The ⌘K bar: commands and search in one field (WxCore CommandSearch), laid
/// out in titled sections (WxCore CommandBarSections). Nothing typed: Recent,
/// the selected item's main commands under its title, Add to <list>, Go to.
/// Typed: commands, lists and items, and last, adding what's typed as a to-do
/// (⌥↩ there picks the list). Move to…, Due… and Theme… drill in (Esc, or ⌫ in
/// the empty field, goes back). A row is an icon, its label, and at its end the
/// shortcut as keys (or a switch, for a setting). ↑ ↓ choose, ↩ runs or opens,
/// ⌘↩ shows all results, Esc closes. What it lists is computed from state each time it draws.
final class CommandBarPanel: NSPanel, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let controller: MainWindowController
    let field = NSTextField()
    let table = NSTableView()
    let scroll = NSScrollView()
    let card = CardView()
    let magnifier = NSImageView()
    let topLine = NSBox()
    let empty = NSTextField(labelWithString: String(localized: "Nothing matches"))
    /// Dims the window behind; a click on it closes the bar.
    var scrim: ScrimWindow?
    /// Watches clicks while the bar is open: one outside it closes it.
    var clickMonitor: Any?

    /// A table row: a section's title, or one of `shown`.
    enum Row: Equatable { case header(String), folder(String), result(Int, inFolder: Bool) }
    /// What the bar offers, in the order drawn (sections flattened); `chosen` indexes it.
    private(set) var shown: [CommandSearch.Result] = []
    private(set) var rows: [Row] = []
    /// What the commands act on, as of the last draw.
    private(set) var drawnContext: CommandBar.Context?
    /// The drill-in open ("move", "due", "theme", "add-to"; nil: none).
    private(set) var drill: String?
    /// What the add-to drill-in adds (the text ⌥↩ was pressed on).
    private(set) var adding: String?

    var chosen = 0 {
        didSet {
            guard let row = tableRow(chosen), chosen != oldValue || table.selectedRow != row else { return }
            table.selectRowIndexes([row], byExtendingSelection: false)
            // The first in a section brings its title into view too.
            if row > 0, case .header = rows[row - 1] { table.scrollRowToVisible(row - 1) }
            table.scrollRowToVisible(row)
            // The chosen row's icon, keys and text take the accent's ink.
            table.reloadData(forRowIndexes: IndexSet([oldValue, chosen].compactMap { tableRow($0) }), columnIndexes: [0])
        }
    }

    /// The measures (after the to-do's reference: a field, a hairline, titled sections).
    static let width: CGFloat = 560
    static let header: CGFloat = 50
    static let rowHeight: CGFloat = 36
    static let sectionHeight: CGFloat = 30
    static let pad: CGFloat = 6
    /// Clear space around the card, inside the panel, for its shadow.
    static let margin: CGFloat = 40
    /// The list scrolls past this: the fullest empty bar (three Recent, the item's five,
    /// two Add to, three Go to, with their four titles) fits; long searches scroll.
    static let maxListHeight: CGFloat = 13 * rowHeight + 4 * sectionHeight
    static let fromTop: CGFloat = 110
    /// Where a row's icon and text start, inside the row (the list is `pad` in).
    static let iconX: CGFloat = 10
    /// Every icon in the panel, the magnifier too.
    static let iconSide: CGFloat = 20
    static let textX: CGFloat = 38
    /// How far a folder's lists are set in: their icons under its name.
    static let folderInset: CGFloat = 28

    /// What was run or opened here lately (`CommandSearch.Result` ids: command:…, list:…,
    /// item:…; newest first), kept beside this Mac's copy of the account (not in the app's
    /// defaults, which every account and every check's app folder share). A bare id is a
    /// command (as kept before lists and items were).
    static var recentFile: URL { Account.directory.appendingPathComponent("command-bar-recent.json") }
    static var recent: [String] {
        get { read(recentFile).map { $0.contains(":") && ["command:", "list:", "item:"].contains(where: $0.hasPrefix) ? $0 : "command:" + $0 } }
        set { write(newValue, to: recentFile) }
    }

    /// The lists opened last (ids, newest first), for Go to: from anywhere (the sidebar too), kept with the account.
    static var openedFile: URL { Account.directory.appendingPathComponent("command-bar-lists.json") }
    static var openedLists: [String] {
        get { read(openedFile) }
        set { write(newValue, to: openedFile) }
    }
    static func opened(list id: String) {
        let now = CommandBarSections.remember(id, in: openedLists, keep: 8)
        if now != openedLists { openedLists = now }
    }

    private static func read(_ file: URL) -> [String] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }
    private static func write(_ ids: [String], to file: URL) {
        try? JSONEncoder().encode(ids).write(to: file, options: .atomic)
    }

    /// Shortcuts the Mac's menus give commands that have none everywhere.
    static let macHints: [String: String] = ["new-todo": "⌘N", "new-list": "⇧⌘N", "new-page": "⌃⌥⌘N", "sidebar": "⌃⌘S"]

    nonisolated(unsafe) static weak var current: CommandBarPanel?

    init(controller: MainWindowController) {
        self.controller = controller
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width + 2 * Self.margin, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        isFloatingPanel = true
        backgroundColor = .clear
        isOpaque = false
        // The card draws its own soft shadow (the window's is a hard dark rim around it).
        hasShadow = false
        isReleasedWhenClosed = false

        field.placeholderString = String(localized: "Search or type a command…")
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.lineBreakMode = .byTruncatingTail
        field.delegate = self
        field.setAccessibilityLabel(String(localized: "Search and commands"))
        magnifier.image = NSImage.icon("magnifyingglass", side: Self.iconSide)
        topLine.boxType = .custom
        topLine.borderWidth = 0

        let column = NSTableColumn(identifier: .init("c"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.setAccessibilityLabel(String(localized: "Commands"))
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.contentInsets = .init(top: 0, left: 0, bottom: 0, right: 0)
        empty.font = .systemFont(ofSize: 13)

        let content = NSView()
        for v in [card, magnifier, field, topLine, scroll, empty] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            // The card, `margin` in all round: room for its soft shadow inside the (clear) panel.
            card.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.margin),
            card.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.margin),
            card.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Self.margin),
            card.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Self.margin),
            // Header: 50 high; the magnifier where the rows' icons are, the field where their text is.
            magnifier.centerXAnchor.constraint(equalTo: card.leadingAnchor, constant: Self.pad + Self.iconX + 9),
            magnifier.centerYAnchor.constraint(equalTo: card.topAnchor, constant: Self.header / 2),
            field.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Self.pad + Self.textX - 2),
            field.centerYAnchor.constraint(equalTo: magnifier.centerYAnchor),
            field.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            topLine.topAnchor.constraint(equalTo: card.topAnchor, constant: Self.header),
            topLine.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            topLine.heightAnchor.constraint(equalToConstant: 1),
            // The list: 6 all round.
            scroll.topAnchor.constraint(equalTo: topLine.bottomAnchor, constant: Self.pad),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Self.pad),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Self.pad),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Self.pad),
            empty.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Self.pad + Self.textX),
            empty.topAnchor.constraint(equalTo: topLine.bottomAnchor, constant: Self.pad + 10),
        ])
        contentView = content
    }

    override var canBecomeKey: Bool { true }

    /// A click anywhere outside the bar (the window behind, another app) closes it.
    override func resignKey() {
        super.resignKey()
        if isVisible { dismiss() }
    }

    /// Opens (or closes, if open) the bar over the controller's window.
    static func toggle(_ controller: MainWindowController) {
        if let open = current, open.isVisible { return open.dismiss() }
        let panel = CommandBarPanel(controller: controller)
        current = panel
        panel.present()
    }

    func present() {
        guard let window = controller.window else { return }
        let scrim = ScrimWindow(over: window, color: controller.model.palette.scrim)
        scrim.onClick = { [weak self] in self?.dismiss() }
        window.addChildWindow(scrim, ordered: .above)
        self.scrim = scrim
        redraw()
        window.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(field)
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.handle(click: event) ? nil : event
        }
    }

    /// A click outside the bar closes it (and is swallowed, so it doesn't also
    /// act on what's under it). Returns whether it closed.
    func handle(click event: NSEvent) -> Bool {
        guard isVisible, event.window !== self else { return false }
        dismiss()
        return true
    }

    func dismiss() {
        guard isVisible else { return }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        orderOut(nil)
        parent?.removeChildWindow(self)
        if let scrim {
            scrim.parent?.removeChildWindow(scrim)
            scrim.orderOut(nil)
        }
        scrim = nil
        if controller.window?.isVisible == true { controller.window?.makeKey() }
    }

    func height(of row: Row) -> CGFloat {
        if case .header = row { return Self.sectionHeight }
        return Self.rowHeight
    }

    /// The rows' height, up to where the list scrolls (or the empty line's).
    var listHeight: CGFloat {
        rows.isEmpty ? 40 : min(rows.map(height(of:)).reduce(0, +), Self.maxListHeight)
    }

    /// Whether the list's box is exactly as tall as its rows (or the most it may be).
    var fits: Bool { shown.isEmpty || abs(scroll.frame.height - listHeight) < 2 }

    /// The bar's height for what it shows: header, hairline, the rows. Its top
    /// stays 110 below the window's, or higher (40 at most) so it ends 20 above the window's bottom.
    func fit() {
        guard let window = controller.window else { return }
        let height = Self.header + 1 + Self.pad * 2 + listHeight
        let m = Self.margin
        let fromTop = max(40, min(Self.fromTop, window.frame.height - height - 20))
        let frame = NSRect(x: window.frame.midX - Self.width / 2 - m, y: window.frame.maxY - fromTop - height - m,
                           width: Self.width + 2 * m, height: height + 2 * m)
        if frame != self.frame { setFrame(frame, display: true) }
    }

    var context: CommandBar.Context {
        let model = controller.model.activePage
        let selected = model.selectedTaskIDs.count == 1 ? model.task(model.selectedTaskIDs[0]) : nil
        let here: String? = switch model.selection {
        case .list(let id)?: "list:" + id
        case .smart(let kind)?: "smart:" + kind.rawValue
        default: nil
        }
        return CommandBar.Context(selected: selected, lists: (try? model.store.lists()) ?? [],
                                  groups: (try? model.store.listGroups()) ?? [],
                                  soundOn: (try? model.store.setting("sounds")) != "false",
                                  sidebarHidden: controller.split.splitViewItems.first?.isCollapsed ?? false,
                                  here: here, clipboardURL: Self.clipboardURL(), recentLists: Self.openedLists,
                                  appearance: model.palette.appearance.mode.rawValue, font: model.palette.appearance.fontChoice)
    }

    /// The clipboard's text when it's one web address (Add link from clipboard). The run's own
    /// pasteboard in mac-check (TaskLinks.pasteboard): never whatever the person last copied.
    static func clipboardURL() -> String? {
        guard let text = TaskLinks.pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.contains(where: \.isWhitespace), text.count < 2000,
              let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return text
    }

    /// The commands the Mac offers (no "Make it a subtask of the item above": the Mac has no Tab nesting).
    func commands(_ context: CommandBar.Context) -> [Command] {
        CommandBar.commands(context).filter { $0.id != "indent" }
    }

    /// The table row of one of `shown`.
    func tableRow(_ index: Int) -> Int? { rows.firstIndex { if case .result(index, _) = $0 { true } else { false } } }

    /// Draws the matches for what's typed, from state.
    func redraw() {
        let palette = controller.model.palette
        card.fill = palette.bgRaised
        // border.base: the theme's contrast border for floating things (border.subtle is darker than
        // bg.raised in dark themes, so it can't be seen there).
        card.border = palette.borderBase
        // A soft, wide shadow (no dark rim): deeper in dark, where it has less to show against.
        card.shadow(opacity: palette.dark ? 0.45 : 0.14, radius: 18, y: -10)
        field.font = palette.font(17)
        field.textColor = palette.fgPrimary
        magnifier.contentTintColor = palette.fgSecondary
        topLine.fillColor = palette.borderBase
        empty.textColor = palette.fgSecondary
        let model = controller.model
        let context = self.context
        drawnContext = context
        let records = (try? model.store.lists()) ?? []
        let lists = records.map { (id: $0.id, title: $0.isInbox ? String(localized: "Inbox") : $0.title) }
        let commands = self.commands(context)
        let query = field.stringValue
        let sections: [CommandBarSections.Section]
        if let drill {
            // Inside a drill-in: its choices, filtered by what's typed, under its title.
            sections = CommandBar.drillSections(drill, query: query, title: drill == "add-to" ? String(localized: "Add “\(adding ?? "")” to") : nil, context)
        } else {
            let hits = CommandSearch.searchWords(query) == nil ? [] : model.store.commandHits(query)
            let results = CommandSearch.results(query, commands: commands, defaults: CommandBar.defaults(context), lists: lists, hits: hits)
            let recent = CommandBarSections.recent(Self.recent, commands: commands, lists: records) { id in
                model.task(id).map { task in
                    .item(taskID: id, title: task.title, listTitle: lists.first { $0.id == task.listID }?.title ?? "", matched: "task", snippet: "")
                }
            }
            sections = CommandBarSections.sections(query: query, results: results, recent: recent, context: context)
        }
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.foregroundColor: palette.fgSecondary, .font: palette.font(17)])
        shown = sections.flatMap(\.results)
        rows = []
        var i = 0
        for section in sections {
            // The quick add row has no title.
            if !section.title.isEmpty { rows.append(section.isFolder ? .folder(section.title) : .header(section.title)) }
            for _ in section.results { rows.append(.result(i, inFolder: section.isFolder)); i += 1 }
        }
        table.reloadData()
        empty.isHidden = !shown.isEmpty
        let want = min(chosen, max(0, shown.count - 1))
        chosen = want
        if let row = tableRow(want) { table.selectRowIndexes([row], byExtendingSelection: false) }
        fit()
    }

    /// The field's hint: what to type here.
    var placeholder: String {
        switch drill {
        case "move": String(localized: "Move to…")
        case "due": String(localized: "Due…")
        case "theme": String(localized: "Theme…")
        case "appearance": String(localized: "Appearance…")
        case "font": String(localized: "Font…")
        case "add-to": String(localized: "Add to…")
        default: String(localized: "Search or type a command…")
        }
    }

    /// Opens a drill-in (its choices in place of everything else), or goes back out of one (nil).
    func open(drill id: String?, adding text: String? = nil) {
        drill = id
        adding = id == nil ? nil : text
        field.stringValue = ""
        chosen = 0
        redraw()
        if let row = tableRow(0) { table.scrollRowToVisible(max(0, row - 1)) }
    }

    func controlTextDidChange(_ obj: Notification) {
        chosen = 0
        redraw()
        if let row = tableRow(0) { table.scrollRowToVisible(max(0, row - 1)) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): chosen = min(chosen + 1, max(0, shown.count - 1))
        case #selector(NSResponder.moveUp(_:)): chosen = max(chosen - 1, 0)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if flags.contains(.command), drill == nil, let words = CommandSearch.searchWords(field.stringValue) {
                open(.showAll(words))
            } else if flags.contains(.option) {
                optionReturn(chosen)
            } else {
                run(chosen)
            }
        case #selector(NSResponder.cancelOperation(_:)):
            if drill != nil { open(drill: nil) } else { dismiss() }
        case #selector(NSResponder.deleteBackward(_:)) where drill != nil && field.stringValue.isEmpty:
            open(drill: nil)
        default: return false
        }
        return true
    }

    @objc func clicked() {
        guard rows.indices.contains(table.clickedRow), case .result(let i, _) = rows[table.clickedRow] else { return }
        run(i)
    }

    /// Runs or opens one of `shown` (0: the first drawn).
    func run(_ index: Int) {
        guard shown.indices.contains(index) else { return }
        open(shown[index])
    }

    /// ⌥↩: a list, or an item with its list, opens as a column beside what's open. On the quick add row: pick the list it goes to.
    func optionReturn(_ index: Int) {
        guard shown.indices.contains(index) else { return }
        let model = controller.model, result = shown[index]
        let place: Selection, item: String?
        switch result {
        case .add(let text): return open(drill: "add-to", adding: text)
        case .list(let id, _): (place, item) = (.list(id), nil)
        case .item(let id, _, _, _, _):
            guard let task = model.task(id) else { return }
            (place, item) = (.list(task.listID), id)
        case .command(let c):
            guard let there = controller.place(command: c.id) else { return }
            (place, item) = (there, nil)
        case .showAll: return
        }
        dismiss()
        Self.recent = CommandBarSections.remember(result.id, in: Self.recent)
        model.openBeside(place, item: item)
    }

    func open(_ result: CommandSearch.Result) {
        let model = controller.model
        // A drill-in opens in the bar.
        if case .command(let c) = result, c.id.hasPrefix("drill:") { return open(drill: String(c.id.dropFirst(6))) }
        let adding = self.adding
        dismiss()
        switch result {
        case .command(let c) where c.id.hasPrefix("addto:"):
            model.activePage.quickAdd(adding ?? "", toList: String(c.id.dropFirst(6)))
        case .command(let c):
            Self.recent = CommandBarSections.remember(result.id, in: Self.recent)
            controller.run(command: c.id)
        case .list(let id, _):
            Self.recent = CommandBarSections.remember(result.id, in: Self.recent)
            model.selection = .list(id)
        case .item(let id, _, _, _, _):
            guard let task = model.task(id) else { return }
            Self.recent = CommandBarSections.remember(result.id, in: Self.recent)
            model.selection = .list(task.listID)
            model.selectedTaskIDs = [id]
        case .showAll(let q): model.selection = .search(q)
        case .add(let text): model.activePage.quickAdd(text, toList: nil)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { height(of: rows[row]) }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .result = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let palette = controller.model.palette
        switch rows[row] {
        case .header(let title):
            // A section's title, as the list's "Completed" looks, at the icons' edge, sitting low.
            let label = NSTextField(labelWithString: "")
            label.attributedStringValue = NSAttributedString(string: String(localized: String.LocalizationValue(title)),
                                                             attributes: [.foregroundColor: palette.buttons, .font: palette.font(13, .semibold)])
            label.setAccessibilityRole(.staticText)
            let cell = NSView()
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Self.iconX),
                label.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -5),
            ])
            return cell
        case .folder(let title):
            // As the sidebar draws a folder over its lists; not a choice.
            let icon = NSImageView()
            icon.image = NSImage.icon("folder", side: Self.iconSide)
            icon.contentTintColor = palette.fgSecondary
            let label = NSTextField(labelWithString: title)
            label.font = palette.font(14)
            label.textColor = palette.fgSecondary
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let cell = NSView()
            for v in [icon, label] as [NSView] {
                v.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(v)
            }
            NSLayoutConstraint.activate([
                icon.centerXAnchor.constraint(equalTo: cell.leadingAnchor, constant: Self.iconX + 9),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Self.textX),
                label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -8),
                label.firstBaselineAnchor.constraint(equalTo: cell.centerYAnchor, constant: SidebarCell.baseline(palette.font(14))),
            ])
            return cell
        case .result(let index, let inFolder):
            return resultCell(shown[index], on: index == chosen, inset: inFolder ? Self.folderInset : 0, palette: palette)
        }
    }

    /// One result: icon · label, and the shortcut's keys, a switch or a detail at the end.
    func resultCell(_ result: CommandSearch.Result, on: Bool, inset: CGFloat = 0, palette: Palette) -> NSView {
        // The chosen row is a soft fill (bg.base), so text and icons keep their colours on it.
        let ink = palette.fgPrimary
        let quiet = palette.fgSecondary
        let p = self.parts(result)
        // A to-do has the list's checkbox; everything else its SF Symbol.
        let icon: NSView
        if let done = p.checkbox {
            let box = CommandCheckbox(on: done, empty: palette.fillBase, fill: palette.solidBase, tick: palette.onSolid)
            box.widthAnchor.constraint(equalToConstant: 16).isActive = true
            box.heightAnchor.constraint(equalToConstant: 16).isActive = true
            icon = box
        } else {
            let symbol = NSImageView()
            symbol.image = NSImage.icon(p.symbol, side: Self.iconSide, smartList: p.place)
            symbol.contentTintColor = palette.fgSecondary
            icon = symbol
        }
        // One line: the title, then what matched in it (secondary), cut at the end.
        let label = NSTextField(labelWithString: "")
        // The field's own font too: a single-line field draws by its line, and another font there puts the text a point high.
        label.font = palette.font(14)
        let text = NSMutableAttributedString(string: p.text, attributes: [.foregroundColor: ink, .font: palette.font(14)])
        if !p.snippet.isEmpty {
            text.append(NSAttributedString(string: "  " + p.snippet, attributes: [.foregroundColor: quiet, .font: palette.font(14)]))
        }
        // The attributed string's own paragraph style decides the cut: an ellipsis at the end.
        let cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingTail
        text.addAttribute(.paragraphStyle, value: cut, range: NSRange(location: 0, length: text.length))
        label.attributedStringValue = text
        label.maximumNumberOfLines = 1
        label.usesSingleLineMode = true
        label.cell?.wraps = false
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.init(1), for: .horizontal)
        let end = NSStackView()
        end.orientation = .horizontal
        end.spacing = 4
        end.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        if let isOn = p.toggle {
            let toggle = WhenSwitch()
            toggle.paint(on: isOn, fill: isOn ? palette.buttons : palette.fillBase)
            end.addArrangedSubview(toggle)
            label.setAccessibilityValue(isOn ? String(localized: "On") : String(localized: "Off"))
        } else if !p.keys.isEmpty {
            for key in p.keys {
                end.addArrangedSubview(KeyCap(key, fill: palette.fillBase,
                                              ink: quiet, font: palette.font(11, .semibold)))
            }
            label.setAccessibilityHelp(p.keys.joined())
        } else if !p.detail.isEmpty {
            let detail = NSTextField(labelWithString: "")
            detail.font = palette.font(12)
            let font = palette.font(12)
            detail.attributedStringValue = p.detailIsKeys ? .keys(p.detail, font: font, color: quiet)
                : NSAttributedString(string: p.detail, attributes: [.foregroundColor: quiet, .font: font])
            detail.setAccessibilityLabel(p.detail)
            detail.maximumNumberOfLines = 1
            detail.lineBreakMode = .byTruncatingTail
            end.addArrangedSubview(detail)
        }
        let cell = NSView()
        for v in [icon, label, end] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: cell.leadingAnchor, constant: Self.iconX + 9 + inset),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Self.textX + inset),
            // The capitals sit on the row's middle, as the icon does and as in the sidebar.
            label.firstBaselineAnchor.constraint(equalTo: cell.centerYAnchor, constant: SidebarCell.baseline(palette.font(14))),
            end.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 12),
            end.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            end.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            end.widthAnchor.constraint(lessThanOrEqualToConstant: 180),
        ])
        return cell
    }

    /// What a result's row draws: its SF Symbol, its text, the shortcut's keys,
    /// a switch (a setting: on or off) or a detail (an item's list).
    struct Parts { var symbol: String, place = false, text: String, keys: [String] = [], toggle: Bool? = nil, detail = "", detailIsKeys = false, snippet = "", checkbox: Bool? = nil }

    func parts(_ r: CommandSearch.Result) -> Parts {
        switch r {
        case .command(let c):
            // ✓ marks the current appearance or font (a mark at the end, not a key).
            let current = c.hint == "✓"
            let keys = current ? [] : CommandBarSections.keys(c.hint.isEmpty ? Self.macHints[c.id] ?? "" : c.hint)
            if c.id == "sound" {
                return Parts(symbol: "speaker.wave.2", text: String(localized: "Completion sound"), toggle: drawnContext?.soundOn ?? true)
            }
            // Under Go to, a place is its name ("Today", not "Go to Today").
            let text = c.id.hasPrefix("go:") ? String(c.label.dropFirst(String(localized: "Go to ").count)) : c.label
            // A drill-in shows it opens more.
            return Parts(symbol: CommandBar.symbol(command: c.id, done: drawnContext?.selected?.completed ?? false), place: c.id.hasPrefix("go:"), text: text, keys: keys,
                         detail: c.id.hasPrefix("drill:") ? "›" : current ? "✓" : "", detailIsKeys: true)
        case .list(_, let title):
            return Parts(symbol: "list.bullet", text: title)
        case .item(let id, let title, let list, let matched, let snippet):
            let task = controller.model.task(id)
            let kind = task?.kind ?? .todo
            let found = matched == "task" ? "" : snippet.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
                .replacingOccurrences(of: "\n", with: " ")
            return Parts(symbol: CommandBar.symbol(item: kind), text: title, detail: list, snippet: found,
                         checkbox: kind == .todo ? task?.completed ?? false : nil)
        case .showAll(let q):
            return Parts(symbol: "magnifyingglass", text: String(localized: "Show all results for “\(q)”"), keys: ["⌘", "↩"])
        case .add(let q):
            let list = drawnContext?.addTo.map { $0.isInbox ? String(localized: "Inbox") : $0.title } ?? String(localized: "Inbox")
            return Parts(symbol: "plus.circle", text: String(localized: "Add “\(q)” to \(list)"), detail: String(localized: "⌥↩ Other list"), detailIsKeys: true)
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = PaletteRowView()
        view.tint = controller.model.palette.bgBase
        return view
    }

    /// A click on a row chooses it.
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard rows.indices.contains(table.selectedRow), case .result(let i, _) = rows[table.selectedRow], i != chosen else { return }
        chosen = i
    }
}

extension MainWindowController {
    @objc func showCommandBar(_ sender: Any?) { CommandBarPanel.toggle(self) }

    /// Where a Go to command goes.
    func place(command id: String) -> Selection? {
        guard id.hasPrefix("go:") else { return nil }
        if id == "go:inbox" { return (try? model.store.lists())?.first(where: \.isInbox).map { .list($0.id) } }
        return Store.SmartList(rawValue: String(id.dropFirst(3))).map { .smart($0) }
    }

    /// Runs a command bar command by id, on the selected item.
    func run(command id: String) {
        // On the list in use, of several side by side; going somewhere is the window's.
        let window = self.model, model = window.activePage, tasks = activeTasks, detail = pages.activeDetail
        let task = model.selectedTaskIDs.count == 1 ? model.task(model.selectedTaskIDs[0]) : nil
        func onTask(_ f: @escaping @Sendable (SyncEngine, String) async throws -> Void) {
            guard let id = task?.id else { return }
            model.perform { try await f($0, id) }
        }
        switch id {
        case "complete": if let task { model.tapComplete(task, pause: Motion.completionPause) }
        case "star": if let task { model.changeStars([task.id], to: !task.starred) }
        case "quicklook": tasks.quickLookSelected()
        case "rename": NotificationCenter.default.post(name: .editTaskTitle, object: model)
        case "due-today": let d = Store.localDate(); onTask { try await $0.updateTask($1) { $0.dueDate = d } }
        case "due-tomorrow":
            let d = Store.localDate(Date().addingTimeInterval(86_400)); onTask { try await $0.updateTask($1) { $0.dueDate = d } }
        case "due-none": onTask { try await $0.updateTask($1) { $0.dueDate = nil } }
        case "due-next-week":
            let d = Store.localDate(Date().addingTimeInterval(7 * 86_400)); onTask { try await $0.updateTask($1) { $0.dueDate = d } }
        case "due-pick": if task != nil { detail.showDuePlan(detail.whenChip) }
        case "new-todo": tasks.newTask(nil)
        case "new-list": sidebar.newList(nil)
        case "add-file": tasks.pickFilesToAdd(nil)
        case "add-link":
            if let address = Prompt.text(String(localized: "Add Link"), message: String(localized: "The address to add."), placeholder: "https://…", initial: "") {
                model.addLink(address)
            }
        case "add-link-clipboard": if let address = CommandBarPanel.clipboardURL() { model.addLink(address) }
        case let s where s.hasPrefix("go:"): if let place = place(command: s) { window.selection = place }
        case "totodo": onTask { try await $0.setKind($1, .todo) }
        case "link": detail.showPlusMenu(detail.plusButton)
        case "delete": tasks.deleteTasks(nil)
        case "new-page": tasks.newPage(nil)
        case "sidebar": split.toggleSidebar(nil)
        case "help": HelpPanel.show(.shortcuts)
        case "sound":
            let on = (try? model.store.setting("sounds")) != "false"
            model.perform { try await $0.setSetting("sounds", on ? "false" : "true") }
        case let s where s.hasPrefix("theme:"):
            let name = String(s.dropFirst(6))
            model.perform { try await $0.chooseTheme(name) }
            Sounds.preview(Theme.named(name).sound)
        case let s where s.hasPrefix("move:"):
            // As the menus move it: Undo puts it back.
            if let id = task?.id { tasks.move([id], to: String(s.dropFirst(5))) }
        // Mode and font: the setting Settings ▸ Appearance writes.
        case let s where s.hasPrefix("appearance:"):
            let mode = String(s.dropFirst(11)); model.perform { try await $0.setSetting("appearance", mode) }
        case let s where s.hasPrefix("font:"):
            let font = String(s.dropFirst(5)); model.perform { try await $0.setSetting("font", font) }
        default: break
        }
    }
}


extension AppModel {
    /// ⌘K's quick add: what's typed as a to-do, its dates and #tags read from the words, where
    /// the add field adds (nil) or to the list picked with ⌥↩.
    func quickAdd(_ text: String, toList listID: String?) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        Sounds.play(.add)
        guard let listID, listID != listForNewTasks else { return addTask(text, dates: .read) }
        perform { engine in _ = try await engine.addItem(text, toList: listID, dates: .read) }
    }

    /// Add link…: a link item where the add field adds, titled from its page once read.
    func addLink(_ address: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, let listID = listForNewTasks else { return }
        perform { engine in
            let item = try await engine.addItem(address, toList: listID, dates: .tapped(nil))
            Task { await engine.titleLinkItemFromPage(item.id) }
        }
    }
}


extension MainWindowController {
    /// Joins a list or shared folder with a pasted invite link.
    @objc func joinWithLink(_ sender: Any?) {
        let pasted = TaskLinks.pasteboard.string(forType: .string).flatMap { InviteLink.token(in: $0) != nil ? $0 : nil } ?? ""
        guard let text = Prompt.text(String(localized: "Join with Invite Link"), message: String(localized: "Paste the link someone sent you."),
                                     placeholder: "https://…/join/…", initial: pasted) else { return }
        join(inviteLink: text)
    }

    func join(inviteLink text: String) {
        let model = self.model
        Task { @MainActor in
            do {
                switch try await model.engine.join(inviteLink: text) {
                case .list(let id): model.selection = .list(id)
                case .folder(let id):
                    if let first = try? model.store.lists().first(where: { $0.sharedFolderID == id }) { model.selection = .list(first.id) }
                }
            } catch {
                model.present(error)
            }
        }
    }
}


/// The chosen row: the theme's ground (bg.base) on the raised card, radius 8, the full row:
/// one step off the card, softer than any fill.
final class PaletteRowView: NSTableRowView {
    var tint: NSColor = .clear { didSet { needsDisplay = true } }
    override func drawSelection(in dirtyRect: NSRect) {
        tint.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
    override var isEmphasized: Bool { get { false } set {} }
}

/// One key of a shortcut: a 20-point rounded square (wider for a word), its
/// mark centred. Draws only.
final class KeyCap: NSView {
    let text: NSAttributedString
    let fill: NSColor
    /// Our drawing of the key (⌘, ↩…), where there is one.
    let mark: NSImage?
    init(_ key: String, fill: NSColor, ink: NSColor, font: NSFont) {
        text = NSAttributedString(string: key, attributes: [.font: font, .foregroundColor: ink])
        self.fill = fill
        mark = key.count == 1 ? key.first.flatMap { WxIcon.key[$0] }.flatMap { NSImage.icon($0, color: ink, side: 16) } : nil
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: mark == nil ? max(20, ceil(text.size().width) + 10) : 20, height: 20) }
    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        if let mark { return mark.draw(in: NSRect(x: bounds.midX - 8, y: bounds.midY - 8, width: 16, height: 16)) }
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}

/// A clear-through dimming sheet over a window; a click on it calls `onClick`.
final class ScrimWindow: NSWindow {
    var onClick: (() -> Void)?
    init(over window: NSWindow, color: NSColor) {
        super.init(contentRect: window.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = false
        let view = ScrimView()
        view.color = color
        view.wantsLayer = true
        view.layer?.cornerRadius = 12
        view.onClick = { [weak self] in self?.onClick?() }
        contentView = view
        setFrame(window.frame, display: false)
    }
    override var canBecomeKey: Bool { false }
}

final class ScrimView: NSView {
    var color: NSColor = .clear
    var onClick: (() -> Void)?
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
    }
    override func mouseDown(with event: NSEvent) { onClick?() }
}


/// A to-do's checkbox in a result: the list's (ThemeCheckbox's shape and colours), drawn only.
final class CommandCheckbox: NSView {
    let on: Bool, empty: NSColor, fill: NSColor, tick: NSColor
    init(on: Bool, empty: NSColor, fill: NSColor, tick: NSColor) {
        (self.on, self.empty, self.fill, self.tick) = (on, empty, fill, tick)
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    nonisolated override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        if on { return ThemeCheckbox.drawChecked(in: bounds, fill: fill, tick: tick, flipped: true, motion: .settled) }
        let radius = bounds.width * 7 / 24
        empty.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}
