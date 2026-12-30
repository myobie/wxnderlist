import Foundation

/// The When editor's rules, shared by the Mac, iPhone and the web
/// (`Wx.When` on the server; fixtures/when.json): the Today, Tomorrow and Next
/// week shortcuts, a month's calendar for the account's first weekday, the
/// Repeat to-do choices, and the words for a reminder. Dates are local
/// calendar days ("yyyy-MM-dd"), never a truncated UTC instant.
public enum When {
    /// How strongly the calendar's circle on today takes solid.base: a light version of the set
    /// day's full one, a little stronger on dark. The web's `.wx-when-today` has the same numbers.
    public static func todayTint(dark: Bool) -> Double { dark ? 0.28 : 0.18 }

    /// Today, Tomorrow and Next week (the next Monday strictly after today), worked out
    /// when tapped from the local `today`. On a Sunday the last two are both Monday.
    public struct Shortcuts: Equatable, Sendable {
        public let today: String
        public let tomorrow: String
        public let nextWeek: String
    }

    public static func shortcuts(today: String) -> Shortcuts {
        let weekday = gregorian.component(.weekday, from: date(today)) // 1 Sunday … 7 Saturday
        let toMonday = weekday == 1 ? 1 : 9 - weekday
        return Shortcuts(today: today, tomorrow: shift(today, 1), nextWeek: shift(today, toMonday))
    }

    /// The first day a month's calendar shows, for a first weekday (Calendar.firstWeekday: 1 Sunday, 2 Monday, 7 Saturday).
    public static func firstShown(month: String, firstWeekday: Int) -> String {
        let first = String(month.prefix(7)) + "-01"
        let weekday = gregorian.component(.weekday, from: date(first))
        let lead = ((weekday - firstWeekday) % 7 + 7) % 7
        return shift(first, -lead)
    }

    /// The month's calendar: four to six weeks of seven days, from `firstShown`.
    public static func weeks(month: String, firstWeekday: Int) -> [[String]] {
        let start = firstShown(month: month, firstWeekday: firstWeekday)
        let first = String(month.prefix(7)) + "-01"
        let last = shift(String(addMonths(first, 1).prefix(7)) + "-01", -1)
        let count = (days(from: start, to: last) + 7) / 7
        return (0..<count).map { w in (0..<7).map { shift(start, w * 7 + $0) } }
    }

    /// The month before or after `month` ("yyyy-MM-…"), as "yyyy-MM-01".
    public static func month(_ month: String, adding n: Int) -> String {
        String(addMonths(String(month.prefix(7)) + "-01", n).prefix(7)) + "-01"
    }

    // MARK: Repeat

    public struct RepeatChoice: Equatable, Sendable {
        public let label: String
        public let type: String?
        public let interval: Int?

        public init(label: String, type: String?, interval: Int?) {
            self.label = label
            self.type = type
            self.interval = interval
        }
    }

    /// Repeat to-do's choices, in order.
    public static let repeatChoices: [RepeatChoice] = [
        .init(label: "Never", type: nil, interval: nil), .init(label: "Daily", type: "day", interval: 1),
        .init(label: "Weekly", type: "week", interval: 1), .init(label: "Every 2 weeks", type: "week", interval: 2),
        .init(label: "Monthly", type: "month", interval: 1), .init(label: "Yearly", type: "year", interval: 1),
    ]

    /// Weekdays' short names, ISO order (Monday 1). English, as the fixtures.
    public static let weekdayShort = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    /// A repeat: its unit ("day", "week", "month", "year"; nil for Never), every how many, and a weekly
    /// one's weekdays (ISO, Monday 1). The Repeat menu's Custom… editor changes it
    /// (fixtures/when.json custom_repeat).
    public struct Repeat: Equatable, Sendable {
        public var type: String?
        public var interval: Int?
        public var days: [Int]?

        public init(type: String?, interval: Int?, days: [Int]? = nil) {
            self.type = type
            self.interval = interval
            self.days = days?.isEmpty == true ? nil : days
        }

        public init(_ task: TaskRecord) { self.init(type: task.recurrenceType, interval: task.recurrenceInterval, days: task.recurrenceDays) }

        public static let units = ["day", "week", "month", "year"]
        public static let maxInterval = 99

        /// The menu can't show it: weekdays, or an interval it doesn't have. The editor shows it.
        public var needsEditor: Bool {
            guard let type else { return false }
            return days != nil || !repeatChoices.contains { $0.type == type && $0.interval == (interval ?? 1) }
        }

        /// What picking Custom… writes: this repeat, a weekly one on the due date's weekday (today's
        /// when undated); Never becomes every week on that day.
        public func started(due: String?, today: String) -> Repeat {
            if days != nil { return self }
            let type = self.type ?? "week"
            return Repeat(type: type, interval: interval ?? 1, days: type == "week" ? [When.isoWeekday(due ?? today)] : nil)
        }

