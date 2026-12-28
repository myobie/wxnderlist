import UIKit
import UniformTypeIdentifiers
import WxCore

/// Copy Link (a row's long-press menu and the detail's ⋯) and the links the app opens:
/// wx://task/<id> and wxnderlist://task/<id> (the widget), see `TaskLink` in WxCore.
extension Session {
    #if DEBUG
    /// The unit tests' own pasteboard.
    static var testPasteboard: UIPasteboard?
    #endif

    /// The person's pasteboard (Copy Link, a paste into a page); automated runs (ios-check, the touch tests) use one of
    /// their own, so the simulator never hands it to the Mac's.
    static var pasteboard: UIPasteboard {
        #if DEBUG
        if let testPasteboard { return testPasteboard }
        if Automation.env["WX_SIGN_IN_EMAIL"] != nil, let own = UIPasteboard(name: .init("wx-check"), create: true) { return own }
        #endif
        return .general
    }

    /// The to-do's link, as a URL and as its text, and a note in the toast.
    func copyLink(_ task: TaskRecord) { copy(TaskLink.url(for: task.id), to: task.title) }

    /// The list's link (`ListLink`), the same way.
    func copyLink(_ list: ListRecord) { copy(ListLink.url(for: list.id), to: list.displayName) }

    private func copy(_ link: URL, to title: String) {
        Self.pasteboard.items = [[UTType.url.identifier: link, UTType.utf8PlainText.identifier: link.absoluteString]]
        showToast(.done("Copied", message: "Copied a link to “\(title)”"))
    }

    /// A link handed to the app (onOpenURL, after AppState.open(url:) took the sign-in ones; the widget's rows, Copy Link's, the Add widget's, invites).
    func handle(url: URL) {
        let host = url.host?.lowercased()
        if host == "task" {
            open(taskLink: url)
        } else if host == "join" {
            join(inviteLink: "/join" + url.path)
        } else if host == "list" {
            // Copy Link's, and the List widget's.
            open(listLink: url)
        } else if host == "smart", let kind = url.pathComponents.dropFirst().first.flatMap(Store.SmartList.init) {
            path = [.smart(kind)]
        } else if host == "add", let inbox {
            focusAdd = true
            path = [.list(inbox.id)]
        }
    }

    /// Shows the list the link names; as for a to-do's, one not here yet gets a sync first.
    func open(listLink url: URL) {
        guard let id = ListLink.id(from: url.absoluteString) else { return showToast("That isn't a link to a list") }
        if list(id) != nil { return path = [.list(id)] }
        Task {
            await syncNow()
            if list(id) != nil { path = [.list(id)] } else { showToast("That list isn't in this account") }
        }
    }

    /// Shows the to-do the link names; one this phone hasn't synced yet gets a sync first,
    /// and one that isn't in this account says so in the toast.
    func open(taskLink url: URL) {
        guard let id = TaskLink.id(from: url.absoluteString) else { return showToast("That isn't a link to a to-do") }
        if task(id) != nil { return open(taskID: id) }
        Task {
            await syncNow()
            if task(id) != nil { open(taskID: id) } else { showToast("That to-do isn't in this account") }
        }
    }
}
