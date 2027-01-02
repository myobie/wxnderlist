import Foundation
import GRDB
import Testing
@testable import WxCore

/// Answers as the server does for a list's to-dos and their Trash (`Wx.Trash`); says no when told to.
private actor TrashServer: ApiTransport {
    var rows: [String: [String: JSONValue]] = [:]
    var refusing: ApiError?
    var requests: [String] = []
    var refusingDeletes = false
    func refuse(_ error: ApiError?) { refusing = error }
    func refuseDeletes() { refusingDeletes = true }
    func forget(_ id: String) { rows[id] = nil }
    func change(_ id: String, _ key: String, _ value: JSONValue) {
        rows[id]![key] = value
        rows[id]!["revision"] = .number(Double(rows[id]!["revision"]!.intValue! + 1))
    }

    func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue {
        requests.append("\(method) \(path)")
        let parts = path.split(separator: "/").map(String.init)
        if refusingDeletes, method == "DELETE" { throw ApiError(status: 403, body: ["error": "forbidden"]) }
        if let refusing, parts.last == "restore" { throw refusing }
        func reply(_ id: String) -> JSONValue { ["object": .object(rows[id]!), "changes": [.object(rows[id]!)]] }
        if method == "POST", parts.count == 1 {
            let id = params["id"]!.stringValue!
            rows[id] = params.objectValue!.merging(["type": .string(parts[0] == "lists" ? "list" : "task"), "revision": 1]) { $1 }
            return reply(id)
        }
        let id = parts[1]
        guard let row = rows[id] else { throw ApiError(status: 404, body: ["error": "not_found"]) }
        let next = JSONValue.number(Double(row["revision"]!.intValue! + 1))
        if parts.last == "restore" {
            if row["deleted_at"] != nil { rows[id]!["deleted_at"] = nil; rows[id]!["revision"] = next }
            return reply(id)
        }
        guard row["deleted_at"] == nil else { throw ApiError(status: 404, body: ["error": "not_found"]) }
        if method == "DELETE" {
            rows[id]!["deleted_at"] = "2026-12-13T00:00:00.000000Z"
            rows[id]!["deleted_by_id"] = "me"
        } else { rows[id]!.merge(params.objectValue!) { $1 } }
        rows[id]!["revision"] = next
        return reply(id)
    }
}

@Suite struct TrashTests {
    private func start() async throws -> (SyncEngine, TrashServer, TaskRecord) {
        let server = TrashServer()
        let e = try SyncEngine(store: Store(), transport: server, userID: "me")
        let list = try await e.createList(title: "Trip")
        let task = try await e.createTask(listID: list.id, title: "Pack")
        try await e.pushPending()
        return (e, server, task)
    }
    private func titles(_ e: SyncEngine) throws -> [String] { try e.store.trash().map(\.title) }

    @Test("An app from before the Trash, updated with changes it hasn't sent: nothing is lost, they arrive, and everything is read again")
    func anOlderStore() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wx-trash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("store.sqlite").path
        let server = TrashServer()
        var ids: [String] = []
        do {
            let e = try SyncEngine(store: Store(path: path), transport: server, userID: "me")
            let list = try await e.createList(title: "Trip")
            for title in ["Pack", "Book", "Call"] { ids.append(try await e.createTask(listID: list.id, title: title).id) }
            try await e.pushPending()
            // Offline: one changed, one deleted, one new.
            try await e.updateTask(ids[0]) { $0.title = "Pack light" }
            try await e.deleteTask(ids[1])
            ids.append(try await e.createTask(listID: list.id, title: "Tickets").id)
        }
        // As the older app left it.
        let db = try DatabaseQueue(path: path)
        func undo(_ db: DatabaseQueue) throws { try db.write { db in try db.execute(sql: "DROP TRIGGER trash_back; DROP TABLE trash; DELETE FROM grdb_migrations WHERE identifier = 'v35 trash'") } }
        try undo(db)
        func rows(_ db: some DatabaseReader, _ sql: String) throws -> [String] { try db.read { try Row.fetchAll($0, sql: sql).map(\.description) } }
        let kept = ["SELECT id, title, position, list_id FROM tasks ORDER BY id", "SELECT * FROM pending ORDER BY seq", "SELECT * FROM bases ORDER BY entity_id", "SELECT id, title FROM lists"]
        let before = try kept.map { try rows(db, $0) }
        #expect(before[0].count == 3 && before[1].count == 3)
        try db.close()

