import Foundation
import Testing
@testable import WxCore

/// `wx mcp` offers the same tools as the server's remote MCP and answers with
/// the same shapes (fixtures/mcp_tools.json; server/test/wx_web/mcp_test.exs
/// checks the server against the same file).
struct MCPAnswersTests {
    let fixture: JSONValue = try! Fixtures.load("mcp_tools.json", as: JSONValue.self)

    func shape(_ name: String) -> Set<String> { Set(fixture["shapes"]?[name]?.arrayValue?.compactMap(\.stringValue) ?? []) }
    func keys(_ value: JSONValue?) -> Set<String> { Set(value?.objectValue?.keys.map { $0 } ?? []) }

    @Test func theToolsAreTheServers() throws {
        let tools = try #require(fixture["tools"]?.arrayValue)
        #expect(MCPTools.all.map(\.name) == tools.compactMap { $0["name"]?.stringValue })
        for (mine, theirs) in zip(MCPTools.all.map(\.definition), tools) {
            #expect(mine == theirs, "\(theirs["name"]?.stringValue ?? "?")")
        }
        #expect(!MCPTools.offered(toAgent: false, chats: true).contains { $0.name == "work_queue" || $0.name == "claim" })
        #expect(MCPTools.offered(toAgent: true, chats: true).count == tools.count)
        // Without chats in lists (LIST_CHAT off), none of their tools.
        #expect(Set(MCPTools.all.map(\.name)).subtracting(MCPTools.offered(toAgent: true, chats: false).map(\.name)) == MCPTools.chatOnly)
    }

