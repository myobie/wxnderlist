import Foundation
import GRDB

/// Group by: the list menu's Group By and the round button at the right end of a list's pills (`GroupPill`), and the sections it makes,
/// drawn like the smart lists grouped by list (a heading, then its rows). One rule for every
/// client: `fixtures/grouping.json`, which the web's `Wx.Grouping` passes too.
///
///   * ungrouped ("none"): no headings (the list as it is).
///   * list: by list, lists in sidebar order (smart lists only).
///   * tag: under every tag a to-do has (as written; the to-do in each of their sections),
///     tags A to Z, then "No tag".
///   * date: Overdue, Today, Tomorrow, Later, No date (the smart lists' days, on the person's day).
///   * added ("Date added"): by the day it was made, newest first, the Finder way: Today,
///     Yesterday, Previous 7 days, Previous 30 days, each earlier month of this year by name,
///     then earlier years (on the person's day).
///   * completed ("Date completed", the Completed smart list only): by the day it was completed,
///     with Date added's sections.
///   * starred: Starred, then "Not starred" (not in the Starred smart list, where all are).
///   * person: by who it's assigned to (people and agents, by name), then "Unassigned".
///   * agent: to-dos assigned to agents, by agent, then "No agent".
///   * status ("Agent status"): agents' to-dos by where the agent is with them (Working,
///     Queued, Quiet), then "No agent" for the rest. The Agents smart list's standard.
///
/// Within a section the rows keep their order; sections with nothing in them aren't shown.
/// The choice is saved for you alone, on all your devices, per list (`ListPreferenceRecord.groupBy`)
/// and smart list (its `group_by.*` setting): `Store.chosenGrouping`, `SyncEngine.setGrouping`.
public enum Grouping: String, CaseIterable, Sendable {
    /// Not grouped ("none" in fixtures and on the web; not `.none`, which Optional has too).
    case ungrouped = "none"
    case list, tag, date, added, completed, starred, person, agent, status

    /// The menu's word.
    public var label: String {
        switch self {
        case .ungrouped: "None"
        case .list: "List"
        case .tag: "Tag"
        case .date: "Date"
        case .added: "Date added"
        case .completed: "Date completed"
        case .starred: "Starred"
        case .person: "Person"
        case .agent: "Agent"
        case .status: "Agent status"
        }
    }

    /// Where the pill is: a list (nil) or a smart list.
    public static func choices(smart: Store.SmartList?) -> [Grouping] {
        switch smart {
        case nil: [.ungrouped, .tag, .date, .added, .starred, .person, .agent, .status]
        case .agents?: [.status, .agent, .list, .date, .added, .starred, .person, .tag, .ungrouped]
        case .completed?: [.ungrouped, .completed, .list, .tag, .starred, .person, .agent]
        case .starred?: [.ungrouped, .list, .tag, .date, .added, .person, .agent, .status]
        default: [.ungrouped, .list, .tag, .date, .added, .starred, .person, .agent, .status]
        }
    }

    /// What a view groups by until something else is picked: Starred, All and Assigned by
    /// list (as they always have), Agents by status, Today by date while something in it is
    /// overdue (`overdue`: Overdue is then its first section), the rest not at all.
    public static func standard(smart: Store.SmartList?, overdue: Bool = false) -> Grouping {
        switch smart {
        case .starred?, .all?, .assigned?: .list
        case .agents?: .status
        case .today?: overdue ? .date : .ungrouped
        default: .ungrouped
        }
    }

    /// What's applied: the one picked if the view offers it, else the view's standard.
    public static func applied(_ chosen: Grouping?, smart: Store.SmartList?, overdue: Bool = false) -> Grouping {
        if let chosen, choices(smart: smart).contains(chosen) { return chosen }
        return standard(smart: smart, overdue: overdue)
    }

    /// Whether any open to-do was due before `today` (for Today's `standard`).
    public static func overdue(_ tasks: [TaskRecord], today: String = Store.localDate()) -> Bool {
        tasks.contains { !$0.completed && ($0.dueDate.map { $0 < today } ?? false) }
    }

    /// Which rows show a selection of to-dos (`ids`) when one to-do can be in two sections
    /// (`rows`: each row's to-do id and its own key, nil for headings and the like). The rows
    /// picked (`picked`, by key) that still show a selected to-do stay selected; a selected
    /// to-do with none of its rows picked shows in its first row. One row per pick, so the
    /// arrow keys go on from the row you're on, not from the to-do's other row.
    public static func selectedRows(_ ids: [String], rows: [(id: String, key: String)?], picked: Set<String>) -> [Int] {
        let wanted = Set(ids)
        var shown = Set<String>()
        var result: [Int] = []
        for (i, row) in rows.enumerated() {
            guard let row, wanted.contains(row.id), picked.contains(row.key) else { continue }
            result.append(i)
            shown.insert(row.id)
        }
        for id in ids where !shown.contains(id) {
            if let i = rows.firstIndex(where: { $0?.id == id }) { result.append(i); shown.insert(id) }
        }
        return result.sorted()
    }

