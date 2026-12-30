import AppKit
import Testing
@testable import WxCore
@testable import Wxnderlist

/// Several to-dos selected, as with ⌘- and ⇧-clicks, in the app's own window.
@MainActor @Suite(.serialized) struct SelectSeveralTests {
    let controller: MainWindowController
    let model: AppModel
    var table: TaskTableView { controller.activeTasks.table }

    /// Deleted when the app quits: a view can still read its store after its test.
    nonisolated(unsafe) private static var homes: [URL] = []
    private static let deletesHomesAtExit: Void = { atexit { SelectSeveralTests.homes.forEach { try? FileManager.default.removeItem(at: $0) } } }()

    init() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("select-several-\(UUID().uuidString)")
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
            try MembershipRecord(id: UUIDv7.generate(), revision: 1, userID: "me", listID: "trip", role: "owner", canInvite: true,
                                 status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil).insert(db)
            for i in 0..<6 { try TaskRecord(id: UUIDv7.generate(), revision: 1, listID: "trip", title: "Item \(i)", position: "a\(i)").insert(db) }
        }
        model.selection = .list("trip")
        controller = MainWindowController(model: model)
        controller.slides = { true }
        controller.activeTasks.reload()
        controller.window?.layoutIfNeeded()
    }

    /// What a click with ⌘ or ⇧ does to the table's selection.
    func add(_ rows: Int...) { table.selectRowIndexes(IndexSet(rows), byExtendingSelection: true) }

    var selected: [String] { model.selectedTaskIDs.compactMap { model.task($0)?.title } }

    /// While the pane slides, and after.
    func settle() async throws { try await Task.sleep(for: .milliseconds(300)) }

    /// The open to-do stays the first of them, or one above it is first instead: the details close either way.
    @Test(arguments: [[4], [0], [1, 0], [3, 4, 5]]) func theDetailsCloseWhenMoreAreSelected(more: [Int]) async throws {
        defer { controller.close(); model.stopListening() }
        table.click(row: 2)
        try await settle()
        #expect(selected == ["Item 2"] && !controller.detailItem.isCollapsed)
        for row in more { add(row) }
        #expect(selected == (more + [2]).sorted().map { "Item \($0)" })
        try await settle()
        #expect(controller.detailItem.isCollapsed)
        // Back at once: in a window that is never drawn, a slide after a slide does not end.
        controller.slides = { false }
        for row in more { table.deselectRow(row) }
        #expect(selected == ["Item 2"])
        #expect(!controller.detailItem.isCollapsed)
    }

    /// With the title or the page being written in.
    @Test func moreAreSelectedWhileWriting() async throws {
        defer { controller.close(); model.stopListening() }
        table.click(row: 2)
        try await settle()
        let window = try #require(controller.window)
        #expect(window.makeFirstResponder(controller.detail.titleField))
        add(0)
        try await settle()
        #expect(selected == ["Item 0", "Item 2"])
        table.click(row: 3)
        try await settle()
        controller.detail.pageEditor.map { _ = window.makeFirstResponder($0) }
        add(1)
        add(5)
        try await settle()
        #expect(selected == ["Item 1", "Item 3", "Item 5"])
    }

    /// Dragging several rows, AppKit works out where they are on several threads at once, asking each view
    /// around them whether it's flipped. One that only answers on the main thread stops the app.
    @Test func everyViewSaysWhichWayUpItIsOnAnyThread() throws {
        defer { controller.close(); model.stopListening() }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let root = try #require(controller.window?.contentView?.superview)
        nonisolated(unsafe) let views: [NSObject] = all(root)
        #expect(views.contains { $0 is TaskTableView })
        let expected = all(root).map(\.isFlipped)
        nonisolated(unsafe) var said: [Bool] = []
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            said = views.map { $0.value(forKey: "flipped") as? Bool ?? false }
            done.signal()
        }
        done.wait()
        #expect(said == expected)
    }
}
