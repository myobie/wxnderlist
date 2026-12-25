import GRDB
import Testing
@testable import WxCore

/// A transport that fails every request: for testing local-only behaviour.
struct NoServer: ApiTransport {
    func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue {
        throw ApiError(status: 503, body: "offline")
    }
}

struct StoreTests {
    func engine() throws -> SyncEngine {
        let store = try Store()
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        return engine
    }

    @Test func creatingAListAddsItAndAnOwnerMembership() async throws {
        let engine = try engine()
        let list = try await engine.createList(title: "Groceries")
        let store = engine.store

        #expect(try store.lists().map(\.title) == ["Groceries"])
        #expect(try store.memberships(ofList: list.id).first?.role == "owner")
        #expect(try store.pending(.list, list.id)?.kind == .create)
        #expect(list.revision == 0)
    }

    @Test func editsKeepACreateACreateAndBumpTheGeneration() async throws {
        let engine = try engine()
        let list = try await engine.createList(title: "Groceries")
        let task = try await engine.createTask(listID: list.id, title: "Milk")
        try await engine.updateTask(task.id) { $0.title = "Oat milk" }

        let pending = try engine.store.pending(.task, task.id)
        #expect(pending?.kind == .create)
        #expect(pending?.generation == 2)
        #expect(try engine.store.base(.task, task.id) == nil)
    }

    @Test func editingASyncedRowSnapshotsTheBaseOnce() async throws {
        let engine = try engine()
        let store = engine.store
        try store.write { db in
            try ListRecord(id: "l1", revision: 3, title: "Groceries").insert(db)
            try TaskRecord(id: "t1", revision: 5, listID: "l1", title: "Milk", position: "a0").insert(db)
        }

        try await engine.updateTask("t1") { $0.title = "Oat milk" }
        try await engine.updateTask("t1") { $0.starred = true }

        #expect(try store.base(.task, "t1")?["title"] == "Milk")
        #expect(try store.pending(.task, "t1")?.kind == .update)
        #expect(try store.fetch(TaskRecord.self, id: "t1")?.title == "Oat milk")
    }

    @Test func deletingAnUnsyncedTaskLeavesNothingToSend() async throws {
        let engine = try engine()
        let list = try await engine.createList(title: "Groceries")
        let task = try await engine.createTask(listID: list.id, title: "Milk")
        try await engine.deleteTask(task.id)

        #expect(try engine.store.pending(.task, task.id) == nil)
        #expect(try engine.store.tasks(inList: list.id).isEmpty)
    }

    @Test func tasksSortByPositionThenID() async throws {
        let engine = try engine()
        try await engine.setSetting("new_todo_position", "bottom")
        let list = try await engine.createList(title: "Groceries")
        let a = try await engine.createTask(listID: list.id, title: "A")
        let b = try await engine.createTask(listID: list.id, title: "B")
        let c = try await engine.createTask(listID: list.id, title: "C")
        try await engine.moveTask(c.id, toList: list.id, position: try FractionalIndex.keyBetween(a.position, b.position))

        #expect(try engine.store.tasks(inList: list.id).map(\.title) == ["A", "C", "B"])
    }

    /// The device's zone is written only when it differs (no revision churn).
    @Test func adoptTimeZoneWritesOnlyAChange() async throws {
        let engine = try engine()
        let setting = { try engine.store.fetchAll(SettingRecord.self).filter { $0.key == "time_zone" } }

        #expect(try await engine.adoptTimeZone("America/New_York"))
        #expect(try setting().map(\.value) == ["America/New_York"])
        #expect(try await !engine.adoptTimeZone("America/New_York"))
        #expect(try await !engine.adoptTimeZone("Not/A_Zone"))
        #expect(try await !engine.adoptTimeZone(""))
        #expect(try await engine.adoptTimeZone("Europe/Berlin"))
        #expect(try setting().map(\.value) == ["Europe/Berlin"])
    }

    /// A device adds its languages to those already there; only a change is written.
    @Test func adoptLanguagesAddsTheDevices() async throws {
        let engine = try engine()
        let stored = { try engine.store.setting("languages") }

        #expect(try await !engine.adoptLanguages(["en-US", "ja-JP"]))
        #expect(try stored() == "")
        #expect(try await engine.adoptLanguages(["fr-FR", "en"]))
        #expect(try await engine.adoptLanguages(["de-DE"]))
        #expect(try stored() == "de,fr")
        #expect(try await !engine.adoptLanguages(["fr-CA"]))
        #expect(engine.store.dateLanguages(device: ["it-IT", "en"]) == ["de", "fr", "it"])
    }

