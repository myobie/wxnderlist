import AppKit
import SwiftUI
import WxCore

// The Trash, where other places have their to-dos: what WxCore's `TrashContent` says, made from the
// store each time it changes. An item opens where it is, to read; to change it, it's put back first.

/// A SwiftUI view the state oracles read by its state (docs/ui-state.md).
protocol DumpedView: View { var dumpText: String { get } }

extension NSHostingView: DumpDescribed, DumpLeaf where Content: DumpedView {
    var dumpDescription: String { rootView.dumpText }
}

struct TrashView: DumpedView {
    let content: TrashContent
    /// The item open to read, and what's in it.
    let open: String?
    let reading: [TrashReading.Line]
    let palette: Palette
    let toggle: (String) -> Void
    let putBack: (TrashContent.Row) -> Void
    let delete: (TrashContent.Row) -> Void
    let empty: () -> Void

    var dumpText: String {
        ((content.rows.isEmpty ? [content.nothing] : [content.emptying == nil ? "" : "Empty Trash"])
            + content.rows.flatMap { row in
                ["\(row.title) | \(row.about)\(row.canPutBack ? " | put back" : "")\(row.canDelete ? " | delete" : "")"]
                    + (row.id == open ? reading.map { "  \($0.kind) \($0.text)" } : [])
            }).joined(separator: "\n")
    }

    private func color(_ color: NSColor) -> Color { Color(nsColor: color) }
    private func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> Font { Font(palette.font(size, weight)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(content.nothing).font(font(13)).foregroundStyle(color(palette.fgSecondary))
                Spacer(minLength: 0)
                if content.emptying != nil { button("Empty Trash", id: "empty-trash", fill: palette.bgRaised, action: empty) }
            }
            .frame(minHeight: 28)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(content.rows) { row in card(row) }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.automatic)
        }
        .padding(.leading, 20)
        .padding(.trailing, 24)
    }

    private func card(_ row: TrashContent.Row) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Image(nsImage: NSImage.icon(row.symbol, pointSize: 16) ?? NSImage())
                    .renderingMode(.template).foregroundStyle(color(palette.fgSecondary)).frame(width: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).font(font(15)).foregroundStyle(color(palette.fgPrimary)).lineLimit(row.id == open ? nil : 1)
                    Text(row.about).font(font(12)).foregroundStyle(color(palette.fgSecondary)).lineLimit(1)
                }
                Spacer(minLength: 12)
                if row.canPutBack { button("Put Back", id: "put-back") { putBack(row) } }
            }
            .padding(.vertical, 9)
            .padding(.trailing, 12)
            .contentShape(Rectangle())
            .onTapGesture { if row.opens { toggle(row.id) } }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(row.opens ? .isButton : [])
            if row.id == open {
                VStack(alignment: .leading, spacing: 6) {
                    if reading.isEmpty { Text("Nothing else in it.").font(font(13)).foregroundStyle(color(palette.fgSecondary)) }
                    ForEach(reading) { line($0) }
                    if row.canDelete { button("Delete Now…", id: "delete-now") { delete(row) }.padding(.top, 8) }
                }
                .textSelection(.enabled)
                .padding(EdgeInsets(top: 2, leading: 44, bottom: 14, trailing: 16))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(color(palette.bgRaised), in: RoundedRectangle(cornerRadius: LinkRowMark.cardRadius))
        .contextMenu {
            if row.opens { Button(row.id == open ? "Close" : "Open") { toggle(row.id) } }
            if row.canPutBack { Button("Put Back") { putBack(row) } }
            if row.canDelete {
                Divider()
                Button("Delete Now…") { delete(row) }
            }
        }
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

    private func button(_ title: LocalizedStringKey, id: String, fill: NSColor? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(font(13, .medium)).foregroundStyle(color(palette.fgPrimary))
                .padding(.horizontal, 12).frame(height: 28)
                .background(color(fill ?? palette.bgBase), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityIdentifier(id)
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
        let open = content.rows.contains { $0.id == model.openInTrash } ? model.openInTrash : nil
        let shown = TrashView(
            content: content, open: open, reading: open.flatMap { try? TrashReading.lines($0, model.store) } ?? [], palette: model.palette,
            toggle: { [weak self] id in self?.model.openInTrash = self?.model.openInTrash == id ? nil : id },
            putBack: { [weak self] row in self?.model.perform { try await $0.putBack(row.id) } },
            delete: { [weak self] row in self?.deleteForGood(row) },
            empty: { [weak self] in self?.emptyTrash(nil) })
        if let trashView { return trashView.rootView = shown }
        let new = NSHostingView(rootView: shown)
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

    func deleteForGood(_ row: TrashContent.Row) {
        guard Prompt.confirm(row.deleting.ask, message: row.deleting.message, button: row.deleting.button) else { return }
        model.perform { try await $0.deleteForGood(row.id) }
    }

    @objc func emptyTrash(_ sender: Any?) {
        guard let ask = (try? TrashContent.make(model.store))?.emptying,
              Prompt.confirm(ask.ask, message: ask.message, button: ask.button) else { return }
        model.perform { _ = try await $0.emptyTrash() }
    }
}
