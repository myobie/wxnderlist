import SwiftUI
import WxCore
#if SKIP
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
#endif

// A search with its pills in the field, as on the iPhone (ios/Wxnderlist/QueryField.swift): a new one, a saved one,
// or what a smart list shows (WxCore QueryEdit).

/// What a search is asked its name for.
enum NamingSearch: Equatable {
    /// Save Search…
    case new(ItemQuery)
    case rename(String)
}

extension Place {
    var query: QueryEdit.Place? {
        switch self {
        case .list: return nil
        case .smart(let raw): return Store.SmartList(rawValue: raw).map { .smart($0) }
        case .saved(let id): return .saved(id)
        case .search: return .search
        }
    }

    /// A search, kept or not: found items, by list.
    var isSearch: Bool {
        switch self {
        case .saved, .search: return true
        case .list, .smart: return false
        }
    }
}

extension Session {
    /// What the open search looks for: as it's being changed, or as it's kept. Nil in a list, and in a smart list
    /// nobody is changing. (A view that draws from it reads `queryEdit` in its body.)
    func openQuery(_ place: Place) -> QueryEdit? {
        guard let query = place.query else { return nil }
        if let queryEdit, queryEdit.place == query { return queryEdit }
        return place.isSearch ? QueryEdit(query, in: store) : nil
    }

    /// Changes what the open search looks for. Not by typing in the field itself: the field shows the new words.
    func changeQuery(_ place: Place, typed: Bool = false, _ change: (inout QueryEdit) -> Void) {
        guard var edit = openQuery(place) else { return }
        change(&edit)
        queryEdit = edit
        if !typed { queryPuts += 1 }
    }

    /// Opens a search that isn't kept: words, or "#home".
    func search(_ text: String) {
        var edit = QueryEdit(.search)
        if !text.isEmpty { edit.change { $0.type(text + " ") } }
        open(search: edit)
    }

    func open(search edit: QueryEdit, typing: Bool = false) {
        queryEdit = edit
        queryPuts += 1
        focusQuery = typing
        path.append(Place.search)
    }

    /// Opens a smart list or a saved search with its field ready to type in.
    func editQuery(_ place: Place, open: Bool) {
        guard let query = place.query else { return }
        if queryEdit?.place != query { queryEdit = QueryEdit(query, in: store) }
        queryPuts += 1
        focusQuery = true
        if open { path.append(place) }
    }

    /// The field has the keyboard, or lost it.
    func queryFocused(_ focused: Bool, _ place: Place) {
        if focused { focusQuery = false }
        if typingQuery != focused { typingQuery = focused }
        // A smart list with nothing changed is itself again.
        if !focused, !focusQuery, case .smart = place, let queryEdit, !queryEdit.changed { stopQuery() }
    }

    func stopQuery() {
        queryEdit = nil
        typingQuery = false
        focusQuery = false
    }

    /// Save, in a saved search's field or a smart list's.
    func saveQuery(_ edit: QueryEdit) {
        perform { [weak self] engine in
            try await engine.save(edit)
            await MainActor.run {
                // Typed in since: that's a change to what's kept now.
                if let self, self.queryEdit?.place == edit.place, self.queryEdit?.query == edit.query { self.stopQuery(); self.queryPuts += 1 } else { self?.followKeptQuery() }
            }
        }
    }

    /// A smart list shows what it came with again.
    func useDefaultQuery(_ kind: Store.SmartList) {
        perform { [weak self] engine in
            try await engine.setQuery(kind, .standard(kind))
            await MainActor.run { if self?.queryEdit?.place == .smart(kind) { self?.stopQuery() } }
        }
    }

    /// The open search was changed or deleted, here or elsewhere.
    func followKeptQuery() {
        guard let now = queryEdit else { return }
        guard let kept = store.kept(now.place) else { return stopQuery() }
        var edit = now
        edit.keep(kept)
        if edit != now {
            queryEdit = edit
            queryPuts += 1
        }
    }

    /// The name asked for is given: a new search is kept, and open.
    func nameSearch(_ naming: NamingSearch, _ name: String) {
        switch naming {
        case .new(let query):
            perform { [weak self] engine in
                let saved = try await engine.addSavedSearch(name, query)
                await MainActor.run {
                    guard let self, self.queryEdit?.place == .search else { return }
                    var path = NavigationPath()
                    path.append(Place.saved(saved.id))
                    self.path = path
                }
            }
        case .rename(let id):
            // With no name given it keeps the one it has.
            if name.contains(where: { !$0.isWhitespace }) { perform { try await $0.updateSavedSearch(id, title: name) } }
        }
    }

    func searchName(_ naming: NamingSearch) -> String {
        switch naming {
        case .new(let query): return QueryWords(store).title(for: query)
        case .rename(let id): return savedSearch(id)?.title ?? ""
        }
    }

    func savedSearch(_ id: String) -> SavedSearch? { (try? store.savedSearch(id)) ?? nil }
}

/// A saved search's name and its deletion, asked over any screen.
struct SearchPrompts: ViewModifier {
    let session: Session

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { session.namingSearch != nil }, set: { if !$0 { session.namingSearch = nil } })) {
                if let naming = session.namingSearch {
                    NameSheet(title: { if case .new = naming { "Save Search" } else { "Rename" } }(), initial: session.searchName(naming)) { session.nameSearch(naming, $0) }
                }
            }
            .alert("Delete the search “\(session.deletingSearch?.title ?? "")”?", isPresented: Binding(get: { session.deletingSearch != nil }, set: { if !$0 { session.deletingSearch = nil } })) {
                // Taken before the tap: Skip closes the alert (which clears it) before it runs the button.
                let search = session.deletingSearch
                Button("Delete", role: .destructive) { if let search { session.perform { try await $0.deleteSavedSearch(search.id) } } }
                Button("Cancel", role: .cancel) { session.deletingSearch = nil }
            } message: {
                Text("What it finds stays where it is.")
            }
    }
}