        /// Another unit, the number kept: weeks get the due date's weekday, other units no days.
        public func unit(_ unit: String, due: String?, today: String) -> Repeat {
            Repeat(type: unit, interval: interval ?? 1, days: unit == "week" ? (type == "week" ? days : nil) ?? [When.isoWeekday(due ?? today)] : nil)
        }

        /// A weekday on or off; the last one stays on.
        public func toggling(_ day: Int) -> Repeat {
            var set = Set(days ?? [])
            if set.contains(day) { if set.count > 1 { set.remove(day) } } else if (1...7).contains(day) { set.insert(day) }
            return Repeat(type: type, interval: interval, days: set.sorted())
        }

        /// Every how many, 1 to 99.
        public func every(_ n: Int) -> Repeat { Repeat(type: type, interval: min(max(n, 1), Self.maxInterval), days: days) }

        public var label: String { repeatLabel(type: type, interval: interval, days: days) }

        /// A repeat written out, as `wx --repeat` and the assistants' repeat take it: "day",
        /// "week:2", "week:mon,thu", "week:2:mon,thu", "none" (Never). Nil: not one of those.
        public static func parse(_ text: String) -> Repeat? {
            let s = text.lowercased().trimmingCharacters(in: .whitespaces)
            if s == "none" || s == "never" { return Repeat(type: nil, interval: nil) }
            var parts = s.split(separator: ":").map(String.init)
            guard let unit = parts.first, units.contains(unit) else { return nil }
            parts.removeFirst()
            var n = 1
            if let first = parts.first, let number = Int(first) {
                guard (1...maxInterval).contains(number) else { return nil }
                n = number
                parts.removeFirst()
            }
            var days: [Int]?
            if let list = parts.first {
                guard unit == "week", parts.count == 1 else { return nil }
                var found: Set<Int> = []
                for name in list.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                    guard name.count >= 2, let i = weekdayShort.firstIndex(where: { $0.lowercased().hasPrefix(String(name.prefix(3))) }) else { return nil }
                    found.insert(i + 1)
                }
                days = found.sorted()
            }
            return Repeat(type: unit, interval: n, days: days)
        }

