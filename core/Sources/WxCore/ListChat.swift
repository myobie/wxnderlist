import Foundation
import GRDB

/// A list's chat: messages that belong to the list itself (`MessageRecord`), not to a to-do.
/// They're stored and synced as the list's other children are. A server has chats only with
/// `LIST_CHAT=on`: `Store.listChatOn` says whether to show them.
extension Store {
    static let listChatKey = "list_chat"

    /// Whether the server has chats in lists, as it said when this device last connected.
    public func listChatOn() throws -> Bool { try meta(Self.listChatKey) == "on" }

    static func registerListChatMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v31 list chat") { db in
            try db.create(table: "messages") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("created_at", .text)
                t.column("updated_at", .text)
                t.column("list_id", .text).notNull().indexed()
                t.column("created_via", .text)
                t.column("author_id", .text).notNull()
                t.column("text", .text).notNull()
                t.column("edited_at", .text)
            }
            try db.alter(table: "list_preferences") { t in t.add(column: "chat_read_through_id", .text) }
            // Another device may have read a chat already, and this one stored the row without it at
            // the same revision: unconfirm the rows, as for Group By (Grouping.swift). The messages
            // themselves are fetched when the server says it has chats (`noteListChat`).
            try db.execute(sql: "UPDATE list_preferences SET revision = -1 WHERE revision > 0")
            try db.execute(sql: "UPDATE bases SET json = json_set(json, '$.revision', -1) WHERE entity_type = 'list_preference'")
            try db.execute(sql: "DELETE FROM meta WHERE key = ?", arguments: [SyncEngine.personalKey])
            try db.execute(sql: "UPDATE roots SET revision = -1")
        }
    }

    /// A list's chat, oldest first.
    public func messages(inList listID: String) throws -> [MessageRecord] {
        try read { db in try MessageRecord.filter(Column("list_id") == listID).order(Column("id")).fetchAll(db) }
    }

    /// What others wrote in a list's chat that I haven't seen, oldest first (`ListChat.unread`).
    public func unreadMessages(inList listID: String) throws -> [MessageRecord] {
        guard let me = try currentUserID() else { return [] }
        let messages = try messages(inList: listID)
        guard messages.contains(where: { $0.authorID != me }) else { return [] }
        let seen = try preference(forList: listID)?.chatReadThroughID
        let joined = try read { db in
            try String.fetchOne(db, sql: """
                SELECT m.id FROM list_memberships m JOIN lists l ON l.id = m.list_id
                WHERE m.user_id = :me AND l.id = :list AND l.shared_folder_id IS NULL
                UNION ALL
                SELECT fm.id FROM folder_memberships fm JOIN lists l ON l.shared_folder_id = fm.shared_folder_id
                WHERE fm.user_id = :me AND l.id = :list
                """, arguments: ["me": me, "list": listID])
        }
        return ListChat.unread(messages, me: me, readThrough: seen, joined: joined)
    }
}

extension SyncEngine {
    /// Turning chats on changes no revision, and a server without them leaves them out of a walk.
    /// So when the server says it has them and this device didn't know, every list is walked again.
    func noteListChat() async throws {
        guard let on = try await transport.listChat(), try on != store.listChatOn() else { return }
        log("list chat: \(on ? "on" : "off")")
        try store.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", arguments: [Store.listChatKey, on ? "on" : "off"])
            guard on else { return }
            try Self.markWet(db, lists: Set(try String.fetchAll(db, sql: "SELECT id FROM lists")), me: userID)
        }
    }

    /// The list's messages, or nil from a server with no chats: what's here stays as it is.
    func fetchMessages(listID: String, combined: JSONValue?) async throws -> Children<MessageRecord>? {
        guard let combined, combined[EntityType.message.table] != nil else { return nil }
        return try await fetchChildren(MessageRecord.self, listID: listID, combined: combined)
    }

    /// Writes in a list's chat. `answers`: the message an agent's own one answers.
    @discardableResult
    public func addMessage(toList listID: String, text: String, answers: String? = nil) throws -> MessageRecord {
        guard try store.listChatOn() else { throw EngineError.invalid("This server has no chats in lists.") }
        guard try store.fetch(ListRecord.self, id: listID) != nil else { throw EngineError.notFound(listID) }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw EngineError.invalid("A message needs some words.") }
        let message = MessageRecord(id: UUIDv7.generate(), revision: 0, listID: listID, authorID: userID, text: text, answersID: answers)
        try insertNew(message)
        return message
    }

    public func editMessage(_ id: String, text: String) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw EngineError.invalid("A message needs some words.") }
        try edit(MessageRecord.self, id) { $0.text = text }
    }

    public func deleteMessage(_ id: String) throws {
        try deleteEntity(MessageRecord.self, id)
    }

    /// The list's chat is on screen: every message in it so far is seen. Writes only when one was unread.
    public func markChatRead(list listID: String) throws {
        guard let last = try store.unreadMessages(inList: listID).last else { return }
        try setPreference(listID: listID) { $0.chatReadThroughID = last.id }
    }
}

