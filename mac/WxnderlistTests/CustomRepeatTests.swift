import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// When ▸ Repeat ▸ Custom…: the editor under Repeat writes every n units and a weekly repeat's
/// days, and draws what's stored (design feedback, Dec 22).
@MainActor @Suite(.serialized) struct CustomRepeatTests {
    @Test func customRepeatWritesAndDraws() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("custom-repeat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let was = ProcessInfo.processInfo.environment["WX_APP_HOME"]
        setenv("WX_APP_HOME", home.path, 1)
        defer { if let was { setenv("WX_APP_HOME", was, 1) } else { unsetenv("WX_APP_HOME") } }
        try #require(Account.directory.path == home.path)
        let model = try AppModel(account: Account(server: "http://127.0.0.1:9", email: "ann@example.com", token: "none", userID: "me"))
        let list = try await model.engine.createList(title: "Errands")
        let task = try await model.engine.createTask(listID: list.id, title: "Water the plants")
        try await model.engine.setDueDate(task: task.id, "2026-12-24")   // a Thursday

        let when = DueDatePopover(model: model, taskID: task.id)
        _ = when.view
        /// What's stored, once the write in flight has landed.
        func stored(_ until: (When.Repeat) -> Bool) async -> When.Repeat {
            for _ in 0..<200 {
                if let t = model.task(task.id), until(When.Repeat(t)) { when.redraw(); return When.Repeat(t) }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return model.task(task.id).map(When.Repeat.init) ?? When.Repeat(type: nil, interval: nil)
        }
        #expect(when.repeatEditor.isHidden, "the editor shows before Custom…")

        // Custom…: every week on the due date's day.
        when.pickRepeat(value: "custom")
        var now = await stored { $0.days != nil }
        #expect(now == When.Repeat(type: "week", interval: 1, days: [4]))
        #expect(!when.repeatEditor.isHidden)
        #expect(when.repeatValue == "Custom")
        #expect(when.repeatResult.stringValue == "Every week on Thu")
        #expect(when.dayButtons.map { $0.state == .on } == [false, false, false, true, false, false, false])

        // Monday on; Thursday off; then Monday, the last one, stays.
        when.dayButtons[0].performClick(nil)
        now = await stored { $0.days == [1, 4] }
        #expect(when.repeatResult.stringValue == "Every week on Mon, Thu")
        when.dayButtons[3].performClick(nil)
        now = await stored { $0.days == [1] }
        when.dayButtons[0].performClick(nil)
        try await Task.sleep(for: .milliseconds(100))
        now = await stored { _ in true }
        #expect(now.days == [1], "the last day went")

        // Every 3 (the stepper), then months: no days.
        when.everyStepper.integerValue = 3
        when.pickEvery(when.everyStepper)
        now = await stored { $0.interval == 3 }
        #expect(when.repeatResult.stringValue == "Every 3 weeks on Mon")
        #expect(when.unitMenu.accessibilityValue() as? String == "weeks")
        when.unitMenu.selectItem(at: 3)   // after the pull-down's title: day, week, month
        when.pickUnit(when.unitMenu)
        now = await stored { $0.type == "month" }
        #expect(now == When.Repeat(type: "month", interval: 3))
        #expect(when.repeatResult.stringValue == "Every 3 months")

        // A choice from the menu: the editor goes.
        when.pickRepeat(value: "week:1")
        now = await stored { $0 == When.Repeat(type: "week", interval: 1) }
        #expect(when.repeatEditor.isHidden, "the editor stayed after Weekly")
        #expect(when.repeatValue == "Weekly")

        // A repeat the menu can't show (set elsewhere) opens the editor by itself.
        try await model.engine.setRepeat(task: task.id, "week", 2, days: [2, 5])
        now = await stored { $0.days == [2, 5] }
        #expect(!when.repeatEditor.isHidden)
        #expect(when.repeatResult.stringValue == "Every 2 weeks on Tue, Fri")

        // What it counts from: shown while it repeats, the due date until the other is picked; Never takes both away.
        #expect(!when.fromLine.isHidden && when.fromMenu.accessibilityValue() as? String == "Due date")
        when.fromMenu.selectItem(at: 2)   // after the pull-down's title: due date, completion date
        when.pickFrom(when.fromMenu)
        now = await stored { _ in model.task(task.id)?.repeatsFromCompletion == true }
        #expect(when.fromMenu.accessibilityValue() as? String == "Completion date")
        #expect(now.days == [2, 5], "the repeat changed too")
        when.pickRepeat(value: "")
        now = await stored { $0.type == nil }
        #expect(when.fromLine.isHidden && model.task(task.id)?.recurrenceFrom == nil)
        await model.stop()
    }
}
