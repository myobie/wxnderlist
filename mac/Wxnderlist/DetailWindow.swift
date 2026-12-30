import AppKit
import WxCore

/// An item's detail as a window of its own (double-click a row). Its own model
/// keeps the item selected, so the window draws that item from the store like
/// the pane does, and closes if the item goes away.
final class DetailWindowController: NSWindowController, NSWindowDelegate {
    let model: AppModel
    let taskID: String
    let detail: TaskDetailViewController

    init(model: AppModel, taskID: String) {
        self.model = model
        self.taskID = taskID
        detail = TaskDetailViewController(model: model)
        detail.fillsWindow = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        // The item's title is the card's heading: the title bar doesn't repeat it
        // (the Window menu still names the window by it).
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = model.task(taskID)?.title ?? ""
        window.contentViewController = detail
        window.setContentSize(NSSize(width: 420, height: 640))
        window.center()
        super.init(window: window)
        window.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .storeDidChange, object: model)
        changed()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc func changed() {
        guard let task = model.task(taskID) else { return close() }
        if window?.title != task.title { window?.title = task.title }
        // The to-do fills the window (no card): the window is the card's colour.
        window?.backgroundColor = model.palette.bgRaised
    }
}

/// A list's chat as a window of its own (a double-click on its people, or its menu). Its own model
/// keeps the chat open, so the window draws it from the store like the pane does, and closes if the
/// list, or its chat, goes away.
final class ChatWindowController: NSWindowController, NSWindowDelegate {
    let model: AppModel
    let listID: String
    let detail: TaskDetailViewController
    /// A to-do in a message opens where the lists are.
    var openTask: ((TaskRecord) -> Void)? {
        get { detail.chat.openTask }
        set { detail.chat.openTask = newValue }
    }

    init(model: AppModel, listID: String) {
        self.model = model
        self.listID = listID
        model.selection = .list(listID)
        model.chatOpen = true
        detail = TaskDetailViewController(model: model)
        detail.fillsWindow = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        // The list's name is the chat's heading: only the Window menu names the window by it.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        super.init(window: window)
        detail.chat.isLookedAt = { [weak self] in self?.isLookedAt == true }
        window.contentViewController = detail
        window.setContentSize(NSSize(width: 420, height: 640))
        window.contentMinSize = NSSize(width: 320, height: 320)
        // You can write at once.
        window.initialFirstResponder = detail.chat.field
        window.center()
        window.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .storeDidChange, object: model)
        changed()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// It shows, at least in part (what's behind other windows or in the Dock isn't read).
    var isLookedAt: Bool { NSApp.isActive && window?.isVisible == true && window?.occlusionState.contains(.visible) == true }

    func windowDidChangeOcclusionState(_ notification: Notification) { detail.chat.redraw() }

    @objc func changed() {
        guard model.openChat == listID, let list = model.list(listID) else { return close() }
        if window?.title != list.displayName { window?.title = list.displayName }
        // The chat fills the window (no card): the window is the card's colour.
        window?.backgroundColor = model.palette.bgRaised
    }
}
