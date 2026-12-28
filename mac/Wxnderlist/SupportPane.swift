import AppKit
import WxCore

/// The tips this app can take: Apple's payments in an app from the App Store, Stripe's page in the
/// browser in the one from the website.
@MainActor
enum SupportTips {
    case none
    case store(TipJarStore)
    case web([(tier: TipJar.Tier, url: URL)])

    var any: Bool { if case .none = self { false } else { true } }

    /// Nil when the server can't say.
    static func open(_ engine: SyncEngine, fromAppStore: Bool) async -> SupportTips? {
        guard let config = await engine.tipJar() else { return nil }
        if fromAppStore { return await TipJarStore.open(engine).map { .store($0) } ?? SupportTips.none }
        return config.web.isEmpty ? SupportTips.none : .web(config.web)
    }
}

/// Settings ▸ Support Us (docs/tip-jar.md): a thank-you, the tips, Wxnderlist on your other devices, and
/// who makes it. Without tips it's Other Devices.
extension SettingsWindowController {
    /// Asks the server each time Settings opens. The tab is there once it answered (or couldn't).
    func loadSupport() {
        let engine = model.engine
        Task { @MainActor [weak self] in
            let tips = await SupportTips.open(engine, fromAppStore: Self.fromAppStore())
            self?.showSupport(tips)
        }
    }

    func showSupport(_ tips: SupportTips?) {
        guard let tabs = window?.contentViewController as? NSTabViewController else { return }
        let old = tabs.tabViewItems.firstIndex { $0.viewController === supportPane }
        guard tips != nil || old == nil else { return }
        // A tip being paid for, or just given, keeps its page.
        if case .store = supportPane.tips, case .store? = tips { return }
        supportPane.tips = tips ?? .none
        supportPane.draw()
        let title = TipJar.page(tips: supportPane.tips.any)
        if let old, tabs.tabViewItems[old].label == title { return }
        let selected = old != nil && tabs.selectedTabViewItemIndex == old
        if let old { tabs.removeTabViewItem(tabs.tabViewItems[old]) }
        supportPane.title = title
        let item = NSTabViewItem(viewController: supportPane)
        item.label = title
        item.image = NSImage.settingsTab(TipJar.symbol(tips: supportPane.tips.any), title)
        tabs.addTabViewItem(item)
        if selected { tabs.selectedTabViewItemIndex = tabs.tabViewItems.count - 1 }
    }

    /// An app from the Mac App Store carries Apple's receipt; one from the website, or built here, doesn't.
    static func fromAppStore(_ bundle: Bundle = .main) -> Bool {
        guard let receipt = bundle.appStoreReceiptURL else { return false }
        return FileManager.default.fileExists(atPath: receipt.path)
    }
}

/// The page, drawn from `tips` and how far a tip is.
final class SupportPaneController: NSViewController {
    let server: String
    let guest: () -> Bool
    let fromAppStore: Bool
    var tips = SupportTips.none
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// The page has another size now.
    var resized: (NSView) -> Void = { _ in }

