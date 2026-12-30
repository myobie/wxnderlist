import Foundation
import Testing
@testable import WxCore

/// A server with blocks (docs/features.md, Report and block): GET /blocks, POST /blocks, DELETE /blocks/:id,
/// POST /reports. `older`: a server from before blocks, answering no_route.
private actor BlockServer: ApiTransport {
    let older: Bool
    var blocks: [[String: JSONValue]] = []
    var personal = "p1"
    var rootRevision = 1
    var sent: [(String, String, JSONValue)] = []

    init(older: Bool = false, blocks: [[String: JSONValue]] = []) {
        self.older = older
        self.blocks = blocks
    }

    func setBlocks(_ rows: [[String: JSONValue]]) {
        blocks = rows
        personal += "'"
        rootRevision += 1
    }

    static func block(_ id: String, _ blocked: String, name: String?, email: String? = nil, revision: Int = 1) -> [String: JSONValue] {
        ["type": "block", "id": .string(id), "revision": .number(Double(revision)), "user_id": "me", "blocked_user_id": .string(blocked),
         "blocked_name": name.map(JSONValue.string) ?? .null, "blocked_email": email.map(JSONValue.string) ?? .null, "deleted_at": .null]
    }

    func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue {
        if method != "GET" { sent.append((method, path, params)) }
        switch (method, path) {
        case ("GET", "/root"):
            return ["object": ["id": "r1", "revision": .number(Double(rootRevision))], "personal": .string(personal)]
        case ("GET", "/user"):
            let me = UserRecord(id: "me", revision: rootRevision, rootID: "r1", name: "Me", email: "me@x", avatarKey: nil, kind: "person", ownerID: nil)
            return ["object": .object(try me.json())]
        case ("GET", "/blocks"):
            if older { throw ApiError(status: 404, body: ["error": "no_route", "message": "GET /blocks"]) }
            return ["objects": .array(blocks.map(JSONValue.object))]
        case ("POST", "/blocks"):
            let row = Self.block(params["id"]?.stringValue ?? "", params["blocked_user_id"]?.stringValue ?? "", name: "Ann", email: "ann@x")
            blocks.append(row)
            return ["object": .object(row), "changes": .array([.object(row)])]
        case ("POST", "/reports"):
            guard params["block"]?.boolValue == true else { return ["reported": true, "sent": true, "block": .null] }
            let row = Self.block(params["block_id"]?.stringValue ?? "", "ann", name: "Ann")
            return ["reported": true, "sent": true, "block": .object(row)]
        case ("DELETE", _) where path.hasPrefix("/blocks/"):
            let id = String(path.dropFirst("/blocks/".count))
            guard blocks.contains(where: { $0["id"]?.stringValue == id }) else { throw ApiError(status: 404, body: ["error": "not_found"]) }
            blocks.removeAll { $0["id"]?.stringValue == id }
            return ["object": .object(Self.block(id, "x", name: nil)), "changes": []]
        default:
            return path.hasSuffix("/revisions") ? ["revisions": []] : ["objects": []]
        }
    }
}

struct BlocksTests {
    private func engine(_ server: BlockServer) throws -> (SyncEngine, Store) {
        let store = try Store()
        try store.setMeta("user_id", "me")
        return (try SyncEngine(store: store, transport: server, userID: "me"), store)
    }

    @Test func theBlockListArrivesWithMyOwnRowsAndFollowsTheServer() async throws {
        let server = BlockServer(blocks: [BlockServer.block("b2", "zed", name: "zed"), BlockServer.block("b1", "ann", name: "Ann", email: "ann@x")])
        let (engine, store) = try engine(server)

        try await engine.sync()
        #expect(try store.blocks().map(\.displayName) == ["Ann", "zed"])
        #expect(try store.blocks().first?.blockedEmail == "ann@x")
        #expect(try store.isBlocked("ann"))
        #expect(try !store.isBlocked("bob"))

        // Unblocked on another device: the next walk takes it away.
        await server.setBlocks([BlockServer.block("b2", "zed", name: "zed")])
        try await engine.sync()
        #expect(try store.blocks().map(\.blockedUserID) == ["zed"])
    }

