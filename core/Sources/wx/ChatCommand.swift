import ArgumentParser
import Foundation
import WxCore

/// `wx chat`: a list's chat (ListChat.swift).
struct ChatCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "chat", abstract: "Read a list's chat, write in it, or edit / delete a message.",
        subcommands: [ShowChat.self, SendMessage.self, EditMessage.self, RemoveMessage.self], defaultSubcommand: ShowChat.self)

    struct ShowChat: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "show", abstract: "Show a list's chat, oldest first (• marks what's new). Marks it read.")
        @OptionGroup var common: Common
        @Argument var list: String
        @Option(help: "How many of the latest messages to show.") var last = 50

        func validate() throws {
            if last < 1 { throw ValidationError("--last takes a number from 1.") }
        }

        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                let list = try s.list(list)
                try s.needsChat()
                let unread = Set(try s.store.unreadMessages(inList: list.id).map(\.id))
                let messages = try s.store.messages(inList: list.id).suffix(last)
                if common.json {
                    printJSON(.array(messages.map { .object(s.messageJSON($0, unread: unread.contains($0.id))) }))
                } else if messages.isEmpty {
                    print("No messages in \(list.title) yet.")
                } else {
                    for m in messages {
                        let when = UUIDv7.date(of: m.id).map(ago) ?? ""
                        print("\(unread.contains(m.id) ? "•" : " ") \(s.userName(m.authorID)) · \(when)\(m.editedAt != nil ? " · edited" : "")  \(short(m.id))")
                        for line in m.text.components(separatedBy: "\n") { print("    \(line)") }
                    }
                }
                guard !unread.isEmpty else { return }
                try await s.engine.markChatRead(list: list.id)
                try await s.sync(common)
            }
        }
    }

    struct SendMessage: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "send", abstract: "Write in a list's chat.")
        @OptionGroup var common: Common
        @Argument var list: String
        @Argument var text: String

        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                try s.needsChat()
                let message = try await s.engine.addMessage(toList: try s.list(list).id, text: text)
                if await s.syncSaved(common), try s.store.fetch(MessageRecord.self, id: message.id) == nil {
                    throw CLIError("The server didn't take it: you may not be allowed to write in this chat.")
                }
                if common.json { printJSON(.object(s.messageJSON(try s.store.fetch(MessageRecord.self, id: message.id) ?? message, unread: false))) }
            }
        }
    }

    struct EditMessage: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "edit", abstract: "Edit one of your messages.")
        @OptionGroup var common: Common
        @Argument var message: String
        @Argument var text: String

        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                try await s.engine.editMessage(try s.message(message).id, text: text)
                try await s.sync(common)
            }
        }
    }

    struct RemoveMessage: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "rm", abstract: "Delete a message.")
        @OptionGroup var common: Common
        @Argument var message: String

        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                try await s.engine.deleteMessage(try s.message(message).id)
                try await s.sync(common)
            }
        }
    }
}

extension Session {
    func message(_ query: String) throws -> MessageRecord {
        guard let m = try store.fetchAll(MessageRecord.self).first(where: { matchesID($0.id, query) }) else {
            throw CLIError("No message matching \"\(query)\"")
        }
        return m
    }

    func needsChat() throws {
        if try !store.listChatOn() { throw CLIError("This server has no chats in lists.") }
    }

    func messageJSON(_ m: MessageRecord, unread: Bool) -> [String: JSONValue] {
        ["id": .string(m.id), "short_id": .string(short(m.id)), "list_id": .string(m.listID), "author_id": .string(m.authorID),
         "author": .string(userName(m.authorID)), "text": .string(m.text), "edited": .bool(m.editedAt != nil), "unread": .bool(unread)]
    }
}
