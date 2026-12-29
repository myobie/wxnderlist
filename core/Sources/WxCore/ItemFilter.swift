import Foundation

/// The filter pills above a list: a pill per tag its open items have ("#home"; in the Completed
/// smart list, its completed ones), then one per kind
/// (To-dos, Pages, Links, then each file type: PDF, JPG…) where there are two kinds or more. A picked
/// pill stands alone after a × that clears it, with what narrows it once more beside it: a tag's
/// kinds, or a kind's tags. At most one tag and one kind, in the order they were picked.
/// `fixtures/item_filters.json`; the web's is `Wx.Web.item_bar`.
public enum ItemFilter: Hashable, Sendable {
    /// Nothing picked.
    case all
    case todos, pages, links
    case files(String)
    case tag(String)
    /// A tag and a kind (`kind` is one of the kinds above). `kindFirst`: the kind was picked first,
    /// so its pill is on the left.
    indirect case both(tag: String, kind: ItemFilter, kindFirst: Bool = false)

    public var id: String {
        switch self {
        case .all: "all"
        case .todos: "todos"
        case .pages: "pages"
        case .links: "links"
        case .files(let ext): "file:\(ext)"
        case .tag(let tag): "tag:\(tag)"
        case .both(let tag, let kind, let kindFirst): kindFirst ? "\(kind.id)|tag:\(tag)" : "tag:\(tag)|\(kind.id)"
        }
    }

    public init(id: String) {
        // "links|tag:food": the kind first. A tag has no "|" in it (QuickAdd.hashtags).
        if !id.hasPrefix("tag:"), let cut = id.range(of: "|tag:", options: .backwards) {
            self = ItemFilter.of(tag: id[cut.upperBound...].lowercased(), kind: ItemFilter(id: String(id[..<cut.lowerBound])).kind, kindFirst: true)
            return
        }
        switch id {
        case "todos": self = .todos
        case "pages", "notes": self = .pages  // "notes": what it was called
        case "links": self = .links
        case let s where s.hasPrefix("file:"): self = .files(String(s.dropFirst(5)))
        case let s where s.hasPrefix("tag:"):
            let parts = s.dropFirst(4).split(separator: "|", maxSplits: 1).map(String.init)
            self = ItemFilter.of(tag: parts.first?.lowercased(), kind: parts.count > 1 ? ItemFilter(id: parts[1]).kind : nil)
        default: self = .all
        }
    }

    /// The filter for a tag, a kind, both, or neither.
    static func of(tag: String?, kind: ItemFilter?, kindFirst: Bool = false) -> ItemFilter {
        switch (tag, kind) {
        case (let tag?, let kind?): .both(tag: tag, kind: kind, kindFirst: kindFirst)
        case (let tag?, nil): .tag(tag)
        case (nil, let kind?): kind
        case (nil, nil): .all
        }
    }

    /// The tag picked, if one is.
    var tag: String? {
        switch self {
        case .tag(let tag), .both(let tag, _, _): tag
        default: nil
        }
    }

    /// The kind picked, if one is.
    var kind: ItemFilter? {
        switch self {
        case .todos, .pages, .links, .files: self
        case .both(_, let kind, _): kind
        case .all, .tag: nil
        }
    }

    /// Both are picked, the kind first.
    var kindFirst: Bool { if case .both(_, _, let first) = self { first } else { false } }

    /// A pill's words.
    public var label: String {
        switch self {
        case .all: "All"
        case .todos: "To-dos"
        case .pages: "Pages"
        case .links: "Links"
        case .files(let ext): ext
        case .tag(let tag): "#" + tag
        case .both(let tag, let kind, let kindFirst): kindFirst ? kind.label + ", #" + tag : "#" + tag + ", " + kind.label
        }
    }

    /// The title a new to-do gets with this filter picked: a tag picked adds its "#tag" at the
    /// end, unless the title has it already (in any letters); any other filter leaves it as it
    /// is (fixtures/item_filters.json "adding"; the web's is `Wx.Web.adding_with_filter`).
    public func adding(_ title: String) -> String {
        guard let tag, !QuickAdd.hashtags(in: title).contains(tag) else { return title }
        return title.isEmpty ? "#" + tag : title + " #" + tag
    }

    /// The file type an item shows: its first file's extension, upper-cased ("PDF").
    public static func fileType(_ task: TaskRecord, store: Store) -> String? {
        guard task.kind == .file, let file = try? store.files(forTask: task.id).first else { return nil }
        let ext = (file.name as NSString).pathExtension.uppercased()
        return ext.isEmpty ? "FILE" : ext
    }

    /// What the pills need to know of an item.
    public struct Item: Equatable, Sendable {
        public var kind: TaskRecord.Kind
        public var title: String
        public var fileType: String?
        public var completed: Bool

        public init(kind: TaskRecord.Kind, title: String, fileType: String? = nil, completed: Bool = false) {
            self.kind = kind; self.title = title; self.fileType = fileType; self.completed = completed
        }

        public init(_ task: TaskRecord, store: Store) {
            self.init(kind: task.kind, title: task.title, fileType: ItemFilter.fileType(task, store: store), completed: task.completed)
        }

        /// Its tags: the hashtags in its title.
        var tags: [String] { QuickAdd.hashtags(in: title) }
    }

    public func matches(_ item: Item) -> Bool {
        matches(item, tags: item.tags)
    }

