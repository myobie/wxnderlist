import ArgumentParser
import Foundation
import WxCore

struct TrashCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "trash", abstract: "See what was deleted, and put it back.",
        discussion: "Deleting for good is in the apps and on the web.",
        subcommands: [ListTrash.self, PutBack.self], defaultSubcommand: ListTrash.self)

    struct ListTrash: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "What's in the Trash, newest first.")
        @OptionGroup var common: Common
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                if common.json { return printJSON(.array(try MCPAnswers(store: s.store).trash())) }
                let content = try TrashContent.make(s.store)
                if content.rows.isEmpty { return print(content.nothing) }
                for row in content.rows { print("\(short(row.id))  \(row.title)  (\(row.about))") }
            }
        }
    }

    struct PutBack: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "restore", abstract: "Put things back where they were, with everything in them.")
        @OptionGroup var common: Common
        @Argument(help: "One or more things in the Trash: an id (or its end), or a title.") var items: [String]
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                let rows = try TrashContent.make(s.store).rows
                let found = try items.map { query -> TrashContent.Row in
                    let matches = rows.filter { matchesID($0.id, query) || $0.title.lowercased() == query.lowercased() }
                    guard let first = matches.first else { throw CLIError("Nothing in the Trash matching \"\(query)\" (wx trash).") }
                    guard matches.count == 1 else { throw CLIError("\"\(query)\" matches \(matches.count) things in the Trash; use an id") }
                    guard first.canPutBack else { throw CLIError("You can't change the list \(first.title) was in.") }
                    return first
                }
                for row in found { try await s.engine.putBack(row.id) }
                try await s.sync(common)
                for row in found { print("Put back \(short(row.id))  \(row.title)") }
            }
        }
    }
}
