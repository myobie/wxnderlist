import AppKit
import WxCore

/// Settings ▸ Lists: each smart list with what it looks for, and the saved searches, which are added, renamed,
/// changed and deleted here too. One is open for editing at a time. Drawn from the store and what's being edited.
final class ListsPane: NSObject, NSTextFieldDelegate {
    enum Edited: Equatable {
        case smart(Store.SmartList)
        case saved(String)
        /// One not saved yet.
        case new
    }

    let model: AppModel
    /// The pane changed its height.
    private let resized: (NSView) -> Void
    private let smartGroup = SettingsGroup([])
    private let savedGroup = SettingsGroup([])
    private let addButton = NSButton()
    private(set) lazy var view: NSStackView = SettingsWindowController.pane([
        SettingsGroup.heading(String(localized: "Smart lists")), smartGroup,
        SettingsGroup.note(String(localized: "Automatic shows a list only when it has to-dos.")),
        SettingsGroup.heading(String(localized: "Saved searches")), savedGroup, Self.leading(addButton),
    ], spacing: 8)

    /// What's open for editing, and what's been changed there and isn't kept yet (session state).
    private(set) var edited: Edited?
    private(set) var draft = ItemQuery()
    private(set) var draftName = ""
    /// The editor's own views, kept while it's open so typing goes on through a redraw.
    let field = QueryField(least: 36)
    let nameField = NSTextField()
    private let mineBox = NSButton(checkboxWithTitle: String(localized: "Only mine"), target: nil, action: nil)
    private let doneButton = NSButton(title: "", target: nil, action: nil)
    private let otherButton = NSButton(title: "", target: nil, action: nil)
    private lazy var editor = makeEditor()
    private var drawn = ""

    init(model: AppModel, resized: @escaping (NSView) -> Void) {
        self.model = model
        self.resized = resized
        super.init()
        addButton.title = String(localized: "New Saved Search")
        addButton.bezelStyle = .rounded
        addButton.target = self
        addButton.action = #selector(addNew)
        view.setCustomSpacing(24, after: view.arrangedSubviews[2])
        reload()
    }

    private static func leading(_ button: NSView) -> NSView {
        let row = NSStackView()
        row.setViews([button], in: .leading)
        return row
    }

    // MARK: Drawing

    func reload() {
        let palette = model.palette, words = QueryWords(model.store)
        let saved = (try? model.store.savedSearches()) ?? []
        // What was being edited may be gone (deleted on another device).
        if case .saved(let id)? = edited, !saved.contains(where: { $0.id == id }) { edited = nil }
        let queries = Store.SmartList.allCases.map { (try? model.store.query($0)) ?? .standard($0) }
        let shown = Store.SmartList.allCases.map { (try? model.store.setting("smart_list.\($0.rawValue)")) ?? "" }
        let signature = "\(queries.map { words.describe($0) })|\(shown)|\(saved.map { $0.title + words.describe($0.query) + $0.id })|\(edited as Any)|\(palette.signature)"
        if signature != drawn {
            drawn = signature
            smartGroup.show(zip(Store.SmartList.allCases, queries).map { smartRow($0, $1, words: words, palette: palette) })
            var rows = saved.map { savedRow($0, words: words, palette: palette) }
            if edited == .new { rows.append(editor) }
            if rows.isEmpty {
                let none = SettingsGroup.note(String(localized: "None yet. Save one from Search in the sidebar, or add one here."))
                rows = [SettingsGroup.row([none], [])]
            }
            savedGroup.show(rows)
        }
        drawEditor(words: words, palette: palette)
        resized(view)
    }

