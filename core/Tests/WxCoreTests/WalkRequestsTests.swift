import Foundation
import Testing
@testable import WxCore

/// A server with one list holding one to-do, that counts what it's asked. `newer`: it has
/// GET /lists/:id/children and GET /root's `personal` (docs/load-testing.md); an older
/// server answers no_route for the one and leaves out the other.
actor CountingServer: ApiTransport {
    let newer: Bool
    var rootRevision = 1
    var personal = "p1"
    var taskTitle = "Tickets"
    var taskRevision = 1
    var asked: [String] = []
    /// Whether it has chats in lists (nil: a transport that can't tell), and the ones in the list.
    var chat: Bool?
    var messages: [MessageRecord] = []

    init(newer: Bool) { self.newer = newer }

    func change(task title: String) {
        taskTitle = title
        taskRevision += 1
        rootRevision += 1
    }

    func turnChat(_ on: Bool, with messages: [MessageRecord] = []) {
        chat = on
        self.messages = messages
    }

    func listChat() async throws -> Bool? { chat }

    func changePersonal() {
        personal += "'"
        rootRevision += 1
    }

    func count(_ path: String) -> Int { asked.filter { $0 == path }.count }
    func clear() { asked = [] }

    func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue {
        let key = params["list_id"] != nil && path == "/list_memberships" ? "/list_memberships?list_id" : path
        asked.append(key)
        let list = ListRecord(id: "l1", revision: rootRevision, title: "Trip")
        let membership = MembershipRecord(id: "m1", revision: rootRevision, userID: "me", listID: "l1", role: "owner", canInvite: true,
                                          status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil)
        let task = TaskRecord(id: "t1", revision: taskRevision, listID: "l1", title: taskTitle, position: "a0")
        let none: JSONValue = ["objects": .array([])]
        func objects(_ rows: [[String: JSONValue]]) -> JSONValue { ["objects": .array(rows.map(JSONValue.object))] }
        func revisions(_ rows: [(String, Int)]) -> JSONValue {
            .array(rows.map { ["id": .string($0.0), "revision": .number(Double($0.1))] })
        }

        switch path {
        case "/root":
            var reply: [String: JSONValue] = ["object": ["id": "r1", "revision": .number(Double(rootRevision))]]
            if newer { reply["personal"] = .string(personal) }
            return .object(reply)
        case "/user":
            let me = UserRecord(id: "me", revision: rootRevision, rootID: "r1", name: "Me", email: "me@x", avatarKey: nil, kind: "person", ownerID: nil)
            return ["object": .object(try me.json())]
        case "/list_memberships": return objects([try membership.json()])
        case "/lists": return objects([try list.json()])
        case "/messages": return objects(try messages.map { try $0.json() })
        case "/tasks": return objects([try task.json()])
        case "/lists/l1/children":
            guard newer else { throw ApiError(status: 404, body: ["error": "no_route", "message": "GET /lists/l1/children"]) }
            var kinds: [String: JSONValue] = ["tasks": revisions([("t1", taskRevision)]), "notes": [], "comments": [], "files": [],
                                              "subtasks": [], "item_links": [], "links": [], "pages": []]
            if chat == true { kinds["messages"] = revisions(messages.map { ($0.id, $0.revision) }) }
            return ["revisions": .object(kinds),
                    "members": .array([.object(try membership.json())])]
        case "/tasks/revisions": return ["revisions": revisions([("t1", taskRevision)])]
        case _ where path.hasSuffix("/revisions"): return ["revisions": []]
        default: return none
        }
    }
}

struct WalkRequestsTests {
    static let userLevel = ["/private_folders", "/list_preferences", "/settings", "/reminders", "/read_markers", "/blocks"]
    static let perKind = ["/tasks/revisions", "/notes/revisions", "/comments/revisions", "/files/revisions",
                          "/subtasks/revisions", "/item_links/revisions", "/links/revisions", "/pages/revisions"]

