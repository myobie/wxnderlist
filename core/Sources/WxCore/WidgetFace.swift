import Foundation

/// What a home screen widget shows, worked out: for Android's (its Kotlin only draws it). The iPhone's
/// widgets show the same from the same snapshot (ios/Widget/TodayWidget.swift).
public struct WidgetFace: Codable, Sendable, Equatable {
    public struct Row: Codable, Sendable, Equatable {
        public var id: String
        public var title: String
        public var overdue: Bool
        public var starred: Bool
    }

    /// Something a widget can be set to show.
    public struct Choice: Codable, Sendable, Equatable {
        public var id: String
        public var title: String
        public var emoji: String?
        /// The widget shows it now.
        public var picked: Bool
    }

    public var title: String
    public var emoji: String?
    /// How many there are, more than `rows` holds. Nil: there's no list to count.
    public var count: Int?
    public var rows: [Row]
    /// What it says without any rows.
    public var empty: String?
    /// What a tap beside the rows opens (nil: the app).
    public var link: String?

    /// `show`: the id picked (a list's, or a smart list's, `WidgetSnapshot.id`), nil for the Inbox.
    /// `sort`: the widget's Sort By.
    /// `ticked`: ticked in the widget since the snapshot was written.
    public init(_ snapshot: WidgetSnapshot?, show: String?, day: String, sort: WidgetSnapshot.Sort = .list, ticked: [String] = []) {
        var snapshot = snapshot
        for id in ticked { snapshot?.remove(id) }
        // An empty snapshot (signed out) has no lists, and no days either.
        guard let snapshot, snapshot.lists?.isEmpty == false, let list = snapshot.on(day).list(show) else {
            title = "No lists yet"
            rows = []
            empty = "Open Wxnderlist to see your lists"
            return
        }
        let smart = WidgetSnapshot.smartList(list.id)
        title = list.title
        emoji = list.emoji
        count = list.count
        rows = list.first(sort).map { Row(id: $0.id, title: $0.title, overdue: $0.overdue, starred: $0.starred) }
        empty = rows.isEmpty ? Self.nothing(smart) : nil
        link = smart.map { "wxnderlist://smart/\($0.rawValue)" } ?? "wxnderlist://list/\(list.id)"
    }

    public static func nothing(_ smart: Store.SmartList?) -> String {
        smart == .today ? "Nothing due today" : smart == .tomorrow ? "Nothing due tomorrow" : "Nothing to do"
    }

    /// What a widget can show: the smart lists, then the lists.
    public static func choices(_ snapshot: WidgetSnapshot?, show: String?, day: String) -> [Choice] {
        guard let snapshot, snapshot.lists?.isEmpty == false else { return [] }
        let shown = snapshot.on(day), picked = shown.list(show)?.id
        return ((shown.smart ?? []) + (shown.lists ?? [])).map { Choice(id: $0.id, title: $0.title, emoji: $0.emoji, picked: $0.id == picked) }
    }

    /// A widget's Sort By choices (their ids are `WidgetSnapshot.Sort`'s), the one it has ticked.
    public static func sorts(_ sort: WidgetSnapshot.Sort) -> [Choice] {
        WidgetSnapshot.Sort.allCases.map { Choice(id: $0.rawValue, title: $0.title, picked: $0 == sort) }
    }

    // MARK: Room (Android's, in dp)

    /// The room above and below the widget's content and its title's line, as res/layout/widget_todos.xml has them.
    public static let margin = 14.0, header = 28.0
    /// A row's height: as close as rows get to fit one more, and as far apart as they go.
    public static let row = 30.0...38.0

    /// The rows that fit a widget this high (whole ones, one at least) and how high each is: they share
    /// the room there is. `text`: how much larger the phone's text is.
    public static func room(height: Double, text: Double = 1) -> (rows: Int, each: Double) {
        let grown = max(1, text)
        let free = height - 2 * margin - header * grown
        let rows = min(WidgetSnapshot.listItemLimit, max(1, Int(free / (row.lowerBound * grown))))
        return (rows, min(row.upperBound * grown, max(row.lowerBound * grown, free / Double(rows))))
    }
}

/// A `wxnderlist://` link to a screen: what a widget opens (`smart/today`) and what adds (`add`).
public enum ScreenLink: Equatable, Sendable {
    case smart(Store.SmartList)
    /// The Inbox, ready to type a to-do.
    case add

    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == "wxnderlist" else { return nil }
        switch url.host?.lowercased() {
        case "add": self = .add
        case "smart":
            guard let kind = url.pathComponents.dropFirst().first.flatMap(Store.SmartList.init) else { return nil }
            self = .smart(kind)
        default: return nil
        }
    }
}