    private func icon(_ image: NSImage?, _ palette: Palette) -> NSView {
        let icon = NSImageView(image: image ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        icon.contentTintColor = palette.navIcon
        icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        return icon
    }

    /// Its name, and what it looks for under it.
    private func names(_ title: String, _ about: String) -> NSView {
        let name = NSTextField(labelWithString: title), query = NSTextField(labelWithString: about)
        query.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        query.textColor = .secondaryLabelColor
        query.toolTip = about
        for field in [name, query] {
            field.lineBreakMode = .byTruncatingTail
            field.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        }
        let stack = NSStackView(views: [name, query])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        return stack
    }

    private func button(_ symbol: String, _ label: String, _ id: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage.icon(symbol, label, pointSize: 14) ?? NSImage(), target: self, action: action)
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.identifier = .init(id)
        return button
    }

    /// A row, with the editor under it while it's open.
    private func row(_ leading: [NSView], _ trailing: [NSView], open: Bool) -> NSView {
        let row = SettingsGroup.row(leading, trailing, height: 48)
        guard open else { return row }
        let both = NSStackView(views: [row, editor])
        both.orientation = .vertical
        both.alignment = .leading
        both.spacing = 0
        for view in [row, editor] { view.widthAnchor.constraint(equalTo: both.widthAnchor).isActive = true }
        return both
    }

