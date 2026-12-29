import Foundation

/// The Trash's words, the same on every client (fixtures/trash.json; the web's `Wx.TrashWords`).
public enum TrashWords {
    public static let title = "Trash"
    public static let symbol = "trash"
    /// Shown, automatic (when there's something in it) or hidden, as for a smart list.
    public static let setting = "smart_list.trash"

    /// At the end of a row's one line: how long it stays.
    public static func left(days: Int?) -> String? { days.map { "\(things($0, "day")) left" } }

    /// The first line of an open row: where it was, who deleted it, how long it stays.
    /// `by`: a name, "" for you, nil when it isn't known.
    public static func about(_ kind: Trashed.Kind, list: String?, count: Int?, by: String?, daysLeft: Int?) -> String {
        let place: String? = switch kind {
        case .task: list
        case .list: count.map { $0 == 0 ? "Empty list" : "List with \(things($0, "to-do"))" } ?? "List"
        case .folder: count.map { $0 == 0 ? "Empty folder" : "Folder with \(things($0, "list"))" } ?? "Folder"
        }
        return [place, by.map { "Deleted by \($0.isEmpty ? "you" : $0)" }, left(days: daysLeft)].compactMap { $0 }.joined(separator: " · ")
    }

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
        /// `about` as an open row shows it: a line never ends inside "30 days left".
        public var aboutWhole: String {
            guard about.hasSuffix(" left"), let dot = about.range(of: " · ", options: .backwards) else { return about }
            return about[..<dot.upperBound] + about[dot.upperBound...].replacingOccurrences(of: " ", with: "\u{00A0}")
        }
        /// Whether what's in it can be read here: a list's or folder's to-dos can't.
        public var reads: Bool { kind == .task }
    }

    public let rows: [Row]
    /// What Empty Trash asks; nil when there's nothing I may delete for good.
    public let emptying: TrashWords.Question?
    /// The line shown when there's nothing in it.
    public let nothing: String

    public static let none = TrashContent(rows: [], emptying: nil, nothing: TrashWords.nothing(days: nil))

    /// What it shows, as lines: the checks of every app read it.
    public func lines(open: String?, reading: [TrashReading.Line]) -> [String] {
        (rows.isEmpty ? [nothing] : [emptying == nil ? "" : "Empty Trash"]) + rows.flatMap { row in
            ["\(row.title)\(row.left.map { " | \($0)" } ?? "")\(row.canPutBack ? " | put back" : "")\(row.canDelete ? " | delete" : "")"]
                + (row.id == open ? ["  \(row.about)"] + reading.map { "  \($0.kind) \($0.text)" } : [])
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
                       deleting: TrashWords.deleting(item.kind, title: item.title, count: item.count))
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

    public static func lines(_ taskID: String, _ store: Store) throws -> [Line] {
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
