import Foundation
import Testing
@testable import WxCore

/// The row's right side, in fixtures/row_indicators.json's order (the web passes the same cases).
struct RowIndicatorTests {
    struct Fixture: Decodable {
        struct Case: Decodable { let name: String; let has: [String: Bool]; let shows: [String] }
        let cases: [Case]
    }

    func fixture() throws -> Fixture {
        let url = Fixtures.repo
            .appendingPathComponent("fixtures/row_indicators.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    @Test func theFixtureCasesShowInOrder() throws {
        for c in try fixture().cases {
            let h = { (k: String) in c.has[k] ?? false }
            // A row's content made from what the case has, so a reminder takes the date's place as in the apps.
            var task = TaskRecord(id: "t1", revision: 1, listID: "l1", title: "Milk", position: "a0")
            task.assigneeID = h("assignee") ? "u1" : nil
            task.dueDate = h("date") ? "2027-01-15" : nil
            let row = TaskRowContent(task: task, state: TaskRowState(task: task, pending: PendingCompletions()), listName: nil,
                                     subtasksDone: 1, subtasksTotal: h("subtasks") ? 4 : 0, comments: h("comments") ? 3 : 0, unreadComments: 0,
                                     today: "2027-01-10", links: h("links") ? 2 : 0, reminder: h("reminder"))
            #expect(RowIndicator.shown(row, here: h("here")).map(\.rawValue) == c.shows, "\(c.name)")
        }
    }

    @Test func aRowsOwnContentPicksItsIndicators() throws {
        let store = try Store(path: nil)
        try store.write { db in
            try ListRecord(id: "l1", revision: 1, title: "Groceries", position: "a0").insert(db)
            var task = TaskRecord(id: "t1", revision: 1, listID: "l1", title: "Milk", position: "a0")
            task.assigneeID = "u1"
            task.dueDate = "2027-01-15"
            try task.insert(db)
            try SubtaskRecord(id: "s1", revision: 1, taskID: "t1", listID: "l1", title: "Oat", completed: false, position: "a0", createdByID: nil).insert(db)
        }
        let task = try #require(try store.fetch(TaskRecord.self, id: "t1"))
        let row = TaskRowContent.make(task, store: store, pending: PendingCompletions(), showList: false, now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(RowIndicator.shown(row, here: false) == [.subtasks, .date, .assignee])
        #expect(RowIndicator.shown(row, here: true) == [.here, .subtasks, .date, .assignee])
    }
}
