import Foundation

/// How ⌘K lays out what CommandSearch found: in titled sections (Recent, the
/// selected item's commands under its title, Add to <list>, Go to; typed: also
/// Move to, Themes, Appearance, General, Lists, Items, then the quick add row, untitled),
/// each command's shortcut as separate keys. What it shows is CommandSearch's
/// (shared with the server); this groups and orders it, and puts Recent first
/// when nothing is typed.
public enum CommandBarSections {
    public struct Section: Equatable, Sendable {
        public var title: String
        public var results: [CommandSearch.Result]
        /// A folder of the sidebar: its lists are drawn inside it.
        public var isFolder: Bool
        public init(title: String, results: [CommandSearch.Result], isFolder: Bool = false) {
            self.title = title
            self.results = results
            self.isFolder = isFolder
        }
    }

    /// The most recent things run or opened shown above the rest when nothing is typed.
    public static let recentLimit = 3

    /// Commands that act on the selected item (their section is named for it).
    static let itemCommands: Set<String> = ["complete", "star", "drill:due", "drill:move", "delete", "quicklook", "rename",
                                            "due-today", "due-tomorrow", "due-next-week", "due-pick", "due-none", "totodo", "link", "indent"]
    /// Commands that make something new (their section is "Add to <list>").
    static let addCommands: Set<String> = ["new-todo", "new-page", "add-link", "add-link-clipboard", "add-file", "new-list"]

    /// The section a result goes in. `typed`: something is typed (lists are Lists, not Go to).
    public static func section(of result: CommandSearch.Result, context c: CommandBar.Context, typed: Bool) -> String {
        switch result {
        case .command(let cmd):
            if itemCommands.contains(cmd.id) { return itemTitle(c.selected) }
            if addCommands.contains(cmd.id) { return "Add to " + (c.addTo.map(CommandBar.name) ?? "Inbox") }
            if cmd.id.hasPrefix("go:") { return "Go to" }
            if cmd.id.hasPrefix("move:") { return "Move to" }
            if cmd.id.hasPrefix("theme:") || cmd.id == "drill:theme" { return "Themes" }
            if ["appearance:", "font:", "drill:appearance", "drill:font"].contains(where: cmd.id.hasPrefix) { return "Appearance" }
            return "General"
        case .list: return typed ? "Lists" : "Go to"
        case .item, .showAll: return "Items"
        case .add: return ""
        }
    }

    /// The selected item's section: its title (or its kind, untitled).
    static func itemTitle(_ selected: TaskRecord?) -> String {
        if let title = selected?.title.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
        switch selected?.kind {
        case .page: return "Page"
        case .link: return "Link"
        case .file: return "File"
        case .todo, nil: return "To-do"
        }
    }

    /// The sections for a query: Recent first when nothing is typed (`recent`,
    /// newest first, `recentLimit` at most), then the results grouped by section
    /// in the order each section first appears, keeping their order inside it.
    /// What's in Recent isn't repeated further down.
    public static func sections(query: String, results: [CommandSearch.Result], recent: [CommandSearch.Result],
                                context: CommandBar.Context) -> [Section] {
        var out: [Section] = []
        var rest = results
        let typed = !query.trimmingCharacters(in: .whitespaces).isEmpty
        if !typed {
            var seen = Set<String>()
            let latest = recent.filter { seen.insert($0.id).inserted }.prefix(recentLimit)
            if !latest.isEmpty {
                out.append(Section(title: "Recent", results: Array(latest)))
                rest.removeAll { seen.contains($0.id) }
            }
        }
        for result in rest {
            let title = section(of: result, context: context, typed: typed)
            if let i = out.firstIndex(where: { $0.title == title && $0.title != "Recent" }) {
                out[i].results.append(result)
            } else {
                out.append(Section(title: title, results: [result]))
            }
        }
        return out
    }

    /// Recent as results, from the ids remembered (`Result.id`s, newest first): a command
    /// only while it's offered here, a list while it exists, an item as `item` finds it.
    public static func recent(_ ids: [String], commands: [Command], lists: [ListRecord],
                              item: (String) -> CommandSearch.Result?) -> [CommandSearch.Result] {
        let byID = Dictionary(commands.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return Array(ids.compactMap { id -> CommandSearch.Result? in
            if id.hasPrefix("command:") { return byID[String(id.dropFirst(8))].map(CommandSearch.Result.command) }
            if id.hasPrefix("list:"), let list = lists.first(where: { "list:" + $0.id == id }) {
                return .list(id: list.id, title: CommandBar.name(list))
            }
            if id.hasPrefix("item:") { return item(String(id.dropFirst(5))) }
            return nil
        }.prefix(recentLimit))
    }

    /// What's remembered after running or opening something (a `Result.id`): it moves
    /// to the front, the list keeps `keep` at most.
    public static func remember(_ id: String, in recent: [String], keep: Int = 8) -> [String] {
        Array(([id] + recent.filter { $0 != id }).prefix(keep))
    }

    /// A shortcut as the keys drawn one by one: each modifier on its own, then
    /// the key ("⌘↩" → ⌘, ↩; "⌃⌥⌘N" → ⌃, ⌥, ⌘, N; "Space" stays one key).
    public static func keys(_ hint: String) -> [String] {
        let modifiers: Set<Character> = ["⌘", "⇧", "⌥", "⌃"]
        var out: [String] = []
        var rest = Substring(hint.trimmingCharacters(in: .whitespaces))
        while let first = rest.first, modifiers.contains(first), rest.count > 1 {
            out.append(String(first))
            rest = rest.dropFirst()
        }
        if !rest.isEmpty { out.append(String(rest)) }
        return out
    }
}
