import AppKit
import WxCore

/// Settings ▸ Lists: the smart lists and the saved searches, which are renamed and deleted
/// here too. A pencil opens the list itself with its query in the search field, so what it finds is seen as it's
/// changed (`AppModel.editQuery`). Drawn from the store.
final class ListsPane: NSObject, NSTextFieldDelegate {
    let model: AppModel
    /// The pane changed its height.
    private let resized: (NSView) -> Void
    private let smartGroup = SettingsGroup([])
    private let savedGroup = SettingsGroup([])
    private let addButton = NSButton()
    private(set) lazy var view: NSStackView = SettingsWindowController.pane([
        SettingsGroup.heading(String(localized: "Smart lists")), smartGroup,
        SettingsGroup.note(String(localized: "Automatic shows a list only when there's something in it.")),
        SettingsGroup.heading(String(localized: "Saved searches")), savedGroup, Self.leading(addButton),
    ], spacing: 8)
    private var drawn = ""

    init(model: AppModel, resized: @escaping (NSView) -> Void) {
        self.model = model
        self.resized = resized
        super.init()
        addButton.title = String(localized: "New Search List")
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
        // A name being typed isn't redrawn under you.
        if renaming != nil { return }
        let palette = model.palette, words = QueryWords(model.store)
        let saved = (try? model.store.savedSearches()) ?? []
        let queries = Store.SmartList.allCases.map { (try? model.store.query($0)) ?? .standard($0) }
        let shown = Store.SmartList.allCases.map { (try? model.store.setting("smart_list.\($0.rawValue)")) ?? "" }
        let trash = (try? model.store.setting(TrashWords.setting)) ?? ""
        let signature = "\(trash)|\(queries.map { words.describe($0) })|\(shown)|\(saved.map { $0.title + words.describe($0.query) + $0.id })|\(palette.signature)"
        guard signature != drawn else { return }
        drawn = signature
        smartGroup.show(zip(Store.SmartList.allCases, queries).map { smartRow($0, $1, words: words, palette: palette) } + [trashRow(palette)])
        let none = SettingsGroup.row([SettingsGroup.note(String(localized: "None yet. Save one from Search in the sidebar."))], [])
        savedGroup.show(saved.isEmpty ? [none] : saved.map { savedRow($0, words: words, palette: palette) })
        resized(view)
    }

    private func icon(_ image: NSImage?, _ palette: Palette) -> NSView {
        let icon = NSImageView(image: image ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        icon.contentTintColor = palette.navIcon
        icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        return icon
    }

    /// Its name. What it looks for is in the tooltip, and in the search field its pencil opens.
    private func name(_ field: NSTextField, _ about: String) -> NSTextField {
        field.toolTip = about
        field.lineBreakMode = .byTruncatingTail
        field.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        return field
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

    /// The Trash: shown or not, and no query to edit.
    private func trashRow(_ palette: Palette) -> NSView {
        // As wide as the pencil the others have, so the choices line up.
        let room = button("pencil", "", "", #selector(editSmart(_:)))
        room.isEnabled = false
        room.alphaValue = 0
        room.setAccessibilityElement(false)
        return SettingsGroup.row([icon(NSImage.icon(TrashWords.symbol, pointSize: 15), palette), NSTextField(labelWithString: String(localized: "Trash"))],
                                 [shownPopUp(TrashWords.setting, String(localized: "Trash")), room])
    }

    private func shownPopUp(_ key: String, _ title: String) -> NSPopUpButton {
        let show = SettingsWindowController.popup(SettingOptions.smartList.map { (String(localized: String.LocalizationValue($0.label)), $0.value) }, width: nil, as: SettingPopUp())
        show.follow { [model] in (try? model.store.setting(key)) ?? "" }
        show.redraw()
        show.identifier = .init(key)
        show.target = self
        show.action = #selector(pickShown(_:))
        show.isBordered = false
        show.setAccessibilityLabel(title)
        return show
    }

    private func smartRow(_ kind: Store.SmartList, _ query: ItemQuery, words: QueryWords, palette: Palette) -> NSView {
        let show = shownPopUp("smart_list.\(kind.rawValue)", kind.title)
        let image = NSImage.icon(kind.symbol, pointSize: 15, weight: .regular, smartList: true)
        let edit = button("pencil", String(localized: "Edit what \(kind.title) shows"), kind.rawValue, #selector(editSmart(_:)))
        return SettingsGroup.row([icon(image, palette), name(NSTextField(labelWithString: kind.title), words.describe(query))], [show, edit])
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
        // Click the name to change it.
        let title = NSTextField(string: search.name)
        title.isBordered = false
        title.drawsBackground = false
        title.focusRingType = .none
        title.delegate = self
        title.identifier = .init(search.id)
        title.placeholderString = String(localized: "Name, with an emoji first for its icon")
        title.cell?.usesSingleLineMode = true
        title.widthAnchor.constraint(equalToConstant: 330).isActive = true
        let buttons = [button("pencil", String(localized: "Edit \(search.name)"), search.id, #selector(editSaved(_:))),
                       button("trash", String(localized: "Delete \(search.name)"), search.id, #selector(deleteSaved(_:)))]
        return SettingsGroup.row([mark, name(title, words.describe(search.query))], buttons)
    }

    // MARK: Changing

    /// The saved search being named (session state).
    private var renaming: NameEdit?

    func controlTextDidBeginEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let search = search(field) else { return }
        renaming = NameEdit(id: search.id, original: search.title)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let search = search(field) else { return }
        defer { renaming = nil; drawn = ""; reload() }
        let typed = field.stringValue
        let cancelled = (obj.userInfo?["NSTextMovement"] as? Int) == NSTextMovement.cancel.rawValue
        // Only the name beside the icon was shown: the icon stays unless a new one is typed.
        guard typed != search.name else { return }
        let whole = search.emoji.map { ListTitle.split(typed).emoji == nil ? "\($0) \(typed)" : typed } ?? typed
        guard !typed.allSatisfy(\.isWhitespace), let title = NameEdit(id: search.id, original: search.title).rename(to: whole, cancelled: cancelled) else { return }
        model.perform { try await $0.updateSavedSearch(search.id, title: title) }
    }

    private func search(_ control: NSControl) -> SavedSearch? { (try? model.store.savedSearch(control.identifier?.rawValue ?? "")) ?? nil }

    /// Settings closed: a name being typed is kept, as it is anywhere else you click away.
    func reset() { if renaming != nil { view.window?.makeFirstResponder(nil) } }

    @objc func editSmart(_ sender: NSButton) {
        if let kind = Store.SmartList(rawValue: sender.identifier?.rawValue ?? "") { model.windowModel.editQuery(of: .smart(kind)) }
    }

    @objc func editSaved(_ sender: NSButton) {
        if let search = search(sender) { model.windowModel.editQuery(of: .saved(search.id)) }
    }

    @objc func addNew() { model.windowModel.editQuery(of: .search) }

    @objc func deleteSaved(_ sender: NSButton) {
        guard let search = search(sender),
              Prompt.confirm("Delete the search “\(search.title)”?", message: String(localized: "What it finds stays where it is."), button: String(localized: "Delete")) else { return }
        model.perform { try await $0.deleteSavedSearch(search.id) }
    }

    @objc func pickShown(_ sender: NSPopUpButton) {
        guard let key = sender.identifier?.rawValue, let value = sender.selectedItem?.representedObject as? String else { return }
        model.perform { try await $0.setSetting(key, value) }
    }
}
