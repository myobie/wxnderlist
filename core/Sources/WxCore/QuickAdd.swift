import Foundation

/// Reads a typed to-do: "call mom tomorrow at 5pm #family"
/// becomes the title "call mom #family", due tomorrow, with a reminder at 5pm.
///
/// Understood (case-insensitive, anywhere in the text):
///   - dates: today, tonight, tomorrow, next week, (next) monday…sunday,
///     in N days/weeks/months, dec 5 / 5 dec / december 5th, 2026-12-05
///     (and "25. Dec"); these also in the person's other languages (`DateWords`): heute, morgen,
///     Montag, Do, 25. Dez, 25.12.
///   - times: at 5pm, at 5:30pm, at 17:00, noon (a time sets a reminder)
///   - repeats: daily / weekly / monthly / yearly, every day / week / month / year,
///     every N days…, every monday, every month on the 1st
///   - a standalone `*` or `!` stars the to-do
/// Hashtags stay in the title (they're how people search) and are returned in `tags`.
/// Matched words are removed from the title. Cases live in fixtures/quick_add.json.
public struct QuickAdd: Equatable, Sendable {
    public var title: String
    public var dueDate: String?
    public var remindAt: String?
    public var recurrenceType: String?
    public var recurrenceInterval: Int?
    /// A weekly repeat's weekdays (ISO, Monday 1), from "every mon and thu".
    public var recurrenceDays: [Int]?
    public var starred = false
    public var tags: [String] = []

    public init(title: String, dueDate: String? = nil, remindAt: String? = nil, recurrenceType: String? = nil,
                recurrenceInterval: Int? = nil, recurrenceDays: [Int]? = nil, starred: Bool = false, tags: [String] = []) {
        self.title = title
        self.dueDate = dueDate
        self.remindAt = remindAt
        self.recurrenceType = recurrenceType
        self.recurrenceInterval = recurrenceInterval
        self.recurrenceDays = recurrenceDays
        self.starred = starred
        self.tags = tags
    }

    /// What was understood, for "Added … (due …)" messages.
    public var summary: String {
        var parts: [String] = []
        if let dueDate { parts.append("due \(dueDate)") }
        if let remindAt { parts.append("reminder \(remindAt)") }
        if let recurrenceType {
            let n = recurrenceInterval ?? 1
            parts.append((n == 1 ? "every \(recurrenceType)" : "every \(n) \(recurrenceType)s") + When.onDays(recurrenceDays))
        }
        if starred { parts.append("starred") }
        if !tags.isEmpty { parts.append(tags.map { "#\($0)" }.joined(separator: " ")) }
        return parts.joined(separator: ", ")
    }

    /// The title with `#tag` at its end; unchanged when it already has it (any case).
    /// The tag may be given with or without its #.
    public static func adding(tag: String, to title: String) -> String {
        let tag = bare(tag)
        guard !tag.isEmpty, !hashtags(in: title).contains(tag.lowercased()) else { return title }
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "#\(tag)" : "\(trimmed) #\(tag)"
    }

