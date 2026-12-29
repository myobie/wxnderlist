import Foundation
import GRDB

/// What a search looks for: pills ("Due today", "Me", "#home") and words. An item has to match all of them.
/// It's what the smart lists are made of too (`standard`), and what a saved search keeps.
/// `fixtures/item_queries.json`.
public struct ItemQuery: Equatable, Hashable, Sendable {
    public enum Who: Equatable, Hashable, Sendable {
        case me
        /// Nobody's (assigned only).
        case nobody
        /// Any agent.
        case agents
        /// An agent I made.
        case myAgents
        case person(String)

        var token: String {
            switch self {
            case .me: "me"
            case .nobody: "none"
            case .agents: "agents"
            case .myAgents: "my-agents"
            case .person(let id): id
            }
        }

        init(token: String) {
            self = switch token {
            case "me": .me
            case "none": .nobody
            case "agents": .agents
            case "my-agents": .myAgents
            default: .person(token)
            }
        }
    }

    public enum Due: String, CaseIterable, Sendable {
        /// Due today or before, as in Today.
        case today
        case tomorrow
        /// Before today.
        case overdue
        /// Today and the six days after.
        case week
        /// Has a date.
        case any
        /// Has none.
        case none
    }

    public enum Pill: Equatable, Hashable, Sendable {
        /// Assigned to me, or made by me.
        case me
        case assigned(Who)
        case by(Who)
        case due(Due)
        case starred
        case completed
        case kind(TaskRecord.Kind)
        case tag(String)
        case list(String)

        /// How it's written: "due:today". No spaces.
        public var token: String {
            switch self {
            case .me: "who:me"
            case .assigned(let who): "assigned:" + who.token
            case .by(let who): "by:" + who.token
            case .due(let due): "due:" + due.rawValue
            case .starred: "is:starred"
            case .completed: "is:completed"
            case .kind(let kind): "kind:" + kind.rawValue
            case .tag(let tag): "tag:" + tag
            case .list(let id): "list:" + id
            }
        }

        /// Nil: it's a word, not a pill.
        public init?(token: String) {
            if token.hasPrefix("#") {
                guard let tag = QuickAdd.hashtags(in: token).first, token.dropFirst().lowercased() == tag else { return nil }
                self = .tag(tag)
                return
            }
            guard let colon = token.firstIndex(of: ":") else { return nil }
            let value = String(token[token.index(after: colon)...])
            guard !value.isEmpty else { return nil }
            switch token[..<colon].lowercased() {
            case "who" where value.lowercased() == "me": self = .me
            case "assigned": self = .assigned(Who(token: value))
            case "by" where !["none", "agents", "my-agents"].contains(value): self = .by(Who(token: value))
            case "due":
                guard let due = Due(rawValue: value.lowercased()) else { return nil }
                self = .due(due)
            case "is" where value.lowercased() == "starred": self = .starred
            case "is" where value.lowercased() == "completed": self = .completed
            case "kind":
                guard let kind = TaskRecord.Kind(rawValue: value.lowercased()) else { return nil }
                self = .kind(kind)
            case "tag": self = .tag(value.lowercased())
            case "list": self = .list(value)
            default: return nil
            }
        }

        /// Only one of these at a time: an item is never due on two days, or in two lists.
        var slot: String? {
            switch self {
            case .assigned: "assigned"
            case .by: "by"
            case .due: "due"
            case .kind: "kind"
            case .list: "list"
            case .me, .starred, .completed, .tag: nil
            }
        }
    }

    public private(set) var pills: [Pill] = []
    public var words = ""

    public init(pills: [Pill] = [], words: String = "") {
        for pill in pills { add(pill) }
        self.words = words
    }

    /// Longer than this is no search (`text`; the server refuses it).
    public static let longest = 500

