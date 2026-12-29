import Foundation
import Testing
@testable import WxCore

/// fixtures/trash.json: the words the web's Wx.TrashWords shows too.
@Suite struct TrashWordsTests {
    struct Fixture: Decodable {
        struct About: Decodable { let kind: String, list: String?, count: Int?, by: String?, days: Int?, text: String }
        struct Delete: Decodable { let kind: String, title: String, count: Int?, ask: String, message: String }
        struct Empty: Decodable { let mine: Int, others: Int, ask: String, message: String }
        struct Nothing: Decodable { let days: Int?, text: String }
        struct Reading: Decodable {
            struct Line: Decodable, Equatable { let kind: String, text: String, mark: String?, level: Int? }
            let blocks: [PageBlock], lines: [Line]
        }
        let reading: Reading
        let about: [About], delete: [Delete], empty_trash: [Empty], nothing: [Nothing]
    }

    @Test func words() throws {
        let f = try Fixtures.load("trash.json", as: Fixture.self)
        #expect(!f.about.isEmpty && !f.delete.isEmpty && !f.empty_trash.isEmpty && !f.nothing.isEmpty)
        for c in f.about { #expect(TrashWords.about(try #require(.init(rawValue: c.kind)), list: c.list, count: c.count, by: c.by, daysLeft: c.days) == c.text) }
        for c in f.about { #expect(c.text.hasSuffix(TrashWords.left(days: c.days) ?? "Inbox")) }
        for c in f.delete {
            let q = TrashWords.deleting(try #require(.init(rawValue: c.kind)), title: c.title, count: c.count)
            #expect(q.ask == c.ask && q.message == c.message)
        }
        for c in f.empty_trash {
            let q = TrashWords.emptying(mine: c.mine, others: c.others)
            #expect(q.ask == c.ask && q.message == c.message)
        }
        for c in f.nothing { #expect(TrashWords.nothing(days: c.days) == c.text) }
    }

    @Test("An open item's page reads as its blocks say")
    func readingPage() throws {
        let f = try Fixtures.load("trash.json", as: Fixture.self).reading
        let lines = TrashReading.lines(PageText.draw(f.blocks, PageChildren())).map { line -> Fixture.Reading.Line in
            if case .item(let mark, let level) = line.kind { return .init(kind: "item", text: line.text, mark: mark, level: level) }
            return .init(kind: String(describing: line.kind), text: line.text, mark: nil, level: nil)
        }
        #expect(lines == f.lines)
    }

    private func store(role: String) throws -> Store {
        let store = try Store()
        try store.setMeta("user_id", "me")
        try store.write { db in
            try ListRecord(id: "l", revision: 1, title: "Trip", createdByID: "me").insert(db)
            try MembershipRecord(id: "m", revision: 1, userID: "me", listID: "l", role: role, canInvite: false, status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil).insert(db)
            try UserRecord(id: "ben", revision: 1, name: "Ben Brooks", email: "ben@example.com").insert(db)
            let task = TaskRecord(id: "t", revision: 1, listID: "l", title: "Pack", position: "a0")
            try Store.putInTrash(db, id: "t", type: .task, listID: "l", title: "Pack", count: nil, revision: 1, at: "2026-12-10T12:00:00Z", by: "ben", object: try task.json(), prior: nil)
            try SubtaskRecord(id: "s", revision: 1, taskID: "t", listID: "l", title: "Socks", completed: true, position: "a0", createdByID: "me").insert(db)
            try CommentRecord(id: "c", revision: 1, taskID: "t", listID: "l", authorID: "ben", text: "Two pairs").insert(db)
        }
        return store
    }

    @Test("What each role sees and may do")
    func roles() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-20T12:00:00Z"))
        for (role, putBack, delete) in [("owner", true, true), ("editor", true, false), ("viewer", false, false)] {
            let store = try store(role: role)
            try store.setMeta(Store.trashDaysKey, "30")
            let content = try TrashContent.make(store, now: now)
            let row = try #require(content.rows.first)
            #expect(row.about == "Trip · Deleted by Ben Brooks · 20 days left")
            #expect(row.left == "20 days left")
            #expect(row.aboutWhole == "Trip · Deleted by Ben Brooks · 20\u{00A0}days\u{00A0}left")
            #expect(row.canPutBack == putBack && row.canDelete == delete, "\(role)")
            #expect((content.emptying != nil) == delete, "\(role)")
        }
    }

    @Test("An item reads as it was: its page, subtasks and comments")
    func reading() throws {
        #expect(try TrashReading.lines("t", store(role: "viewer")).map { [String(describing: $0.kind), $0.text] } == [["subtask(done: true)", "Socks"], [#"comment(by: "Ben Brooks")"#, "Two pairs"]])
    }

    @Test("Automatic shows it when there's something in it")
    func shown() throws {
        let store = try store(role: "owner")
        #expect(try store.showsTrash())
        try store.write { db in try db.execute(sql: "DELETE FROM trash") }
        #expect(try store.showsTrash() == false)
        try store.write { db in try SettingRecord(id: "s1", revision: 1, userID: "me", key: TrashWords.setting, value: "show").insert(db) }
        #expect(try store.showsTrash())
    }
}
