import Foundation
import GRDB
import Testing
@testable import WxCore

/// What a list's message box holds: a new message, or one of yours being changed.
struct ChatWritingTests {
    private func message(_ id: String, _ text: String, mine: Bool = true) -> ChatPane.Message {
        ChatPane.Message(id: id, authorID: mine ? "ann" : "ben", author: mine ? "You" : "Ben", owner: nil, isMine: mine, text: text, edited: false, written: Date(timeIntervalSince1970: 0))
    }

    @Test func aNewMessage() {
        var writing = ChatWriting()
        #expect(writing.isEmpty && writing.action == .nothing)
        writing.text = LinkedText(markdown: "  \n")
        #expect(writing.action == .nothing && !writing.isEmpty)
        writing.text = LinkedText(markdown: " Who drives? \n")
        #expect(writing.action == .send("Who drives?"))
    }

    private let wood = UUIDv7.generate()

    /// What was half written waits, and is back however changing ends.
    @Test func changingOneSetsTheNewOneAside() {
        var writing = ChatWriting()
        writing.text = LinkedText(markdown: "And snacks")
        writing.start(message("m", "I’ll bring [Buy firewood](wx://task/\(wood))"))
        #expect(writing.text.text == "I’ll bring Buy firewood" && writing.draft.text == "And snacks" && !writing.isEmpty)
        #expect(writing.action == .stop, "nothing changed")
        var text = writing.text
        text.edit(to: "I’ll bring Buy firewood too", caret: 27)
        writing.text = text
        #expect(writing.action == .save("m", text: "I’ll bring [Buy firewood](wx://task/\(wood)) too"))
        // Edit again on the same one keeps what's changed; on another it's that one's words.
        writing.start(message("m", "I’ll bring [Buy firewood](wx://task/\(wood))"))
        #expect(writing.text.text == "I’ll bring Buy firewood too")
        writing.start(message("n", "Hello"))
        #expect(writing.text.text == "Hello" && writing.edit?.messageID == "n")
        writing.stop()
        #expect(writing.edit == nil && writing.text.text == "And snacks")
        // Only your own.
        writing.start(message("b", "Hi", mine: false))
        #expect(writing.edit == nil)
    }

    @Test func emptyCantBeSaved() {
        var writing = ChatWriting()
        writing.start(message("m", "Hello"))
        writing.text = LinkedText(markdown: "  ")
        #expect(writing.action == .nothing && writing.edit != nil)
    }

    /// It ends when these words were saved; what was typed since is still to save.
    @Test func savedEndsIt() {
        var writing = ChatWriting()
        writing.start(message("m", "Hello"))
        writing.text = LinkedText(markdown: "Hello Ben ")
        writing.saved("other", "Hello Ben")
        #expect(writing.edit != nil)
        writing.text = LinkedText(markdown: "Hello Ben!")
        writing.saved("m", "Hello Ben")
        #expect(writing.action == .save("m", text: "Hello Ben!"))
        writing.saved("m", "Hello Ben!")
        #expect(writing.isEmpty)
    }

    /// Ann's list with a chat, and a message of Ann's in it.
    private func ann() throws -> (Store, MessageRecord) {
        let store = try Store()
        try store.setMeta("user_id", "ann")
        try store.setMeta(Store.listChatKey, "on")
        let message = MessageRecord(id: UUIDv7.generate(), revision: 1, listID: "l", authorID: "ann", text: "I will")
        try store.write { db in
            try UserRecord(id: "ann", revision: 1, name: "Ann Avery", email: "ann@example.com").save(db)
            try ListRecord(id: "l", revision: 1, title: "Weekend trip").insert(db)
            try MembershipRecord(id: "a", revision: 1, userID: "ann", listID: "l", role: "editor", canInvite: false,
                                 status: "accepted", invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil).insert(db)
            try message.insert(db)
        }
        return (store, message)
    }

    private func changing(_ store: Store) throws -> ChatWriting {
        var writing = ChatWriting()
        writing.text = LinkedText(markdown: "And snacks")
        writing.start(try #require(try store.chatPane(list: "l")?.messages.first))
        writing.text = LinkedText(markdown: "I will, on Friday")
        writing.follow(store)
        #expect(writing.edit?.text.text == "I will, on Friday")
        return writing
    }

    @Test func aMessageDeletedElsewhereEndsIt() throws {
        let (store, message) = try ann()
        var writing = try changing(store)
        _ = try store.write { db in try MessageRecord.deleteOne(db, key: message.id) }
        writing.follow(store)
        #expect(writing.edit == nil && writing.text.text == "And snacks")
    }

    @Test func onlyViewingEndsIt() throws {
        let (store, _) = try ann()
        var writing = try changing(store)
        try store.write { db in try db.execute(sql: "UPDATE list_memberships SET role = 'viewer'") }
        writing.follow(store)
        #expect(writing.edit == nil)
    }

    /// The server refused the change and the message is as it was: the words are there to try again.
    @Test func aRefusedChangeIsBackInTheBox() throws {
        let (store, message) = try ann()
        var refused = message
        refused.text = "I will, on Friday"
        var writing = ChatWriting()
        writing.text = LinkedText(markdown: "And snacks")
        writing.putBack(refused, in: store)
        #expect(writing.action == .save(message.id, text: "I will, on Friday") && writing.draft.text == "And snacks")
        // Not over what's being changed now.
        writing.text = LinkedText(markdown: "I won’t")
        writing.putBack(refused, in: store)
        #expect(writing.text.text == "I won’t")
        // Not in a list you may only view now.
        try store.write { db in try db.execute(sql: "UPDATE list_memberships SET role = 'viewer'") }
        writing.stop()
        writing.putBack(refused, in: store)
        #expect(writing.edit == nil)
    }
}
