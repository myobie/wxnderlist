import AppKit
import WxCore

/// A round profile picture, or initials on a colour when there's none.
final class AvatarView: NSView {
    /// Clickable (to change it): a pointing hand and a pencil badge under the pointer.
    var isEditable = false {
        didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) }
    }
    private var hovering = false {
        didSet { if hovering != oldValue { needsDisplay = true } }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        if isEditable { addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)) }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func resetCursorRects() { if isEditable { addCursorRect(bounds, cursor: .pointingHand) } }

    /// The pencil badge, drawn over the picture while hovering.
    func drawEditBadge() {
        guard isEditable, hovering else { return }
        let size = max(bounds.width * 0.45, 12)
        let badge = NSRect(x: bounds.maxX - size, y: bounds.minY, width: size, height: size)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: badge).fill()
        if let pencil = NSImage.icon("pencil", pointSize: size * 0.55, weight: .bold) {
            let tinted = pencil.copy() as! NSImage
            tinted.lockFocus()
            NSColor.white.set()
            NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop)
            tinted.unlockFocus()
            tinted.draw(in: NSRect(x: badge.midX - tinted.size.width / 2, y: badge.midY - tinted.size.height / 2, width: tinted.size.width, height: tinted.size.height))
        }
    }

    let model: AppModel
    var userID: String? { didSet { if userID != oldValue { load() } } }
    /// The name for the initials when the person isn't in the store (a suggested agent of yours).
    var fallbackName: String? { didSet { if fallbackName != oldValue { needsDisplay = true } } }
    /// The initials' size (nil: in step with the picture's).
    var initialsSize: CGFloat? { didSet { if initialsSize != oldValue { needsDisplay = true } } }
    private var image: NSImage?
    /// Whether the picture is drawn (not the initials): for checks.
    var hasPicture: Bool { image != nil }
    /// Which picture this shows and whether it has loaded (WxCore's PictureSlot, tested
    /// there): a reused row can't keep someone else's.
    private var slot = PictureSlot()
    private var drawnName: String?

    init(model: AppModel, size: CGFloat) {
        self.model = model
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
        NotificationCenter.default.addObserver(self, selector: #selector(reloadIfChanged), name: .storeDidChange, object: model)
        NotificationCenter.default.addObserver(self, selector: #selector(askAgain), name: .syncStatusDidChange, object: model)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func askAgain() { if slot.asksAgain(after: model.syncStatus) { load() } }

    /// Who this draws: their row here, or one of your own agents not synced here yet (the Assign
    /// popover and Invite People offer them), still drawn as the agent it is (AvatarKind).
    var user: UserRecord? { model.store.avatarUser(userID, ownAgents: (Agents.shared?.agents ?? []).map(\.user)) }

    @objc func reloadIfChanged() {
        let user = user
        if user?.avatarKey != slot.key || !slot.loaded || user?.name != drawnName { load() }
        // An agent's colour or owner can change without its picture: redraw from the store.
        if user?.isAgent == true { setAccessibilityLabel(agentLabel); needsDisplay = true; updateClock() }
    }

    // MARK: Agents (WxCore's AgentAvatar): a hexagon in its colour with two eyes, where a person's round picture is.

    /// An agent's status on the to-do this avatar is for (rows): its eyes' shape. Nil elsewhere (still eyes).
    var agentStatus: AgentWorkStatus? {
        didSet {
            guard agentStatus != oldValue else { return }
            setAccessibilityLabel(agentLabel)
            needsDisplay = true
            updateClock()
        }
    }

    /// Until when the agent is at work on that to-do now (AgentWorkState): its eyes move till then,
    /// and are still after (and with none).
    var agentLiveUntil: Date? {
        didSet {
            guard agentLiveUntil != oldValue else { return }
            needsDisplay = true
            updateClock()
        }
    }

    /// The to-do this avatar is for (rows, the activity panel's agents): with the agent, where
    /// in their loop its eyes are (AgentAvatar.phase), so faces side by side move out of step.
    var agentTaskID: String? {
        didSet { if agentTaskID != oldValue { needsDisplay = true } }
    }

    /// "Sam's Claude, working" (for VoiceOver and the row's tooltip).
    var agentLabel: String { model.store.agentFace(for: userID, status: agentStatus)?.label ?? user?.name ?? "?" }

    private var link: CADisplayLink?
    private var clockStart: CFTimeInterval = 0

    /// The eyes' clock runs only while the agent is at work now (AgentAvatar.moves) and it's on
    /// screen: in a visible window, not hidden. Each time it starts again, from the loop's beginning;
    /// it stops by itself at `agentLiveUntil`.
    func updateClock() {
        let onScreen = window.map { $0.occlusionState.contains(.visible) && $0.isVisible } == true && !isHiddenOrHasHiddenAncestor
        let run = onScreen && user?.isAgent == true
            && AgentAvatar.moves(agentStatus, liveUntil: agentLiveUntil, at: Date(), reducedMotion: Motion.reduced)
        if run, link == nil {
            clockStart = CACurrentMediaTime()
            let link = displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !run, let link {
            link.invalidate()
            self.link = nil
            needsDisplay = true
        }
    }

    @objc private func tick() {
        // Its window over: the clock stops and the eyes are drawn still.
        if !AgentWorkState.isLive(agentLiveUntil, at: Date()) { return updateClock() }
#if DEBUG
        Snapshot.agentEyeFrames?.append([Date().timeIntervalSince1970, window == nil ? 0 : 1])
#endif
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window { NotificationCenter.default.addObserver(self, selector: #selector(windowVisibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window) }
        updateClock()
    }

    @objc private func windowVisibilityChanged() { updateClock() }
    override func viewDidHide() { super.viewDidHide(); updateClock() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateClock() }

    func load() {
        let user = user
        drawnName = user?.name
        setAccessibilityLabel(user?.name ?? "?")
        let needed = slot.show(user?.avatarKey)
        if !slot.loaded { image = nil }
        needsDisplay = true
        guard needed, let user, let key = user.avatarKey else { return }
        // Already downloaded: drawn in this pass, so a new row (switching lists) never shows the initials first.
        if let img = AvatarPictures.cached(user), slot.didLoad(key) {
            image = img
            return
        }
        let engine = model.engine
        Deferred.begin()
        Task {
            defer { Deferred.end() }
            // A failure is asked again on the next change, or when a sync finishes; a picture for someone this no longer shows isn't drawn.
            if let url = try? await FileCache.shared.avatar(user, engine: engine), let img = AvatarPictures.image(key: key, at: url), slot.didLoad(key) {
                image = img
                needsDisplay = true
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        drawPicture()
        NSGraphicsContext.restoreGraphicsState()
        drawEditBadge()
    }

    private func drawPicture() {
        if let user, user.isAgent {
            let t = link == nil ? 0 : CACurrentMediaTime() - clockStart
            // Still unless the clock runs (only while the agent is at work now).
            let eyes = AgentAvatar.eyes(agentStatus, t: t, reducedMotion: link == nil || Motion.reduced, phase: AgentAvatar.phase(agent: user.id, task: agentTaskID))
            AgentFaceDrawing.draw(in: bounds, color: AgentColor.of(user), eyes: eyes, dark: model.palette.dark, flipped: isFlipped)
            return
        }
        let path = NSBezierPath(ovalIn: bounds)
        path.addClip()
        if let image {
            image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1)
            return
        }
        let name = user?.name ?? fallbackName ?? "?"
        // StableHash, not hashValue: the same colour on every launch.
        let hue = CGFloat(StableHash.hue(name))
        NSColor(hue: hue, saturation: 0.45, brightness: 0.75, alpha: 1).setFill()
        path.fill()
        let initials = Initials.of(name)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: initialsSize ?? bounds.height * 0.42, weight: .semibold), .foregroundColor: NSColor.white]
        let size = initials.size(withAttributes: attrs)
        initials.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }
}

/// Profile pictures already decoded, by storage key (a new picture has a new key, so none goes stale),
/// so an avatar can draw a downloaded picture at once instead of after a trip through FileCache.
enum AvatarPictures {
    private static let decoded: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 500
        return cache
    }()

    /// The picture for `key` from the file at `url`, decoded once.
    static func image(key: String, at url: URL) -> NSImage? {
        if let image = decoded.object(forKey: key as NSString) { return image }
        guard let image = NSImage(contentsOf: url) else { return nil }
        decoded.setObject(image, forKey: key as NSString)
        return image
    }

    /// Someone's picture if it's already on this Mac (in memory or in `files`), without waiting: nil when it
    /// still has to be downloaded.
    static func cached(_ user: UserRecord, files: FileCache = .shared) -> NSImage? {
        guard let key = user.avatarKey else { return nil }
        if let image = decoded.object(forKey: key as NSString) { return image }
        return files.cachedAvatar(user).flatMap { image(key: key, at: $0) }
    }
}

/// Draws an agent's face (WxCore's AgentAvatar) into a square: the hexagon in
/// its colour and the two eyes, scaled from the 20-unit grid.
enum AgentFaceDrawing {
    /// Segments (WxCore's AgentAvatar) as a path, moved by dx, dy.
    static func path(_ segments: [AgentAvatar.Segment], dx: CGFloat = 0, dy: CGFloat = 0) -> CGPath {
        let path = CGMutablePath()
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x + dx, y: y + dy) }
        for segment in segments {
            switch segment {
            case let .move(x, y): path.move(to: p(x, y))
            case let .line(x, y): path.addLine(to: p(x, y))
            case let .quad(cx, cy, x, y): path.addQuadCurve(to: p(x, y), control: p(cx, cy))
            case .close: path.closeSubpath()
            }
        }
        return path
    }

    static func hexagon(in rect: NSRect, flipped: Bool) -> CGPath {
        let path = CGMutablePath()
        let s = min(rect.width, rect.height) / 20
        let ox = rect.midX - 10 * s, oy = rect.midY - 10 * s
        // The grid's y is down; AppKit's is up unless the view is flipped.
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: ox + x * s, y: flipped ? oy + y * s : oy + (20 - y) * s) }
        for segment in AgentAvatar.hexagon {
            switch segment {
            case let .move(x, y): path.move(to: p(x, y))
            case let .line(x, y): path.addLine(to: p(x, y))
            case let .quad(cx, cy, x, y): path.addQuadCurve(to: p(x, y), control: p(cx, cy))
            case .close: path.closeSubpath()
            }
        }
        return path
    }

    static func eyeRect(_ eye: AgentAvatar.Eye, in rect: NSRect, flipped: Bool) -> NSRect {
        let s = min(rect.width, rect.height) / 20
        let r = eye.rect
        let ox = rect.midX - 10 * s, oy = rect.midY - 10 * s
        let y = flipped ? r.y : 20 - r.y - r.height
        return NSRect(x: ox + r.x * s, y: oy + y * s, width: r.width * s, height: r.height * s)
    }

    static func draw(in rect: NSRect, color: AgentColor, eyes: [AgentAvatar.Eye], dark: Bool, flipped: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let s = min(rect.width, rect.height) / 20
        context.addPath(hexagon(in: rect, flipped: flipped))
        context.setFillColor(Palette.color(color.hex(dark: dark)).cgColor)
        context.fillPath()
        context.setFillColor(Palette.color(AgentColor.eyesHex(dark: dark)).cgColor)
        for eye in eyes {
            context.addPath(CGPath(roundedRect: eyeRect(eye, in: rect, flipped: flipped), cornerWidth: eye.radius * s, cornerHeight: eye.radius * s, transform: nil))
            context.fillPath()
        }
    }

    /// The face as an image (menus, the Settings sidebar): eyes still.
    static func image(_ color: AgentColor, size: CGFloat, dark: Bool, eyes: Bool = true) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            draw(in: rect, color: color, eyes: eyes ? AgentAvatar.stillEyes(nil) : [], dark: dark, flipped: false)
            return true
        }
    }
}