    static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    /// Where the sections by a day gone by begin, worked out once for all the rows.
    struct Recent {
        let today, yesterday, week, month: String
        init(_ today: String) {
            self.today = today
            yesterday = Store.day(today, adding: -1)
            week = Store.day(today, adding: -7)
            month = Store.day(today, adding: -30)
        }
    }

    /// A to-do's section by the day it was added, or completed (`prefix`: its sections' ids): Today
    /// (or later, a clock ahead), Yesterday, Previous 7 days (2 to 7 days ago), Previous 30 days
    /// (8 to 30), a month of this year, an earlier year.
    static func past(_ day: String?, _ prefix: String, _ recent: Recent) -> (id: String, title: String, order: [String]) {
        guard let day, day.count >= 10 else { return (prefix + ":none", "No date", ["6"]) }
        if day >= recent.today { return (prefix + ":today", "Today", ["0"]) }
        if day >= recent.yesterday { return (prefix + ":yesterday", "Yesterday", ["1"]) }
        if day >= recent.week { return (prefix + ":7", "Previous 7 days", ["2"]) }
        if day >= recent.month { return (prefix + ":30", "Previous 30 days", ["3"]) }
        let year = String(day.prefix(4)), month = String(day.dropFirst(5).prefix(2))
        if year == recent.today.prefix(4), let m = Int(month), (1...12).contains(m) {
            return ("\(prefix):\(year)-\(month)", months[m - 1], ["4", String(format: "%02d", 12 - m)])
        }
        return ("\(prefix):\(year)", year, ["5", String(format: "%04d", 9999 - (Int(year) ?? 0))])
    }

    /// What grouping needs to know of a row.
    public struct Item: Equatable, Sendable {
        public var id: String
        public var title: String
        public var listID: String
        public var listTitle: String
        /// The list's place in the sidebar (sections by list follow it).
        public var listRank: Int
        public var dueDate: String?
        /// The day it was made (YYYY-MM-DD, on the person's day), for grouping by date added.
        public var addedDay: String?
        /// The day it was completed (the same), for grouping by date completed.
        public var completedDay: String?
        public var starred: Bool
        public var assigneeID: String?
        /// The assignee's name ("Sam", "Claude"; a heading draws whose agent it is after it: `member(ofSection:)`).
        public var assigneeName: String?
        public var assigneeIsAgent: Bool
        /// An agent's to-do: "working", "queued" or "quiet" (AgentsList.section).
        public var agentStatus: String?

        public init(id: String, title: String, listID: String = "", listTitle: String = "", listRank: Int = 0, dueDate: String? = nil, addedDay: String? = nil, completedDay: String? = nil, starred: Bool = false,
                    assigneeID: String? = nil, assigneeName: String? = nil, assigneeIsAgent: Bool = false, agentStatus: String? = nil) {
            self.id = id; self.title = title; self.listID = listID; self.listTitle = listTitle; self.listRank = listRank
            self.dueDate = dueDate; self.addedDay = addedDay; self.completedDay = completedDay; self.starred = starred; self.assigneeID = assigneeID; self.assigneeName = assigneeName
            self.assigneeIsAgent = assigneeIsAgent; self.agentStatus = agentStatus
        }
    }

    /// Whose to-dos a section is, by person or by agent (its heading draws whose agent it is
    /// after the name, dimmer: MemberName); nil for any other section.
    public static func member(ofSection id: String) -> String? {
        for prefix in ["person:", "agent:"] where id.hasPrefix(prefix) { return String(id.dropFirst(prefix.count)) }
        return nil
    }

    /// A section: its heading and its rows' ids, in order.
    public struct Section: Equatable, Sendable {
        public var id: String
        public var title: String
        public var ids: [String]
    }

