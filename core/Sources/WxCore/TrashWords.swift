import Foundation

/// The Trash's words, the same on every client (fixtures/trash.json; the web's `Wx.TrashWords`).
public enum TrashWords {
    public static let title = "Trash"
    public static let symbol = "trash"
    /// Shown, automatic (when there's something in it) or hidden, as for a smart list.
    public static let setting = "smart_list.trash"

    /// At the end of a row's one line: how long it stays.
    public static func left(days: Int?) -> String? { days.map { "\(things($0, "day")) left" } }

    /// Where it was, who deleted it, how long it stays: what `wx` and assistants say, and an open item under its title.
    /// `by`: a name, "" for you, nil when it isn't known.
    public static func about(_ kind: Trashed.Kind, list: String?, count: Int?, by: String?, daysLeft: Int?) -> String {
        let place: String? = switch kind {
        case .task: list
        case .list: count.map { $0 == 0 ? "Empty list" : "List with \(things($0, "to-do"))" } ?? "List"
        case .folder: count.map { $0 == 0 ? "Empty folder" : "Folder with \(things($0, "list"))" } ?? "Folder"
        }
        return [place, by.map { "Deleted by \($0.isEmpty ? "you" : $0)" }, left(days: daysLeft)].compactMap { $0 }.joined(separator: " · ")
    }

    /// The last line under an unfolded list or folder that has more than is listed; nil when that's all.
    public static func more(_ count: Int?, listed: Int) -> String? { (count ?? 0) > listed ? "and \((count ?? 0) - listed) more" : nil }

    public struct Question: Equatable, Sendable {
        public let ask: String
        public let message: String
        public let button: String
    }

    public static func deleting(_ kind: Trashed.Kind, title: String, count: Int?) -> Question {
        let inside = kind == .task ? 0 : count ?? 0, thing = kind == .folder ? "list" : "to-do"
        let goes = inside == 0 ? "" : inside == 1 ? "Its \(thing) goes with it. " : "Its \(things(inside, thing)) go with it. "
        return Question(ask: "Delete “\(title)” for good?", message: goes + "You can't undo this.", button: "Delete Now")
    }

    /// `mine`: what I may delete for good; `others`: what stays, from lists I don't own.
    public static func emptying(mine: Int, others: Int) -> Question {
        Question(ask: "Empty the Trash?", message: "\(things(mine, "thing")) \(mine == 1 ? "is" : "are") deleted for good. You can't undo this."
            + (others > 0 ? " What's from lists you don't own stays." : ""), button: "Empty Trash")
    }

    public static func nothing(days: Int?) -> String {
        "What you delete shows up here\(days.map { " for \(things($0, "day"))" } ?? ""), and you can put it back."
    }

    static func things(_ n: Int, _ thing: String) -> String { "\(n) \(thing)\(n == 1 ? "" : "s")" }
}

/// The Trash as every app draws it, from the store.
public struct TrashContent: Equatable, Sendable {
    public struct Row: Identifiable, Equatable, Sendable {
        public let id: String
        public let kind: Trashed.Kind
        /// What it is, for `wx` and assistants: todo, page, link, file, list or folder.
        public let what: String
        public let title: String
        public let about: String
        /// "30 days left", at the end of its line; nil where nothing is ever deleted for good.
        public let left: String?
        public let symbol: String
        public let canPutBack: Bool
        public let canDelete: Bool
        public let deleting: TrashWords.Question
        /// What a deleted list or folder unfolds to: its to-dos or lists, to read. It's put back whole.
        public let inside: [Inside]
        /// "and 12 more", after them.
        public let more: String?
        /// Whether all that's in it is here: of a list or folder, only the titles are.
        public var reads: Bool { kind == .task }

        /// What the item shows when it's open, as lines: the checks of every app read it.
        public func lines(_ reading: [TrashReading.Line]) -> [String] { ["  \(about)"] + reading.map { "  \($0.kind) \($0.text)" } }
    }

