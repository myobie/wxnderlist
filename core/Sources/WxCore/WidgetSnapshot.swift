import Foundation
import GRDB

/// What the widgets show: to-dos due (and overdue), the lists and the smart lists, written
/// by the app into the app group whenever they change. The widget only reads
/// this file; it never opens the database.
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var id: String
        public var title: String
        public var list: String
        public var overdue: Bool
        public var starred: Bool
        /// The due date, so the widget can work out "today" itself (past midnight
        /// without the app running). Nil in snapshots written before it existed.
        public var due: String?
        /// Where it is in its list, for Today's and Tomorrow's order (by position across lists, as the
        /// app's). Nil in older snapshots.
        public var position: String?

        public init(id: String, title: String, list: String, overdue: Bool, starred: Bool, due: String? = nil, position: String? = nil) {
            self.id = id
            self.title = title
            self.list = list
            self.overdue = overdue
            self.starred = starred
            self.due = due
            self.position = position
        }
    }

    /// The Sort By setting of a widget: the order the app shows the list in, or one of its own.
    public enum Sort: String, Codable, Sendable, CaseIterable {
        case list, due, alpha, recent

        public var title: String {
            switch self {
            case .list: "Same as the List"
            case .due: "Due Date"
            case .alpha: "Alphabetically"
            case .recent: "Newest First"
            }
        }
    }

    /// A list for the List widget (the one picked when editing it): its open to-dos in the order the app
    /// shows them, those that come first in one of the `Sort`s (`firstOfEach`), and how many are open.
    public struct ListItems: Codable, Sendable, Equatable {
        public var id: String
        public var title: String
        public var emoji: String?
        public var items: [Item]
        public var count: Int

        public init(id: String, title: String, emoji: String? = nil, items: [Item], count: Int) {
            self.id = id
            self.title = title
            self.emoji = emoji
            self.items = items
            self.count = count
        }

        /// Its first to-dos in the widget's order, `listItemLimit` at most.
        public func first(_ sort: Sort) -> [Item] { Array(WidgetSnapshot.sorted(items, sort).prefix(listItemLimit)) }
    }

    public init(date: String, items: [Item], count: Int, theme: String? = nil, appearance: String? = nil, font: String? = nil, lists: [ListItems]? = nil, due: [String: Int]? = nil, smart: [ListItems]? = nil) {
        self.due = due
        self.smart = smart
        self.date = date
        self.items = items
        self.count = count
        self.theme = theme
        self.appearance = appearance
        self.font = font
        self.lists = lists
    }

    public var date: String
    public var items: [Item]
    public var count: Int
    /// The account's theme (its name) and font setting, so the widget looks
    /// like the app. Nil in snapshots written before they were (the default theme).
    public var theme: String?
    /// The `appearance` setting (system, light or dark). Nil in older snapshots: system.
    public var appearance: String?
    public var font: String?
    /// Every list, for the List widget (nil in snapshots written before it).
    public var lists: [ListItems]?

    /// The smart lists to pick in a widget (ids "smart:starred"…): Starred, Assigned to me, Agents
    /// (with an agent of yours) and All. `on(day)` adds Today and Tomorrow, which are the day's. Nil
    /// in older snapshots.
    public var smart: [ListItems]?

    /// How many are due each day, all of them (`items` holds only the first of them): the
    /// overdue ones under the snapshot's own date. Nil in older snapshots.
    public var due: [String: Int]?

    /// The most lists the snapshot keeps, and the most to-dos of one a widget shows (a large one on the iPhone shows 8).
    public static let listLimit = 100
    public static let listItemLimit = 12

    /// `items`, in the order the app shows them, in the widget's order (`ListSort`, as the app's Sort By).
    static func sorted(_ items: [Item], _ sort: Sort) -> [Item] {
        ListSort.sorted(items, sort: sort == .list ? nil : sort.rawValue, manualOrder: [], id: \.id, title: \.title, due: \.due)
    }

    /// The items a widget can need: the first `listItemLimit` in each `Sort`, still in the order they came.
    static func firstOfEach(_ items: [Item]) -> [Item] {
        guard items.count > listItemLimit else { return items }
        let needed = Set(Sort.allCases.flatMap { sorted(items, $0).prefix(listItemLimit).map(\.id) })
        return items.filter { needed.contains($0.id) }
    }

    /// Today's order in the app: what's overdue first, then by position across lists.
    static func byPosition(_ items: [Item]) -> [Item] {
        // From before positions were kept: as they came (by due date).
        guard items.allSatisfy({ $0.position != nil }) else { return items }
        return items.sorted { ($0.overdue ? 0 : 1, $0.position!, $0.id) < ($1.overdue ? 0 : 1, $1.position!, $1.id) }
    }

    /// The list or smart list a widget shows: the one picked, or (none picked, or gone) the Inbox.
    public func list(_ id: String?) -> ListItems? {
        if let smart = smart?.first(where: { $0.id == id }) { return smart }
        guard let lists else { return nil }
        return lists.first { $0.id == id } ?? lists.first
    }

    /// A smart list's id in a widget, and back.
    public static func id(_ kind: Store.SmartList) -> String { "smart:" + kind.rawValue }
    public static func smartList(_ id: String) -> Store.SmartList? {
        id.hasPrefix("smart:") ? Store.SmartList(rawValue: String(id.dropFirst(6))) : nil
    }

    /// The look the snapshot names, as the app would draw it.
    public var look: Appearance {
        Appearance(theme: Theme.named(theme), mode: Appearance.Mode(rawValue: appearance ?? "") ?? .system,
                   fontChoice: font ?? "theme", soundOn: false)
    }

    public static let empty = WidgetSnapshot(date: "", items: [], count: 0)

    /// Open to-dos due by a week from now (overdue first), from the store. The
    /// widget shows `on(today)`: what's due by the day it's showing.
    public static func make(_ store: Store, today: String = Store.localDate(), limit: Int = 60) throws -> WidgetSnapshot {
        let lists = try store.lists()
        let titles = Dictionary(uniqueKeysWithValues: lists.map { ($0.id, $0.isInbox ? "Inbox" : $0.title) })
        let horizon = Store.localDate(addingDays: 7)
        let item = { (t: TaskRecord, list: String) in
            Item(id: t.id, title: t.title, list: list, overdue: (t.dueDate ?? today) < today, starred: t.starred, due: t.dueDate, position: t.position)
        }
        // Only what can be ticked: a note, link or file with a date isn't something to do.
        let due = try store.openTodos(dueBy: horizon).filter { titles[$0.listID] != nil }.sorted { a, b in
            let left = (a.dueDate ?? "", a.starred ? 0 : 1, a.position)
            let right = (b.dueDate ?? "", b.starred ? 0 : 1, b.position)
            return left < right
        }
        let perDay = Dictionary(due.map { (max($0.dueDate ?? today, today), 1) }, uniquingKeysWith: +)
        // Enough for each day the snapshot can be asked for, whichever order; then the soonest due.
        let dueItems = due.map { item($0, titles[$0.listID] ?? "") }
        var kept = Set((0...7).flatMap { n -> [String] in
            let day = Store.localDate(addingDays: n)
            let shown = dueItems.filter { ($0.due ?? today) <= day }.map { item in
                var item = item
                item.overdue = (item.due ?? today) < day
                return item
            }
            let next = shown.filter { $0.due == day }
            return (firstOfEach(byPosition(shown)) + firstOfEach(byPosition(next))).map(\.id)
        })
        for item in dueItems where kept.count < limit { kept.insert(item.id) }
        // The lists, Inbox first, each with its open to-dos as I've chosen to see them (its Sort By).
        let all = lists.filter(\.isInbox) + lists.filter { !$0.isInbox }
        let open = try store.openTodosByList()
        let listItems = try all.prefix(listLimit).map { list in
            let items = try store.sortedAsShown(open[list.id] ?? [], inList: list.id).map { item($0, list.displayName) }
            return ListItems(id: list.id, title: list.isInbox ? "Inbox" : list.sidebarName, emoji: list.emoji, items: firstOfEach(items), count: items.count)
        }
        // Today and Tomorrow come from `due` (see `on`); a completed to-do has nothing to tick.
        let agents = try store.hasOwnAgents()
        let kinds: [Store.SmartList] = [.starred, .assigned] + (agents ? [.agents] : []) + [.all]
        let found = try store.smartLists(kinds, today: today)
        let smart = kinds.map { kind in
            let open = (found[kind] ?? []).filter(\.isTodo)
            return ListItems(id: id(kind), title: kind.title, items: firstOfEach(open.map { item($0, titles[$0.listID] ?? "") }), count: open.count)
        }
        let look = store.appearance()
        return WidgetSnapshot(date: today, items: dueItems.filter { kept.contains($0.id) }, count: perDay[today] ?? 0,
                              theme: look.theme.name, appearance: look.mode.rawValue, font: look.fontChoice, lists: listItems, due: perDay, smart: smart)
    }

    /// What the widget shows on `day`: to-dos due by then, overdue worked out
    /// for that day, and the count of them. A function of the snapshot and the
    /// day, so it's right after midnight and after a tick removes one.
    public func on(_ day: String) -> WidgetSnapshot {
        let shown = items.filter { ($0.due ?? date) <= day }.map { item in
            var item = item
            item.overdue = (item.due ?? date) < day
            return item
        }
        // A list's to-dos keep their own (overdue is worked out for the day too).
        let dated = { (list: ListItems) in
            var list = list
            list.items = list.items.map { item in
                var item = item
                item.overdue = item.due.map { $0 < day } ?? false
                return item
            }
            return list
        }
        let count = count(on: day) ?? shown.count
        let next = Store.dayAfter(day), tomorrow = Self.byPosition(items.filter { $0.due == next })
        let days = [ListItems(id: Self.id(.today), title: Store.SmartList.today.title, items: Self.byPosition(shown), count: count),
                    ListItems(id: Self.id(.tomorrow), title: Store.SmartList.tomorrow.title, items: tomorrow, count: due.map { $0[next] ?? 0 } ?? tomorrow.count)]
        return WidgetSnapshot(date: day, items: shown, count: count, theme: theme, appearance: appearance, font: font,
                              lists: lists?.map(dated), due: due, smart: days + (smart ?? []).map(dated))
    }

    /// All that's due by `day` (overdue too), not only the ones in `items`.
    func count(on day: String) -> Int? { due.map { $0.filter { $0.key <= day }.values.reduce(0, +) } }

    /// Without a to-do ticked in a widget. Ticking it again changes nothing.
    mutating func remove(_ id: String) {
        let ticked = items.first { $0.id == id } ?? ((lists ?? []) + (smart ?? [])).lazy.flatMap(\.items).first { $0.id == id }
        guard let ticked else { return }
        items.removeAll { $0.id == id }
        let without = { (list: ListItems) in
            var list = list
            if list.items.contains(where: { $0.id == id }) {
                list.items.removeAll { $0.id == id }
                list.count = max(0, list.count - 1)
            }
            return list
        }
        lists = lists?.map(without)
        smart = smart?.map(without)
        if let day = ticked.due.map({ max($0, date) }), let n = due?[day] { due?[day] = max(0, n - 1) }
        count = count(on: date) ?? items.filter { ($0.due ?? date) <= date }.count
    }

    public static func file(base: URL? = nil) -> URL? {
        (base ?? SharedInbox.groupContainer(SharedInbox.appGroup))?.appendingPathComponent("widget.json")
    }

    /// Writes the snapshot when it changed. Returns true when it did.
    @discardableResult
    public func save(base: URL? = nil) -> Bool {
        guard let url = Self.file(base: base) else { return false }
        if Self.load(base: base) == self { return false }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? JSONEncoder().encode(self).write(to: url, options: .atomic)) != nil
    }

    public static func load(base: URL? = nil) -> WidgetSnapshot? {
        guard let url = file(base: base), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }
}

extension Store {
    /// Open to-dos (not notes, links or files) due by a day, overdue ones too.
    func openTodos(dueBy day: String) throws -> [TaskRecord] {
        try read { db in
            try TaskRecord.filter(Column("completed") == false && Column("due_date") <= day).fetchAll(db).filter(\.isTodo)
        }
    }

    /// Whether you've made an agent (the Agents smart list is about them).
    func hasOwnAgents() throws -> Bool {
        let me = try currentUserID() ?? ""
        return try read { db in try UserRecord.filter(Column("kind") == "agent" && Column("owner_id") == me).fetchCount(db) > 0 }
    }

    /// Every list's open to-dos, each in the shared order.
    func openTodosByList() throws -> [String: [TaskRecord]] {
        let open = try read { db in
            try TaskRecord.filter(Column("completed") == false && (Column("kind") == nil || Column("kind") == "todo"))
                .order(Column("position"), Column("id")).fetchAll(db)
        }
        return Dictionary(grouping: open, by: \.listID)
    }
}
