import SwiftUI
import WxCore

struct TrashRoute: Hashable {}

/// The Trash: what WxCore's `TrashContent` says. An item opens where it is, to read; to change it,
/// it's put back first.
struct TrashScreen: View {
    let session: Session
    /// The item open to read.
    @State var open: String?
    /// Delete Now or Empty Trash, asked first (`id` nil: everything that's mine to delete).
    @State var asking: Asking?
    struct Asking { let id: String?; let question: TrashWords.Question }

    var body: some View {
        let _ = session.version
        let content = session.trash()
        List {
            Section {
                ForEach(content.rows) { item in
                    row(item).themedRow(session)
                }
            } header: {
                about(content).padding(.bottom, 8)
            }
        }
        .themed(session)
        .navigationTitle(TrashWords.title)
        .safeAreaInset(edge: .bottom) { ToastBar(session: session) }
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

    func about(_ content: TrashContent) -> some View {
        HStack(spacing: 12) {
            Text(content.nothing).font(.footnote).foregroundStyle(Color(css: session.colors.fgSecondary))
            Spacer()
            if let ask = content.emptying {
                pill("Empty Trash", fill: session.colors.bgRaised) { asking = Asking(id: nil, question: ask) }
            }
        }
    }

    func row(_ row: TrashContent.Row) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            title(row)
            if row.id == open { opened(row).padding(.leading, 40).padding(.top, 4).padding(.bottom, 6) }
        }
    }

    /// What's in the open item, to read.
    func opened(_ row: TrashContent.Row) -> some View {
        let lines = (try? TrashReading.lines(row.id, session.store)) ?? []
        return VStack(alignment: .leading, spacing: 10) {
            Text(row.aboutWhole).font(.caption).foregroundStyle(Color(css: session.colors.fgSecondary))
            ForEach(lines) { line in reading(line) }
            if lines.isEmpty && row.reads { Text("Nothing else in it.").font(.subheadline).fontWeight(.regular).foregroundStyle(Color(css: session.colors.fgSecondary)) }
            HStack(spacing: 8) {
                if row.canPutBack { pill("Put Back", fill: session.colors.bgBase) { putBack(row) } }
                if row.canDelete { pill("Delete Now…", fill: session.colors.bgBase) { asking = Asking(id: row.id, question: row.deleting) } }
            }
        }
    }

    /// One line: what it is, its title, and how long it stays.
    func title(_ row: TrashContent.Row) -> some View {
        Button { open = row.id == open ? nil : row.id } label: {
            HStack(spacing: 0) {
                WxImage(row.symbol, size: 20).foregroundStyle(Color(css: session.colors.fgSecondary)).frame(width: 28)
                Text(row.title).foregroundStyle(Color(css: session.colors.fgPrimary)).lineLimit(row.id == open ? nil : 1)
                    .padding(.leading, 12)
                Spacer()
                if let left = row.left {
                    Text(left).font(.caption).foregroundStyle(Color(css: session.colors.fgSecondary)).lineLimit(1).padding(.leading, 12)
                }
            }
            .frame(minHeight: 32)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(row.id == open ? "Close" : "Open") { open = row.id == open ? nil : row.id }
            if row.canPutBack { Button("Put Back") { putBack(row) } }
            if row.canDelete { Button("Delete Now…", role: .destructive) { asking = Asking(id: row.id, question: row.deleting) } }
        }
    }

    func putBack(_ row: TrashContent.Row) {
        let id = row.id
        session.perform { try await $0.putBack(id) }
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

    func pill(_ title: String, fill: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.footnote).fontWeight(.medium).foregroundStyle(Color(css: session.colors.fgPrimary))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Capsule().fill(Color(css: fill)))
                .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
    }
}
