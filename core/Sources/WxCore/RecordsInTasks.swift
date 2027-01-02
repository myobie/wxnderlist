import Foundation
import GRDB

/// A key/value preference, synced across the user's devices.
public struct SettingRecord: SyncRecord {
    public static let entityType = EntityType.setting
    public static let databaseTableName = "settings"
    public static let editableFields = ["value"]
    public var id: String
    public var revision: Int
    public var userID: String
    public var key: String
    public var value: String

    enum CodingKeys: String, CodingKey {
        case id, revision, key, value
        case userID = "user_id"
    }
}

public struct ChecklistItem: Codable, Sendable, Equatable {
    public var text: String
    public var checked: Bool
    public init(text: String, checked: Bool) {
        self.text = text
        self.checked = checked
    }
}

/// A note on a to-do. `body` is an Automerge document holding Markdown-style
/// text; the other fields are projections the saving client computes.
public struct NoteRecord: SyncRecord {
    public static let entityType = EntityType.note
    public static let databaseTableName = "notes"
    public static let editableFields = ["body", "plain_text", "checklist", "checklist_total", "checklist_done"]
    public var id: String
    public var revision: Int
    /// When the server made it and last changed it (its clock, ISO 8601; never edited here).
    /// Nil until the server has answered, and on rows saved before v20.
    public var createdAt: String? = nil
    public var updatedAt: String? = nil
    public var taskID: String
    public var listID: String
    public var body: Data
    public var plainText: String
    public var checklist: [ChecklistItem]
    public var checklistTotal: Int
    public var checklistDone: Int
    public var createdByID: String?

    enum CodingKeys: String, CodingKey {
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case id, revision, body, checklist
        case taskID = "task_id"
        case listID = "list_id"
        case plainText = "plain_text"
        case checklistTotal = "checklist_total"
        case checklistDone = "checklist_done"
        case createdByID = "created_by_id"
    }
}

public struct CommentRecord: SyncRecord {
    public static let entityType = EntityType.comment
    public static let databaseTableName = "comments"
    public static let editableFields = ["text"]
    public var id: String
    public var revision: Int
    /// When the server made it and last changed it (its clock, ISO 8601; never edited here).
    /// Nil until the server has answered, and on rows saved before v20.
    public var createdAt: String? = nil
    public var updatedAt: String? = nil
    public var taskID: String
    public var listID: String
    public var createdVia: String? = nil
    public var authorID: String
    public var text: String
    public var editedAt: String?

    enum CodingKeys: String, CodingKey {
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case id, revision, text
        case taskID = "task_id"
        case listID = "list_id"
        case createdVia = "created_via"
        case authorID = "author_id"
        case editedAt = "edited_at"
    }
}

/// A message in a list's chat. It belongs to the list itself, not to a to-do (ListChat.swift).
public struct MessageRecord: SyncRecord {
    public static let entityType = EntityType.message
    public static let databaseTableName = "messages"
    public static let editableFields = ["text"]
    public var id: String
    public var revision: Int
    /// When the server made it and last changed it (its clock, ISO 8601; never edited here).
    /// Nil until the server has answered.
    public var createdAt: String? = nil
    public var updatedAt: String? = nil
    public var listID: String
    public var createdVia: String? = nil
    public var authorID: String
    public var text: String
    public var editedAt: String? = nil
    /// The agents that have picked it up, and when (`ChatWork`). The server's.
    public var pickedUp: [String: String]? = nil
    /// On an agent's message: the one it answers.
    public var answersID: String? = nil

    enum CodingKeys: String, CodingKey {
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case id, revision, text
        case listID = "list_id"
        case createdVia = "created_via"
        case authorID = "author_id"
        case editedAt = "edited_at"
        case pickedUp = "picked_up"
        case answersID = "answers_id"
    }
}

/// A file attached to a to-do. Bytes live in object storage; `state` is
/// `pending` until the upload is confirmed, then `ready`.
public struct FileRecord: SyncRecord {
    public static let entityType = EntityType.file
    public static let databaseTableName = "files"
    public static let editableFields = ["name", "state"]
    public var id: String
    public var revision: Int
    /// When the server made it and last changed it (its clock, ISO 8601; never edited here).
    /// Nil until the server has answered, and on rows saved before v20.
    public var createdAt: String? = nil
    public var updatedAt: String? = nil
    public var taskID: String
    public var listID: String
    public var uploaderID: String
    public var name: String
    public var contentType: String
    public var byteSize: Int
    public var state: String