    public struct Inside: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let kind: String
        public let symbol: String
        public let done: Bool
    }

    /// A line of the Trash as it's drawn.
    public enum Line: Identifiable, Equatable, Sendable {
        /// `unfolded`: nil when there's nothing in it to unfold.
        case row(Row, unfolded: Bool?)
        case inside(Inside, of: String)
        case more(String, of: String)

        public var id: String {
            switch self {
            case .row(let row, _): row.id
            case .inside(let item, let of): "\(of)/\(item.id)"
            case .more(_, let of): "\(of)/more"
            }
        }
    }

    /// The rows, with what's in the unfolded ones under them.
    public func drawn(unfolded: Set<String>) -> [Line] {
        rows.flatMap { row -> [Line] in
            if row.inside.isEmpty { return [.row(row, unfolded: nil)] }
            guard unfolded.contains(row.id) else { return [.row(row, unfolded: false)] }
            return [.row(row, unfolded: true)] + row.inside.map { .inside($0, of: row.id) } + (row.more.map { [.more($0, of: row.id)] } ?? [])
        }
    }

    public let rows: [Row]
    /// What Empty Trash asks; nil when there's nothing I may delete for good.
    public let emptying: TrashWords.Question?
    /// The line shown when there's nothing in it.
    public let nothing: String

    public static let none = TrashContent(rows: [], emptying: nil, nothing: TrashWords.nothing(days: nil))

    /// What the list shows, as lines (`open`: the item open beside it).
    public func lines(open: String?, unfolded: Set<String> = []) -> [String] {
        (rows.isEmpty ? [nothing] : [emptying == nil ? "" : "Empty Trash"]) + drawn(unfolded: unfolded).map { line in
            switch line {
            case .inside(let item, _): return "    \(item.title)\(item.done ? " | done" : "")"
            case .more(let text, _): return "    \(text)"
            case .row(let row, let unfolded): return "\(row.title)\(row.left.map { " | \($0)" } ?? "")\(row.canPutBack ? " | put back" : "")\(row.canDelete ? " | delete" : "")\(row.id == open ? " | open" : "")\(unfolded.map { $0 ? " | unfolded" : " | folded" } ?? "")"
            }
        }
    }

    public static func make(_ store: Store, now: Date = Date()) throws -> TrashContent {
        let me = try store.currentUserID(), days = try store.trashDays()
        let items = try store.trash(now: now)
        let lists = Dictionary(try store.lists().map { ($0.id, $0.isInbox ? "Inbox" : $0.title) }, uniquingKeysWith: { a, _ in a })
        // Asked once for each list, not for each item.
        var may: [String: (putBack: Bool, delete: Bool)] = [:]
        let rows = try items.map { item in
            let key = item.listID ?? ""
            let can = try may[key] ?? (store.canPutBack(item), store.canDeleteForGood(item))
            may[key] = can
            let by = item.deletedByID.flatMap { $0 == me ? "" : store.memberName($0)?.name }
            let left = item.daysLeft(days, now: now)
            return Row(id: item.id, kind: item.kind, what: item.kind == .folder ? "folder" : item.kind == .list ? "list" : (item.task?.kind ?? .todo).rawValue, title: item.title,
                       about: TrashWords.about(item.kind, list: item.listID.flatMap { lists[$0] }, count: item.count, by: by, daysLeft: left), left: TrashWords.left(days: left),
                       symbol: item.kind == .folder ? "folder" : item.kind == .list ? "list.bullet" : CommandBar.symbol(item: item.task?.kind ?? .todo),
                       canPutBack: can.putBack, canDelete: can.delete,
                       deleting: TrashWords.deleting(item.kind, title: item.title, count: item.count),
                       inside: item.inside.map { Inside(id: $0.id, title: $0.title, kind: $0.kind, symbol: $0.done ? "checkmark.square" : $0.kind == "list" ? "list.bullet" : CommandBar.symbol(item: TaskRecord.Kind(rawValue: $0.kind) ?? .todo), done: $0.done) },
                       more: TrashWords.more(item.count, listed: item.inside.count))
        }
        let mine = rows.count(where: \.canDelete)
        return TrashContent(rows: rows, emptying: mine > 0 ? TrashWords.emptying(mine: mine, others: rows.count - mine) : nil, nothing: TrashWords.nothing(days: days))
    }
}

/// An item in the Trash, to read: what its page draws, then its comments.
public enum TrashReading {
    public struct Line: Identifiable, Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case text, heading, subheading, quote, divider
            /// An item of a list: what's before it ("•", "2.") and how deep it is.
            case item(mark: String, level: Int)
            case subtask(done: Bool)
            case file, link
            case comment(by: String)
        }
        public let id: Int
        public let kind: Kind
        public let text: String
    }

    /// What a row shows when it's open: an item's page and comments, or the titles of what's in a list or folder.
    public static func lines(_ row: TrashContent.Row, _ store: Store) throws -> [Line] {
        if row.kind == .task { return try lines(row.id, store) }
        var out = row.inside.enumerated().map { n, item in
            let kind: Line.Kind = switch item.kind {
            case "todo": .subtask(done: item.done)
            case "file": .file
            case "link": .link
            default: .item(mark: "•", level: 0)
            }
            return Line(id: n, kind: kind, text: item.title)
        }
        if let more = row.more { out.append(Line(id: out.count, kind: .text, text: more)) }
        return out
    }

    static func lines(_ taskID: String, _ store: Store) throws -> [Line] {
        try lines(store.drawPage(taskID: taskID), comments: store.comments(forTask: taskID).map { (store.memberName($0.authorID)?.name ?? "Someone", $0.text) })
    }

    static func lines(_ page: [PageDrawn], comments: [(by: String, text: String)] = []) -> [Line] {
        var out: [Line] = []
        func add(_ kind: Line.Kind, _ text: String) { out.append(Line(id: out.count, kind: kind, text: text)) }
        for drawn in page {
            switch drawn {
            case .text(let block):
                let text = block.text ?? ""
                // The empty line a page ends with isn't something to read.
                if text.isEmpty { continue }
                switch block.style {
                case nil: add(.text, text)
                case .heading?: add(.heading, text)
                case .subheading?: add(.subheading, text)
                case .quote?: add(.quote, text)
                case .bullet?, .number?:
                    var numbers = PageText.Numbering()
                    for line in text.components(separatedBy: "\n") {
                        let level = PageText.level(line, block.style)
                        add(.item(mark: PageText.marker(block.style!, level: level, number: numbers.next(block: block.id, level: level)), level: level), String(line.dropFirst(level)))
                    }
                }
            case .divider: add(.divider, "")
            case .child(.subtask(let r), _): add(.subtask(done: r.completed), r.title)
            case .child(.file(let r), _): add(.file, r.name)
            case .child(.link(let r), _): add(.link, r.label)
            case .end: break
            }
        }
        for comment in comments { add(.comment(by: comment.by), comment.text) }
        return out
    }
}

extension Store {
    /// Whether the sidebar has the Trash: always, never, or when there's something in it.
    public func showsTrash() throws -> Bool {
        switch try setting(TrashWords.setting) {
        case "show": true
        case "hide": false
        default: try !trash().isEmpty
        }
    }
}
