import Foundation
import GRDB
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

/// An agent asked in a chat: the shared rule (fixtures/list_chat.json, `agent_state`).
struct ChatWorkTests {
    @Test func whereAnAgentIsWithAMessage() throws {
        let all = try #require(try Fixtures.load("list_chat.json", as: JSONValue.self)["agent_state"])
        let time = { (v: JSONValue?) in v?.stringValue.flatMap(Store.parseServerTime) }
        let id = try #require(all["agent"]?["id"]?.stringValue), name = try #require(all["agent"]?["name"]?.stringValue)
        let cases = try #require(all["cases"]?.arrayValue)
        for c in cases {
            let agent = ChatWork.Agent(id: id, name: name, ownerID: all["agent"]?["owner"]?.stringValue, takesFromAnyone: c["pickup_from"] == "anyone", mayWrite: c["may_write"] == true)
            var message = MessageRecord(id: "m1", revision: 1, createdAt: all["message"]?["at"]?.stringValue, listID: "l1", authorID: c["author"]?.stringValue ?? "", text: c["text"]?.stringValue ?? "")
            message.pickedUp = c["picked_up"]?.stringValue.map { [id: $0] }
            let said = (c["said"]?.arrayValue ?? []).enumerated().map { i, s in
                MessageRecord(id: "s\(i)", revision: 1, createdAt: s["at"]?.stringValue, listID: "l1", authorID: id, text: "…", answersID: s["answers"]?.stringValue)
            }
            let state = ChatWork.of(message, agent: agent, names: all["names"]?.arrayValue?.compactMap(\.stringValue) ?? [], said: said, now: try #require(time(c["now"])))
            let expected: ChatWork = switch c["state"]?.stringValue {
            case "none": .none
            case "not_taken": .notTaken
            case "waiting": .waiting
            case "working": .working(liveUntil: try #require(time(c["live_until"])))
            default: .answered
            }
            #expect(state == expected, "\(c["name"]?.stringValue ?? "?")")
        }
        #expect(cases.count > 10)
    }

    /// An app from before this knew the messages, not who picked them up: the next sync fetches
    /// them again though no revision moved.
    @Test func anOlderStoreFetchesWhoPickedUp() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wx-chat-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try DatabaseQueue(path: url.path)
        try Store.migrator.migrate(db, upTo: "v31 list chat")
        try await db.write { db in
            try db.execute(sql: """
                INSERT INTO meta (key, value) VALUES ('user_id', 'me'), ('list_chat', 'on');
                INSERT INTO roots (id, revision) VALUES ('r1', 1);
                INSERT INTO lists (id, revision, title, position, is_inbox) VALUES ('l1', 1, 'Trip', 'a0', 0);
                INSERT INTO list_memberships (id, revision, user_id, list_id, role, can_invite, status, sidebar_position) VALUES ('m1', 1, 'me', 'l1', 'owner', 1, 'accepted', 'a0');
                INSERT INTO messages (id, revision, list_id, author_id, text) VALUES ('n01', 1, 'l1', 'me', '@Claude hi');
                """)
        }
        try db.close()

        let store = try Store(path: url.path)
        let server = CountingServer(newer: true)
        var message = ListChatTests.message("n01", by: "me", text: "@Claude hi")
        message.pickedUp = ["claude": "2026-12-29T10:01:00.000Z"]
        await server.turnChat(true, with: [message])
        try await SyncEngine(store: store, transport: server, userID: "me").sync()
        #expect(try store.fetch(MessageRecord.self, id: "n01")?.pickedUp == message.pickedUp)
    }

    @Test func whoPickedItUpIsKept() throws {
        let store = try Store()
        var message = ListChatTests.message("n01", by: "ann")
        message.pickedUp = ["claude": "2026-12-29T10:01:00.000Z"]
        try store.write { [message] db in try message.insert(db) }
        #expect(try store.fetch(MessageRecord.self, id: "n01") == message)
    }
}

/// What the apps draw of a chat: the shared rules, and `Store.chatPane`.
struct ChatPaneTests {
    let file: JSONValue
    init() throws { file = try Fixtures.load("list_chat.json", as: JSONValue.self) }