/// The search's bar at the bottom of its list: the offers, and the field with Save beside it.
struct QueryBar: View {
    let session: Session
    let place: Place

    var body: some View {
        let _ = session.version
        let _ = session.queryEdit
        let colors = session.colors
        let words = QueryWords(session.store)
        let edit = session.openQuery(place) ?? QueryEdit(.search)
        let offers = session.typingQuery ? words.suggestions(edit.typing.text, in: edit.query) : []
        VStack(alignment: .leading, spacing: 0) {
            // A stack that's always here, so the field keeps the keyboard as offers come and go (AddTaskField).
            VStack(alignment: .leading, spacing: 0) {
                if !offers.isEmpty {
                    QueryOffers(session: session, offers: offers) { offer in session.changeQuery(place) { $0.change { $0.take(offer) } } }
                        .padding(.bottom, 8)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    WxImage("magnifyingglass", size: 24).foregroundStyle(Color(css: colors.fgSecondary)).frame(height: 32)
                    // The room that's left: without this the field takes the whole width, and pushes the × past the edge.
                    field(edit, words).frame(maxWidth: .infinity)
                    if edit.undoes {
                        Button { session.changeQuery(place) { $0.undo() } } label: {
                            WxImage("xmark", size: 16).foregroundStyle(Color(css: colors.fgSecondary)).frame(width: 32, height: 32)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(place == .search ? "Clear" : "Undo the changes"))
                    }
                }
                .padding(.leading, 14).padding(.trailing, 10)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 25).fill(Color(css: colors.bgRaised)))
                .overlay(RoundedRectangle(cornerRadius: 25).stroke(Color(css: colors.borderSubtle), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(colors.dark ? 0.4 : 0.08), radius: 8, y: 2)
                // As the field in it: Save has its room first.
                .frame(maxWidth: .infinity)
                if edit.saves {
                    Button { session.saveQuery(edit) } label: {
                        Text("Save").fontWeight(.semibold).foregroundStyle(Color(css: colors.onButtons))
                            .padding(.horizontal, 18).frame(height: 50)
                            .background(Capsule().fill(Color(css: colors.buttons)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    @ViewBuilder func field(_ edit: QueryEdit, _ words: QueryWords) -> some View {
        let colors = session.colors
        let pills = edit.query.pills
        let lines = pills.map { (edit.typing.fixed.contains($0) ? "=" : "-") + words.label($0).replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n")
        let palette = [colors.fgPrimary, colors.fgTertiary, colors.solidBase, colors.fillBase].joined(separator: "|")
        #if os(Android)
        ComposeView {
            QueryFieldComposer(pills: lines, palette: palette, put: edit.typing.text, puts: session.queryPuts, focus: session.focusQuery,
                               changed: { text in
                                   session.changeQuery(place, typed: true) { $0.change { $0.type(text) } }
                                   return session.openQuery(place)?.typing.text ?? ""
                               },
                               enter: {
                                   var took = false
                                   session.changeQuery(place) { took = $0.change { $0.enter(QueryWords(session.store)) } }
                                   return took
                               },
                               back: { session.changeQuery(place) { $0.change { $0.removeLast() } } },
                               remove: { index in
                                   let pills = session.openQuery(place)?.query.pills ?? []
                                   if index < pills.count { session.changeQuery(place) { $0.change { $0.remove(pills[index]) } } }
                               },
                               focused: { session.queryFocused($0, place) })
        }
        #else
        TextField("Search", text: .constant(""))
        #endif
    }
}

#if SKIP
struct QueryFieldComposer: ContentComposer {
    let pills: String
    let palette: String
    let put: String
    let puts: Int
    let focus: Bool
    let changed: (String) -> String
    let enter: () -> Bool
    let back: () -> Void
    let remove: (Int) -> Void
    let focused: (Bool) -> Void

    // Escaping, spelled out: Skip's generated bridge needs it.
    init(pills: String, palette: String, put: String, puts: Int, focus: Bool, changed: @escaping (String) -> String, enter: @escaping () -> Bool,
         back: @escaping () -> Void, remove: @escaping (Int) -> Void, focused: @escaping (Bool) -> Void) {
        self.pills = pills
        self.palette = palette
        self.put = put
        self.puts = puts
        self.focus = focus
        self.changed = changed
        self.enter = enter
        self.back = back
        self.remove = remove
        self.focused = focused
    }

    @Composable func Compose(context: ComposeContext) {
        WxQueryField(pills, "Search", palette, put, puts, focus, changed, enter, back, remove, focused, context.modifier)
    }
}
#endif

/// What the words typed could mean, in a row over the keyboard. The first is filled when Enter takes it.
struct QueryOffers: View {
    let session: Session
    let offers: [QueryWords.Suggestion]
    let take: (QueryWords.Suggestion) -> Void

    var body: some View {
        let colors = session.colors
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(offers, id: \.id) { offer in
                    let sure = offer.sure && offer.id == offers.first?.id
                    let ink = Color(css: sure ? colors.onButtons : colors.fgPrimary)
                    Button { take(offer) } label: {
                        HStack(spacing: 6) {
                            WxImage(offer.symbol, size: 16).foregroundStyle(ink)
                            Text(offer.label).font(.subheadline).fontWeight(.medium).foregroundStyle(ink).lineLimit(1)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(Capsule().fill(Color(css: sure ? colors.buttons : colors.bgRaised)))
                        .overlay(Capsule().stroke(Color(css: colors.borderSubtle), lineWidth: sure ? 0 : 0.5))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }
}