    /// `tags`: the item's, already read from its title.
    private func matches(_ item: Item, tags: @autoclosure () -> [String]) -> Bool {
        switch self {
        case .all: true
        case .todos: item.kind == .todo
        case .pages: item.kind == .page
        case .links: item.kind == .link
        case .files(let ext): item.fileType == ext
        case .tag(let tag): tags().contains(tag)
        case .both(let tag, let kind, _): tags().contains(tag) && kind.matches(item, tags: [])
        }
    }

    public func matches(_ task: TaskRecord, store: Store) -> Bool {
        switch self {
        case .all: true
        case .files, .both(_, .files, _): matches(Item(task, store: store))
        default: matches(Item(kind: task.kind, title: task.title))
        }
    }

    public struct Pill: Equatable, Sendable {
        /// The tag or kind it's for.
        public var filter: ItemFilter
        public var label: String
        /// How many items show with it: now, for a picked one; after a tap, for another. Not drawn, read aloud.
        public var count: Int
        /// It's picked.
        public var on: Bool
        /// What a tap on it picks. On a picked one, what's left without it.
        public var pick: ItemFilter
    }

    /// A list's pills, in the order they're drawn.
    public struct Bar: Equatable, Sendable {
        /// None: nothing to filter (no tags, and every item the same kind).
        public var pills: [Pill]
        /// The filter that applies: what's chosen of what still has items (a part whose items
        /// went away falls away, so a filter never hides items without showing it).
        public var selected: ItemFilter
        /// The × before the pills, which clears what's picked.
        public var clears: Bool { selected != .all }
        /// A tag and a kind are picked: the two pills are drawn as one, cut in two.
        public var joined: Bool { if case .both = selected { true } else { false } }
        /// No pills: nothing to filter.
        public static let none = Bar(pills: [], selected: .all)
    }

    /// The pills for a list's items. Only open items count: completed ones are tucked away at the
    /// bottom. In the Completed smart list (`completed`) they're what's shown, so only they count.
    public static func bar(for items: [Item], chosen: ItemFilter, completed: Bool = false) -> Bar {
        // Each one's tags read once: Completed can hold thousands.
        let counted = items.filter { $0.completed == completed }.map { (item: $0, tags: $0.tags) }
        let tags = Set(counted.flatMap(\.tags)), kinds = kinds(of: counted.map(\.item))
        // Kinds to filter: two or more (only to-dos, say, is nothing to filter).
        var kind = kinds.count > 1 ? chosen.kind.flatMap { kinds.contains($0) ? $0 : nil } : nil
        let tag = chosen.tag.flatMap { tags.contains($0) ? $0 : nil }
        let both = of(tag: tag, kind: kind)
        if !counted.contains(where: { both.matches($0.item, tags: $0.tags) }) { kind = nil }
        let selected = of(tag: tag, kind: kind, kindFirst: chosen.kindFirst), shown = counted.filter { selected.matches($0.item, tags: $0.tags) }

        func on(_ filter: ItemFilter, leaves: ItemFilter) -> Pill {
            Pill(filter: filter, label: filter.label, count: shown.count, on: true, pick: leaves)
        }
        func off(_ filter: ItemFilter, picks: ItemFilter) -> Pill {
            Pill(filter: filter, label: filter.label, count: counted.count { picks.matches($0.item, tags: $0.tags) }, on: false, pick: picks)
        }
        let pills: [Pill]
        switch (tag, kind) {
        case (let tag?, let kind?):
            let two = [on(.tag(tag), leaves: kind), on(kind, leaves: .tag(tag))]
            pills = selected.kindFirst ? two.reversed() : two
        case (let tag?, nil):
            let its = Self.kinds(of: shown.map(\.item))
            pills = [on(.tag(tag), leaves: .all)] + (its.count > 1 ? its.map { off($0, picks: .both(tag: tag, kind: $0)) } : [])
        case (nil, let kind?):
            pills = [on(kind, leaves: .all)] + Set(shown.flatMap(\.tags)).sorted().map { off(.tag($0), picks: .both(tag: $0, kind: kind, kindFirst: true)) }
        case (nil, nil):
            pills = tags.sorted().map { off(.tag($0), picks: .tag($0)) } + (kinds.count > 1 ? kinds.map { off($0, picks: $0) } : [])
        }
        return Bar(pills: pills, selected: selected)
    }

    /// The kinds of these items: To-dos, Pages, Links, then the file types by name.
    static func kinds(of items: [Item]) -> [ItemFilter] {
        [ItemFilter.todos, .pages, .links].filter { kind in items.contains(where: kind.matches) }
            + Set(items.compactMap(\.fileType)).sorted().map { .files($0) }
    }

    /// `smart`: the smart list they're in, nil for a list.
    public static func bar(for tasks: [TaskRecord], chosen: ItemFilter, smart: Store.SmartList?, store: Store) -> Bar {
        bar(for: tasks.map { Item($0, store: store) }, chosen: chosen, completed: smart == .completed)
    }

    /// Which views have the filter pills: every list (nil) and every smart list but Agents (its
    /// row is its scope switcher).
    /// A view with pills still shows the row only when its `bar` has pills.
    public static func filters(smart: Store.SmartList?) -> Bool {
        smart != .agents
    }

    /// The filter that applies (see `Bar.selected`).
    public static func applied(_ chosen: ItemFilter, for tasks: [TaskRecord], smart: Store.SmartList?, store: Store) -> ItemFilter {
        guard chosen != .all else { return .all }
        return bar(for: tasks, chosen: chosen, smart: smart, store: store).selected
    }
}
