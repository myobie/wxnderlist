import SwiftUI
import WxCore

/// The ⌘K command bar on iPhone and iPad (hardware keyboard): the same
/// commands and layout as the Mac and the web (WxCore CommandBar, CommandSearch,
/// CommandBarSections), acting on the open to-do. Nothing typed: its commands,
/// Add to, Go to; typed: commands, lists, items, and last adding what's typed.
/// Move to…, Due… and Theme… drill in. Return runs the top match, tap runs one.
/// On an iPhone, a list pulled down twice shows the same (DeckSearch), from the same parts.
struct CommandBarView: View {
    @CurrentSession var session
    @Environment(\.dismiss) var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var session = session
        let _ = session.version
        let command = session.commandQuery
        let sections = command.sections(session)
        NavigationStack {
            CommandResults(sections: sections, run: run)
            // A field of its own, not .searchable: with that one focused, Done's first tap was often lost.
            .safeAreaInset(edge: .top, spacing: 0) {
                CommandField(command: $session.commandQuery, focused: $focused, run: run)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(session.swatch.fillArea, in: Capsule())
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            .navigationTitle(command.drill.map(CommandBar.drillTitle) ?? "Commands")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if command.drill != nil { Button("Back") { session.commandQuery.open(drill: nil) } } else { Button("Done") { dismiss() } }
                }
            }
            .onKeyPress(.escape) {
                guard command.drill != nil else { return .ignored }
                session.commandQuery.open(drill: nil)
                return .handled
            }
            .onAppear { focused = true }
        }
    }

    func run(_ result: CommandSearch.Result) {
        if session.commandQuery.drills(result) { return }
        dismiss()
        session.open(result)
    }
}

/// What's typed in the command bar, and the drill-in open.
struct CommandQuery: Equatable {
    var text = ""
    /// The drill-in open ("move", "due", "theme"; nil: none).
    private(set) var drill: String?

    /// `recent`: shown first when nothing is typed.
    func sections(_ session: Session, recent: [CommandSearch.Result] = []) -> [CommandBarSections.Section] {
        if let drill { return session.drillSections(drill, text) }
        return CommandBarSections.sections(query: text, results: session.commandResults(text), recent: recent, context: session.commandContext)
    }

    mutating func open(drill id: String?) {
        drill = id
        text = ""
    }

    /// A command that drills in does so; any other is to be run.
    mutating func drills(_ result: CommandSearch.Result) -> Bool {
        guard case .command(let c) = result, c.id.hasPrefix("drill:") else { return false }
        open(drill: String(c.id.dropFirst(6)))
        return true
    }
}

/// The command bar's line: a magnifying glass and the field. Return runs the top match.
struct CommandField: View {
    @CurrentSession var session
    @Binding var command: CommandQuery
    var focused: FocusState<Bool>.Binding
    var recent: [CommandSearch.Result] = []
    let run: (CommandSearch.Result) -> Void

    var body: some View {
        HStack(spacing: 8) {
            WxImage("magnifyingglass").foregroundStyle(session.swatch.fgSecondary)
            TextField(command.drill.map { CommandBar.drillTitle($0) + "…" } ?? "Search or type a command", text: $command.text)
                .focused(focused)
                .submitLabel(.go)
                .autocorrectionDisabled()
                .onSubmit { if let first = command.sections(session, recent: recent).lazy.flatMap(\.results).first { run(first) } }
                .accessibilityIdentifier("command-field")
        }
    }
}

/// The command bar's results, in their sections.
struct CommandResults: View {
    @CurrentSession var session
    let sections: [CommandBarSections.Section]
    /// Behind the rows (nil: the system's).
    var ground: Color?
    let run: (CommandSearch.Result) -> Void

