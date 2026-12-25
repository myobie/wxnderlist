import Foundation
import Testing
@testable import WxCore

struct QuickAddFixtures: Decodable {
    struct Case: Decodable {
        let input: String
        let languages: [String]?
        let title: String
        let due_date: String?
        let remind_at: String?
        let recurrence_type: String?
        let recurrence_interval: Int?
        let recurrence_days: [Int]?
        let starred: Bool?
        let tags: [String]?
    }
    struct Suggestion: Decodable {
        let input: String
        let languages: [String]?
        let label: String?
        let title: String?
    }
    let now: String
    let time_zone: String
    let cases: [Case]
    let suggestions: [Suggestion]
    let adding: [Case]
}

@Suite struct QuickAddTests {
    @Test func sharedFixtures() throws {
        let fixtures = try Fixtures.load("quick_add.json", as: QuickAddFixtures.self)
        let now = ISO8601DateFormatter().date(from: fixtures.now)!
        let zone = TimeZone(identifier: fixtures.time_zone)!
        for c in fixtures.cases {
            let got = QuickAdd.parse(c.input, now: now, timeZone: zone, languages: c.languages ?? [])
            let expected = QuickAdd(
                title: c.title, dueDate: c.due_date, remindAt: c.remind_at, recurrenceType: c.recurrence_type,
                recurrenceInterval: c.recurrence_interval, recurrenceDays: c.recurrence_days, starred: c.starred ?? false, tags: c.tags ?? [])
            #expect(got == expected, "\(c.input)")
        }
    }

    /// The add fields offer a date to tap; tapped, its dates go with the words left.
    @Test func suggestionsAndAdding() throws {
        let fixtures = try Fixtures.load("quick_add.json", as: QuickAddFixtures.self)
        let now = ISO8601DateFormatter().date(from: fixtures.now)!
        let zone = TimeZone(identifier: fixtures.time_zone)!
        for c in fixtures.suggestions {
            let got = QuickAdd.suggestion(for: c.input, now: now, timeZone: zone, languages: c.languages ?? [])
            #expect(got?.label == c.label, "\(c.input)")
            #expect(got?.quick.title == c.title, "\(c.input)")
            if let got {
                // Tapped: what the field then holds, added with those dates, is the full reading less its star.
                let added = QuickAdd.adding(got.quick.title, accepted: got.quick, now: now, timeZone: zone)
                var full = QuickAdd.parse(c.input, now: now, timeZone: zone, languages: c.languages ?? [])
                full.title = added.title
                full.tags = added.tags
                #expect(added == full, "\(c.input)")
            }
        }
        for c in fixtures.adding {
            let got = QuickAdd.adding(c.input, accepted: nil, now: now, timeZone: zone)
            #expect(got == QuickAdd(title: c.title, starred: c.starred ?? false, tags: c.tags ?? []), "\(c.input)")
        }
    }

    @Test func searchFindsTitlesPagesAndCommentsNotOldNotes() throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        try store.write { db in
            try ListRecord(id: "l1", revision: 1, title: "Home").insert(db)
            try MembershipRecord(id: "m1", revision: 1, userID: "me", listID: "l1", role: "owner", canInvite: true, status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil).insert(db)
            // A list I'm only invited to: downloaded, but never found until I accept.
            try ListRecord(id: "l2", revision: 1, title: "Party").insert(db)
            try MembershipRecord(id: "m2", revision: 1, userID: "me", listID: "l2", role: "editor", canInvite: false, status: "pending", invitedByID: nil, sidebarPosition: "a1", privateFolderID: nil).insert(db)
            try TaskRecord(id: "t3", revision: 1, listID: "l2", title: "Garden fence party #garden #party", position: "a0").insert(db)
            try TaskRecord(id: "t1", revision: 1, listID: "l1", title: "Fix the #garden fence", position: "a0").insert(db)
            try TaskRecord(id: "t2", revision: 1, listID: "l1", title: "Groceries", position: "a1").insert(db)
            try db.execute(
                sql: "INSERT INTO notes (id, revision, task_id, list_id, body, plain_text, checklist, checklist_total, checklist_done) VALUES ('n1', 1, 't2', 'l1', x'', ?, '[]', 2, 0)",
                arguments: ["- [ ] parsley #herbs"])
            try PageRecord(id: "p1", revision: 1, taskID: "t2", listID: "l1", body: Data(), plainText: "[ ] tomatoes\n[ ] basil", createdByID: nil).insert(db)
            try db.execute(sql: "INSERT INTO comments (id, revision, task_id, list_id, author_id, text) VALUES ('c1', 1, 't1', 'l1', 'u1', 'Bring the hammer')")
        }
        #expect(try store.search("fence").map(\.task.id) == ["t1"])
        #expect(try store.search("basil").map(\.task.id) == ["t2"])
        #expect(try store.search("hammer").map(\.task.id) == ["t1"])
        #expect(try store.search("tom").map(\.task.id) == ["t2"])  // prefix
        #expect(try store.search("parsley").isEmpty)  // an old note row: notes are gone
        #expect(try store.tagged("garden").map(\.id) == ["t1"])
        #expect(try store.tags() == ["garden"])

        try store.write { db in _ = try TaskRecord.deleteOne(db, key: "t1") }
        #expect(try store.search("fence").isEmpty)
    }

    /// Open to-dos come before completed ones (⌘K, search), however well a completed one
    /// matches: here thirty completed "Paint" beat the open one on the words alone.
    @Test func searchPutsOpenToDosBeforeCompletedOnes() throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        try store.write { db in
            try ListRecord(id: "l1", revision: 1, title: "Home").insert(db)
            try MembershipRecord(id: "m1", revision: 1, userID: "me", listID: "l1", role: "owner", canInvite: true, status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil).insert(db)
            for i in 0..<30 {
                var done = TaskRecord(id: String(format: "done%02d", i), revision: 1, listID: "l1", title: "Paint", position: "a\(i)")
                done.completed = true
                try done.insert(db)
            }
            try TaskRecord(id: "open", revision: 1, listID: "l1", title: "Paint the garden shed door a nice deep blue", position: "b0").insert(db)
        }
        let found = try store.search("paint", limit: 8).map(\.task.id)
        #expect(found.first == "open", "\(found)")
        #expect(found.count == 8)
    }

    /// wx tag add / rm: tags live in the title's text.
    @Test func addingAndRemovingATag() {
        #expect(QuickAdd.adding(tag: "feature", to: "Fix the sidebar") == "Fix the sidebar #feature")
        #expect(QuickAdd.adding(tag: "#feature", to: "Fix the sidebar ") == "Fix the sidebar #feature")
        // Already there (any case): unchanged.
        #expect(QuickAdd.adding(tag: "feature", to: "Fix #Feature the sidebar") == "Fix #Feature the sidebar")
        #expect(QuickAdd.adding(tag: "", to: "Fix") == "Fix")

        #expect(QuickAdd.removing(tag: "feature", from: "Fix the sidebar #feature") == "Fix the sidebar")
        #expect(QuickAdd.removing(tag: "#FEATURE", from: "Fix #feature the sidebar") == "Fix the sidebar")
        #expect(QuickAdd.removing(tag: "feature", from: "#feature Fix") == "Fix")
        // Only that tag: not one it begins, not a word without #.
        #expect(QuickAdd.removing(tag: "feat", from: "Fix #feature feat") == "Fix #feature feat")
        #expect(QuickAdd.removing(tag: "mac", from: "#mac-app #mac done") == "#mac-app done")
    }
}