extension AppModel {
    /// Lets you pick a new profile picture.
    func setAvatar(_ url: URL) {
        let type = url.pathExtension.lowercased() == "png" ? "image/png" : "image/jpeg"
        let path = url.path
        perform { try await $0.setAvatar(imageAt: path, contentType: type) }
    }

    func chooseAvatar(in window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        let pick = { [weak self] in
            if let url = panel.url { self?.setAvatar(url) }
        }
        if let window { panel.beginSheetModal(for: window) { if $0 == .OK { pick() } } } else if panel.runModal() == .OK { pick() }
    }
}

extension Notification.Name {
    /// userInfo: "toast" (`Toast`), none to take one away (`AppModel.say`).
    static let showToast = Notification.Name("WxShowToast")
    /// userInfo: "query" (String).
    static let searchFor = Notification.Name("WxSearchFor")
    /// Search was clicked in the sidebar: its field takes the keys.
    static let typeSearch = Notification.Name("WxTypeSearch")
    /// A search was just saved: its row in the sidebar is named in place.
    static let nameSavedSearch = Notification.Name("WxNameSavedSearch")
}

extension AppModel {
    /// Shows the small message over the list; nil takes away one that says something is under way, or where to-dos went.
    func say(_ toast: Toast?) {
        NotificationCenter.default.post(name: .showToast, object: windowModel, userInfo: toast.map { ["toast": $0] })
    }

