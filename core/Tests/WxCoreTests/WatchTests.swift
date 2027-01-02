import Foundation
import Testing
@testable import WxCore

@Suite struct WatchTests {
    func task(_ id: String, _ title: String, list: String = "collab", by: String? = "juno") -> TaskRecord {
        TaskRecord(id: id, revision: 1, listID: list, title: title, position: "a0", createdByID: by)
    }

    func comment(_ id: String, on taskID: String, by: String, _ text: String) -> CommentRecord {
        CommentRecord(id: id, revision: 1, taskID: taskID, listID: "collab", authorID: by, text: text, editedAt: nil)
    }

    @Test func addedItemsAreNewByKind() {
        var note = task("t2", "Ideas")
        note.kind = .page
        let events = WatchEvent.between(WatchSnapshot(tasks: [], comments: []), WatchSnapshot(tasks: [task("t1", "Fix the layout"), note], comments: []))
        #expect(events.map(\.kind) == [.newTask, .newPage])
        #expect(events[0] == WatchEvent(kind: .newTask, taskID: "t1", listID: "collab", title: "Fix the layout", byID: "juno"))
    }

    @Test func addedAlreadyAssignedIsAlsoAssigned() {
        var t = task("t1", "Fix the layout")
        t.assigneeID = "claude"
        t.assignedByID = "juno"
        let events = WatchEvent.between(WatchSnapshot(tasks: [], comments: []), WatchSnapshot(tasks: [t], comments: []))
        #expect(events.map(\.kind) == [.newTask, .assigned])
        #expect(events[1].byID == "juno" && events[1].assigneeID == "claude")
    }

    @Test func changesToKnownItems() {
        let before = task("t1", "Fix the layout")
        var after = before
        after.title = "Fix the detail layout"
        after.assigneeID = "claude"
        after.assignedByID = "juno"
        after.completed = true
        after.completedByID = "claude"
        let events = WatchEvent.between(WatchSnapshot(tasks: [before], comments: []), WatchSnapshot(tasks: [after], comments: []))
        #expect(events.map(\.kind) == [.renamed, .assigned, .completed])
        #expect(events.map(\.byID) == [nil, "juno", "claude"])
        #expect(events.allSatisfy { $0.title == "Fix the detail layout" })
    }

