import Foundation

// What the apps draw, as values computed from state. A view compares the new
// value with the one it drew and redraws when they differ, so everything a
// view shows must be in its value: related records (comments, notes, lists),
// pending ticks, and the day (due labels say "Today" relative to it).

/// How a due date reads relative to the day it's shown on.
public enum DueTone: String, Equatable, Sendable {
    case overdue, today, later
}

public enum DueLabel {
    /// Relative to `today`: Today, Tomorrow, Yesterday, a
    /// weekday within the coming week, a date this year, or a date with its year.
    public static func short(_ due: String, today: String) -> String {
        if due == today { return "Today" }
        if due == shift(today, 1) { return "Tomorrow" }
        if due == shift(today, -1) { return "Yesterday" }
        guard let a = numbers(due), let b = numbers(today), let date = parse(due), let now = parse(today) else { return due }
        let days = dayNumber(a.0, a.1, a.2) - dayNumber(b.0, b.1, b.2)
        let sameYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
        return template(date, days > 1 && days < 7 ? "EEEE" : (sameYear ? "EEE MMM d" : "MMM d yyyy"))
    }

    /// The detail's Due date row once something is set: the row's date, the
    /// reminder's time ("Thursday 09:00"), and ↻ when it repeats. Nil when
    /// nothing is set. A reminder on another day than the due date shows that day too.
    public static func summary(due: String?, reminder: Date?, repeats: Bool, today: String, calendar: Calendar = .current) -> String? {
        guard due != nil || reminder != nil || repeats else { return nil }
        var parts: [String] = []
        if let due { parts.append(short(due, today: today)) }
        if let reminder {
            let day = Store.localDate(reminder)
            let f = DateFormatter()
            f.calendar = calendar
            f.setLocalizedDateFormatFromTemplate("jj:mm")
            // A reminder on another day than the due date reads apart from it: "Monday · Tomorrow 18:00".
            if let due, day != due { parts.append("·") }
            if day != due { parts.append(short(day, today: today)) }
            parts.append(f.string(from: reminder))
        }
        if repeats { parts.append("↻") }
        return parts.joined(separator: " ")
    }

    /// For Week's day headings: Today, Tomorrow, then "Sunday, November 30".
    public static func long(_ due: String, today: String) -> String {
        if due == today { return "Today" }
        if due == shift(today, 1) { return "Tomorrow" }
        guard let date = parse(due) else { return due }
        return template(date, "EEEE MMMM d")
    }

    static func template(_ date: Date, _ template: String) -> String {
        formatters.formatter(template).string(from: date)
    }

    /// One formatter for each format, made again when the device's language, region or time zone
    /// changes. Making one takes longer than drawing the rest of a row does.
    private static let formatters = Formatters()

    private final class Formatters: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [String: DateFormatter] = [:]
        private var madeFor = ""

        func formatter(_ template: String) -> DateFormatter {
            let locale = Locale.current, zone = TimeZone.current
            let now = locale.identifier + " " + zone.identifier
            lock.lock()
            defer { lock.unlock() }
            if now != madeFor { made = [:]; madeFor = now }
            if let f = made[template] { return f }
            let f = DateFormatter()
            f.locale = locale
            f.timeZone = zone
            f.setLocalizedDateFormatFromTemplate(template)
            made[template] = f
            return f
        }
    }

    public static func tone(_ due: String, today: String) -> DueTone {
        due < today ? .overdue : (due == today ? .today : .later)
    }

    /// The day `days` after (or before) a day, both YYYY-MM-DD: arithmetic on the date's numbers.
    static func shift(_ day: String, _ days: Int) -> String {
        guard let (y, m, d) = numbers(day) else { return day }
        let moved = civil(dayNumber(y, m, d) + days)
        return String(format: "%04d-%02d-%02d", moved.0, moved.1, moved.2)
    }

    /// The start of a day (YYYY-MM-DD) here, or nil when it isn't one.
    static func parse(_ day: String) -> Date? {
        guard let (y, m, d) = numbers(day) else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: y, month: m, day: d))
    }

    /// A day's year, month and day, or nil when there's no such day.
    static func numbers(_ day: String) -> (Int, Int, Int)? {
        let parts = day.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d), civil(dayNumber(y, m, d)) == (y, m, d) else { return nil }
        return (y, m, d)
    }

    /// Days since 1970-01-01 in the Gregorian calendar, and back (years count from March, so
    /// a leap day is the year's last).
    static func dayNumber(_ y: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y - 1 : y
        let era = (y >= 0 ? y : y - 399) / 400
        let ofEra = y - era * 400
        let ofYear = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        return era * 146_097 + ofEra * 365 + ofEra / 4 - ofEra / 100 + ofYear - 719_468
    }

    static func civil(_ days: Int) -> (Int, Int, Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let ofEra = z - era * 146_097
        let year = (ofEra - ofEra / 1460 + ofEra / 36_524 - ofEra / 146_096) / 365
        let ofYear = ofEra - (365 * year + year / 4 - year / 100)
        let mp = (5 * ofYear + 2) / 153
        let m = mp + (mp < 10 ? 3 : -9)
        return (year + era * 400 + (m <= 2 ? 1 : 0), m, ofYear - (153 * mp + 2) / 5 + 1)
    }

}