    @Test func liveUpdatesKeepTheStoredRevision() async throws {
        let engine = try engine()
        let store = engine.store
        try store.write { db in
            try RootRecord(id: "r1", revision: 10).insert(db)
            try ListRecord(id: "l1", revision: 3, title: "Groceries").insert(db)
            try MembershipRecord(
                id: "m1", revision: 4, userID: "me", listID: "l1", role: "owner", canInvite: false,
                status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil
            ).insert(db)
            try TaskRecord(id: "t1", revision: 5, listID: "l1", title: "Milk", position: "a0").insert(db)
        }

        try await engine.applyLive([
            ["type": "task", "id": "t1", "revision": 9, "list_id": "l1", "title": "Oat milk", "position": "a0",
             "starred": false, "completed": false],
            ["type": "task", "id": "t2", "revision": 1, "list_id": "l1", "title": "Bread", "position": "a1",
             "starred": false, "completed": false],
            ["type": "task", "id": "t3", "revision": 1, "list_id": "unknown", "title": "Elsewhere", "position": "a1",
             "starred": false, "completed": false],
        ])

        let t1 = try store.fetch(TaskRecord.self, id: "t1")
        #expect(t1?.title == "Oat milk")
        #expect(t1?.revision == 5)
        #expect(try store.fetch(TaskRecord.self, id: "t2")?.revision == -1)
        #expect(try store.fetch(TaskRecord.self, id: "t3") == nil)

        // Wet paint marks its path so the next walk re-dries it.
        #expect(try store.revision(of: .root, id: "r1") == -1)
        #expect(try store.revision(of: .list, id: "l1") == -1)
        #expect(try store.revision(of: .listMembership, id: "m1") == -1)

        // A late, older copy never overwrites what we know is newer.
        try await engine.applyLive([
            ["type": "task", "id": "t1", "revision": 4, "list_id": "l1", "title": "Stale", "position": "a0",
             "starred": false, "completed": false]
        ])
        #expect(try store.fetch(TaskRecord.self, id: "t1")?.title == "Oat milk")

        try await engine.applyLive([["type": "task", "id": "t1", "gone": true]])
        #expect(try store.fetch(TaskRecord.self, id: "t1") == nil)
    }

    /// Invited, not yet accepted: the list is kept up to date, hidden, its comments and the
    /// rest as well as its to-dos (one rule for both), so accepting shows it as it is.
    @Test func anInvitedListKeepsItsCommentsUpToDate() async throws {
        let engine = try engine()
        let store = engine.store
        try store.write { db in
            try ListRecord(id: "l1", revision: 3, title: "Trip").insert(db)
            try MembershipRecord(
                id: "m1", revision: 4, userID: "me", listID: "l1", role: "editor", canInvite: false,
                status: "pending", invitedByID: "ann", sidebarPosition: "a0", privateFolderID: nil
            ).insert(db)
        }
        try await engine.applyLive([
            ["type": "task", "id": "t1", "revision": 1, "list_id": "l1", "title": "Tent", "position": "a0", "starred": false, "completed": false],
            ["type": "comment", "id": "c1", "revision": 1, "task_id": "t1", "list_id": "l1", "author_id": "ann", "text": "big one"],
            ["type": "comment", "id": "c2", "revision": 1, "task_id": "t9", "list_id": "elsewhere", "author_id": "ann", "text": "not mine"],
        ])
        #expect(try store.fetch(TaskRecord.self, id: "t1") != nil)
        #expect(try store.fetch(CommentRecord.self, id: "c1")?.text == "big one")
        #expect(try store.fetch(CommentRecord.self, id: "c2") == nil)
    }

