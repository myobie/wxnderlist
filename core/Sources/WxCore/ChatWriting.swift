import Foundation

/// What a list's message box holds: a new message, or one of yours being changed. A new one that was half
/// written waits meanwhile, and is back in the box afterwards. Kept by the app, by list, while it runs.
public struct ChatWriting: Equatable, Sendable {
    public struct Edit: Equatable, Sendable {
        public let messageID: String
        /// What it said when you began.
        public let was: LinkedText
        public fileprivate(set) var text: LinkedText
    }

    /// The new message.
    public var draft = LinkedText()
    public private(set) var edit: Edit?

    public init() {}

    /// What's in the box.
    public var text: LinkedText {
        get { edit?.text ?? draft }
        set { if edit == nil { draft = newValue } else { edit?.text = newValue } }
    }

    public var isEmpty: Bool { edit == nil && draft.text.isEmpty }

    /// Edit, on a message of yours. The one that's being changed already keeps what you did.
    public mutating func start(_ message: ChatPane.Message) {
        guard message.isMine, edit?.messageID != message.id else { return }
        let text = LinkedText(markdown: message.text)
        edit = Edit(messageID: message.id, was: text, text: text)
    }

    public mutating func stop() { edit = nil }

    /// What the button (Send, or Save) does.
    public enum Action: Equatable, Sendable {
        /// There are no words.
        case nothing
        case send(String)
        case save(String, text: String)
        /// It's as it was.
        case stop
    }

    public var action: Action {
        guard let words = CommentDraft.toSend(text.markdown) else { return .nothing }
        guard let edit else { return .send(words) }
        return words == CommentDraft.toSend(edit.was.markdown) ? .stop : .save(edit.messageID, text: words)
    }

    /// `words` were saved. (What was typed since stays, to save too.)
    public mutating func saved(_ messageID: String, _ words: String) {
        guard let edit, edit.messageID == messageID, CommentDraft.toSend(edit.text.markdown) == words else { return }
        stop()
    }

    /// The server didn't take a change: its words are in the box again (unless one is being changed there
    /// already, or it can't be changed any more).
    public mutating func putBack(_ unsaved: MessageRecord, in store: Store) {
        guard edit == nil, let pane = (try? store.chatPane(list: unsaved.listID)) ?? nil, pane.canWrite,
              let message = pane.messages.first(where: { $0.id == unsaved.id }) else { return }
        start(message)
        text = LinkedText(markdown: unsaved.text)
    }

    /// A message that's gone, or a list you may only view now, ends it.
    public mutating func follow(_ store: Store) {
        guard let id = edit?.messageID else { return }
        guard let message = (try? store.fetch(MessageRecord.self, id: id)) ?? nil, (try? store.canWriteChat(list: message.listID)) == true else { return stop() }
    }
}