/// Relative times that are never in the future (clocks differ between
/// devices; a just-made comment can be stamped a moment ahead). Under a minute
/// is "just now"; otherwise whole units ("5 minutes ago"), so the text only
/// changes when a minute passes.
public enum RelativeTime {
    public static func text(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        #if !canImport(Darwin)
        let minutes = Int(seconds / 60), hours = minutes / 60, days = hours / 24
        func ago(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s") ago" }
        return days > 0 ? ago(days, "day") : hours > 0 ? ago(hours, "hour") : ago(minutes, "minute")
        #else
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        f.dateTimeStyle = .numeric
        // Whole minutes only, so the text is stable within a minute.
        return f.localizedString(fromTimeInterval: -(seconds / 60).rounded(.down) * 60)
        #endif
    }
}

/// A hash of a string that's the same on every launch and every device
/// (Swift's `hashValue` is seeded per process). For avatar colours.
public enum StableHash {
    public static func fnv1a(_ s: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in s.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    /// A hue in 0..<1 for a name.
    public static func hue(_ s: String) -> Double {
        Double(fnv1a(s) % 360) / 360
    }
}

/// Everything a to-do row shows.
public struct TaskRowContent: Equatable, Sendable {
    public let task: TaskRecord
    public let state: TaskRowState
    /// The list's name, in smart lists and search (nil in the list itself).
    public let listName: String?
    /// Subtasks done and in all: the row's "1/4" chip. (Note checklists don't count.)
    public let subtasksDone: Int
    public let subtasksTotal: Int
    public let comments: Int
    public let unreadComments: Int
    /// Links on it (web pages, emails): the row's link chip.
    public let links: Int
    /// The second text after the title: a link's host, a file's type and size
    /// ("PDF · 2.4 MB"), a page item's text after its title. Nil for to-dos.
    public let detail: String?
    /// A page item's mark: the title's line and how much is on its page (`PagePreview`). Nil for other kinds.
    public let pageMark: [PagePreview.Bar?]?
    /// The local day this was computed for: due labels and tones depend on it.
    public let today: String
    /// The section it's drawn in when grouped (Grouping.Section.id), nil when not. Grouped by
    /// tag one to-do can be in two sections, so a row is its section and its to-do (`rowKey`).
    public var section: String? = nil
    /// The row's own identity: the to-do's id, or its section's and its when grouped.
    public var rowKey: String { section.map { "\($0)/\(task.id)" } ?? task.id }

    /// The same row drawn in a section.
    public func inSection(_ id: String?) -> TaskRowContent { var copy = self; copy.section = id; return copy }
    /// Assigned to an agent: queued or working (the row's status chip).
    public let agentStatus: AgentWorkStatus?
    /// Assigned to an agent: the hexagon drawn in the assignee's place (with its
    /// status, which moves its eyes). Nil when it's a person's (or no one's).
    public let agent: AgentFace?
    /// The smart list's own day (today's in Today, tomorrow's in Tomorrow; nil
    /// elsewhere): a to-do due on it goes without saying, so its row shows no date
    /// (the list's name says where it's from instead).
    public let listDay: String?

    public var id: String { task.id }
    public var title: String { task.title }
    public var completed: Bool { task.completed }
    public var repeats: Bool { task.recurrenceType != nil }
    /// I have a reminder on it (reminders are each person's own).
    public let reminder: Bool
    /// The due label and tone, for open to-dos with a due date.
    /// None when it's due on the smart list's own day (`listDay`).
    public var due: (label: String, tone: DueTone)? {
        guard let d = task.dueDate, state.showsDue, d != listDay else { return nil }
        return (DueLabel.short(d, today: today), DueLabel.tone(d, today: today))
    }

    /// The most lines a title takes on the phone's rows: one, as on the Mac (the row is 44 points tall); a longer title ends in "…".
    public static let titleLines = 1

    /// How many lines this row's title takes: one, open or struck through.
    public var titleLineLimit: Int { state.struck ? 1 : Self.titleLines }

    /// The due label in the date's place. Nil: no date shown (none, done, or due on the smart
    /// list's own day).
    public var dueText: String? { due?.label }

