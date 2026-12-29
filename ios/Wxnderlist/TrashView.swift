import SwiftUI
import WxCore

// The Trash: what WxCore's `TrashContent` says, made from the store each time it changes. An item
// opens where it is, to read; to change it, it's put back first.

struct TrashView: View {
    @CurrentSession var session
    @Environment(\.splitNavigation) private var splitNavigation
    @Environment(\.showLists) private var showLists
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var windowButtons = PadPanes.WindowButtons()

    var body: some View {
        let _ = session.version
        let content = (try? TrashContent.make(session.store)) ?? TrashContent.none
        let swatch = session.swatch
        ScrollView {
            LazyVStack(alignment: .leading, spacing: PhoneRow.gap) {
                if !splitNavigation {
                    title.padding(.horizontal, 4)
                    about(content).padding(.horizontal, 4).padding(.bottom, 10)
                }
                ForEach(content.rows) { row in TrashCard(row: row, open: row.id == session.openInTrash) }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(swatch.bgBase.ignoresSafeArea())
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: content.rows.map(\.id))
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: session.openInTrash)
        .navigationBarBackButtonHidden(true)
        .barTitleWhenScrolled(TrashWords.title)
        .safeAreaInset(edge: .top, spacing: 0) { if splitNavigation { header(content) } }
        .safeAreaInset(edge: .bottom) {
            if !splitNavigation {
                HStack {
                    GlassEffectContainer {
                        Button { dismiss() } label: { DetailControl(symbol: "chevron.backward", swatch: swatch) }
                            .buttonStyle(PressScale())
                            .accessibilityLabel("Back")
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, D.navSide(writing: false))
                .padding(.bottom, D.navBottom(homeIndicator: HomeIndicator.height))
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await session.syncNow() }
        .accessibilityIdentifier("trash")
    }

    @ViewBuilder private var title: some View {
        TitleRowLayout(titleWidth: TitleRowLayout.width(of: TrashWords.title), rowHeight: splitNavigation ? PadPanes.titleRow : 0, windowButtons: windowButtons) {
            Text(LocalizedStringKey(TrashWords.title)).font(.largeTitle.bold()).foregroundStyle(session.swatch.title)
                .offset(y: splitNavigation ? -PadPanes.titleLift : 0)
                .accessibilityAddTraits(.isHeader)
            HStack {}
            if let showLists {
                Button { showLists.run() } label: { Image(icon: "sidebar.left").modifier(PaneButton()) }
                    .buttonStyle(.plain)
                    .foregroundStyle(session.swatch.buttons)
                    .accessibilityLabel("Show Lists")
            }
        }
    }

    private func about(_ content: TrashContent) -> some View {
        HStack(spacing: 12) {
            Text(content.nothing).font(.footnote).foregroundStyle(session.swatch.fgSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let ask = content.emptying {
                TrashButton(title: "Empty Trash", fill: session.swatch.bgRaised) { session.trashAsk = .init(id: nil, question: ask) }
                    .accessibilityIdentifier("empty-trash")
            }
        }
    }

    /// The iPad's, as a list's: the title and the line under it stay put over the rows.
    private func header(_ content: TrashContent) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            title
                .onGeometryChange(for: PadPanes.WindowButtons.self) { .init(corner: $0.containerCornerInsets.topLeading) } action: { windowButtons = $0 }
                .padding(.top, PadPanes.titleTop)
            about(content)
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.bottom, 12)
        .background(session.swatch.bgBase)
    }
}

/// One thing in the Trash, and what's in it while it's open.
private struct TrashCard: View {
    @CurrentSession var session
    let row: TrashContent.Row
    let open: Bool

