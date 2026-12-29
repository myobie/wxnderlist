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

    /// A row, or a line of the open one. One flat array: Skip doesn't draw a ForEach inside another in a List.
    enum Line: Identifiable {
        case row(TrashContent.Row)
        case reading(String, TrashReading.Line)
        case end(TrashContent.Row, empty: Bool)

        var id: String {
            switch self {
            case .row(let row): return row.id
            case .reading(let row, let line): return "\(row) \(line.id)"
            case .end(let row, _): return row.id + " end"
            }
        }
    }

    func lines(_ content: TrashContent) -> [Line] {
        var out: [Line] = []
        for row in content.rows {
            out.append(.row(row))
            guard row.id == open else { continue }
            let reading = (try? TrashReading.lines(row.id, session.store)) ?? []
            for line in reading { out.append(.reading(row.id, line)) }
            if reading.isEmpty || row.canDelete { out.append(.end(row, empty: reading.isEmpty)) }
        }
        return out
    }

    var body: some View {
        let _ = session.version
        let content = session.trash()
        List {
            Section {
                about(content)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 8, trailing: 0))
                ForEach(lines(content)) { line in
                    switch line {
                    case .row(let row): self.row(row).themedRow(session)
                    case .reading(_, let line): reading(line).padding(.leading, 40).listRowSeparator(.hidden).themedRow(session)
                    case .end(let row, let empty): end(row, empty: empty).padding(.leading, 40).listRowSeparator(.hidden).themedRow(session)
                    }
                }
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
        HStack(spacing: 0) {
            Button { if row.opens { open = row.id == open ? nil : row.id } } label: {
                HStack(spacing: 0) {
                    WxImage(row.symbol, size: 20).foregroundStyle(Color(css: session.colors.fgSecondary)).frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).foregroundStyle(Color(css: session.colors.fgPrimary)).lineLimit(row.id == open ? nil : 2)
                        Text(row.aboutNarrow).font(.caption).foregroundStyle(Color(css: session.colors.fgSecondary))
                    }
                    .padding(.leading, 12)
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            .contextMenu {
                if row.canPutBack { Button("Put Back") { putBack(row) } }
                if row.canDelete { Button("Delete Now…", role: .destructive) { asking = Asking(id: row.id, question: row.deleting) } }
            }
            if row.canPutBack { pill("Put Back", fill: session.colors.bgBase) { putBack(row) }.padding(.leading, 8) }
        }
    }

    func putBack(_ row: TrashContent.Row) {
        let id = row.id
        session.perform { try await $0.putBack(id) }
    }

    @ViewBuilder func end(_ row: TrashContent.Row, empty: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if empty { Text("Nothing else in it.").font(.subheadline).foregroundStyle(Color(css: session.colors.fgSecondary)) }
            if row.canDelete { pill("Delete Now…", fill: session.colors.bgBase) { asking = Asking(id: row.id, question: row.deleting) } }
        }
    }

    @ViewBuilder func reading(_ line: TrashReading.Line) -> some View {
        let ink = Color(css: session.colors.fgPrimary), dim = Color(css: session.colors.fgSecondary)
        switch line.kind {
        case .text: Text(line.text).font(.subheadline).foregroundStyle(ink)
        case .heading: Text(line.text).font(.title3).fontWeight(.bold).foregroundStyle(ink)
        case .subheading: Text(line.text).font(.subheadline).fontWeight(.semibold).foregroundStyle(ink)
        case .quote:
            HStack(spacing: 10) {
                Rectangle().fill(Color(css: session.colors.borderBase)).frame(width: 2)
                Text(line.text).font(.subheadline).foregroundStyle(dim)
            }
        case .divider: Rectangle().fill(Color(css: session.colors.borderBase)).frame(height: 1)
        case .item(let mark, let level):
            HStack(alignment: .top, spacing: 8) {
                Text(mark).foregroundStyle(dim)
                Text(line.text).foregroundStyle(ink)
            }
            .font(.subheadline)
            .padding(.leading, CGFloat(level) * 18)
        case .subtask(let done):
            HStack(spacing: 10) {
                ThemeCheckbox(session: session, checked: done, side: 16)
                Text(line.text).font(.subheadline).strikethrough(done).foregroundStyle(done ? dim : ink)
            }
        case .file: with("paperclip", line.text)
        case .link: with("link", line.text)
        case .comment(let by):
            VStack(alignment: .leading, spacing: 1) {
                Text(by).font(.caption).fontWeight(.semibold).foregroundStyle(dim)
                Text(line.text).font(.subheadline).foregroundStyle(ink)
            }
        }
    }

    func with(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 8) {
            WxImage(symbol, size: 16).foregroundStyle(Color(css: session.colors.fgSecondary))
            Text(text).font(.subheadline).foregroundStyle(Color(css: session.colors.fgPrimary))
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