    /// The sections, or nil for none (the rows as they are, no headings). By tag, a to-do with
    /// two tags is in both sections: an id is unique within a section, not across them.
    public func sections(_ items: [Item], today: String) -> [Section]? {
        if self == .ungrouped { return nil }
        // Each row's section: (id, heading, order). Order sorts sections; rows keep theirs.
        typealias Key = (id: String, title: String, order: [String])
        let tomorrow = Store.dayAfter(today), recent = Recent(today)
        func keys(_ item: Item) -> [Key] {
            guard self == .tag else { return [key(item)] }
            var seen = Set<String>()
            let tags = QuickAdd.hashtags(in: item.title).filter { seen.insert($0).inserted }
            if tags.isEmpty { return [("tag", "No tag", ["1"])] }
            return tags.map { ("tag:\($0)", "#\($0)", ["0", $0]) }
        }
        func key(_ item: Item) -> Key {
            switch self {
            case .ungrouped:
                return ("all", "", [])
            case .list:
                return ("list:\(item.listID)", item.listTitle, [String(format: "%08d", item.listRank)])
            case .tag:
                return keys(item)[0]
            case .date:
                guard let due = item.dueDate else { return ("date:none", "No date", ["4"]) }
                if due < today { return ("date:overdue", "Overdue", ["0"]) }
                if due == today { return ("date:today", "Today", ["1"]) }
                if due == tomorrow { return ("date:tomorrow", "Tomorrow", ["2"]) }
                return ("date:later", "Later", ["3"])
            case .added:
                return Grouping.past(item.addedDay, "added", recent)
            case .completed:
                return Grouping.past(item.completedDay, "completed", recent)
            case .starred:
                return item.starred ? ("starred:yes", "Starred", ["0"]) : ("starred:no", "Not starred", ["1"])
            case .person:
                guard let who = item.assigneeID else { return ("person", "Unassigned", ["1"]) }
                let name = item.assigneeName ?? ""
                return ("person:\(who)", name, ["0", name.lowercased(), who])
            case .agent:
                guard item.assigneeIsAgent, let who = item.assigneeID else { return ("agent", "No agent", ["1"]) }
                let name = item.assigneeName ?? ""
                return ("agent:\(who)", name, ["0", name.lowercased(), who])
            case .status:
                switch item.agentStatus {
                case "working": return ("status:working", "Working", ["0"])
                case "queued": return ("status:queued", "Queued", ["1"])
                case "quiet": return ("status:quiet", "Quiet", ["2"])
                default: return ("status", "No agent", ["3"])
                }
            }
        }
        var sections: [Section] = []
        var orders: [String: [String]] = [:]
        var index: [String: Int] = [:]
        for item in items {
          for k in keys(item) {
            if let i = index[k.id] {
                sections[i].ids.append(item.id)
            } else {
                index[k.id] = sections.count
                orders[k.id] = k.order
                sections.append(Section(id: k.id, title: k.title, ids: [item.id]))
            }
          }
        }
        // Sorted by their order, then by where each first appears (a stable sort).
        return sections.enumerated().sorted { a, b in
            let x = orders[a.element.id] ?? [], y = orders[b.element.id] ?? []
            return x != y ? x.lexicographicallyPrecedes(y) : a.offset < b.offset
        }.map(\.element)
    }
}

