import Foundation

/// What the activity popover shows (Mac, iPhone; the server's Wx.ActivityFeed
/// for the web), built from `Store.activity()`'s items, newest first:
///
/// - Invitations are pinned above everything, newest first, never grouped.
/// - The same person doing the same thing in the same place within 10 minutes
///   of the event's newest item is one event. The place is the list for
///   added, completed, assigned and joined, and the to-do for comments.
///   A mention or an agent's answer is always its own event.
/// - An event reads as a sentence (who, the verb with its count, where, when)
///   with up to three lines under it (to-do titles, or the comments, newest
///   first) and how many more.
/// - Events sit under their day in the person's zone: today, yesterday, a date.
///   Today's say "now", "2m" or "9h"; earlier ones the days since ("1d", "4d").
/// - A comment or mention names no place in its sentence ("Max commented"):
///   its to-do is shown under it, with the comment. A message from a list's chat
///   ("Mia mentioned you", "Claude answered you") does the same with its list.
///
/// A to-do's or list's history draws the same way: `items(history:)` turns its
/// entries into items (added, completed, deleted, commented, and "made a change"
/// for everything else, each change a line under its to-do).
///
/// The cases are in fixtures/activity_feed.json and fixtures/history_feed.json,
/// shared with the server.
public enum ActivityFeed {
    public typealias Item = Store.ActivityItem

    /// Items within this many seconds of an event's newest one join it.
    public static let window: TimeInterval = 10 * 60
    /// Lines under an event before "and N more".
    public static let maxLines = 3

    public struct Feed: Sendable {
        public var invitations: [Item]
        public var days: [Day]
    }

    public struct Day: Sendable, Identifiable {
        public enum Label: String, Sendable { case today, yesterday, date }
        /// Midnight of the day in the person's zone.
        public let start: Date
        public let label: Label
        public var events: [Event]
        public var id: Date { start }
    }

    public enum Time: Sendable, Equatable {
        /// Today: "now", "2m", "9h"; before: "1d", "4d".
        case relative(String)
    }

    public struct Line: Sendable, Identifiable {
        /// The to-do the line is about (opened on click).
        public let taskID: String?
        public let text: String
        public let unread: Bool
        /// The to-do is completed now (a checked box).
        public let done: Bool
        public let id: String
        /// History: what changed, beside the to-do ("starred"), and the entry (for Restore).
        public var detail: String? = nil
        public var historyID: String? = nil
    }

    public struct Event: Sendable, Identifiable {
        public let kind: Item.Kind
        public let actorID: String?
        public var via: String? { items.first?.via }
        /// The verb with its count, before where: "completed 4 in", "commented", "joined".
        public let verb: String
        /// Where it happened, by name: the list, or the to-do for comments.
        public let place: String
        public let listID: String?
        /// The to-do for comments and mentions (opened when the sentence is clicked).
        public let taskID: String?
        /// The message, for one from the list's chat: a click opens the chat.
        public let messageID: String?
        public let at: Date
        public let time: Time
        public let unread: Bool
        public let lines: [Line]
        /// Items not shown as lines ("Show 2 more").
        public let more: Int
        /// Every line, for "Show N more".
        public let allLines: [Line]
        /// Comments and mentions: the to-do's comments ("2 comments").
        public let comments: Int
        /// Every item in it, newest first.
        public let items: [Item]
        public var id: String { items.first?.id ?? "\(kind.rawValue):\(at.timeIntervalSince1970)" }
    }

    static func placeIsList(_ kind: Item.Kind) -> Bool { [.created, .completed, .assigned, .joined, .invited, .deleted, .changed].contains(kind) }