    /// The title without `#tag` (any case, wherever it is), spaces tidied where it was.
    public static func removing(tag: String, from title: String) -> String {
        let tag = bare(tag)
        guard !tag.isEmpty else { return title }
        let escaped = NSRegularExpression.escapedPattern(for: tag)
        guard let re = try? NSRegularExpression(pattern: "(^|\\s)#\(escaped)(?![\\p{L}\\p{N}_-])", options: [.caseInsensitive]) else { return title }
        let removed = re.stringByReplacingMatches(in: title, range: NSRange(title.startIndex..., in: title), withTemplate: "$1")
        return removed.replacingOccurrences(of: "  +", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    static func bare(_ tag: String) -> String {
        var t = tag.trimmingCharacters(in: .whitespaces)
        while t.hasPrefix("#") { t.removeFirst() }
        return t
    }

    public static func hashtags(in text: String) -> [String] {
        // Most titles have none, and a list asks for every one of its to-dos'.
        guard text.utf8.contains(UInt8(ascii: "#")) else { return [] }
        var seen: [String] = []
        for m in text.matches(of: /(?:^|\s)#([\p{L}\p{N}_-]+)/) {
            let tag = m.output.1.lowercased()
            if !seen.contains(tag) { seen.append(tag) }
        }
        return seen
    }

    /// Where the tags are in `text`, each with its #, in UTF-16 units (as Kotlin counts), and its name.
    public static func hashtagRanges(in text: String) -> [(range: NSRange, tag: String)] {
        text.matches(of: /(?:^|\s)#([\p{L}\p{N}_-]+)/).map { m in
            let start = text.utf16.distance(from: text.startIndex, to: m.output.1.startIndex) - 1
            return (NSRange(location: start, length: m.output.1.utf16.count + 1), m.output.1.lowercased())
        }
    }

    /// What a date found in typed text would set: offered to tap (the add fields), never
    /// taken on its own. `label` says it ("Tomorrow at 5 PM · Weekly"); `quick` has the dates
    /// and the title with their words taken out (a star or tags stay as typed).
    public struct Suggestion: Equatable, Sendable {
        public var label: String
        public var quick: QuickAdd
    }

    /// A date, time or repeat in `input` to offer (nil: none, or nothing would be left of the title).
    public static func suggestion(for input: String, now: Date = Date(), timeZone: TimeZone = .current,
                                  languages: [String] = Locale.preferredLanguages) -> Suggestion? {
        let quick = parse(input, now: now, timeZone: timeZone, star: false, languages: languages)
        guard quick.dueDate != nil || quick.remindAt != nil || quick.recurrenceType != nil,
              quick.title != input.split(whereSeparator: \.isWhitespace).joined(separator: " ") else { return nil }
        return Suggestion(label: label(quick, now: now, timeZone: timeZone), quick: quick)
    }

    /// How an add reads dates: from its words (the CLI, MCP, mail-in), or only from the
    /// suggestion that was tapped (the apps' and web's add fields; nil: none was).
    public enum Dates: Sendable, Equatable {
        case read
        case tapped(QuickAdd?)
    }

    public static func reading(_ input: String, dates: Dates, now: Date = Date(), timeZone: TimeZone = .current,
                               languages: [String] = Locale.preferredLanguages) -> QuickAdd {
        switch dates {
        case .read: parse(input, now: now, timeZone: timeZone, languages: languages)
        case .tapped(let accepted): adding(input, accepted: accepted, now: now, timeZone: timeZone)
        }
    }

    /// What an add field adds: its words as typed (a star and tags read, no dates), with the
    /// dates of the suggestion that was tapped (nil: none).
    public static func adding(_ input: String, accepted: QuickAdd?, now: Date = Date(), timeZone: TimeZone = .current) -> QuickAdd {
        var quick = parse(input, now: now, timeZone: timeZone, dates: false)
        if let accepted {
            quick.dueDate = accepted.dueDate
            quick.remindAt = accepted.remindAt
            quick.recurrenceType = accepted.recurrenceType
            quick.recurrenceInterval = accepted.recurrenceInterval
            quick.recurrenceDays = accepted.recurrenceDays
        }
        return quick
    }

    /// "Today", "Tomorrow", "Friday" (this week), "Dec 12" (", 2027" in another year),
    /// "at 5 PM" / "at 5:30 PM", then "Daily"… or "Every 2 weeks" after a " · ".
    public static func label(_ quick: QuickAdd, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        var when: [String] = []
        if let due = quick.dueDate?.split(separator: "-").compactMap({ Int($0) }), due.count == 3,
           let day = calendar.date(from: DateComponents(year: due[0], month: due[1], day: due[2])) {
            let ahead = calendar.dateComponents([.day], from: today, to: day).day ?? 0
            let c = calendar.dateComponents([.year, .month, .day, .weekday], from: day)
            let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
            let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
            if ahead == 0 { when.append("Today") }
            else if ahead == 1 { when.append("Tomorrow") }
            else if (2...6).contains(ahead) { when.append(weekdays[c.weekday! - 1]) }
            else {
                let year = c.year == calendar.component(.year, from: today) ? "" : ", \(c.year!)"
                when.append("\(months[c.month! - 1]) \(c.day!)\(year)")
            }
        }
        if let at = quick.remindAt, let date = ISO8601DateFormatter().date(from: at) {
            let c = calendar.dateComponents([.hour, .minute], from: date)
            let h = c.hour! % 12 == 0 ? 12 : c.hour! % 12
            let time = (c.minute! == 0 ? "\(h)" : String(format: "%d:%02d", h, c.minute!)) + (c.hour! < 12 ? " AM" : " PM")
            when.append(when.isEmpty ? "At \(time)" : "at \(time)")
        }
        var parts = when.isEmpty ? [] : [when.joined(separator: " ")]
        if let type = quick.recurrenceType {
            parts.append(When.repeatLabel(type: type, interval: quick.recurrenceInterval, days: quick.recurrenceDays))
        }
        return parts.joined(separator: " · ")
    }

    /// `dates: false` reads no dates, times or repeats (their words stay in the title);
    /// `star: false` leaves a `*` or `!` in it. `languages`: the person's, read besides English
    /// (the device's; in the apps `Store.dateLanguages`).
    public static func parse(_ input: String, now: Date = Date(), timeZone: TimeZone = .current,
                             dates: Bool = true, star: Bool = true,
                             languages: [String] = Locale.preferredLanguages) -> QuickAdd {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        let today = calendar.startOfDay(for: now)
        var text = " " + input + " "
        var result = QuickAdd(title: input)
        var due: Date?
        var time: (h: Int, m: Int)?

        /// Removes the first case-insensitive match of `pattern` (and a word of `before` in front
        /// of it) and returns its captures.
        func take(_ pattern: String, before: String = "on|by|due|at") -> [String]? {
            guard let re = try? NSRegularExpression(pattern: "(?<=\\s)(?:(?:\(before))\\s+)?" + pattern + "(?=[\\s,.;]|$)", options: [.caseInsensitive]),
                let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
            else { return nil }
            let groups = (1..<m.numberOfRanges).map { i -> String in
                Range(m.range(at: i), in: text).map { String(text[$0]).lowercased() } ?? ""
            }
            text.replaceSubrange(Range(m.range, in: text)!, with: " ")
            return groups
        }

        let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        let weekdayPattern = "(sun|mon|tue|tues|wed|thu|thur|thurs|fri|sat)(?:day|nesday|sday|urday)?"
        func weekdayNumber(_ s: String) -> Int { weekdays.firstIndex { $0.hasPrefix(String(s.prefix(3))) }! + 1 }
        /// The next `weekday`, today included unless `strictlyAfter`.
        func next(weekday: Int, strictlyAfter: Bool) -> Date {
            var d = strictlyAfter ? calendar.date(byAdding: .day, value: 1, to: today)! : today
            while calendar.component(.weekday, from: d) != weekday { d = calendar.date(byAdding: .day, value: 1, to: d)! }
            return d
        }
        /// The next date with this month and day, today included.
        /// A day past the end of its month is the month's last day ("the 31st" in
        /// November, "feb 30"); an impossible month is no date (as on the server).
        func clamped(year: Int, month: Int, day: Int) -> Date? {
            guard (1...12).contains(month),
                  let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
                  let days = calendar.range(of: .day, in: .month, for: first)?.count else { return nil }
            return calendar.date(from: DateComponents(year: year, month: month, day: min(max(day, 1), days)))
        }
        func upcoming(month: Int, day: Int) -> Date? {
            let year = calendar.component(.year, from: today)
            for y in [year, year + 1] {
                if let d = clamped(year: y, month: month, day: day), d >= today { return d }
            }
            return nil
        }
        func unit(_ s: String) -> String { s.hasPrefix("d") ? "day" : s.hasPrefix("w") ? "week" : s.hasPrefix("m") ? "month" : "year" }

        if dates {
        // Repeats first ("every monday" is a repeat, not just a date).
        let anyWeekday = "(?:sun|mon|tue|tues|wed|thu|thur|thurs|fri|sat)(?:day|nesday|sday|urday)?"
        if let g = take("every\\s+(other\\s+)?(" + anyWeekday + "(?:\\s*(?:,\\s*(?:and\\s+|&\\s*)?|and\\s+|&\\s*)" + anyWeekday + ")+)") {
            // Several weekdays ("every mon and thu"): a weekly repeat on them, due on the soonest.
            let names = g[1].lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty && $0 != "and" }
            let days = Array(Set(names.map { weekdayNumber($0) })).sorted()
            result.recurrenceType = "week"
            result.recurrenceInterval = g[0].isEmpty ? 1 : 2
            result.recurrenceDays = Array(Set(days.map { $0 == 1 ? 7 : $0 - 1 })).sorted()
            due = days.map { next(weekday: $0, strictlyAfter: false) }.min()
        } else if let g = take("every\\s+(?:other\\s+)?" + weekdayPattern) {
            result.recurrenceType = "week"
            result.recurrenceInterval = input.lowercased().contains("every other") ? 2 : 1
            due = next(weekday: weekdayNumber(g[0]), strictlyAfter: false)
        } else if let g = take("every\\s+month\\s+on\\s+the\\s+(\\d{1,2})(?:st|nd|rd|th)?") {
            result.recurrenceType = "month"
            result.recurrenceInterval = 1
            let day = Int(g[0]) ?? 1
            let (year, month) = (calendar.component(.year, from: today), calendar.component(.month, from: today))
            var d = clamped(year: year, month: month, day: day)
            if let this = d, this < today {
                // Next month, on that day (or its last day).
                d = month == 12 ? clamped(year: year + 1, month: 1, day: day) : clamped(year: year, month: month + 1, day: day)
            }
            due = d
        } else if let g = take("every\\s+(\\d{1,4})\\s+(day|week|month|year)s?") {
            result.recurrenceType = unit(g[1])
            result.recurrenceInterval = max(1, Int(g[0]) ?? 1)
        } else if let g = take("every\\s+(other\\s+)?(day|week|month|year)") {
            result.recurrenceType = unit(g[1])
            result.recurrenceInterval = g[0].isEmpty ? 1 : 2
        } else if let g = take("(daily|weekly|monthly|yearly|annually)") {
            result.recurrenceType = g[0] == "annually" ? "year" : unit(g[0])
            result.recurrenceInterval = 1
        }

        // Dates.
        if due == nil {
            let words = DateWords(languages)
            let before = words.before
            func named(_ day: String, _ month: String) -> Date? { words.month(month).flatMap { upcoming(month: $0, day: Int(day)!) } }
            if take(words.today, before: before) != nil {
                due = today
            } else if take("tonight") != nil {
                due = today
                time = (20, 0)
            } else if take(words.tomorrow, before: before) != nil {
                due = calendar.date(byAdding: .day, value: 1, to: today)
            } else if take("next\\s+week") != nil {
                due = next(weekday: 2, strictlyAfter: true)
            } else if let g = take("in\\s+(\\d+|a|an|one|two|three)\\s+(day|week|month|year)s?") {
                let n = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3][g[0]] ?? Int(g[0]) ?? 1
                let component: Calendar.Component = [ "day": .day, "week": .weekOfYear, "month": .month, "year": .year][unit(g[1])]!
                due = calendar.date(byAdding: component, value: n, to: today)
            } else if let g = take("(\\d{4})-(\\d{2})-(\\d{2})", before: before) {
                due = clamped(year: Int(g[0]) ?? 0, month: Int(g[1]) ?? 0, day: Int(g[2]) ?? 0)
            } else if let g = take(words.weekdayDayMonth, before: before) {
                due = named(g[0], g[1])
            } else if let g = take(words.monthDay, before: before) {
                due = named(g[1], g[0])
            } else if let g = take(words.dayMonth, before: before) {
                due = named(g[0], g[1])
            } else if words.dottedNumbers, let g = take(words.numbers, before: before) {
                due = g[2].isEmpty ? upcoming(month: Int(g[1])!, day: Int(g[0])!)
                    : clamped(year: Int(g[2])! + (g[2].count == 2 ? 2000 : 0), month: Int(g[1])!, day: Int(g[0])!)
            } else if let g = take("(next\\s+)?" + words.notOrdinary + weekdayPattern, before: before) {
                due = next(weekday: weekdayNumber(g[1]), strictlyAfter: !g[0].isEmpty)
            } else if words.others, let g = take(words.otherWeekday, before: before) {
                due = words.weekday(g[1]).map { next(weekday: $0, strictlyAfter: !g[0].isEmpty || !g[2].isEmpty) }
            }
        }

        // Times: "at 5pm", "5:30pm", "at 17:00", "noon".
        if time == nil {
            if take("noon") != nil {
                time = (12, 0)
            } else if let g = take("(\\d{1,2})(?::(\\d{2}))?\\s*(am|pm)") {
                var h = Int(g[0])! % 12
                if g[2] == "pm" { h += 12 }
                time = (h, Int(g[1]) ?? 0)
            } else if let g = take("at\\s+(\\d{1,2}):(\\d{2})") {
                time = (Int(g[0])!, Int(g[1])!)
            }
        }
        if let t = time, t.h < 24, t.m < 60 {
            // A time with no date: today if it's still ahead, otherwise tomorrow.
            let day = due ?? today
            var at = calendar.date(bySettingHour: t.h, minute: t.m, second: 0, of: day)!
            if due == nil && at <= now { at = calendar.date(byAdding: .day, value: 1, to: at)! }
            due = calendar.startOfDay(for: at)
            let iso = ISO8601DateFormatter()
            result.remindAt = iso.string(from: at)
        }

        }

        if star, take("[*!]") != nil { result.starred = true }

        if let due {
            let c = calendar.dateComponents([.year, .month, .day], from: due)
            result.dueDate = String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
        } else if result.recurrenceType != nil {
            result.dueDate = nil  // counts from today when completed
        }

        let title = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,;"))
        // Never leave an empty to-do: if everything was a date, keep what was typed.
        result.title = title.isEmpty ? input.trimmingCharacters(in: .whitespaces) : title
        result.tags = hashtags(in: result.title)
        return result
    }
}