    func engine(_ server: CountingServer) throws -> (SyncEngine, Store) {
        let store = try Store()
        try store.setMeta("user_id", "me")
        return (try SyncEngine(store: store, transport: server, userID: "me"), store)
    }

    @Test func aNewerServerWalksAListInOneRequestAndSkipsUnchangedPersonalRows() async throws {
        let server = CountingServer(newer: true)
        let (engine, store) = try engine(server)

        try await engine.sync()
        #expect(try store.fetch(TaskRecord.self, id: "t1")?.title == "Tickets")
        #expect(await server.count("/lists/l1/children") == 1)
        for path in Self.perKind + ["/list_memberships?list_id"] { #expect(await server.count(path) == 0, "\(path)") }
        // The first walk fetches my own rows (nothing to compare with yet).
        for path in Self.userLevel { #expect(await server.count(path) == 1, "\(path)") }

        // Someone changes the to-do: the walk brings it, and skips my own rows.
        await server.clear()
        await server.change(task: "Train tickets")
        try await engine.sync()
        #expect(try store.fetch(TaskRecord.self, id: "t1")?.title == "Train tickets")
        for path in Self.userLevel { #expect(await server.count(path) == 0, "\(path)") }

        // One of my own rows changes: fetched again.
        await server.clear()
        await server.changePersonal()
        try await engine.sync()
        for path in Self.userLevel { #expect(await server.count(path) == 1, "\(path)") }
    }

    /// A list deleted here and put back from another device before the next walk: the server's fingerprint of my own
    /// rows is the one from before, and the Trash here still holds the list.
    @Test func aListDeletedHereAndPutBackElsewhereLeavesTheTrash() async throws {
        let server = CountingServer(newer: true)
        let (engine, store) = try engine(server)
        try await engine.sync()

        try await engine.deleteList("l1")
        #expect(try store.trash().map(\.title) == ["Trip"])
        await server.change(task: "Train tickets")
        try await engine.sync()
        #expect(try store.fetch(ListRecord.self, id: "l1")?.title == "Trip")
        #expect(try store.trash().isEmpty)

        // Answered once, it isn't asked again.
        await server.clear()
        await server.change(task: "Boat tickets")
        try await engine.sync()
        #expect(await server.count("/trash") == 0)
    }

    /// One of my own rows arrives live and is gone for good before the next walk (a read marker, with its to-do): the
    /// fingerprint is the one from before it.
    @Test func aRowThatCameLiveAndWentAgainDoesNotStay() async throws {
        let server = CountingServer(newer: true)
        let (engine, store) = try engine(server)
        try await engine.sync()

        try await engine.applyWetPaint([["type": "read_marker", "id": "m", "revision": 1, "user_id": "me", "task_id": "t1", "read_through_id": "c1", "deleted_at": .null]])
        #expect(try store.fetchAll(ReadMarkerRecord.self).count == 1)
        await server.change(task: "Train tickets")
        try await engine.sync()
        #expect(try store.fetchAll(ReadMarkerRecord.self).isEmpty)
    }

    @Test func anOlderServerIsAskedEachKindAndEveryWalkFetchesPersonalRows() async throws {
        let server = CountingServer(newer: false)
        let (engine, store) = try engine(server)

        try await engine.sync()
        #expect(try store.fetch(TaskRecord.self, id: "t1")?.title == "Tickets")
        for path in Self.perKind + ["/list_memberships?list_id"] { #expect(await server.count(path) == 1, "\(path)") }

        await server.clear()
        await server.change(task: "Train tickets")
        try await engine.sync()
        #expect(try store.fetch(TaskRecord.self, id: "t1")?.title == "Train tickets")
        // It asked for the one request once only: no_route is remembered.
        #expect(await server.count("/lists/l1/children") == 0)
        #expect(await server.count("/tasks/revisions") == 1)
        for path in Self.userLevel { #expect(await server.count(path) == 1, "\(path)") }
    }
}