    /// A new invitation (my pending membership) is an `invited` event, by who invited me;
    /// naming lists doesn't leave it out (it's to a list I'm not in yet).
    @Test func invitationsAreInvited() {
        let trip = WatchSnapshot.Invitation(id: "m1", targetID: "trip", isFolder: false, title: "Trip", invitedByID: "juno")
        let wx = WatchSnapshot.Invitation(id: "m2", targetID: "wx", isFolder: true, title: "Wx", invitedByID: "noel")
        let before = WatchSnapshot(tasks: [], comments: [], invitations: [trip])
        let events = WatchEvent.between(before, WatchSnapshot(tasks: [], comments: [], invitations: [trip, wx]))
        #expect(events.count == 1)
        #expect(events[0].kind == .invited && events[0].invitationID == "m2" && events[0].isFolder && events[0].listID == "wx"
                && events[0].title == "Wx" && events[0].byID == "noel" && events[0].taskID == "")
        #expect(WatchFilter(listIDs: ["collab"], kinds: [.invited]).matches(events[0]))
        #expect(!WatchFilter(kinds: [.newTask]).matches(events[0]))
        #expect(WatchEvent.Kind(rawValue: "invited") == .invited)
    }

    @Test func aSharedListIsAnInvitationInTheStore() async throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        try store.write { db in
            try ListRecord(id: "trip", revision: 1, title: "Trip", position: "a0").insert(db)
            try MembershipRecord(id: "m1", revision: 1, userID: "me", listID: "trip", role: "editor", canInvite: false, status: "pending", invitedByID: "juno", sidebarPosition: "a0", privateFolderID: nil).insert(db)
            try MembershipRecord(id: "m0", revision: 1, userID: "juno", listID: "trip", role: "owner", canInvite: true, status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil).insert(db)
        }
        let snapshot = try store.watchSnapshot()
        #expect(snapshot.invitations == ["m1": .init(id: "m1", targetID: "trip", isFolder: false, title: "Trip", invitedByID: "juno")])
    }

    @Test func nothingChangedIsNothing() {
        let snapshot = WatchSnapshot(tasks: [task("t1", "A")], comments: [comment("c1", on: "t1", by: "ann", "hi")])
        #expect(WatchEvent.between(snapshot, snapshot).isEmpty)
        var unassigned = task("t1", "A")
        unassigned.assigneeID = "claude"
        // Unassigning isn't an event.
        #expect(WatchEvent.between(WatchSnapshot(tasks: [unassigned], comments: []), WatchSnapshot(tasks: [task("t1", "A")], comments: [])).isEmpty)
    }

    @Test func newCommentsCarryTheirToDo() {
        var t = task("t1", "Fix the layout")
        t.assigneeID = "claude"
        let old = WatchSnapshot(tasks: [t], comments: [comment("c1", on: "t1", by: "ann", "first")])
        let new = WatchSnapshot(tasks: [t], comments: [comment("c1", on: "t1", by: "ann", "first"), comment("c2", on: "t1", by: "juno", "the gap is too big")])
        #expect(WatchEvent.between(old, new) == [
            WatchEvent(kind: .comment, taskID: "t1", listID: "collab", title: "Fix the layout", byID: "juno", assigneeID: "claude", commentID: "c2", text: "the gap is too big"),
        ])
    }

    /// A comment that @mentions me is a comment and a mention; the mention gets past
    /// --assignee (it's of me, whoever the to-do is for), the plain comment doesn't.
    @Test func aCommentMentioningMeIsAMention() {
        var t = task("t1", "A lawyer reads the terms")
        t.assigneeID = "nathan"
        let old = WatchSnapshot(tasks: [t], comments: [])
        let new = WatchSnapshot(tasks: [t], comments: [comment("c1", on: "t1", by: "nathan", "@Claude for Wx have a look")], mentioningMe: ["c1"])
        let events = WatchEvent.between(old, new)
        #expect(events.map(\.kind) == [.comment, .mentioned])
        let mine = WatchFilter(kinds: [.assigned, .comment, .mentioned], notByID: "claude", assigneeIDs: ["claude"])
        #expect(events.filter(mine.matches).map(\.kind) == [.mentioned])
        // Not mentioned: nothing for that watch.
        let plain = WatchSnapshot(tasks: [t], comments: [comment("c1", on: "t1", by: "nathan", "looks fine")])
        #expect(WatchEvent.between(old, plain).filter(mine.matches).isEmpty)
    }

    /// `wx watch --exit-on-event` keeps a mark between runs: read back from disk, it finds exactly
    /// what comparing the snapshots themselves finds, for every kind of event.
    @Test func aSavedMarkFindsTheSameEvents() throws {
        var mine = task("t1", "Fix the layout")
        var done = task("t2", "Ship it")
        let old = WatchSnapshot(tasks: [mine, done], comments: [comment("c1", on: "t1", by: "ann", "first")])
        mine.title = "Fix the detail layout"
        mine.assigneeID = "claude"
        done.completed = true
        let trip = WatchSnapshot.Invitation(id: "m1", targetID: "trip", isFolder: false, title: "Trip", invitedByID: "juno")
        let new = WatchSnapshot(tasks: [mine, done, task("t3", "New")],
                                comments: [comment("c1", on: "t1", by: "ann", "first"), comment("c2", on: "t1", by: "juno", "second")], invitations: [trip])
        let saved = try JSONDecoder().decode(WatchMark.self, from: JSONEncoder().encode(WatchMark(old)))
        #expect(WatchEvent.between(saved, new) == WatchEvent.between(old, new))
        #expect(WatchEvent.between(saved, new).map(\.kind) == [.renamed, .assigned, .completed, .newTask, .invited, .comment])
        #expect(WatchEvent.between(WatchMark(new), new).isEmpty)
    }

    /// A chat message is a `message` event, and `mentioned` when it's to me: the agents' usual
    /// watch (assigned, comment, mentioned, --assignee me) wakes for it, though it has no to-do.
    @Test func aChatMessageToMeWakesTheUsualWatch() throws {
        let store = try Store()
        try store.setMeta("user_id", "claude")
        try store.setMeta(Store.listChatKey, "on")
        func say(_ id: String, _ by: String, _ text: String) throws {
            try store.write { db in try MessageRecord(id: id, revision: 1, listID: "l1", authorID: by, text: text).insert(db) }
        }
        try store.write { db in
            try ListRecord(id: "l1", revision: 1, title: "Weekend trip").insert(db)
            for (id, name) in [("claude", "Claude (Ann)"), ("other", "Claude (Bob)"), ("ann", "Ann Avery")] {
                try UserRecord(id: id, revision: 1, rootID: nil, name: name, email: "\(id)@example.com", avatarKey: nil, kind: id == "ann" ? "person" : "agent", ownerID: nil).insert(db)
                try MembershipRecord(id: "m-\(id)", revision: 1, userID: id, listID: "l1", role: "editor", canInvite: false, status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil).insert(db)
            }
        }
        try say("n01", "ann", "@Claude are you there?")
        let mark = WatchMark(try store.watchSnapshot())
        try say("n02", "ann", "@Claude plan the snacks")
        try say("n03", "ann", "@Claude (Bob) who drives?")
        try say("n04", "claude", "@Claude note to self")
        let events = WatchEvent.between(mark, try store.watchSnapshot())
        #expect(events.map(\.kind) == [.message, .mentioned, .message, .message])
        let woken = events.filter(WatchFilter(kinds: [.assigned, .comment, .mentioned], notByID: "claude", assigneeIDs: ["claude"]).matches)
        #expect(woken.map(\.messageID) == ["n02"])
        #expect(woken[0].title == "Weekend trip" && woken[0].text == "@Claude plan the snacks" && woken[0].taskID == "" && woken[0].byID == "ann")

        // An agent set up before chats watches comments only: it hears a message to it, and no other.
        let older = events.filter(WatchFilter(kinds: [.assigned, .comment], notByID: "claude", assigneeIDs: ["claude"]).matches)
        #expect(older.map(\.messageID) == ["n02"] && older[0].kind == .mentioned)
        #expect(events.filter(WatchFilter(kinds: [.assigned], notByID: "claude").matches).isEmpty)

        // A mark saved by a wx from before chats: what's there isn't news, but for what still waits for me.
        try say("n05", "ann", "@Claude and the tent?")
        try store.write { db in
            try MessageRecord(id: "n06", revision: 1, listID: "l1", authorID: "claude", text: "Snacks are planned", answersID: "n02").insert(db)
            try db.execute(sql: "UPDATE messages SET picked_up = '{\"claude\":\"2026-12-29T10:00:00.000Z\"}' WHERE id = 'n01'")
        }
        var old = try #require(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(mark)).objectValue)
        old["messages"] = nil
        let before = try JSONDecoder().decode(WatchMark.self, from: JSONEncoder().encode(JSONValue.object(old)))
        #expect(WatchEvent.between(before, try store.watchSnapshot()).map(\.messageID) == ["n05", "n05"])
    }

    /// Each set of filters has its own mark, the same one in every run (a fixed value: it names a file).
    @Test func aFiltersKeyIsItsOwnAndStaysTheSame() {
        let a = WatchFilter(listIDs: ["l1", "l2"], kinds: [.assigned, .comment], notByID: "me")
        #expect(a.key == WatchFilter(listIDs: ["l2", "l1"], kinds: [.comment, .assigned], notByID: "me").key)
        let all = [a, WatchFilter(), WatchFilter(kinds: []), WatchFilter(kinds: [.assigned]), WatchFilter(byIDs: ["me"]), WatchFilter(notByID: "me"), WatchFilter(assigneeIDs: ["me"]), WatchFilter(listIDs: ["me"])]
        #expect(Set(all.map(\.key)).count == all.count)
        #expect(WatchFilter().key == "6f5540d7f260216f")
    }

    @Test func filters() {
        let juno = WatchEvent(kind: .newTask, taskID: "t1", listID: "collab", title: "A", byID: "juno", assigneeID: "claude")
        let mine = WatchEvent(kind: .completed, taskID: "t2", listID: "collab", title: "B", byID: "noel")
        let rename = WatchEvent(kind: .renamed, taskID: "t3", listID: "home", title: "C")
        #expect(WatchFilter().matches(rename))
        #expect(WatchFilter(listIDs: ["collab"]).matches(juno) && !WatchFilter(listIDs: ["collab"]).matches(rename))
        #expect(WatchFilter(kinds: [.newTask]).matches(juno) && !WatchFilter(kinds: [.newTask]).matches(mine))
        #expect(WatchFilter(byIDs: ["juno"]).matches(juno) && !WatchFilter(byIDs: ["juno"]).matches(rename))
        #expect(!WatchFilter(notByID: "noel").matches(mine) && WatchFilter(notByID: "noel").matches(rename))
        #expect(WatchFilter(assigneeIDs: ["claude"]).matches(juno) && !WatchFilter(assigneeIDs: ["claude"]).matches(mine))
        #expect(!WatchFilter(kinds: []).matches(juno))
    }
}

