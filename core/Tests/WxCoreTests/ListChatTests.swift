import Foundation
import Testing
@testable import WxCore

/// A list's chat: the shared rules (fixtures/list_chat.json) and how messages are kept.
struct ListChatTests {
    struct File: Decodable {
        struct Unread: Decodable {
            var name: String
            var messages: [[String]]
            var readThrough: String?
            var joined: String?
            var unread: [String]
            enum CodingKeys: String, CodingKey {
                case name, messages, joined, unread
                case readThrough = "read_through"
            }
        }
        struct Preview: Decodable {
            var name: String
            var unread: [[String]]
            var arrived: Double?
            var now: Double
            var chatOpen: Bool
            var pointing: Bool
            var shows: String
            var message: String?
            var author: String?
            var count: Int?
            enum CodingKeys: String, CodingKey {
                case name, unread, arrived, now, pointing, shows, message, author, count
                case chatOpen = "chat_open"
            }
        }
        struct Typed: Decodable {
            var text: String
            var isMessage: Bool
            init(from decoder: Decoder) throws {
                var c = try decoder.unkeyedContainer()
                text = try c.decode(String.self)
                isMessage = try c.decode(Bool.self)
            }
        }
        struct IsMessage: Decodable {
            var names: [String]
            var cases: [Typed]
        }
        var unread: [Unread]
        var isMessage: IsMessage
        var preview: [Preview]
        enum CodingKeys: String, CodingKey {
            case unread, preview
            case isMessage = "is_message"
        }
    }

    let file: File
    init() throws { file = try Fixtures.load("list_chat.json", as: File.self) }

    static func message(_ id: String, by author: String, text: String = "Hi") -> MessageRecord {
        MessageRecord(id: id, revision: 1, listID: "l1", authorID: author, text: text)
    }

    func messages(_ rows: [[String]]) -> [MessageRecord] { rows.map { Self.message($0[0], by: $0[1]) } }

    @Test func whatIsUnread() {
        for c in file.unread {
            #expect(ListChat.unread(messages(c.messages), me: "me", readThrough: c.readThrough, joined: c.joined).map(\.id) == c.unread, "\(c.name)")
        }
    }

    @Test func aNameAtTheStartIsAMessage() {
        for c in file.isMessage.cases {
            #expect(ListChat.isMessage(c.text, names: file.isMessage.names) == c.isMessage, "\(c.text)")
        }
    }

    @Test func whatShowsBesideTheList() {
        for c in file.preview {
            let shown = ChatPreview.of(messages(c.unread), arrived: c.arrived.map(Date.init(timeIntervalSince1970:)),
                                       now: Date(timeIntervalSince1970: c.now), chatOpen: c.chatOpen, pointing: c.pointing)
            let expected: ChatPreview = switch c.shows {
            case "open": .open(messageID: c.message ?? "", unread: c.count ?? 0)
            case "small": .small(authorID: c.author ?? "", unread: c.count ?? 0)
            default: .hidden
            }
            #expect(shown == expected, "\(c.name)")
        }
    }

    @Test func onlyWhatComesInWhileTheAppRunsIsNew() {
        let start = Date(timeIntervalSince1970: 0), later = start.addingTimeInterval(60)
        let old = Self.message("02", by: "ann"), new = Self.message("04", by: "bob")
        var arrivals = ChatArrivals()
        arrivals.look(at: "l1", unread: [old], now: start)
        #expect(arrivals.arrived(old) == nil)
        arrivals.look(at: "l1", unread: [old, new], now: later)
        #expect(arrivals.arrived(new) == later)
        // Looked at again (any other change redraws): still when it came in.
        arrivals.look(at: "l1", unread: [old, new], now: later.addingTimeInterval(5))
        #expect(arrivals.arrived(new) == later)
        // The new one deleted, or all read: the old one isn't new.
        arrivals.look(at: "l1", unread: [old], now: later.addingTimeInterval(6))
        #expect(arrivals.arrived(old) == nil)
        arrivals.look(at: "l1", unread: [], now: later.addingTimeInterval(7))
        #expect(arrivals.arrived(nil) == nil)
    }

