import Foundation
import GRDB

/// Undo for deleted to-dos. Each delete is remembered on this device (the last
/// 20). Undoing one that hasn't reached the server yet is local: the row comes
/// back and its pending change is put back as it was. Once the delete has been
/// sent, undo asks the server to restore it (`POST /tasks/:id/restore`), which
/// brings back its notes, comments and files too.
extension Store {
    static func registerUndoMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v6 undo") { db in
            try db.create(table: "undo_log") { t in
                t.autoIncrementedPrimaryKey("seq")
                t.column("entity_type", .text).notNull()
                t.column("entity_id", .text).notNull()
                t.column("object", .text).notNull()
                t.column("prior_pending", .text)
            }
        }
    }

    static func rememberDelete(_ db: Database, _ type: EntityType, _ id: String, _ object: [String: JSONValue], prior: PendingKind?) throws {
        let text = String(decoding: try JSONEncoder.wx.encode(object), as: UTF8.self)
        try db.execute(
            sql: "INSERT INTO undo_log (entity_type, entity_id, object, prior_pending) VALUES (?, ?, ?, ?)",
            arguments: [type.rawValue, id, text, prior?.rawValue])
        try db.execute(sql: "DELETE FROM undo_log WHERE seq NOT IN (SELECT seq FROM undo_log ORDER BY seq DESC LIMIT 20)")
    }

    /// The server deleted it: bringing it back is the server's to do, even if it was made here.
    static func deletedOnServer(_ db: Database, _ id: String) throws {
        try db.execute(sql: "UPDATE undo_log SET prior_pending = NULL WHERE entity_id = ?", arguments: [id])
    }
}

extension SyncEngine {
    /// Brings back the most recently deleted to-do. Returns it, or nil when
    /// there's nothing to undo.
    @discardableResult
    public func undoDelete() async throws -> TaskRecord? {
        let entry = try store.read { db in
            try Row.fetchOne(db, sql: "SELECT seq, entity_id, object FROM undo_log ORDER BY seq DESC LIMIT 1")
        }
        guard let entry else { return nil }
        let seq: Int64 = entry["seq"]
        let id: String = entry["entity_id"]
        let object = try JSONDecoder().decode(JSONValue.self, from: Data((entry["object"] as String).utf8))
        let task = try TaskRecord.decode(object)

        // In the Trash, as anything deleted here is: put back, also offline.
        if try store.trashed(id) != nil {
            try await putBack(id)
            try store.write { db in try db.execute(sql: "DELETE FROM undo_log WHERE seq = ?", arguments: [seq]) }
            if !isOffline { try await pushPending() }
            return try store.fetch(TaskRecord.self, id: id) ?? task
        }

        // Puts it back here, when the server hasn't deleted it.
        func restoredHere() throws -> Bool {
            try store.write { db in
                let pending = try Store.pending(db, .task, id)
                // As it was before the delete: read now, the delete may have been sent since.
                let prior = try String.fetchOne(db, sql: "SELECT prior_pending FROM undo_log WHERE seq = ?", arguments: [seq]).flatMap(Store.PendingKind.init(rawValue:))
                if prior == .create && pending == nil {
                    // Never reached the server: it simply exists again.
                    try task.insert(db)
                    try Store.markPending(db, .task, id, .create)
                } else if pending?.kind == .delete {
                    // The delete hasn't been sent: put things back as they were.
                    try task.insert(db)
                    if let prior { try Store.setPendingKind(db, .task, id, prior) } else { try Store.clearPending(db, .task, id) }
                } else {
                    return false
                }
                try db.execute(sql: "DELETE FROM undo_log WHERE seq = ?", arguments: [seq])
                return true
            }
        }
        // While the delete is being sent, nobody knows yet: wait for its answer first.
        if !deleting.contains(id), try restoredHere() { return task }

        guard !isOffline || deleting.contains(id) else { throw EngineError.offline }
        let here = try await withNetworkLock {
            if try restoredHere() { return true }
            guard !isOffline else { throw EngineError.offline }
            let reply = try await transport.request("POST", "/tasks/\(id)/restore", [:])
            try applyCommandReply(reply)
            return false
        }
        if here { return task }
        try store.write { db in try db.execute(sql: "DELETE FROM undo_log WHERE seq = ?", arguments: [seq]) }
        return try store.fetch(TaskRecord.self, id: id) ?? task
    }
}