    /// Reads what `text` writes, and what someone types.
    public init(_ text: String) {
        var words: [Substring] = []
        for part in text.split(whereSeparator: \.isWhitespace) {
            if let pill = Pill(token: String(part)) { add(pill) } else { words.append(part) }
        }
        self.words = words.joined(separator: " ")
    }

    /// How it's kept: the pills, then the words.
    public var text: String { (pills.map(\.token) + (words.isEmpty ? [] : [words])).joined(separator: " ") }

    public var isEmpty: Bool { pills.isEmpty && !words.contains { !$0.isWhitespace } }

    /// A second due date (list, kind, person) takes the first one's place.
    public mutating func add(_ pill: Pill) {
        guard !pills.contains(pill) else { return }
        if let slot = pill.slot, let at = pills.firstIndex(where: { $0.slot == slot }) { pills[at] = pill } else { pills.append(pill) }
    }

    public mutating func remove(_ pill: Pill) { pills.removeAll { $0 == pill } }

    public func adding(_ pill: Pill) -> ItemQuery { var q = self; q.add(pill); return q }
    public func removing(_ pill: Pill) -> ItemQuery { var q = self; q.remove(pill); return q }

    // MARK: Matching

    /// What the pills ask about an item.
    public struct Facts: Equatable, Sendable, Codable {
        public var assignee: String?
        public var assigneeIsAgent = false
        public var assigneeIsMyAgent = false
        public var by: String?
        public var due: String?
        public var starred = false
        public var completed = false
        public var kind = "todo"
        /// In its title, page, subtasks or comments.
        public var tags: [String] = []
        public var list = ""

        public init() {}
    }

    /// Every pill matches. (Words are looked up in the search index.) Without the Completed pill only open items do.
    public func matches(_ item: Facts, me: String, today: String, completedToo: Bool = false) -> Bool {
        if item.completed, !completedToo, !pills.contains(.completed) { return false }
        return pills.allSatisfy { pill in
            switch pill {
            case .me: return item.assignee == me || item.by == me
            case .assigned(.me): return item.assignee == me
            case .assigned(.nobody): return item.assignee == nil
            case .assigned(.agents): return item.assigneeIsAgent
            case .assigned(.myAgents): return item.assigneeIsMyAgent
            case .assigned(.person(let id)): return item.assignee == id
            case .by(.me): return item.by == me
            case .by(.person(let id)): return item.by == id
            case .by: return false
            case .due(.none): return item.due == nil
            case .due(let when):
                guard let due = item.due else { return false }
                switch when {
                case .today: return due <= today
                case .tomorrow: return due == Store.dayAfter(today)
                case .overdue: return due < today
                case .week: return due >= today && due <= (0..<6).reduce(today) { day, _ in Store.dayAfter(day) }
                case .any, .none: return true
                }
            case .starred: return item.starred
            case .completed: return item.completed
            case .kind(let kind): return item.kind == kind.rawValue
            case .tag(let tag): return item.tags.contains(tag)
            case .list(let id): return item.list == id
            }
        }
    }

    // MARK: The smart lists

    /// What a smart list looks for until you change it.
    public static func standard(_ kind: Store.SmartList) -> ItemQuery {
        switch kind {
        case .assigned: ItemQuery(pills: [.assigned(.me)])
        case .starred: ItemQuery(pills: [.starred])
        case .today: ItemQuery(pills: [.due(.today)])
        case .tomorrow: ItemQuery(pills: [.due(.tomorrow)])
        case .agents: ItemQuery(pills: [.assigned(.myAgents)])
        case .all: ItemQuery()
        case .completed: ItemQuery(pills: [.completed])
        }
    }

    /// What a smart list looks for, from its setting: "auto" is its own; "?" and a query is yours.
    static func smart(_ kind: Store.SmartList, setting: String) -> ItemQuery {
        guard Store.smartQueryChanged(setting) else { return .standard(kind) }
        return ItemQuery(String(setting.dropFirst())).kept(in: kind)
    }