    var body: some View {
        let swatch = session.swatch
        List {
            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                Section {
                    ForEach(section.results, id: \.id) { result in
                        Button { run(result) } label: { row(result, swatch: swatch) }
                            .listRowBackground(ground)
                    }
                } header: {
                    if !section.title.isEmpty { Heading(section.title) }
                }
            }
            if sections.isEmpty { Text("No matching command").foregroundStyle(swatch.fgSecondary).listRowBackground(ground) }
        }
    }

    @ViewBuilder func row(_ result: CommandSearch.Result, swatch: Swatch) -> some View {
        // What's at the end is keys (⌘↩) or a mark (›, ✓), or an item's list, in words.
        let (symbol, label, hint, keys): (String, String, String, Bool) = switch result {
        case .command(let c): (CommandBar.symbol(command: c.id, done: session.commandContext.selected?.completed ?? false), c.id.hasPrefix("go:") ? String(c.label.dropFirst(6)) : c.label, c.id.hasPrefix("drill:") ? "›" : c.hint, true)
        case .list(_, let title): ("list.bullet", title, "", false)
        case .item(let id, let title, let list, _, _): (CommandBar.symbol(item: session.task(id)?.kind ?? .todo), title, list, false)
        case .showAll(let q): ("magnifyingglass", "Show all results for “\(q)”", "", false)
        case .add(let q): ("plus", "Add “\(q)” to \(session.commandContext.addTo.map(CommandBar.name) ?? "Inbox")", "", false)
        }
        HStack(spacing: 12) {
            WxImage(symbol, smartList: isPlace(result)).foregroundStyle(swatch.buttons)
            Text(label).foregroundStyle(swatch.fgPrimary).lineLimit(1)
            Spacer()
            Group { if keys { KeyWords(hint) } else { Text(hint).lineLimit(1) } }.font(.caption).foregroundStyle(swatch.fgSecondary)
        }
    }

    /// A place under Go to: its icon is the home screen's.
    func isPlace(_ result: CommandSearch.Result) -> Bool {
        if case .command(let c) = result { c.id.hasPrefix("go:") } else { false }
    }
}

/// A shortcut's or a mark's characters (⌘↩, ›), as our own drawings where there is one.
struct KeyWords: View {
    let words: String
    init(_ words: String) { self.words = words }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(words.enumerated()), id: \.offset) { _, character in
                if let symbol = WxIcon.key[character] { WxImage(symbol, size: .iconMeta) } else { Text(String(character)) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words)
    }
}

extension Session {
    /// What the bar acts on: the open to-do.
    var commandTarget: TaskRecord? {
        if case .task(let id)? = path.last { task(id) } else { nil }
    }

    /// Commands the phone doesn't do from the bar: the Mac's and the web's (Quick Look,
    /// the sidebar, the shortcut sheet, renaming, linking, nesting), picking a date, and
    /// Add to's to-do, link, file and list (the list's own add field and + do those).
    static let notOnPhone: Set<String> = ["quicklook", "sidebar", "help", "rename", "link", "indent", "due-pick",
                                          "new-todo", "add-link", "add-link-clipboard", "add-file", "new-list"]

    /// What the bar's commands act on: the open to-do, where you are.
    var commandContext: CommandBar.Context {
        let here: String? = switch path.first {
        case .list(let id)?: "list:" + id
        case .smart(let kind)?: "smart:" + kind.rawValue
        default: nil
        }
        return CommandBar.Context(selected: commandTarget, lists: (try? store.lists()) ?? [], groups: (try? store.listGroups()) ?? [], soundOn: appearance.soundOn, here: here,
                                  appearance: appearance.mode.rawValue, font: appearance.fontChoice)
    }

    /// Every command the phone offers here (WxCore's list, without `notOnPhone`).
    var allCommands: [Command] { CommandBar.commands(commandContext).filter { !Self.notOnPhone.contains($0.id) } }

    /// The empty bar (WxCore's defaults, without `notOnPhone`).
    var commandDefaults: [CommandSearch.Result] {
        CommandBar.defaults(commandContext).filter { if case .command(let c) = $0 { !Self.notOnPhone.contains(c.id) } else { true } }
    }

