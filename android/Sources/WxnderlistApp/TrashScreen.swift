import SwiftUI
import WxCore

struct TrashRoute: Hashable {}
/// An item of the Trash, to read.
struct TrashedRoute: Hashable { let id: String }

/// The Trash: what WxCore's `TrashContent` says. An item opens on a screen of its own, to read;
/// to change it, it's put back first.
struct TrashScreen: View {
    let session: Session
    /// Delete Now or Empty Trash, asked first (`id` nil: everything that's mine to delete).
    @State var asking: Asking?

    var body: some View {
        let _ = session.version
        let content = session.trash()
        List {
            if content.rows.isEmpty {
                Section {} header: {
                    Text(content.nothing).font(.footnote).textCase(nil).foregroundStyle(Color(css: session.colors.fgSecondary))
                }
            } else {
                Section {
                    ForEach(content.drawn(unfolded: session.unfoldedInTrash)) { line in
                        drawn(line)
                    }
                }
            }
        }
        .themed(session)
        .navigationTitle(TrashWords.title)
        .toolbar {
            // Where a shared list has its people.
            ToolbarItem(placement: .primaryAction) {
                if let ask = content.emptying {
                    TrashPill(session: session, title: "Empty Trash", fill: session.colors.bgRaised) { asking = Asking(id: nil, question: ask) }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { ToastBar(session: session) }
        .modifier(TrashAlert(session: session, asking: $asking))
    }

    @ViewBuilder func drawn(_ line: TrashContent.Line) -> some View {
        switch line {
        case .row(let row, let unfolded): title(row, unfolded: unfolded).themedRow(session)
        case .inside(let item, _): inside(item).themedRow(session)
        case .more(let text, _):
            Text(text).font(.caption).foregroundStyle(Color(css: session.colors.fgSecondary)).padding(.leading, 40).themedRow(session)
        }
    }

    /// What's in an unfolded list or folder, to read: in from its row, under its title.
    func inside(_ item: TrashContent.Inside) -> some View {
        HStack(spacing: 10) {
            WxImage(item.symbol, size: 16).foregroundStyle(Color(css: session.colors.fgSecondary))
            Text(item.title).font(.subheadline).fontWeight(.regular).strikethrough(item.done)
                .foregroundStyle(Color(css: item.done ? session.colors.fgSecondary : session.colors.fgPrimary)).lineLimit(1)
            Spacer()
        }
        .padding(.leading, 40)
    }

    /// One line: what it is, its title, and how long it stays.
    func title(_ row: TrashContent.Row, unfolded: Bool?) -> some View {
        NavigationLink(value: TrashedRoute(id: row.id)) {
            HStack(spacing: 0) {
                WxImage(row.symbol, size: 20).foregroundStyle(Color(css: session.colors.fgSecondary)).frame(width: 28)
                Text(row.title).foregroundStyle(Color(css: session.colors.fgPrimary)).lineLimit(1)
                    .padding(.leading, 12)
                if let unfolded {
                    Button { session.foldTrashed(row.id) } label: {
                        WxImage("chevron.right.bold.16", size: 15).foregroundStyle(Color(css: session.colors.fgSecondary))
                            .rotationEffect(.degrees(unfolded ? 90 : 0))
                            .frame(width: 44, height: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(unfolded ? "Hide What's in It" : "Show What's in It"))
                }
                Spacer()
                if let left = row.left {
                    Text(left).font(.caption).foregroundStyle(Color(css: session.colors.fgSecondary)).lineLimit(1).padding(.leading, 12)
                }
            }
            .frame(minHeight: 32)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open") { session.path.append(TrashedRoute(id: row.id)) }
            if let unfolded { Button(unfolded ? "Hide What's in It" : "Show What's in It") { session.foldTrashed(row.id) } }
            if row.canPutBack { Button("Put Back") { session.putBack(row) } }
            if row.canDelete { Button("Delete Now…", role: .destructive) { asking = Asking(id: row.id, question: row.deleting) } }
        }
    }
}

/// Delete Now or Empty Trash, asked first (`id` nil: everything that's mine to delete).
struct Asking { let id: String?; let question: TrashWords.Question }

struct TrashAlert: ViewModifier {
    let session: Session
    @Binding var asking: Asking?

    func body(content: Content) -> some View {
        content
        .alert(asking?.question.ask ?? "", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } })) {
            // Taken before the tap: Skip closes the alert (which clears it) before it runs the button.
            let ask = asking
            Button(ask?.question.button ?? "", role: .destructive) {
                guard let ask else { return }
                let id = ask.id
                session.perform { engine in
                    if let id { try await engine.deleteForGood(id) } else { _ = try await engine.emptyTrash() }
                }
            }
            Button("Cancel", role: .cancel) { asking = nil }
        } message: {
            Text(asking?.question.message ?? "")
        }
    }
}

/// An item of the Trash, to read: its title and buttons are where a to-do's title and When and Who are.
struct TrashedScreen: View {
    let session: Session
    let id: String
    @State var asking: Asking?
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let _ = session.version
        let row = session.trash().rows.first { $0.id == id }
        ScrollView {
            if let row { opened(row).padding(.horizontal, 20).padding(.vertical, 12) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(css: session.colors.bgRaised))
        .navigationTitle(TrashWords.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { ToastBar(session: session) }
        .modifier(TrashAlert(session: session, asking: $asking))
        // Put back or deleted for good, here or elsewhere: there's nothing to read any more.
        .onChange(of: row == nil) { _, gone in if gone { dismiss() } }
    }

    func opened(_ row: TrashContent.Row) -> some View {
        let lines = (try? TrashReading.lines(row, session.store)) ?? []
        return VStack(alignment: .leading, spacing: 10) {
            Text(row.title).font(.title3).fontWeight(.bold).foregroundStyle(Color(css: session.colors.fgPrimary))
            HStack(spacing: 8) {
                if row.canPutBack { TrashPill(session: session, title: "Put Back", fill: session.colors.bgBase) { session.putBack(row) } }
                if row.canDelete { TrashPill(session: session, title: "Delete Now…", fill: session.colors.bgBase) { asking = Asking(id: row.id, question: row.deleting) } }
                Spacer()
            }
            Text(row.about).font(.caption).foregroundStyle(Color(css: session.colors.fgSecondary)).padding(.bottom, 6)
            ForEach(lines) { line in reading(line) }
            if lines.isEmpty && row.reads { Text("Nothing else in it.").font(.subheadline).fontWeight(.regular).foregroundStyle(Color(css: session.colors.fgSecondary)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder func reading(_ line: TrashReading.Line) -> some View {
        let ink = Color(css: session.colors.fgPrimary), dim = Color(css: session.colors.fgSecondary)
        switch line.kind {
        case .text: Text(line.text).font(.subheadline).fontWeight(.regular).foregroundStyle(ink)
        case .heading: Text(line.text).font(.title3).fontWeight(.bold).foregroundStyle(ink)
        case .subheading: Text(line.text).font(.subheadline).fontWeight(.semibold).foregroundStyle(ink)
        case .quote:
            HStack(spacing: 10) {
                Rectangle().fill(Color(css: session.colors.borderBase)).frame(width: 2)
                Text(line.text).font(.subheadline).fontWeight(.regular).foregroundStyle(dim)
            }
        case .divider: Rectangle().fill(Color(css: session.colors.borderBase)).frame(height: 1)
        case .item(let mark, let level):
            HStack(alignment: .top, spacing: 8) {
                Text(mark).foregroundStyle(dim)
                Text(line.text).foregroundStyle(ink)
            }
            .font(.subheadline).fontWeight(.regular)
            .padding(.leading, CGFloat(level) * 18)
        case .subtask(let done):
            HStack(spacing: 10) {
                WxImage(done ? "checkmark.square" : "square", size: 16).foregroundStyle(dim)
                Text(line.text).font(.subheadline).fontWeight(.regular).strikethrough(done).foregroundStyle(done ? dim : ink)
            }
        case .file: with("paperclip", line.text)
        case .link: with("link", line.text)
        case .comment(let by):
            VStack(alignment: .leading, spacing: 1) {
                Text(by).font(.caption).fontWeight(.semibold).foregroundStyle(dim)
                Text(line.text).font(.subheadline).fontWeight(.regular).foregroundStyle(ink)
            }
        }
    }

    func with(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 8) {
            WxImage(symbol, size: 16).foregroundStyle(Color(css: session.colors.fgSecondary))
            Text(text).font(.subheadline).fontWeight(.regular).foregroundStyle(Color(css: session.colors.fgPrimary))
        }
    }
}

struct TrashPill: View {
    let session: Session
    let title: String
    let fill: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.footnote).fontWeight(.medium).foregroundStyle(Color(css: session.colors.fgPrimary))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Capsule().fill(Color(css: fill)))
                .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
    }
}

extension Session {
    func foldTrashed(_ id: String) {
        if unfoldedInTrash.contains(id) { unfoldedInTrash.remove(id) } else { unfoldedInTrash.insert(id) }
    }

    func putBack(_ row: TrashContent.Row) {
        let id = row.id
        perform { try await $0.putBack(id) }
    }
}