    private func smartRow(_ kind: Store.SmartList, _ query: ItemQuery, words: QueryWords, palette: Palette) -> NSView {
        let show = SettingsWindowController.popup(SettingOptions.smartList.map { (String(localized: String.LocalizationValue($0.label)), $0.value) }, width: nil, as: SettingPopUp())
        let key = "smart_list.\(kind.rawValue)"
        show.follow { [model] in (try? model.store.setting(key)) ?? "" }
        show.redraw()
        show.identifier = .init(key)
        show.target = self
        show.action = #selector(pickShown(_:))
        show.isBordered = false
        show.setAccessibilityLabel(kind.title)
        let about = kind == .agents ? String(localized: "Assigned to your agents") : words.describe(query)
        let image = NSImage.icon(kind.symbol, pointSize: 15, weight: .regular, smartList: true)
        let open = edited == .smart(kind)
        let edit = ItemQuery.canEdit(kind) && !open ? [button("pencil", String(localized: "Edit what \(kind.title) shows"), kind.rawValue, #selector(editSmart(_:)))] : []
        return row([icon(image, palette), names(kind.title, about)], [show] + edit, open: open)
    }

    private func savedRow(_ search: SavedSearch, words: QueryWords, palette: Palette) -> NSView {
        let mark: NSView
        if let emoji = search.emoji {
            let label = NSTextField(labelWithString: emoji)
            label.font = .systemFont(ofSize: 15)
            label.alignment = .center
            label.widthAnchor.constraint(equalToConstant: 20).isActive = true
            mark = label
        } else {
            mark = icon(NSImage.icon("magnifyingglass", pointSize: 15), palette)
        }
        let open = edited == .saved(search.id)
        let buttons = [button("pencil", String(localized: "Edit \(search.name)"), search.id, #selector(editSaved(_:))),
                       button("trash", String(localized: "Delete \(search.name)"), search.id, #selector(deleteSaved(_:)))]
        return row([mark, names(search.name, words.describe(search.query))], open ? [buttons[1]] : buttons, open: open)
    }

    // MARK: Editing

    private func makeEditor() -> NSView {
        nameField.placeholderString = String(localized: "Name, with an emoji first for its icon")
        nameField.delegate = self
        nameField.setAccessibilityIdentifier("saved-search-name")
        mineBox.target = self
        mineBox.action = #selector(toggleMine)
        mineBox.toolTip = String(localized: "Only what you added or what's assigned to you")
        for button in [doneButton, otherButton] { button.bezelStyle = .rounded; button.target = self }
        doneButton.action = #selector(done)
        otherButton.action = #selector(other)
        field.placeholder = String(localized: "Words, or “due today”, “starred”, a name, #tag…")
        field.onChange = { [weak self] query, _ in
            guard let self else { return }
            draft = query
            drawEditor(words: QueryWords(model.store), palette: model.palette)
        }
        field.onHeight = { [weak self] _ in self.map { $0.resized($0.view) } }
        field.onLeave = { [weak self] in self?.close() }
        field.onReturn = { [weak self] in self?.done() }
        let buttons = SettingsGroup.row([mineBox], [otherButton, doneButton], height: 28)
        let stack = NSStackView(views: [nameField, field, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 12, right: 0)
        for view in [nameField, field, buttons] { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }

    private func drawEditor(words: QueryWords, palette: Palette) {
        guard let edited else { return }
        var smart: Store.SmartList?
        if case .smart(let kind) = edited { smart = kind }
        nameField.isHidden = smart != nil
        if nameField.stringValue != draftName { nameField.stringValue = draftName }
        field.fixed = smart == .completed ? [.completed] : []
        field.show(draft, words: words, palette: palette)
        mineBox.isHidden = smart.map { !ItemQuery.offersMe($0) } ?? false
        mineBox.state = draft.onlyMine ? .on : .off
        doneButton.title = edited == .new ? String(localized: "Add") : String(localized: "Save")
        doneButton.isEnabled = smart != nil || (!draft.isEmpty && !draftName.allSatisfy(\.isWhitespace))
        // A smart list you changed can be its own again.
        let canReset = smart.map { draft != .standard($0) } ?? false
        otherButton.title = canReset ? String(localized: "Use Default") : String(localized: "Cancel")
    }

    private func open(_ what: Edited, _ query: ItemQuery, name: String = "") {
        edited = what
        draft = query
        draftName = name
        field.field.stringValue = query.words
        reload()
        view.window?.makeFirstResponder(what == .new ? nameField : field.field)
    }

    private func close() {
        view.window?.makeFirstResponder(nil)
        edited = nil
        draft = ItemQuery()
        draftName = ""
        reload()
    }

    /// Settings closed: what wasn't saved is let go.
    func reset() { if edited != nil { close() } }

    @objc func editSmart(_ sender: NSButton) {
        guard let kind = Store.SmartList(rawValue: sender.identifier?.rawValue ?? "") else { return }
        open(.smart(kind), (try? model.store.query(kind)) ?? .standard(kind))
    }

    @objc func editSaved(_ sender: NSButton) {
        guard let search = (try? model.store.savedSearch(sender.identifier?.rawValue ?? "")) ?? nil else { return }
        open(.saved(search.id), search.query, name: search.title)
    }

    @objc func addNew() { open(.new, ItemQuery()) }

    @objc func deleteSaved(_ sender: NSButton) {
        guard let search = (try? model.store.savedSearch(sender.identifier?.rawValue ?? "")) ?? nil,
              Prompt.confirm("Delete the search “\(search.title)”?", message: String(localized: "What it finds stays where it is."), button: String(localized: "Delete")) else { return }
        model.perform { try await $0.deleteSavedSearch(search.id) }
    }

    @objc func toggleMine() {
        draft.onlyMine = mineBox.state == .on
        drawEditor(words: QueryWords(model.store), palette: model.palette)
    }

    func controlTextDidChange(_ obj: Notification) {
        draftName = nameField.stringValue
        drawEditor(words: QueryWords(model.store), palette: model.palette)
    }

    @objc func done() {
        guard let edited, doneButton.isEnabled else { return }
        let query = draft, name = draftName
        switch edited {
        case .smart(let kind): model.perform { try await $0.setQuery(kind, query) }
        case .saved(let id): model.perform { try await $0.updateSavedSearch(id, title: name, query: query) }
        case .new: model.perform { try await $0.addSavedSearch(name, query) }
        }
        close()
    }

    @objc func other() {
        if case .smart(let kind)? = edited, draft != .standard(kind) {
            draft = .standard(kind)
            field.field.stringValue = ""
            drawEditor(words: QueryWords(model.store), palette: model.palette)
        } else {
            close()
        }
    }

    @objc func pickShown(_ sender: NSPopUpButton) {
        guard let key = sender.identifier?.rawValue, let value = sender.selectedItem?.representedObject as? String else { return }
        model.perform { try await $0.setSetting(key, value) }
    }
}