extension Store {
    /// What grouping needs to know of each to-do (its list's name and place, who it's assigned to).
    /// `by`: what they're grouped by. Only that reads an agent's to-dos' status (Working, Queued,
    /// Quiet) and the days they were added or completed: Completed can hold thousands.
    public func groupingItems(_ tasks: [TaskRecord], by grouping: Grouping, now: Date = Date()) throws -> [Grouping.Item] {
        let lists = try self.lists()
        let rank = Dictionary(lists.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let titles = Dictionary(lists.map { ($0.id, $0.displayName) }, uniquingKeysWith: { a, _ in a })
        var people: [String: (name: String, agent: Bool)] = [:]
        func who(_ id: String) -> (name: String, agent: Bool) {
            if let known = people[id] { return known }
            let user = (try? fetch(UserRecord.self, id: id)) ?? nil
            let found = (name: user.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) } ?? "", agent: user?.isAgent == true)
            people[id] = found
            return found
        }
        var days = Store.LocalDays()
        return try tasks.map { t in
            let assignee = t.assigneeID.map(who)
            let status: String? = grouping == .status && assignee?.agent == true
                ? try agentStatus(for: t, now: now).map { AgentsList.section($0, lastActivity: try agentLastActivity(t), now: now) }
                : nil
            return Grouping.Item(id: t.id, title: t.title, listID: t.listID, listTitle: titles[t.listID] ?? "", listRank: rank[t.listID] ?? Int.max / 2,
                                 dueDate: t.dueDate, addedDay: grouping == .added ? days.added(t) : nil,
                                 completedDay: grouping == .completed ? days.completed(t, now: now) : nil, starred: t.starred, assigneeID: t.assigneeID, assigneeName: assignee?.name, assigneeIsAgent: assignee?.agent ?? false,
                                 agentStatus: status)
        }
    }

    /// The day a to-do was made, on the person's day: when the server made it, or (not synced yet)
    /// the time in its id (UUIDv7).
    public static func addedDay(_ task: TaskRecord) -> String? {
        var days = LocalDays()
        return days.added(task)
    }

    /// The person's days of many times (`localDate`), quick when times of one day come together, as in Completed.
    struct LocalDays {
        private var last: (interval: DateInterval, start: String, end: String, day: String)?

        mutating func day(of time: Date) -> String {
            if let last, last.interval.start <= time, time < last.interval.end { return last.day }
            let day = Store.localDate(time)
            last = Calendar.current.dateInterval(of: .day, for: time).map { ($0, Self.second($0.start), Self.second($0.end), day) }
            return day
        }

        /// The day of a time as the server writes it (UTC: "2026-12-29T09:41:00.123456Z"). Those sort as
        /// their times do, so one in the day read last isn't parsed: parsing is most of the work.
        mutating func day(of time: String) -> String? {
            let second = time.prefix(19)
            if let last, time.utf8.last == UInt8(ascii: "Z"), last.start <= second, second < last.end { return last.day }
            return Store.parseServerTime(time).map { day(of: $0) }
        }

        /// The day a to-do was made (`addedDay`).
        mutating func added(_ task: TaskRecord) -> String? {
            task.createdAt.flatMap { day(of: $0) } ?? UUIDv7.date(of: task.id).map { day(of: $0) }
        }

        /// The day a to-do was completed. One just ticked, with no time from the server yet, was
        /// completed today (`newestCompletedFirst` puts it first too).
        mutating func completed(_ task: TaskRecord, now: Date) -> String {
            task.completedAt.flatMap { day(of: $0) } ?? day(of: now)
        }

        /// To the second, in UTC, as the server writes it, without the Z.
        private static func second(_ time: Date) -> String {
            String(time.formatted(.iso8601).prefix(19))
        }
    }

    /// `day` (YYYY-MM-DD) moved by `days`, by the calendar: 2027-01-01 - 1 → 2026-12-31.
    public static func day(_ day: String, adding days: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              let moved = calendar.date(byAdding: .day, value: days, to: date) else { return day }
        let c = calendar.dateComponents([.year, .month, .day], from: moved)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// The last time the agent assigned a to-do did anything on it (a comment, link or subtask
    /// of its own), or when it was assigned if it's done nothing since: what Quiet goes by.
    public func agentLastActivity(_ task: TaskRecord) throws -> Date? {
        guard let agent = task.assigneeID else { return nil }
        let assigned = task.assignedAt.flatMap(Store.parseServerTime)
        let ids = try comments(forTask: task.id).filter { $0.authorID == agent }.map(\.id)
            + links(forTask: task.id).filter { $0.createdByID == agent }.map(\.id)
            + subtasks(forTask: task.id).filter { $0.createdByID == agent }.map(\.id)
        return (ids.compactMap(UUIDv7.date(of:)) + [assigned].compactMap { $0 }).max()
    }

    /// The to-dos in their sections (Grouping.sections), or nil for none.
    public func sections(_ tasks: [TaskRecord], by grouping: Grouping, today: String = Store.localDate()) throws -> [(id: String, title: String, tasks: [TaskRecord])]? {
        guard let sections = grouping.sections(try groupingItems(tasks, by: grouping), today: today) else { return nil }
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return sections.map { s in (s.id, s.title, s.ids.compactMap { byID[$0] }) }
    }
}

/// The Agents smart list: open to-dos assigned to agents, yours (agents you made) or
/// everyone's (every agent on lists you share), grouped by where each agent is with them.
public enum AgentsList {
    /// Mine (my agents' to-dos) or everyone's (any agent's on my lists): the switcher.
    public enum Scope: String, CaseIterable, Sendable {
        case mine, everyone

        public var label: String { self == .mine ? "My agents" : "Everyone's" }
    }

    /// Working with nothing from the agent for this long: Quiet.
    public static let quietAfter: TimeInterval = 24 * 60 * 60

    /// An agent's to-do's section: queued (it hasn't started), working, or quiet (working,
    /// but nothing from the agent on it for a day: its last comment, link or subtask, or
    /// when it was assigned if there's none since).
    public static func section(_ status: AgentWorkStatus, lastActivity: Date?, now: Date = Date()) -> String {
        switch status {
        case .queued: return "queued"
        case .working:
            guard let lastActivity else { return "working" }
            return now.timeIntervalSince(lastActivity) >= quietAfter ? "quiet" : "working"
        }
    }
}