    /// The icons right of the due label, in this order: a bell for a set reminder,
    /// then a repeat icon. Open to-dos only. The
    /// bell shows without a due date too; a repeat always has one (nothing repeats without a date)
    /// and still shows when the label doesn't (due on the smart list's own day).
    public var dateMarks: [DateMark] {
        guard state.showsDue else { return [] }
        var marks: [DateMark] = []
        if reminder { marks.append(.reminder) }
        if repeats, task.dueDate != nil { marks.append(.repeats) }
        return marks
    }

    /// The date's place shows something: a due label or one of its icons.
    public var showsDate: Bool { dueText != nil || !dateMarks.isEmpty }

    /// The date's place for VoiceOver and the checks: "Tomorrow, reminder, repeats".
    public var dateDescription: String? {
        guard showsDate else { return nil }
        return ([dueText].compactMap { $0 } + dateMarks.map(\.rawValue)).joined(separator: ", ")
    }

    public init(task: TaskRecord, state: TaskRowState, listName: String?, subtasksDone: Int, subtasksTotal: Int,
                comments: Int, unreadComments: Int, today: String, detail: String? = nil, links: Int = 0,
                agentStatus: AgentWorkStatus? = nil, agent: AgentFace? = nil, listDay: String? = nil, reminder: Bool = false,
                pageMark: [PagePreview.Bar?]? = nil) {
        self.reminder = reminder
        self.pageMark = pageMark
        self.agentStatus = agentStatus
        self.agent = agent
        self.listDay = listDay
        self.task = task
        self.state = state
        self.listName = listName
        self.subtasksDone = subtasksDone
        self.subtasksTotal = subtasksTotal
        self.comments = comments
        self.unreadComments = unreadComments
        self.today = today
        self.detail = detail
        self.links = links
    }

    /// The second text for an item (see `detail`).
    public static func detail(_ task: TaskRecord, store: Store) -> String? {
        detail(task, store: store, pageText: task.kind == .page ? (try? store.pageText(forTask: task.id)) ?? nil : nil)
    }

    /// The same, with a page item's text already read.
    static func detail(_ task: TaskRecord, store: Store, pageText: String?) -> String? {
        switch task.kind {
        case .todo: return nil
        case .link:
            guard let url = task.url, let host = URL(string: url)?.host else { return nil }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        case .file:
            guard let file = try? store.files(forTask: task.id).first else { return nil }
            let ext = (file.name as NSString).pathExtension.uppercased()
            return "\(ext.isEmpty ? "FILE" : ext) · \(ByteCountFormatter.string(fromByteCount: Int64(file.byteSize), countStyle: .file))"
        case .page:
            guard let text = pageText else { return nil }
            var lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if lines.first == task.title.trimmingCharacters(in: .whitespaces) { lines.removeFirst() }
            return lines.isEmpty ? nil : lines.joined(separator: " · ")
        }
    }

    /// `smart`: the smart list it's shown in, if any (Today and Tomorrow leave out their own day).
    public static func make(_ task: TaskRecord, store: Store, pending: PendingCompletions, showList: Bool,
                            smart: Store.SmartList? = nil, now: Date = Date()) -> TaskRowContent {
        let list = showList ? ((try? store.fetch(ListRecord.self, id: task.listID)) ?? nil) : nil
        let progress = (try? store.subtaskProgress(forTask: task.id)) ?? (done: 0, total: 0)
        let work = (try? store.agentWorkState(for: task, now: now)) ?? nil
        let status = work?.status
        // A page item's text, read once for its second text and its mark.
        let pageText = task.kind == .page ? (try? store.pageText(forTask: task.id)) ?? nil : nil
        return TaskRowContent(
            task: task,
            state: TaskRowState(task: task, pending: pending, now: now),
            listName: list.map { $0.isInbox ? "Inbox" : $0.title },
            subtasksDone: progress.done,
            subtasksTotal: progress.total,
            comments: ((try? store.comments(forTask: task.id)) ?? []).count,
            unreadComments: (try? store.unreadCount(forTask: task.id)) ?? 0,
            today: Store.localDate(now),
            detail: detail(task, store: store, pageText: pageText),
            links: ((try? store.links(forTask: task.id)) ?? []).count,
            agentStatus: status,
            agent: store.agentFace(for: task.assigneeID, status: status, liveUntil: work?.liveUntil),
            listDay: smart?.dueDate(today: Store.localDate(now)),
            reminder: ((try? store.reminder(forTask: task.id)) ?? nil) != nil,
            pageMark: task.kind == .page ? PagePreview.lines(pageText, title: task.title) : nil
        )
    }
}

/// Everything a comment row shows.
public struct CommentContent: Equatable, Sendable, Identifiable {
    public let comment: CommentRecord
    public let author: String
    /// An agent's: whose it is, after the author's name in a dimmer colour (MemberName).
    public let authorOwner: String?
    public let isMine: Bool
    /// "just now", "5 minutes ago": changes only when a minute passes.
    public let time: String
    /// What it says, a bare link to a to-do as its title (`Store.titled`).
    public let text: String
    public var id: String { comment.id }

