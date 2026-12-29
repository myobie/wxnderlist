import Foundation
import Testing
@testable import WxCore

/// Two processes with one store (`wx watch` beside another `wx` command): each has its own engine, so one can sync
/// while the other waits for an answer. What the other brought in stays, however late the answer is.
struct LateAnswerTests {
    /// One shared folder with its lists, and the to-dos of each. `during` runs once, between an answer being made and its being given.
    actor Server: ApiTransport {
        var revision = 1
        var lists = ["l1"]
        var tasks: [String: [String]] = ["l1": ["t1"]]
        var inFolder = false
        private var during: (path: String, body: @Sendable () async throws -> Void)?

        init(inFolder: Bool) { self.inFolder = inFolder }

        func add(task id: String) { tasks["l1", default: []].append(id); revision += 1 }
        func add(list id: String) { lists.append(id); revision += 1 }
        func remove(task id: String) { tasks["l1"]?.removeAll { $0 == id }; revision += 1 }
        func holding(_ path: String, _ body: @escaping @Sendable () async throws -> Void) { during = (path, body) }

        func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue {
            let answer = try answer(path, params)
            if let held = during, held.path == path {
                during = nil
                try await held.body()
            }
            return answer
        }

        private func answer(_ path: String, _ params: JSONValue) throws -> JSONValue {
            func objects(_ rows: [[String: JSONValue]]) -> JSONValue { ["objects": .array(rows.map(JSONValue.object))] }
            let member = MembershipRecord(id: "m1", revision: revision, userID: "me", listID: "l1", role: "owner", canInvite: true,
                                          status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil)
            let folderMember = FolderMembershipRecord(id: "fm1", revision: revision, userID: "me", sharedFolderID: "f1", role: "owner", canInvite: true,
                                                      status: "accepted", sidebarPosition: "a0")
            switch path {
            case "/root": return ["object": ["id": "r1", "revision": .number(Double(revision))]]
            case "/user":
                return ["object": .object(try UserRecord(id: "me", revision: revision, rootID: "r1", name: "Me", email: "me@example.com",
                                                         avatarKey: nil, kind: "person", ownerID: nil).json())]
            case "/list_memberships": return objects(inFolder ? [] : [try member.json()])
            case "/folder_memberships": return objects(inFolder ? [try folderMember.json()] : [])
            case "/shared_folders": return objects([try SharedFolderRecord(id: "f1", revision: revision, title: "Family", createdByID: "me").json()])
            case "/lists": return objects(try lists.map { try ListRecord(id: $0, revision: revision, title: $0, sharedFolderID: inFolder ? "f1" : nil).json() })
            case "/tasks":
                return objects(try tasks.flatMap { list, ids in
                    try ids.map { try TaskRecord(id: $0, revision: 1, listID: list, title: $0, position: "a0").json() }
                })
            case _ where path.hasPrefix("/lists/") && path.hasSuffix("/children"):
                let list = path.split(separator: "/")[1]
                let rows = (tasks[String(list)] ?? []).map { id -> JSONValue in ["id": .string(id), "revision": 1] }
                return ["revisions": ["tasks": .array(rows)], "members": .array(inFolder ? [] : [.object(try member.json())])]
            default: return ["objects": .array([])]
            }
        }
    }

    func engines(_ server: Server) throws -> (one: SyncEngine, other: SyncEngine, store: Store) {
        let store = try Store()
        try store.setMeta("user_id", "me")
        return (try SyncEngine(store: store, transport: server, userID: "me"), try SyncEngine(store: store, transport: server, userID: "me"), store)
    }

    @Test(arguments: [false, true]) func whatAnotherProcessBroughtIntoAListStays(inFolder: Bool) async throws {
        let server = Server(inFolder: inFolder)
        let (watch, command, store) = try engines(server)
        try await watch.walk()
        await server.add(task: "t2")
        // The watch asks for the list; before the answer comes, a to-do is added and the other command syncs.
        await server.holding("/lists/l1/children") {
            await server.add(task: "t3")
            try await command.walk()
        }
        try await watch.walk()
        try await watch.walk()
        #expect(try store.read { db in try TaskRecord.fetchAll(db).map(\.id).sorted() } == ["t1", "t2", "t3"])
        // And later changes still come, a delete among them.
        await server.remove(task: "t2")
        try await watch.walk()
        #expect(try store.read { db in try TaskRecord.fetchAll(db).map(\.id).sorted() } == ["t1", "t3"])
    }

    @Test func aListAnotherProcessBroughtIntoAFolderStays() async throws {
        let server = Server(inFolder: true)
        let (watch, command, store) = try engines(server)
        try await watch.walk()
        await server.add(list: "l2")
        await server.holding("/lists") {
            await server.add(list: "l3")
            try await command.walk()
        }
        try await watch.walk()
        try await watch.walk()
        #expect(try store.read { db in try ListRecord.fetchAll(db).map(\.id).sorted() } == ["l1", "l2", "l3"])
    }
}
