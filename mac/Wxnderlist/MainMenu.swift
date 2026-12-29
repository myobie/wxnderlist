import AppKit
import WxCore

/// The menu bar, built in code. Actions go up the responder chain (nil target),
/// so whichever pane is focused handles them.
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()

        let app = submenu(main, "Wxnderlist")
        app.addItem(withTitle: String(localized: "About Wxnderlist"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        if Updates.isOn { app.addItem(withTitle: String(localized: "Check for Updates…"), action: #selector(AppDelegate.checkForUpdates(_:)), keyEquivalent: "") }
        app.addItem(withTitle: String(localized: "Install Command Line Tool…"), action: #selector(AppDelegate.installCommandLineTool(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: String(localized: "Settings…"), action: Selector(("showSettings:")), keyEquivalent: ",")
        app.addItem(withTitle: String(localized: "Change Picture…"), action: Selector(("changePicture:")), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: String(localized: "Sign Out…"), action: #selector(AppDelegate.signOut(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: String(localized: "Hide Wxnderlist"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: String(localized: "Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: String(localized: "Show All"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: String(localized: "Quit Wxnderlist"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu(main, "File")
        file.addItem(withTitle: String(localized: "New To-Do"), action: Selector(("newTask:")), keyEquivalent: "n")
        add(file, String(localized: "New Page"), "newPage:", "n", [.command, .control, .option])
        add(file, String(localized: "New List"), "newList:", "n", [.command, .shift])
        add(file, String(localized: "New Folder"), "newFolder:", "n", [.command, .option])
        add(file, String(localized: "New Window"), "newWindow:", "n", [.command, .control])
        file.addItem(.separator())
        add(file, String(localized: "Share List…"), "shareList:", "s", [.command, .shift])
        file.addItem(withTitle: String(localized: "Copy Link to List"), action: Selector(("copyListLink:")), keyEquivalent: "")
        file.addItem(withTitle: String(localized: "Copy List as Text"), action: Selector(("copyListAsText:")), keyEquivalent: "")
        file.addItem(withTitle: String(localized: "Download a Backup…"), action: Selector(("downloadBackup:")), keyEquivalent: "")
        file.addItem(withTitle: String(localized: "Export…"), action: Selector(("exportData:")), keyEquivalent: "")
        file.addItem(withTitle: String(localized: "Import…"), action: Selector(("importData:")), keyEquivalent: "")
        file.addItem(withTitle: String(localized: "Import from Reminders"), action: Selector(("importReminders:")), keyEquivalent: "")
        file.addItem(.separator())
        file.addItem(withTitle: String(localized: "Sync Now"), action: Selector(("syncNow:")), keyEquivalent: "r")
        file.addItem(.separator())
        file.addItem(withTitle: String(localized: "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = submenu(main, "Edit")
        edit.addItem(withTitle: String(localized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: String(localized: "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: String(localized: "Delete"), action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(withTitle: String(localized: "Find"), action: Selector(("focusSearch:")), keyEquivalent: "f")
        edit.addItem(withTitle: String(localized: "Command Bar…"), action: Selector(("showCommandBar:")), keyEquivalent: "k")
        edit.addItem(withTitle: String(localized: "Join with Invite Link…"), action: Selector(("joinWithLink:")), keyEquivalent: "")

        let todo = submenu(main, "To-Do")
        todo.addItem(withTitle: String(localized: "Complete"), action: Selector(("toggleCompleted:")), keyEquivalent: "d")
        todo.addItem(withTitle: String(localized: "Star"), action: Selector(("toggleStarred:")), keyEquivalent: "s")
        todo.addItem(withTitle: String(localized: "Edit Title"), action: Selector(("editTitle:")), keyEquivalent: "")
        todo.addItem(withTitle: String(localized: "Show History"), action: Selector(("showTaskHistory:")), keyEquivalent: "")
        add(todo, String(localized: "Due Today"), "dueToday:", "t", [.command, .option])
        add(todo, String(localized: "Due Tomorrow"), "dueTomorrow:", "y", [.command, .option])
        add(todo, String(localized: "Remove Due Date"), "removeDueDate:", "0", [.command, .option])
        todo.addItem(withTitle: String(localized: "Turn Into Page"), action: Selector(("turnIntoPages:")), keyEquivalent: "")
        todo.addItem(withTitle: String(localized: "Turn Into To-Do"), action: Selector(("turnIntoTodos:")), keyEquivalent: "")
        todo.addItem(.separator())
        // The row menu's Assign To, Move to List and Search #tag, for the selection (SelectionSubmenus).
        for title in [SelectionSubmenus.assign, SelectionSubmenus.move] { SelectionSubmenus.add(todo, title) }
        add(todo, String(localized: "Move…"), "showMoveTo:", "m", [.command, .shift])
        todo.addItem(.separator())
        add(todo, String(localized: "Copy Link"), "copyLink:", "c", [.command, .control])
        todo.addItem(withTitle: String(localized: "Refresh Link Details"), action: Selector(("refreshLinkDetails:")), keyEquivalent: "")
        SelectionSubmenus.add(todo, SelectionSubmenus.tags)
        todo.addItem(.separator())
        let del = todo.addItem(withTitle: String(localized: "Delete To-Do"), action: Selector(("deleteTasks:")), keyEquivalent: "\u{8}")
        del.keyEquivalentModifierMask = [.command]

        let view = submenu(main, "View")
        add(view, String(localized: "Show Completed To-Dos"), "toggleShowCompleted:", "h", [.command, .shift])
        let sortItem = view.addItem(withTitle: String(localized: "Sort List"), action: nil, keyEquivalent: "")
        let sort = NSMenu(title: String(localized: "Sort List"))
        for (title, value) in [("Shared Order", "shared"), ("Alphabetically", "alpha"), ("Newest First", "recent"), ("Due Date", "due"), ("My Own Order", "manual")] {
            let item = sort.addItem(withTitle: title, action: Selector(("setSort:")), keyEquivalent: "")
            item.representedObject = value
        }
        sortItem.submenu = sort
        view.addItem(withTitle: String(localized: "Sort Lists A–Z"), action: Selector(("sortListsAlphabetically:")), keyEquivalent: "")
        view.addItem(.separator())
        add(view, String(localized: "Back"), "goBack:", "[", [.command])
        add(view, String(localized: "Forward"), "goForward:", "]", [.command])
        view.addItem(.separator())
        for (i, title) in ["Inbox", "Assigned to me", "Starred", "Today", "Tomorrow"].enumerated() {
            let item = view.addItem(withTitle: title, action: Selector(("goToSmartList:")), keyEquivalent: "\(i + 1)")
            item.tag = i
        }
        view.addItem(.separator())
        let sidebar = view.addItem(withTitle: String(localized: "Toggle Sidebar"), action: #selector(NSSplitViewController.toggleSidebar(_:)), keyEquivalent: "s")
        sidebar.keyEquivalentModifierMask = [.command, .control]
        let fullScreen = view.addItem(withTitle: String(localized: "Enter Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]

        let window = submenu(main, "Window")
        window.addItem(withTitle: String(localized: "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: String(localized: "Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: String(localized: "Wxnderlist"), action: Selector(("showMainWindow:")), keyEquivalent: "0")
        window.addItem(.separator())
        window.addItem(withTitle: String(localized: "Bring All to Front"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window

        let help = submenu(main, "Help")
        help.addItem(withTitle: String(localized: "Keyboard Shortcuts"), action: Selector(("showKeyboardShortcuts:")), keyEquivalent: "/")
        help.addItem(withTitle: String(localized: "Quick Add Tips"), action: Selector(("showQuickAddTips:")), keyEquivalent: "")
        help.addItem(.separator())
        help.addItem(withTitle: String(localized: "Send Diagnostic Report…"), action: Selector(("sendDiagnosticReport:")), keyEquivalent: "")
        help.addItem(.separator())
        help.addItem(withTitle: SignInText.privacy, action: #selector(AppDelegate.showPrivacyPolicy(_:)), keyEquivalent: "")
        help.addItem(withTitle: SignInText.terms, action: #selector(AppDelegate.showTerms(_:)), keyEquivalent: "")
        NSApp.helpMenu = help

        return main
    }

    private static func submenu(_ main: NSMenu, _ title: String) -> NSMenu {
        let item = main.addItem(withTitle: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        item.submenu = menu
        return menu
    }

    @discardableResult
    private static func add(_ menu: NSMenu, _ title: String, _ action: String, _ key: String, _ mods: NSEvent.ModifierFlags) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: Selector((action)), keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        return item
    }
}

/// To-Do ▸ Assign To, Move to List and Search Tag: the row menu's, for the selection, made each
/// time one opens (TaskListViewController.fillAssign and the others). Nothing to choose: a line
/// that says why.
final class SelectionSubmenus: NSObject, NSMenuDelegate {
    static let shared = SelectionSubmenus()
    static let assign = String(localized: "Assign To")
    static let move = String(localized: "Move to List")
    static let tags = String(localized: "Search Tag")

    static func add(_ menu: NSMenu, _ title: String) {
        let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: title)
        sub.delegate = shared
        item.submenu = sub
    }

    /// None of these has a shortcut: they're made only when opened.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool { false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let window = NSApp.mainWindow?.windowController as? MainWindowController
            ?? NSApp.windows.lazy.compactMap { $0.windowController as? MainWindowController }.first
        let tasks = window?.activeTasks
        let selected = tasks.map { $0.model.selectedTaskIDs.compactMap($0.model.task) } ?? []
        if let tasks, !selected.isEmpty {
            switch menu.title {
            case Self.assign: tasks.fillAssign(menu, for: selected)
            case Self.move: tasks.fillMove(menu)
            default: tasks.fillTags(menu, for: selected)
            }
        }
        guard menu.items.isEmpty else { return }
        let why = selected.isEmpty ? String(localized: "No To-Do Selected")
            : menu.title == Self.assign ? String(localized: "In Several Lists") : String(localized: "No Tags")
        menu.addItem(withTitle: why, action: nil, keyEquivalent: "").isEnabled = false
    }
}