    /// What a smart list always looks for, whatever else it's narrowed to: Completed what's completed, Agents what an
    /// agent has (all of yours, everyone's, or one).
    public func fixed(in kind: Store.SmartList) -> [Pill] {
        switch kind {
        case .completed: [.completed]
        case .agents: pills.filter { $0.slot == "assigned" && $0 != .assigned(.me) && $0 != .assigned(.nobody) }
        default: []
        }
    }

    /// With what it always looks for.
    public func kept(in kind: Store.SmartList) -> ItemQuery {
        switch kind {
        case .completed: adding(.completed)
        case .agents: fixed(in: kind).isEmpty ? adding(.assigned(.myAgents)) : self
        default: self
        }
    }
}

/// A search kept in the sidebar.
public struct SavedSearch: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    /// As a list's: an emoji first is its icon.
    public var title: String
    public var query: ItemQuery
    /// Its place among the saved ones.
    public var position: String

    public init(id: String, title: String, query: ItemQuery, position: String) {
        self.id = id; self.title = title; self.query = query; self.position = position
    }

    public var emoji: String? { ListTitle.split(title).emoji }
    /// Its name beside its icon.
    public var name: String { ListTitle.split(title).name }

    static let prefix = "saved_search."
    public static let most = 50

    private struct Kept: Codable { var title: String; var query: String; var position: String }

    var value: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try? encoder.encode(Kept(title: title, query: query.text, position: position))
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    init?(key: String, value: String) {
        guard key.hasPrefix(Self.prefix), let kept = try? JSONDecoder().decode(Kept.self, from: Data(value.utf8)) else { return nil }
        self.init(id: String(key.dropFirst(Self.prefix.count)), title: kept.title, query: ItemQuery(kept.query), position: kept.position)
    }
}

extension Store {
    static func queryKey(_ kind: SmartList) -> String { "smart_query.\(kind.rawValue)" }

    /// What a smart list looks for: yours if you changed it.
    public func query(_ kind: SmartList) throws -> ItemQuery {
        .smart(kind, setting: try setting(Self.queryKey(kind)))
    }

    /// What a smart list you changed shows, in words ("Due today, Me"); nil for one that's as it came.
    public func changedSearch(_ kind: SmartList) -> String? {
        guard let query = try? query(kind), query != .standard(kind) else { return nil }
        return QueryWords(self).describe(query)
    }

    /// "auto" (or never set) is its own; yours is "?" and the query, so an empty one ("?") is everything.
    static func smartQueryChanged(_ kept: String) -> Bool { kept.hasPrefix("?") }

    /// Settings a server from before saved searches refuses: sent apart, so nothing else is refused with them.
    static func newerSetting(_ key: String) -> Bool {
        key == "languages" || key.hasPrefix("smart_query.") || key.hasPrefix(SavedSearch.prefix)
    }

    /// The saved searches, in their order.
    public func savedSearches() throws -> [SavedSearch] {
        guard let me = try currentUserID() else { return [] }
        return try read { db in
            try SettingRecord.filter(Column("user_id") == me && Column("key").like(SavedSearch.prefix + "%")).fetchAll(db)
        }.compactMap { SavedSearch(key: $0.key, value: $0.value) }.sorted { ($0.position, $0.id) < ($1.position, $1.id) }
    }

    public func savedSearch(_ id: String) throws -> SavedSearch? {
        try storedSetting(SavedSearch.prefix + id).flatMap { SavedSearch(key: SavedSearch.prefix + id, value: $0) }
    }

    /// The items a query finds, in the sidebar's order of lists. With words, completed ones too (search shows them folded).
    public func items(_ query: ItemQuery, today: String = Store.localDate(), completedToo: Bool? = nil) throws -> [TaskRecord] {
        guard !query.isEmpty else { return [] }
        let completed = completedToo ?? !query.words.isEmpty
        let found = try self.found(by: query, among: nil, today: today, completedToo: completed)
        return query.pills.contains(.completed) ? Self.newestCompletedFirst(found) : found
    }

