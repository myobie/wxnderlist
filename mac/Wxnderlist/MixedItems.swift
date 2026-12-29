import AppKit
import Quartz
import WxCore

/// Mixed lists on the Mac: kind icons on rows, the detail's per-kind actions
/// and related items, Quick Look.

enum KindIcon {
    /// The symbol and VoiceOver name for an item that isn't a to-do.
    static func image(for task: TaskRecord, fileType: String?) -> NSImage? {
        let (symbol, name): (String, String) = switch task.kind {
        case .todo: ("", "")
        case .page: ("doc.text.fill", "page")
        case .link: ("link", "link")
        case .file: ("doc.fill", "\(fileType ?? "FILE") file")
        }
        guard !symbol.isEmpty else { return nil }
        let image = NSImage.icon(symbol, name)
        image?.accessibilityDescription = name
        return image
    }

    static func host(_ url: String?) -> String? {
        guard let url, let host = URL(string: url)?.host else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// Items linked to the open one, drawn as the page's subtask rows: 38 tall, 2 apart, on the sub-row
/// colour (rounded 10), each its 18 mark 7 in, its title at 38 (14, one line; a click opens it),
/// and Unlink (a 26 circle: a link, broken in the danger colour under the pointer). Drawn from
/// the store on every reload.
final class RelatedView: NSStackView {
    let model: AppModel
    private var shown: [String] = []
    /// The open item's list: a related item in another list opens there.
    private var openListID: String?

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = DetailLayout.relatedGap
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Drawn from WxCore's `Store.relatedItems`: one in another list shows its
    /// list's name and opens there; one made on an item in another list says
    /// "Linked from … in …" (and is that list's to unlink); one whose item you
    /// can't see says only that, never its title.
    func reload(taskID: String, palette: Palette) {
        let related = (try? model.store.relatedItems(to: taskID)) ?? []
        openListID = model.task(taskID)?.listID
        let key = related.map { "\($0.link.id):\($0.state.rawValue):\($0.title):\($0.item?.kind.rawValue ?? ""):\($0.item?.completed ?? false):\($0.list?.displayName ?? ""):\($0.isFrom)" } + [palette.signature]
        isHidden = related.isEmpty
        guard key != shown else { return }
        shown = key
        let L = DetailLayout.self
        setViews(related.map { entry in
            let mark = RelatedMark()
            mark.translatesAutoresizingMaskIntoConstraints = false
            mark.widthAnchor.constraint(equalToConstant: L.relatedMark).isActive = true
            mark.heightAnchor.constraint(equalToConstant: L.relatedMark).isActive = true
            var views: [NSView] = [mark]
            // Where a title's words start inside its view (a button's cell keeps a little room): the gap is to its words.
            var wordsInset: CGFloat = 0
            if let item = entry.item {
                mark.draw(item, palette: palette, model: model) { [weak self] in
                    if self != nil { self?.shown = []; self?.reload(taskID: taskID, palette: palette) }
                }
                let title = entry.isFrom ? String(localized: "Linked from \(item.title)") : item.title
                let open = NSButton(title: title, target: self, action: #selector(openItem(_:)))
                open.isBordered = false
                open.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: palette.fgPrimary, .font: palette.font(L.relatedLabel)])
                open.identifier = .init(item.id)
                open.lineBreakMode = .byTruncatingTail
                open.alignment = .left
                open.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                views.append(open)
                wordsInset = Self.wordsInset(open)
                if let list = entry.list {
                    let place = NSTextField(labelWithString: entry.isFrom ? String(localized: "in \(list.displayName)") : list.displayName)
                    place.textColor = palette.fgSecondary
                    place.font = palette.font(12)
                    place.lineBreakMode = .byTruncatingTail
                    place.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
                    views.append(place)
                }
            } else {
                mark.drawUnseen(palette: palette)
                let says = NSTextField(labelWithString: entry.title)
                says.textColor = palette.fgSecondary
                says.font = palette.font(L.relatedLabel)
                says.lineBreakMode = .byTruncatingTail
                says.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                views.append(says)
            }
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            views.append(spacer)
            let unlink = HoverSymbolButton()
            let label = "Unlink \(entry.title)"
            unlink.rest = HoverSymbolButton.link(palette.detailActions, broken: false, label: label)
            unlink.hover = HoverSymbolButton.link(palette.fgDanger, broken: true, label: label)
            unlink.circle = palette.bgRaised.withAlphaComponent(0.6)
            unlink.target = self
            unlink.action = #selector(unlink(_:))
            unlink.identifier = .init(entry.link.id)
            unlink.toolTip = String(localized: "Unlink")
            unlink.setAccessibilityLabel(label)
            unlink.isHidden = entry.isFrom
            unlink.widthAnchor.constraint(equalToConstant: L.unlinkSide).isActive = true
            unlink.heightAnchor.constraint(equalToConstant: L.unlinkSide).isActive = true
            views.append(unlink)
            let row = NSStackView(views: views)
            row.spacing = 8
            row.setCustomSpacing(L.relatedMarkGap - wordsInset, after: mark)
            row.edgeInsets = NSEdgeInsets(top: 0, left: L.relatedLeft, bottom: 0, right: L.relatedRight)
            row.wantsLayer = true
            row.layer?.cornerRadius = 10
            row.layer?.backgroundColor = palette.bgBase.cgColor
            row.heightAnchor.constraint(equalToConstant: L.relatedRow).isActive = true
            return row
        }, in: .top)
        for v in views { v.widthAnchor.constraint(equalTo: widthAnchor).isActive = true }
    }

    /// How far in from its view a button's title is drawn.
    static func wordsInset(_ view: NSView) -> CGFloat {
        guard let cell = (view as? NSButton)?.cell else { return 0 }
        return cell.titleRect(forBounds: NSRect(x: 0, y: 0, width: 400, height: DetailLayout.relatedRow)).minX
    }

    /// Opens it: in this list, selects it; in another, goes to that list first.
    @objc func openItem(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        var page = model
        if let task = model.task(id), task.listID != openListID { page = model.go(to: .list(task.listID)) }
        if let list = model.task(id)?.listID { page.open(id, in: list) }
    }

    @objc func unlink(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        model.perform { try await $0.unlink(id) }
    }
}

/// A related item's 18 mark (a subtask's box): a to-do's box (muted, rounded 7/24; done, the accent with the X),
/// a page's four lines, a picture's or file's or link's tile (rounded 4.67).
final class RelatedMark: NSView {
    private enum Look { case todo(done: Bool), page, tile, unseen }
    private var look: Look = .unseen
    private var colors: (muted: NSColor, accent: NSColor, tick: NSColor, ink: NSColor) = (.clear, .clear, .clear, .clear)
    private let tile = KindTile()

