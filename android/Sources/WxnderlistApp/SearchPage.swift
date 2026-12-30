import SwiftUI
import WxCore

/// What the search field finds, as on the iPhone (WxCore CommandSearch): commands, lists, items, then
/// "Show All Results" (the words as a search) and adding what's typed. A #tag shows its to-dos; ">" shows commands only.
struct SearchResults: View {
    let session: Session
    @Binding var query: String

    /// One flat array: Skip doesn't draw a ForEach inside another in a List.
    enum Row: Identifiable {
        case heading(String), command(Command), list(String, String), item(TaskRecord, showList: Bool), all, add(String), nothing

        var id: String {
            switch self {
            case .heading(let title): "heading:" + title
            case .command(let c): "command:" + c.id
            case .list(let id, _): "list:" + id
            case .item(let task, _): "item:" + task.id
            case .all: "all"
            case .add: "add"
            case .nothing: "nothing"
            }
        }
    }

    var rows: [Row] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let tagged = q.hasPrefix("#") && q.count > 1 && !q.contains(" ")
        if tagged {
            let rows = ((try? session.store.groupedByList(session.tagged(q))) ?? []).flatMap { group in
                [Row.heading(group.list.displayName)] + group.tasks.map { Row.item($0, showList: false) }
            }
            return rows.isEmpty ? [.nothing] : rows
        }
        let results = session.commandResults(q)
        let commands: [Row] = results.compactMap { if case .command(let c) = $0 { .command(c) } else { nil } }
        let lists: [Row] = results.compactMap { if case .list(let id, let title) = $0 { .list(id, title) } else { nil } }
        let items: [Row] = results.compactMap { if case .item(let id, _, _, _, _) = $0, let task = session.task(id) { .item(task, showList: true) } else { nil } }
        let add: [Row] = results.compactMap { if case .add(let text) = $0 { .add(text) } else { nil } }
        var rows: [Row] = []
        if !commands.isEmpty { rows += [.heading("Commands")] + commands }
        if !lists.isEmpty { rows += [.heading("Lists")] + lists }
        if !items.isEmpty { rows += [.heading("Items")] + items + [.all] }
        return (rows.isEmpty ? [.nothing] : rows) + add
    }

    var body: some View {
        let _ = session.version
        let colors = session.colors
        List {
            ForEach(rows) { row in
                switch row {
                case .heading(let title):
                    Text(title).listHeading(session)
                case .command(let c):
                    Button {
                        query = ""
                        session.runCommand(c.id)
                    } label: { line(CommandBar.symbol(command: c.id, done: false), c.label) }
                        .buttonStyle(.plain).searchRow(session)
                case .list(let id, let title):
                    Button { session.openList(id) } label: { line("list.bullet", title) }
                        .buttonStyle(.plain).searchRow(session)
                case .item(let task, let showList):
                    TaskLine(session: session, task: task, showList: showList)
                case .all:
                    Button {
                        let words = query
                        query = ""
                        session.search(words)
                    } label: {
                        Text("Show All Results").font(.subheadline).fontWeight(.semibold).foregroundStyle(Color(css: colors.buttons))
                            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    }
                    .buttonStyle(.plain).searchRow(session)
                case .add(let text):
                    Button {
                        if let inbox = session.inbox {
                            session.add(text, to: .list(inbox.id))
                            session.showToast(.done("Added to Inbox"))
                        }
                        query = ""
                    } label: { line("plus", "Add “\(text)” to Inbox") }
                        .buttonStyle(.plain).searchRow(session)
                case .nothing:
                    Text("Nothing found").foregroundStyle(Color(css: colors.fgSecondary))
                        .frame(maxWidth: .infinity, minHeight: 80).searchRow(session)
                }
            }
        }
        .listStyle(.plain)
    }

    func line(_ symbol: String, _ words: String) -> some View {
        HStack(spacing: 12) {
            WxImage(symbol, size: 22).foregroundStyle(Color(css: session.colors.navIcon)).frame(width: 28)
            Text(words).foregroundStyle(Color(css: session.colors.fgPrimary)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
    }
}

/// What's typed in Home's search field could mean a pill: taken, the search opens with it.
struct HomeOffers: View {
    let session: Session
    @Binding var query: String

    var body: some View {
        let _ = session.version
        let offers = query.contains(where: { !$0.isWhitespace }) && !query.hasPrefix(">") ? QueryWords(session.store).suggestions(query, in: ItemQuery()) : []
        if !offers.isEmpty {
            QueryOffers(session: session, offers: offers) { offer in
                var edit = QueryEdit(.search)
                edit.change { $0.type(query); $0.take(offer) }
                query = ""
                session.open(search: edit, typing: true)
            }
            .padding(.top, 8)
        }
    }
}

extension View {
    /// On the list's own ground, without a line under it.
    func searchRow(_ session: Session) -> some View {
        listRowBackground(Color(css: session.colors.bgBase)).listRowSeparator(.hidden)
    }
}

/// The right half (WxCore SideBySide): the open to-do, and what's opened over it there.
struct RightHalf: View {
    let session: Session

    var body: some View {
        let _ = session.version
        let colors = session.colors
        if let id = session.rightTask {
            NavigationStack(path: Binding(get: { session.rightPath }, set: { session.rightPath = $0 })) {
                TaskScreen(session: session, taskID: id, from: session.rightFrom, beside: true)
                    .navigationDestination(for: Session.HistorySubject.self) { HistoryScreen(session: session, subject: $0) }
            }
            .slidingScreens()
            .id("beside:" + id)
        } else {
            VStack(spacing: 8) {
                WxImage("checkmark.circle", size: 40).foregroundStyle(Color(css: colors.fgTertiary))
                Text("No to-do selected").foregroundStyle(Color(css: colors.fgSecondary))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(css: colors.bgBase).ignoresSafeArea())
        }
    }
}
