import SwiftUI
import UIKit
import WxCore

// A search with its pills in the field: a new one, a saved one, or what a smart list shows (WxCore QueryEdit).

/// What a search in the sidebar is asked its name for.
enum NamingSearch: Equatable {
    /// Save Search…
    case new(ItemQuery)
    case rename(String)
}

extension Session {
    /// What the open search looks for: as it's being changed, or as it's kept. Nil in a list, and in a smart list
    /// nobody is changing.
    func openQuery(_ selection: TaskSelection) -> QueryEdit? {
        guard let place = selection.queryPlace else { return nil }
        if let queryEdit, queryEdit.place == place { return queryEdit }
        return selection.smartKind == nil ? QueryEdit(place, in: store) : nil
    }

    /// Changes what the open search looks for (typing, a pill, ×).
    func changeQuery(_ selection: TaskSelection, _ change: (inout QueryEdit) -> Void) {
        guard var edit = openQuery(selection) else { return }
        change(&edit)
        if edit != queryEdit { queryEdit = edit }
    }

    /// Opens a search that isn't kept: words, "#home", or one begun in the lists' field.
    func search(_ text: String) {
        var edit = QueryEdit(.search)
        if !text.isEmpty { edit.change { $0.type(text + " ") } }
        open(search: edit)
    }

    func open(search edit: QueryEdit, typing: Bool = false) {
        searchQuery = ""
        queryEdit = edit
        func show() {
            if path != [.search] { path = [.search] }
            focusQuery = typing
        }
        guard searchingLists else { return show() }
        // The lists' own search closes first: opened over it, a screen keeps the bar it had at the top.
        searchingLists = false
        Task { show() }
    }

    /// Opens a smart list or a saved search with its field ready to type in.
    func editQuery(_ selection: TaskSelection) {
        guard let place = selection.queryPlace else { return }
        if queryEdit?.place != place { queryEdit = QueryEdit(place, in: store) }
        if path.first != selection.destination { path = [selection.destination] }
        focusQuery = true
    }

    /// Save, in a saved search's field or a smart list's.
    func saveQuery(_ edit: QueryEdit) {
        perform { [weak self] engine in
            try await engine.save(edit)
            await MainActor.run {
                // Typed in since: that's a change to what's kept now.
                if let self, self.queryEdit?.place == edit.place, self.queryEdit?.query == edit.query { self.queryEdit = nil } else { self?.followKeptQuery() }
            }
        }
    }

    /// A smart list shows what it came with again.
    func useDefaultQuery(_ kind: Store.SmartList) {
        perform { [weak self] engine in
            try await engine.setQuery(kind, .standard(kind))
            await MainActor.run { if self?.queryEdit?.place == .smart(kind) { self?.queryEdit = nil } }
        }
    }

    /// The open search was changed or deleted, here or elsewhere.
    func followKeptQuery() {
        // A saved one that's gone: back to the lists.
        if case .saved(let id)? = path.first, store.kept(.saved(id)) == nil { path = [] }
        guard var edit = queryEdit else { return }
        guard let kept = store.kept(edit.place) else { return queryEdit = nil }
        edit.keep(kept)
        if edit != queryEdit { queryEdit = edit }
    }

    func name(_ naming: NamingSearch) {
        searchName = switch naming {
        case .new(let query): QueryWords(store).title(for: query)
        case .rename(let id): ((try? store.savedSearch(id)) ?? nil)?.title ?? ""
        }
        namingSearch = naming
    }

    /// The name asked for is given: a new search is kept, and open.
    func nameSearch(_ naming: NamingSearch, _ name: String) {
        switch naming {
        case .new(let query):
            perform { [weak self] engine in
                let saved = try await engine.addSavedSearch(name, query)
                await MainActor.run {
                    guard let self, self.path.first == .search else { return }
                    self.path = [.saved(saved.id)]
                }
            }
        case .rename(let id):
            // With no name given it keeps the one it has.
            if name.contains(where: { !$0.isWhitespace }) { perform { try await $0.updateSavedSearch(id, title: name) } }
        }
    }
}