    // MARK: Kept and synced

    func device(_ server: CountingServer) throws -> (SyncEngine, Store) {
        let store = try Store()
        return (try SyncEngine(store: store, transport: server, userID: "me"), store)
    }

    @Test func turnedOnLaterTheMessagesComeThoughNoRevisionMoved() async throws {
        let server = CountingServer(newer: true)
        let (engine, store) = try device(server)
        await server.turnChat(false)
        try await engine.sync()
        #expect(try store.listChatOn() == false)
        await #expect(throws: SyncEngine.EngineError.self) { try await engine.addMessage(toList: "l1", text: "Anyone?") }

        await server.turnChat(true, with: [Self.message("n02", by: "ann", text: "Who drives?")])
        try await engine.sync()
        #expect(try store.listChatOn())
        #expect(try store.messages(inList: "l1").map(\.text) == ["Who drives?"])

        // Nothing changed: no list is walked again.
        await server.clear()
        try await engine.sync()
        #expect(await server.count("/lists/l1/children") == 0)

        // Off again, and the list changes: what's here stays.
        await server.turnChat(false)
        await server.change(task: "Train tickets")
        try await engine.sync()
        #expect(try store.listChatOn() == false)
        #expect(try store.messages(inList: "l1").map(\.text) == ["Who drives?"])
    }

    @Test func readingMarksOnlyWhenSomethingIsUnread() async throws {
        let server = CountingServer(newer: true)
        let (engine, store) = try device(server)
        await server.turnChat(true, with: [Self.message("n02", by: "ann"), Self.message("n03", by: "me")])
        try await engine.sync()
        #expect(try store.unreadMessages(inList: "l1").map(\.id) == ["n02"])
        try await engine.markChatRead(list: "l1")
        #expect(try store.unreadMessages(inList: "l1").isEmpty)
        let pref = try #require(try store.preference(forList: "l1"))
        #expect(pref.chatReadThroughID == "n02" && pref.sort == "shared")
        let waiting = try store.allPending()
        try await engine.markChatRead(list: "l1")
        #expect(try store.allPending() == waiting)
        // Grouping the list leaves what's read alone.
        try await engine.setGrouping(.list("l1"), .tag)
        #expect(try store.preference(forList: "l1")?.chatReadThroughID == "n02")
    }

    @Test func aChatReadFurtherOnAnotherDeviceStaysRead() throws {
        let store = try Store()
        var mine = ListPreferenceRecord(id: "p1", revision: 1, userID: "me", listID: "l1", sort: "shared", manualOrder: [])
        let base = try mine.json()
        for (here, there, kept) in [("n02", "n05", "n05"), ("n05", "n02", "n05"), (nil, "n02", "n02")] as [(String?, String, String)] {
            mine.chatReadThroughID = here
            var theirs = base
            theirs["chat_read_through_id"] = .string(there)
            theirs["revision"] = 2
            try store.write { db in
                try mine.save(db)
                try SyncEngine.mergeConflict(db, ListPreferenceRecord.self, id: "p1", base: base, theirs: .object(theirs))
            }
            #expect(try store.fetch(ListPreferenceRecord.self, id: "p1")?.chatReadThroughID == kept)
        }
    }

    @Test func fullTooLongAndEmptyAreRefusedHere() async throws {
        let server = CountingServer(newer: true)
        let (engine, store) = try device(server)
        await server.turnChat(true)
        try await engine.sync()
        var limits = Limits()
        limits.messagesPerList = 1
        limits.messageLength = 5
        await engine.setLimits(limits)
        await #expect(throws: SyncEngine.EngineError.self) { try await engine.addMessage(toList: "l1", text: "much too long") }
        await #expect(throws: SyncEngine.EngineError.self) { try await engine.addMessage(toList: "l1", text: " \n") }
        let sent = try await engine.addMessage(toList: "l1", text: " Hi \n")
        #expect(sent.text == "Hi")
        await #expect(throws: SyncEngine.EngineError.self) { try await engine.addMessage(toList: "l1", text: "Hey") }
        #expect(try store.messages(inList: "l1").map(\.text) == ["Hi"])
    }
}

