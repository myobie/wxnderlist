import Foundation
import GRDB

/// Local SQLite storage for one signed-in user on one device.
///
/// Three kinds of tables:
///   * one per entity type, holding the current local version of each row
///   * `bases`: the last server-confirmed copy of an entity with pending local
///     edits, used as the base of the three-way merge
///   * `pending`: which entities have local changes to send. One row per
///     entity, not an operation log. `generation` increments on every local
///     edit so a write reply can tell whether newer edits arrived meanwhile.
public final class Store: Sendable {
    public let db: DatabaseQueue

    public enum PendingKind: String, Codable, Sendable {
        case create, update, delete
        /// A to-do put back from the Trash (`SyncEngine.putBack`); edits since go after it.
        case restore
    }

    public struct Pending: Sendable, Equatable {
        public let type: EntityType
        public let id: String
        public let kind: PendingKind
        public let generation: Int
    }

    /// Opens (or creates) a store. `path` nil means in memory.
    public init(path: String? = nil) throws {
        if let path {
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
            // Another process may have it open (a `wx watch` while `wx add` runs on
            // the same profile): wait for its write rather than fail at once.
            var config = Configuration()
            config.busyMode = .timeout(10)
            if QueryProfile.enabled {
                config.prepareDatabase { db in
                    db.trace(options: .profile) { event in
                        if case .profile(_, let duration) = event { QueryProfile.add(duration) }
                    }
                }
            }
            db = try DatabaseQueue(path: path, configuration: config)
        } else {
            db = try DatabaseQueue()
        }
        try Self.migrator.migrate(db)
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "roots") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
            }
            try db.create(table: "users") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("root_id", .text)
                t.column("name", .text).notNull()
                t.column("email", .text).notNull()
            }
            try db.create(table: "lists") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("title", .text).notNull()
                t.column("position", .text).notNull()
                t.column("is_inbox", .boolean).notNull()
                t.column("shared_folder_id", .text)
                t.column("created_by_id", .text)
            }
            try db.create(table: "list_memberships") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("user_id", .text).notNull()
                t.column("list_id", .text).notNull().indexed()
                t.column("role", .text).notNull()
                t.column("can_invite", .boolean).notNull()
                t.column("status", .text).notNull()
                t.column("invited_by_id", .text)
                t.column("sidebar_position", .text).notNull()
                t.column("private_folder_id", .text)
            }
            try db.create(table: "tasks") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("list_id", .text).notNull().indexed()
                t.column("title", .text).notNull()
                t.column("position", .text).notNull()
                t.column("starred", .boolean).notNull()
                t.column("due_date", .text)
                t.column("recurrence_type", .text)
                t.column("recurrence_interval", .integer)
                t.column("completed", .boolean).notNull()
                t.column("completed_at", .text)
                t.column("completed_by_id", .text)
                t.column("assignee_id", .text)
                t.column("assigned_by_id", .text)
                t.column("created_by_id", .text)
            }
            try db.create(table: "bases") { t in
                t.column("entity_type", .text).notNull()
                t.column("entity_id", .text).notNull()
                t.column("json", .text).notNull()
                t.primaryKey(["entity_type", "entity_id"])
            }
            try db.create(table: "pending") { t in
                t.column("entity_type", .text).notNull()
                t.column("entity_id", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("generation", .integer).notNull()
                t.column("seq", .integer).notNull()
                t.primaryKey(["entity_type", "entity_id"])
            }
            try db.create(table: "meta") { t in
                t.primaryKey("key", .text)
                t.column("value", .text).notNull()
            }
        }
        migrator.registerMigration("v2 folders") { db in
            try db.create(table: "private_folders") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("user_id", .text).notNull()
                t.column("title", .text).notNull()
                t.column("sidebar_position", .text).notNull()
            }
            try db.create(table: "shared_folders") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("title", .text).notNull()
                t.column("created_by_id", .text)
            }
            try db.create(table: "folder_memberships") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("user_id", .text).notNull()
                t.column("shared_folder_id", .text).notNull().indexed()
                t.column("role", .text).notNull()
                t.column("can_invite", .boolean).notNull()
                t.column("status", .text).notNull()
                t.column("invited_by_id", .text)
                t.column("sidebar_position", .text).notNull()
            }
            try db.create(index: "lists_on_shared_folder_id", on: "lists", columns: ["shared_folder_id"])
        }
        migrator.registerMigration("v3 list preferences") { db in
            try db.create(table: "list_preferences") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("user_id", .text).notNull()
                t.column("list_id", .text).notNull().indexed()
                t.column("sort", .text).notNull()
                t.column("manual_order", .text).notNull()
            }
        }
        registerPhase2Migrations(&migrator)
        registerSearchMigration(&migrator)
        registerSubtaskMigration(&migrator)
        registerMixedListsMigration(&migrator)
        registerUndoMigration(&migrator)
        registerProfileMigration(&migrator)
        registerSubtaskSearchMigration(&migrator)
        registerKindBackfillMigration(&migrator)
        registerLinksMigration(&migrator)
        registerPagesMigration(&migrator)
        registerAgentStatusMigration(&migrator)
        registerEncryptedListsMigration(&migrator)
        registerFileKeysMigration(&migrator)
        registerTimesMigration(&migrator)
        registerItemLinkOtherListMigration(&migrator)
        registerPageSearchMigration(&migrator)
        registerPageKindMigration(&migrator)
        migrator.registerMigration("v24 MCP activity") { db in
            try db.alter(table: "tasks") { t in
                t.add(column: "created_via", .text)
                t.add(column: "completed_via", .text)
                t.add(column: "assigned_via", .text)
                t.add(column: "agent_claimed", .boolean)
            }
            try db.alter(table: "comments") { $0.add(column: "created_via", .text) }
        }
        registerSentCreatesMigration(&migrator)
        ReminderRecord.registerRuleMigration(&migrator)
        BlockRecord.registerMigration(&migrator)
        migrator.registerMigration("v28 agent colours") { db in
            try db.alter(table: "users") { t in t.add(column: "agent_color", .text) }
        }
        registerGroupByMigration(&migrator)
        migrator.registerMigration("v30 repeat weekdays") { db in
            try db.alter(table: "tasks") { t in t.add(column: "recurrence_days", .text) }
            // Another device may have given a weekly to-do its days already, and this one stored the row
            // without them at the same revision: unconfirm weekly to-dos and the path to their lists, so
            // the next walk fetches them.
            let lists = "SELECT DISTINCT list_id FROM tasks WHERE recurrence_type = 'week'"
            try db.execute(sql: "UPDATE bases SET json = json_set(json, '$.revision', -1) WHERE entity_type = 'task' AND entity_id IN (SELECT id FROM tasks WHERE recurrence_type = 'week')")
            try db.execute(sql: "UPDATE tasks SET revision = -1 WHERE recurrence_type = 'week' AND revision > 0")
            try db.execute(sql: "UPDATE shared_folders SET revision = -1 WHERE id IN (SELECT shared_folder_id FROM lists WHERE id IN (\(lists)))")
            try db.execute(sql: "UPDATE list_memberships SET revision = -1 WHERE list_id IN (\(lists))")
            try db.execute(sql: "UPDATE lists SET revision = -1 WHERE id IN (\(lists))")
            try db.execute(sql: "UPDATE roots SET revision = -1")
        }
        registerListChatMigration(&migrator)
        registerChatWorkMigration(&migrator)
        migrator.registerMigration("v33 repeat from") { db in
            try db.alter(table: "tasks") { t in t.add(column: "recurrence_from", .text) }
            // As v30: another device may have set it already, and this one stored the row without it at the
            // same revision. Unconfirm repeating to-dos and the path to their lists, so the next walk fetches them.
            let lists = "SELECT DISTINCT list_id FROM tasks WHERE recurrence_type IS NOT NULL"
            try db.execute(sql: "UPDATE bases SET json = json_set(json, '$.revision', -1) WHERE entity_type = 'task' AND entity_id IN (SELECT id FROM tasks WHERE recurrence_type IS NOT NULL)")
            try db.execute(sql: "UPDATE shared_folders SET revision = -1 WHERE id IN (SELECT shared_folder_id FROM lists WHERE id IN (\(lists)))")
            try db.execute(sql: "UPDATE list_memberships SET revision = -1 WHERE list_id IN (\(lists))")
            try db.execute(sql: "UPDATE lists SET revision = -1 WHERE id IN (\(lists))")
            try db.execute(sql: "UPDATE tasks SET revision = -1 WHERE recurrence_type IS NOT NULL AND revision > 0")
            try db.execute(sql: "UPDATE roots SET revision = -1")
        }
        migrator.registerMigration("v34 snoozed reminders") { db in
            try db.alter(table: "reminders") { t in t.add(column: "snoozed_until", .text) }
            // Another device may have snoozed one already: fetch what's mine alone again.
            try db.execute(sql: "DELETE FROM meta WHERE key = ?", arguments: [SyncEngine.personalKey])
            try db.execute(sql: "UPDATE roots SET revision = -1")
        }
        registerTrashMigration(&migrator)
        return migrator
    }

    // MARK: Synchronous access
    //
    // GRDB also has async `read`/`write`, which Swift prefers inside async
    // code. These wrappers always run synchronously on the queue.

    public func write<T>(_ block: (Database) throws -> T) throws -> T { try db.write(block) }
    public func read<T>(_ block: (Database) throws -> T) throws -> T { try db.read(block) }

    // MARK: Meta

    /// Where attached files wait to be sent: beside the store's file (a temporary folder
    /// for one in memory), one folder per file.
    public var uploads: URL {
        let path = db.path
        if path.isEmpty || path == ":memory:" { return FileManager.default.temporaryDirectory.appendingPathComponent("wx-uploads") }
        return URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("uploads")
    }

    /// Deletes a sent (or dropped) file's copy.
    public func forgetUpload(_ fileID: String) {
        try? FileManager.default.removeItem(at: uploads.appendingPathComponent(fileID))
    }

    public func meta(_ key: String) throws -> String? {
        try db.read { db in try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = ?", arguments: [key]) }
    }

    public func setMeta(_ key: String, _ value: String?) throws {
        try db.write { db in
            if let value {
                try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", arguments: [key, value])
            } else {
                try db.execute(sql: "DELETE FROM meta WHERE key = ?", arguments: [key])
            }
        }
    }

    // MARK: Rows

    public func fetch<R: SyncRecord>(_ type: R.Type, id: String) throws -> R? {
        try db.read { db in try R.fetchOne(db, key: id) }
    }

    public func fetchAll<R: SyncRecord>(_ type: R.Type) throws -> [R] {
        try db.read { db in try R.fetchAll(db) }
    }

    public func revision(of type: EntityType, id: String) throws -> Int? {
        try db.read { db in
            try Int.fetchOne(db, sql: "SELECT revision FROM \(type.table) WHERE id = ?", arguments: [id])
        }
    }

    // MARK: Pending and bases

    public func pending(_ type: EntityType, _ id: String) throws -> Pending? {
        try db.read { db in try Self.pending(db, type, id) }
    }

    static func pending(_ db: Database, _ type: EntityType, _ id: String) throws -> Pending? {
        try Row.fetchOne(
            db, sql: "SELECT kind, generation FROM pending WHERE entity_type = ? AND entity_id = ?",
            arguments: [type.rawValue, id]
        ).map { row in
            Pending(type: type, id: id, kind: PendingKind(rawValue: row["kind"])!, generation: row["generation"])
        }
    }

    /// Everything waiting to be sent, oldest first.
    public func allPending() throws -> [Pending] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM pending ORDER BY seq").map { row in
                Pending(
                    type: EntityType(rawValue: row["entity_type"])!, id: row["entity_id"],
                    kind: PendingKind(rawValue: row["kind"])!, generation: row["generation"])
            }
        }
    }

    public func hasPending() throws -> Bool {
        try db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pending")! > 0 }
    }

    /// Records a local change. Keeps the strongest kind: a create stays a create
    /// until it's sent; a delete replaces anything.
    static func markPending(_ db: Database, _ type: EntityType, _ id: String, _ kind: PendingKind) throws {
        let existing = try pending(db, type, id)
        let merged: PendingKind =
            switch (existing?.kind, kind) {
            case (.create?, .update): .create
            case (.restore?, .update): .restore
            case (_, let k): k
            }
        let seq = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(seq), 0) + 1 FROM pending")!
        try db.execute(
            sql: """
                INSERT INTO pending (entity_type, entity_id, kind, generation, seq) VALUES (?, ?, ?, 1, ?)
                ON CONFLICT (entity_type, entity_id) DO UPDATE SET kind = excluded.kind, generation = generation + 1
                """,
            arguments: [type.rawValue, id, merged.rawValue, seq])
    }

    static func clearPending(_ db: Database, _ type: EntityType, _ id: String) throws {
        try db.execute(
            sql: "DELETE FROM pending WHERE entity_type = ? AND entity_id = ?", arguments: [type.rawValue, id])
        try db.execute(
            sql: "DELETE FROM bases WHERE entity_type = ? AND entity_id = ?", arguments: [type.rawValue, id])
        try clearSent(db, type, id)
    }

    static func setPendingKind(_ db: Database, _ type: EntityType, _ id: String, _ kind: PendingKind) throws {
        try db.execute(
            sql: "UPDATE pending SET kind = ? WHERE entity_type = ? AND entity_id = ?",
            arguments: [kind.rawValue, type.rawValue, id])
    }

    public func base(_ type: EntityType, _ id: String) throws -> [String: JSONValue]? {
        try db.read { db in try Self.base(db, type, id) }
    }

    static func base(_ db: Database, _ type: EntityType, _ id: String) throws -> [String: JSONValue]? {
        guard
            let text = try String.fetchOne(
                db, sql: "SELECT json FROM bases WHERE entity_type = ? AND entity_id = ?",
                arguments: [type.rawValue, id])
        else { return nil }
        return try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
    }

    static func setBase(_ db: Database, _ type: EntityType, _ id: String, _ json: [String: JSONValue]) throws {
        let text = String(decoding: try JSONEncoder.wx.encode(json), as: UTF8.self)
        try db.execute(
            sql: "INSERT OR REPLACE INTO bases (entity_type, entity_id, json) VALUES (?, ?, ?)",
            arguments: [type.rawValue, id, text])
    }

    // MARK: Queries for apps and the CLI

    public func currentUserID() throws -> String? { try meta("user_id") }

    /// The current user's memberships, sidebar order.
    public func myMemberships() throws -> [MembershipRecord] {
        guard let me = try currentUserID() else { return [] }
        return try db.read { db in
            try MembershipRecord
                .filter(Column("user_id") == me)
                .order(Column("sidebar_position"), Column("id"))
                .fetchAll(db)
        }
    }

    /// Every list the user can open: through an accepted list membership, or
    /// through an accepted membership of the shared folder it's in.
    public func lists() throws -> [ListRecord] {
        try db.read { db in
            guard let me = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'user_id'") else { return [] }
            return try ListRecord.fetchAll(
                db,
                sql: """
                    SELECT lists.* FROM lists
                    LEFT JOIN list_memberships m ON m.list_id = lists.id AND m.user_id = :me AND m.status = 'accepted'
                    LEFT JOIN folder_memberships fm
                      ON fm.shared_folder_id = lists.shared_folder_id AND fm.user_id = :me AND fm.status = 'accepted'
                    WHERE (lists.shared_folder_id IS NULL AND m.id IS NOT NULL)
                       OR (lists.shared_folder_id IS NOT NULL AND fm.id IS NOT NULL)
                    ORDER BY COALESCE(fm.sidebar_position, m.sidebar_position), lists.position, lists.id
                    """, arguments: ["me": me])
        }
    }

    /// One row of the sidebar: a list at the top level, or a folder with its lists.
    public enum SidebarItem: Sendable, Equatable {
        case list(ListRecord, MembershipRecord)
        case privateFolder(PrivateFolderRecord, [ListRecord])
        case sharedFolder(SharedFolderRecord, FolderMembershipRecord, [ListRecord])

        /// The entity's identity, for views keyed by item (expansion follows the folder, not its place).
        public var id: String {
            switch self {
            case .list(let l, _): "list:" + l.id
            case .privateFolder(let f, _): "folder:" + f.id
            case .sharedFolder(let f, _, _): "shared:" + f.id
            }
        }

        public var sidebarPosition: String {
            switch self {
            case .list(_, let m): m.sidebarPosition
            case .privateFolder(let f, _): f.sidebarPosition
            case .sharedFolder(_, let m, _): m.sidebarPosition
            }
        }
    }

    /// The sidebar in order. Lists in a private folder are ordered by their
    /// (personal) sidebar position; lists in a shared folder by their shared position.
    public func sidebar() throws -> [SidebarItem] {
        guard let me = try currentUserID() else { return [] }
        return try db.read { db in
            let lists = Dictionary(uniqueKeysWithValues: try ListRecord.fetchAll(db).map { ($0.id, $0) })
            let mine = try MembershipRecord.filter(Column("user_id") == me && Column("status") == "accepted").fetchAll(db)
            var items: [SidebarItem] = []

            let privateFolders = try PrivateFolderRecord.filter(Column("user_id") == me).fetchAll(db)
            let privateIDs = Set(privateFolders.map(\.id))
            for m in mine where m.privateFolderID == nil || !privateIDs.contains(m.privateFolderID!) {
                if let list = lists[m.listID], list.sharedFolderID == nil { items.append(.list(list, m)) }
            }
            for folder in privateFolders {
                let inside = mine.filter { $0.privateFolderID == folder.id }
                    .sorted { ($0.sidebarPosition, $0.id) < ($1.sidebarPosition, $1.id) }
                    .compactMap { lists[$0.listID] }
                items.append(.privateFolder(folder, inside))
            }
            for fm in try FolderMembershipRecord.filter(Column("user_id") == me && Column("status") == "accepted").fetchAll(db) {
                guard let folder = try SharedFolderRecord.fetchOne(db, key: fm.sharedFolderID) else { continue }
                let inside = lists.values.filter { $0.sharedFolderID == folder.id }
                    .sorted { ($0.position, $0.id) < ($1.position, $1.id) }
                items.append(.sharedFolder(folder, fm, inside))
            }
            return items.sorted { $0.sidebarPosition < $1.sidebarPosition }
        }
    }

    /// The current user's folder memberships (pending and accepted).
    public func myFolderMemberships() throws -> [FolderMembershipRecord] {
        guard let me = try currentUserID() else { return [] }
        return try db.read { db in
            try FolderMembershipRecord.filter(Column("user_id") == me).order(Column("sidebar_position"), Column("id")).fetchAll(db)
        }
    }

    public func memberships(ofFolder folderID: String) throws -> [FolderMembershipRecord] {
        try db.read { db in
            try FolderMembershipRecord.filter(Column("shared_folder_id") == folderID).order(Column("id")).fetchAll(db)
        }
    }

    /// The latest sidebar position across lists and folders, for appending.
    public func lastSidebarPosition() throws -> String? {
        guard let me = try currentUserID() else { return nil }
        return try db.read { db in
            try String.fetchOne(
                db,
                sql: """
                    SELECT MAX(p) FROM (
                      SELECT sidebar_position AS p FROM list_memberships WHERE user_id = :me
                      UNION ALL SELECT sidebar_position FROM folder_memberships WHERE user_id = :me
                      UNION ALL SELECT sidebar_position FROM private_folders WHERE user_id = :me)
                    """, arguments: ["me": me])
        }
    }

    /// A list's to-dos in the shared order (position, then id).
    public func tasks(inList listID: String) throws -> [TaskRecord] {
        try db.read { db in
            try TaskRecord.filter(Column("list_id") == listID).order(Column("position"), Column("id")).fetchAll(db)
        }
    }

    /// My preference for a list, if I've set one.
    public func preference(forList listID: String) throws -> ListPreferenceRecord? {
        guard let me = try currentUserID() else { return nil }
        return try db.read { db in
            try ListPreferenceRecord.filter(Column("list_id") == listID && Column("user_id") == me).fetchOne(db)
        }
    }

    /// A list's to-dos the way I've chosen to see them (`ListSort`): the shared order,
    /// alphabetical, newest first, by due date, or my private manual order.
    public func sortedTasks(inList listID: String) throws -> [TaskRecord] {
        try sortedAsShown(tasks(inList: listID), inList: listID)
    }

    /// Some of a list's to-dos (in the shared order) that way.
    func sortedAsShown(_ tasks: [TaskRecord], inList listID: String) throws -> [TaskRecord] {
        let pref = try preference(forList: listID)
        return ListSort.sorted(tasks, sort: pref?.sort, manualOrder: pref?.manualOrder ?? [],
                               id: \.id, title: \.title, due: \.dueDate)
    }

    public func memberships(ofList listID: String) throws -> [MembershipRecord] {
        try db.read { db in try MembershipRecord.filter(Column("list_id") == listID).order(Column("id")).fetchAll(db) }
    }

    /// Who's in a list (accepted), by user id: its shared folder's members for a list in a
    /// shared folder, else its own. The server's rule (`Access.members_of`): who a to-do
    /// in it can be assigned to.
    public func people(inList listID: String) throws -> [String] {
        guard let list = try fetch(ListRecord.self, id: listID) else { return [] }
        if let folder = list.sharedFolderID {
            return try memberships(ofFolder: folder).filter(\.isAccepted).map(\.userID)
        }
        return try memberships(ofList: listID).filter(\.isAccepted).map(\.userID)
    }

    /// A stable, comparable snapshot of every entity, for convergence checks.
    public func snapshot() throws -> [String: JSONValue] {
        try db.read { db in
            var out: [String: JSONValue] = [:]
            func add<R: SyncRecord>(_ type: R.Type) throws {
                for r in try R.fetchAll(db) {
                    var json = try r.json()
                    json["revision"] = nil
                    json["updated_at"] = nil  // moves with the revision
                    json["body"] = nil  // Automerge bytes: compare the text projection instead
                    out["\(R.entityType.rawValue)/\(r.id)"] = .object(json)
                }
            }
            try add(ListRecord.self)
            try add(MembershipRecord.self)
            try add(TaskRecord.self)
            try add(PrivateFolderRecord.self)
            try add(SharedFolderRecord.self)
            try add(FolderMembershipRecord.self)
            try add(UserRecord.self)
            try add(ListPreferenceRecord.self)
            try add(SettingRecord.self)
            try add(ReminderRecord.self)
            try add(ReadMarkerRecord.self)
            try add(NoteRecord.self)
            try add(CommentRecord.self)
            try add(MessageRecord.self)
            try add(FileRecord.self)
            try add(SubtaskRecord.self)
            try add(ItemLinkRecord.self)
            // The Trash: what's in it and who put it there. (Not what never reached the server.)
            for row in try Row.fetchAll(db, sql: "SELECT id, type, title, list_id, deleted_by_id, inside FROM trash WHERE COALESCE(prior_pending, '') != 'create'") {
                out["trash/\(row["id"] as String)"] = [
                    "type": .string(row["type"]), "title": .string(row["title"]), "list_id": (row["list_id"] as String?).map(JSONValue.string) ?? .null,
                    "deleted_by_id": (row["deleted_by_id"] as String?).map(JSONValue.string) ?? .null,
                    "inside": try (row["inside"] as String?).map { try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) } ?? [],
                ]
            }
            try add(LinkRecord.self)
            try add(PageRecord.self)
            return out
        }
    }
}
