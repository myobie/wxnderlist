import Foundation
import Observation
import SkipFuse
import WxCore

/// What the lists' chats keep while the app runs, besides what's in the store, as on the iPhone: which one is open,
/// what's being written, what's pointed at, and what came in while a list was on screen.
@MainActor @Observable final class ChatSession {
    /// The list whose chat is open over it.
    var open: String?
    /// What's in each list's message box: a new message, or one being changed.
    private(set) var writings: [String: ChatWriting] = [:]
    /// Goes up when the box is to show other words than were typed in it, and when it's to take the keyboard.
    private(set) var puts = 0
    private(set) var calls = 0
    /// Goes up when the box is to let go of the keyboard.
    private(set) var rests = 0
    /// Where the caret is in the box, in characters, and whether the box has the keyboard.
    var caret = 0
    var isWriting = false
    /// The open list's add field has the keyboard, and whether what's typed there is a message (the + menu's Chat).
    var isAdding = false
    /// The message whose author and time show (tapped).
    var pointed: String?
    /// The lists whose chat is pulled down to the bar at the bottom.
    private(set) var tall: Set<String> = []
    func setTall(_ on: Bool, _ listID: String) { if on { tall.insert(listID) } else { tall.remove(listID) } }
    /// How tall you dragged the chat over a wide list; nil: as tall as its messages. One height for every list, kept on this device.
    var height: Double? = UserDefaults.standard.object(forKey: "chatHeight") as? Double {
        didSet { if height != oldValue { UserDefaults.standard.set(height, forKey: "chatHeight") } }
    }
    /// What was just sent from a list's add field: it shows there for a moment (ChatGlance).
    var sent: ChatGlance.Line?
    /// An agent offered in a list with none (asked about before it's added), one being made, and one being started.
    var asking: AgentOfferAsk?
    var making: AgentPlace?
    var starting: String?
    /// Goes up when what shows changes with the time alone.
    var later = 0

    @ObservationIgnored private var arrivals = ChatArrivals()
    @ObservationIgnored private var list: String?
    /// What the new message's words were, while they go.
    @ObservationIgnored var said: [String: ChatGlance] = [:]
    @ObservationIgnored private var motions: [String: FloatingChat.Motion] = [:]
    /// Messages as the Kotlin reads them: most stay as they are when one comes in.
    @ObservationIgnored var written: [String: String] = [:]

    func writing(_ listID: String) -> ChatWriting { writings[listID] ?? ChatWriting() }

    /// `typed`: by what was typed in the box, so that shows it already. (Nil where the caret goes: after all of it.)
    func changeWriting(_ listID: String, typed: Bool = false, caret: Int? = nil, _ change: (inout ChatWriting) -> Void) {
        let before = writing(listID)
        var writing = before
        change(&writing)
        guard writing != before else { return }
        writings[listID] = writing.isEmpty ? nil : writing
        if !typed {
            self.caret = caret ?? writing.text.text.count
            puts += 1
        }
    }

    /// The box takes the keyboard.
    func call() { calls += 1 }
    func rest() { rests += 1 }

    /// A list came on screen. In another one, what's unread was there already.
    func follow(_ list: String?) {
        guard list != self.list else { return }
        self.list = list
        arrivals = ChatArrivals()
        said = [:]
        written = [:]
        if sent != nil { sent = nil }
        if pointed != nil { pointed = nil }
        // (A field that's gone doesn't say it lost the keyboard.)
        if isAdding { isAdding = false }
        if isWriting { isWriting = false }
        if open != nil, open != list { open = nil }
    }

    /// What shows of the list's chat while it's closed. (Android has no notifications of messages: nothing else says it.)
    func glance(_ listID: String, store: Store, now: Date) -> ChatGlance? {
        (try? store.chatGlance(list: listID, arrivals: &arrivals, sent: sent, now: now)) ?? nil
    }

    /// What it says is put away: only the count stays, until something new comes.
    func fold(_ listID: String) { arrivals.fold(listID, now: Date()); later += 1 }

    func motion(_ listID: String) -> FloatingChat.Motion { motions[listID] ?? FloatingChat.Motion() }
    func setMotion(_ motion: FloatingChat.Motion, _ listID: String) { motions[listID] = motion }
}

extension Session {
    func hasChat(_ listID: String) -> Bool { (try? store.hasChat(list: listID)) == true }

    /// The list's chat as it is now.
    func chatPane(_ listID: String) -> ChatPane? {
        _ = version
        return once("chat " + listID) { (try? store.chatPane(list: listID)) ?? nil }
    }

    func unreadMessages(_ listID: String) -> Int {
        _ = version
        return once("unread " + listID) { (try? store.unreadMessages(inList: listID).count) ?? 0 }
    }

    /// The list is what's on screen, with no sheet over it and the app in front.
    func isInFront(_ listID: String) -> Bool {
        onScreen == .list(listID) && !idle && sharingList == nil && renamingList == nil && reporting == nil && asking == nil
    }

    func openChat(_ listID: String) { if hasChat(listID) { chat.open = listID } }

    func closeChat() {
        chat.open = nil
        chat.pointed = nil
    }

    /// The store changed: a list that has no chat any more (you left it, the server's is off) closes it, and a message that's gone,
    /// or that you may no longer change, isn't being changed.
    func followChat() {
        for id in chat.writings.keys { chat.changeWriting(id) { $0.follow(store) } }
        if let open = chat.open, !hasChat(open) { closeChat() }
    }

    /// Send in the chat: the box empties. Or Save, while a message is being changed: what was half written is back.
    func sendDraft(_ listID: String) {
        switch chat.writing(listID).action {
        case .nothing: break
        case .send(let text):
            chat.changeWriting(listID) { $0.draft = LinkedText() }
            sendMessage(text, to: listID)
        case .save(let id, let text):
            let chat = chat
            perform { engine in
                try await engine.editMessage(id, text: text)
                await MainActor.run { chat.changeWriting(listID) { $0.saved(id, text) } }
            }
        case .stop: chat.changeWriting(listID) { $0.stop() }
        }
    }

    /// Sends a message. One that can't be sent goes back in the chat's box, and the reason is shown.
    func sendMessage(_ text: String, to listID: String) {
        perform { [weak self] engine in
            do { _ = try await engine.addMessage(toList: listID, text: text) } catch {
                await MainActor.run { self?.putBack(text, in: listID) }
                throw error
            }
        }
    }

    /// A message that couldn't be sent, or that the server refused: its words go back in the chat's box. Sent from the list, that opens.
    func putBack(_ text: String, in listID: String) {
        chat.sent = nil
        chat.changeWriting(listID) { $0.draft = LinkedText(markdown: ListChat.putBack(text, in: $0.draft.markdown)) }
        if onScreen == .list(listID) { openChat(listID) }
    }

    /// A change the server refused: why, and what you wrote is back in the box.
    func follow(_ refusal: Refusal) {
        showToast(refusal.toast)
        if let unsent = refusal.unsent { putBack(unsent.text, in: unsent.listID) }
        if let unsaved = refusal.unsaved { chat.changeWriting(unsaved.listID) { $0.putBack(unsaved, in: store) } }
    }
}