    @Test func anOlderServerWithoutBlocksStillSyncsAndKeepsWhatsHere() async throws {
        let server = BlockServer(older: true)
        let (engine, store) = try engine(server)
        try store.write { db in try BlockRecord(id: "b1", revision: 1, userID: "me", blockedUserID: "ann", blockedName: nil, blockedEmail: "ann@x").insert(db) }

        try await engine.sync()
        #expect(try store.blocks().map(\.displayName) == ["ann@x"])
    }

    @Test func blockingAndUnblocking() async throws {
        let server = BlockServer()
        let (engine, store) = try engine(server)

        let block = try await engine.block(userID: "ann")
        #expect(block.blockedName == "Ann")
        #expect(try store.isBlocked("ann"))
        var sent = await server.sent
        #expect(sent.count == 1)
        #expect(sent[0].0 == "POST" && sent[0].1 == "/blocks")
        #expect(sent[0].2["blocked_user_id"] == "ann")
        #expect(sent[0].2["id"]?.stringValue.map { UUIDv7.date(of: $0) != nil } == true)

        // Blocked already: nothing sent. Yourself: refused here.
        #expect(try await engine.block(userID: "ann") == block)
        await #expect(throws: SyncEngine.EngineError.invalid("You can't block yourself.")) { try await engine.block(userID: "me") }
        #expect(await server.sent.count == 1)

        try await engine.unblock(block)
        #expect(try store.blocks().isEmpty)
        sent = await server.sent
        #expect(sent.last?.0 == "DELETE" && sent.last?.1 == "/blocks/\(block.id)")
        #expect(sent.last?.2["revision"]?.intValue == 1)
        // Unblocked already elsewhere: the same outcome, no error.
        try await engine.unblock(block)
    }

    @Test func aFullBlockListSaysSoBeforeAskingTheServer() async throws {
        let server = BlockServer()
        let (engine, _) = try engine(server)
        var limits = Limits()
        limits.blocksPerPerson = 1
        await engine.setLimits(limits)

        try await engine.block(userID: "ann")
        await #expect(throws: SyncEngine.EngineError.self) { try await engine.block(userID: "bob") }
        #expect(await server.sent.count == 1)
    }

    @Test func reportsSayWhatAndCanAlsoBlock() async throws {
        let server = BlockServer()
        let (engine, store) = try engine(server)

        let plain = try await engine.report(.comment("c1"), note: "  rude  ")
        #expect(plain == ReportResult(sent: true, block: nil))
        var sent = await server.sent
        #expect(sent.last?.1 == "/reports")
        #expect(sent.last?.2["kind"] == "comment" && sent.last?.2["comment_id"] == "c1")
        #expect(sent.last?.2["note"] == "rude" && sent.last?.2["block"] == .bool(false))
        #expect(sent.last?.2["block_id"] == nil)

        let blocking = try await engine.report(.listInvitation("m1"), alsoBlock: true)
        #expect(blocking.block?.blockedUserID == "ann")
        #expect(try store.isBlocked("ann"))
        sent = await server.sent
        #expect(sent.last?.2["kind"] == "invitation" && sent.last?.2["list_membership_id"] == "m1")
        #expect(sent.last?.2["block_id"]?.stringValue != nil)

        _ = try await engine.report(.folderInvitation("f1"))
        #expect(await server.sent.last?.2["folder_membership_id"] == "f1")
        _ = try await engine.report(.person("p1"))
        #expect(await server.sent.last?.2["user_id"] == "p1")

        var limits = Limits()
        limits.reportNoteLength = 3
        await engine.setLimits(limits)
        await #expect(throws: SyncEngine.EngineError.self) { try await engine.report(.person("p1"), note: "too long") }
    }

    @Test func aLiveBlockMeansAWalk() throws {
        let plan = LiveRevisions.plan(
            objects: [.object(BlockServer.block("b1", "ann", name: "Ann"))],
            revisions: [["type": "root", "id": "r1", "revision": 2], ["type": "user", "id": "me", "revision": 2]],
            rootID: "r1", held: { _ in 1 }, pending: { _ in false })
        #expect(plan == .walk("a block"))
    }
}