    init(server: String, guest: @escaping () -> Bool, fromAppStore: Bool = SettingsWindowController.fromAppStore()) {
        self.server = server
        self.guest = guest
        self.fromAppStore = fromAppStore
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() { view = NSView() }

    /// Settings closed: a thank-you isn't there the next time.
    func reset() {
        guard case .store(let store) = tips else { return }
        store.reset()
        draw()
    }

    func draw() {
        var parts: [NSView] = []
        switch tips {
        case .none: break
        case .store(let store):
            parts = [header(store.progress.title, store.progress.intro),
                     cards(store.tiers.map { tier, price in
                         TipCard(tier: tier, price: price, state: store.progress.card(tier.id)) { [weak self] in self?.give(tier, store) }
                     }, note: store.progress.note())]
        case .web(let tiers):
            parts = [header(TipJar.title, TipJar.intro),
                     cards(tiers.map { tier, url in
                         TipCard(tier: tier, price: "$" + tier.usd, state: .ready) { [weak self] in self?.open(url) }
                     }, note: TipJar.stripeNote)]
        }
        if tips.any { parts.append(SettingsWindowController.divider()) }
        parts += [devices(), SettingsWindowController.divider(), makers()]
        let pane = SettingsWindowController.pane(parts, spacing: 18)
        pane.translatesAutoresizingMaskIntoConstraints = false
        view.subviews.forEach { $0.removeFromSuperview() }
        view.addSubview(pane)
        NSLayoutConstraint.activate([
            pane.topAnchor.constraint(equalTo: view.topAnchor), pane.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            pane.leadingAnchor.constraint(equalTo: view.leadingAnchor), pane.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.fittingSize
        resized(view)
    }

    private func give(_ tier: TipJar.Tier, _ store: TipJarStore) {
        guard store.progress.paying == nil else { return }
        Task {
            async let done: Void = store.tip(tier)
            // The spinner, once the payment has started.
            await Task.yield()
            draw()
            await done
            draw()
        }
    }

    private func header(_ title: String, _ intro: String) -> NSView {
        let icon = NSImageView(image: NSImage(named: NSImage.applicationIconName) ?? NSImage())
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 64), icon.heightAnchor.constraint(equalToConstant: 64)])
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 17, weight: .bold)
        let words = NSTextField(wrappingLabelWithString: intro)
        words.textColor = .secondaryLabelColor
        words.preferredMaxLayoutWidth = SettingsWindowController.width - 80
        let row = NSStackView(views: [icon, Self.column([name, words], spacing: 3)])
        row.spacing = 16
        return row
    }

    private func cards(_ cards: [TipCard], note: String) -> NSView {
        let row = NSStackView(views: cards)
        row.distribution = .fillEqually
        row.spacing = 10
        let note = SettingsGroup.note(note)
        note.preferredMaxLayoutWidth = SettingsWindowController.width
        let column = Self.column([row, note], spacing: 10)
        row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        return column
    }

    private func devices() -> NSView {
        let phone = OtherDevice.iPhone
        let code = NSImageView()
        code.wantsLayer = true
        code.layer?.backgroundColor = .white
        code.layer?.cornerRadius = 10
        // Its edge on a white window; on a dark one the white shows it.
        code.layer?.borderColor = NSColor(white: 0, alpha: 0.1).cgColor
        code.layer?.borderWidth = 1
        code.imageScaling = .scaleNone
        code.image = QRCode.image(phone.url.absoluteString, side: 84)
        code.setAccessibilityLabel(String(localized: "QR code of the App Store page"))
        NSLayoutConstraint.activate([code.widthAnchor.constraint(equalToConstant: 98), code.heightAnchor.constraint(equalToConstant: 98)])
        let scan = Self.line(String(localized: "Scan with the camera."))
        let store = ActionButton(String(localized: "Open App Store")) { [weak self] in self?.open(phone.url) }
        store.isBordered = false
        store.contentTintColor = .controlAccentColor
        store.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let left = NSStackView(views: [code, Self.column([Self.name(phone.name), scan, store], spacing: 3)])
        left.spacing = 14

        // Apple's guideline 2.3.10: no other phone's system in an app from the App Store.
        let others = [(OtherDevice.web(server: server), "globe")] + (fromAppStore ? [] : [(OtherDevice.android, "iphone")])
        let rows = others.map { device, symbol in
            let icon = NSImageView(image: NSImage.icon(symbol, nil) ?? NSImage())
            icon.contentTintColor = .secondaryLabelColor
            icon.setAccessibilityElement(false)
            let button = ActionButton(String(localized: "Open")) { [weak self] in self?.open(device.url) }
            button.controlSize = .small
            button.setAccessibilityLabel(String(localized: "Open \(device.name)"))
            return SettingsGroup.row([icon, Self.column([Self.name(device.name), Self.line(device.note)], spacing: 1)], [button], height: 48)
        }
        let right = Self.column(rows.enumerated().flatMap { i, row in i == 0 ? [row] : [SettingsWindowController.divider(), row] }, spacing: 0)
        for view in right.arrangedSubviews { view.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true }
        let both = NSStackView(views: [left, right])
        both.spacing = 22
        both.distribution = .fillEqually

        let signIn = SettingsGroup.note(OtherDevice.signIn(server: server, guest: guest()))
        signIn.preferredMaxLayoutWidth = SettingsWindowController.width
        let column = Self.column([SettingsGroup.heading(tips.any ? OtherDevice.heading : String(localized: "Get Wxnderlist")), both, signIn], spacing: 12)
        both.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        return column
    }

    private func makers() -> NSView {
        let words = Self.line(Maker.line)
        let people = Maker.all.map { maker in
            let button = ActionButton(maker.name) { [weak self] in self?.open(maker.url) }
            button.isBordered = false
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            button.image = NSImage(named: maker.picture).map { Self.round($0, side: 22) }
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.toolTip = maker.handle
            return button
        }
        let row = NSStackView(views: [words] + people)
        row.spacing = 10
        let centred = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        centred.addSubview(row)
        NSLayoutConstraint.activate([row.centerXAnchor.constraint(equalTo: centred.centerXAnchor), row.topAnchor.constraint(equalTo: centred.topAnchor), row.bottomAnchor.constraint(equalTo: centred.bottomAnchor)])
        return centred
    }

    private static func round(_ picture: NSImage, side: CGFloat) -> NSImage {
        // With a little room before the name.
        NSImage(size: NSSize(width: side + 4, height: side), flipped: false) { _ in
            let circle = NSRect(x: 0, y: 0, width: side, height: side)
            NSBezierPath(ovalIn: circle).addClip()
            picture.draw(in: circle)
            return true
        }
    }

    private static func name(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        return label
    }

    /// A quiet line that never wraps: a wrapping label (`SettingsGroup.note`) gives its width away in a row.
    private static func line(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        return label
    }

    private static func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }
}