    enum CodingKeys: String, CodingKey {
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case id, revision, name, state
        case taskID = "task_id"
        case listID = "list_id"
        case uploaderID = "uploader_id"
        case contentType = "content_type"
        case byteSize = "byte_size"
    }
}

/// One person's reminder for one to-do (private to them). `remindAt` is when
/// it fires. `mode` says what it means (`ReminderRule`): "relative" is
/// `dayOffset` calendar days from the to-do's due date at `localTime` ("HH:MM")
/// in `timeZone`, so it follows the due date and is carried to a repeat's next
/// to-do (the server moves and carries it, whoever changes the to-do);
/// "fixed" is the instant itself. Rows from older servers are fixed.
public struct ReminderRecord: SyncRecord {
    public static let entityType = EntityType.reminder
    public static let databaseTableName = "reminders"
    public static let editableFields = ["remind_at", "mode", "day_offset", "local_time", "time_zone", "snoozed_until"]
    public var id: String
    public var revision: Int
    public var userID: String
    public var taskID: String
    /// ISO 8601, UTC.
    public var remindAt: String
    public var mode: String?
    public var dayOffset: Int?
    public var localTime: String?
    public var timeZone: String?
    /// When it rings again, put off from its notification (ISO 8601, UTC; `Snooze`). Over once its own time is later.
    public var snoozedUntil: String?

    public init(id: String, revision: Int, userID: String, taskID: String, remindAt: String,
                mode: String? = "fixed", dayOffset: Int? = nil, localTime: String? = nil, timeZone: String? = nil) {
        self.id = id
        self.revision = revision
        self.userID = userID
        self.taskID = taskID
        self.remindAt = remindAt
        self.mode = mode
        self.dayOffset = dayOffset
        self.localTime = localTime
        self.timeZone = timeZone
    }

    public var isRelative: Bool { mode == "relative" && dayOffset != nil && localTime != nil }

    enum CodingKeys: String, CodingKey {
        case id, revision, mode
        case userID = "user_id"
        case taskID = "task_id"
        case remindAt = "remind_at"
        case dayOffset = "day_offset"
        case localTime = "local_time"
        case timeZone = "time_zone"
        case snoozedUntil = "snoozed_until"
    }

    static func registerRuleMigration(_ migrator: inout DatabaseMigrator) {
        // After main's v24 and v25. Test builds of this branch ran it as "v24 reminder rules", so
        // their columns may be there already.
        migrator.registerMigration("v26 reminder rules") { db in
            let have = Set(try db.columns(in: "reminders").map(\.name))
            let missing = [("mode", Database.ColumnType.text), ("day_offset", .integer), ("local_time", .text), ("time_zone", .text)]
                .filter { !have.contains($0.0) }
            guard !missing.isEmpty else { return }
            try db.alter(table: "reminders") { t in
                for (name, type) in missing { t.add(column: name, type) }
            }
        }
    }
}

/// How far one person has read a to-do's comments.
public struct ReadMarkerRecord: SyncRecord {
    public static let entityType = EntityType.readMarker
    public static let databaseTableName = "read_markers"
    public static let editableFields = ["read_through_id"]
    public var id: String
    public var revision: Int
    public var userID: String
    public var taskID: String
    public var readThroughID: String

    enum CodingKeys: String, CodingKey {
        case id, revision
        case userID = "user_id"
        case taskID = "task_id"
        case readThroughID = "read_through_id"
    }
}