/// `wx watch --others` leaves out what this account did, whatever the kind. A
/// change made by another `wx` on the same profile lands in the watcher's store
/// before the server's copy does, so the row must already say who did it: an
/// assignment kept naming whoever assigned it last (or nobody), a completion
/// nobody, and the watcher woke for its own `wx edit --assign`.
/// The store's snapshot finds the comments that @mention me (by my name, as Activity does),
/// on any to-do, and never my own.
@Suite struct WatchMentionTests {
    @Test func theSnapshotKnowsWhichCommentsMentionMe() throws {
        let store = try Store()
        try store.setMeta("user_id", "claude")
        try store.write { db in
            try UserRecord(id: "claude", revision: 1, rootID: nil, name: "Claude for Wx", email: "claude@x", avatarKey: nil, kind: "agent", ownerID: "nathan").insert(db)
            try UserRecord(id: "other", revision: 1, rootID: nil, name: "Claude (Ben)", email: "other@x", avatarKey: nil, kind: "agent", ownerID: "ben").insert(db)
            try ListRecord(id: "l1", revision: 1, title: "App Store").insert(db)
            for user in ["claude", "other"] {
                try MembershipRecord(id: "m-\(user)", revision: 1, userID: user, listID: "l1", role: "editor", canInvite: false, status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil).insert(db)
            }
            try TaskRecord(id: "t1", revision: 1, listID: "l1", title: "A lawyer reads the terms", position: "a0").insert(db)
            for (id, by, text) in [("c1", "nathan", "@Claude for Wx did you have a look?"), ("c2", "nathan", "Claude is busy"),
                                   ("c3", "claude", "@Claude for Wx note to self"), ("c4", "ann", "(@claude for wx) when you can"),
                                   ("c5", "ann", "@Claude (Ben) and you?"), ("c6", "ann", "@claude whoever's free")] {
                try db.execute(sql: "INSERT INTO comments (id, revision, task_id, list_id, author_id, text) VALUES (?, 1, 't1', 'l1', ?, ?)", arguments: [id, by, text])
            }
        }
        #expect(try store.watchSnapshot().mentioningMe == ["c1", "c4", "c6"])
    }
}

