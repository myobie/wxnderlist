import AppKit
import WxCore

/// A search as a list: its field where other lists have the add field, Save and ×.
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
        queryField.onLeave = { [weak self] in self.map { _ = $0.view.window?.makeFirstResponder($0.table) } }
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
        let saved = if case .saved? = model.selection { true } else { false }
        let changed = saved ? model.changedQuery != nil : !query.isEmpty
        saveSearchButton.fill = palette.buttons
        saveSearchButton.say(saved ? String(localized: "Save") : String(localized: "Save Search"), font: palette.font(PillButton.fontSize, .semibold), ink: palette.onFilterOn)
        saveSearchButton.toolTip = saved ? String(localized: "Save the changes to this search") : String(localized: "Keep this search in the sidebar")
        saveSearchButton.isHidden = query.isEmpty
        clearSearchButton.fill = .clear
        clearSearchButton.show("xmark", side: 16, ink: palette.fgSecondary)
        let clear = saved ? String(localized: "Undo the changes") : String(localized: "Clear")
        clearSearchButton.toolTip = clear
        clearSearchButton.setAccessibilityLabel(clear)
        queryField.ends = !changed ? [] : query.isEmpty ? [clearSearchButton] : [saveSearchButton, clearSearchButton]
        queryField.show(query, words: QueryWords(model.store), palette: palette)
        fitSearch()
    }

    @objc func typeSearch() {
        guard model.isSearch else { return }
        view.window?.makeFirstResponder(queryField.field)
    }

    @objc func saveSearch(_ sender: Any?) {
        // Anything still being typed is in the search already.
        view.window?.makeFirstResponder(table)
        model.saveSearch()
    }

    @objc func clearSearch(_ sender: Any?) {
        let kept: ItemQuery? = if case .saved(let id)? = model.selection { ((try? model.store.savedSearch(id)) ?? nil)?.query } else { nil }
        model.look(for: kept ?? ItemQuery())
        typeSearch()
    }
}