/// Against a running server with `LIST_CHAT=on` (skipped on one without).
@Suite(.enabled(if: serverURL != nil), .serialized)
struct ListChatIntegrationTests {
    /// Ann's list shared with Bob, both synced; nil when the server has no chats.
    func shared() async throws -> (ann: Device, bob: Device, listID: String)? {
        let ann = try await Device.signIn("ann")
        let bob = try await Device.signIn("bob")
        try await ann.engine.sync()
        guard try ann.store.listChatOn() else { return nil }
        try await bob.engine.sync()
        let list = try await ann.engine.createList(title: "Weekend trip")
        try await ann.engine.sync()
        try await ann.engine.addMessage(toList: list.id, text: "Before Bob")
        try await ann.engine.sync()
        let invite = try #require(try await ann.engine.invite(email: try bob.email(), toList: list.id).member)
        try await bob.engine.sync()
        try await bob.engine.acceptInvite(membershipID: invite.id)
        try await bob.engine.sync()
        return (ann, bob, list.id)
    }

    @Test func writtenOfflineReadEditedAndDeleted() async throws {
        guard let (ann, bob, list) = try await shared() else { return }
        #expect(try bob.store.messages(inList: list).map(\.text) == ["Before Bob"])
        #expect(try bob.store.unreadMessages(inList: list).isEmpty)

        await ann.engine.setOffline(true)
        let message = try await ann.engine.addMessage(toList: list, text: "Who drives?")
        #expect(try ann.store.messages(inList: list).count == 2)
        await ann.engine.setOffline(false)
        try await ann.engine.sync()
        #expect(try ann.store.hasPending() == false)
        try await bob.engine.sync()
        #expect(try bob.store.unreadMessages(inList: list).map(\.text) == ["Who drives?"])

        // Read here, read on my other device.
        try await bob.engine.markChatRead(list: list)
        try await bob.engine.sync()
        let bobsOther = try await bob.anotherDevice(email: try bob.email())
        try await bobsOther.engine.sync()
        #expect(try bobsOther.store.messages(inList: list).count == 2)
        #expect(try bobsOther.store.unreadMessages(inList: list).isEmpty)

        try await ann.engine.editMessage(message.id, text: "Who drives on Friday?")
        try await ann.engine.sync()
        try await bob.engine.sync()
        let edited = try #require(try bob.store.fetch(MessageRecord.self, id: message.id))
        #expect(edited.text == "Who drives on Friday?" && edited.editedAt != nil)

        // Not Bob's to change: refused, and put back.
        try await bob.engine.editMessage(message.id, text: "I do")
        try await bob.engine.sync()
        #expect(try bob.store.fetch(MessageRecord.self, id: message.id)?.text == "Who drives on Friday?")
        #expect(try bob.store.hasPending() == false)

        try await ann.engine.deleteMessage(message.id)
        try await ann.engine.sync()
        try await bob.engine.sync()
        #expect(try bob.store.messages(inList: list).map(\.text) == ["Before Bob"])
    }

    @Test func aMessageArrivesLiveWithoutAWalk() async throws {
        guard let (ann, bob, list) = try await shared() else { return }
        await bob.engine.startLiveUpdates(from: bob.transport)
        let walks = await bob.engine.walkCount
        try await ann.engine.addMessage(toList: list, text: "On my way")
        try await ann.engine.sync()
        for _ in 0..<100 where try bob.store.unreadMessages(inList: list).isEmpty { try await _Concurrency.Task.sleep(for: .milliseconds(50)) }
        #expect(try bob.store.unreadMessages(inList: list).map(\.text) == ["On my way"])
        #expect(await bob.engine.walkCount == walks)
        await bob.engine.stopLiveUpdates()
    }
}