    public static func build(_ items: [Item], now: Date = Date(), timeZone: TimeZone = .current) -> Feed {
        let items = items.sorted { $0.at > $1.at }
        let invitations = items.filter { $0.kind == .invited }

        // Groups in the order their newest item comes, each newest first.
        var groups: [[Item]] = []
        for (n, item) in items.enumerated() where item.kind != .invited {
            let place = placeIsList(item.kind) ? item.listID : item.taskID
            let key = "\(item.actorID ?? "")|\(item.kind.rawValue)|\(place ?? "")|\([.mentioned, .answered].contains(item.kind) ? "\(n)" : "")"
            if let g = groups.firstIndex(where: { g in
                let first = g[0]
                let p = placeIsList(first.kind) ? first.listID : first.taskID
                return first.via == item.via && "\(first.actorID ?? "")|\(first.kind.rawValue)|\(p ?? "")|" == key
                    && first.at.timeIntervalSince(item.at) <= window
            }) {
                groups[g].append(item)
            } else {
                groups.append([item])
            }
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!

        var days: [Day] = []
        for g in groups {
            let event = event(g, now: now, isToday: calendar.startOfDay(for: g[0].at) == today, calendar: calendar)
            let start = calendar.startOfDay(for: event.at)
            if days.last?.start != start {
                days.append(Day(start: start, label: start == today ? .today : start == yesterday ? .yesterday : .date, events: []))
            }
            days[days.count - 1].events.append(event)
        }
        return Feed(invitations: invitations, days: days)
    }

    static func event(_ items: [Item], now: Date, isToday: Bool, calendar: Calendar) -> Event {
        let first = items[0]
        let count = items.count
        let verb: String =
            switch first.kind {
            case .created: count > 1 ? "added \(count) in" : "added to"
            case .completed: count > 1 ? "completed \(count) in" : "completed in"
            case .assigned: count > 1 ? "assigned you \(count) in" : "assigned you in"
            case .deleted: count > 1 ? "deleted \(count) in" : "deleted from"
            case .changed: count > 1 ? "made \(count) changes in" : "made a change in"
            case .commented: "commented"
            case .mentioned: "mentioned you"
            case .answered: "answered you"
            case .joined: "joined"
            case .invited: "invited you to"
            }
        let lines = first.kind == .joined ? [] : items.map {
            Line(taskID: $0.taskID, text: $0.text, unread: $0.unread, done: $0.taskDone, id: $0.id, detail: $0.detail, historyID: $0.historyID)
        }
        let place = placeIsList(first.kind) || first.messageID != nil ? (first.listTitle ?? "") : (first.taskTitle ?? "")
        return Event(
            kind: first.kind, actorID: first.actorID, verb: verb, place: place,
            listID: first.listID, taskID: placeIsList(first.kind) ? nil : first.taskID, messageID: first.messageID,
            at: first.at, time: .relative(isToday ? relative(first.at, now: now) : days(from: first.at, to: now, calendar: calendar)),
            unread: items.contains(where: \.unread),
            lines: Array(lines.prefix(maxLines)), more: max(0, lines.count - maxLines), allLines: lines,
            comments: placeIsList(first.kind) ? 0 : first.taskComments, items: items)
    }

    /// History entries (newest first) as items for `build`: a to-do added,
    /// completed or deleted, a comment written, and anything else as `.changed`,
    /// whose line is the to-do (or the list) and whose detail says what changed.
    /// Each keeps its entry's id (Restore); nothing in history is unread.
    public static func items(history: [HistoryEntry]) -> [Item] {
        history.compactMap { e in
            guard let at = HistoryEntry.date(e.at) else { return nil }
            let kind: Item.Kind =
                switch (e.entity, e.action) {
                case ("task", "created"): .created
                case ("task", "deleted"): .deleted
                case ("comment", "created"): .commented
                case ("task", "updated") where e.changes["completed"] == .bool(true): .completed
                default: .changed
                }
            let text =
                kind == .commented ? (e.title ?? "")
                : e.entity == "list" ? (e.listTitle ?? e.title ?? "")
                : (e.taskTitle ?? e.title ?? "")
            var item = Item(kind: kind, actorID: e.actorID, at: at, taskID: e.taskID, listID: e.listID, text: text,
                            via: e.via.map { $0.hasPrefix("oauth:") ? String($0.dropFirst(6)) : $0 },
                            taskTitle: e.taskTitle, listTitle: e.listTitle)
            item.taskDone = e.taskDone
            item.taskComments = e.taskComments
            item.historyID = e.id
            item.detail = kind == .changed ? (e.change ?? e.text) : nil
            return item
        }
    }

    /// Whole calendar days between a day before today and today: "1d", "4d".
    public static func days(from date: Date, to now: Date, calendar: Calendar) -> String {
        let n = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 1
        return "\(max(1, n))d"
    }

    /// "now" under a minute, then whole minutes ("2m"), then whole hours ("9h").
    public static func relative(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        return "\(Int(seconds / 3600))h"
    }
}
