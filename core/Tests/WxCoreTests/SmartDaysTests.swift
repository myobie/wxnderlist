import Foundation
import GRDB
import Testing
@testable import WxCore

/// Today and Tomorrow: what's in them on the person's day, in their zone
/// (fixtures/smart_days.json, shared with the server), and when Tomorrow shows.
@Suite struct SmartDaysTests {
    struct Fixture: Decodable {
        struct Todo: Decodable {
            let due_date: String?
            let completed: Bool
            let `in`: String?
        }
        struct Case: Decodable {
            let name: String
            let now: String
            let time_zone: String
            let today: String
            let tomorrow: String
            let todos: [Todo]
        }
        let cases: [Case]
    }

    func fixture() throws -> Fixture {
        let url = Fixtures.repo
            .appendingPathComponent("fixtures/smart_days.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    /// A store where I'm "me" with one list, holding these to-dos (ids t0, t1, …).
    func store(_ todos: [(due: String?, completed: Bool)]) throws -> Store {
        let store = try Store()
        try store.write { db in
            try db.execute(sql: "INSERT INTO meta (key, value) VALUES ('user_id', 'me')")
            try ListRecord(id: "l1", revision: 1, title: "Home").insert(db)
            try MembershipRecord(id: "m1", revision: 1, userID: "me", listID: "l1", role: "owner", canInvite: true, status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil).insert(db)
            for (i, t) in todos.enumerated() {
                var task = TaskRecord(id: "t\(i)", revision: 1, listID: "l1", title: "t\(i)", position: "a\(i)", dueDate: t.due)
                task.completed = t.completed
                try task.insert(db)
            }
        }
        return store
    }

    @Test func todayAndTomorrowHoldTheSameToDosAsTheServer() throws {
        let cases = try fixture().cases
        #expect(cases.count >= 7)
        for c in cases {
            let now = try #require(ISO8601DateFormatter().date(from: c.now), "\(c.name)")
            let zone = try #require(TimeZone(identifier: c.time_zone), "\(c.name)")
            // The person's day, as MCP and the apps reckon it.
            #expect(MCPAnswers.day(now, in: zone) == c.today, "\(c.name)")
            #expect(Store.dayAfter(c.today) == c.tomorrow, "\(c.name)")

            for t in c.todos {
                #expect(Store.holds(.today, dueDate: t.due_date, completed: t.completed, today: c.today) == (t.in == "today"), "\(c.name): \(t)")
                #expect(Store.holds(.tomorrow, dueDate: t.due_date, completed: t.completed, today: c.today) == (t.in == "tomorrow"), "\(c.name): \(t)")
            }
            // And the smart lists themselves, from the store.
            let store = try store(c.todos.map { ($0.due_date, $0.completed) })
            let ids = { (kind: String) in Set(c.todos.enumerated().filter { $0.element.in == kind }.map { "t\($0.offset)" }) }
            #expect(Set(try store.smartList(.today, today: c.today).map(\.id)) == ids("today"), "\(c.name)")
            #expect(Set(try store.smartList(.tomorrow, today: c.today).map(\.id)) == ids("tomorrow"), "\(c.name)")
        }
    }

    @Test func tomorrowComesRightAfterTodayAndIsAutoByDefault() throws {
        #expect(Store.SmartList.allCases == [.assigned, .starred, .today, .tomorrow, .agents, .all, .completed])
        #expect(Store.SmartList.tomorrow.title == "Tomorrow")
        #expect(Store.settingDefaults["smart_list.tomorrow"] == "auto")
    }

    /// Adding a to-do in Today or Tomorrow (or dropping one on it) dates it so it lands there.
    @Test func addedOrDroppedToDosAreDueThatDay() {
        #expect(Store.SmartList.today.dueDate(today: "2026-12-31") == "2026-12-31")
        #expect(Store.SmartList.tomorrow.dueDate(today: "2026-12-31") == "2027-01-01")
        for kind in Store.SmartList.allCases where kind != .today && kind != .tomorrow {
            #expect(kind.dueDate(today: "2026-12-31") == nil)
        }
        for kind in [Store.SmartList.today, .tomorrow] {
            #expect(Store.holds(kind, dueDate: kind.dueDate(today: "2026-12-06"), completed: false, today: "2026-12-06"))
        }
    }

    /// Auto: Tomorrow shows only while something open is due tomorrow. It goes
    /// when the last one is completed or moved to another day, and at midnight
    /// (tomorrow's to-dos are Today's then).
    @Test func tomorrowShowsOnlyWhileSomethingIsDueTomorrow() throws {
        let today = "2026-12-06"
        let store = try store([(today, false)])
        let shown = { try store.visibleSmartLists(today: today).map(\.0) }
        #expect(try shown() == [.today])

        try store.write { db in try TaskRecord(id: "soon", revision: 1, listID: "l1", title: "soon", position: "b0", dueDate: "2026-12-07").insert(db) }
        #expect(try shown() == [.today, .tomorrow])
        #expect(try store.visibleSmartLists(today: today).first { $0.0 == .tomorrow }?.1 == 1)

        // Completed: gone.
        try store.write { db in try db.execute(sql: "UPDATE tasks SET completed = 1 WHERE id = 'soon'") }
        #expect(try shown() == [.today])

        // Back again, then moved to the day after: gone.
        try store.write { db in try db.execute(sql: "UPDATE tasks SET completed = 0 WHERE id = 'soon'") }
        #expect(try shown() == [.today, .tomorrow])
        try store.write { db in try db.execute(sql: "UPDATE tasks SET due_date = '2026-12-08' WHERE id = 'soon'") }
        #expect(try shown() == [.today])

        // At midnight the 7th's to-do is Today's, not Tomorrow's.
        try store.write { db in try db.execute(sql: "UPDATE tasks SET due_date = '2026-12-07' WHERE id = 'soon'") }
        #expect(try store.visibleSmartLists(today: "2026-12-07").map(\.0) == [.today])
        #expect(try store.smartList(.today, today: "2026-12-07").map(\.id) == ["t0", "soon"])

        // Show and hide follow the setting.
        try store.write { db in try SettingRecord(id: "s1", revision: 1, userID: "me", key: "smart_list.tomorrow", value: "show").insert(db) }
        #expect(try store.visibleSmartLists(today: "2026-12-07").map(\.0) == [.today, .tomorrow])
        try store.write { db in try db.execute(sql: "UPDATE settings SET value = 'hide' WHERE id = 's1'") }
        #expect(try shown() == [.today])
    }
}