@Suite(.enabled(if: serverURL != nil), .serialized)
struct BlocksIntegrationTests {
    @Test func aBlockedPersonsInvitationsStopUntilUnblocked() async throws {
        let ann = try await Device.signIn("ann")
        let bobEmail = "bob-\(UUIDv7.generate())@example.com"
        let bob = try await Device.signIn("bob", email: bobEmail)
        let list = try await ann.engine.createList(title: "Trip")
        try await ann.engine.sync()
        _ = try await ann.engine.invite(email: bobEmail, toList: list.id)
        try await bob.engine.sync()
        #expect(try bob.store.myMemberships().contains { $0.listID == list.id && !$0.isAccepted })

        // Blocking declines what's waiting, and new invitations look like an address with no account.
        let block = try await bob.engine.block(userID: ann.engine.userID)
        try await bob.engine.sync()
        #expect(try !bob.store.myMemberships().contains { $0.listID == list.id })
        #expect(try bob.store.blocks().map(\.blockedName) == ["ann"])
        let blocked = try await ann.engine.invite(email: bobEmail, toList: list.id)
        guard case .emailed(let address) = blocked else { Issue.record("expected the answer for an address with no account"); return }
        #expect(address == bobEmail)

        try await bob.engine.unblock(block)
        _ = try await ann.engine.invite(email: bobEmail, toList: list.id)
        try await bob.engine.sync()
        #expect(try bob.store.myMemberships().contains { $0.listID == list.id && !$0.isAccepted })
        #expect(try bob.store.blocks().isEmpty)
    }

}

/// The Report or Block dialog (ReportPrompt), as the web's WxWeb.Reporting says it.
struct ReportPromptTests {

    private func people(_ store: Store) throws {
        try store.write { db in
            try UserRecord(id: "me", revision: 1, rootID: "r1", name: "Me", email: "me@x", avatarKey: nil, kind: "person", ownerID: nil).save(db)
            try UserRecord(id: "ann", revision: 1, rootID: nil, name: "Ann", email: "ann@x", avatarKey: nil, kind: "person", ownerID: nil).save(db)
        }
    }

    @Test func reportIsOfferedForOthersNeverYourself() throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        try people(store)
        let mine = CommentRecord(id: "c1", revision: 1, taskID: "t", listID: "l", authorID: "me", text: "hi")
        let theirs = CommentRecord(id: "c2", revision: 1, taskID: "t", listID: "l", authorID: "ann", text: "hi")
        #expect(ReportPrompt.comment(mine, store: store, me: "me") == nil)
        #expect(ReportPrompt.person("me", store: store, me: "me") == nil)
        let comment = try #require(ReportPrompt.comment(theirs, store: store, me: "me"))
        #expect(comment.menuTitle == "Report Comment…" && comment.what == .comment && comment.personID == "ann")
        #expect(comment.intro == "Report this comment by Ann to the people who run Wxnderlist?")
        #expect(comment.privacy == "We'll see who you are, who you're reporting, the comment and your note. They won't know you reported them.")
        #expect(!comment.alsoBlockByDefault && comment.alsoBlockTitle == "Also block Ann")

        #expect(ReportPrompt.message(MessageRecord(id: "m1", revision: 1, listID: "l", authorID: "me", text: "hi"), store: store, me: "me") == nil)
        let message = try #require(ReportPrompt.message(MessageRecord(id: "m2", revision: 1, listID: "l", authorID: "ann", text: "hi"), store: store, me: "me"))
        #expect(message.menuTitle == "Report Message…" && message.title == "Report Message" && message.personID == "ann" && !message.alsoBlockByDefault)
        #expect(message.intro == "Report this message by Ann to the people who run Wxnderlist?")
        #expect(message.privacy == "We'll see who you are, who you're reporting, the message and your note. They won't know you reported them.")

        let invite = try #require(ReportPrompt(target: .listInvitation("m1"), personID: "ann", name: "Ann", me: "me", blocked: false))
        #expect(invite.menuTitle == "Report or Block…" && invite.alsoBlockByDefault)
        #expect(invite.intro == "Report this invitation from Ann to the people who run Wxnderlist?")
        #expect(ReportPrompt(target: .listInvitation("m1"), personID: nil, name: "", me: "me", blocked: false) == nil, "no inviter: no one to report")