        /// The unit as the editor's menu says it: "week" for 1, "weeks" for more.
        public static func unitWord(_ unit: String, _ n: Int) -> String { n == 1 ? unit : unit + "s" }
    }

    /// A day's ISO weekday: Monday 1 … Sunday 7.
    public static func isoWeekday(_ day: String) -> Int {
        let w = gregorian.component(.weekday, from: date(day))   // Sunday 1
        return w == 1 ? 7 : w - 1
    }

    /// " on Mon, Thu" for a weekly repeat's weekdays, "" for none.
    public static func onDays(_ days: [Int]?) -> String {
        let names = (days ?? []).sorted().compactMap { (1...7).contains($0) ? weekdayShort[$0 - 1] : nil }
        return names.isEmpty ? "" : " on " + names.joined(separator: ", ")
    }

    /// The Repeat to-do value: Never, Daily, Weekly, Every 2 weeks, Monthly, Yearly, "Every 3 months"
    /// for another interval, or with weekdays "Every week on Mon, Thu" (fixtures/when.json repeat_labels).
    public static func repeatLabel(type: String?, interval: Int?, days: [Int]? = nil) -> String {
        guard let type else { return "Never" }
        let n = interval ?? 1
        if type == "week", !onDays(days).isEmpty { return (n == 1 ? "Every week" : "Every \(n) weeks") + onDays(days) }
        if let choice = repeatChoices.first(where: { $0.type == type && $0.interval == n }) { return choice.label }
        return "Every \(n) \(type)s"
    }

    // MARK: Remind me

    /// Relative choices for a dated to-do (Custom is a fixed date and time).
    public static let offsetChoices: [(label: String, dayOffset: Int)] = [
        ("Same day", 0), ("1 day before", -1), ("2 days before", -2), ("1 week before", -7),
    ]

    public static let quickTimes = ["09:00", "12:00", "18:00"]

    /// The reminder Remind me's switch makes (fixtures/when.json switch_on), from the due date, the
    /// local `today` and the local time `now` ("HH:mm"): a future due date, on due date at 09:00; due
    /// today, 09:00 or the next whole hour, until 22:00; otherwise (no due date, overdue, late)
    /// tomorrow at 09:00, fixed.
    public static func switchOn(due: String?, today: String, now: String) -> Summary {
        let hour = Int(now.prefix(2)) ?? 0
        if let due, due > today { return .relative(dayOffset: 0, time: "09:00") }
        if due == today, now < "09:00" { return .relative(dayOffset: 0, time: "09:00") }
        if due == today, hour < 22 { return .relative(dayOffset: 0, time: String(format: "%02d:00", hour + 1)) }
        return .fixed(day: shift(today, 1), time: "09:00")
    }


    public static func offsetWords(_ n: Int) -> String {
        switch n {
        case 0: "Same day"
        case -1: "1 day before"
        case -7: "1 week before"
        case ..<0: "\(-n) days before"
        case 1: "1 day after"
        default: "\(n) days after"
        }
    }

    /// The editor's heading: "When" ("Reminder" when there's a reminder but no due date), "Due Today",
    /// or "Due Mon, Dec 14" (with the year when it isn't this year's).
    public static func heading(due: String?, today: String, reminder: Bool = false) -> String {
        guard let due else { return reminder ? "Reminder" : "When" }
        return due == today ? "Due Today" : "Due " + shortDate(due, today: today)
    }

    /// "Mon, Dec 14", with ", 2027" when it isn't `today`'s year. English, as the fixtures; apps format with the locale.
    public static func shortDate(_ day: String, today: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = gregorian
        f.timeZone = gregorian.timeZone
        f.dateFormat = day.prefix(4) == today.prefix(4) ? "EEE, MMM d" : "EEE, MMM d, yyyy"
        return f.string(from: date(day))
    }

    /// What a reminder is, for its summary: relative (days from the due date) or a fixed local day; both at a local time.
    public enum Summary: Equatable, Sendable {
        case off
        case relative(dayOffset: Int, time: String)
        case fixed(day: String, time: String)
    }

    /// The collapsed Remind me value: Off, "1 day before at 18:00", "Every Sunday at 18:00"
    /// (the weekday wording only for a weekly, every-1 repeat), or "Sun, Dec 13 at 18:00".
    public static func summary(_ s: Summary, due: String?, recurrenceType: String?, recurrenceInterval: Int?, recurrenceDays: [Int]? = nil, today: String) -> String {
        // (On weekdays the reminder's day changes from one to-do to the next: no one weekday to name.)
        let weekly = recurrenceType == "week" && (recurrenceInterval ?? 1) == 1 && (recurrenceDays ?? []).isEmpty
        switch s {
        case .off: return "Off"
        case let .relative(offset, time):
            if weekly, let due { return "Every \(weekdayName(shift(due, offset))) at \(time)" }
            return "\(offsetWords(offset)) at \(time)"
        case let .fixed(day, time):
            if weekly { return "Every \(weekdayName(day)) at \(time)" }
            return "\(shortDate(day, today: today)) at \(time)"
        }
    }

    /// The Remind me value for a to-do. On weekdays, or counted from the day it's completed, the reminder's
    /// weekday changes from one to-do to the next: none is named.
    public static func summary(_ s: Summary, task: TaskRecord, today: String) -> String {
        summary(s, due: task.dueDate, recurrenceType: task.repeatsFromCompletion ? nil : task.recurrenceType,
                recurrenceInterval: task.recurrenceInterval, recurrenceDays: task.recurrenceDays, today: today)
    }

    /// What a repeat counts from, as the When editors say it: the row, and its two choices (the usual first).
    public static let countsFrom = "Counts from"
    public static func countsFromLabel(completed: Bool) -> String { completed ? "Completion date" : "Due date" }

    /// "New York time · 00:00 in Berlin" when the reminder was set in another zone than `here`.
    public static func zoneNote(_ r: ReminderRecord, here: TimeZone) -> String? {
        guard let id = r.timeZone, let set = TimeZone(identifier: id), set.identifier != here.identifier,
              let at = ReminderRule.parseInstant(r.remindAt) else { return nil }
        let f = DateFormatter()
        f.timeZone = here
        f.dateFormat = "HH:mm"
        func city(_ z: TimeZone) -> String { (z.identifier.split(separator: "/").last.map(String.init) ?? z.identifier).replacingOccurrences(of: "_", with: " ") }
        return "\(city(set)) time · \(f.string(from: at)) in \(city(here))"
    }

    /// "Snoozed until 10:12", with the day when that isn't today; nil when it isn't snoozed (any more).
    public static func snoozeNote(_ r: ReminderRecord, due: String?, here: TimeZone = .current, now: Date = Date()) -> String? {
        guard let until = r.snoozedUntil.flatMap(ReminderRule.parseInstant), until > now,
              let own = ReminderRule.ownDate(r, due: due), until > own else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = here
        f.dateFormat = "yyyy-MM-dd"
        let day = f.string(from: until), today = f.string(from: now)
        f.dateFormat = "HH:mm"
        let time = f.string(from: until)
        return day == today ? "Snoozed until \(time)" : "Snoozed until \(shortDate(day, today: today)) at \(time)"
    }

    /// A stored reminder as a `Summary`, its fixed day and time read in `zone` (the device's).
    public static func summary(of reminder: ReminderRecord?, zone: TimeZone = .current) -> Summary {
        guard let reminder else { return .off }
        if reminder.isRelative, let offset = reminder.dayOffset, let time = reminder.localTime { return .relative(dayOffset: offset, time: time) }
        guard let at = ReminderRule.parseInstant(reminder.remindAt) else { return .off }
        var cal = gregorian
        cal.timeZone = zone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: at)
        return .fixed(day: String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!), time: String(format: "%02d:%02d", c.hour!, c.minute!))
    }

    // MARK: Calendar days

    static let gregorian: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    static func date(_ day: String) -> Date {
        let p = day.split(separator: "-").compactMap { Int($0) }
        return gregorian.date(from: DateComponents(year: p[0], month: p[1], day: p.count > 2 ? p[2] : 1))!
    }

    static func string(_ d: Date) -> String {
        let c = gregorian.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    public static func shift(_ day: String, _ n: Int) -> String { string(gregorian.date(byAdding: .day, value: n, to: date(day))!) }
    static func addMonths(_ day: String, _ n: Int) -> String { string(gregorian.date(byAdding: .month, value: n, to: date(day))!) }
    static func days(from a: String, to b: String) -> Int { gregorian.dateComponents([.day], from: date(a), to: date(b)).day! }

    static func weekdayName(_ day: String) -> String {
        ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"][gregorian.component(.weekday, from: date(day)) - 1]
    }
}

