import AppKit
import WxCore

/// "Add to Wxnderlist" in every app's Services menu (and the right-click
/// menu on selected text or a link): it becomes a to-do in your Inbox, with
/// longer text and the link on its page. The Mac's share sheet for other apps.
final class ServicesProvider: NSObject {
    weak var delegate: AppDelegate?

    init(delegate: AppDelegate) {
        self.delegate = delegate
    }

    /// Named in Info.plist (NSServices → NSMessage).
    @objc func addToWxnderlist(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let url = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first(where: { $0.scheme?.hasPrefix("http") == true })?.absoluteString
        let text = pasteboard.string(forType: .string)
        guard let item = SharedInbox.Item.from(text: url == text ? nil : text, url: url) else {
            error.pointee = "Nothing to add." as NSString
            return
        }
        guard let model = delegate?.model else {
            error.pointee = "Sign in to Wxnderlist first." as NSString
            return
        }
        Self.add(item, model: model)
    }

    /// Services ▸ Capture to Wxnderlist (named in Info.plist; it takes no input, so
    /// it's in every app's Services menu): Mail's selected message as an email to
    /// answer, a browser's page, or the selected text, into your Inbox.
    @objc func captureToWxnderlist(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let model = delegate?.model else {
            error.pointee = "Sign in to Wxnderlist first." as NSString
            return
        }
        guard let item = Capture.from(Capture.frontmostApp) else {
            // Nothing selected: the quick capture panel, to type it.
            QuickCapturePanel.show(model: model, item: nil)
            return
        }
        Self.add(item, model: model)
    }

    /// Adds a shared item to the Inbox (also used by the snapshot automation).
    static func add(_ item: SharedInbox.Item, model: AppModel) {
        guard let inbox = (try? model.store.lists())?.first(where: \.isInbox) else { return }
        let target = item.listID ?? inbox.id
        // Through a private folder so it gets SharedInbox's note and no-duplicates logic.
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("wx-services-\(item.id)")
        do {
            try SharedInbox.add(item, base: base)
            model.perform { engine in
                defer { try? FileManager.default.removeItem(at: base) }
                let added = try await engine.importShared(into: target, base: base)
                await engine.describeLinks(of: added)
            }
            let place = target == inbox.id ? "your Inbox" : ((try? model.store.fetch(ListRecord.self, id: target))??.title ?? "the list")
            model.say(.done("Added", message: "Added “\(item.title)” to \(place)"))
        } catch {
            model.present(error)
        }
    }
}


/// A Mail message dragged in: its subject and sender come from Mail's selection
/// (the dragged message is the selected one); the link is its message URL.
enum MailDrop {
    static func item(for url: URL) -> SharedInbox.Item? {
        guard url.scheme == "message" else { return nil }
        // message://%3Cid%3E → id
        let raw = url.absoluteString.dropFirst("message://".count)
        let id = (String(raw).removingPercentEncoding ?? String(raw)).trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        return Capture.mailMessage(id: id)
    }
}
