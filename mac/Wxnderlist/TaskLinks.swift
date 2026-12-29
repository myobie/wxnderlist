import AppKit
import WxCore

/// Copy Link (a to-do's row menu and the detail's ⋯) and opening `wx://task/<id>`
/// (or `wxnderlist://task/<id>`): see `TaskLink` in WxCore.
enum TaskLinks {
    /// The person's pasteboard, or a check's own.
    static var pasteboard: NSPasteboard { Checks.pasteboard }

    static let urlName = NSPasteboard.PasteboardType("public.url-name")

    /// One to-do: its link as text and as a URL titled by the to-do (Notes and Mail show the
    /// title). Several: a line each, "Title — wx://task/<id>". Says so in the toast.
    static func copy(_ tasks: [TaskRecord], model: AppModel) {
        guard !tasks.isEmpty else { return }
        write(tasks, to: pasteboard)
        let message = tasks.count == 1 ? String(localized: "Copied a link to “\(tasks[0].title)”") : String(localized: "Copied links to \(tasks.count) to-dos")
        model.say(.done(String(localized: "Copied"), message: message))
    }

    /// A list's link (`ListLink`), the same way.
    static func copy(_ list: ListRecord, model: AppModel) {
        write(ListLink.string(for: list.id), title: list.displayName, to: pasteboard)
        model.say(.done(String(localized: "Copied"), message: String(localized: "Copied a link to “\(list.displayName)”")))
    }

    static func write(_ tasks: [TaskRecord], to board: NSPasteboard) {
        let text = TaskLink.text(for: tasks.map { ($0.id, $0.title) })
        write(text, title: tasks.count == 1 ? tasks[0].title : nil, to: board)
    }

    /// `title`: the text is one link, to what's called that.
    static func write(_ text: String, title: String?, to board: NSPasteboard) {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if let title {
            item.setString(text, forType: .URL)
            item.setString(title, forType: urlName)
        }
        board.clearContents()
        board.writeObjects([item])
    }

    /// Is it a to-do's link (either scheme)? Other wx:// links (join, apple-sign-in) are handled elsewhere.
    static func isTaskLink(_ url: URL) -> Bool {
        TaskLink.schemes.contains(url.scheme?.lowercased() ?? "") && url.host?.lowercased() == "task"
    }

    /// Shows the list; one this Mac hasn't synced yet gets a sync first, as a to-do does.
    @MainActor static func open(list url: URL, in window: MainWindowController) {
        let model = window.model
        func say(_ problem: String) { model.say(.problem(problem)) }
        guard let id = ListLink.id(from: url.absoluteString) else { return say(String(localized: "That isn't a link to a list")) }
        window.showWindow(nil)
        NSApp.activate()
        if model.list(id) != nil { return model.selection = .list(id) }
        Task { @MainActor in
            await model.coordinator.syncNow()
            if model.list(id) != nil { model.selection = .list(id) } else { say(String(localized: "That list isn't in this account")) }
        }
    }

    /// Shows the to-do: its list, it selected, its detail open. One this Mac hasn't synced yet
    /// gets a sync first; one that isn't in this account says so in the toast.
    @MainActor static func open(_ url: URL, in window: MainWindowController) {
        let model = window.model
        guard let id = TaskLink.id(from: url.absoluteString) else {
            model.say(.problem(String(localized: "That isn't a link to a to-do")))
            return
        }
        window.showWindow(nil)
        NSApp.activate()
        func show() -> Bool {
            guard let task = model.task(id) else { return false }
            model.selection = .list(task.listID)
            model.selectedTaskIDs = [task.id]
            return true
        }
        if show() { return }
        Task { @MainActor in
            await model.coordinator.syncNow()
            if !show() {
                model.say(.problem(String(localized: "That to-do isn't in this account")))
            }
        }
    }
}