/// Reminder arithmetic in named time zones, as the server's `Wx.ReminderRule`:
/// a relative reminder is `dayOffset` calendar days from the due date at a
/// wall-clock time in its zone. A time skipped by daylight saving becomes the
/// first valid time after the gap; one that happens twice is the first.
public enum ReminderRule {
    /// The instant of `time` ("HH:MM") on `day` in `zone`.
    public static func at(day: String, time: String, zone: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let d = day.split(separator: "-").compactMap { Int($0) }
        let t = time.split(separator: ":").compactMap { Int($0) }
        let wanted = DateComponents(year: d[0], month: d[1], day: d[2], hour: t[0], minute: t.count > 1 ? t[1] : 0)
        // Foundation moves a skipped time forward by the gap (02:30 → 03:30); the first valid time is the transition itself.
        let midnight = cal.date(from: DateComponents(year: d[0], month: d[1], day: d[2]))!
        if let transition = zone.nextDaylightSavingTimeTransition(after: midnight),
           cal.isDate(transition, inSameDayAs: midnight) {
            let before = zone.secondsFromGMT(for: transition.addingTimeInterval(-1))
            let after = zone.secondsFromGMT(for: transition)
            if after > before {
                // Spring forward: local times in [transition's local time − gap, transition's local time) don't exist.
                let gapEnd = cal.dateComponents([.hour, .minute], from: transition)
                let endMinutes = gapEnd.hour! * 60 + gapEnd.minute!
                let wantMinutes = wanted.hour! * 60 + wanted.minute!
                if wantMinutes < endMinutes, wantMinutes >= endMinutes - (after - before) / 60 { return transition }
            }
        }
        // Repeated times: Foundation picks the first (earlier) one.
        return cal.date(from: wanted) ?? midnight
    }

    /// When a relative reminder fires for a to-do due on `due`.
    public static func resolve(due: String, dayOffset: Int, time: String, zone: TimeZone) -> Date {
        at(day: When.shift(due, dayOffset), time: time, zone: zone)
    }

    /// When a stored reminder fires now: a relative one from the to-do's current due date
    /// (the server's copy may still be on its way after a move), else its instant; or when it's
    /// snoozed until, if that's later.
    public static func effectiveDate(_ reminder: ReminderRecord, due: String?) -> Date? {
        guard let own = ownDate(reminder, due: due) else { return nil }
        return max(own, reminder.snoozedUntil.flatMap(parseInstant) ?? own)
    }

    /// Its own time, snoozed or not.
    static func ownDate(_ reminder: ReminderRecord, due: String?) -> Date? {
        if reminder.isRelative, let due, let offset = reminder.dayOffset, let time = reminder.localTime,
           let zone = reminder.timeZone.flatMap(TimeZone.init(identifier:)) {
            return resolve(due: due, dayOffset: offset, time: time, zone: zone)
        }
        return parseInstant(reminder.remindAt)
    }

    public static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    public static func parseInstant(_ iso: String) -> Date? {
        let p = ISO8601DateFormatter()
        p.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return p.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    }
}