    /// `among`: the items to look through (nil: all in lists you can open).
    func found(by query: ItemQuery, among: [TaskRecord]?, today: String, completedToo: Bool = false) throws -> [TaskRecord] {
        let me = try currentUserID() ?? ""
        let order = Dictionary(try lists().enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        var items: [TaskRecord]
        if let among {
            items = among
        } else {
            let done = completedToo || query.pills.contains(.completed)
            items = try read { db in
                let all = TaskRecord.filter(order.keys.contains(Column("list_id")))
                return try (done ? all : all.filter(Column("completed") == false)).fetchAll(db)
            }
        }
        if query.words.contains(where: { !$0.isWhitespace }) {
            let ids = try matching(words: query.words)
            items = items.filter { ids.contains($0.id) }
        }
        for case .tag(let tag) in query.pills {
            let ids = Set(try tagged(tag).map(\.id))
            items = items.filter { ids.contains($0.id) }
        }
        let agents = query.pills.contains(.assigned(.agents)) || query.pills.contains(.assigned(.myAgents))
            ? try read { db in try UserRecord.filter(Column("kind") == "agent").fetchAll(db) } : []
        let anyAgent = Set(agents.map(\.id)), myAgents = Set(agents.filter { $0.ownerID == me }.map(\.id))
        let tags = query.pills.compactMap { if case .tag(let tag) = $0 { tag } else { nil } }
        return items.filter { t in
            var f = ItemQuery.Facts()
            (f.assignee, f.by, f.due, f.starred, f.completed) = (t.assigneeID, t.createdByID, t.dueDate, t.starred, t.completed)
            f.assigneeIsAgent = t.assigneeID.map(anyAgent.contains) ?? false
            f.assigneeIsMyAgent = t.assigneeID.map(myAgents.contains) ?? false
            (f.kind, f.list, f.tags) = (t.kind.rawValue, t.listID, tags)
            return query.matches(f, me: me, today: today, completedToo: completedToo)
        }.sorted { (order[$0.listID] ?? 0, $0.position, $0.id) < (order[$1.listID] ?? 0, $1.position, $1.id) }
    }

    /// The items with every one of these words (each the start of one), anywhere in them.
    private func matching(words: String) throws -> Set<String> {
        let words = words.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard !words.isEmpty else { return [] }
        let match = words.map { "\"\($0)\"*" }.joined(separator: " ")
        return try read { db in
            Set(try String.fetchAll(db, sql: "SELECT DISTINCT task_id FROM search WHERE search MATCH ? AND kind != 'note'", arguments: [match]))
        }
    }
}

extension SyncEngine {
    /// Changes what a smart list looks for (its own again when it's the same).
    public func setQuery(_ kind: Store.SmartList, _ query: ItemQuery) throws {
        guard query.text.count <= ItemQuery.longest else { throw EngineError.invalid("That search is too long.") }
        try setSetting(Store.queryKey(kind), query == .standard(kind) ? "auto" : "?" + query.text)
    }

    /// Keeps a search in the sidebar, after the others.
    @discardableResult
    public func addSavedSearch(_ title: String, _ query: ItemQuery) throws -> SavedSearch {
        let all = try store.savedSearches()
        guard all.count < SavedSearch.most else { throw EngineError.invalid("You have \(SavedSearch.most) saved searches. Delete one to add another.") }
        let search = SavedSearch(id: UUIDv7.generate(), title: try checked(title, query), query: query,
                                 position: try FractionalIndex.keyAfter(all.last?.position))
        try setSetting(SavedSearch.prefix + search.id, search.value)
        return search
    }

    /// Renames it, or changes what it looks for.
    public func updateSavedSearch(_ id: String, title: String? = nil, query: ItemQuery? = nil) throws {
        guard var search = try store.savedSearch(id) else { throw EngineError.notFound(id) }
        search.title = try checked(title ?? search.title, query ?? search.query)
        if let query { search.query = query }
        try setSetting(SavedSearch.prefix + id, search.value)
    }

