import AppKit
import SwiftUI
import WxCore

// The Trash, where other places have their to-dos: what WxCore's `TrashContent` says, made from the
// store each time it changes. An item opens in the detail pane, to read; to change it, it's put back first.

/// A SwiftUI view the state oracles read by its state (docs/ui-state.md).
protocol DumpedView: View { var dumpText: String { get } }

extension NSHostingView: DumpDescribed, DumpLeaf where Content: DumpedView {
    var dumpDescription: String { rootView.dumpText }
}

struct TrashView: DumpedView {
    let content: TrashContent
    /// The item open beside it.
    let open: String?
    /// The deleted lists and folders showing what's in them.
    let unfolded: Set<String>
    let palette: Palette
    let toggle: (String) -> Void
    let fold: (String) -> Void
    let putBack: (TrashContent.Row) -> Void
    let delete: (TrashContent.Row) -> Void
    let empty: () -> Void

    var dumpText: String { content.lines(open: open, unfolded: unfolded).joined(separator: "\n") }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func color(_ color: NSColor) -> Color { Color(nsColor: color) }
    private func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> Font { Font(palette.font(size, weight)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(content.nothing).font(font(13)).foregroundStyle(color(palette.fgSecondary))
                Spacer(minLength: 0)
                if content.emptying != nil { TrashButton(title: "Empty Trash", id: "empty-trash", fill: palette.bgRaised, palette: palette, action: empty) }
            }
            .frame(minHeight: 28)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(content.drawn(unfolded: unfolded)) { line in
                        switch line {
                        case .row(let row, let unfolded): card(row, unfolded: unfolded)
                        case .inside(let item, _): inside(item)
                        case .more(let text, _): under { Text(text).font(font(13)).foregroundStyle(color(palette.fgSecondary)) }
                        }
                    }
                }
                .padding(.bottom, 24)
                .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: unfolded)
            }
            .scrollIndicators(.automatic)
        }
        .padding(.leading, 20)
        .padding(.trailing, 24)
    }

    /// What's in an unfolded list or folder, to read: in from its row, as wide as its title.
    private func under(@ViewBuilder _ what: () -> some View) -> some View {
        HStack(spacing: 0) { what(); Spacer(minLength: 0) }
            .padding(.leading, 44).padding(.trailing, 14)
            .frame(minHeight: 30)
    }

    private func inside(_ item: TrashContent.Inside) -> some View {
        under {
            Image(nsImage: NSImage.icon(item.symbol, pointSize: 13) ?? NSImage())
                .renderingMode(.template).foregroundStyle(color(palette.fgSecondary)).frame(width: 18).padding(.trailing, 8)
            Text(item.title).font(font(14)).strikethrough(item.done)
                .foregroundStyle(color(item.done ? palette.fgSecondary : palette.fgPrimary)).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private func card(_ row: TrashContent.Row, unfolded: Bool?) -> some View {
        HStack(spacing: 0) {
            Image(nsImage: NSImage.icon(row.symbol, pointSize: 16) ?? NSImage())
                .renderingMode(.template).foregroundStyle(color(palette.fgSecondary)).frame(width: 44)
            Text(row.title).font(font(15)).foregroundStyle(color(palette.fgPrimary)).lineLimit(1)
            if let unfolded {
                Button { fold(row.id) } label: {
                    Image(nsImage: NSImage.icon("chevron.right.bold.16", side: 16) ?? NSImage())
                        .renderingMode(.template).foregroundStyle(color(palette.fgSecondary))
                        .rotationEffect(.degrees(unfolded ? 90 : 0))
                        .frame(width: 30, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(unfolded ? "Hide What's in It" : "Show What's in It")
                .accessibilityIdentifier("trash-fold")
            }
            Spacer(minLength: 12)
            if let left = row.left { Text(left).font(font(12)).foregroundStyle(color(palette.fgSecondary)).lineLimit(1).fixedSize() }
        }
        .padding(.trailing, 14)
        .frame(minHeight: 44)
        .background(color(row.id == open ? palette.bgSelected : palette.bgRaised), in: RoundedRectangle(cornerRadius: LinkRowMark.cardRadius))
        .contentShape(Rectangle())
        .onTapGesture { toggle(row.id) }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(row.id == open ? [.isButton, .isSelected] : .isButton)
        .contextMenu {
            Button(row.id == open ? "Close" : "Open") { toggle(row.id) }
            if let unfolded { Button(unfolded ? "Hide What's in It" : "Show What's in It") { fold(row.id) } }
            if row.canPutBack { Button("Put Back") { putBack(row) } }
            if row.canDelete {
                Divider()
                Button("Delete Now…") { delete(row) }
            }
        }
    }
}

/// An item of the Trash in the detail pane: a to-do's card, to read. Its title and buttons are where
/// a to-do's title and When and Who are.
struct TrashedView: DumpedView {
    let row: TrashContent.Row
    let reading: [TrashReading.Line]
    let palette: Palette
    let radius: CGFloat
    let putBack: () -> Void
    let delete: () -> Void

    var dumpText: String { row.lines(reading).joined(separator: "\n") }

    private func color(_ color: NSColor) -> Color { Color(nsColor: color) }
    private func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> Font { Font(palette.font(size, weight)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(row.title).font(font(DetailLayout.titleSize, .bold)).foregroundStyle(color(palette.fgPrimary))
                    .accessibilityAddTraits(.isHeader)
                if row.canPutBack || row.canDelete {
                    HStack(spacing: DetailLayout.pillsGap) {
                        if row.canPutBack { TrashButton(title: "Put Back", id: "put-back", fill: palette.bgBase, palette: palette, action: putBack) }
                        if row.canDelete { TrashButton(title: "Delete Now…", id: "delete-now", fill: palette.bgBase, palette: palette, action: delete) }
                    }
                    .padding(.top, 2)
                }
                Text(row.about).font(font(12)).foregroundStyle(color(palette.fgSecondary)).padding(.top, 6).padding(.bottom, 10)
                if reading.isEmpty, row.reads { Text("Nothing else in it.").font(font(13)).foregroundStyle(color(palette.fgSecondary)) }
                ForEach(reading) { line($0) }
            }
            .textSelection(.enabled)
            .padding(.horizontal, DetailLayout.cardPadding + 6)
            .padding(.vertical, DetailLayout.cardPadding + DetailLayout.titlePad)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(color(palette.bgRaised))
        .clipShape(RoundedRectangle(cornerRadius: radius))
    }

    @ViewBuilder private func line(_ line: TrashReading.Line) -> some View {
        let ink = color(palette.fgPrimary), dim = color(palette.fgSecondary)
        switch line.kind {
        case .text: Text(line.text).font(font(14)).foregroundStyle(ink)
        case .heading: Text(line.text).font(font(18, .bold)).foregroundStyle(ink)
        case .subheading: Text(line.text).font(font(15, .semibold)).foregroundStyle(ink)
        case .item(let mark, let level): marked(mark, line.text).padding(.leading, CGFloat(level) * 18)
        case .quote:
            Text(line.text).font(font(14)).foregroundStyle(dim).padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(color(palette.borderBase)).frame(width: 2) }
        case .divider: Rectangle().fill(color(palette.borderBase)).frame(height: 1)
        case .subtask(let done):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: done ? "checkmark.square" : "square").font(.system(size: 13)).foregroundStyle(dim)
                    .accessibilityLabel(done ? "Completed" : "Not completed")
                Text(line.text).font(font(14)).strikethrough(done).foregroundStyle(done ? dim : ink)
            }
        case .file: HStack(spacing: 8) { Image(systemName: "paperclip").font(.system(size: 13)).foregroundStyle(dim); Text(line.text).font(font(14)).foregroundStyle(ink) }
        case .link: HStack(spacing: 8) { Image(systemName: "link").font(.system(size: 13)).foregroundStyle(dim); Text(line.text).font(font(14)).foregroundStyle(ink).lineLimit(1) }
        case .comment(let by):
            VStack(alignment: .leading, spacing: 1) {
                Text(by).font(font(12, .semibold)).foregroundStyle(dim)
                Text(line.text).font(font(14)).foregroundStyle(ink)
            }
            .padding(.top, 4)
        }
    }

    private func marked(_ mark: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(mark).foregroundStyle(color(palette.fgSecondary))
            Text(text).foregroundStyle(color(palette.fgPrimary))
        }
        .font(font(14))
    }
}

