import Foundation
import GRDB

/// What the activity shows from lists' chats: the messages that mention you, and the agents'
/// answers to you. The same ones you're notified of (the server's `Wx.Notify`); the rest of a
/// chat isn't in the activity. fixtures/list_chat.json, `activity`.
extension Store {
    /// The newest first, in these lists. `words: false` leaves out what they say (for the unread count).
    func chatItems(me: String, lists: Set<String>, afterID: String, limit: Int, words: Bool) throws -> [ActivityItem] {
        #if os(Android)
        // The Android app has no chat to open.
        return []
        #else
        guard !me.isEmpty, try listChatOn() else { return [] }
        // A first pass: mentions of anyone, and agents' messages that answer me or name nobody's.
        let maybe = try read { db in
            let mine = MessageRecord.filter(Column("author_id") == me).select(Column("id"))
            let agents = UserRecord.filter(Column("kind") == "agent").select(Column("id"))
            return try MessageRecord
                .filter(lists.contains(Column("list_id")) && Column("author_id") != me && Column("id") >= afterID)
                .filter(Column("text").like("%@%") || (agents.contains(Column("author_id")) && (Column("answers_id") == nil || mine.contains(Column("answers_id")))))
                .order(Column("id").desc).limit(limit * 4).fetchAll(db)
        }
        var chats: [String: ChatForMe] = [:]
        var items: [ActivityItem] = []
        for m in maybe where items.count < limit {
            let chat = try chats[m.listID] ?? ChatForMe(self, list: m.listID, me: me)
            chats[m.listID] = chat
            guard let kind = chat.kind(of: m), let at = UUIDv7.date(of: m.id) else { continue }
            var item = ActivityItem(kind: kind, actorID: m.authorID, at: at, taskID: nil, listID: m.listID, text: words ? CommentText.plain(titled(m.text)) : "", via: m.createdVia)
            item.messageID = m.id
            items.append(item)
        }
        return items
        #endif
    }

    /// Whether the server sends me a push for this message: it mentions me, or is an agent's answer to me (`Wx.Notify`).
    func isNotified(_ message: MessageRecord?) throws -> Bool {
        guard let message, let me = try currentUserID(), message.authorID != me else { return false }
        return try ChatForMe(self, list: message.listID, me: me).kind(of: message) != nil
    }
}

/// A list's chat, to tell which of its messages are for me.
private struct ChatForMe {
    let me: String
    let myName: String
    let names: [String]
    /// Everyone who wrote in it, with their role (nil: they've left).
    let writers: [String: (user: UserRecord, role: String?)]
    let messages: [MessageRecord]
    let mine: Set<String>

    init(_ store: Store, list: String, me: String) throws {
        self.me = me
        myName = try store.fetch(UserRecord.self, id: me)?.name ?? ""
        let people = try store.chatPeople(inList: list)
        names = people.map(\.user.name)
        messages = try store.messages(inList: list)
        mine = Set(messages.lazy.filter { $0.authorID == me }.map(\.id))
        var writers: [String: (user: UserRecord, role: String?)] = [:]
        for id in Set(messages.map(\.authorID)) {
            if let user = try store.fetch(UserRecord.self, id: id) { writers[id] = (user, people.first { $0.user.id == id }?.role) }
        }
        self.writers = writers
    }

    func kind(of m: MessageRecord) -> Store.ActivityItem.Kind? {
        if ChatWork.asks(m.text, name: myName, names: names) { return .mentioned }
        guard let (user, role) = writers[m.authorID], user.isAgent else { return nil }
        if let answers = m.answersID { return mine.contains(answers) ? .answered : nil }
        // One that names no message answers what was still open when it was written.
        let agent = ChatWork.Agent(user, role: role), written = m.writtenAt
        let before = messages.filter { $0.id < m.id }
        let said = before.filter { $0.authorID == user.id }
        let answered = before.contains { asked in
            guard asked.authorID == me, written.timeIntervalSince(asked.writtenAt) < ChatWork.waitsFor else { return false }
            switch ChatWork.of(asked, agent: agent, names: names, said: said, now: written) {
            case .waiting, .working: return true
            default: return false
            }
        }
        return answered ? .answered : nil
    }
}