extension TaskSelection {
    var queryPlace: QueryEdit.Place? {
        switch self {
        case .list: nil
        case .smart(let kind): .smart(kind)
        case .saved(let id): .saved(id)
        case .search: .search
        }
    }

    var destination: Destination {
        switch self {
        case .list(let id): .list(id)
        case .smart(let kind): .smart(kind)
        case .saved(let id): .saved(id)
        case .search: .search
        }
    }

    /// A search, kept or not: found items, by list.
    var isSearch: Bool {
        switch self {
        case .saved, .search: true
        case .list, .smart: false
        }
    }
}

/// A saved search's name and its deletion, asked over any screen.
struct SearchPrompts: ViewModifier {
    @CurrentSession var session

    func body(content: Content) -> some View {
        @Bindable var session = session
        let naming = session.namingSearch
        let deleting = session.deletingSearch.flatMap { (try? session.store.savedSearch($0)) ?? nil }
        content
            .background {
                Color.clear
                    .alert(naming.map { if case .rename = $0 { "Rename" } else { "Save Search" } } ?? "",
                           isPresented: Binding(get: { naming != nil }, set: { if !$0 { session.namingSearch = nil } }), presenting: naming) { naming in
                        TextField("Name", text: $session.searchName)
                        Button(naming.saves ? "Save" : "Rename") { session.nameSearch(naming, session.searchName) }
                        Button("Cancel", role: .cancel) {}
                    } message: { naming in
                        if naming.saves { Text("It’s kept with your lists.") }
                    }
            }
            .background {
                Color.clear
                    .alert(deleting.map { "Delete the search “\($0.title)”?" } ?? "",
                           isPresented: Binding(get: { deleting != nil }, set: { if !$0 { session.deletingSearch = nil } }), presenting: deleting) { search in
                        Button("Delete", role: .destructive) {
                            session.deletingSearch = nil
                            if session.path.first == .saved(search.id) { session.path = [] }
                            session.perform { try await $0.deleteSavedSearch(search.id) }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: { _ in Text("What it finds stays where it is.") }
            }
    }
}

extension NamingSearch {
    var saves: Bool { if case .new = self { true } else { false } }
}

/// A saved search's long press in the lists.
struct SavedSearchMenu: View {
    @CurrentSession var session
    let search: SavedSearch
    var body: some View {
        Button("Edit What It Shows…", icon: "magnifyingglass") { session.editQuery(.saved(search.id)) }
        Button("Rename…", icon: "pencil") { session.name(.rename(search.id)) }
        Divider()
        Button("Delete Saved Search…", icon: "trash", role: .destructive) { session.deletingSearch = search.id }
    }
}

/// The search's bar at the bottom of its list (on an iPad under its name): the offers, and the field between Back
/// and Save, ⋯ or ×.
struct QueryBar: View {
    @CurrentSession var session
    @Environment(\.splitNavigation) private var splitNavigation
    /// A folding iPhone's strip has Back and ⋯.
    @Environment(\.hasStrip) private var hasStrip
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let selection: TaskSelection
    let edit: QueryEdit
    @Binding var typing: Bool
    let back: () -> Void

    var body: some View {
        let swatch = session.swatch, words = QueryWords(session.store)
        let offers = typing ? words.suggestions(edit.typing.text, in: edit.query) : []
        VStack(alignment: .leading, spacing: 8) {
            if splitNavigation {
                row(words, swatch)
                // From the field's own left edge.
                if !offers.isEmpty { QueryOffers(offers: offers, take: take).padding(.horizontal, -16) }
            } else {
                if !offers.isEmpty { QueryOffers(offers: offers, take: take).padding(.horizontal, -D.navSide(writing: typing)) }
                row(words, swatch)
            }
        }
        .padding(.horizontal, splitNavigation ? 0 : D.navSide(writing: typing))
        .padding(.bottom, splitNavigation ? 0 : typing ? D.navAboveKeyboard : D.navBottom(homeIndicator: HomeIndicator.height))
        .animation(reduceMotion || Automation.noAnimations ? nil : .easeInOut(duration: 0.22), value: typing)
        .animation(reduceMotion || Automation.noAnimations ? nil : .easeInOut(duration: 0.15), value: edit.query.pills)
        .onChange(of: typing) { _, now in
            // A smart list with nothing changed is itself again.
            if !now, selection.smartKind != nil, !edit.changed, session.queryEdit == edit { session.queryEdit = nil }
        }
    }

    private func take(_ offer: QueryWords.Suggestion) {
        session.changeQuery(selection) { $0.change { $0.take(offer) } }
    }

    private func row(_ words: QueryWords, _ swatch: Swatch) -> some View {
        GlassEffectContainer(spacing: D.navGap) { HStack(alignment: .bottom, spacing: D.navGap) {
            if !splitNavigation, !hasStrip, !typing {
                Button(action: back) { DetailControl(symbol: "chevron.backward", swatch: swatch) }
                    .buttonStyle(PressScale())
                    .accessibilityLabel("Back")
                    .transition(.scale(scale: 0.01, anchor: .center).combined(with: .opacity))
            }
            field(words, swatch)
            if edit.saves {
                Button { typing = false; session.saveQuery(edit) } label: {
                    Text("Save").font(.body.weight(.semibold)).lineLimit(1).fixedSize()
                        .foregroundStyle(swatch.onButtons)
                        .padding(.horizontal, 18)
                        .frame(height: splitNavigation ? 40 : D.navControl)
                        .background(swatch.buttons, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PressScale())
                .accessibilityIdentifier("query-save")
                .transition(.opacity)
            } else if typing, selection != .search || edit.query.isEmpty {
                Button { typing = false } label: { DetailControl(symbol: "xmark", swatch: swatch) }
                    .buttonStyle(PressScale())
                    .accessibilityLabel("Stop writing")
                    .accessibilityIdentifier("query-x")
            }
            if !splitNavigation, !hasStrip, !edit.saves, !typing || selection == .search, !ListOptionsMenu.sections(selection, session).isEmpty {
                ListOptionsMenu(selection: selection, swatch: swatch)
            }
        } }
    }

    private func field(_ words: QueryWords, _ swatch: Swatch) -> some View {
        HStack(alignment: .top, spacing: 8) {
            WxImage("magnifyingglass", size: .icon).foregroundStyle(swatch.fgSecondary).frame(height: QueryPill.height)
            TokenFlow(spacing: 6) {
                ForEach(edit.query.pills, id: \.token) { pill in
                    QueryPill(label: words.label(pill), stays: edit.typing.fixed.contains(pill)) {
                        session.changeQuery(selection) { $0.change { $0.remove(pill) } }
                    }
                }
                QueryTextField(text: edit.typing.text, focused: $typing, placeholder: edit.query.pills.isEmpty ? String(localized: "Search") : "", swatch: swatch,
                               type: { new in session.changeQuery(selection) { $0.change { $0.type(new) } } },
                               enter: {
                                   var took = false
                                   session.changeQuery(selection) { took = $0.change { $0.enter(words) } }
                                   if !took { typing = false }
                               },
                               backspace: { session.changeQuery(selection) { $0.change { $0.removeLast() } } })
                    // Room to type in while typing; else the pills have the line.
                    .frame(minWidth: typing || !edit.typing.text.isEmpty || edit.query.pills.isEmpty ? 72 : 1, minHeight: QueryPill.height)
            }
            if edit.undoes {
                Button { session.changeQuery(selection) { $0.undo() } } label: {
                    WxImage("xmark", size: .iconSmall).foregroundStyle(swatch.fgSecondary)
                        .frame(width: QueryPill.height, height: QueryPill.height).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -6)
                .accessibilityLabel(selection == .search ? "Clear" : "Undo the changes")
                .accessibilityIdentifier("query-clear")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: splitNavigation ? 44 : D.navControl)
        .contentShape(Rectangle())
        .onTapGesture { typing = true }
        .modifier(AddFieldGround(well: splitNavigation, writing: typing, swatch: swatch))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("query-field")
    }
}

/// A pill in the field, with its ×.
private struct QueryPill: View {
    @CurrentSession var session
    let label: String
    /// It's what makes a smart list that list.
    let stays: Bool
    let remove: () -> Void
    static let height: CGFloat = 30

    var body: some View {
        let swatch = session.swatch
        Button(action: remove) {
            HStack(spacing: 5) {
                Text(label).font(.subheadline.weight(.medium)).lineLimit(1)
                if !stays { WxImage("xmark", size: .iconMeta).opacity(0.65) }
            }
            .foregroundStyle(swatch.fgPrimary)
            .padding(.leading, 11).padding(.trailing, stays ? 11 : 9)
            .frame(height: Self.height)
            .background(swatch.fillBase, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(stays)
        .accessibilityLabel(stays ? label : "Remove \(label)")
        .accessibilityIdentifier("query-pill")
    }
}

/// What the words typed could mean, in a row over the keyboard. The first is filled when Return takes it.
struct QueryOffers: View {
    @CurrentSession var session
    let offers: [QueryWords.Suggestion]
    let take: (QueryWords.Suggestion) -> Void

    var body: some View {
        let swatch = session.swatch
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(offers) { offer in
                    let sure = offer.sure && offer.id == offers.first?.id
                    Button { take(offer) } label: {
                        HStack(spacing: 6) {
                            WxImage(offer.symbol, size: .iconSmall)
                            Text(offer.label).lineLimit(1)
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(sure ? swatch.onButtons : swatch.fgPrimary)
                        .padding(.leading, 12).padding(.trailing, 14)
                        .frame(height: 36)
                        .background(sure ? swatch.buttons : swatch.bgRaised, in: Capsule())
                        .overlay { if !sure { Capsule().strokeBorder(swatch.fgTertiary.opacity(0.5), lineWidth: 0.5) } }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressScale())
                    .accessibilityHint(offer.note ?? "")
                    .accessibilityIdentifier("offer:" + offer.id)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
        // From the first again as the words change.
        .id(offers.first?.id)
    }
}

/// The field's words: a text field that says when Backspace is pressed with nothing before the cursor.
struct QueryTextField: UIViewRepresentable {
    let text: String
    @Binding var focused: Bool
    let placeholder: String
    let swatch: Swatch
    let type: (String) -> Void
    let enter: () -> Void
    let backspace: () -> Void

    final class Field: UITextField {
        var backspace: (() -> Void)?
        override func deleteBackward() {
            if let selected = selectedTextRange, selected.isEmpty, compare(selected.start, to: beginningOfDocument) == .orderedSame { backspace?() }
            super.deleteBackward()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        field.adjustsFontForContentSizeCategory = true
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.returnKeyType = .search
        field.accessibilityIdentifier = "query"
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.addAction(UIAction { [weak field, weak coordinator = context.coordinator] _ in
            // Not while a word is being composed (Japanese, Chinese…): it's typed when it's chosen.
            guard let field, field.markedTextRange == nil else { return }
            coordinator?.parent.type(field.text ?? "")
        }, for: .editingChanged)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        let font = WritingField.font(swatch.appearance.font.design)
        if field.font != font { field.font = font }
        field.textColor = UIColor(swatch.fgPrimary)
        field.tintColor = UIColor(swatch.link)
        field.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: UIColor(swatch.fgSecondary), .font: font])
        if field.markedTextRange == nil, field.text != text { field.text = text }
        field.backspace = backspace
        if focused != field.isFirstResponder {
            let focus = focused
            DispatchQueue.main.async { _ = focus ? field.becomeFirstResponder() : field.resignFirstResponder() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView field: Field, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 72, height: QueryPill.height)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: QueryTextField
        init(_ parent: QueryTextField) { self.parent = parent }
        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            parent.enter()
            return false
        }
        func textFieldDidBeginEditing(_ field: UITextField) { if !parent.focused { parent.focused = true } }
        func textFieldDidEndEditing(_ field: UITextField) { if parent.focused { parent.focused = false } }
    }
}
