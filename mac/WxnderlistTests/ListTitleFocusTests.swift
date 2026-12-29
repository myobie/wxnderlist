import AppKit
import Testing
@testable import Wxnderlist

/// The list's name takes the keys only from a click or Rename…: what's typed there renames the list.
@MainActor @Suite(.serialized) struct ListTitleFocusTests {
    /// The keys go from `before` straight to the add field: the name between them is skipped, by Tab and when `before` hides.
    @Test func theKeysSkipTheName() async throws {
        let f = try await ListPagesTests.Fixture()
        defer { f.close() }
        f.toggle("Home")
        let list = try f.page("Home"), before = NSTextField(string: "")
        f.pages.view.addSubview(before)
        before.nextKeyView = list.titleLabel
        list.titleLabel.nextKeyView = list.addField
        #expect(list.titleLabel.isEditable)
        #expect(before.nextValidKeyView === list.addField)
    }

    @Test func renameEditsTheName() async throws {
        let f = try await ListPagesTests.Fixture()
        defer { f.close() }
        f.pages.tasks.renameCurrentList()
        #expect(f.pages.tasks.titleLabel.currentEditor() != nil)
    }

    /// A split like the main window's: a field in the sidebar, a field and a table beside it.
    private struct Split {
        let split = MainSplitViewController(), inSidebar = NSTextField(string: ""), field = NSTextField(string: ""), table = NSTableView()
        let window: NSWindow

        @MainActor init() {
            func pane(_ views: [NSView]) -> NSViewController {
                let pane = NSViewController()
                pane.view = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
                for view in views {
                    view.frame = NSRect(x: 0, y: 0, width: 100, height: 24)
                    pane.view.addSubview(view)
                }
                return pane
            }
            let sidebar = NSSplitViewItem(sidebarWithViewController: pane([inSidebar]))
            table.addTableColumn(NSTableColumn())  // without one it refuses the keys
            split.sidebarItem = sidebar
            split.keysWithoutSidebar = { [table] in table }
            split.addSplitViewItem(sidebar)
            split.addSplitViewItem(NSSplitViewItem(viewController: pane([field, table])))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = split
        }
    }

    @Test func hidingTheSidebarGivesItsKeysToTheToDos() throws {
        let s = Split()
        defer { s.window.close() }
        try #require(s.window.makeFirstResponder(s.inSidebar))
        s.split.toggleSidebar(nil)
        #expect(s.window.firstResponder === s.table)
    }

    @Test func hidingTheSidebarLeavesTheKeysElsewhereAlone() throws {
        let s = Split()
        defer { s.window.close() }
        try #require(s.window.makeFirstResponder(s.field))
        s.split.toggleSidebar(nil)
        #expect(s.field.currentEditor() != nil)
    }
}
