import Foundation
import GRDB

/// Where an agent is with a message in a list's chat that mentions it. The server's queue
/// (`Wx.ChatWork`) follows the same rule: fixtures/list_chat.json, `agent_state`.
public enum ChatWork: Equatable, Sendable {
    /// It isn't asked, or was asked too long ago to be waiting.
    case none
    /// It's asked, but takes work only from its owner, or may not write here.
    case notTaken
    case waiting
    /// It picked the message up. At work now until `liveUntil`: its eyes move till then.
    case working(liveUntil: Date)
    case answered

    /// As for comments: a stale @ doesn't wait.
    static let waitsFor: TimeInterval = 14 * 86_400

    public struct Agent: Equatable, Sendable {
        public var id: String
        public var name: String
        public var ownerID: String?
        /// Whether it takes work from anyone on its lists, not only its owner.
        public var takesFromAnyone: Bool
        public var mayWrite: Bool

        public init(id: String, name: String, ownerID: String?, takesFromAnyone: Bool, mayWrite: Bool) {
            self.id = id
            self.name = name
            self.ownerID = ownerID
            self.takesFromAnyone = takesFromAnyone
            self.mayWrite = mayWrite
        }

        /// `role`: its role on the list, nil once it has left.
        init(_ user: UserRecord, role: String?) {
            self.init(id: user.id, name: user.name, ownerID: user.ownerID, takesFromAnyone: user.pickupFrom == "anyone", mayWrite: role.map { Roles.can($0, "comment") } ?? false)
        }
    }

    /// `names`: everyone's on the list, so "@Claude (Bob)" doesn't ask Claude (Ann).
    /// `said`: the agent's own messages in the chat.
    public static func of(_ message: MessageRecord, agent: Agent, names: [String], said: [MessageRecord], now: Date) -> ChatWork {
        guard message.authorID != agent.id, asks(message.text, name: agent.name, names: names) else { return .none }
        let written = message.writtenAt
        if said.contains(where: { $0.answersID.map { $0 == message.id } ?? ($0.writtenAt > written) }) { return .answered }
        if let at = message.pickedUp?[agent.id].flatMap(Store.parseServerTime) {
            return .working(liveUntil: at.addingTimeInterval(AgentWorkState.window))
        }
        if now.timeIntervalSince(written) > waitsFor { return .none }
        return agent.mayWrite && (agent.takesFromAnyone || message.authorID == agent.ownerID) ? .waiting : .notTaken
    }

    /// Whether a text asks the one called `name`, whose name goes first: a first name two
    /// members share asks each of them.
    static func asks(_ text: String, name: String, names: [String]) -> Bool {
        guard text.contains("@"), !name.isEmpty else { return false }
        return Mention.inComment(text, names: [name] + names.filter { $0 != name }).contains(0)
    }
}

extension MessageRecord {
    /// When it was written: the server's time, or its id's until the server has answered.
    var writtenAt: Date { createdAt.flatMap(Store.parseServerTime) ?? UUIDv7.date(of: id) ?? .distantPast }
}

extension Store {
    static func registerChatWorkMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v32 agents in chats") { db in
            try db.alter(table: "messages") { t in
                t.add(column: "picked_up", .text)
                t.add(column: "answers_id", .text)
            }
            try db.alter(table: "users") { t in t.add(column: "pickup_from", .text) }
            // Stored without them at the same revision: unconfirm the messages and agents, and the
            // path to their lists, so the next walk fetches them.
            try db.execute(sql: "UPDATE messages SET revision = -1 WHERE revision > 0")
            try db.execute(sql: "UPDATE bases SET json = json_set(json, '$.revision', -1) WHERE entity_type = 'message'")
            try db.execute(sql: "UPDATE users SET revision = -1 WHERE kind = 'agent'")
            let lists = try String.fetchSet(db, sql: """
                SELECT list_id FROM messages
                UNION SELECT m.list_id FROM list_memberships m JOIN users u ON u.id = m.user_id WHERE u.kind = 'agent'
                UNION SELECT l.id FROM lists l JOIN folder_memberships m ON m.shared_folder_id = l.shared_folder_id JOIN users u ON u.id = m.user_id WHERE u.kind = 'agent'
                """)
            let me = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'user_id'") ?? ""
            try SyncEngine.markWet(db, lists: lists, me: me)
        }
    }

    /// Everyone on a list, with their role.
    func chatPeople(inList listID: String) throws -> [(user: UserRecord, role: String)] {
        guard let list = try fetch(ListRecord.self, id: listID) else { return [] }
        let members: [(userID: String, role: String)] = if let folder = list.sharedFolderID {
            try memberships(ofFolder: folder).filter(\.isAccepted).map { ($0.userID, $0.role) }
        } else {
            try memberships(ofList: listID).filter(\.isAccepted).map { ($0.userID, $0.role) }
        }
        return try members.compactMap { m in try fetch(UserRecord.self, id: m.userID).map { (user: $0, role: m.role) } }
    }

    /// The agents a list's messages ask, and where each is with it, by message id. Only messages
    /// that ask one are here.
    public func chatWork(inList listID: String, now: Date = Date()) throws -> [String: [(agentID: String, state: ChatWork)]] {
        let messages = try messages(inList: listID)
        guard messages.contains(where: { $0.text.contains("@") }) else { return [:] }
        let people = try chatPeople(inList: listID)
        let names = people.map(\.user.name)
        var out: [String: [(agentID: String, state: ChatWork)]] = [:]
        for (user, role) in people where user.isAgent {
            let agent = ChatWork.Agent(user, role: role)
            let said = messages.filter { $0.authorID == user.id }
            for m in messages {
                let state = ChatWork.of(m, agent: agent, names: names, said: said, now: now)
                if state != .none { out[m.id, default: []].append((user.id, state)) }
            }
        }
        return out
    }
}

/// A chat message waiting for an agent (from its work queue on the server).
public struct ChatWorkItem: Equatable, Sendable {
    public let messageID: String
    public let listID: String
    public let list: String
    public let text: String
    public let author: String
    public let authorID: String
    public let at: String?
    public let reason: String

    init(_ v: JSONValue) {
        messageID = v["message_id"]?.stringValue ?? ""
        listID = v["list_id"]?.stringValue ?? ""
        list = v["list"]?.stringValue ?? ""
        text = v["text"]?.stringValue ?? ""
        author = v["author"]?.stringValue ?? ""
        authorID = v["author_id"]?.stringValue ?? ""
        at = v["at"]?.stringValue
        reason = v["reason"]?.stringValue ?? ""
    }
}

extension SyncEngine {
    /// Picks up a chat message for an agent ("me" signed in as it), so everyone in the chat sees
    /// it's working on it, and no other runner starts it.
    public func pickUp(message id: String, agent agentID: String = "me") async throws -> ClaimResult {
        guard !isOffline else { throw EngineError.offline }
        do {
            return try await withNetworkLock {
                _ = try await transport.request("POST", "/agents/\(agentID)/claims", ["message_id": .string(id)])
                return .claimed(id: id)
            }
        } catch let error as ApiError where error.status == 409 {
            return .taken
        }
    }
}
