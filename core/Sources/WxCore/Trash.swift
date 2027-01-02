import Foundation
import GRDB

/// Something in the Trash: a to-do (page, link, file) from a list, or a whole list or shared folder.
public struct Trashed: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case task, list, folder = "shared_folder" }

    public let id: String
    public let kind: Kind
    public let title: String
    /// The list an item was in; nil for a list or folder.
    public let listID: String?
    /// The item as it was; nil for a list or folder.
    public let task: TaskRecord?
    /// To-dos in a deleted list, lists in a deleted folder. Nil until the server has said.
    public let count: Int?
    /// The first of them, to read. The rest of the list isn't here.
    public let inside: [Inside]
    /// When, and who by (nil: deleted before the server kept it).
    public let deletedAt: Date
    public let deletedByID: String?

    /// A to-do (page, link, file) of a deleted list, or a list of a deleted folder: its title, and no more.
    public struct Inside: Identifiable, Equatable, Sendable, Codable {
        public let id: String
        public let title: String
        /// todo, page, link, file or list.
        public let kind: String
        public let done: Bool
    }

    /// Days until it's deleted for good, at least 1; nil when things stay (`days` is nil).
    public func daysLeft(_ days: Int?, now: Date = Date()) -> Int? {
        guard let days else { return nil }
        let left = deletedAt.addingTimeInterval(Double(days) * 86_400).timeIntervalSince(now)
        return max(1, Int((left / 86_400).rounded(.up)))
    }
}