    @Test func timesAreUTCToTheMillisecond() throws {
        for pair in try #require(fixture["times"]?.arrayValue) {
            let given = pair.arrayValue?[0].stringValue, wanted = pair.arrayValue?[1] ?? .null
            #expect(MCPAnswers.iso(given) == wanted, "\(given ?? "nil")")
        }
        // A time with an offset is moved to UTC.
        #expect(MCPAnswers.iso("2026-12-05T10:30:00.250+01:00") == "2026-12-05T09:30:00.250Z")
    }

    /// Rows keep the server's created_at and updated_at from the wire.
    @Test func rowsKeepTheServersTimes() throws {
        let store = try Store(path: nil)
        let wire: JSONValue = [
            "type": "task", "id": "t1", "revision": 3, "list_id": "l1", "title": "Pack", "position": "a0", "starred": false, "completed": false,
            "created_at": "2026-12-05T09:30:00.123456Z", "updated_at": "2026-12-05T10:00:00.000001Z", "deleted_at": .null,
        ]
        try store.write { db in try SyncEngine.storeServerObject(db, wire, keepRevision: false) }
        let task = try #require(try store.fetch(TaskRecord.self, id: "t1"))
        #expect(task.createdAt == "2026-12-05T09:30:00.123456Z")
        #expect(task.updatedAt == "2026-12-05T10:00:00.000001Z")
    }

    let t0 = "2026-12-05T09:30:00.123456Z"

    func store() throws -> Store {
        let store = try Store(path: nil)
        try store.setMeta("user_id", "ann")
        try store.write { db in
            try UserRecord(id: "ann", revision: 1, rootID: nil, name: "Ann", email: "ann@x", avatarKey: nil, kind: "person", ownerID: nil).insert(db)
            try UserRecord(id: "bob", revision: 1, rootID: nil, name: "Bob", email: "bob@x", avatarKey: nil, kind: "person", ownerID: nil).insert(db)
            var inbox = ListRecord(id: "inbox", revision: 1, title: "inbox", position: "a0", isInbox: true, createdByID: "ann")
            inbox.createdAt = t0
            try inbox.insert(db)
            var trip = ListRecord(id: "l1", revision: 1, title: "Trip", position: "a1", createdByID: "ann")
            trip.createdAt = t0
            trip.updatedAt = t0
            try trip.insert(db)
            try MembershipRecord(id: "m0", revision: 1, userID: "ann", listID: "inbox", role: "owner", canInvite: true, status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil).insert(db)
            try MembershipRecord(id: "m1", revision: 1, userID: "ann", listID: "l1", role: "owner", canInvite: true, status: "accepted", invitedByID: nil, sidebarPosition: "a1", privateFolderID: nil).insert(db)
            try MembershipRecord(id: "m2", revision: 1, userID: "bob", listID: "l1", role: "viewer", canInvite: false, status: "accepted", invitedByID: "ann", sidebarPosition: "a0", privateFolderID: nil).insert(db)

            var task = TaskRecord(id: "t1", revision: 1, listID: "l1", title: "Book hotel", position: "a0", starred: true, dueDate: "2026-12-24",
                                  recurrenceType: "week", recurrenceInterval: 2, completed: true, completedAt: t0, completedByID: "bob",
                                  assigneeID: "bob", assignedByID: "ann", createdByID: "ann")
            task.assignedAt = t0
            task.createdAt = t0
            task.updatedAt = t0
            try task.insert(db)
            try TaskRecord(id: "t2", revision: 1, listID: "l1", title: "Tickets", position: "a1", createdByID: "ann").insert(db)
            try ReminderRecord(id: "r1", revision: 1, userID: "ann", taskID: "t1", remindAt: "2026-12-23T08:00:00Z").insert(db)
            var sub = SubtaskRecord(id: "s1", revision: 1, taskID: "t1", listID: "l1", title: "passport", completed: true, position: "a0", createdByID: "ann")
            sub.createdAt = t0
            try sub.insert(db)
            try SubtaskRecord(id: "s2", revision: 1, taskID: "t1", listID: "l1", title: "charger", completed: false, position: "a1", createdByID: "ann").insert(db)
            try NoteRecord(id: "n1", revision: 1, taskID: "t1", listID: "l1", body: Data(), plainText: "- [ ] socks", checklist: [ChecklistItem(text: "socks", checked: false)],
                           checklistTotal: 1, checklistDone: 0, createdByID: "ann").insert(db)
            try FileRecord(id: "f1", revision: 1, taskID: "t1", listID: "l1", uploaderID: "bob", name: "plan.pdf", contentType: "application/pdf", byteSize: 5, state: "pending").insert(db)
            try LinkRecord(id: "k1", revision: 1, taskID: "t1", listID: "l1", url: "https://example.com", title: "Packing list", position: "a0", createdByID: "ann").insert(db)
            try ItemLinkRecord(id: "i1", revision: 1, taskID: "t1", otherTaskID: "t2", listID: "l1", createdByID: "ann").insert(db)
            try PageRecord(id: "p1", revision: 1, taskID: "t1", listID: "l1", body: Data(), plainText: "Plan", createdByID: "ann").insert(db)
            for i in 1...105 {
                try CommentRecord(id: String(format: "c%03d", i), revision: 1, taskID: "t1", listID: "l1", authorID: i == 1 ? "bob" : "ann", text: "c\(i)", editedAt: nil).insert(db)
            }
        }
        return store
    }

    @Test func toDosHaveTheServersFields() throws {
        let store = try store()
        let answers = try MCPAnswers(store: store)
        let task = try #require(try store.fetch(TaskRecord.self, id: "t1"))
        let t = try answers.task(task)
        #expect(keys(t) == shape("task"))
        #expect(keys(t["counts"]) == shape("counts"))
        // Its old note row isn't counted: notes are gone.
        #expect(t["counts"] == ["subtasks": 2, "subtasks_done": 1, "comments": 105, "links": 1, "files": 1])
        #expect(t["list"] == "Trip" && t["kind"] == "todo" && t["repeats"] == "every 2 week")
        #expect(t["completed_by"] == "Bob" && t["completed_by_id"] == "bob" && t["assigned_to"] == "Bob" && t["assigned_by"] == "Ann" && t["created_by"] == "Ann")
        #expect(t["created_at"] == "2026-12-05T09:30:00.123Z" && t["completed_at"] == "2026-12-05T09:30:00.123Z")
        #expect(t["reminder"] == "2026-12-23T08:00:00.000Z")

        // Nothing set: null, not made up.
        let open = try answers.task(try #require(try store.fetch(TaskRecord.self, id: "t2")))
        #expect(open["completed_at"] == .null && open["assigned_to"] == .null && open["due_date"] == .null && open["repeats"] == .null && open["created_at"] == .null)
        #expect(keys(open) == shape("task"))
    }

    @Test func aToDoInFull() throws {
        let store = try store()
        let d = try MCPAnswers(store: store).detail(try #require(try store.fetch(TaskRecord.self, id: "t1")))
        #expect(keys(d) == shape("task").union(shape("task_detail")).union(["comments_truncated"]))
        #expect(keys(d["page"]) == shape("page") && d["page"]?["text"] == "Plan")
        for (key, name) in [("subtasks", "subtask"), ("comments", "comment"), ("files", "file"), ("links", "link"), ("related", "related")] {
            let items = try #require(d[key]?.arrayValue)
            #expect(!items.isEmpty, "\(key)")
            for item in items { #expect(keys(item) == shape(name), "\(key)") }
        }
        let comments = try #require(d["comments"]?.arrayValue)
        #expect(comments.count == 100 && comments.first?["text"] == "c6" && comments.last?["text"] == "c105")
        #expect(d["comments_truncated"] == true)
        #expect(d["subtasks"]?.arrayValue?.map { $0["title"] } == ["passport", "charger"])
        #expect(d["files"]?.arrayValue?.first?["uploaded_by"] == "Bob")
        #expect(d["related"]?.arrayValue?.first?["title"] == "Tickets")
    }

    @Test func listsHaveTheServersFields() throws {
        let store = try store()
        let answers = try MCPAnswers(store: store)
        let all = try answers.lists()
        #expect(keys(all) == shape("lists"))
        let lists = try #require(all["lists"]?.arrayValue)
        #expect(lists.map { $0["title"] } == ["Inbox", "Trip"])
        for l in lists { #expect(keys(l) == shape("list")) }
        let trip = lists[1]
        #expect(trip["shared"] == true && trip["member_count"] == 2 && trip["my_role"] == "owner" && trip["open"] == 1 && trip["completed"] == 1)
        #expect(trip["owner"] == ["id": "ann", "name": "Ann"] && trip["folder"] == .null && trip["created_at"] == "2026-12-05T09:30:00.123Z")
        #expect(lists[0]["shared"] == false)
        for s in all["smart_lists"]?.arrayValue ?? [] { #expect(keys(s) == shape("smart_list")) }
        #expect(all["smart_lists"]?.arrayValue?.map { $0["name"] } == ["today", "tomorrow", "starred", "assigned"])

        let one = try answers.listDetail(try #require(try store.fetch(ListRecord.self, id: "l1")))
        #expect(keys(one) == shape("list").union(shape("list_detail")))
        #expect(one["members"] == [
            ["id": "ann", "name": "Ann", "kind": "person", "role": "owner", "via": "list"],
            ["id": "bob", "name": "Bob", "kind": "person", "role": "viewer", "via": "list"],
        ])
    }

    /// Due today and overdue are reckoned in the device's zone, which each to-do names; completed ones are neither.
    @Test func dueTodayAndOverdueInMyZone() throws {
        let store = try store()
        try store.write { db in
            try TaskRecord(id: "t3", revision: 1, listID: "l1", title: "Call", position: "a2", dueDate: "2026-12-04").insert(db)
            try TaskRecord(id: "t4", revision: 1, listID: "l1", title: "Pay", position: "a3", dueDate: "2026-12-05").insert(db)
            try TaskRecord(id: "t5", revision: 1, listID: "l1", title: "Paid", position: "a4", dueDate: "2026-12-04", completed: true).insert(db)
        }
        // 2026-12-06 03:00 UTC is still the 5th in New York.
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let answers = try MCPAnswers(store: store, timeZone: zone, now: Date(timeIntervalSince1970: 1_796_526_000))
        let byID = Dictionary(uniqueKeysWithValues: try answers.tasks(try ["t2", "t3", "t4", "t5"].map { try #require(try store.fetch(TaskRecord.self, id: $0)) }).map { ($0["id"]?.stringValue ?? "", $0) })
        #expect(byID["t3"]?["overdue"] == true && byID["t3"]?["due_today"] == false)
        #expect(byID["t4"]?["due_today"] == true && byID["t4"]?["overdue"] == false)
        #expect(byID["t5"]?["overdue"] == false && byID["t5"]?["due_today"] == false)
        #expect(byID["t2"]?["overdue"] == false && byID["t2"]?["due_today"] == false)
        #expect(byID.values.allSatisfy { $0["time_zone"] == "America/New_York" })
        // In UTC it's already the 6th.
        let utc = try MCPAnswers(store: store, timeZone: try #require(TimeZone(identifier: "UTC")), now: Date(timeIntervalSince1970: 1_796_526_000))
        #expect(try utc.task(try #require(try store.fetch(TaskRecord.self, id: "t4")))["overdue"] == true)
    }

    @Test func searchByWordsFiltersOrBoth() throws {
        let store = try store()
        try store.write { db in
            var note = TaskRecord(id: "t3", revision: 1, listID: "l1", title: "Hotel ideas", position: "a2", starred: true, dueDate: "2026-12-10")
            note.kind = .page
            try note.insert(db)
            try TaskRecord(id: "t4", revision: 1, listID: "inbox", title: "Pay rent", position: "a0", dueDate: "2026-12-01", assigneeID: "ann").insert(db)
        }
        let answers = try MCPAnswers(store: store)
        func ids(_ a: [String: JSONValue], listID: String? = nil) throws -> [String] { try answers.search(a, listID: listID).map(\.id) }

        #expect(throws: MCPError.self) { try ids([:]) }
        #expect(throws: MCPError.self) { try ids(["status": "done"]) }
        #expect(throws: MCPError.self) { try ids(["due_before": "next week"]) }
        #expect(throws: MCPError.self) { try ids(["kind": "task"]) }
        // Open only unless asked: t1 is completed.
        #expect(try ids(["status": "open"]) == ["t4", "t2", "t3"])
        #expect(try ids(["status": "completed"]) == ["t1"])
        #expect(Set(try ids(["status": "all"])) == ["t1", "t2", "t3", "t4"])
        #expect(try ids(["starred": true]) == ["t3"])
        #expect(try ids(["assigned_to": "me"]) == ["t4"])
        #expect(try ids(["assigned_to": "bob", "status": "all"]) == ["t1"])
        #expect(try ids(["due_before": "2026-12-01"]) == ["t4"])
        #expect(try ids(["due_after": "2026-12-01", "due_before": "2026-12-31"]) == ["t4", "t3"])
        #expect(try ids(["due_after": "2026-12-02", "status": "all"]) == ["t3", "t1"])
        #expect(try ids(["kind": "page"]) == ["t3"])
        #expect(try ids(["kind": "note"]) == ["t3"])  // what a page item was called
        #expect(try ids(["kind": "todo"]) == ["t4", "t2"])
        #expect(try ids(["list_id": "l1"], listID: "l1") == ["t2", "t3"])
        // Words and filters together.
        #expect(try ids(["query": "hotel"]) == ["t3"])
        #expect(Set(try ids(["query": "hotel", "status": "all", "starred": true])) == ["t1", "t3"])
        #expect(try ids(["query": "hotel", "status": "completed"]) == ["t1"])
        #expect(try ids(["query": "hotel", "kind": "todo"]).isEmpty)
    }

    @Test func searchByHashtag() throws {
        let store = try store()
        try store.write { db in
            try TaskRecord(id: "t5", revision: 1, listID: "l1", title: "Oat milk #Groceries", position: "a5").insert(db)
            try TaskRecord(id: "t6", revision: 1, listID: "l1", title: "Not a tag: x#groceries, #groceries-list", position: "a6").insert(db)
            // A to-do's writing is its page: its hashtags and words count too.
            try TaskRecord(id: "t7", revision: 1, listID: "l1", title: "Soap", position: "a7").insert(db)
            try PageRecord(id: "p7", revision: 1, taskID: "t7", listID: "l1", body: Data(), plainText: "From the shop\n#groceries #home", createdByID: "ann").insert(db)
        }
        let answers = try MCPAnswers(store: store)
        func ids(_ a: [String: JSONValue]) throws -> [String] { try answers.search(a, listID: nil).map(\.id) }

        #expect(try ids(["tag": "#groceries"]) == ["t5", "t7"])
        #expect(try ids(["tag": "GROCERIES"]) == ["t5", "t7"])
        #expect(try ids(["tag": "home"]) == ["t7"])
        #expect(try ids(["query": "shop"]) == ["t7"])
        #expect(try ids(["tag": "groceries-list"]) == ["t6"])
        #expect(try ids(["tag": "nope"]).isEmpty)
        #expect(throws: MCPError.self) { try ids(["tag": "two words"]) }
        #expect(try store.tags() == ["groceries", "groceries-list", "home"])
    }

    @Test func whatsInTheTrash() throws {
        let store = try store()
        let list = try #require(try store.lists().first)
        try store.write { db in
            var json = try TaskRecord(id: "gone", revision: 1, listID: list.id, title: "Ideas", position: "a0").json()
            json["kind"] = "page"
            try Store.putInTrash(db, id: "gone", type: .task, listID: list.id, title: "Ideas", count: nil, revision: 1, at: "2026-12-10T12:00:00Z", by: "ann", object: json, prior: nil)
            try Store.putInTrash(db, id: "home", type: .folder, listID: nil, title: "Home", count: 2, revision: 1, at: "2026-12-09T12:00:00Z", by: "ann", object: nil, prior: nil)
        }
        let trash = try MCPAnswers(store: store).trash()
        for t in trash { #expect(keys(t) == shape("trashed")) }
        #expect(trash.map { $0["kind"] } == ["page", "folder"])
        #expect(trash[1]["about"] == "Folder with 2 lists · Deleted by you" && trash[1]["can_put_back"] == true)
    }

    @Test func invitationsToListsAndFolders() throws {
        let store = try store()
        try store.write { db in
            try ListRecord(id: "l2", revision: 1, title: "Groceries", position: "a2", createdByID: "bob").insert(db)
            try MembershipRecord(id: "0190a000-0000-7000-8000-000000000001", revision: 1, userID: "ann", listID: "l2", role: "editor", canInvite: false, status: "pending", invitedByID: "bob", sidebarPosition: "a2", privateFolderID: nil).insert(db)
            try SharedFolderRecord(id: "sf1", revision: 1, title: "Family", createdByID: "bob").insert(db)
            try FolderMembershipRecord(id: "0190a000-0000-7000-8000-000000000002", revision: 1, userID: "ann", sharedFolderID: "sf1", role: "viewer", canInvite: false, status: "pending", invitedByID: "bob", sidebarPosition: "a3").insert(db)
        }
        let answers = try MCPAnswers(store: store)
        let invitations = try answers.invitations()
        #expect(invitations.count == 2)
        for i in invitations { #expect(keys(i) == shape("invitation")) }
        #expect(invitations[0]["kind"] == "list" && invitations[0]["title"] == "Groceries" && invitations[0]["list_id"] == "l2" && invitations[0]["folder_id"] == .null)
        #expect(invitations[0]["role"] == "editor" && invitations[0]["invited_by"] == "Bob" && invitations[0]["invited_by_id"] == "bob")
        #expect(invitations[0]["invited_at"]?.stringValue?.hasSuffix("Z") == true)
        #expect(invitations[1]["kind"] == "folder" && invitations[1]["title"] == "Family" && invitations[1]["folder_id"] == "sf1" && invitations[1]["list_id"] == .null)
        #expect(try answers.lists()["invitations"] == 2)
    }

    /// Shared through its folder counts; a folder with only me and my own agent in it doesn't.
    @Test func aListInASharedFolderIsShared() throws {
        let store = try store()
        func join(_ id: String, _ user: String, _ folder: String) -> FolderMembershipRecord {
            FolderMembershipRecord(id: id, revision: 1, userID: user, sharedFolderID: folder, role: user == "ann" ? "owner" : "editor", canInvite: false, status: "accepted", invitedByID: nil, sidebarPosition: "a3")
        }
        try store.write { db in
            try UserRecord(id: "helper", revision: 1, name: "Helper", email: "helper@example.com", kind: "agent", ownerID: "ann").insert(db)
            for (folder, list, other) in [("sf1", "l8", "bob"), ("sf2", "l9", "helper")] {
                try SharedFolderRecord(id: folder, revision: 1, title: folder, createdByID: "ann").insert(db)
                try ListRecord(id: list, revision: 1, title: list, position: "a5", sharedFolderID: folder, createdByID: "ann").insert(db)
                try join("\(folder)-ann", "ann", folder).insert(db)
                try join("\(folder)-\(other)", other, folder).insert(db)
            }
        }
        let answers = try MCPAnswers(store: store)
        let family = try answers.list(try #require(try store.fetch(ListRecord.self, id: "l8")))
        #expect(family["shared"] == true && family["member_count"] == 2)
        let mine = try answers.list(try #require(try store.fetch(ListRecord.self, id: "l9")))
        #expect(mine["shared"] == false && mine["member_count"] == 2)
    }

    @Test func activityAndWorkQueueShapes() throws {
        let entries: [JSONValue] = [[
            "id": "h1", "at": "2026-12-05T09:30:00.123456Z", "actor": "Ann [agent]", "actor_id": "ann", "action": "updated", "entity": "task",
            "entity_id": "t1", "task_id": "t1", "list_id": "l1", "text": "renamed the to-do",
            "changes": [["field": "title", "from": .string(String(repeating: "x", count: 400)), "to": "Pack"]],
        ]]
        let activity = MCPAnswers.activity(entries + entries, limit: 1)
        let entry = try #require(activity["activity"]?.arrayValue?.first)
        #expect(activity["activity"]?.arrayValue?.count == 1)
        #expect(keys(entry) == shape("activity") && entry["at"] == "2026-12-05T09:30:00.123Z")
        let change = try #require(entry["changes"]?.arrayValue?.first)
        #expect(keys(change) == shape("change") && change["from"]?.stringValue?.count == 301)

        let store = try store()
        let item = AgentWorkItem(["task_id": "t1", "title": "Book hotel", "list": "Trip", "trigger": "comment:c001", "reason": "You were mentioned in a comment.",
                                   "comment": ["id": "c001", "text": "c1", "author": "Bob"], "session_url": .null])
        let answer = try MCPAnswers(store: store).workItem(item)
        #expect(keys(answer) == shape("work_item") && keys(answer["comment"]) == shape("comment"))
        #expect(answer["list_id"] == "l1" && answer["comment"]?["author_id"] == "bob" && answer["task_created_at"] == "2026-12-05T09:30:00.123Z")
    }

    @Test func aListsChat() throws {
        let store = try store()
        let list = try #require(try store.fetch(ListRecord.self, id: "l1"))
        try store.write { db in
            for n in 1...3 {
                try MessageRecord(id: "n0\(n)", revision: 1, createdAt: "2026-12-29T10:00:0\(n).123456Z", listID: "l1", authorID: n == 3 ? "bob" : "ann", text: "m\(n)", answersID: n == 3 ? "n01" : nil).insert(db)
            }
        }
        let answers = try MCPAnswers(store: store)
        let latest = try answers.chat(list, limit: 2, before: nil)
        #expect(keys(latest) == Set(fixture["answers"]?["chat"]?.arrayValue?.compactMap(\.stringValue) ?? []))
        let messages = try #require(latest["messages"]?.arrayValue)
        #expect(messages.map { $0["text"] } == ["m2", "m3"] && latest["more"] == true)
        #expect(keys(messages[1]) == shape("message") && messages[1]["answers"] == "n01" && messages[1]["author"] == "Bob" && messages[1]["created_at"] == "2026-12-29T10:00:03.123Z")
        let older = try answers.chat(list, limit: 2, before: "n02")
        #expect(older["messages"]?.arrayValue?.map { $0["text"] } == ["m1"] && older["more"] == false)

        let item = ChatWorkItem(["message_id": "n01", "list_id": "l1", "list": "Trip", "text": "@Claude hi", "author": "Ann", "author_id": "ann", "at": "2026-12-29T10:00:01.123456Z", "reason": "r"])
        #expect(keys(answers.chatItem(item)) == shape("chat_item") && answers.chatItem(item)["at"] == "2026-12-29T10:00:01.123Z")
    }

    /// The file tool answers as the server's does: a picture as an image, text as text,
    /// another file embedded, and too big for the answer means a download address.
    @Test func fileContentsByKind() throws {
        func file(_ name: String, _ type: String, _ bytes: Int) -> FileRecord {
            FileRecord(id: "f1", revision: 1, taskID: "t1", listID: "l1", uploaderID: "u", name: name, contentType: type, byteSize: bytes, state: "ready")
        }
        let png = Data([137, 80, 78, 71])
        #expect(MCPFile.block(file("a.png", "image/png", 4), png) == ["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"])
        #expect(MCPFile.block(file("a.md", "text/markdown", 7), Data("# Grout".utf8)) == ["type": "text", "text": "# Grout"])
        #expect(MCPFile.block(file("a.json", "application/json", 2), Data("{}".utf8)) == ["type": "text", "text": "{}"])
        #expect(MCPFile.block(file("a.pdf", "application/pdf", 5), Data("%PDF!".utf8))
                == ["type": "resource", "resource": ["uri": "wx://file/f1", "mimeType": "application/pdf", "blob": .string(Data("%PDF!".utf8).base64EncodedString())]])
        // Not UTF-8, though it says text: embedded as bytes.
        #expect(MCPFile.block(file("a.txt", "text/plain", 2), Data([0xff, 0xfe]))["type"] == "resource")

        #expect(!MCPFile.linksInstead(file("a.pdf", "application/pdf", MCPFile.embedBytes)))
        #expect(MCPFile.linksInstead(file("a.pdf", "application/pdf", MCPFile.embedBytes + 1)))
        #expect(MCPFile.linksInstead(file("a.png", "image/png", MCPFile.imageBytes + 1)))
        #expect(MCPFile.value(file("a.png", "image/png", 4)) == ["id": "f1", "name": "a.png", "bytes": 4, "type": "image/png", "task_id": "t1", "list_id": "l1"])
    }
}