    override init(frame: NSRect) {
        super.init(frame: frame)
        tile.radius = DetailLayout.relatedMark * 7 / 24
        tile.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tile)
        NSLayoutConstraint.activate([
            tile.topAnchor.constraint(equalTo: topAnchor), tile.bottomAnchor.constraint(equalTo: bottomAnchor),
            tile.leadingAnchor.constraint(equalTo: leadingAnchor), tile.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError() }

    func draw(_ item: TaskRecord, palette: Palette, model: AppModel, loaded: @escaping @MainActor () -> Void) {
        colors = (palette.fillBase, palette.solidBase, palette.onSolid, palette.fgSecondary)
        switch item.kind {
        case .todo: look = .todo(done: item.completed)
        case .page: look = .page
        case .link, .file:
            look = .tile
            tile.draw(task: item, fileType: ItemFilter.fileType(item, store: model.store), palette: palette, model: model, loaded: loaded)
        }
        tile.isHidden = { if case .tile = look { false } else { true } }()
        setAccessibilityLabel(item.kind == .todo ? String(localized: "To-do") : item.kind == .page ? String(localized: "Page") : tile.accessibilityLabel())
        needsDisplay = true
    }

    /// An item you can't see: a link symbol.
    func drawUnseen(palette: Palette) {
        colors = (palette.fillBase, palette.solidBase, palette.onSolid, palette.fgSecondary)
        look = .unseen
        tile.isHidden = true
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let side = bounds.width
        switch look {
        case .todo(let done):
            (done ? colors.accent : colors.muted).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: side * 7 / 24, yRadius: side * 7 / 24).fill()
            if done { colors.tick.setFill(); ThemeCheckbox.xPath(in: bounds).fill() }
        case .page:
            // Four lines, the last shorter: a page of writing.
            colors.muted.setFill()
            let step = (side - 4) / 3.5
            for (i, width) in [side, side, side, side * 0.62].enumerated() {
                let y = isFlipped ? 2 + CGFloat(i) * step : bounds.maxY - 2 - 2 - CGFloat(i) * step
                NSBezierPath(roundedRect: NSRect(x: 0, y: y, width: width, height: 2), xRadius: 1, yRadius: 1).fill()
            }
        case .unseen:
            if let image = NSImage.icon("link") {
                PageEmbedDrawing.tint(image, colors.ink).draw(in: bounds.insetBy(dx: 1, dy: 1))
            }
        case .tile:
            break
        }
    }
}
/// Quick Look for a file item (or any attached file): downloads to the cache,
/// then shows the system panel.
final class QuickLooker: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLooker()
    private var urls: [URL] = []
    private var closing: NSObjectProtocol?

    @MainActor
    func show(_ files: [FileRecord], model: AppModel) {
        let engine = model.engine
        Task { @MainActor in
            var urls: [URL] = []
            for f in files where f.state == "ready" {
                if let url = try? await FileCache.shared.file(f, engine: engine) { urls.append(url) }
            }
            guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
            self.urls = urls
            panel.dataSource = self
            // Closed: the panel is anyone's again (the files are forgotten).
            if self.closing == nil {
                self.closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.urls = [] }
                }
            }
            panel.reloadData()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Whether the panel is showing files from here (a responder that would control the
    /// panel with its own items, like a text view, leaves it alone then).
    func owns(_ panel: QLPreviewPanel) -> Bool { panel.dataSource === self && !urls.isEmpty }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { urls[index] as NSURL }
}
