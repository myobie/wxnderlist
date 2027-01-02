import ArgumentParser
import Foundation
import WxCore

/// Turns "in 10m", "in 2h", "in 3d", "2026-12-01 09:00", "tomorrow 9:00" or an
/// ISO 8601 time into a UTC ISO 8601 string.
func parseWhen(_ text: String, now: Date = Date()) throws -> String {
    let t = text.trimmingCharacters(in: .whitespaces).lowercased()
    let iso = ISO8601DateFormatter()
    if let d = iso.date(from: text) { return iso.string(from: d) }

    if let m = t.wholeMatch(of: /in (\d+)\s*(m|min|minutes?|h|hours?|d|days?)/) {
        let n = Double(m.output.1)!
        let unit = m.output.2.first!
        let seconds = unit == "m" ? 60.0 : unit == "h" ? 3600.0 : 86400.0
        return iso.string(from: now.addingTimeInterval(n * seconds))
    }

    var calendar = Calendar.current
    calendar.timeZone = .current
    func at(_ day: Date, _ hm: Substring) -> Date? {
        let parts = hm.split(separator: ":").compactMap { Int($0) }
        guard let h = parts.first else { return nil }
        return calendar.date(bySettingHour: h, minute: parts.count > 1 ? parts[1] : 0, second: 0, of: day)
    }
    if let m = t.wholeMatch(of: /(today|tomorrow) (\d{1,2}(?::\d{2})?)/) {
        let day = m.output.1 == "today" ? now : calendar.date(byAdding: .day, value: 1, to: now)!
        if let d = at(day, m.output.2) { return iso.string(from: d) }
    }
    if let m = t.wholeMatch(of: /(\d{4}-\d{2}-\d{2}) (\d{1,2}(?::\d{2})?)/) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        if let day = f.date(from: String(m.output.1)), let d = at(day, m.output.2) { return iso.string(from: d) }
    }
    throw CLIError("Couldn't understand \"\(text)\". Try \"in 30m\", \"tomorrow 9:00\" or \"2026-12-01 09:00\".")
}

struct Remind: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Set (or --clear) your reminder for a to-do. Only you get it.")
    @OptionGroup var common: Common
    @Argument var task: String
    @Argument(help: "When: \"in 30m\", \"tomorrow 9:00\", \"2026-12-01 09:00\", or ISO 8601.") var when: [String] = []
    @Flag var clear = false

    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            let t = try s.task(task)
            if clear {
                try await s.engine.clearReminder(task: t.id)
            } else {
                guard !when.isEmpty else { throw CLIError("Say when, or use --clear") }
                let at = try parseWhen(when.joined(separator: " "))
                try await s.engine.setReminder(task: t.id, at: at)
                print("I'll remind you about \"\(t.title)\" at \(at).")
            }
            try await s.sync(common)
        }
    }
}

struct Reminders: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show your reminders, soonest first.")
    @OptionGroup var common: Common
    func run() async throws {
        try await withSession(common) { s in
            try await s.sync(common)
            let reminders = try s.store.fetchAll(ReminderRecord.self).map { r in
                let task = try s.store.fetch(TaskRecord.self, id: r.taskID)
                // When it rings: a snoozed one later than its own time.
                let at = ReminderRule.effectiveDate(r, due: task?.dueDate).map(ReminderRule.iso) ?? r.remindAt
                return (at: at, title: task?.title ?? short(r.taskID))
            }
            for r in reminders.sorted(by: { $0.at < $1.at }) { print("\(r.at)  \(r.title)") }
        }
    }
}