        let store = try Store(path: path)
        let updated = try DatabaseQueue(path: path)
        #expect(try kept.map { try rows(updated, $0) } == before)
        #expect(try store.read { try Int.fetchAll($0, sql: "SELECT revision FROM lists") } == [-1])
        #expect(try store.read { try Int.fetchOne($0, sql: "SELECT revision FROM tasks WHERE id = ?", arguments: [ids[3]]) } == 0)
        try updated.close()

        try await SyncEngine(store: store, transport: server, userID: "me").pushPending()
        #expect(try !store.hasPending())
        let sent = await server.rows
        #expect(sent[ids[0]]?["title"] == "Pack light" && sent[ids[1]]?["deleted_at"] != nil && sent[ids[2]]?["title"] == "Call" && sent[ids[3]]?["title"] == "Tickets")
    }

    @Test("Deleted, it's in the Trash and nowhere else; put back, it's where it was")
    func thereAndBack() async throws {
        let (e, server, task) = try await start()
        try await e.deleteTask(task.id)
        for sent in [false, true] {
            if sent { try await e.pushPending() }
            let item = try #require(try e.store.trash().first)
            #expect(item.title == "Pack" && item.kind == .task && item.listID == task.listID && item.deletedByID == "me")
            #expect(try e.store.tasks(inList: task.listID).isEmpty)
            #expect(try e.store.smartList(.all).isEmpty)
        }
        try await e.putBack(task.id)
        // At once, before the server has heard.
        #expect(try titles(e) == [])
        #expect(try e.store.tasks(inList: task.listID).map(\.position) == [task.position])
        try await e.pushPending()
        #expect(await server.rows[task.id]?["deleted_at"] == nil)
        #expect(try e.store.hasPending() == false)
    }

    @Test("Offline all along: deleted and put back, the server never hears of it")
    func neverSent() async throws {
        let (e, server, task) = try await start()
        await e.setOffline(true)
        try await e.updateTask(task.id) { $0.title = "Pack light" }
        try await e.deleteTask(task.id)
        try await e.putBack(task.id)
        await e.setOffline(false)
        try await e.pushPending()
        #expect(await server.rows[task.id]?["title"] == "Pack light")
        #expect(await server.requests.contains("DELETE /tasks/\(task.id)") == false)
    }

    @Test("Put back offline, then changed: both arrive, and someone's change meanwhile is kept")
    func changedAfterPuttingBack() async throws {
        let (e, server, task) = try await start()
        try await e.deleteTask(task.id)
        try await e.pushPending()
        await e.setOffline(true)
        try await e.putBack(task.id)
        try await e.updateTask(task.id) { $0.title = "Pack light" }
        await server.change(task.id, "starred", true)
        await e.setOffline(false)
        try await e.pushPending()
        let row = try #require(await server.rows[task.id])
        #expect(row["title"] == "Pack light" && row["starred"] == true && row["deleted_at"] == nil)
        #expect(try e.store.fetch(TaskRecord.self, id: task.id)?.starred == true)
        #expect(try e.store.hasPending() == false)
    }

    @Test("Put back and deleted again before anything was sent: it never left the Trash")
    func deletedAgain() async throws {
        let (e, server, task) = try await start()
        try await e.deleteTask(task.id)
        try await e.pushPending()
        let before = await server.requests.count
        try await e.putBack(task.id)
        try await e.deleteTask(task.id)
        #expect(try titles(e) == ["Pack"])
        try await e.pushPending()
        #expect(await server.requests.count == before)
        #expect(try titles(e) == ["Pack"])
    }

    @Test("Refused (the list is full): back in the Trash. Deleted for good meanwhile: gone")
    func refused() async throws {
        let (e, server, task) = try await start()
        try await e.deleteTask(task.id)
        try await e.pushPending()
        await server.refuse(ApiError(status: 422, body: ["error": "invalid", "message": "This list is full"]))
        try await e.putBack(task.id)
        try await e.pushPending()
        #expect(try titles(e) == ["Pack"])
        #expect(try e.store.tasks(inList: task.listID).isEmpty)

        await server.refuse(nil)
        await server.forget(task.id)
        try await e.putBack(task.id)
        try await e.pushPending()
        #expect(try titles(e) == [])
        #expect(try e.store.tasks(inList: task.listID).isEmpty)
        #expect(try e.store.hasPending() == false)
    }

    @Test("A to-do the server never had can be put back, and deleted for good without it")
    func onlyHere() async throws {
        let (e, server, task) = try await start()
        await e.setOffline(true)
        let new = try await e.createTask(listID: task.listID, title: "New")
        try await e.deleteTask(new.id)
        #expect(try titles(e) == ["New"])
        try await e.putBack(new.id)
        #expect(try e.store.pending(.task, new.id)?.kind == .create)
        try await e.deleteTask(new.id)
        try await e.deleteForGood(new.id)
        #expect(try titles(e) == [])
        #expect(await server.rows[new.id] == nil)
        // One the server has needs it.
        try await e.deleteTask(task.id)
        await #expect(throws: SyncEngine.EngineError.self) { try await e.deleteForGood(task.id) }
        #expect(try titles(e) == ["Pack"])
    }

    @Test("A delete the server refuses: the list is back, and not in the Trash too")
    func refusedDelete() async throws {
        let (e, server, task) = try await start()
        await server.refuseDeletes()
        try await e.deleteList(task.listID)
        #expect(try titles(e) == ["Trip"])
        try await e.pushPending()
        #expect(try titles(e) == [])
        #expect(try e.store.fetch(ListRecord.self, id: task.listID)?.title == "Trip")
    }

    @Test("What's left of a list I can't open any more goes, every kind of it")
    func orphans() async throws {
        let store = try Store()
        try store.write { db in
            try SubtaskRecord(id: "s", revision: 1, taskID: "t", listID: "gone", title: "Socks", completed: false, position: "a0", createdByID: nil).insert(db)
            try SyncEngine.pruneOrphans(db, me: "me")
        }
        #expect(try store.fetchAll(SubtaskRecord.self).isEmpty)
    }

    @Test("Days left count down to one, and what the server is about to delete isn't shown")
    func days() async throws {
        let (e, _, task) = try await start()
        try await e.deleteTask(task.id)
        let item = try #require(try e.store.trash().first)
        let day = 86_400.0
        #expect(item.daysLeft(30, now: item.deletedAt) == 30)
        #expect(item.daysLeft(30, now: item.deletedAt.addingTimeInterval(day * 1.5)) == 29)
        #expect(item.daysLeft(30, now: item.deletedAt.addingTimeInterval(day * 29.9)) == 1)
        #expect(item.daysLeft(nil) == nil)
        let later = item.deletedAt.addingTimeInterval(day * 31)
        #expect(try e.store.trash(now: later).count == 1)
        try e.store.setMeta(Store.trashDaysKey, "30")
        #expect(try e.store.trash(now: later).isEmpty)
    }

    @Test("A live update of a deleted to-do puts it in the Trash; one that's gone for good takes it out")
    func live() async throws {
        let (e, server, task) = try await start()
        var object = try #require(await server.rows[task.id])
        object["deleted_at"] = "2026-12-13T00:00:00.000000Z"
        object["deleted_by_id"] = "ben"
        object["revision"] = 2
        try await e.applyLive([.object(object)])
        #expect(try e.store.trash().map(\.deletedByID) == ["ben"])
        #expect(try e.store.tasks(inList: task.listID).isEmpty)
        try await e.applyLive([["type": "task", "id": .string(task.id), "gone": true]])
        #expect(try titles(e) == [])
    }
}
