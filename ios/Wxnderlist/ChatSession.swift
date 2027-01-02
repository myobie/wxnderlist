import SwiftUI
import WxCore

/// What the lists' chats keep while the app runs, besides what's in the store: what's being written,
/// what's pointed at, and what came in while a list was on screen.
@MainActor @Observable final class ChatSession {
    /// What's in each list's message box: a new message, or one being changed.
    private(set) var writings: [String: ChatWriting] = [:]
    /// The message whose author and time show (tapped).
    var pointed: String?
    /// The lists whose chat is pulled down to the bar at the bottom.
    private(set) var tall: Set<String> = []
    func setTall(_ on: Bool, _ listID: String) { if on { tall.insert(listID) } else if tall.contains(listID) { tall.remove(listID) } }
    /// How tall you dragged the chat where it's beside or under a wide list's name (an iPad); nil: as tall as its messages. One
    /// height for every list, kept on this device.
    var height: Double? = UserDefaults.standard.object(forKey: "chatHeight") as? Double {
        didSet { if height != oldValue { UserDefaults.standard.set(height, forKey: "chatHeight") } }
    }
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

    func writing(_ listID: String) -> ChatWriting { writings[listID] ?? ChatWriting() }
    func changeWriting(_ listID: String, _ change: (inout ChatWriting) -> Void) {
        let before = writing(listID)
        var writing = before
        change(&writing)
        if writing != before { writings[listID] = writing.isEmpty ? nil : writing }
    }

    /// The box's words.
    func draft(_ listID: String) -> LinkedText { writing(listID).text }
    func setDraft(_ text: LinkedText, _ listID: String) { changeWriting(listID) { $0.text = text } }

    /// A comment or a to-do being written in what's open, so folding the phone (which draws the screens anew) keeps it.
    @ObservationIgnored fileprivate var unsent: [Destination: LinkedText] = [:]

    /// The path changed. In another list, what's unread was there already.
    func follow(_ path: [Destination]) {
        if !unsent.isEmpty { unsent = unsent.filter { path.contains($0.key) } }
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
        (try? store.chatGlance(list: listID, arrivals: &arrivals, sent: sent, now: now, notified: notified)) ?? nil
    }

    /// What it says is put away: only the count stays, until something new comes.
    func fold(_ listID: String) { arrivals.fold(listID, now: Date()) }

    /// This iPhone shows the system's notifications (PushSetting): what one says isn't said in the list too.
    private(set) var notified = false
    func followNotifications(_ transport: SocketTransport) async {
        let now = PushSetting.shows(permission: await Notifications.permission(), serverOn: await transport.pushOn, wanted: PushSetting.wanted, registered: await transport.pushRegistered)
        if notified != now { notified = now }
    }
}

/// What's written in a field stays while its screen is open, also when that's drawn anew.
struct KeepsUnsent: ViewModifier {
    @CurrentSession var session
    @Binding var text: LinkedText
    let place: Destination
    func body(content: Content) -> some View {
        content
            .onAppear { if text.text.isEmpty, let kept = session.chat.unsent[place] { text = kept } }
            .onChange(of: text) { session.chat.unsent[place] = text.text.isEmpty || !session.path.contains(place) ? nil : text }
    }
}

extension Session {
    func hasChat(_ listID: String) -> Bool { (try? store.hasChat(list: listID)) == true }

    /// The path without the list's chat, which floats over the list (FloatingChat.stack). Set, the chat stays open while its list does.
    var screens: [Destination] {
        get { FloatingChat.stack(path, isChat: \.isChat) }
        set {
            let new = FloatingChat.went(to: newValue, from: path, isChat: \.isChat)
            if new != path { path = new }
        }
    }

    /// A list and a to-do. Beside the list, the to-do leaves its open chat as it is.
    func show(_ list: Destination, task: String) {
        if besideList { screens = [list, .task(task)] } else { path = [list, .task(task)] }
    }

    /// This list's chat is what shows, with no to-do and no sheet over it.
    func looksAtChat(_ listID: String) -> Bool {
        (besideList ? path.contains(.chat(listID)) : path.last == .chat(listID)) && sharing == nil && !showSettings && !showActivity && !showCommandBar && reporting == nil
    }

    /// The list with its chat open over it. A to-do beside the list stays.
    func openChat(_ listID: String) {
        guard hasChat(listID) else { return }
        if besideList, path.first == .list(listID) {
            if !path.contains(.chat(listID)) { path.insert(.chat(listID), at: 1) }
            return
        }
        path = [.list(listID), .chat(listID)]
    }

    /// The list alone again; a to-do over both stays.
    func closeChat(_ listID: String) {
        guard let at = path.firstIndex(of: .chat(listID)) else { return }
        path.remove(at: at)
    }

    /// A list that has no chat any more (you left it, the server's is off) leaves the path.
    func followChat() {
        // (And a message that's gone, or that you may no longer change, isn't being changed.)
        for id in chat.writings.keys { chat.changeWriting(id) { $0.follow(store) } }
        guard let at = path.firstIndex(where: { if case .chat(let id) = $0 { !hasChat(id) } else { false } }) else { return }
        path = Array(path[..<at])
    }

    /// Send in the chat: the box empties. Or Save, while a message is being changed: what was half written is back.
    func sendDraft(_ listID: String) {
        switch chat.writing(listID).action {
        case .nothing: break
        case .send(let text):
            chat.setDraft(LinkedText(), listID)
            sendMessage(text, to: listID)
        case .save(let id, let text): saveMessage(id, text, in: listID)
        case .stop: chat.changeWriting(listID) { $0.stop() }
        }
    }

    /// Saves a changed message. If that fails, the box keeps the words, and the reason is shown.
    private func saveMessage(_ id: String, _ text: String, in listID: String) {
        perform { [chat] engine in
            try await engine.editMessage(id, text: text)
            await MainActor.run { chat.changeWriting(listID) { $0.saved(id, text) } }
        }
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
        chat.changeWriting(listID) { $0.draft = LinkedText(markdown: ListChat.putBack(text, in: $0.draft.markdown)) }
        // Sent from the list: its words are in the chat's box now, so that opens.
        if path == [.list(listID)] { openChat(listID) }
    }

    /// A changed message the server refused: its words go back in the box too.
    func putBack(_ unsaved: MessageRecord) { chat.changeWriting(unsaved.listID) { $0.putBack(unsaved, in: store) } }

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