    var body: some View {
        let swatch = session.swatch
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                WxImage(row.symbol).foregroundStyle(swatch.fgSecondary).frame(width: 44).accessibilityHidden(true)
                Text(verbatim: row.title).font(.subheadline).foregroundStyle(swatch.fgPrimary).lineLimit(open ? nil : 1)
                Spacer(minLength: 12)
                if let left = row.left {
                    Text(verbatim: left).font(.caption).foregroundStyle(swatch.fgSecondary).lineLimit(1).fixedSize()
                }
            }
            .padding(.vertical, 10)
            .padding(.trailing, 14)
            .frame(minHeight: PhoneRow.card)
            .contentShape(Rectangle())
            .onTapGesture { toggle() }
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: open ? "Close" : "Open") { toggle() }
            if open { reading }
        }
        .background(swatch.bgRaised, in: RoundedRectangle(cornerRadius: D.rowRadius, style: .continuous))
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: D.rowRadius, style: .continuous))
        .contextMenu {
            Button(open ? "Close" : "Open", icon: "doc.text") { toggle() }
            if row.canPutBack { Button("Put Back", icon: "arrow.uturn.backward") { putBack() } }
            if row.canDelete {
                Divider()
                Button("Delete Now…", icon: "trash", role: .destructive) { delete() }
            }
        }
        .accessibilityIdentifier("trashed")
    }

    private func toggle() { session.openInTrash = open ? nil : row.id }
    private func putBack() { let id = row.id; session.perform { try await $0.putBack(id) } }
    private func delete() { session.trashAsk = .init(id: row.id, question: row.deleting) }

    private var reading: some View {
        let lines = (try? TrashReading.lines(row.id, session.store)) ?? []
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: row.aboutWhole).font(.caption).foregroundStyle(session.swatch.fgSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if lines.isEmpty, row.reads { Text("Nothing else in it.").font(.subheadline).foregroundStyle(session.swatch.fgSecondary) }
            ForEach(lines) { line($0) }
            HStack(spacing: 8) {
                if row.canPutBack { TrashButton(title: "Put Back", fill: session.swatch.bgBase, action: putBack).accessibilityIdentifier("put-back") }
                if row.canDelete { TrashButton(title: "Delete Now…", fill: session.swatch.bgBase, action: delete).accessibilityIdentifier("delete-now") }
            }
            .padding(.top, 4)
        }
        .padding(EdgeInsets(top: 2, leading: 44, bottom: 14, trailing: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func line(_ line: TrashReading.Line) -> some View {
        let ink = session.swatch.fgPrimary, dim = session.swatch.fgSecondary
        switch line.kind {
        case .text: Text(verbatim: line.text).font(.subheadline).foregroundStyle(ink)
        case .heading: Text(verbatim: line.text).font(.title3.bold()).foregroundStyle(ink)
        case .subheading: Text(verbatim: line.text).font(.subheadline.weight(.semibold)).foregroundStyle(ink)
        case .item(let mark, let level):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: mark).foregroundStyle(dim)
                Text(verbatim: line.text).foregroundStyle(ink)
            }
            .font(.subheadline)
            .padding(.leading, CGFloat(level) * 18)
        case .quote:
            Text(verbatim: line.text).font(.subheadline).foregroundStyle(dim).padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(session.swatch.borderBase).frame(width: 2) }
        case .divider: Rectangle().fill(session.swatch.borderBase).frame(height: 1)
        case .subtask(let done): with(done ? "checkmark.square" : "square", line.text, done ? dim : ink, struck: done)
        case .file: with("paperclip", line.text, ink)
        case .link: with("link", line.text, ink)
        case .comment(let by):
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: by).font(.caption.weight(.semibold)).foregroundStyle(dim)
                Text(verbatim: line.text).font(.subheadline).foregroundStyle(ink)
            }
            .padding(.top, 4)
        }
    }

    private func with(_ symbol: String, _ text: String, _ color: Color, struck: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.footnote).foregroundStyle(session.swatch.fgSecondary)
            Text(verbatim: text).font(.subheadline).strikethrough(struck).foregroundStyle(color)
        }
    }
}

private struct TrashButton: View {
    @CurrentSession var session
    let title: LocalizedStringKey
    let fill: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.footnote.weight(.medium)).foregroundStyle(session.swatch.fgPrimary)
                .padding(.horizontal, 12).frame(minHeight: 32)
                .background(fill, in: Capsule())
                // As easy to tap as any button.
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// Delete Now or Empty Trash, asked first.
struct TrashAsk: Equatable {
    /// What to delete for good; nil: everything that's mine to delete.
    let id: String?
    let question: TrashWords.Question
}

struct TrashPrompt: ViewModifier {
    @CurrentSession var session

    func body(content: Content) -> some View {
        content.alert(session.trashAsk?.question.ask ?? "", isPresented: Binding(get: { session.trashAsk != nil }, set: { if !$0 { session.trashAsk = nil } }),
                      presenting: session.trashAsk) { ask in
            Button(ask.question.button, role: .destructive) { session.answerTrash(ask) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(verbatim: $0.question.message) }
    }
}

extension Session {
    func answerTrash(_ ask: TrashAsk) {
        trashAsk = nil
        perform { engine in
            if let id = ask.id { try await engine.deleteForGood(id) } else { _ = try await engine.emptyTrash() }
        }
    }
}
