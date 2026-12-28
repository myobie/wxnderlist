import ArgumentParser
import Foundation
import WxCore

/// `wx item`: pages, links and files as items in a list.
struct ItemCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "item", abstract: "Add items to a list (\"page:\" or \"/page\" first makes a page item, its title then \";\" then its page's text; a URL at the start or end, a link), change their kind, link them.",
        subcommands: [AddItem.self, KindItem.self, LinkItems.self, UnlinkItems.self, FileItem.self])

    struct AddItem: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "add", abstract: "Smart add: \"Grout colours https://…\", \"page: Trip ideas; socks and a hat\", \"! starred\".",
                                                        discussion: "--json prints the new item: one object, as `wx add --json` does (its kind: todo, page, link or file). --print-id prints only its id.")
        @OptionGroup var common: Common
        @Argument var list: String
        @Argument var text: String
        @Flag(name: .customLong("print-id"), help: "Print only the new item's id.") var printID = false
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                let item = try await s.engine.addItem(text.replacingOccurrences(of: "\\n", with: "\n"), toList: try s.list(list).id)
                // A bare address takes its page's title (read here, as the apps do).
                await s.engine.titleLinkItemFromPage(item.id)
                try await s.sync(common)
                if printID { return print(item.id) }
                if common.json { return printJSON(.object(try (s.store.fetch(TaskRecord.self, id: item.id) ?? item).json())) }
                print("\(item.kind.rawValue): \(item.title)  \(short(item.id))")
            }
        }
    }

    struct KindItem: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "kind", abstract: "Turn an item into a todo, page, link or file.")
        @OptionGroup var common: Common
        @Argument var item: String
        @Argument var kind: String
        func run() async throws {
            guard let kind = TaskRecord.Kind(rawValue: kind) else { throw ValidationError("kind is todo, page, link or file") }
            try await withSession(common) { s in
                try await s.sync(common)
                try await s.engine.setKind(try s.task(item).id, kind)
                try await s.sync(common)
            }
        }
    }

    struct LinkItems: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "link", abstract: "Link two items: in the same list, or the other in another list you can see.")
        @OptionGroup var common: Common
        @Argument var item: String
        @Argument var other: String
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                try await s.engine.linkItems(try s.task(item).id, try s.task(other).id)
                try await s.sync(common)
            }
        }
    }

    struct UnlinkItems: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "unlink", abstract: "Unlink two items.")
        @OptionGroup var common: Common
        @Argument var item: String
        @Argument var other: String
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                let a = try s.task(item).id, b = try s.task(other).id
                for pair in try s.store.linkedItems(to: a) where pair.item.id == b { try await s.engine.unlink(pair.link.id) }
                try await s.sync(common)
            }
        }
    }

    struct FileItem: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "file", abstract: "Add a file as an item (uploads it).")
        @OptionGroup var common: Common
        @Argument var list: String
        @Argument var path: String
        @Option(help: "MIME type (guessed from the extension otherwise).") var type: String?
        func run() async throws {
            try await withSession(common) { s in
                try await s.sync(common)
                let item = try await s.engine.addFileItem(toList: try s.list(list).id, path: path, contentType: type ?? Attach.guess(path))
                print("file: \(item.title)  \(short(item.id))")
                try await s.sync(common)
            }
        }
    }
}