    public func deleteSavedSearch(_ id: String) throws {
        let me = userID
        guard let row = try store.read({ db in
            try SettingRecord.filter(Column("user_id") == me && Column("key") == SavedSearch.prefix + id).fetchOne(db)
        }) else { return }
        try deleteEntity(SettingRecord.self, row.id)
    }

    private func checked(_ title: String, _ query: ItemQuery) throws -> String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw EngineError.invalid("Say what to search for first.") }
        guard !title.isEmpty else { throw EngineError.invalid("A saved search needs a name.") }
        guard title.count <= limits.titleLength else { throw EngineError.invalid("That name is too long (at most \(limits.titleLength)).") }
        guard query.text.count <= ItemQuery.longest else { throw EngineError.invalid("That search is too long.") }
        return title
    }
}

// MARK: - Typing a search

/// A search in its field: the pills it has, and what's typed after them. Every client's field is drawn from it
/// (`fixtures/query_typing.json`, with the server's `Wx.QueryTyping`).
public struct QueryTyping: Equatable, Hashable, Sendable {
    /// What it looks for now.
    public private(set) var query: ItemQuery
    /// What's in the field: the words, and a pill that's only half written.
    public private(set) var text: String
    /// Pills that stay (Completed in Completed).
    public var fixed: [ItemQuery.Pill]

    public init(_ query: ItemQuery = ItemQuery(), fixed: [ItemQuery.Pill] = []) {
        (self.query, text, self.fixed) = (query, query.words, fixed)
    }

    /// The field says this now. A pill written out ("due:today ") becomes one, and leaves the text.
    public mutating func type(_ new: String) {
        let typed = Self.read(new)
        query.words = typed.words
        text = typed.pills.isEmpty ? new : typed.words.isEmpty ? "" : typed.words + " "
        for pill in typed.pills { query.add(pill) }
    }

    /// Takes an offered pill: what was typed for it goes.
    public mutating func take(_ offer: QueryWords.Suggestion) {
        query.words = offer.rest
        text = offer.rest.isEmpty ? "" : offer.rest + " "
        query.add(offer.pill)
    }

    /// Return: takes the pill that was surely meant, or one written out. False when there's neither.
    public mutating func enter(_ words: QueryWords) -> Bool {
        if let offer = words.suggestions(text, in: query).first, offer.sure {
            take(offer)
            return true
        }
        let all = ItemQuery(text)
        guard !all.pills.isEmpty else { return false }
        query.words = all.words
        text = all.words
        all.pills.forEach { query.add($0) }
        return true
    }

    public mutating func remove(_ pill: ItemQuery.Pill) {
        if !fixed.contains(pill) { query.remove(pill) }
    }

    /// Backspace at the start of the field: the last pill goes, unless it stays.
    public mutating func removeLast() {
        if let last = query.pills.last { remove(last) }
    }

    /// The query changed elsewhere (Save, Use Default, another device): what's typed stays when it says the same.
    public mutating func show(_ new: ItemQuery) {
        if Self.read(text).words != new.words { text = new.words }
        query = new
    }

    /// What's typed, as a search: a pill written out ("due:today") counts once a space follows it, and one that's
    /// half written ("due:to") is no word to look for.
    public static func read(_ text: String) -> ItemQuery {
        guard let last = text.split(whereSeparator: \.isWhitespace).last, text.last?.isWhitespace == false else { return ItemQuery(text) }
        var query = ItemQuery(String(text.dropLast(last.count)))
        let half = ["who:", "due:", "is:", "kind:", "assigned:", "by:", "list:", "tag:", "#"].contains { last.lowercased().hasPrefix($0) }
        if !half { query.words = (query.words.isEmpty ? "" : query.words + " ") + last }
        return query
    }
}

// MARK: - What the pills say, and what's offered as you type