    /// Says where to-dos just moved, unless that list is on the screen (it shows them).
    func sayMoved(_ ids: [String], to listID: String) {
        guard let list = list(listID), !pages.contains(where: { $0.selection == .list(listID) }) else { return }
        say(.moved(ids.map { Toast.Item(id: $0, title: task($0)?.title ?? "to-do") }, to: listID, named: list.displayName))
    }

    /// Shows the to-dos where they went: their list, with them selected.
    func follow(_ moved: Toast) {
        guard let listID = moved.listID, list(listID) != nil else { return }
        let ids = moved.items.map(\.id).filter { task($0)?.listID == listID }
        guard let first = ids.first else { return selection = .list(listID) }
        open(first, in: listID)
        if ids.count > 1 { selectedTaskIDs = ids }
    }
}

/// The small message at the bottom of the list (`Toast`): glass, as wide as its words. All of it is the
/// button when there's something to undo, or to-dos to follow to their new list.
final class ToastView: NSView {
    static let height: CGFloat = 28
    private(set) var toast: Toast?
    weak var target: ToastActions?
    private let glass = NSGlassEffectView()
    private let icon = NSImageView()
    private let spinner = NSProgressIndicator()
    let label = NSTextField(labelWithString: "")
    /// The widest the words get before they wrap; three lines at most.
    static let widest: CGFloat = 320
    /// As wide as the words are, wrapped into even lines when they need more than one; less where the list is narrower.
    private lazy var wordsWidth = label.widthAnchor.constraint(equalToConstant: 0)
    /// Around the words: a little more when they wrap, so the round corners don't crowd them.
    private lazy var over = label.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor)
    private lazy var before = icon.leadingAnchor.constraint(equalTo: content.leadingAnchor)
    private lazy var between = label.leadingAnchor.constraint(equalTo: icon.trailingAnchor)
    private lazy var after = content.trailingAnchor.constraint(equalTo: label.trailingAnchor)
    private let content = NSView()
    private var hideWork: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        glass.cornerRadius = Self.height / 2
        glass.translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        label.maximumNumberOfLines = 3
        label.lineBreakMode = .byWordWrapping
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        for view in [icon, spinner, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView = content
        addSubview(glass)
        wordsWidth.priority = .defaultHigh
        // No taller than it has to be.
        let low = content.heightAnchor.constraint(equalToConstant: Self.height)
        low.priority = .defaultLow
        NSLayoutConstraint.activate([
            wordsWidth, over, before, between, after, low,
            glass.topAnchor.constraint(equalTo: topAnchor), glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor), glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor), content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor), content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.height),
            label.centerYAnchor.constraint(equalTo: content.centerYAnchor), icon.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
            spinner.centerXAnchor.constraint(equalTo: icon.centerXAnchor), spinner.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            spinner.widthAnchor.constraint(equalToConstant: 16), spinner.heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ toast: Toast, palette: Palette) {
        self.toast = toast
        let lines = NSMutableParagraphStyle()
        lines.lineBreakMode = .byWordWrapping
        lines.lineSpacing = 1
        label.attributedStringValue = NSAttributedString(string: toast.words, attributes: [
            .font: palette.font(12, toast.isButton ? .semibold : .medium), .foregroundColor: palette.fgPrimary, .paragraphStyle: lines])
        wordsWidth.constant = evenWidth()
        fit(wordsWidth.constant)
        needsLayout = true
        icon.isHidden = toast.symbol == nil
        icon.image = toast.symbol.flatMap { NSImage.icon($0, side: 16) }
        icon.contentTintColor = toast.kind == .problem ? palette.fgDanger : toast.isButton ? palette.fgPrimary : palette.fgSecondary
        spinner.isHidden = toast.symbol != nil
        if toast.symbol == nil { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        setAccessibilityElement(true)
        setAccessibilityRole(toast.isButton ? .button : .staticText)
        setAccessibilityLabel(toast.undoes ? toast.words : toast.message)
        setAccessibilityValue(toast.undoes ? toast.message : nil)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: toast.message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        if isHidden {
            alphaValue = 0
            isHidden = false
            Motion.animate(Motion.quick) { self.animator().alphaValue = 1 }
            wantsLayer = true
            if !Motion.reduced, let layer {
                let rise = CABasicAnimation(keyPath: "transform.translation.y")
                rise.fromValue = -6
                rise.toValue = 0
                rise.duration = Motion.standard
                rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(rise, forKey: "rise")
            }
        } else {
            alphaValue = 1
        }
        hideWork?.cancel()
        guard let seconds = toast.seconds else { return }
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func wordsHeight(_ width: CGFloat) -> CGFloat {
        label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 0
    }

    /// The words' width on one line or, past `widest`, the narrowest that takes no more lines than `widest` does.
    private func evenWidth() -> CGFloat {
        let whole = ceil(label.cell?.cellSize.width ?? 0)
        guard whole > Self.widest else { return whole }
        let height = wordsHeight(Self.widest)
        var width = Self.widest
        while width > Self.widest / 2, wordsHeight(width - 4) <= height { width -= 4 }
        return width
    }

    private func fit(_ width: CGFloat) {
        label.preferredMaxLayoutWidth = width
        let wraps = width < ceil(label.cell?.cellSize.width ?? 0)
        over.constant = wraps ? 8 : 6
        before.constant = wraps ? 12 : 9
        between.constant = wraps ? 7 : 5
        after.constant = wraps ? 14 : 12
    }

    /// A narrow list gives the words less than they want: their height follows the width they got.
    override func layout() {
        super.layout()
        layoutSubtreeIfNeeded()
        guard label.frame.width > 0, abs(label.preferredMaxLayoutWidth - label.frame.width) > 0.5 else { return }
        fit(label.frame.width)
        super.layout()
    }

    func dismiss() {
        hideWork?.cancel()
        let gone = toast
        Motion.animate(Motion.quick) { self.animator().alphaValue = 0 } completion: {
            // Unless another came meanwhile.
            guard self.toast == gone, self.alphaValue == 0 else { return }
            self.isHidden = true
            self.toast = nil
        }
    }

    // MARK: A button

    override func hitTest(_ point: NSPoint) -> NSView? { toast?.isButton == true && frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { alphaValue = 0.7 }

    override func mouseUp(with event: NSEvent) {
        alphaValue = 1
        if bounds.contains(convert(event.locationInWindow, from: nil)) { _ = accessibilityPerformPress() }
    }

    override func accessibilityPerformPress() -> Bool {
        guard toast?.isButton == true else { return false }
        target?.toastClicked(self)
        return true
    }
}

@objc protocol ToastActions {
    func toastClicked(_ sender: Any?)
}

enum Hashtags {
    static let pattern = try! NSRegularExpression(pattern: "(?:^|\\s)(#[\\p{L}\\p{N}_-]+)")

    /// The #tags in a string, as ranges.
    static func ranges(in string: String) -> [NSRange] {
        pattern.matches(in: string, range: NSRange(location: 0, length: (string as NSString).length)).map { $0.range(at: 1) }
    }

    /// Colours #tags in a title (the theme's primary colour; links look like links).
    static func highlight(_ string: NSMutableAttributedString, color: NSColor = .controlAccentColor) {
        for r in ranges(in: string.string) { string.addAttribute(.foregroundColor, value: color, range: r) }
    }

    /// Where each #tag is drawn in a label, in the label's superview's coordinates.
    static func rects(in label: NSTextField) -> [(tag: String, rect: NSRect)] {
        let text = label.attributedStringValue
        guard text.length > 0 else { return [] }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: max(label.bounds.width, 1), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 2
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        let yOffset = (label.bounds.height - used.height) / 2
        return ranges(in: text.string).map { r in
            let glyphs = layout.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
            var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            rect.origin.y = label.isFlipped ? rect.origin.y + yOffset : label.bounds.height - rect.maxY - yOffset
            return ((text.string as NSString).substring(with: r), label.convert(rect, to: label.superview))
        }
    }
}