        let person = try #require(ReportPrompt.person("ann", store: store, me: "me"))
        #expect(person.intro == "Report Ann to the people who run Wxnderlist?" && !person.blocked)
        #expect(person.blockQuestion == "Block Ann?")
    }

    @Test func reportingSendsTheNoteAndBlocksWhenAsked() async throws {
        let server = BlockServer()
        let (engine, store) = try blockEngine(server)
        try people(store)
        let prompt = try #require(ReportPrompt(target: .listInvitation("m1"), personID: "ann", name: "Ann", me: "me", blocked: false))
        #expect(try await prompt.send(engine, note: "spam", alsoBlock: true))
        var sent = await server.sent
        #expect(sent.last?.1 == "/reports" && sent.last?.2["list_membership_id"] == "m1" && sent.last?.2["block"] == .bool(true))
        #expect(try store.isBlocked("ann"))
        #expect(prompt.blockedNote(true) == "Ann is blocked: their invitations won't reach you. Settings lists who you've blocked.")

        // Blocked already now: the prompt says so, a report doesn't block again, and block-only sends nothing.
        let again = try #require(ReportPrompt.person("ann", store: store, me: "me"))
        #expect(again.blocked && again.blockedAlready == "You've blocked Ann.")
        #expect(try await again.send(engine, note: "", alsoBlock: true))
        sent = await server.sent
        #expect(sent.last?.2["block"] == .bool(false))
        let count = sent.count
        #expect(try await again.send(engine, note: "", alsoBlock: false, blockOnly: true))
        #expect(await server.sent.count == count)

        // A message in a chat.
        let message = try #require(ReportPrompt(target: .message("m2"), personID: "ann", name: "Ann", me: "me", blocked: true))
        _ = try await message.send(engine, note: "rude", alsoBlock: false)
        sent = await server.sent
        #expect(sent.last?.1 == "/reports" && sent.last?.2["kind"] == "message" && sent.last?.2["message_id"] == "m2" && sent.last?.2["note"] == "rude")

        // Block without reporting.
        let bob = try #require(ReportPrompt(target: .person("bob"), personID: "bob", name: "Bob", me: "me", blocked: false))
        #expect(try await bob.send(engine, note: "", alsoBlock: false, blockOnly: true))
        #expect(await server.sent.last?.1 == "/blocks")
    }

    @Test func offlineItSaysItNeedsAConnection() async throws {
        let server = BlockServer()
        let (engine, _) = try blockEngine(server)
        await engine.setOffline(true)
        let prompt = try #require(ReportPrompt(target: .person("ann"), personID: "ann", name: "Ann", me: "me", blocked: false))
        do {
            _ = try await prompt.send(engine, note: "", alsoBlock: false)
            Issue.record("sent while offline")
        } catch {
            #expect(ReportPrompt.failure(error) == ReportPrompt.needsConnection)
        }
        #expect(await server.sent.isEmpty)
        #expect(ReportPrompt.failure(URLError(.cannotConnectToHost)) == ReportPrompt.needsConnection, "no answer from the server")
    }

    @Test func blockedPeopleShowNameAndEmail() throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        try store.write { db in
            try BlockRecord(id: "b1", revision: 1, userID: "me", blockedUserID: "ann", blockedName: "Ann", blockedEmail: "ann@x").insert(db)
            try BlockRecord(id: "b2", revision: 1, userID: "me", blockedUserID: "zed", blockedName: nil, blockedEmail: "zed@x").insert(db)
        }
        #expect(BlockedPeople.rows(store) == [.init(id: "b1", name: "Ann", email: "ann@x"), .init(id: "b2", name: "zed@x", email: nil)])
    }
}

private func blockEngine(_ server: BlockServer) throws -> (SyncEngine, Store) {
    let store = try Store()
    try store.setMeta("user_id", "me")
    return (try SyncEngine(store: store, transport: server, userID: "me"), store)
}
