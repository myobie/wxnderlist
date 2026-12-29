import AppKit
import Testing
@testable import WxCore
@testable import Wxnderlist

/// The list's name takes the keys only from a click or Rename…: what's typed there renames the list.
@MainActor @Suite(.serialized) struct ListTitleFocusTests {
    let model: AppModel
    let main: MainWindowController
    let window: NSWindow

    /// Deleted when the app quits: a view can still read its store after its test.
    nonisolated(unsafe) private static var homes: [URL] = []
    private static let deletesHomesAtExit: Void = { atexit { ListTitleFocusTests.homes.forEach { try? FileManager.default.removeItem(at: $0) } } }()

    init() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("title-focus-\(UUID().uuidString)")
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
            for (id, title) in [("trip", "Trip"), ("home", "Home")] {
                try ListRecord(id: id, revision: 1, title: title, position: "a0").insert(db)
                try MembershipRecord(id: UUIDv7.generate(), revision: 1, userID: "me", listID: id, role: "editor", canInvite: false,
                                     status: "accepted", invitedByID: "ben", sidebarPosition: "a0", privateFolderID: nil).insert(db)
            }
        }
        main = MainWindowController(model: model)
        window = try #require(main.window)
        model.selection = .list("trip")
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// Hides the sidebar as its button does, with the keys in it, and waits until it's hidden.
    private func hideSidebar() async throws {
        #expect(main.tasks.titleLabel.isEditable)
        try #require(window.makeFirstResponder(main.sidebar.outline))
        main.split.toggleSidebar(nil)
        for _ in 0..<300 where !main.sidebar.view.isHiddenOrHasHiddenAncestor { try await Task.sleep(for: .milliseconds(10)) }
        #expect(main.sidebar.view.isHiddenOrHasHiddenAncestor)
    }

    @Test func hidingTheSidebarGivesTheKeysToTheToDos() async throws {
        defer { window.close() }
        try await hideSidebar()
        #expect(window.firstResponder === main.tasks.table)
    }

    @Test func withSeveralListsTheOneInUseGetsThem() async throws {
        defer { window.close() }
        model.toggleBeside(.list("home"))
        try await hideSidebar()
        #expect(window.firstResponder === main.activeTasks.table)
        #expect(main.pages.pages.allSatisfy { $0.titleLabel.currentEditor() == nil })
    }

    @Test func hidingTheSidebarLeavesTheKeysElsewhereAlone() throws {
        defer { window.close() }
        try #require(window.makeFirstResponder(main.tasks.addField))
        main.split.toggleSidebar(nil)
        #expect(main.tasks.addField.currentEditor() != nil)
    }

    @Test func onlyRenameEditsTheName() throws {
        defer { window.close() }
        #expect(!main.tasks.titleLabel.canBecomeKeyView)
        main.tasks.renameCurrentList()
        #expect(main.tasks.titleLabel.currentEditor() != nil)
    }
}
