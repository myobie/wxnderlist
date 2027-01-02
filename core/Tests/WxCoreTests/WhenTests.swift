import Foundation
import GRDB
import Testing
@testable import WxCore

/// The When editor's rules: the cases in fixtures/when.json (the server's Wx.WhenTest passes the same ones),
/// and what the engine writes for each kind of reminder.
@Suite struct WhenTests {
    struct Fixture: Decodable {
        struct Shortcut: Decodable { let name: String; let today: String; let tomorrow: String; let next_week: String }
        struct Month: Decodable { let month: String; let start_week: String; let first_shown: String; let weeks: Int }
        struct Rule: Decodable { let name: String; let due: String; let day_offset: Int; let local_time: String; let time_zone: String; let remind_at: String }
        struct Summary: Decodable {
            struct Reminder: Decodable { let mode: String; let day_offset: Int?; let local_time: String; let local_date: String? }
            let name: String; let reminder: Reminder?; let due: String?; let today: String?
            let recurrence_type: String?; let recurrence_interval: Int?; let text: String
        }
        let shortcuts: [Shortcut]
        let months: [Month]
        let reminder_rules: [Rule]
        let summaries: [Summary]
        struct SwitchOn: Decodable { let name: String; let due: String?; let today: String; let now: String; let reminder: Summary.Reminder }
        let switch_on: [SwitchOn]
        struct RepeatLabel: Decodable { let type: String?; let interval: Int?; let days: [Int]?; let label: String }
        let repeat_labels: [RepeatLabel]
        struct Custom: Decodable {
            struct R: Decodable { let type: String?; let interval: Int?; let days: [Int]? }
            let name: String; let action: String; let from: R; let to: R?; let shown: Bool?
            let due: String?; let today: String?; let unit: String?; let day: Int?; let interval: Int?
        }
        let custom_repeat: [Custom]
        struct RepeatText: Decodable {
            struct Case: Decodable { let text: String; let type: String?; let interval: Int?; let days: [Int]?; let invalid: Bool? }
            let cases: [Case]
        }
        let repeat_text: RepeatText
    }

    func fixture() throws -> Fixture { try Fixtures.load("when.json", as: Fixture.self) }

    static func firstWeekday(_ setting: String) -> Int { ["sunday": 1, "saturday": 7][setting] ?? 2 }

    @Test func shortcuts() throws {
        for c in try fixture().shortcuts {
            let s = When.shortcuts(today: c.today)
            #expect(s.today == c.today, "\(c.name)")
            #expect(s.tomorrow == c.tomorrow, "\(c.name)")
            #expect(s.nextWeek == c.next_week, "\(c.name)")
        }
    }

    @Test func months() throws {
        for c in try fixture().months {
            let first = Self.firstWeekday(c.start_week)
            #expect(When.firstShown(month: c.month, firstWeekday: first) == c.first_shown, "\(c.month) \(c.start_week)")
            let weeks = When.weeks(month: c.month + "-01", firstWeekday: first)
            #expect(weeks.count == c.weeks, "\(c.month) \(c.start_week)")
            #expect(weeks.allSatisfy { $0.count == 7 })
            #expect(weeks.first?.first == c.first_shown)
        }
        #expect(When.month("2026-12-14", adding: 1) == "2027-01-01")
        #expect(When.month("2026-01-31", adding: -1) == "2025-12-01")
    }

    @Test func reminderRules() throws {
        for c in try fixture().reminder_rules {
            let at = ReminderRule.resolve(due: c.due, dayOffset: c.day_offset, time: c.local_time, zone: TimeZone(identifier: c.time_zone)!)
            #expect(ReminderRule.iso(at) == c.remind_at, "\(c.name)")
        }
    }

    @Test func summaries() throws {
        for c in try fixture().summaries {
            let s: When.Summary = switch c.reminder {
            case nil: .off
            case let r? where r.mode == "relative": .relative(dayOffset: r.day_offset!, time: r.local_time)
            case let r?: .fixed(day: r.local_date!, time: r.local_time)
            }
            let text = When.summary(s, due: c.due, recurrenceType: c.recurrence_type, recurrenceInterval: c.recurrence_interval, today: c.today ?? "2026-12-12")
            #expect(text == c.text, "\(c.name)")
        }
    }