    /// A drill-in's choices as drawn: lists under their folders, nothing left out of a section it empties.
    func drillSections(_ id: String, _ query: String) -> [CommandBarSections.Section] {
        CommandBar.drillSections(id, query: query, commandContext).compactMap { section in
            var section = section
            section.results.removeAll { if case .command(let c) = $0 { Self.notOnPhone.contains(c.id) } else { false } }
            return section.results.isEmpty ? nil : section
        }
    }

    /// What the bar shows for a query (WxCore CommandSearch).
    func commandResults(_ query: String) -> [CommandSearch.Result] {
        let lists = ((try? store.lists()) ?? []).map { (id: $0.id, title: $0.displayName) }
        let hits = CommandSearch.searchWords(query) == nil ? [] : store.commandHits(query)
        return CommandSearch.results(query, commands: allCommands, defaults: commandDefaults, lists: lists, hits: hits)
    }

    /// Runs or opens a result.
    func open(_ result: CommandSearch.Result) {
        switch result {
        case .command(let c): runCommand(c.id)
        case .list(let id, _): path = [.list(id)]
        case .item(let id, _, _, _, _): if let task = task(id) { path = [.list(task.listID), .task(id)] }
        case .showAll(let q): search(q)
        case .add(let text): quickAdd(text)
        }
    }

    /// ⌘K's quick add: what's typed as a to-do (dates and #tags read from the words) in the open list, else the Inbox.
    func quickAdd(_ text: String) {
        guard let listID = commandContext.addTo?.id, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        perform { _ = try await $0.addItem(text, toList: listID, dates: .read) }
    }

    /// The commands shown for a query.
    func commands(matching query: String) -> [Command] { CommandBar.matches(query, in: allCommands) }

    func runCommand(_ id: String) {
        let task = commandTarget
        func onTask(_ f: @escaping @Sendable (SyncEngine, String) async throws -> Void) {
            guard let id = task?.id else { return }
            perform { try await f($0, id) }
        }
        switch id {
        case "complete": if let task { _ = tapComplete(task, pause: 0.5) }
        case "star": if let task { toggleStar(task) }
        case "due-today": let d = Store.localDate(); onTask { try await $0.updateTask($1) { $0.dueDate = d } }
        case "due-tomorrow": let d = Store.localDate(Date().addingTimeInterval(86_400)); onTask { try await $0.updateTask($1) { $0.dueDate = d } }
        case "due-none": onTask { try await $0.updateTask($1) { $0.dueDate = nil } }
        case "due-next-week": let d = Store.localDate(Date().addingTimeInterval(7 * 86_400)); onTask { try await $0.updateTask($1) { $0.dueDate = d } }
        case "go:inbox": if let inbox { path = [.list(inbox.id)] }
        case let s where s.hasPrefix("go:"): if let kind = Store.SmartList(rawValue: String(s.dropFirst(3))) { path = [.smart(kind)] }
        case "totodo": onTask { try await $0.setKind($1, .todo) }
        case "delete": if let task { deleteWithUndo(task); path.removeLast() }
        case "new-page":
            let listID: String? = { if case .list(let id)? = path.first { id } else { inbox?.id } }()
            guard let listID else { return }
            perform { e in let n = try await e.createTask(listID: listID, title: "Untitled page"); try await e.setKind(n.id, .page) }
        case "sound":
            let on = appearance.soundOn
            perform { try await $0.setSetting("sounds", on ? "false" : "true") }
        case let s where s.hasPrefix("theme:"):
            let name = String(s.dropFirst(6)); perform { try await $0.chooseTheme(name) }; AppIcon.shared.themePicked(Theme.named(name))
        case let s where s.hasPrefix("move:"):
            if let task { move(task.id, toList: String(s.dropFirst(5))) }
        case let s where s.hasPrefix("appearance:"):
            let mode = String(s.dropFirst(11)); perform { try await $0.setSetting("appearance", mode) }
        case let s where s.hasPrefix("font:"):
            let font = String(s.dropFirst(5)); perform { try await $0.setSetting("font", font) }
        default: break
        }
    }
}
