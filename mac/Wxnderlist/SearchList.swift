import AppKit
import WxCore

/// A search as a list, or a smart list whose query is being changed: the search field where other lists have the
/// add field, Save and ×.
extension TaskListViewController {
    func setUpSearch() {
        saveSearchButton.target = self
        saveSearchButton.action = #selector(saveSearch(_:))
        saveSearchButton.setAccessibilityIdentifier("save-search")
        clearSearchButton.target = self
        clearSearchButton.action = #selector(clearSearch(_:))
        queryField.isHidden = true
        queryField.onChange = { [weak self] query, _ in self?.model.look(for: query) }
        queryField.onHeight = { [weak self] _ in self?.fitSearch() }
        queryField.onFocus = { [weak self] on in if on { self?.model.activate() } }
        queryField.onLeave = { [weak self] in
            guard let self else { return }
            view.window?.makeFirstResponder(table)
            // A smart list with nothing changed is itself again.
            if model.editingSmart, model.changedQuery == nil { model.endEditingQuery() }
        }
        defaultSearchButton.target = self
        defaultSearchButton.action = #selector(useDefaultQuery(_:))
        queryField.askWords = { [weak self] in self.map { QueryWords($0.model.store) } ?? QueryWords() }
    }

    /// As tall as its lines in a search; the add field's 44 elsewhere.
    private func fitSearch() {
        let height = queryField.isHidden ? 44 : max(queryField.height, 44)
        if wellHeight.constant != height { wellHeight.constant = height }
    }

    func drawSearch() {
        guard let query = model.query else {
            queryField.isHidden = true
            return fitSearch()
        }
        let palette = model.palette
        queryField.isHidden = false
        let smart = smartKind, saved = smart != nil || model.selection != .search
        let changed = saved ? model.changedQuery != nil : !query.isEmpty
        saveSearchButton.fill = palette.buttons
        saveSearchButton.say(smart != nil && !changed ? String(localized: "Done") : saved ? String(localized: "Save") : String(localized: "Save Search"), font: palette.font(PillButton.fontSize, .semibold), ink: palette.onFilterOn)
        saveSearchButton.toolTip = saved ? String(localized: "Save the changes to this search") : String(localized: "Keep this search in the sidebar")
        clearSearchButton.fill = .clear
        clearSearchButton.show("xmark", side: 16, ink: palette.fgSecondary)
        let clear = saved ? String(localized: "Undo the changes") : String(localized: "Clear")
        clearSearchButton.toolTip = clear
        clearSearchButton.setAccessibilityLabel(clear)
        // A smart list you changed can be its own again.
        defaultSearchButton.fill = palette.bgBase
        defaultSearchButton.say(String(localized: "Use Default"), font: palette.font(PillButton.fontSize, .semibold), ink: palette.fgSecondary)
        var ends: [NSView] = smart.map { query == .standard($0) } ?? true ? [] : [defaultSearchButton]
        if smart != nil || (changed && !query.isEmpty) { ends.append(saveSearchButton) }
        if changed { ends.append(clearSearchButton) }
        queryField.ends = ends
        queryField.fixed = smart.map { query.fixed(in: $0) } ?? []
        queryField.show(query, words: QueryWords(model.store), palette: palette)
        fitSearch()
    }

    @objc func typeSearch() {
        guard model.query != nil else { return }
        // From Settings: the list comes to the front.
        if view.window?.isVisible == true, view.window?.isKeyWindow == false { view.window?.makeKeyAndOrderFront(nil) }
        view.window?.makeFirstResponder(queryField.field)
    }

    @objc func saveSearch(_ sender: Any?) {
        // Anything still being typed is in the search already.
        view.window?.makeFirstResponder(table)
        model.saveSearch()
    }

    @objc func clearSearch(_ sender: Any?) {
        model.look(for: model.keptQuery ?? ItemQuery())
        typeSearch()
    }

    @objc func useDefaultQuery(_ sender: Any?) {
        if let smartKind { model.look(for: .standard(smartKind)) }
    }
}