    @Test func switchOn() throws {
        for c in try fixture().switch_on {
            let want: When.Summary = c.reminder.mode == "relative"
                ? .relative(dayOffset: c.reminder.day_offset!, time: c.reminder.local_time)
                : .fixed(day: c.reminder.local_date!, time: c.reminder.local_time)
            #expect(When.switchOn(due: c.due, today: c.today, now: c.now) == want, "\(c.name)")
        }
    }

    @Test func headingAndRepeatLabels() {
        #expect(When.heading(due: nil, today: "2026-12-12") == "When")
        #expect(When.heading(due: "2026-12-14", today: "2026-12-12") == "Due Mon, Dec 14")
        #expect(When.heading(due: "2027-01-04", today: "2026-12-12") == "Due Mon, Jan 4, 2027")
        #expect(When.repeatLabel(type: nil, interval: nil) == "Never")
        #expect(When.repeatLabel(type: "week", interval: 2) == "Every 2 weeks")
        #expect(When.repeatLabel(type: "month", interval: 3) == "Every 3 months")
    }

    @Test func repeatLabels() throws {
        for c in try fixture().repeat_labels {
            #expect(When.repeatLabel(type: c.type, interval: c.interval, days: c.days) == c.label)
        }
    }

    /// A repeat written out ("week:2:mon,thu"), as wx --repeat and the assistants take it.
    @Test func repeatText() throws {
        for c in try fixture().repeat_text.cases {
            let got = When.Repeat.parse(c.text)
            if c.invalid == true { #expect(got == nil, "\(c.text)") }
            else { #expect(got == When.Repeat(type: c.type, interval: c.interval, days: c.days), "\(c.text)") }
        }
    }

    @Test func customRepeatEditor() throws {
        for c in try fixture().custom_repeat {
            let from = When.Repeat(type: c.from.type, interval: c.from.interval, days: c.from.days)
            let to = c.to.map { When.Repeat(type: $0.type, interval: $0.interval, days: $0.days) }
            switch c.action {
            case "shown": #expect(from.needsEditor == c.shown, "\(c.name)")
            case "start": #expect(from.started(due: c.due, today: c.today!) == to, "\(c.name)")
            case "unit": #expect(from.unit(c.unit!, due: c.due, today: c.today!) == to, "\(c.name)")
            case "toggle": #expect(from.toggling(c.day!) == to, "\(c.name)")
            case "interval": #expect(from.every(c.interval!) == to, "\(c.name)")
            default: Issue.record("unknown action \(c.action)")
            }
        }
    }

    /// Weekdays are a weekly repeat's: sorted, each once; another repeat, Never or no date drops them.
    @Test func weekdaysAreAWeeklyRepeats() async throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        let list = try await engine.createList(title: "Chores")
        let task = try await engine.createTask(listID: list.id, title: "Bins out")
        func days() throws -> [Int]? { try store.read { db in try TaskRecord.fetchOne(db, key: task.id) }?.recurrenceDays }
        try await engine.setRepeat(task: task.id, "week", 1, days: [4, 1, 4, 9], today: "2026-12-24")
        #expect(try days() == [1, 4])
        #expect(try store.read { db in try TaskRecord.fetchOne(db, key: task.id) }?.dueDate == "2026-12-24")
        try await engine.setRepeat(task: task.id, "week", 2)
        #expect(try days() == nil)
        try await engine.setRepeat(task: task.id, "week", 1, days: [7])
        try await engine.setRepeat(task: task.id, "month", 1, days: [7])
        #expect(try days() == nil)
        try await engine.setRepeat(task: task.id, "week", 1, days: [])
        #expect(try days() == nil)
        try await engine.setRepeat(task: task.id, "week", 1, days: [2])
        try await engine.setDueDate(task: task.id, nil)
        #expect(try days() == nil)
        // What the server sends and is sent: a list of numbers.
        var record = try #require(try store.read { db in try TaskRecord.fetchOne(db, key: task.id) })
        record.recurrenceType = "week"
        record.recurrenceDays = [1, 4]
        let json = try JSONEncoder().encode(record)
        #expect(try JSONDecoder().decode(TaskRecord.self, from: json).recurrenceDays == [1, 4])
        #expect(String(decoding: json, as: UTF8.self).contains("\"recurrence_days\":[1,4]"))
    }

    /// What a repeat counts from is a repeat's: another repeat keeps it, Never and no date take it away,
    /// and a to-do that doesn't repeat never gets it.
    @Test func whatARepeatCountsFrom() async throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        let list = try await engine.createList(title: "Chores")
        let task = try await engine.createTask(listID: list.id, title: "Change the filter")
        func now() throws -> TaskRecord { try #require(try store.fetch(TaskRecord.self, id: task.id)) }
        try await engine.setRepeatFrom(task: task.id, completed: true)
        #expect(try now().recurrenceFrom == nil)

        try await engine.setRepeat(task: task.id, "week", 1, today: "2026-12-24")
        #expect(try !now().repeatsFromCompletion)
        #expect(try When.summary(.relative(dayOffset: -1, time: "18:00"), task: now(), today: "2026-12-20") == "Every Wednesday at 18:00")
        try await engine.setRepeatFrom(task: task.id, completed: true)
        #expect(try now().recurrenceFrom == "completed")
        // The next one can be on any weekday: the reminder names none.
        #expect(try When.summary(.relative(dayOffset: -1, time: "18:00"), task: now(), today: "2026-12-20") == "1 day before at 18:00")
        #expect(try When.summary(.fixed(day: "2026-12-23", time: "18:00"), task: now(), today: "2026-12-20") == "Wed, Dec 23 at 18:00")

        try await engine.setRepeat(task: task.id, "month", 3)
        #expect(try now().repeatsFromCompletion, "another repeat dropped it")
        try await engine.setDueDate(task: task.id, "2027-01-04")
        #expect(try now().repeatsFromCompletion, "another due date dropped it")
        try await engine.setRepeatFrom(task: task.id, completed: false)
        #expect(try now().recurrenceFrom == nil)

        let clears: [(SyncEngine) async throws -> Void] = [
            { try await $0.setRepeat(task: task.id, nil, nil) }, { try await $0.setDueDate(task: task.id, nil) }, { try await $0.clearSchedule(task: task.id) },
        ]
        for clear in clears {
            try await engine.setRepeat(task: task.id, "day", 2, today: "2026-12-24")
            try await engine.setRepeatFrom(task: task.id, completed: true)
            #expect(try now().repeatsFromCompletion)
            try await clear(engine)
            #expect(try now().recurrenceFrom == nil)
        }

        var record = try now()
        record.recurrenceType = "day"
        record.recurrenceFrom = "completed"
        let json = try JSONEncoder().encode(record)
        #expect(String(decoding: json, as: UTF8.self).contains("\"recurrence_from\":\"completed\""))
        #expect(try JSONDecoder().decode(TaskRecord.self, from: json).repeatsFromCompletion)
    }

    /// An app from before this has the to-do without it, at the revision another device set it at: opening
    /// the newer app asks for repeating to-dos and their lists again, and only those.
    @Test func anOlderStoreFetchesWhatRepeatsCountFrom() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wx-repeat-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try DatabaseQueue(path: url.path)
        try Store.migrator.migrate(db, upTo: "v32 agents in chats")
        try db.write { db in
            try db.execute(sql: """
                INSERT INTO roots (id, revision) VALUES ('r1', 5);
                INSERT INTO lists (id, revision, title, position, is_inbox) VALUES ('chores', 5, 'Chores', 'a0', 0), ('trip', 5, 'Trip', 'a1', 0);
                INSERT INTO list_memberships (id, revision, user_id, list_id, role, can_invite, status, sidebar_position) VALUES
                  ('m1', 5, 'me', 'chores', 'owner', 1, 'accepted', 'a0'), ('m2', 5, 'me', 'trip', 'owner', 1, 'accepted', 'a1');
                INSERT INTO tasks (id, revision, list_id, title, position, starred, completed, due_date, recurrence_type, recurrence_interval) VALUES
                  ('filter', 5, 'chores', 'Filter', 'a0', 0, 0, '2026-12-24', 'month', 3), ('new', 0, 'chores', 'New', 'a1', 0, 0, '2026-12-24', 'day', 1),
                  ('once', 5, 'chores', 'Once', 'a2', 0, 0, NULL, NULL, NULL), ('pack', 5, 'trip', 'Pack', 'a0', 0, 0, NULL, NULL, NULL);
                """)
        }
        // (A later step asks for everything again.)
        try Store.migrator.migrate(db, upTo: "v33 repeat from")
        func revisions(_ table: String, _ ids: [String]) throws -> [Int?] {
            try db.read { db in try ids.map { try Int.fetchOne(db, sql: "SELECT revision FROM \(table) WHERE id = ?", arguments: [$0]) } }
        }
        // (One made here that the server hasn't seen stays new.)
        #expect(try revisions("tasks", ["filter", "new", "once", "pack"]) == [-1, 0, 5, 5])
        #expect(try revisions("lists", ["chores", "trip"]) == [-1, 5])
        #expect(try revisions("list_memberships", ["m1", "m2"]) == [-1, 5])
        #expect(try revisions("roots", ["r1"]) == [-1])
    }