@Suite struct WatchOthersTests {
    func engine() async throws -> (SyncEngine, Store, TaskRecord) {
        let store = try Store()
        try store.setMeta("user_id", "me")
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        let list = try await engine.createList(title: "Garden")
        let task = try await engine.createTask(listID: list.id, title: "Fix the build")
        // Last assigned by someone else, as the server said.
        try store.write { db in
            var t = try TaskRecord.fetchOne(db, key: task.id)!
            t.assigneeID = "juno"
            t.assignedByID = "juno"
            try t.update(db)
        }
        return (engine, store, task)
    }

    @Test func myOwnAssignmentAndCompletionAreMine() async throws {
        let (engine, store, task) = try await engine()
        let before = try store.watchSnapshot()
        try await engine.updateTask(task.id) { $0.assigneeID = "garden-claude" }
        try await engine.completeTask(task.id)
        let events = WatchEvent.between(before, try store.watchSnapshot())
        #expect(events.map(\.kind) == [.assigned, .completed])
        #expect(events.allSatisfy { $0.byID == "me" })
        #expect(events.filter(WatchFilter(notByID: "me").matches).isEmpty)
    }

    @Test func unassigningAndUncompletingForgetWho() async throws {
        let (engine, store, task) = try await engine()
        try await engine.completeTask(task.id)
        try await engine.updateTask(task.id) { $0.assigneeID = nil }
        try await engine.completeTask(task.id, false)
        let t = try #require(try store.fetch(TaskRecord.self, id: task.id))
        #expect(t.assignedByID == nil && t.completedByID == nil)
    }

    @Test func otherEditsLeaveWhoAlone() async throws {
        let (engine, store, task) = try await engine()
        try await engine.updateTask(task.id) { $0.title = "Fix the build again" }
        #expect(try store.fetch(TaskRecord.self, id: task.id)?.assignedByID == "juno")
    }
}
