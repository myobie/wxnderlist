import Foundation

/// A search open on a phone: what it looks for, as its field has it, and as it's kept. The iPhone and Android draw
/// their field, buttons and rows from it.
public struct QueryEdit: Equatable, Sendable {
    /// Which search it is.
    public enum Place: Hashable, Sendable {
        /// A new one, not kept.
        case search
        case saved(String)
        case smart(Store.SmartList)
    }

    public let place: Place
    /// What's kept: a saved search's, a smart list's; nothing for a new one.
    public private(set) var kept: ItemQuery
    public private(set) var typing: QueryTyping

    public init(_ place: Place, kept: ItemQuery = ItemQuery()) {
        (self.place, self.kept) = (place, kept)
        typing = QueryTyping(kept)
        fix()
    }

    /// As it's kept now. Nil: a saved search that's gone.
    public init?(_ place: Place, in store: Store) {
        guard let kept = store.kept(place) else { return nil }
        self.init(place, kept: kept)
    }

    public var query: ItemQuery { typing.query }
    public var changed: Bool { query != kept }

    /// Whether Save has something to do: a saved search always looks for something, a smart list may show everything.
    public var saves: Bool {
        switch place {
        case .search: false
        case .saved: changed && !query.isEmpty
        case .smart: changed
        }
    }

    /// Typing, a pill taken or removed.
    @discardableResult
    public mutating func change<T>(_ edit: (inout QueryTyping) -> T) -> T {
        defer { fix() }
        return edit(&typing)
    }

    /// Back to what's kept (a new search: nothing).
    public mutating func undo() {
        typing = QueryTyping(kept)
        fix()
    }

    /// Whether `undo` has something to take back. Words that are part of what's kept are not.
    public var undoes: Bool {
        var back = self
        back.undo()
        return changed || back.typing.text != typing.text.trimmingCharacters(in: .whitespaces)
    }

    /// It's kept as this now, saved here or on another device. A change you're making stays.
    public mutating func keep(_ new: ItemQuery) {
        guard new != kept else { return }
        let follows = !changed
        kept = new
        guard follows else { return }
        // What's typed stays when it says the same.
        typing.show(kept)
        fix()
    }

    /// A smart list keeps what makes it that list.
    private mutating func fix() {
        guard case .smart(let kind) = place else { return }
        let whole = query.kept(in: kind)
        if whole != query { typing.show(whole) }
        typing.fixed = query.fixed(in: kind)
    }
}

extension Store {
    /// What a search looks for as it's kept. Nil: a saved one that's gone.
    public func kept(_ place: QueryEdit.Place) -> ItemQuery? {
        switch place {
        case .search: ItemQuery()
        case .saved(let id): ((try? savedSearch(id)) ?? nil)?.query
        case .smart(let kind): try? query(kind)
        }
    }

    /// The saved searches, each with how many open items it finds.
    public func countedSearches(today: String = Store.localDate()) throws -> [(search: SavedSearch, count: Int)] {
        try savedSearches().map { saved in
            (saved, try items(saved.query, today: today, completedToo: false).count { !$0.completed })
        }
    }
}

extension SyncEngine {
    /// Save: keeps what an open saved search or smart list looks for now.
    public func save(_ edit: QueryEdit) throws {
        switch edit.place {
        case .search: break
        case .saved(let id): try updateSavedSearch(id, query: edit.query)
        case .smart(let kind): try setQuery(kind, edit.query)
        }
    }
}