/// A view of rows: a list or a smart list, which keeps what you group it by, or a search, always by list.
public enum GroupedView: Hashable, Sendable {
    case list(String)
    case smart(Store.SmartList)
    /// A search: a saved one's id, or "new".
    case search(String)

    /// The smart list, for `Grouping`'s choices (nil: a list).
    public var smart: Store.SmartList? { if case .smart(let kind) = self { kind } else { nil } }

    /// What it's grouped by, whatever is picked elsewhere (nil: what you pick).
    public var fixed: Grouping? { if case .search = self { .list } else { nil } }

    static func settingKey(_ kind: Store.SmartList) -> String { "group_by." + kind.rawValue }
}

extension Store {
    /// What I picked to group a view by, or nil: nothing yet, or a value this version doesn't know.
    /// `Grouping.applied` says what that shows.
    public func chosenGrouping(_ view: GroupedView) throws -> Grouping? {
        let raw: String? = switch view {
        case .list(let id): try preference(forList: id)?.groupBy
        case .smart(let kind): try storedSetting(GroupedView.settingKey(kind))
        case .search: nil
        }
        return raw.flatMap(Grouping.init(rawValue:))
    }

    static func registerGroupByMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v29 list group by") { db in
            try db.alter(table: "list_preferences") { t in t.add(column: "group_by", .text) }
            // Another device may have grouped a list already, and this one stored the row without it at
            // the same revision. Unconfirm the rows (and what a waiting change merges from), the
            // fingerprint and the root, so the next walk fetches them.
            try db.execute(sql: "UPDATE list_preferences SET revision = -1 WHERE revision > 0")
            try db.execute(sql: "UPDATE bases SET json = json_set(json, '$.revision', -1) WHERE entity_type = 'list_preference'")
            try db.execute(sql: "DELETE FROM meta WHERE key = ?", arguments: [SyncEngine.personalKey])
            try db.execute(sql: "UPDATE roots SET revision = -1")
        }
    }
}

/// The Group by button, round, pinned at the right end of the filter pills' row (Mac, iPhone). It's there
/// only with the row (a list with something to filter, or Agents' switcher) and only where the
/// view has choices; with no row, Group By is in the ⋯ alone. Its menu is the ⋯'s Group By:
/// the same choices, the same pick (`Grouping.applied`).
public struct GroupPill: Equatable, Sendable {
    /// What the view groups by now.
    public let applied: Grouping
    /// Its menu's choices, in order (`Grouping.choices`).
    public let choices: [Grouping]

    /// Its icon.
    public static let symbol = "slider.horizontal.2"
    /// On (`groupFill` and `groupText`) while it groups.
    public var on: Bool { applied != .ungrouped }
    /// For VoiceOver and its tooltip: "Group by", or "Grouped by date".
    public var accessibilityLabel: String { on ? "Grouped by \(applied.label.lowercased())" : "Group by" }

    /// The pill for a view, or nil for none: no pill row, or nothing to group by.
    public static func make(pillRow: Bool, smart: Store.SmartList?, chosen: Grouping?, overdue: Bool = false) -> GroupPill? {
        let choices = Grouping.choices(smart: smart)
        guard pillRow, !choices.isEmpty else { return nil }
        return GroupPill(applied: Grouping.applied(chosen, smart: smart, overdue: overdue), choices: choices)
    }
}

/// Sections folded shut, as Completed folds: a heading's arrow hides its rows and shows them again.
/// This device's choice, not synced (as Completed's), kept per view and grouping: folding "Home" by
/// tag in one list leaves the same heading open elsewhere. `keys` is what a device stores.
public struct SectionFolds: Equatable, Sendable {
    public var keys: Set<String>

    public init(keys: Set<String> = []) { self.keys = keys }

    /// A section's key in a view grouped some way.
    public static func key(_ view: GroupedView, _ grouping: Grouping, section: String) -> String {
        let place = switch view {
        case .list(let id): "list:" + id
        case .smart(let kind): "smart:" + kind.rawValue
        case .search(let id): "search:" + id
        }
        return place + "|" + grouping.rawValue + "|" + section
    }

    public func folded(_ view: GroupedView, _ grouping: Grouping, section: String) -> Bool {
        keys.contains(Self.key(view, grouping, section: section))
    }

    /// Folds it if it's open, opens it if it's folded.
    public mutating func toggle(_ view: GroupedView, _ grouping: Grouping, section: String) {
        let key = Self.key(view, grouping, section: section)
        if keys.remove(key) == nil { keys.insert(key) }
    }
}