    /// Set a due day, then clear it before the first write's broadcast arrives:
    /// the late broadcast (of the first write) must not bring the day back,
    /// though a to-do's stored revision doesn't move with write replies.
    @Test func aLateBroadcastOfOurOwnEarlierWriteIsStale() async throws {
        let engine = try engine()
        let store = engine.store
        try store.write { db in
            try RootRecord(id: "r1", revision: 10).insert(db)
            try ListRecord(id: "l1", revision: 3, title: "Trips").insert(db)
            try MembershipRecord(
                id: "m1", revision: 4, userID: "me", listID: "l1", role: "owner", canInvite: false,
                status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil
            ).insert(db)
            try TaskRecord(id: "t1", revision: 1, listID: "l1", title: "Plan the trip", position: "a0").insert(db)
        }
        func task(revision: Int, due: String?) -> JSONValue {
            ["type": "task", "id": "t1", "revision": .number(Double(revision)), "list_id": "l1", "title": "Plan the trip",
             "position": "a0", "starred": false, "completed": false, "due_date": due.map { .string($0) } ?? .null]
        }
        // Our two writes, confirmed: revision 2 set the day, revision 3 cleared it.
        try await engine.updateTask("t1") { $0.dueDate = "2026-12-03" }
        try await engine.applyWriteReply(["changes": [task(revision: 2, due: "2026-12-03")]], for: try #require(try store.pending(.task, "t1")))
        try await engine.updateTask("t1") { $0.dueDate = nil }
        try await engine.applyWriteReply(["changes": [task(revision: 3, due: nil)]], for: try #require(try store.pending(.task, "t1")))
        #expect(try store.fetch(TaskRecord.self, id: "t1")?.dueDate == nil)

        // The first write's broadcast arrives late.
        try await engine.applyLive([task(revision: 2, due: "2026-12-03")])
        #expect(try store.fetch(TaskRecord.self, id: "t1")?.dueDate == nil)

        // Someone else's later change still comes through.
        try await engine.applyLive([task(revision: 4, due: "2026-12-10")])
        #expect(try store.fetch(TaskRecord.self, id: "t1")?.dueDate == "2026-12-10")
    }

    /// A cleared field goes to the server as null: a write that leaves it out
    /// keeps the server's value (clearing a due date, a repeat or who it's
    /// assigned to never synced).
    @Test func clearedFieldsAreSentAsNull() throws {
        let task = TaskRecord(id: "t1", revision: 2, listID: "l1", title: "Plan the trip", position: "a0")
        let json = try task.json()
        for field in ["due_date", "recurrence_type", "recurrence_interval", "assignee_id", "url"] {
            #expect(json[field] == .null, "\(field) isn't sent when it's cleared")
        }
        #expect(json["title"] == "Plan the trip")
        #expect(try TaskRecord.decode(.object(json)).dueDate == nil)
    }

    /// A row saved before mixed lists has no kind: it goes to the server as what
    /// unset means, never null (the column is NOT NULL there), and the backfill
    /// migration fills the stored rows in.
    @Test func anUnsetKindIsSentAsItsMeaning() throws {
        var task = TaskRecord(id: "t1", revision: 2, listID: "l1", title: "Milk", position: "a0")
        task.kindValue = nil
        #expect(try task.json()["kind"] == "todo")
        let list = ListRecord(id: "l1", revision: 3, title: "Groceries")
        // Lists don't send "mixed" any more: every list holds notes, links and files.
        #expect(try list.json()["mixed"] == nil)

        let path = FileManager.default.temporaryDirectory.appendingPathComponent("backfill-\(UUID().uuidString).sqlite").path
        let store = try Store(path: path)
        try store.write { db in
            try list.insert(db)
            try task.insert(db)
            try db.execute(sql: "UPDATE tasks SET kind = NULL; UPDATE lists SET mixed = NULL")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v14 kind and mixed backfill'")
        }
        // Run the migrations again: only the backfill is new.
        let again = try Store(path: path)
        #expect(try again.read { try String.fetchOne($0, sql: "SELECT kind FROM tasks") } == "todo")
    }

    @Test func liveUpdatesForListsWeCantSeeAreIgnored() async throws {
        let engine = try engine()
        let store = engine.store
        try await engine.applyLive([
            ["type": "list", "id": "l9", "revision": 2, "title": "Not mine", "position": "a0", "is_inbox": false],
            ["type": "task", "id": "t9", "revision": 2, "list_id": "l9", "title": "Nope", "position": "a0",
             "starred": false, "completed": false],
        ])
        #expect(try store.fetch(ListRecord.self, id: "l9") == nil)
        #expect(try store.fetch(TaskRecord.self, id: "t9") == nil)
    }

    @Test func uuidv7SortsByCreationTime() {
        let early = UUIDv7.generate(now: Date(timeIntervalSince1970: 1_000))
        let late = UUIDv7.generate(now: Date(timeIntervalSince1970: 2_000))
        #expect(early < late)
        #expect(early.count == 36)
        #expect(Array(early)[14] == "7")
    }

    @Test func uuidv7sInTheSameMillisecondKeepTheirOrder() {
        // All in one millisecond, later than any other test's (they run alongside and share the counter).
        let now = Date(timeIntervalSince1970: 32_503_680_000)
        defer { UUIDv7.resetCounter() }
        let ids = (0..<1500).map { _ in UUIDv7.generate(now: now) }
        #expect(ids == ids.sorted())
        #expect(Set(ids).count == ids.count)
        #expect(ids.allSatisfy { Array($0)[14] == "7" && "89ab".contains(Array($0)[19]) })
    }
}

import Foundation
