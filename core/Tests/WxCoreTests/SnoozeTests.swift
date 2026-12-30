import Foundation
import Testing
@testable import WxCore

struct SnoozeTests {
    let berlin = TimeZone(identifier: "Europe/Berlin")!
    func instant(_ iso: String) -> Date { ReminderRule.parseInstant(iso)! }
    func iso(_ snooze: Snooze, _ now: String, _ zone: TimeZone) -> String { ReminderRule.iso(snooze.until(from: instant(now), zone: zone)) }

    @Test func whenItRingsAgain() {
        #expect(iso(.tenMinutes, "2026-12-30T08:00:00Z", berlin) == "2026-12-30T08:10:00Z")
        #expect(iso(.hour, "2026-12-30T08:00:00Z", berlin) == "2026-12-30T09:00:00Z")
        #expect(iso(.tomorrow, "2026-12-30T08:00:00Z", berlin) == "2026-12-31T08:00:00Z")
        // Tomorrow is where you are: half past midnight in Berlin is still the day before in UTC.
        #expect(iso(.tomorrow, "2026-12-30T23:30:00Z", berlin) == "2027-01-01T08:00:00Z")
        #expect(iso(.tomorrow, "2026-12-30T23:30:00Z", TimeZone(identifier: "UTC")!) == "2026-12-31T09:00:00Z")
        // The night the clocks go forward: 09:00 on the clock.
        #expect(iso(.tomorrow, "2027-03-27T12:00:00Z", berlin) == "2027-03-28T07:00:00Z")
    }

    @Test func theLaterOfItsTimeAndTheSnooze() {
        var r = ReminderRecord(id: "r", revision: 1, userID: "me", taskID: "t", remindAt: "2026-12-13T17:00:00Z",
                               mode: "relative", dayOffset: -1, localTime: "18:00", timeZone: "Europe/Berlin")
        r.snoozedUntil = "2026-12-13T17:10:00Z"
        func rings(_ due: String?) -> String? { ReminderRule.effectiveDate(r, due: due).map(ReminderRule.iso) }
        #expect(rings("2026-12-14") == "2026-12-13T17:10:00Z")
        #expect(rings(nil) == "2026-12-13T17:10:00Z")
        // Due later now: the snooze is over, and it rings the day before that.
        #expect(rings("2026-12-21") == "2026-12-20T17:00:00Z")
        // Due earlier: still snoozed.
        #expect(rings("2026-12-10") == "2026-12-13T17:10:00Z")
    }

    @Test func whatADeviceSchedules() async throws {
        let engine = try SyncEngine(store: try Store(), transport: NoServer(), userID: "me")
        let trip = try await engine.createList(title: "Trip")
        let task = try await engine.createTask(listID: trip.id, title: "Tent", dueDate: "2026-12-30")
        let now = instant("2026-12-30T08:00:30Z")
        func notices() throws -> [ReminderNotice] { try ReminderNotice.wanted(engine.store, now: now) }

        try await engine.setRelativeReminder(task: task.id, dayOffset: 0, time: "09:00", zone: berlin)
        let id = try #require(try engine.store.reminder(forTask: task.id)).id
        // It rang half a minute ago.
        #expect(try notices().isEmpty)
        try await engine.snooze(reminder: id, .tenMinutes, now: now)
        let snoozed = try #require(try notices().first)
        #expect(snoozed.reminderID == id && snoozed.taskID == task.id && snoozed.title == "Tent" && snoozed.list == "Trip")
        #expect(ReminderRule.iso(snoozed.at) == "2026-12-30T08:10:30Z")
        // Its own time is as it was.
        let kept = try #require(try engine.store.reminder(forTask: task.id))
        #expect(kept.isRelative && kept.localTime == "09:00" && kept.remindAt == "2026-12-30T08:00:00Z")
        // Snoozed again: another notification, in place of that one.
        try await engine.snooze(reminder: id, .hour, now: now)
        #expect(try notices().map { ReminderRule.iso($0.at) } == ["2026-12-30T09:00:30Z"])
        #expect(try notices().first?.key != snoozed.key)
        // Completed: none. Reopened: there again.
        try await engine.completeTask(task.id, true)
        #expect(try notices().isEmpty)
        try await engine.completeTask(task.id, false)
        #expect(try notices().count == 1)
        // A new time ends the snooze, an earlier one too.
        try await engine.setRelativeReminder(task: task.id, dayOffset: 0, time: "09:05", zone: berlin)
        #expect(try notices().map { ReminderRule.iso($0.at) } == ["2026-12-30T08:05:00Z"])
        try await engine.snooze(reminder: id, .tomorrow, now: now, zone: berlin)
        try await engine.setReminder(task: task.id, at: "2026-12-30T08:20:00Z")
        #expect(try notices().map { ReminderRule.iso($0.at) } == ["2026-12-30T08:20:00Z"])
        // Turned off meanwhile: nothing happens.
        try await engine.clearReminder(task: task.id)
        try await engine.snooze(reminder: id, .hour, now: now)
        #expect(try notices().isEmpty)
    }

    @Test func theEditorSaysItsSnoozed() {
        var r = ReminderRecord(id: "r1", revision: 1, userID: "me", taskID: "t1", remindAt: "2026-12-17T14:00:00Z", timeZone: "Europe/Berlin")
        let now = instant("2026-12-17T14:01:00Z")
        #expect(When.snoozeNote(r, due: nil, here: berlin, now: now) == nil)
        r.snoozedUntil = "2026-12-17T14:11:00Z"
        #expect(When.snoozeNote(r, due: nil, here: berlin, now: now) == "Snoozed until 15:11")
        #expect(When.snoozeNote(r, due: nil, here: berlin, now: instant("2026-12-17T14:11:00Z")) == nil)
        r.snoozedUntil = "2026-12-18T08:00:00Z"
        #expect(When.snoozeNote(r, due: nil, here: berlin, now: now) == "Snoozed until Fri, Dec 18 at 09:00")
        // Over, once its own time is later.
        r.remindAt = "2026-12-19T08:00:00Z"
        #expect(When.snoozeNote(r, due: nil, here: berlin, now: now) == nil)
    }
}