    public init(comment: CommentRecord, author: String, authorOwner: String? = nil, isMine: Bool, time: String, text: String? = nil) {
        self.text = text ?? comment.text
        self.comment = comment
        self.author = author
        self.authorOwner = authorOwner
        self.isMine = isMine
        self.time = time
    }
}

/// An icon right of a row's due label (`TaskRowContent.dateMarks`), drawn in the date's colour.
public enum DateMark: String, CaseIterable, Sendable, Hashable {
    case reminder, repeats

    /// SF Symbols names the Mac and iPhone draw (the web uses Heroicons bell and arrow-path-rounded-square).
    public var symbol: String {
        switch self {
        case .reminder: "bell"
        case .repeats: "repeat"
        }
    }
}

/// What a to-do row shows on its right, before the star, left to right. Read from the
/// star inwards: next to the star the assignee, then the due date, then
/// the rest (presence, subtasks, links, comments). The Mac's and iPhone's rows draw these
/// in this order; the web's row passes the same fixture (fixtures/row_indicators.json).
public enum RowIndicator: String, CaseIterable, Sendable, Hashable {
    case here, subtasks, links, comments, date, assignee

    /// The ones a row shows, in order. `here`: someone else has it open.
    public static func shown(_ row: TaskRowContent, here: Bool) -> [RowIndicator] {
        shown(assignee: row.task.assigneeID != nil, date: row.showsDate, here: here,
              subtasks: row.subtasksTotal > 0, links: row.links > 0, comments: row.comments > 0)
    }

    public static func shown(assignee: Bool, date: Bool, here: Bool, subtasks: Bool, links: Bool, comments: Bool) -> [RowIndicator] {
        let has: [RowIndicator: Bool] = [.assignee: assignee, .date: date, .here: here, .subtasks: subtasks, .links: links, .comments: comments]
        return allCases.filter { has[$0] == true }
    }
}

/// How much of each indicator a row has room for, so the title stays readable in a narrow row
/// (new comments are a filled bubble).
/// The assignee and the date always show in full. The counts give way one step at a
/// time, the furthest from the star first: numbers go (icons stay), then icons go, but
/// a comment icon stays while there are new comments. Clients try `steps` in order and
/// draw the first that fits beside the title's `titleMinimum`.
public enum RowMeta {
    public enum Form: String, Sendable, Equatable { case full, icon, hidden }

    /// Room the title keeps before the meta gives way: this much of the row's width, but at
    /// least `titleFloor` points (or the title's own width, when it's shorter).
    public static let titleShare = 0.5
    public static let titleFloor = 110.0
    public static func titleMinimum(rowWidth: Double, titleWidth: Double) -> Double {
        min(titleWidth, max(titleFloor, rowWidth * titleShare))
    }

    /// Between two indicators, and between a count's icon and its number (both clients). An icon is 16 square with
    /// about 2 clear on each side of its shape, so what's seen is 2 more than these (4 more between two icons).
    public static let gap = 10.0
    public static let iconGap = 4.0
    /// Between the due label and its first icon (bell or repeat).
    public static let markGap = 4.0
    /// Between the bell and the repeat icon.
    public static let markIconGap = 2.0

    /// The forms to try, fullest first. Each is one step sparser than the last; only the
    /// indicators the row has are in them (`here`, `subtasks`, `links`, `comments`).
    public static func steps(_ shown: [RowIndicator], unreadComments: Bool) -> [[RowIndicator: Form]] {
        let counts = shown.filter { [.here, .subtasks, .links, .comments].contains($0) }
        var form = Dictionary(uniqueKeysWithValues: counts.map { ($0, Form.full) })
        var steps = [form]
        let order: [(RowIndicator, Form)] = [
            (.here, .icon), (.subtasks, .icon), (.links, .icon), (.comments, .icon),
            (.here, .hidden), (.subtasks, .hidden), (.links, .hidden), (.comments, .hidden),
        ]
        for (indicator, next) in order where form[indicator] != nil && form[indicator] != next {
            if indicator == .comments, next == .hidden, unreadComments { continue }
            form[indicator] = next
            steps.append(form)
        }
        return steps
    }

    public static func steps(_ row: TaskRowContent, here: Bool) -> [[RowIndicator: Form]] {
        steps(RowIndicator.shown(row, here: here), unreadComments: row.unreadComments > 0)
    }
}
