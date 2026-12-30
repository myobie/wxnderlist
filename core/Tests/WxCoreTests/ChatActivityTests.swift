import Foundation
import GRDB
import Testing
@testable import WxCore

/// What the activity shows from a list's chat: fixtures/list_chat.json, `activity`, shared with the server (Wx.ChatWork).
struct ChatActivityTests {
    let start = Date(timeIntervalSince1970: 1_767_000_000)

    func at(_ minute: Int) -> Date { start.addingTimeInterval(Double(minute) * 60) }

    /// Ann (me) and Ben, each with an agent, in one list whose chat is empty.
    func store() throws -> Store {
        let store = try Store()
        try store.setMeta("user_id", "ann")
        try store.setMeta(Store.listChatKey, "on")
        try store.write { db in
            try ListRecord(id: "l1", revision: 1, title: "Weekend trip").insert(db)
            for (id, name, owner) in [("ann", "Ann Avery", nil), ("ben", "Ben Okafor", nil), ("claude", "Claude", "ann"), ("garden", "Garden", "ben")] as [(String, String, String?)] {
                try UserRecord(id: id, revision: 1, rootID: nil, name: name, email: "\(id)@example.com", avatarKey: nil, kind: owner == nil ? "person" : "agent", ownerID: owner).insert(db)
                try MembershipRecord(id: UUIDv7.generate(now: at(-60)), revision: 1, userID: id, listID: "l1", role: id == "ann" ? "owner" : "editor", canInvite: false, status: "accepted",
                                     invitedByID: "ann", sidebarPosition: "a0", privateFolderID: nil).insert(db)
            }
        }
        return store
    }

    func say(_ store: Store, _ author: String, _ text: String, minute: Int, answers: String? = nil, pickedUp: String? = nil) throws -> String {
        let written = ISO8601DateFormatter().string(from: at(minute))
        var m = MessageRecord(id: UUIDv7.generate(now: at(minute)), revision: 1, createdAt: written, listID: "l1", authorID: author, text: text, answersID: answers)
        if let pickedUp { m.pickedUp = [pickedUp: written] }
        try store.write { db in try m.insert(db) }
        return m.id
    }

    func chat(_ store: Store) throws -> [Store.ActivityItem] { try store.activity().filter { $0.messageID != nil } }

    @Test func theFixtureCasesShowWhatTheServerShows() throws {
        let cases = try #require(try Fixtures.load("list_chat.json", as: JSONValue.self)["activity"]?.arrayValue)
        #expect(cases.count >= 10)
        for c in cases {
            let store = try store()
            var ids: [String] = []
            for (n, m) in (c["messages"]?.arrayValue ?? []).enumerated() {
                let m = m.arrayValue ?? [], more = m.count > 2 ? m[2] : .null
                ids.append(try say(store, m[0].stringValue ?? "", m[1].stringValue ?? "", minute: n, answers: more["answers"]?.intValue.map { ids[$0] }, pickedUp: more["picked_up"]?.stringValue))
            }
            let shown = try chat(store).reversed().map { item -> JSONValue in [.number(Double(ids.firstIndex(of: item.messageID ?? "") ?? -1)), .string(item.kind.rawValue)] }
            #expect(shown == c["shows"]?.arrayValue, "\(c["name"]?.stringValue ?? "")")
        }
    }

    @Test func itSaysWhereAndReadingTheChatMarksItSeen() throws {
        let store = try store()
        try store.write { db in try TaskRecord(id: "01a2a78c-6ec5-70dc-9eef-d1af135bf3b4", revision: 1, listID: "l1", title: "Book the hut", position: "a0").insert(db) }
        let first = try say(store, "ben", "@Ann can you do wx://task/01a2a78c-6ec5-70dc-9eef-d1af135bf3b4?\n**Today**", minute: 1)
        _ = try say(store, "ben", "@Ann thanks", minute: 2)
        #expect(try chat(store).map(\.text) == ["@Ann thanks", "@Ann can you do Book the hut?\nToday"])
        #expect(try chat(store).map(\.listTitle) == ["Weekend trip", "Weekend trip"])
        #expect(try store.unreadActivityCount() == 2)

        try store.write { db in
            var p = ListPreferenceRecord(id: UUIDv7.generate(), revision: 1, userID: "ann", listID: "l1", sort: "manual", manualOrder: [])
            p.chatReadThroughID = first
            try p.insert(db)
        }
        #expect(try chat(store).map(\.unread) == [true, false])
        #expect(try store.unreadActivityCount() == 1)
        try store.setMeta(Store.listChatKey, "off")
        #expect(try chat(store).isEmpty)
        #expect(try store.unreadActivityCount() == 0)
    }
}