/// The Trash on this device. What's in it is kept in its own table, not among the to-dos, so
/// nothing that reads to-dos can show it by mistake. An item syncs under its list, with what's
/// in it (its page, subtasks, comments); deleted lists and folders are only their owner's, with
/// the rest of what belongs to the user alone. docs/architecture.md, "Trash"; the server's `Wx.Trash`.
extension Store {
    static func registerTrashMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v35 trash") { db in
            try db.create(table: "trash") { t in
                t.primaryKey("id", .text)
                t.column("type", .text).notNull()
                t.column("list_id", .text).indexed()
                t.column("title", .text).notNull()
                t.column("count", .integer)
                /// A deleted list's or folder's `Trashed.Inside`s.
                t.column("inside", .text)
                t.column("revision", .integer).notNull()
                t.column("deleted_at", .text).notNull()
                t.column("deleted_by_id", .text)
                /// A to-do as the server sends it, or as it was here.
                t.column("object", .text)
                /// What was waiting to be sent when it was deleted here, to put it back as it was.
                t.column("prior_pending", .text)
            }
            // A to-do is among the to-dos or in the Trash, never both.
            try db.execute(sql: "CREATE TRIGGER trash_back AFTER INSERT ON tasks BEGIN DELETE FROM trash WHERE id = NEW.id; END")
            // What's in the Trash already isn't here, at revisions this device holds: the next walk reads everything again.
            for table in ["roots", "lists", "list_memberships", "shared_folders", "folder_memberships"] {
                try db.execute(sql: "UPDATE \(table) SET revision = -1 WHERE revision > 0")
            }
            try db.execute(sql: "DELETE FROM meta WHERE key = ?", arguments: [SyncEngine.personalKey])
        }
    }

    static let trashDaysKey = "trash_days"

    /// A list or folder was deleted here, and GET /trash hasn't said so since (revision -1).
    func holdsUnconfirmedTrash() throws -> Bool {
        try read { db in try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM trash WHERE type != 'task' AND revision = -1)")! }
    }

    /// How many days things stay in the Trash; nil when the server never deletes them for good, or hasn't said.
    public func trashDays() throws -> Int? { try meta(Self.trashDaysKey).flatMap(Int.init) }

    /// Everything in the Trash, newest first: items of lists I can open, and lists and folders I own.
    public func trash(now: Date = Date()) throws -> [Trashed] {
        let open = Set(try lists().map(\.id))
        let days = try trashDays()
        let rows = try read { db in try Row.fetchAll(db, sql: "SELECT * FROM trash") }
        return rows.compactMap(Self.trashed).filter { item in
            if let list = item.listID, !open.contains(list) { return false }
            // The server deletes it any night now.
            if let days, item.deletedAt.addingTimeInterval(Double(days) * 86_400) <= now { return false }
            return true
        }.sorted { ($0.deletedAt, $0.id) > ($1.deletedAt, $1.id) }
    }

    public func trashed(_ id: String) throws -> Trashed? {
        try read { db in try Row.fetchOne(db, sql: "SELECT * FROM trash WHERE id = ?", arguments: [id]) }.flatMap(Self.trashed)
    }

    /// May I put it back: whoever can change the list; a list or folder here is mine.
    public func canPutBack(_ item: Trashed) throws -> Bool { try may("write_tasks", item) }

    /// May I delete it for good: only an owner.
    public func canDeleteForGood(_ item: Trashed) throws -> Bool { try may("delete", item) }

    func may(_ action: String, _ item: Trashed) throws -> Bool {
        guard let listID = item.listID else { return true }
        guard let me = try currentUserID(), let list = try fetch(ListRecord.self, id: listID) else { return false }
        return try read { db in
            if let folder = list.sharedFolderID {
                let m = try FolderMembershipRecord.filter(Column("shared_folder_id") == folder && Column("user_id") == me).fetchOne(db)
                return Roles.can(m?.role, accepted: m?.status == "accepted", action)
            }
            let m = try MembershipRecord.filter(Column("list_id") == listID && Column("user_id") == me).fetchOne(db)
            return Roles.can(m?.role, accepted: m?.status == "accepted", action)
        }
    }

    static func trashed(_ row: Row) -> Trashed? {
        guard let kind = Trashed.Kind(rawValue: row["type"]), let at = parseServerTime(row["deleted_at"]) else { return nil }
        let task = (row["object"] as String?).flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }.flatMap { try? TaskRecord.decode($0) }
        if kind == .task, task == nil { return nil }
        return Trashed(id: row["id"], kind: kind, title: row["title"], listID: kind == .task ? row["list_id"] : nil, task: task,
                       count: row["count"], inside: (row["inside"] as String?).flatMap { try? JSONDecoder().decode([Trashed.Inside].self, from: Data($0.utf8)) } ?? [], deletedAt: at, deletedByID: row["deleted_by_id"])
    }

    // MARK: Writing (inside a transaction)

    /// Puts a to-do in the Trash as the server sent it (`deleted_at` set).
    static func storeTrashed(_ db: Database, _ object: JSONValue, revision: Int? = nil) throws {
        guard let id = object["id"]?.stringValue, let at = object["deleted_at"]?.stringValue else { return }
        let task = try TaskRecord.decode(object)
        _ = try TaskRecord.deleteOne(db, key: id)
        try putInTrash(db, id: id, type: .task, listID: task.listID, title: task.title, count: nil, revision: revision ?? task.revision,
                       at: at, by: object["deleted_by_id"]?.stringValue, object: object.objectValue, prior: nil)
    }

    static func putInTrash(_ db: Database, id: String, type: Trashed.Kind, listID: String?, title: String, count: Int?, inside: [Trashed.Inside] = [], revision: Int,
                           at: String, by: String?, object: [String: JSONValue]?, prior: PendingKind?) throws {
        let text = try object.map { String(decoding: try JSONEncoder.wx.encode($0), as: UTF8.self) }
        try db.execute(sql: """
            INSERT OR REPLACE INTO trash (id, type, list_id, title, count, inside, revision, deleted_at, deleted_by_id, object, prior_pending)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [id, type.rawValue, listID, title, count, try inside.isEmpty ? nil : String(decoding: JSONEncoder.wx.encode(inside), as: UTF8.self), revision, at, by, text, prior?.rawValue])
    }

    /// Gone for good: the to-do and everything in it, but for what still waits to be sent.
    static func forgetTrashed(_ db: Database, _ id: String) throws {
        try db.execute(sql: "DELETE FROM trash WHERE id = ?", arguments: [id])
        for type in EntityType.allCases where type.isListChild && type != .task && type != .message {
            try db.execute(sql: "DELETE FROM \(type.table) WHERE task_id = ? AND id NOT IN (SELECT entity_id FROM pending WHERE entity_type = ?)",
                           arguments: [id, type.rawValue])
        }
    }
}

extension SyncEngine {
    // MARK: Putting back

    /// Takes something out of the Trash. An item is in its list again at once, also offline (the
    /// server hears when there's a connection). A list or folder needs one: its to-dos aren't here.
    public func putBack(_ id: String) async throws {
        guard let item = try store.trashed(id) else { throw EngineError.notFound(id) }
        guard item.kind == .task else {
            try await command("POST", "/trash/\(item.kind.path)/\(id)/restore")
            return
        }
        // While its delete is being sent, nobody knows yet: wait for the answer.
        if deleting.contains(id) { try await withNetworkLock {} }
        try store.write { db in try Self.putBackLocally(db, id) }
    }

    static func putBackLocally(_ db: Database, _ id: String) throws {
        guard let row = try Row.fetchOne(db, sql: "SELECT object, prior_pending FROM trash WHERE id = ?", arguments: [id]),
              let text = row["object"] as String? else { return }
        let object = try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
        let prior = (row["prior_pending"] as String?).flatMap(Store.PendingKind.init(rawValue:))
        let pending = try Store.pending(db, .task, id)
        // (Takes it out of the Trash: `trash_back`.)
        try TaskRecord.decode(.object(object)).insert(db)
        if pending?.kind == .delete {
            // The delete hasn't been sent: things are as they were.
            if let prior { try Store.setPendingKind(db, .task, id, prior) } else { try Store.clearPending(db, .task, id) }
        } else if prior == .create {
            // Never reached the server: it simply exists again.
            try Store.markPending(db, .task, id, .create)
        } else {
            try Store.setBase(db, .task, id, object)
            try Store.markPending(db, .task, id, .restore)
        }
    }

    /// Tells the server a to-do is out of the Trash, then what was changed since, if anything.
    func sendRestore(_ item: Store.Pending) async throws {
        do {
            let reply = try await transport.request("POST", "/tasks/\(item.id)/restore", [:])
            guard let theirs = reply["object"] else { return }
            let changed = try store.write { db -> Bool in
                // Deleted again meanwhile: the delete goes next, from this revision.
                guard let now = try Store.pending(db, .task, item.id), now.kind == .restore else {
                    if let json = theirs.objectValue { try Store.setBase(db, .task, item.id, json) }
                    return false
                }
                try Self.mergeConflict(db, TaskRecord.self, id: item.id, base: try Store.base(db, .task, item.id), theirs: theirs)
                guard let mine = try TaskRecord.fetchOne(db, key: item.id)?.json() else { return false }
                let server = try TaskRecord.decode(theirs).json()
                if TaskRecord.editableFields.allSatisfy({ mine[$0] == server[$0] }) {
                    try Store.clearPending(db, .task, item.id)
                    try Self.storeServerObject(db, theirs, keepRevision: false)
                    return false
                }
                try Store.setPendingKind(db, .task, item.id, .update)
                return true
            }
            if changed, let now = try store.pending(.task, item.id) { try await send(now) }
        } catch let error as ApiError where error.isRefusal {
            // The list is full, or I may not: back in the Trash. (404: it was deleted for good, or its list was.)
            let row = try store.fetch(TaskRecord.self, id: item.id)
            try store.write { db in
                let base = try Store.base(db, .task, item.id)
                try Store.clearPending(db, .task, item.id)
                if error.status != 404, let base { try Store.storeTrashed(db, .object(base), revision: -1) }
                _ = try TaskRecord.deleteOne(db, key: item.id)
                if let list = row?.listID { try markWet(db, lists: [list]) }
            }
            if let row { refused(row, error) }
        }
    }

    // MARK: Deleting for good

    /// Deletes something in the Trash for good, now. Owners only; needs a connection.
    public func deleteForGood(_ id: String) async throws {
        guard let item = try store.trashed(id) else { throw EngineError.notFound(id) }
        if try store.write({ db in try Self.forgetIfNeverSent(db, id) }) { return }
        try await command("DELETE", "/trash/\(item.kind.path)/\(id)")
        try store.write { db in try Store.forgetTrashed(db, id) }
    }

    /// Empties the Trash of everything I may delete for good. Needs a connection. How many things went.
    @discardableResult
    public func emptyTrash() async throws -> Int {
        let mine = try store.trash().filter { try store.canDeleteForGood($0) }
        guard !mine.isEmpty else { return 0 }
        try await command("DELETE", "/trash")
        try store.write { db in for item in mine { try Store.forgetTrashed(db, item.id) } }
        return mine.count
    }

    static func forgetIfNeverSent(_ db: Database, _ id: String) throws -> Bool {
        guard try String.fetchOne(db, sql: "SELECT prior_pending FROM trash WHERE id = ?", arguments: [id]) == Store.PendingKind.create.rawValue,
              try Store.pending(db, .task, id) == nil else { return false }
        try Store.forgetTrashed(db, id)
        return true
    }

    /// A request about the Trash: what waits is sent first (the delete itself may be waiting), and the walk brings the rest.
    func command(_ method: String, _ path: String) async throws {
        guard !isOffline else { throw EngineError.offline }
        try await withNetworkLock {
            try await pushPendingUnlocked()
            let reply = try await transport.request(method, path, [:])
            try applyCommandReply(reply)
            try store.write { db in try db.execute(sql: "UPDATE roots SET revision = -1") }
            walkOwed = true
            try await walkUnlocked()
        }
    }

    // MARK: Syncing

    /// What's in a list's Trash on the server: every id with its revision, and the ones that changed.
    struct TrashChildren: Sendable {
        var revisions: [String: Int]
        var fetched: [JSONValue]
    }

    /// `combined`: GET /lists/:id/children's `revisions`. Nil from a server older than the Trash.
    func fetchTrash(_ combined: JSONValue?) async throws -> TrashChildren? {
        guard let rows = combined?["trash"]?.arrayValue else { return nil }
        let revisions = Dictionary(rows.compactMap { r in r["id"]?.stringValue.flatMap { id in r["revision"]?.intValue.map { (id, $0) } } }, uniquingKeysWith: max)
        let held = try store.read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT id, revision FROM trash WHERE type = 'task'").map { ($0["id"] as String, $0["revision"] as Int) })
        }
        let changed = revisions.filter { held[$0.key] != $0.value }.keys.sorted()
        var fetched: [JSONValue] = []
        for start in stride(from: 0, to: changed.count, by: Self.batchSize) {
            let ids = changed[start..<min(start + Self.batchSize, changed.count)].map(JSONValue.string)
            fetched += try await transport.request("GET", "/tasks", ["ids": .array(ids), "trash": true])["objects"]?.arrayValue ?? []
        }
        return TrashChildren(revisions: revisions, fetched: fetched)
    }

    /// Makes a list's Trash the server's, but for what still waits to be sent (or never was).
    static func applyTrash(_ db: Database, _ trash: TrashChildren?, listID: String) throws {
        guard let trash else { return }
        for row in try Row.fetchAll(db, sql: "SELECT id, prior_pending FROM trash WHERE type = 'task' AND list_id = ?", arguments: [listID]) {
            let id: String = row["id"]
            guard trash.revisions[id] == nil, try Store.pending(db, .task, id) == nil, (row["prior_pending"] as String?) != Store.PendingKind.create.rawValue else { continue }
            try Store.forgetTrashed(db, id)
        }
        for object in trash.fetched {
            // Put back between the two answers: the next walk has it.
            guard let id = object["id"]?.stringValue, let deleted = object["deleted_at"], deleted != .null, try Store.pending(db, .task, id) == nil else { continue }
            try Store.storeTrashed(db, object)
        }
    }

    /// My deleted lists and folders, and how long things stay. Nil from a server older than the Trash.
    func fetchTrashedLists() async throws -> JSONValue? {
        do { return try await transport.request("GET", "/trash", [:]) } catch let error as ApiError where error.status == 404 && error.code == "no_route" { return nil }
    }

    static func replaceTrashedLists(_ db: Database, _ reply: JSONValue?) throws {
        guard let reply else { return }
        if let days = reply["days"]?.intValue {
            try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", arguments: [Store.trashDaysKey, String(days)])
        } else {
            try db.execute(sql: "DELETE FROM meta WHERE key = ?", arguments: [Store.trashDaysKey])
        }
        try db.execute(sql: "DELETE FROM trash WHERE type != 'task' AND id NOT IN (SELECT entity_id FROM pending WHERE kind = 'delete' AND entity_type IN ('list', 'shared_folder'))")
        for object in reply["objects"]?.arrayValue ?? [] {
            guard let id = object["id"]?.stringValue, let kind = object["type"]?.stringValue.flatMap(Trashed.Kind.init(rawValue:)), kind != .task,
                  let at = object["deleted_at"]?.stringValue else { continue }
            try Store.putInTrash(db, id: id, type: kind, listID: nil, title: object["title"]?.stringValue ?? "", count: object["count"]?.intValue,
                                 inside: (object["items"]?.arrayValue ?? []).compactMap(Trashed.Inside.init), revision: 0,
                                 at: at, by: object["deleted_by_id"]?.stringValue, object: nil, prior: nil)
        }
    }
}

extension Trashed.Inside {
    /// As GET /trash answers.
    init?(_ json: JSONValue) {
        guard let id = json["id"]?.stringValue, let title = json["title"]?.stringValue else { return nil }
        self.init(id: id, title: title, kind: json["kind"]?.stringValue ?? "todo", done: json["done"]?.boolValue ?? false)
    }

    /// What a list being deleted here holds, in its order, the completed ones last (the server's `Wx.Trash.lists`).
    static func tasks(_ db: Database, list id: String, limit: Int) throws -> [Self] {
        try TaskRecord.filter(Column("list_id") == id).order(Column("completed"), Column("position"), Column("id")).limit(limit).fetchAll(db)
            .map { Self(id: $0.id, title: $0.title, kind: $0.kind.rawValue, done: $0.completed) }
    }

    static func lists(_ db: Database, folder id: String, limit: Int) throws -> [Self] {
        try ListRecord.filter(Column("shared_folder_id") == id).order(Column("position"), Column("id")).limit(limit).fetchAll(db)
            .map { Self(id: $0.id, title: $0.title, kind: "list", done: false) }
    }
}

extension Trashed.Kind {
    var path: String { switch self { case .task: "tasks"; case .list: "lists"; case .folder: "shared_folders" } }
}