/// The rules of a list's chat that every client shares (fixtures/list_chat.json).
public enum ListChat {
    /// What the message field holds once a message couldn't be sent: its words, then what was typed since.
    public static func putBack(_ unsent: String, in draft: String) -> String {
        draft.allSatisfy(\.isWhitespace) ? unsent : unsent + "\n" + draft
    }

    /// Messages from others with an id after both the last one I've seen and my own membership
    /// (`joined`, its id): what was said before I was invited isn't new to me. Ids are UUIDv7, so
    /// they sort by time.
    public static func unread(_ messages: [MessageRecord], me: String, readThrough: String?, joined: String?) -> [MessageRecord] {
        let seen = max(readThrough ?? "", joined ?? "")
        return messages.filter { $0.authorID != me && $0.id > seen }.sorted { $0.id < $1.id }
    }

    /// Whether what's typed in a list's add field is a message for its chat: it starts with
    /// "@" and a member's name ("@Claude plan the snacks"). A name later on assigns the to-do
    /// (`Mention.extract`). `names`: the list's members.
    public static func isMessage(_ typed: String, names: [String]) -> Bool {
        let chars = Array(typed.trimmingCharacters(in: .whitespacesAndNewlines))
        guard chars.first == "@" else { return false }
        return Mention.name(in: chars, from: 1, names: names) != nil
    }
}

/// The latest unread message shown beside a list while its chat is closed (the web's).
public enum ChatPreview: Equatable, Sendable {
    /// Nothing unread, or the chat is open.
    case hidden
    /// The message in words.
    case open(messageID: String, unread: Int)
    /// Only who wrote it, and how many are unread.
    case small(authorID: String, unread: Int)

    /// How long a new message shows in words before it's small.
    public static let openFor: TimeInterval = 8

    /// `arrived`: when this message came in while the app was running (`ChatArrivals`); nil when it
    /// was already there. `pointing`: the pointer is on it.
    public static func of(_ unread: [MessageRecord], arrived: Date?, now: Date, chatOpen: Bool, pointing: Bool = false) -> ChatPreview {
        guard let last = unread.last, !chatOpen else { return .hidden }
        let new = arrived.map { now.timeIntervalSince($0) < openFor } ?? false
        return new || pointing ? .open(messageID: last.id, unread: unread.count) : .small(authorID: last.authorID, unread: unread.count)
    }
}

/// When each list's latest unread message came in, for as long as the app runs. The first look at
/// a list finds what was there already, so opening a list never opens an old message.
public struct ChatArrivals: Equatable, Sendable {
    struct Latest: Equatable, Sendable {
        var messageID: String
        var arrived: Date?
        var folded: Date?
    }

    var lists: [String: Latest] = [:]

    public init() {}

    /// Notes a list's unread messages as they are now. Call it whenever they're read from the store.
    public mutating func look(at listID: String, unread: [MessageRecord], now: Date) {
        let newest = unread.last?.id ?? ""
        guard let known = lists[listID] else {
            lists[listID] = Latest(messageID: newest, arrived: nil)
            return
        }
        if newest > known.messageID { lists[listID] = Latest(messageID: newest, arrived: now, folded: known.folded) }
    }

    /// What shows in words is put away (swiped up): only something newer shows again.
    public mutating func fold(_ listID: String, now: Date) { lists[listID]?.folded = now }
    public func folded(_ listID: String) -> Date? { lists[listID]?.folded }

    /// The pointer left the words: they stay as long again. One that was there at the first look never showed any.
    public mutating func again(_ listID: String, now: Date) { if lists[listID]?.arrived != nil { lists[listID]?.arrived = now } }

    /// When this message came in, if it's the list's latest; nil when it was there at the first look.
    public func arrived(_ message: MessageRecord?) -> Date? {
        message.flatMap { lists[$0.listID] }.flatMap { $0.messageID == message?.id ? $0.arrived : nil }
    }
}
