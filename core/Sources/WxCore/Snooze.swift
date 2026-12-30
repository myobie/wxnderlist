import Foundation

/// How long a reminder's notification can be put off: its buttons on the iPhone, the Mac and Android.
public enum Snooze: String, CaseIterable, Sendable {
    case tenMinutes = "snooze-10-minutes"
    case hour = "snooze-1-hour"
    case tomorrow = "snooze-tomorrow"

    public var title: String {
        switch self {
        case .tenMinutes: "Snooze 10 Minutes"
        case .hour: "Snooze 1 Hour"
        case .tomorrow: "Snooze Until Tomorrow"
        }
    }

    /// For Android, whose buttons share one line.
    public var shortTitle: String {
        switch self {
        case .tenMinutes: "Snooze 10 min"
        case .hour: "1 hour"
        case .tomorrow: "Tomorrow"
        }
    }

    /// When it rings again: so long from now, or tomorrow at 09:00 where you are.
    public func until(from now: Date, zone: TimeZone = .current) -> Date {
        switch self {
        case .tenMinutes: return now.addingTimeInterval(600)
        case .hour: return now.addingTimeInterval(3600)
        case .tomorrow:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let c = calendar.dateComponents([.year, .month, .day], from: now)
            let today = String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
            return ReminderRule.at(day: When.shift(today, 1), time: "09:00", zone: zone)
        }
    }
}

/// A reminder's notification, as a device schedules it.
public struct ReminderNotice: Equatable, Sendable {
    /// The reminder, its time and what it says: a rename, a move or a snooze replaces it. The number goes
    /// up when what's scheduled changes, so one an older version of the app scheduled is replaced too.
    public var key: String
    public var reminderID: String
    public var taskID: String
    public var title: String
    public var list: String
    public var at: Date

    /// Every reminder still to come on an open to-do. A relative one rings from the to-do's due date
    /// as it is here now (the server moves it too).
    public static func wanted(_ store: Store, now: Date = Date()) throws -> [ReminderNotice] {
        try store.fetchAll(ReminderRecord.self).compactMap { r in
            guard let task = try store.fetch(TaskRecord.self, id: r.taskID), !task.completed,
                  let at = ReminderRule.effectiveDate(r, due: task.dueDate), at > now else { return nil }
            let list = try store.fetch(ListRecord.self, id: task.listID)?.displayName ?? ""
            return ReminderNotice(key: "2@\(r.id)@\(ReminderRule.iso(at))@\(StableHash.fnv1a(task.title + "\n" + list))",
                                  reminderID: r.id, taskID: task.id, title: task.title, list: list, at: at)
        }
        .sorted { $0.key < $1.key }
    }
}

extension SyncEngine {
    /// Puts off my reminder. Its own time stays, so a repeat's next to-do still rings at the usual one;
    /// setting a new time ends the snooze.
    public func snooze(reminder id: String, _ snooze: Snooze, now: Date = Date(), zone: TimeZone = .current) throws {
        // Gone meanwhile (turned off on another device): nothing to put off.
        guard try store.fetch(ReminderRecord.self, id: id) != nil else { return }
        try edit(ReminderRecord.self, id) { $0.snoozedUntil = ReminderRule.iso(snooze.until(from: now, zone: zone)) }
    }
}