private struct TrashButton: View {
    let title: LocalizedStringKey
    let id: String
    let fill: NSColor
    let palette: Palette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(Font(palette.font(13, .medium))).foregroundStyle(Color(nsColor: palette.fgPrimary))
                .padding(.horizontal, 12).frame(height: DetailLayout.pillHeight)
                .background(Color(nsColor: fill), in: RoundedRectangle(cornerRadius: DetailLayout.pillRadius))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityIdentifier(id)
    }
}

/// The Trash takes the keys once one of its items is clicked: ↑ and ↓ open the one above or below,
/// → and ← show and hide what's in a list or folder, Esc closes the item.
final class TrashHost: NSHostingView<TrashView> {
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        let ids = rootView.content.rows.map(\.id), at = rootView.open.flatMap(ids.firstIndex)
        guard let at, event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 53: rootView.toggle(ids[at])
        case 125: if at + 1 < ids.count { rootView.toggle(ids[at + 1]) }
        case 124: if !rootView.content.rows[at].inside.isEmpty, !rootView.unfolded.contains(ids[at]) { rootView.fold(ids[at]) }
        case 123: if rootView.unfolded.contains(ids[at]) { rootView.fold(ids[at]) }
        case 126: if at > 0 { rootView.toggle(ids[at - 1]) }
        default: super.keyDown(with: event)
        }
    }
}

