import Foundation
import Testing
@testable import WxCore

/// Group by: the sections a list or smart list shows, and what the pill offers where.
/// The same cases as the web (fixtures/grouping.json).
struct GroupByTests {
    struct Cases: Decodable {
        struct Item: Decodable {
            let id: String
            let title: String
            let list: String?
            let list_title: String?
            let list_rank: Int?
            let due: String?
            let added: String?
            let completed: String?
            let starred: Bool?
            let assignee: String?
            let assignee_name: String?
            let agent: Bool?
            let status: String?
        }
        struct Case: Decodable {
            let name: String
            let by: String
            let today: String?
            let items: [Item]
            let sections: [[Part]]?
        }
        enum Part: Decodable, Equatable {
            case text(String), ids([String])
            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let ids = try? c.decode([String].self) { self = .ids(ids) } else { self = .text(try c.decode(String.self)) }
            }
        }
        struct Choice: Decodable {
            let smart: String?
            let choices: [String]
            let standard: String
            let standard_overdue: String
        }
        struct Quiet: Decodable {
            let name: String
            let status: String
            let hours_since: Double
            let section: String
        }
        let today: String
        let cases: [Case]
        let choices: [Choice]
        let quiet: [Quiet]?
    }

    static func item(_ i: Cases.Item) -> Grouping.Item {
        Grouping.Item(id: i.id, title: i.title, listID: i.list ?? "", listTitle: i.list_title ?? "", listRank: i.list_rank ?? 0, dueDate: i.due, addedDay: i.added, completedDay: i.completed, starred: i.starred ?? false,
                                 assigneeID: i.assignee, assigneeName: i.assignee_name, assigneeIsAgent: i.agent ?? false, agentStatus: i.status)
    }

    @Test func sectionsForEachGrouping() throws {
        let fixture = try Fixtures.load("grouping.json", as: Cases.self)
        for c in fixture.cases {
            let by = try #require(Grouping(rawValue: c.by), "\(c.name)")
            let sections = by.sections(c.items.map(Self.item), today: c.today ?? fixture.today)
            #expect(sections?.map { [Cases.Part.text($0.id), .text($0.title), .ids($0.ids)] } == c.sections, "\(c.name)")
        }
    }

    @Test func choicesAndStandardPerView() throws {
        for c in try Fixtures.load("grouping.json", as: Cases.self).choices {
            let smart = c.smart.map { Store.SmartList(rawValue: $0) }
            #expect(smart != .some(nil), "no smart list \(c.smart ?? "")")
            let kind = smart ?? nil
            #expect(Grouping.choices(smart: kind).map(\.rawValue) == c.choices, "\(c.smart ?? "list")")
            #expect(Grouping.standard(smart: kind).rawValue == c.standard, "\(c.smart ?? "list")")
            #expect(Grouping.standard(smart: kind, overdue: true).rawValue == c.standard_overdue, "\(c.smart ?? "list") overdue")
        }
    }

    @Test func overdueMeansAnOpenToDoDueBeforeToday() {
        func task(_ due: String?, done: Bool = false) -> TaskRecord {
            var t = TaskRecord(id: UUIDv7.generate(), revision: 1, listID: "l1", title: "x", position: "a0")
            t.dueDate = due
            t.completed = done
            return t
        }
        #expect(!Grouping.overdue([task("2026-12-13"), task(nil), task("2026-12-14")], today: "2026-12-13"))
        #expect(!Grouping.overdue([task("2026-12-12", done: true)], today: "2026-12-13"))
        #expect(Grouping.overdue([task("2026-12-13"), task("2026-12-12")], today: "2026-12-13"))
        // Today's button and the ⋯ say so then; a pick still wins.
        #expect(GroupPill.make(pillRow: true, smart: .today, chosen: nil, overdue: true)?.accessibilityLabel == "Grouped by date")
        #expect(Grouping.applied(.ungrouped, smart: .today, overdue: true) == .ungrouped)
    }

    /// Completed grouped by date completed: newest first inside each day, one just ticked under Today
    /// before the server's time arrives and after it, and opened again it's gone, its group too.
    @Test func completedByTheDayItWasCompleted() throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        let now = Date(), iso = ISO8601DateFormatter()
        func done(_ title: String, _ at: Date?, list: String = "l1") -> TaskRecord {
            var t = TaskRecord(id: UUIDv7.generate(), revision: 1, listID: list, title: title, position: "a0")
            t.completed = true
            t.completedAt = at.map(iso.string(from:))
            return t
        }
        func shown(_ tasks: [TaskRecord]) throws -> [String]? {
            try store.sections(Store.newestCompletedFirst(tasks), by: .completed)?.flatMap { ["# " + $0.title] + $0.tasks.map(\.title) }
        }
        let old = done("Old", now.addingTimeInterval(-3 * 86400)), older = done("Older", now.addingTimeInterval(-4 * 86400))
        var ticked = done("Just ticked", nil)
        let want = ["# Today", "Just ticked", "# Previous 7 days", "Old", "Older"]
        #expect(try shown([older, ticked, old]) == want)
        ticked.completedAt = iso.string(from: now)
        #expect(try shown([older, ticked, old]) == want)
        #expect(try shown([older, old]) == ["# Previous 7 days", "Old", "Older"])
        // Nothing in it is dragged to another group.
        #expect(try store.groupDrop([(task: old, from: "completed:7")], on: "completed:today", by: .completed).isEmpty)
    }

    @Test func quietIsWorkingWithNothingFromTheAgentForADay() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for q in try #require(try Fixtures.load("grouping.json", as: Cases.self).quiet) {
            let status = try #require(AgentWorkStatus(rawValue: q.status))
            #expect(AgentsList.section(status, lastActivity: now.addingTimeInterval(-q.hours_since * 3600), now: now) == q.section, "\(q.name)")
        }
        #expect(AgentsList.section(.working, lastActivity: nil, now: now) == "working")
    }

    @Test func aPickTheViewDoesNotOfferFallsBackToItsStandard() {
        // Picked in Starred (by list), then a list (no list grouping there): not grouped.
        #expect(Grouping.applied(.list, smart: nil) == .ungrouped)
        #expect(Grouping.applied(nil, smart: .starred) == .list)
        #expect(Grouping.applied(.ungrouped, smart: .starred) == .ungrouped)
        #expect(Grouping.applied(.date, smart: nil) == .date)
    }

    @Test func daysReadTogetherAreTheDaysReadOneByOne() {
        // Every 5 hours over a year (its clock changes too), forwards, backwards and jumping about.
        let times = (0..<1752).map { Date(timeIntervalSince1970: 1_790_000_000 + Double($0) * 18_000) }
        for order in [times, times.reversed(), times.indices.map { times[$0 * 701 % times.count] }] {
            var days = Store.LocalDays()
            #expect(order.map { days.day(of: $0) } == order.map { Store.localDate($0) })
            // As the server writes them, with and without parts of a second.
            for style in [Date.ISO8601FormatStyle(includingFractionalSeconds: true), .iso8601] {
                var days = Store.LocalDays()
                #expect(order.map { days.day(of: $0.formatted(style)) } == order.map { Store.localDate($0) })
            }
        }
        // The first and last moments of a day here.
        var days = Store.LocalDays()
        let day = Calendar.current.dateInterval(of: .day, for: times[0])!
        for (time, at) in [(day.start, 0.0), (day.end, -0.001), (day.end, 0), (day.start, -0.001)] {
            let time = time.addingTimeInterval(at)
            #expect(days.day(of: time.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))) == Store.localDate(time))
        }
        #expect(days.day(of: "not a time") == nil)
    }

    /// Date completed is offered in Completed alone.
    @Test func dateCompletedIsCompletedsAlone() {
        for smart in [nil] + Store.SmartList.allCases.map(Optional.some) {
            #expect(Grouping.choices(smart: smart).contains(.completed) == (smart == .completed), "\(String(describing: smart))")
        }
        #expect(Grouping.applied(.completed, smart: .all) == .list && Grouping.applied(.date, smart: .completed) == .ungrouped)
        #expect(GroupPill.make(pillRow: true, smart: .completed, chosen: .completed)?.accessibilityLabel == "Grouped by date completed")
    }

    /// Agent status is offered in every list and smart list (but Completed), not only Agents.
    @Test func agentStatusIsAChoiceEverywhere() {
        for smart in [nil] + Store.SmartList.allCases.map(Optional.some) where smart != .completed {
            #expect(Grouping.choices(smart: smart).contains(.status), "\(String(describing: smart))")
        }
        #expect(Grouping.applied(.status, smart: nil) == .status)
    }

    /// Grouped by tag, Eggs is under #shop and #weekend: the row you picked stays the selected
    /// one (so ↓ goes on from it); selected some other way (a new to-do, another device), its first.
    @Test func aToDoInTwoSectionsIsSelectedInTheRowPicked() {
        let rows: [(id: String, key: String)?] = [nil, ("eggs", "tag:shop/eggs"), ("bread", "tag:shop/bread"), nil, ("eggs", "tag:weekend/eggs"), nil, ("milk", "tag/milk")]
        #expect(Grouping.selectedRows(["eggs"], rows: rows, picked: ["tag:weekend/eggs"]) == [4])
        #expect(Grouping.selectedRows(["eggs"], rows: rows, picked: []) == [1])
        #expect(Grouping.selectedRows(["eggs", "milk"], rows: rows, picked: ["tag:weekend/eggs"]) == [4, 6])
        // Picked, then it left that section (its tag removed): its first row elsewhere.
        #expect(Grouping.selectedRows(["eggs"], rows: rows, picked: ["tag:home/eggs"]) == [1])
        #expect(Grouping.selectedRows([], rows: rows, picked: ["tag:shop/eggs"]) == [])
    }

    @Test func aRowsKeyIsItsSectionAndItsToDo() throws {
        let task = TaskRecord(id: "eggs", revision: 1, listID: "l", title: "Eggs #shop #weekend", position: "a0")
        let row = TaskRowContent(task: task, state: TaskRowState(task: task, pending: PendingCompletions()), listName: nil, subtasksDone: 0, subtasksTotal: 0, comments: 0, unreadComments: 0, today: "2026-12-13")
        #expect(row.rowKey == "eggs")
        #expect(row.inSection("tag:shop").rowKey == "tag:shop/eggs" && row.inSection("tag:shop") != row.inSection("tag:weekend"))
        #expect(row.inSection("tag:shop").id == "eggs")
    }

    @Test func storeSectionsCarryTheTasks() async throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        let home = try await engine.createList(title: "Home")
        let milk = try await engine.createTask(listID: home.id, title: "Milk #shop")
        let sam = try await engine.createTask(listID: home.id, title: "Call Sam")
        let both = try await engine.createTask(listID: home.id, title: "Eggs #shop #weekend")
        let sections = try #require(try store.sections([milk, sam, both], by: .tag))
        #expect(sections.map(\.title) == ["#shop", "#weekend", "No tag"])
        #expect(sections.map { $0.tasks.map(\.title) } == [["Milk #shop", "Eggs #shop #weekend"], ["Eggs #shop #weekend"], ["Call Sam"]])
        let byList = try #require(try store.sections([milk, sam], by: .list))
        #expect(byList.map(\.title) == ["Home"])
        #expect(try store.sections([milk, sam], by: .ungrouped) == nil)
    }

    /// The server's times are read as a formatter made for each one reads them.
    @Test func serverTimesReadTheSame() {
        func fresh(_ s: String) -> Date? {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: s)
        }
        let times = ["2026-12-21T09:30:00Z", "2026-12-21T09:30:00.123Z", "2026-12-21T23:59:59.999999Z", "2026-02-28T23:30:00+05:30",
                     "2024-02-29T00:00:00.5-08:00", "1999-12-31T23:59:60Z", "2026-13-01T00:00:00Z", "2026-12-21", "2026-12-21 09:30:00", "", "soon"]
        // Twice, mixed: one read leaves nothing behind for the next.
        for s in times + times.reversed() { #expect(Store.parseServerTime(s) == fresh(s), "\(s)") }
        for s in times where fresh(s) != nil {
            let task = TaskRecord(id: UUIDv7.generate(), revision: 1, listID: "l", title: "x", position: "a0")
            var made = task
            made.createdAt = s
            #expect(Store.addedDay(made) == fresh(s).map { Store.localDate($0) })
        }
    }

    /// By date added: the day the server made it, on this device's day; not synced yet, the
    /// time in its id (UUIDv7).
    @Test func dateAddedIsWhenItWasMade() async throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        let home = try await engine.createList(title: "Home")
        let fresh = try await engine.createTask(listID: home.id, title: "Just now")
        #expect(fresh.createdAt == nil)
        #expect(Store.addedDay(fresh) == Store.localDate())
        var old = try await engine.createTask(listID: home.id, title: "Long ago")
        let then = Date().addingTimeInterval(-400 * 24 * 3600)
        old.createdAt = ISO8601DateFormatter().string(from: then)
        #expect(Store.addedDay(old) == Store.localDate(then))
        let sections = try #require(try store.sections([old, fresh], by: .added))
        #expect(sections.map(\.title) == ["Today", String(Store.localDate(then).prefix(4))])
        #expect(sections.map { $0.tasks.map(\.title) } == [["Just now"], ["Long ago"]])
        #expect(Grouping.added.label == "Date added")
    }

    /// The Agents smart list: my agents' open to-dos (or everyone's), grouped by status;
    /// working with nothing from the agent for a day is Quiet.
    @Test func theAgentsListMineOrEveryonesByStatus() async throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        let trip = try await engine.createList(title: "Trip")
        try store.write { db in
            try UserRecord(id: "me", revision: 1, rootID: nil, name: "Ann", email: "ann@x", avatarKey: nil, kind: "person", ownerID: nil).insert(db)
            try UserRecord(id: "sam", revision: 1, rootID: nil, name: "Sam", email: "sam@x", avatarKey: nil, kind: "person", ownerID: nil).insert(db)
            try UserRecord(id: "claude", revision: 1, rootID: nil, name: "Claude", email: "c@agents", avatarKey: nil, kind: "agent", ownerID: "me").insert(db)
            try UserRecord(id: "helper", revision: 1, rootID: nil, name: "Helper", email: "h@agents", avatarKey: nil, kind: "agent", ownerID: "sam").insert(db)
        }
        let now = Date()
        func assign(_ title: String, to who: String, hoursAgo: Double, claimed: Bool = false) async throws -> TaskRecord {
            let t = try await engine.createTask(listID: trip.id, title: title)
            try store.write { db in
                var r = try #require(try TaskRecord.fetchOne(db, key: t.id))
                r.assigneeID = who
                r.assignedAt = ISO8601DateFormatter().string(from: now.addingTimeInterval(-hoursAgo * 3600))
                r.agentClaimed = claimed
                try r.update(db)
            }
            return try #require(try store.fetch(TaskRecord.self, id: t.id))
        }
        let draft = try await assign("Draft the plan", to: "claude", hoursAgo: 48, claimed: true)
        _ = try await assign("Research", to: "helper", hoursAgo: 1)
        _ = try await assign("Groceries", to: "sam", hoursAgo: 1)
        let fresh = try await assign("Book it", to: "claude", hoursAgo: 2)
        try store.write { db in
            try CommentRecord(id: UUIDv7.generate(now: now.addingTimeInterval(-600)), revision: 1, taskID: fresh.id, listID: trip.id, authorID: "claude", text: "On it", editedAt: nil).insert(db)
        }
        #expect(Set(try store.agentsList(.mine).map(\.title)) == ["Draft the plan", "Book it"])
        #expect(Set(try store.agentsList(.everyone).map(\.title)) == ["Draft the plan", "Book it", "Research"])
        #expect(try store.smartList(.agents).map(\.id) == store.agentsList(.mine).map(\.id))
        // Narrowed: to one agent, to what's asked of any of them, and never to what no agent has.
        #expect(try store.agentsList(.mine, query: ItemQuery("assigned:helper")).map(\.title) == ["Research"])
        #expect(try store.agentsList(.mine, query: ItemQuery("assigned:my-agents draft")).map(\.title) == ["Draft the plan"])
        #expect(try store.agentsList(.mine, query: ItemQuery("assigned:my-agents research")).isEmpty)
        #expect(try store.agentsList(.everyone, query: ItemQuery("assigned:my-agents research")).map(\.title) == ["Research"])
        #expect(try store.agentsList(.mine, query: ItemQuery("assigned:sam")).isEmpty)
        #expect(ItemQuery("is:starred").kept(in: .agents) == ItemQuery("is:starred assigned:my-agents"))
        // Draft: claimed two days ago, nothing since: Quiet. Book it: a comment ten minutes ago: Working. Research: Queued.
        let sections = try #require(try store.sections(try store.agentsList(.everyone), by: .status))
        #expect(sections.map(\.title) == ["Working", "Queued", "Quiet"])
        #expect(sections.map { $0.tasks.map(\.title) } == [["Book it"], ["Research"], ["Draft the plan"]])
        #expect(try store.agentLastActivity(draft).map { abs($0.timeIntervalSince(now.addingTimeInterval(-48 * 3600))) < 2 } == true)
        #expect(Grouping.applied(nil, smart: .agents) == .status)
    }

    @Test func thePillShowsOnlyWithThePillRow() {
        // No row (no tags, one kind of item): Group By is in the ⋯ alone.
        #expect(GroupPill.make(pillRow: false, smart: nil, chosen: .date) == nil)
        // Completed's is off until something is picked.
        #expect(GroupPill.make(pillRow: true, smart: .completed, chosen: nil)?.on == false)
        let pill = try! #require(GroupPill.make(pillRow: true, smart: nil, chosen: nil))
        #expect(pill.choices == Grouping.choices(smart: nil))
        #expect(!pill.on && pill.accessibilityLabel == "Group by")
    }

    @Test func aSetPillIsOnAndSaysWhatItGroupsBy() {
        let pill = try! #require(GroupPill.make(pillRow: true, smart: nil, chosen: .date))
        #expect(pill.on && pill.accessibilityLabel == "Grouped by date")
        #expect(GroupPill.make(pillRow: true, smart: nil, chosen: .added)?.accessibilityLabel == "Grouped by date added")
        // Picked back to None: off again.
        #expect(GroupPill.make(pillRow: true, smart: nil, chosen: .ungrouped)?.on == false)
        // Agents (its switcher is the row) groups by status until something else is picked.
        #expect(GroupPill.make(pillRow: true, smart: .agents, chosen: nil)?.accessibilityLabel == "Grouped by agent status")
    }
}
