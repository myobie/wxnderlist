import AppKit
import Testing
@testable import WxCore
@testable import Wxnderlist

/// The activity in a window of its own: what's in it is seen while you look at it, so the bell clears.
@MainActor @Suite(.serialized) struct ActivityWindowTests {
    let model: AppModel
    let window: NSWindow
    let activity: ActivityViewController

    /// Deleted when the app quits: a view can still read its store after its test.
    nonisolated(unsafe) private static var homes: [URL] = []
    private static let deletesHomesAtExit: Void = { atexit { ActivityWindowTests.homes.forEach { try? FileManager.default.removeItem(at: $0) } } }()

    init() throws {
        _ = NSApplication.shared
        // The app's folder is one of the test's own, only while the model opens its store.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("activity-window-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        _ = Self.deletesHomesAtExit
        Self.homes.append(home)
        let was = ProcessInfo.processInfo.environment["WX_APP_HOME"]
        setenv("WX_APP_HOME", home.path, 1)
        defer { if let was { setenv("WX_APP_HOME", was, 1) } else { unsetenv("WX_APP_HOME") } }
        try #require(Account.directory.path == home.path)
        model = try AppModel(account: Account(server: "http://127.0.0.1:9", email: "ann@example.com", token: "none", userID: "me"))
        try model.store.setMeta("user_id", "me")
        try model.store.write { db in
            try ListRecord(id: "trip", revision: 1, title: "Trip", position: "a0").insert(db)
            try MembershipRecord(id: UUIDv7.generate(now: Date().addingTimeInterval(-1000)), revision: 1, userID: "me", listID: "trip", role: "editor", canInvite: false,
                                 status: "accepted", invitedByID: "ben", sidebarPosition: "a0", privateFolderID: nil).insert(db)
        }
        window = MainWindowController.activityWindow(model: model, size: NSSize(width: 408, height: 400))
        activity = try #require(window.contentViewController as? ActivityViewController)
    }

    private func benAdds(_ title: String) throws {
        try model.store.write { db in
            var task = TaskRecord(id: UUIDv7.generate(), revision: 1, listID: "trip", title: title, position: "a0")
            task.createdByID = "ben"
            try task.insert(db)
        }
        NotificationCenter.default.post(name: .storeDidChange, object: model)
    }

    private func unread() throws -> Int { try model.store.unreadActivityCount() }

    /// Marking it is a write of its own, a moment later.
    private func settles(_ count: Int) async throws -> Bool {
        for _ in 0..<200 {
            if try unread() == count { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func whatArrivesWhileYouLookIsSeen() async throws {
        activity.isLookedAt = { true }
        try benAdds("Tent")
        #expect(try await settles(0))
        try benAdds("Stove")
        #expect(try await settles(0))
    }

    @Test func whatArrivesWhileYouDontIsNewUntilYouDo() async throws {
        activity.isLookedAt = { false }
        try benAdds("Tent")
        try await Task.sleep(for: .milliseconds(100))
        #expect(try unread() == 1)
        activity.isLookedAt = { true }
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(try await settles(0))
    }

    @Test func theBellFollowsWhileTheWindowIsOpen() async throws {
        let main = MainWindowController(model: model)
        defer { main.window?.close(); window.close(); model.stopListening() }
        main.activityWindow = window
        window.orderFrontRegardless()
        func bell(_ symbol: String) async throws -> Bool {
            for _ in 0..<200 {
                if main.activityButton.identifier?.rawValue == symbol { return true }
                try await Task.sleep(for: .milliseconds(10))
            }
            return false
        }
        activity.isLookedAt = { false }
        try benAdds("Tent")
        #expect(try await bell("bell.badge.fill"))
        activity.isLookedAt = { true }
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(try await bell("bell"))
    }


    @Test func aClickInItOpensTheMainWindow() async throws {
        let app = try #require(NSApp.delegate as? AppDelegate)
        let main = MainWindowController(model: model)
        app.mainWindow = main
        defer { app.mainWindow = nil; main.window?.close(); window.close(); model.stopListening() }
        try benAdds("Tent")
        let task = try #require(try model.store.activity().first { $0.text == "Tent" }?.taskID)
        window.orderFrontRegardless()

        // Closed: it opens on the to-do, and the activity stays.
        #expect(main.window?.isVisible != true)
        activity.openAndClose(list: "trip", task: task)
        #expect(main.window?.isVisible == true)
        #expect(model.selection == .list("trip"))
        #expect(model.selectedTaskIDs == [task])
        #expect(window.isVisible)

        // Behind the activity: it comes in front of it.
        window.orderFrontRegardless()
        activity.openAndClose(list: "trip", task: nil)
        let order = NSApp.orderedWindows
        #expect(try #require(order.firstIndex { $0 === main.window }) < (try #require(order.firstIndex { $0 === window })))
    }

}