extension TaskListViewController {
    /// The Trash in place of the to-dos, or nothing.
    func drawTrash() {
        guard model.selection == .trash, let content = try? TrashContent.make(model.store) else {
            trashView?.removeFromSuperview()
            trashView = nil
            return
        }
        // Put back or deleted for good, here or elsewhere: it isn't open any more.
        if let open = model.openInTrash, !content.rows.contains(where: { $0.id == open }) { model.openInTrash = nil }
        let shown = TrashView(
            content: content, open: model.openInTrash, unfolded: model.unfoldedInTrash, palette: model.palette,
            toggle: { [weak self] id in
                guard let self else { return }
                model.openInTrash = model.openInTrash == id ? nil : id
                view.window?.makeFirstResponder(trashView)
            },
            fold: { [weak self] id in self?.model.unfoldedInTrash.formSymmetricDifference([id]) },
            putBack: { [weak self] row in self?.model.perform { try await $0.putBack(row.id) } },
            delete: { [weak self] row in self?.deleteForGood(row) },
            empty: { [weak self] in self?.emptyTrash(nil) })
        if let trashView { return trashView.rootView = shown }
        let new = TrashHost(rootView: shown)
        new.sizingOptions = []
        new.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(new)
        NSLayoutConstraint.activate([
            new.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: Self.addBelowTitle),
            new.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            new.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            new.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        trashView = new
    }

    func deleteForGood(_ row: TrashContent.Row) { model.deleteForGood(row) }

    @objc func emptyTrash(_ sender: Any?) {
        guard let ask = (try? TrashContent.make(model.store))?.emptying,
              Prompt.confirm(ask.ask, message: ask.message, button: ask.button) else { return }
        model.perform { _ = try await $0.emptyTrash() }
    }
}

extension AppModel {
    func deleteForGood(_ row: TrashContent.Row) {
        guard Prompt.confirm(row.deleting.ask, message: row.deleting.message, button: row.deleting.button) else { return }
        perform { try await $0.deleteForGood(row.id) }
    }
}

extension TaskDetailViewController {
    /// The item open in the Trash in place of the card. Closed, it stays while the pane slides away.
    func drawTrashed() {
        guard let row = model.openInTrash.flatMap({ id in (try? TrashContent.make(model.store))?.rows.first { $0.id == id } }) else {
            if model.selectedTaskIDs.count == 1, let trashed {
                trashed.removeFromSuperview()
                self.trashed = nil
                card.isHidden = false
            }
            return
        }
        drawTheme(model.palette)
        let shown = TrashedView(row: row, reading: (try? TrashReading.lines(row, model.store)) ?? [], palette: model.palette, radius: card.radius,
                                putBack: { [weak self] in self?.model.perform { try await $0.putBack(row.id) } },
                                delete: { [weak self] in self?.model.deleteForGood(row) })
        card.isHidden = true
        if let trashed { return trashed.rootView = shown }
        let new = NSHostingView(rootView: shown)
        new.sizingOptions = []
        new.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(new)
        NSLayoutConstraint.activate([
            new.topAnchor.constraint(equalTo: card.topAnchor), new.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            new.leadingAnchor.constraint(equalTo: card.leadingAnchor), new.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        ])
        trashed = new
    }
}
