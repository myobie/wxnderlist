import SwiftUI
import WxCore

/// What the lists' chats keep while the app runs, besides what's in the store: what's being written,
/// what's pointed at, and what came in while a list was on screen.
@MainActor @Observable final class ChatSession {
    /// Messages being written, by list.
    private(set) var drafts: [String: LinkedText] = [:]
    /// The message whose author and time show (tapped).
    var pointed: String?
    /// What was just sent from a list's add field: it shows there for a moment (ChatGlance).
    var sent: ChatGlance.Line?
    #if DEBUG
    /// Automation: typed in the open chat's box, or in the list's add field, with the keyboard up.
    struct Typing: Equatable { let inChat: Bool, words: String }
    var typing: Typing?
    #endif
    /// When messages came in while their list was on screen: their words show for a while then.
    @ObservationIgnored private var arrivals = ChatArrivals()
    @ObservationIgnored private var list: String?

    func draft(_ listID: String) -> LinkedText { drafts[listID] ?? LinkedText() }
    func setDraft(_ text: LinkedText, _ listID: String) { drafts[listID] = text.text.isEmpty ? nil : text }

    /// The path changed. In another list, what's unread was there already.
    func follow(_ path: [Destination]) {
        let list = path.lazy.compactMap { if case .list(let id) = $0 { id } else { nil } }.first
        if list != self.list {
            self.list = list
            arrivals = ChatArrivals()
            if sent != nil { sent = nil }
        }
        if pointed != nil, !path.contains(where: { if case .chat = $0 { true } else { false } }) { pointed = nil }
    }

    /// What shows of the list's chat while it's closed.
    func glance(_ listID: String, store: Store, now: Date) -> ChatGlance? {
        (try? store.chatGlance(list: listID, arrivals: &arrivals, sent: sent, now: now)) ?? nil
    }
}

extension Session {
    func hasChat(_ listID: String) -> Bool { (try? store.hasChat(list: listID)) == true }

    /// This list's chat is what shows, with no to-do and no sheet over it.
    func looksAtChat(_ listID: String) -> Bool {
        path.last == .chat(listID) && sharing == nil && !showSettings && !showActivity && !showCommandBar && reporting == nil
    }

    /// The list with its chat open: over it, or beside it where there's room.
    func openChat(_ listID: String) {
        guard hasChat(listID) else { return }
        path = [.list(listID), .chat(listID)]
    }

    /// A list that has no chat any more (you left it, the server's is off) leaves the path.
    func followChat() {
        guard let at = path.firstIndex(where: { if case .chat(let id) = $0 { !hasChat(id) } else { false } }) else { return }
        path = Array(path[..<at])
    }

    /// Send in the chat: the box empties.
    func sendDraft(_ listID: String) {
        guard let text = CommentDraft.toSend(chat.draft(listID).markdown) else { return }
        chat.setDraft(LinkedText(), listID)
        sendMessage(text, to: listID)
    }

    /// Sends a message. One that can't be sent goes back in the chat's box, and the reason is shown.
    func sendMessage(_ text: String, to listID: String) {
        final class Sent { var done = false }
        let sent = Sent()
        perform({ engine in
            _ = try await engine.addMessage(toList: listID, text: text)
            await MainActor.run { sent.done = true }
        }, then: { [weak self] in
            if !sent.done { self?.putBack(text, in: listID) }
        })
    }

    /// A message that couldn't be sent, or that the server refused: its words go back in the chat's box.
    func putBack(_ text: String, in listID: String) {
        chat.sent = nil
        chat.setDraft(LinkedText(markdown: ListChat.putBack(text, in: chat.draft(listID).markdown)), listID)
        // Sent from the list: its words are in the chat's box now, so that opens.
        if path == [.list(listID)] { openChat(listID) }
    }

    /// Opens a to-do a message or a comment links to, with Back to where it was. True: it's here.
    func openLinked(_ url: URL) -> Bool {
        guard let id = TaskLink.id(from: url.absoluteString), task(id) != nil else { return false }
        if path.last != .task(id) { path.append(.task(id)) }
        return true
    }
}

/// Links in a message or a comment: a to-do's opens here, any other as the system does.
struct OpensLinks: ViewModifier {
    @CurrentSession var session
    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { session.openLinked($0) ? .handled : .systemAction })
    }
}