    @Test func whatShowsBesideThePeople() throws {
        let at = { (v: Int) in Date(timeIntervalSince1970: Double(v)) }
        for c in try #require(file["glance"]?.arrayValue) {
            let has = c["has"], name = c["name"]?.stringValue ?? ""
            let asked = has?["asked"]?.arrayValue.map { a -> ChatGlance.Asked in
                let since = at(a[1].intValue ?? 0)
                let doing: ChatStatus.Doing = switch a[0].stringValue {
                case "working": .working(liveUntil: since.addingTimeInterval(600))
                case "waiting": .waiting
                default: .notTaken
                }
                return ChatGlance.Asked(agentID: "claude", doing: doing, words: "Waiting", since: since)
            }
            let unread = has?["unread"]?.intValue ?? 0
            let shown = ChatGlance.of(
                latest: unread > 0 ? ChatGlance.Line(userID: "ben", words: "hi", at: at(0)) : nil, unread: unread, arrived: has?["arrived"]?.intValue.map(at),
                asked: asked, sent: has?["sent"]?.intValue.map { ChatGlance.Line(userID: "me", words: "mine", at: at($0)) }, now: at(100), pointing: has?["pointing"]?.boolValue ?? false)
            let wanted = c["shows"]?["user"]?.stringValue.map { user in
                ChatGlance(userID: user, words: c["shows"]?["words"]?.stringValue, isStatus: c["shows"]?["status"]?.boolValue ?? false, unread: c["shows"]?["unread"]?.intValue ?? 0,
                           liveUntil: c["shows"]?["live"]?.intValue.map(at), changesAt: c["shows"]?["changes"]?.intValue.map(at))
            }
            #expect(shown == wanted, "\(name)")
        }
    }

