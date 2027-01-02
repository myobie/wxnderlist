import SwiftUI
import WxCore

// The Trash: what WxCore's `TrashContent` says, made from the store each time it changes. An item
// opens where a to-do does, to read; to change it, it's put back first.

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
                    title(content).padding(.horizontal, 4).padding(.bottom, 8)
                    nothing(content).padding(.horizontal, 4)
                }
                ForEach(content.drawn(unfolded: session.unfoldedInTrash)) { line in
                    switch line {
                    case .row(let row, let unfolded): TrashCard(row: row, open: row.id == session.trashed, unfolded: unfolded)
                    case .inside(let item, _): inside(item)
                    case .more(let text, _): under { Text(verbatim: text).font(.footnote).foregroundStyle(swatch.fgSecondary) }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(swatch.bgBase.ignoresSafeArea())
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: content.drawn(unfolded: session.unfoldedInTrash).map(\.id))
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

    @ViewBuilder private func title(_ content: TrashContent) -> some View {
        TitleRowLayout(titleWidth: TitleRowLayout.width(of: TrashWords.title), rowHeight: splitNavigation ? PadPanes.titleRow : 0, windowButtons: windowButtons) {
            Text(LocalizedStringKey(TrashWords.title)).font(.largeTitle.bold()).foregroundStyle(session.swatch.title)
                .offset(y: splitNavigation ? -PadPanes.titleLift : 0)
                .accessibilityAddTraits(.isHeader)
            // Where a shared list has its people.
            HStack {
                if let ask = content.emptying {
                    TrashButton(title: "Empty Trash", fill: session.swatch.bgRaised) { session.trashAsk = .init(id: nil, question: ask) }
                        .accessibilityIdentifier("empty-trash")
                }
            }
            if let showLists {
                Button { showLists.run() } label: { Image(icon: "sidebar.left").modifier(PaneButton()) }
                    .buttonStyle(.plain)
                    .foregroundStyle(session.swatch.buttons)
                    .accessibilityLabel("Show Lists")
            }
        }
    }

    /// What's in an unfolded list or folder, to read: in from its row, as wide as its title.
    private func under(@ViewBuilder _ what: () -> some View) -> some View {
        HStack(spacing: 0) { what(); Spacer(minLength: 0) }
            .padding(.leading, 44).padding(.trailing, 14)
            .frame(minHeight: 32)
    }

    private func inside(_ item: TrashContent.Inside) -> some View {
        let swatch = session.swatch
        return under {
            WxImage(item.symbol, size: 16).foregroundStyle(swatch.fgSecondary).frame(width: 20).padding(.trailing, 8).accessibilityHidden(true)
            Text(verbatim: item.title).font(.subheadline).strikethrough(item.done)
                .foregroundStyle(item.done ? swatch.fgSecondary : swatch.fgPrimary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    /// Said only when there's nothing in it.
    @ViewBuilder private func nothing(_ content: TrashContent) -> some View {
        if content.rows.isEmpty {
            Text(content.nothing).font(.footnote).foregroundStyle(session.swatch.fgSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The iPad's, as a list's: the title and the line under it stay put over the rows.
    private func header(_ content: TrashContent) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            title(content)
                .onGeometryChange(for: PadPanes.WindowButtons.self) { .init(corner: $0.containerCornerInsets.topLeading) } action: { windowButtons = $0 }
                .padding(.top, PadPanes.titleTop)
            nothing(content)
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.bottom, 12)
        .background(session.swatch.bgBase)
    }
}

/// One thing in the Trash. `open`: it's open beside the list, where there's room.
private struct TrashCard: View {
    @CurrentSession var session
    @Environment(\.splitNavigation) private var splitNavigation
    @Environment(\.opensBeside) private var opensBeside
    let row: TrashContent.Row
    let open: Bool
    /// Whether what's in it shows under it; nil: there's nothing to show.
    let unfolded: Bool?
    private var beside: Bool { splitNavigation || opensBeside }

    var body: some View {
        let swatch = session.swatch
        HStack(spacing: 0) {
            WxImage(row.symbol).foregroundStyle(swatch.fgSecondary).frame(width: 44).accessibilityHidden(true)
            Text(verbatim: row.title).font(.subheadline).foregroundStyle(swatch.fgPrimary).lineLimit(1)
            if let unfolded {
                Button { session.foldTrashed(row.id) } label: {
                    HeadingArrow(open: unfolded).foregroundStyle(swatch.fgSecondary)
                        .frame(width: 44, height: PhoneRow.card).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(unfolded ? "Hide What's in It" : "Show What's in It")
                .accessibilityIdentifier("trash-fold")
            }
            Spacer(minLength: 12)
            if let left = row.left {
                Text(verbatim: left).font(.caption).foregroundStyle(swatch.fgSecondary).lineLimit(1).fixedSize()
            }
        }
        .padding(.trailing, 14)
        .frame(minHeight: PhoneRow.card)
        .background(open && beside ? swatch.bgSelected : swatch.bgRaised, in: RoundedRectangle(cornerRadius: D.rowRadius, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { session.toggleTrashed(row.id) }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: open ? "Close" : "Open") { session.toggleTrashed(row.id) }
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: D.rowRadius, style: .continuous))
        .contextMenu {
            Button(open ? "Close" : "Open", icon: "doc.text") { session.toggleTrashed(row.id) }
            if let unfolded { Button(unfolded ? "Hide What's in It" : "Show What's in It", icon: "list.bullet") { session.foldTrashed(row.id) } }
            if row.canPutBack { Button("Put Back", icon: "arrow.uturn.backward") { session.putBack(row) } }
            if row.canDelete {
                Divider()
                Button("Delete Now…", icon: "trash", role: .destructive) { session.askToDelete(row) }
            }
        }
        .accessibilityIdentifier("trashed")
    }
}

/// An item of the Trash, to read: a to-do's page, with its title and buttons where a to-do's title
/// and When and Who are.
struct TrashedView: View {
    @CurrentSession var session
    @Environment(\.closeDetail) private var closeDetail
    @Environment(\.dismiss) private var dismiss
    let id: String

    var body: some View {
        let _ = session.version
        let row = (try? TrashContent.make(session.store))?.rows.first { $0.id == id }
        let swatch = session.swatch
        ScrollView {
            if let row { reading(row).padding(.horizontal, D.cardPadding + 6).padding(.vertical, 16) }
        }
        .background(swatch.bgRaised.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            if closeDetail?.goesBack != false {
                HStack {
                    GlassEffectContainer {
                        Button(action: goBack) { DetailControl(symbol: "chevron.backward", swatch: swatch) }
                            .buttonStyle(PressScale())
                            .accessibilityLabel("Back to \(TrashWords.title)")
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, D.navSide(writing: false))
                .padding(.bottom, D.navBottom(homeIndicator: HomeIndicator.height))
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        // Put back or deleted for good, here or elsewhere: there's nothing to read any more.
        .onChange(of: row == nil, initial: true) { _, gone in if gone, session.trashed == id { goBack() } }
        .accessibilityIdentifier("trashed-item")
    }

    private func goBack() { if let closeDetail { closeDetail.run() } else { dismiss() } }

    private func reading(_ row: TrashContent.Row) -> some View {
        let lines = (try? TrashReading.lines(row, session.store)) ?? []
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: row.title).font(DetailFont.font(D.titleSize, .bold, .title3)).foregroundStyle(session.swatch.fgPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if row.canPutBack || row.canDelete {
                HStack(spacing: 8) {
                    if row.canPutBack { TrashButton(title: "Put Back", fill: session.swatch.bgBase) { session.putBack(row) }.accessibilityIdentifier("put-back") }
                    if row.canDelete { TrashButton(title: "Delete Now…", fill: session.swatch.bgBase) { session.askToDelete(row) }.accessibilityIdentifier("delete-now") }
                }
            }
            Text(verbatim: row.about).font(.caption).foregroundStyle(session.swatch.fgSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
            if lines.isEmpty, row.reads { Text("Nothing else in it.").font(.subheadline).foregroundStyle(session.swatch.fgSecondary) }
            ForEach(lines) { line($0) }
        }
        .textSelection(.enabled)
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
        HStack(alignment: .top, spacing: 8) {
            WxImage(symbol, size: 16).padding(.top, 2).foregroundStyle(session.swatch.fgSecondary)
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
    /// The item of the Trash that's open.
    var trashed: String? { if case .trashed(let id)? = path.last { id } else { nil } }

    /// Opens an item of the Trash; the open one, tapped again beside the list, closes.
    func toggleTrashed(_ id: String) {
        let list = SideBySide.split(path, isBeside: \.isBeside).left
        path = trashed == id ? list : list + [.trashed(id)]
    }

    func foldTrashed(_ id: String) { unfoldedInTrash.formSymmetricDifference([id]) }

    func putBack(_ row: TrashContent.Row) { perform { try await $0.putBack(row.id) } }
    func askToDelete(_ row: TrashContent.Row) { trashAsk = .init(id: row.id, question: row.deleting) }

    func answerTrash(_ ask: TrashAsk) {
        trashAsk = nil
        perform { engine in
            if let id = ask.id { try await engine.deleteForGood(id) } else { _ = try await engine.emptyTrash() }
        }
    }
}