/// What a pill says and what could be one, with the names of your lists and people.
public struct QueryWords: Sendable {
    public struct Suggestion: Equatable, Sendable, Identifiable {
        public var pill: ItemQuery.Pill
        public var label: String
        /// What it means, where the label doesn't say.
        public var note: String?
        public var symbol: String
        /// It's surely what was meant, so Return takes it. Otherwise it's chosen with the arrows or a click.
        public var sure: Bool
        /// The words left when it's taken.
        public var rest: String
        public var id: String { pill.token }
    }

    public var lists: [(id: String, title: String)] = []
    /// The people (and agents) on your lists, without you.
    public var people: [(id: String, name: String)] = []
    public var tags: [String] = []

    public init(lists: [(id: String, title: String)] = [], people: [(id: String, name: String)] = [], tags: [String] = []) {
        (self.lists, self.people, self.tags) = (lists, people, tags)
    }

    public init(_ store: Store) {
        let lists = (try? store.lists()) ?? []
        let me = (try? store.currentUserID()) ?? nil
        self.lists = lists.map { ($0.id, $0.isInbox ? "Inbox" : $0.title) }
        let ids = Set(lists.flatMap { (try? store.people(inList: $0.id)) ?? [] }).subtracting([me ?? ""])
        people = ids.compactMap { id in store.memberName(id).map { (id, $0.name) } }.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
        tags = (try? store.tags()) ?? []
    }

    private func person(_ id: String) -> String { people.first { $0.id == id }?.name ?? "someone" }

    public func label(_ pill: ItemQuery.Pill) -> String {
        switch pill {
        case .me: "Me"
        case .assigned(.me): "Assigned to me"
        case .assigned(.nobody): "Not assigned"
        case .assigned(.agents): "Assigned to an agent"
        case .assigned(.myAgents): "Assigned to my agents"
        case .assigned(.person(let id)): "Assigned to " + person(id)
        case .by(.me): "Added by me"
        case .by(.person(let id)): "Added by " + person(id)
        case .by: "Added by someone"
        case .due(.today): "Due today"
        case .due(.tomorrow): "Due tomorrow"
        case .due(.overdue): "Overdue"
        case .due(.week): "Due in the next 7 days"
        case .due(.any): "Has a due date"
        case .due(.none): "No due date"
        case .starred: "Starred"
        case .completed: "Completed"
        case .kind(.todo): "To-dos"
        case .kind(.page): "Pages"
        case .kind(.link): "Links"
        case .kind(.file): "Files"
        case .tag(let tag): "#" + tag
        case .list(let id): "In " + (lists.first { $0.id == id }?.title ?? "a list that's gone")
        }
    }

    public func symbol(_ pill: ItemQuery.Pill) -> String {
        switch pill {
        case .me, .assigned, .by: "person"
        case .due: "calendar"
        case .starred: "star"
        case .completed: "checkmark.circle"
        case .kind(.todo): "checkmark.square"
        case .kind(.page): "text.alignleft"
        case .kind(.link): "link"
        case .kind(.file): "paperclip"
        case .tag: "number"
        case .list: "list.bullet"
        }
    }

    func note(_ pill: ItemQuery.Pill) -> String? {
        switch pill {
        case .me: "Added by you or assigned to you"
        case .due(.today): "And what's overdue"
        default: nil
        }
    }

    /// A query in words: "Due today, Me, milk". Nothing: everything.
    public func describe(_ query: ItemQuery) -> String {
        let words = query.words.trimmingCharacters(in: .whitespaces)
        let parts = query.pills.map(label) + (words.isEmpty ? [] : ["“\(words)”"])
        return parts.isEmpty ? "Everything" : parts.joined(separator: ", ")
    }

    /// What a search is called until you name it.
    public func title(for query: ItemQuery) -> String { String(describe(query).prefix(60)) }