    @Test func howTheBubblesSitTogether() throws {
        let number = { (v: JSONValue?) in v?.intValue.map(Double.init) }
        let bubbles = try #require(file["bubbles"])
        for c in try #require(bubbles["runs"]?.arrayValue) {
            let authors = (c["authors"]?.arrayValue ?? []).compactMap(\.stringValue), places = ChatBubbles.places(authors)
            let name = c["name"]?.stringValue ?? ""
            func indexes(_ key: String) -> [Int] { (c[key]?.arrayValue ?? []).compactMap(\.intValue) }
            #expect(places.indices.filter { places[$0].isFirst } == indexes("first"), "\(name)")
            #expect(places.indices.filter { places[$0].isLast } == indexes("last"), "\(name)")
            for face in ChatBubbles.Face.allCases {
                #expect(places.indices.filter { face.isOn(places[$0]) } == indexes(face == .beside ? "last" : "first"), "\(name) \(face)")
            }
        }
        for c in try #require(bubbles["corners"]?.arrayValue) {
            let wanted = (c["corners"]?.arrayValue ?? []).compactMap(number)
            // The same corners are tight on every device, each in its own size (the cases are the Mac's).
            for sizes in [ChatBubbles.mac, ChatBubbles.phone] {
                let corners = ChatBubbles.corners(width: number(c["width"]) ?? 0, above: number(c["above"]), below: number(c["below"]), sizes)
                #expect([corners.nearTop, corners.nearBottom, corners.farTop, corners.farBottom]
                    == wanted.map { $0 == ChatBubbles.mac.corner ? sizes.corner : sizes.joinedCorner }, "\(c["name"]?.stringValue ?? "")")
            }
        }
        for c in try #require(bubbles["max_width"]?.arrayValue).compactMap(\.arrayValue) {
            #expect(ChatBubbles.maxWidth(chat: number(c[0]) ?? 0) == number(c[1]))
        }
    }

    @Test func whereAChatScrollsByItself() throws {
        for c in try #require(file["scroll"]?.arrayValue) {
            let n = try #require(c["now"]?.arrayValue).compactMap { $0.intValue.map(Double.init) }
            let now = ChatScroll(end: n[0], bottom: n[1], height: n[2])
            #expect(now.move(follows: c["follows"]?.boolValue == true)?.rawValue == c["goes"]?.stringValue, "\(c["name"]?.stringValue ?? "")")
        }
        #expect(ChatScroll(end: 1000, bottom: 980, height: 600).isAtEnd && !ChatScroll(end: 1000, bottom: 940, height: 600).isAtEnd)
    }

    /// The keyboard or a new message takes a chat from its end; scrolling from there is somebody's own doing.
    @Test func whatTakesAChatFromItsEnd() {
        let end = ChatScroll(end: 1000, bottom: 1000, height: 600)
        #expect(ChatScroll(end: 1000, bottom: 700, height: 300).leftItsEnd(since: end), "the keyboard")
        #expect(ChatScroll(end: 1080, bottom: 1000, height: 600).leftItsEnd(since: end), "a new message")
        #expect(!ChatScroll(end: 1000, bottom: 800, height: 600).leftItsEnd(since: end), "scrolled up")
        #expect(!ChatScroll(end: 1040, bottom: 700, height: 600).leftItsEnd(since: end), "scrolled to what's new, as more was laid out")
        #expect(!ChatScroll(end: 1000, bottom: 500, height: 300).leftItsEnd(since: ChatScroll(end: 1000, bottom: 800, height: 600)), "it wasn't at its end")
    }

    @Test func whoAndWhenAMessageWasWritten() {
        let now = Date(timeIntervalSince1970: 10_000)
        func message(_ author: String, owner: String?, edited: Bool) -> ChatPane.Message {
            ChatPane.Message(id: "1", authorID: "a", author: author, owner: owner, isMine: false, text: "", edited: edited, written: now.addingTimeInterval(-840))
        }
        let time = RelativeTime.text(now.addingTimeInterval(-840), now: now)
        #expect(message("Ben Okafor", owner: nil, edited: false).who(now: now) == "Ben Okafor · \(time)")
        #expect(message("Claude", owner: "Ann", edited: true).who(now: now) == "Claude, Ann’s agent · \(time) · edited")
    }

    @Test func whatTheAddFieldsTextIs() throws {
        let names = (file["is_message"]?["names"]?.arrayValue ?? []).compactMap(\.stringValue)
        for c in try #require(file["add_mode"]?.arrayValue).compactMap(\.arrayValue) {
            let mode: ListChat.AddMode = switch c[1].stringValue { case "message": .message; case "to_do": .toDo; default: .auto }
            #expect(ListChat.isMessage(c[0].stringValue ?? "?", mode: mode, names: names) == c[2].boolValue, "\(c)")
        }
        // A message turned back into a to-do is one until the "@" is gone.
        #expect(ListChat.mode(.toDo, typed: "@Claude hi there") == .toDo && ListChat.mode(.toDo, typed: "") == .auto)
        #expect(ListChat.mode(.message, typed: "") == .message)
    }

    @Test func whatTheAgentsAreDoing() throws {
        let at = { (v: JSONValue?) in Date(timeIntervalSince1970: Double(v?.intValue ?? -1)) }
        for c in try #require(file["status"]?.arrayValue) {
            let messages = (c["messages"]?.arrayValue ?? []).compactMap(\.arrayValue).map { (id: $0[0].stringValue ?? "", written: at($0[1])) }
            let work = (c["work"]?.objectValue ?? [:]).mapValues { asked in
                (asked.arrayValue ?? []).compactMap(\.arrayValue).map { a -> (agentID: String, state: ChatWork) in
                    let state: ChatWork = switch a[1].stringValue {
                    case "waiting": .waiting
                    case "working": .working(liveUntil: at(a[2]))
                    case "answered": .answered
                    default: .notTaken
                    }
                    return (a[0].stringValue ?? "", state)
                }
            }
            let expected = (c["status"]?.arrayValue ?? []).compactMap(\.arrayValue).map { s -> String in
                switch s[1].stringValue {
                case "waiting": "\(s[0].stringValue!) \(ChatStatus.Doing.waiting)"
                case "not_picked_up": "\(s[0].stringValue!) \(ChatStatus.Doing.notPickedUp)"
                case "working": "\(s[0].stringValue!) \(ChatStatus.Doing.working(liveUntil: at(s[2])))"
                default: "\(s[0].stringValue!) \(ChatStatus.Doing.notTaken)"
                }
            }
            #expect(ChatStatus.doing(messages, work: work, now: at(c["now"])).map { "\($0.agentID) \($0.doing)" } == expected, "\(c["name"]?.stringValue ?? "?")")
        }
    }

    @Test func whereATextNamesSomeone() throws {
        let names = try #require(file["mentions"]?["names"]?.arrayValue).compactMap(\.stringValue)
        for c in try #require(file["mentions"]?["cases"]?.arrayValue).compactMap(\.arrayValue) {
            let text = c[0].stringValue ?? ""
            #expect(Mention.ranges(text, names: names).map { String(text[$0]) } == (c[1].arrayValue ?? []).compactMap(\.stringValue), "\(text)")
        }
    }

    @Test func whyItHasNotPickedUp() throws {
        let agent = ChatStatus.Agent(id: "claude", name: "Claude", ownerID: "ann", ownerName: "Ann")
        let status = ChatStatus(agent: agent, doing: .notPickedUp)
        let now = try #require(Store.parseServerTime("2026-12-29T10:00:00.000Z")), utc = try #require(TimeZone(identifier: "UTC"))
        #expect(status.detail(mine: nil, isMine: false, now: now) == "It may not be running. Ann can start it.")
        #expect(status.detail(mine: nil, isMine: true, now: now) == "It may not be running.")
        func mine(online: Bool) throws -> WxCore.Agent {
            try WxCore.Agent(["id": "claude", "revision": 1, "name": "Claude", "email": "claude@example.com", "kind": "agent", "online": .bool(online), "last_seen_at": "2026-12-28T08:12:00.000Z",
                               "prompts": ["watch": "wx login -p claude --agent claude --server https://lists.example.org"]])
        }
        #expect(status.detail(mine: try mine(online: true), isMine: true, now: now) == "It’s connected, so it may be busy or need a new setup.")
        // Connected: its setup prompt, to copy. Not running, someone else's, or not late: none.
        #expect(status.setupPrompt(mine: try mine(online: true))?.contains("--agent claude") == true)
        #expect(status.setupPrompt(mine: try mine(online: false)) == nil && status.setupPrompt(mine: nil) == nil)
        #expect(ChatStatus(agent: agent, doing: .waiting).setupPrompt(mine: try mine(online: true)) == nil)
        #expect(status.detail(mine: try mine(online: false), isMine: true, now: now, timeZone: utc).hasPrefix("It may not be running. Last seen "))
    }

    /// Me (Ann) and Ben on a list, with my agent Claude.
    func store(role: String = "owner", chat: Bool = true) throws -> Store {
        let store = try Store()
        try store.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('user_id', 'ann'), ('list_chat', ?)", arguments: [chat ? "on" : "off"])
            try UserRecord(id: "ann", revision: 1, name: "Ann Avery", email: "ann@example.com").insert(db)
            try UserRecord(id: "ben", revision: 1, name: "Ben Okafor", email: "ben@example.com").insert(db)
            var claude = UserRecord(id: "claude", revision: 1, name: "Claude", email: "claude@example.com")
            claude.kind = "agent"
            claude.ownerID = "ann"
            try claude.insert(db)
            try db.execute(sql: "INSERT INTO lists (id, revision, title, position, is_inbox) VALUES ('l1', 1, 'Weekend trip', 'a0', 0)")
            for (user, role) in [("ann", role), ("ben", "editor"), ("claude", "editor")] {
                try db.execute(sql: "INSERT INTO list_memberships (id, revision, user_id, list_id, role, can_invite, status, sidebar_position) VALUES (?, 1, ?, 'l1', ?, 1, 'accepted', 'a0')", arguments: ["m-" + user, user, role])
            }
        }
        return store
    }

    @Test func whatAnEmptyChatSays() throws {
        let pane = try #require(try store().chatPane(list: "l1"))
        #expect(pane.title == "Weekend trip" && pane.isEmpty && pane.canWrite && !pane.alone)
        #expect(Set(pane.others) == ["ben", "claude"])
        // There's someone to talk to: no word of the agent.
        #expect(pane.onlyAgent == nil)
        #expect(pane.emptyWords == ("Talk about this list", "Everyone on it can read along."))
        // Someone who can only look reads along.
        let looking = try #require(try store(role: "viewer").chatPane(list: "l1"))
        #expect(!looking.canWrite && looking.emptyWords.title == "Nothing here yet")
        #expect(try store(chat: false).chatPane(list: "l1") == nil)
        // Only my agent and me.
        let two = try store()
        try two.write { try $0.execute(sql: "DELETE FROM list_memberships WHERE user_id = 'ben'") }
        #expect(try #require(try two.chatPane(list: "l1")).emptyWords == ("Talk about this list", "Type @ to ask Claude."))
        try two.write { try $0.execute(sql: "DELETE FROM list_memberships WHERE user_id = 'claude'") }
        #expect(try #require(try two.chatPane(list: "l1")).emptyWords.title == "It’s just you here")
    }

    /// The system's banner wins: what it shows isn't shown in the list too, only counted.
    @Test func aMessageWithANotificationIsOnlyCounted() throws {
        let store = try store(), start = Date(timeIntervalSince1970: 1_798_538_000)
        func say(_ id: String, _ author: String, _ text: String, answers: String? = nil) throws {
            try store.write { db in
                var m = MessageRecord(id: id, revision: 1, createdAt: "2026-12-29T10:00:00.000Z", listID: "l1", authorID: author, text: text)
                m.answersID = answers
                try m.insert(db)
            }
        }
        func shown(_ arrivals: ChatArrivals, notified: Bool, at: Date) throws -> ChatGlance? {
            var arrivals = arrivals
            return try store.chatGlance(list: "l1", arrivals: &arrivals, now: at, notified: notified)
        }
        var arrivals = ChatArrivals()
        _ = try store.chatGlance(list: "l1", arrivals: &arrivals, now: start)
        try say("n01", "ben", "I can bring the stove.")
        #expect(try shown(arrivals, notified: true, at: start)?.words == "I can bring the stove.")
        #expect(try shown(arrivals, notified: true, at: start)?.changesAt == start.addingTimeInterval(FloatingChat.previewFor))
        try say("n02", "ben", "@Ann can you drive?")
        #expect(try shown(arrivals, notified: true, at: start)?.words == nil && shown(arrivals, notified: true, at: start)?.unread == 2)
        #expect(try shown(arrivals, notified: false, at: start)?.words == "@Ann can you drive?")
        // An agent's answer to me is one too.
        try say("n03", "ann", "@Claude what’s left?")
        try say("n04", "claude", "Three things.", answers: "n03")
        #expect(try shown(arrivals, notified: true, at: start)?.words == nil)
        #expect(try shown(arrivals, notified: false, at: start)?.words == "Three things.")
    }

    @Test func aFoldedMessageStaysFoldedUntilTheNext() {
        let at = { Date(timeIntervalSince1970: $0) }
        let first = ListChatTests.message("02", by: "ben"), second = ListChatTests.message("03", by: "ben")
        var arrivals = ChatArrivals()
        arrivals.look(at: "l1", unread: [], now: at(0))
        arrivals.look(at: "l1", unread: [first], now: at(10))
        arrivals.fold("l1", now: at(11))
        func words(_ m: MessageRecord, now: Double) -> String? {
            ChatGlance.of(latest: .init(userID: "ben", words: m.id, at: at(0)), unread: 1, arrived: arrivals.arrived(m), asked: nil, sent: nil,
                          now: at(now), pointing: false, folded: arrivals.folded("l1"), openFor: 5)?.words
        }
        #expect(words(first, now: 12) == nil)
        arrivals.look(at: "l1", unread: [first, second], now: at(13))
        #expect(words(second, now: 14) == "03" && words(second, now: 18) == nil)
        // The pointer was on it and left: as long again.
        arrivals.again("l1", now: at(30))
        #expect(words(second, now: 34) == "03")
    }

    @Test func messagesAndWhatClaudeIsDoing() throws {
        let store = try store()
        let now = try #require(Store.parseServerTime("2026-12-29T10:06:00.000Z"))
        try store.write { db in
            for (id, author, text, minute) in [("n01", "ben", "The cabin is booked.", "00"), ("n02", "ann", "@Claude split what’s left", "01")] {
                try MessageRecord(id: id, revision: 1, createdAt: "2026-12-29T10:\(minute):00.000Z", listID: "l1", authorID: author, text: text).insert(db)
            }
        }
        let pane = try #require(try store.chatPane(list: "l1", now: now))
        #expect(pane.messages.map(\.author) == ["Ben Okafor", "You"] && pane.messages.map(\.isMine) == [false, true])
        #expect(pane.messages[0].who(now: now).hasPrefix("Ben Okafor · "))
        #expect(pane.firstUnread == "n01")
        #expect(pane.statuses.map(\.text) == ["Claude hasn’t picked this up yet."])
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

        // Not Bob's to change: refused, and put back. The box can have the words again.
        let refused = Box<Refusal>()
        await bob.engine.setRefusalHandler { refused.set($0) }
        try await bob.engine.editMessage(message.id, text: "I do")
        try await bob.engine.sync()
        #expect(refused.get()?.unsaved?.text == "I do" && refused.get()?.unsent == nil)
        #expect(try bob.store.fetch(MessageRecord.self, id: message.id)?.text == "Who drives on Friday?")
        #expect(try bob.store.hasPending() == false)

        try await ann.engine.deleteMessage(message.id)
        try await ann.engine.sync()
        try await bob.engine.sync()
        #expect(try bob.store.messages(inList: list).map(\.text) == ["Before Bob"])
    }

    /// Ann asks her agent; Bob sees it waiting, at work, then answered.
    @Test func anAgentPicksUpAMessageAndAnswers() async throws {
        guard let (ann, bob, list) = try await shared() else { return }
        let (agent, token, _) = try await ann.engine.createAgent(name: "Claude", assistant: nil)
        try await ann.engine.inviteAgent(agent.id, toList: list, role: "editor")
        let asked = try await ann.engine.addMessage(toList: list, text: "@Claude plan the snacks")
        try await ann.engine.sync()
        func state(_ d: Device) async throws -> ChatWork? {
            try await d.engine.sync()
            return try d.store.chatWork(inList: list)[asked.id]?.first?.state
        }
        #expect(try await state(bob) == .waiting)

        let transport = SocketTransport(baseURL: serverURL!, token: token, userID: agent.id)
        let store = try Store()
        let claude = try SyncEngine(store: store, transport: transport, userID: agent.id)
        try await claude.sync()
        let queue = try await claude.agentWorkQueue("me")
        #expect(queue.tasks.isEmpty && queue.chat?.map(\.messageID) == [asked.id])
        #expect(try await claude.pickUp(message: asked.id) == .claimed(id: asked.id))
        #expect(try await claude.pickUp(message: asked.id) == .taken)
        guard case .working = try await state(bob) else { Issue.record("not working"); return }

        try await claude.sync()
        try await claude.addMessage(toList: list, text: "Bagels and fruit.", answers: asked.id)
        try await claude.sync()
        #expect(try await state(bob) == .answered)
        #expect(try await state(ann) == .answered)
        #expect(try bob.store.messages(inList: list).last?.answersID == asked.id)

        // Bob can ask it only when it takes anyone's work, which Bob can tell.
        let bobs = try await bob.engine.addMessage(toList: list, text: "@Claude who drives?")
        try await bob.engine.sync()
        #expect(try bob.store.chatWork(inList: list)[bobs.id]?.first?.state == .notTaken)
        try await ann.engine.setAgentPickup(agent.id, from: .anyone)
        try await bob.engine.sync()
        #expect(try bob.store.chatWork(inList: list)[bobs.id]?.first?.state == .waiting)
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