    @Test func changingTheDayKeepsTheReminderZone() async throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        let list = try await engine.createList(title: "Errands")
        let task = try await engine.createTask(listID: list.id, title: "Call")
        try await engine.updateTask(task.id) { $0.dueDate = "2027-12-14" }
        let newYork = TimeZone(identifier: "America/New_York")!
        try await engine.setRelativeReminder(task: task.id, dayOffset: -1, time: "18:00", zone: newYork)
        // Edited from a device in Berlin: still New York's 18:00.
        try await engine.setRelativeReminder(task: task.id, dayOffset: 0, time: "18:00", zone: TimeZone(identifier: "Europe/Berlin")!)
        let r = try #require(try store.reminder(forTask: task.id))
        #expect(r.timeZone == "America/New_York")
        #expect(r.remindAt == ReminderRule.iso(ReminderRule.resolve(due: "2027-12-14", dayOffset: 0, time: "18:00", zone: newYork)))
    }

    @Test func relativeReminderFollowsTheDueDateLocally() {
        let r = ReminderRecord(id: "r", revision: 1, userID: "me", taskID: "t", remindAt: "2026-12-13T17:00:00Z",
                               mode: "relative", dayOffset: -1, localTime: "18:00", timeZone: "Europe/Berlin")
        #expect(ReminderRule.effectiveDate(r, due: "2026-12-21").map(ReminderRule.iso) == "2026-12-20T17:00:00Z")
        // No due date: the instant it had.
        #expect(ReminderRule.effectiveDate(r, due: nil).map(ReminderRule.iso) == "2026-12-13T17:00:00Z")
        var fixed = r
        fixed.mode = "fixed"
        #expect(ReminderRule.effectiveDate(fixed, due: "2026-12-21").map(ReminderRule.iso) == "2026-12-13T17:00:00Z")
    }

    @Test func nothingRepeatsWithoutADate() async throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        let list = try await engine.createList(title: "Home")
        let task = try await engine.createTask(listID: list.id, title: "Water the plants")
        // A repeat on an undated to-do makes it due today.
        try await engine.setRepeat(task: task.id, "week", 2, today: "2026-12-17")
        var saved = try #require(try store.fetch(TaskRecord.self, id: task.id))
        #expect(saved.dueDate == "2026-12-17" && saved.recurrenceType == "week" && saved.recurrenceInterval == 2)
        // Its date stays when the repeat changes; taking the date off takes the repeat with it.
        try await engine.setDueDate(task: task.id, "2026-12-20")
        try await engine.setRepeat(task: task.id, "day", nil, today: "2026-12-17")
        saved = try #require(try store.fetch(TaskRecord.self, id: task.id))
        #expect(saved.dueDate == "2026-12-20" && saved.recurrenceType == "day")
        try await engine.setDueDate(task: task.id, nil)
        saved = try #require(try store.fetch(TaskRecord.self, id: task.id))
        #expect(saved.dueDate == nil && saved.recurrenceType == nil && saved.recurrenceInterval == nil)
    }

    @Test func aReminderSetInAnotherZoneSaysSo() {
        let r = ReminderRecord(id: "r1", revision: 1, userID: "me", taskID: "t1", remindAt: "2026-12-17T14:00:00Z", timeZone: "America/New_York")
        #expect(When.zoneNote(r, here: TimeZone(identifier: "Europe/Berlin")!) == "New York time · 15:00 in Berlin")
        #expect(When.zoneNote(r, here: TimeZone(identifier: "America/New_York")!) == nil)
    }
}