/// A push button that runs a closure.
final class ActionButton: NSButton {
    private var run: () -> Void = {}

    convenience init(_ title: String, run: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        self.run = run
        target = self
        action = #selector(clicked)
    }

    @objc private func clicked() { run() }

    /// Without a border the title lines up with the words above it: AppKit leaves 2 points beside it.
    override var alignmentRectInsets: NSEdgeInsets { isBordered ? super.alignmentRectInsets : NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 2) }
}

/// A tip: its picture, name and price on a card that is one button.
final class TipCard: NSButton {
    private var give: () -> Void = {}

    convenience init(tier: TipJar.Tier, price: String, state: TipProgress.Card, give: @escaping () -> Void) {
        self.init(frame: .zero)
        self.give = give
        title = ""
        isBordered = false
        identifier = .init("tip-\(tier.id)")
        isEnabled = state == .ready || state == .given
        alphaValue = state == .waiting ? 0.45 : 1
        target = self
        action = #selector(clicked)
        setAccessibilityLabel(state == .given ? String(localized: "\(tier.label), thank you") : "\(tier.label), \(price)")

        let symbol = NSTextField(labelWithString: tier.symbol)
        symbol.font = .systemFont(ofSize: 26)
        let name = NSTextField(labelWithString: tier.label)
        name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        let last: NSView
        if state == .paying {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            last = spinner
        } else {
            let label = NSTextField(labelWithString: state == .given ? String(localized: "✓ Thank you") : price)
            label.textColor = state == .given ? .systemGreen : .secondaryLabelColor
            if state == .given { label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold) }
            last = label
        }
        let stack = NSStackView(views: [symbol, name, last])
        stack.orientation = .vertical
        stack.spacing = 2
        stack.setCustomSpacing(4, after: symbol)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for view in stack.arrangedSubviews { view.setAccessibilityElement(false) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 100),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @objc private func clicked() { give() }

    /// The card is the button, not the words on it.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    private var card: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { card.fill() }

    override func draw(_ dirtyRect: NSRect) {
        (isHighlighted ? NSColor.secondarySystemFill : .quaternarySystemFill).setFill()
        card.fill()
    }
}