extension Store {
    static func registerPhase2Migrations(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v4 phase 2 entities") { db in
            try db.create(table: "settings") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("user_id", .text).notNull()
                t.column("key", .text).notNull()
                t.column("value", .text).notNull()
            }
            try db.create(table: "notes") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("task_id", .text).notNull().indexed()
                t.column("list_id", .text).notNull().indexed()
                t.column("body", .blob).notNull()
                t.column("plain_text", .text).notNull()
                t.column("checklist", .text).notNull()
                t.column("checklist_total", .integer).notNull()
                t.column("checklist_done", .integer).notNull()
                t.column("created_by_id", .text)
            }
            try db.create(table: "comments") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("task_id", .text).notNull().indexed()
                t.column("list_id", .text).notNull().indexed()
                t.column("author_id", .text).notNull()
                t.column("text", .text).notNull()
                t.column("edited_at", .text)
            }
            try db.create(table: "files") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("task_id", .text).notNull().indexed()
                t.column("list_id", .text).notNull().indexed()
                t.column("uploader_id", .text).notNull()
                t.column("name", .text).notNull()
                t.column("content_type", .text).notNull()
                t.column("byte_size", .integer).notNull()
                t.column("state", .text).notNull()
            }
            try db.create(table: "reminders") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("user_id", .text).notNull()
                t.column("task_id", .text).notNull().indexed()
                t.column("remind_at", .text).notNull()
            }
            try db.create(table: "read_markers") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("user_id", .text).notNull()
                t.column("task_id", .text).notNull().indexed()
                t.column("read_through_id", .text).notNull()
            }
            // Local only: files waiting to be uploaded, and where their bytes are.
            try db.create(table: "file_uploads") { t in
                t.primaryKey("file_id", .text)
                t.column("local_path", .text).notNull()
            }
        }
    }

    // MARK: Settings

    /// Defaults for every known setting.
    public static let settingDefaults: [String: String] = [
        "smart_list.assigned": "auto", "smart_list.starred": "auto", "smart_list.today": "show",
        "smart_list.tomorrow": "auto", "smart_list.agents": "auto", "smart_list.all": "hide", "smart_list.completed": "hide",
        "smart_list.trash": "auto",
        "new_todo_position": "top", "smart_dates": "true", "sounds": "true", "background": "default",
        "theme": Theme.defaultName, "appearance": "system", "font": "theme",
        // No app badge unless you ask for one (or use the widget).
        "badge": "off", "activity_read_at": "", "email_notifications": "true",
        "notify_reminders": "true", "notify_comments": "true", "notify_activity": "true",
        "start_week": "monday",
        // Unknown until an app writes the device's zone (`SyncEngine.adoptTimeZone`).
        "time_zone": "",
        // The languages dates are read in besides English, like "de,fr" (`SyncEngine.adoptLanguages`).
        "languages": "",
        // Each smart list's own default (`Grouping.standard`) until something is picked.
        "group_by.today": "auto", "group_by.tomorrow": "auto", "group_by.starred": "auto", "group_by.assigned": "auto",
        "group_by.all": "auto", "group_by.agents": "auto", "group_by.completed": "auto",
        // What each smart list looks for: its own (`ItemQuery.standard`) until it's changed.
        "smart_query.today": "auto", "smart_query.tomorrow": "auto", "smart_query.starred": "auto", "smart_query.assigned": "auto",
        "smart_query.all": "auto", "smart_query.completed": "auto", "smart_query.agents": "auto",
    ]

    /// A setting there is: one with a default, or a saved search (one row each).
    static func knownSetting(_ key: String) -> Bool { settingDefaults[key] != nil || key.hasPrefix(SavedSearch.prefix) }

    public func setting(_ key: String) throws -> String {
        try storedSetting(key) ?? Self.settingDefaults[key] ?? ""
    }

    /// The setting as stored, or nil when it was never set.
    public func storedSetting(_ key: String) throws -> String? {
        guard let me = try currentUserID() else { return nil }
        return try read { db in
            try SettingRecord.filter(Column("user_id") == me && Column("key") == key).fetchOne(db)
        }?.value
    }

    public func settings() throws -> [String: String] {
        var all = Self.settingDefaults
        for s in try fetchAll(SettingRecord.self) { all[s.key] = s.value }
        return all
    }

    // MARK: Smart lists

    public enum SmartList: String, CaseIterable, Sendable {
        case assigned, starred, today, tomorrow, agents, all, completed

        public var title: String {
            switch self {
            case .assigned: "Assigned to me"
            case .starred: "Starred"
            case .today: "Today"
            case .tomorrow: "Tomorrow"
            case .agents: "Agents"
            case .all: "All"
            case .completed: "Completed"
            }
        }

        /// Its SF Symbol, in the sidebar and in Settings ▸ Lists.
        public var symbol: String {
            switch self {
            case .assigned: "person"
            case .starred: "star"
            case .today: "calendar"
            case .tomorrow: "calendar.day.timeline.right"
            case .agents: "hexagon"
            case .all: "tray.full"
            case .completed: "checkmark.circle"
            }
        }

        /// The due date a to-do added to (or dropped on) this smart list gets, so it
        /// lands in it: today in Today, tomorrow in Tomorrow; nil in the others.
        public func dueDate(today: String = Store.localDate()) -> String? {
            switch self {
            case .today: today
            case .tomorrow: Store.dayAfter(today)
            default: nil
            }
        }
    }

    /// Whether a to-do belongs in Today or Tomorrow on the person's day `today`
    /// (YYYY-MM-DD): Today holds open to-dos due today or before (overdue),
    /// Tomorrow open ones due the day after, and nothing overdue. Days compare
    /// as text. The server's `Wx.Web` asks the same (fixtures/smart_days.json).
    public static func holds(_ kind: SmartList, dueDate: String?, completed: Bool, today: String) -> Bool {
        guard !completed, let due = dueDate else { return false }
        switch kind {
        case .today: return due <= today
        case .tomorrow: return due == dayAfter(today)
        default: return false
        }
    }

    /// The day after `day` (YYYY-MM-DD), by the calendar: 2026-12-31 → 2027-01-01.
    public static func dayAfter(_ day: String) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              let next = calendar.date(byAdding: .day, value: 1, to: date) else { return day }
        let c = calendar.dateComponents([.year, .month, .day], from: next)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// Today as YYYY-MM-DD in the local time zone (due dates are dates, not times).
    public static func localDate(_ date: Date = Date(), addingDays days: Int = 0) -> String {
        let d = Calendar.current.date(byAdding: .day, value: days, to: date) ?? date
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// Completed to-dos newest first, as every client (and the web) shows them.
    /// One completed here a moment ago may have no time yet (the server sets the
    /// real one): it's the newest, so it goes first, and stays there when the
    /// server's time arrives.
    public static func newestCompletedFirst(_ tasks: [TaskRecord]) -> [TaskRecord] {
        tasks.sorted { a, b in
            switch (a.completedAt, b.completedAt) {
            case (nil, nil): a.id > b.id
            case (nil, _): true
            case (_, nil): false
            case let (x?, y?): x != y ? x > y : a.id > b.id
            }
        }
    }

    /// To-dos in a smart list, across every list I can open, in sidebar order.
    /// `query`: as it would be with this one, before it's kept.
    public func smartList(_ kind: SmartList, query: ItemQuery? = nil, today: String = Store.localDate()) throws -> [TaskRecord] {
        try smartLists([kind], trying: query.map { [kind: $0] } ?? [:], today: today)[kind] ?? []
    }

    /// Several smart lists' to-dos, from one read of the to-dos.
    public func smartLists(_ kinds: [SmartList], trying: [SmartList: ItemQuery] = [:], today: String = Store.localDate()) throws -> [SmartList: [TaskRecord]] {
        var result: [SmartList: [TaskRecord]] = [:]
        if kinds.contains(.agents) { result[.agents] = try agentsList(.mine, query: trying[.agents]) }
        let others = kinds.filter { $0 != .agents }
        guard !others.isEmpty else { return result }
        let me = try currentUserID() ?? ""
        let readable = try lists()
        let order = Dictionary(readable.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        // The ones you changed. (The rest keep the plain rules below.)
        let queries = try Dictionary(uniqueKeysWithValues: others.map { ($0, try trying[$0] ?? query($0)) }).filter { $0.value != .standard($0.key) }
        let openOnly = !others.contains(.completed) && !queries.values.contains { $0.pills.contains(.completed) }
        let tasks = try read { db in
            let all = TaskRecord.filter(order.keys.contains(Column("list_id")))
            return try (openOnly ? all.filter(Column("completed") == false) : all).fetchAll(db)
        }
        for kind in others {
            let picked: [TaskRecord] =
                if let query = queries[kind] { try found(by: query, among: tasks, today: today) } else { switch kind {
                case .assigned: tasks.filter { !$0.completed && $0.assigneeID == me }
                case .starred: tasks.filter { !$0.completed && $0.starred }
                case .today, .tomorrow: tasks.filter { Self.holds(kind, dueDate: $0.dueDate, completed: $0.completed, today: today) }
                case .all: tasks.filter { !$0.completed }
                case .completed: tasks.filter(\.completed)
                case .agents: []
                } }
            result[kind] = switch kind {
            case .completed:
                Self.newestCompletedFirst(picked)
            case .today, .tomorrow:
                // By position alone, across lists: a drag here sets the position (moving it in its list too).
                picked.sorted { ($0.position, $0.id) < ($1.position, $1.id) }
            default:
                picked.sorted { (order[$0.listID] ?? 0, $0.position, $0.id) < (order[$1.listID] ?? 0, $1.position, $1.id) }
            }
        }
        return result
    }

    /// The Agents smart list: open to-dos assigned to agents, on lists I can open, in sidebar
    /// order. Mine: agents I made; everyone's: any agent's (the switcher, AgentsList.Scope).
    /// `query`: as it would be with this one, before it's kept.
    public func agentsList(_ scope: AgentsList.Scope, query: ItemQuery? = nil) throws -> [TaskRecord] {
        var query = try query ?? self.query(.agents)
        // Everyone's: any agent, with whatever else it's narrowed to.
        if scope == .everyone, query.pills.contains(.assigned(.myAgents)) { query.add(.assigned(.agents)) }
        if query != .standard(.agents), query != ItemQuery(pills: [.assigned(.agents)]) {
            let agents = Set(try read { db in try UserRecord.filter(Column("kind") == "agent").fetchAll(db) }.map(\.id))
            return try found(by: query, among: nil, today: Store.localDate()).filter { $0.assigneeID.map(agents.contains) ?? false }
        }
        let scope: AgentsList.Scope = query == .standard(.agents) ? .mine : .everyone
        let me = try currentUserID() ?? ""
        let readable = try lists()
        let order = Dictionary(readable.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let agents = try read { db in try UserRecord.filter(Column("kind") == "agent").fetchAll(db) }
            .filter { scope == .everyone || $0.ownerID == me }.map(\.id)
        guard !agents.isEmpty else { return [] }
        let tasks = try read { db in
            try TaskRecord.filter(agents.contains(Column("assignee_id")) && Column("completed") == false && order.keys.contains(Column("list_id"))).fetchAll(db)
        }
        return tasks.sorted { (order[$0.listID] ?? 0, $0.position, $0.id) < (order[$1.listID] ?? 0, $1.position, $1.id) }
    }

    /// Smart lists to show in the sidebar, by setting: show, hide, or auto (when not empty).
    public func visibleSmartLists(today: String = Store.localDate()) throws -> [(SmartList, Int)] {
        let lists = try smartLists(SmartList.allCases, today: today)
        return try SmartList.allCases.compactMap { kind in
            let count = lists[kind]?.count ?? 0
            switch try setting("smart_list.\(kind.rawValue)") {
            case "show": return (kind, count)
            case "auto": return count > 0 ? (kind, count) : nil
            default: return nil
            }
        }
    }

    /// The app badge count, by the `badge` setting.
    public func badgeCount() throws -> Int {
        switch try setting("badge") {
        case "inbox":
            guard let inbox = try lists().first(where: \.isInbox) else { return 0 }
            return try tasks(inList: inbox.id).filter { !$0.completed }.count
        case "off":
            return 0
        default:
            return try smartList(.today).count
        }
    }
}


extension Store {
    /// Open to-dos per list, in one query (the sidebar's counts).
    public func openCounts() throws -> [String: Int] {
        try read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT list_id, COUNT(*) AS n FROM tasks WHERE completed = 0 GROUP BY list_id")
                .map { ($0["list_id"] as String, $0["n"] as Int) })
        }
    }

    /// Accepted members per list, in one query (the sidebar's shared mark). Your own
    /// agents don't count: your Claude on your Inbox doesn't make it shared.
    public func memberCounts() throws -> [String: Int] {
        let me = try currentUserID() ?? ""
        return try read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: """
                SELECT m.list_id, COUNT(*) AS n FROM list_memberships m LEFT JOIN users u ON u.id = m.user_id
                WHERE m.status = 'accepted' AND NOT (COALESCE(u.kind, '') = 'agent' AND COALESCE(u.owner_id, '') = ?)
                GROUP BY m.list_id
                """, arguments: [me])
                .map { ($0["list_id"] as String, $0["n"] as Int) })
        }
    }
}