    /// Every pill there could be, the ones that need nobody's name first.
    var all: [ItemQuery.Pill] {
        [.me, .due(.today), .due(.tomorrow), .due(.week), .due(.overdue), .due(.any), .due(.none), .starred, .assigned(.me), .assigned(.nobody),
         .assigned(.myAgents), .assigned(.agents), .by(.me), .kind(.todo), .kind(.page), .kind(.link), .kind(.file), .completed]
            + people.flatMap { [.assigned(.person($0.id)), .by(.person($0.id))] } + lists.map { .list($0.id) } + tags.map { .tag($0) }
    }

    /// What could be meant by what's being typed at the end of `words` (its last word, or up to three of them):
    /// the pills whose name, or a word in it, starts with it, best first. Nothing typed: the usual few.
    public func suggestions(_ words: String, in query: ItemQuery, most: Int = 8) -> [Suggestion] {
        let free = all.filter { !query.pills.contains($0) }
        guard words.contains(where: { !$0.isWhitespace }) else {
            let usual: [ItemQuery.Pill] = [.me, .due(.today), .due(.week), .starred, .assigned(.me), .kind(.page), .kind(.link), .completed]
            return usual.filter(free.contains).map { suggestion($0, sure: false, rest: "") }
        }
        // After a space a new word starts, and nothing's typed of it yet.
        guard words.last?.isWhitespace == false else { return [] }
        let parts = words.split(whereSeparator: \.isWhitespace).map(String.init)
        var found: [Suggestion] = []
        for count in stride(from: min(3, parts.count), through: 1, by: -1) {
            let typed = parts.suffix(count).joined(separator: " ").lowercased()
            let rest = parts.dropLast(count).joined(separator: " ")
            let ranked = free.enumerated().compactMap { at, pill in rank(pill, typed).map { (rank: $0, at: at, pill: pill) } }
                .sorted { ($0.rank, $0.at) < ($1.rank, $1.at) }
            found += ranked.filter { r in !found.contains { $0.pill == r.pill } }.map { suggestion($0.pill, sure: $0.rank <= 1, rest: rest) }
        }
        return Array(found.prefix(most))
    }

    private func suggestion(_ pill: ItemQuery.Pill, sure: Bool, rest: String) -> Suggestion {
        Suggestion(pill: pill, label: label(pill), note: note(pill), symbol: symbol(pill), sure: sure, rest: rest)
    }

    /// How well a pill fits what's typed: 0 or 1, it's surely meant; 2, it could be; nil, no.
    private func rank(_ pill: ItemQuery.Pill, _ typed: String) -> Int? {
        let label = label(pill).lowercased()
        // Ids aren't words: a person's or a list's is written up to its ":".
        var named = false
        let written: String
        switch pill {
        case .assigned(.person), .by(.person), .list:
            named = true
            written = pill.token.prefix { $0 != ":" } + ":"
        default: written = pill.token
        }
        // One letter says too little, and so does "in" or "assigned" without a name after it.
        if label.hasPrefix(typed) || written.hasPrefix(typed) { return typed.count < 2 || (named && !typed.contains(" ")) ? 2 : named ? 1 : 0 }
        let words = label.split { !$0.isLetter && !$0.isNumber && $0 != "#" }.map(String.init)
        // "assigned:be", "list:ho": the name after what it's about.
        if named, typed.hasPrefix(written) {
            let name = typed.dropFirst(written.count)
            return words.dropFirst().contains { $0.hasPrefix(name) } ? 1 : nil
        }
        // "today" and "links" on their own mean the pill; a list's or a person's name may be a word to look for.
        if !named, typed.count > 2, words.contains(typed) { return 1 }
        if words.contains(where: { $0.hasPrefix(typed) }) || pill.isTag(startingWith: typed) { return 2 }
        return typed.contains(" ") && label.contains(" " + typed) ? 2 : nil
    }
}

extension ItemQuery.Pill {
    func isTag(startingWith typed: String) -> Bool {
        if case .tag(let tag) = self { tag.hasPrefix(typed) } else { false }
    }
}
