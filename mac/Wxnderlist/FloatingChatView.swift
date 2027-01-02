import AppKit
import WxCore

/// A list's chat over its list: a button with the other people's faces beside the ⋯, which grows into a new message for a
/// few seconds, or into the chat. Where everything is comes from WxCore's `FloatingChat`; which of the three it is, from the
/// state (`Shown`). It lies over the whole list and takes only the clicks on what it draws. The list under it never moves.
final class FloatingChatView: NSView {
    /// What's drawn, from the store and the session.
    struct Shown: Equatable {
        struct Face: Equatable { var userID: String, idle: Bool?, name: String }
        var listID: String
        /// The other people: who's here first.
        var faces: [Face] = []
        var unread = 0
        var glance: ChatGlance?
        var open = false
        /// Nobody has written yet: the chat is only as tall as what it says.
        var bare = false
    }

    /// Where it may be in the list, from the top left.
    struct Place: Equatable {
        /// The button's right edge and its top.
        var right = 0.0, top = 0.0
        /// Where the list's name ends, and how far the rows are from the sides.
        var title = 0.0, side = 0.0
        /// The button, in a list with nobody else on it: where Share is.
        var share: NSRect?
    }

    let model: AppModel
    let chat: ListChatView
    /// The button, or the new message: what's clicked while the chat is closed.
    let button = Area()
    /// The button, growing: its faces, and what's on it. Over the chat.
    let shape = Through()
    /// The shape's colour, under the chat.
    let ground = Flipped()
    /// The chat, where it is when it's open, all along: the shape only uncovers it. (Moved with the shape, AppKit drew every
    /// message again in every frame.)
    let stage = Flipped(), uncovered = CALayer()
    let more = CardButton(), close = CardButton()
    /// The header: dragged, it pulls the chat out into a window of its own, or moves that.
    let grip = Grip()
    /// Over all of the card, for the system alone: part of the card can lie in the window's title bar, where a drag moves the
    /// window.
    let still = Still()
    /// In a window of its own: the list's name, and how far the window's buttons move the faces to the right and down.
    let name = NSTextField(labelWithString: "")
    let fillsWindow: Bool
    var lights = NSSize.zero { didSet { if lights != oldValue { apply() } } }
    /// Under the box: dragged, the chat gets taller or smaller.
    let handle = Handle()
    let count = Count(), newCount = Count()
    let words = NSTextField(labelWithString: "")
    /// The words come in from under the count as it grows, never past it.
    private let wordsRoom = Flipped()
    private let shade = Shade(), icon = NSImageView(), others = NSTextField(labelWithString: "")
    private(set) var faces: [String: Face] = [:]
    private(set) var shown: Shown?
    var place = Place() { didSet { if place != oldValue { placed() } } }
    /// A second click right after the one that opened the chat.
    var onDoubleClick: (() -> Void)?
    /// The pointer came to a new message, or left it.
    var onPoint: ((Bool) -> Void)?
    /// Pulled out by its header: the card on the screen, and the pointer.
    var onPullOut: ((NSRect, NSPoint) -> Void)?
    /// It's open and nothing moves (now its window can be made ready), or it isn't open any more.
    var onRest: ((Bool) -> Void)?

    /// How far the card is from its place, held by its header or springing back; and how far it has become a window (0 to 1).
    private(set) var pulledX = FloatingChat.Spring(0, FloatingChat.macPaces.opens), pulledY = FloatingChat.Spring(0, FloatingChat.macPaces.opens)
    private(set) var out = FloatingChat.Spring(0, FloatingChat.macPaces.opens)
    private var isHeld = false, leaves = false
    private(set) var open = FloatingChat.Spring(0, FloatingChat.macPaces.opens), preview = FloatingChat.Spring(0, FloatingChat.macPaces.preview)
    /// How wide the new message is, and how tall the chat.
    private var wide = FloatingChat.Spring(0, FloatingChat.macPaces.preview), tall = FloatingChat.Spring(0, FloatingChat.macPaces.opens)
    /// The new message's words, also while they go.
    private var said: ChatGlance?
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private let s = FloatingChat.mac

    /// `fillsWindow`: all of a window of its own, always open.
    init(model: AppModel, fillsWindow: Bool = false) {
        self.model = model
        self.fillsWindow = fillsWindow
        chat = ListChatView(model: model)
        super.init(frame: .zero)
        if fillsWindow { open.jump(to: 1); out.jump(to: 1) }
        wantsLayer = true
        for v in [ground, stage, shape] {
            v.wantsLayer = true
            v.layer?.masksToBounds = true
            v.layer?.cornerCurve = .continuous
        }
        uncovered.backgroundColor = .black
        uncovered.cornerCurve = .continuous
        stage.addSubview(chat)
        icon.image = NSImage.icon("bubble.left", side: s.icon)
        chat.isHidden = true
        chat.wantsLayer = true
        // (A window stays: there, Esc only leaves the box.)
        chat.onClose = { [weak self] in if let self { self.fillsWindow ? _ = window?.makeFirstResponder(nil) : closeChat() } }
        chat.controls = { [weak self] in self.map { [$0.more, $0.close].filter { !$0.isHidden && $0.alphaValue == 1 }.map(\.frame) } ?? [] }
        chat.onResize = { [weak self] in self?.measure() }
        words.lineBreakMode = .byTruncatingTail
        words.maximumNumberOfLines = 1
        for (b, name, label, action) in [(more, "ellipsis", String(localized: "Share"), #selector(share)), (close, "xmark", String(localized: "Close chat"), #selector(closeChat))] {
            b.image = NSImage.icon(name, label)
            b.imagePosition = .imageOnly
            b.isCircle = true
            b.border = .clear
            b.toolTip = label
            b.setAccessibilityLabel(label)
            b.target = self
            b.action = action
        }
        wordsRoom.wantsLayer = true
        wordsRoom.layer?.masksToBounds = true
        wordsRoom.addSubview(words)
        name.lineBreakMode = .byTruncatingTail
        name.maximumNumberOfLines = 1
        name.isHidden = !fillsWindow
        for v in [icon, count, wordsRoom, newCount, others, name, more, close] as [NSView] { shape.addSubview(v) }
        for v in [shade, ground, stage, grip, shape, handle, button, chat.mentionList, still] as [NSView] { addSubview(v) }
        still.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        NSLayoutConstraint.activate([
            chat.mentionList.leadingAnchor.constraint(equalTo: chat.well.leadingAnchor),
            chat.mentionList.trailingAnchor.constraint(lessThanOrEqualTo: chat.well.trailingAnchor),
        ])
        button.onClick = { [weak self] in self?.openChat() }
        button.onDoubleClick = { [weak self] in self?.onDoubleClick?() }
        button.onPoint = { [weak self] in self?.onPoint?($0); if $0 { self?.prepare() } }
        grip.movesWindow = fillsWindow
        grip.onScroll = { [weak self] in self?.chat.scroll.scrollWheel(with: $0) }
        grip.from = { [weak self] in self.map { ($0.pulledX.value, $0.pulledY.value) } ?? (0, 0) }
        grip.onPull = { [weak self] in self?.pull(x: $0, y: $1, caught: $2, pointer: $3) }
        grip.onLetGo = { [weak self] in self?.letGo() }
        handle.height = { [weak self] in Double(self?.shape.frame.height ?? 0) }
        handle.onDrag = { [weak self] in self?.setHeight($0) }
        handle.onReset = { [weak self] in self?.model.chatHeight = nil }
        observer = NotificationCenter.default.addObserver(forName: AppModel.chatHeightDidChange, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.measure() }
        }
        solid = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.redraw() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Reduce Transparency was turned on or off.
    func redraw() {
        guard let shown else { return }
        drawEnds(shown)
        chat.redraw()
    }

    private var observer: Any?, solid: Any?
    isolated deinit { solid.map(NSWorkspace.shared.notificationCenter.removeObserver); stopped?.isMovable = true; watch(false); link?.invalidate(); observer.map(NotificationCenter.default.removeObserver) }

    nonisolated override var isFlipped: Bool { true }

    // MARK: From the state

    func draw(_ now: Shown?, animated: Bool) {
        let sameList = now?.listID == shown?.listID
        shown = now
        isHidden = now == nil
        defer { holdWindow() }
        guard let now else {
            onRest?(false)
            button.isHidden = true
            chat.isHidden = true
            watch(false)
            settle()
            return
        }
        if let glance = now.glance, glance.words != nil { said = glance }
        drawFaces(now)
        drawEnds(now)
        let wasOpen = open.target == 1
        if !now.open { letGo(to: 0) }
        if !now.open || !sameList { onRest?(false) }
        open.target = now.open ? 1 : 0
        open.pace = now.open ? FloatingChat.macPaces.opens : FloatingChat.macPaces.closes
        if now.open {
            chat.isHidden = false
            fitWidth()
            chat.redraw()
        }
        let width = now.open ? nil : previewWidth(now)
        preview.target = width == nil ? 0 : 1
        if let width {
            wide.target = width
            if preview.value == 0 { wide.jump(to: width) }
        }
        measure()
        button.isHidden = now.open || now.faces.isEmpty
        button.label = now.faces.isEmpty ? "" : String(localized: "Chat with \(now.faces.map(\.name).formatted(.list(type: .and)))")
        let here = now.faces.filter { $0.idle != nil }.map { $0.idle == true ? String(localized: "\($0.name) is here (idle)") : String(localized: "\($0.name) is here") }
        button.said = ((now.unread > 0 ? [String(localized: "\(now.unread) unread")] : []) + (width.flatMap { _ in now.glance?.words }.map { [$0] } ?? []) + here).joined(separator: ", ")
        watch(now.open && !fillsWindow)
        go(animated: animated && sameList && !leaves, fades: sameList && wasOpen != now.open)
        if wasOpen != now.open { drawPointer() }
    }

    /// How wide the new message is; nil: nothing new, or no room for its words.
    private func previewWidth(_ now: Shown) -> Double? {
        guard let text = now.glance?.words, !now.faces.isEmpty else { return nil }
        let palette = model.palette, status = now.glance?.isStatus == true
        let line = NSMutableParagraphStyle()
        line.lineBreakMode = .byTruncatingTail
        words.attributedStringValue = NSAttributedString(string: text, attributes: [
            .paragraphStyle: line, .font: palette.font(13), .foregroundColor: status ? palette.fgSecondary : palette.fgPrimary])
        newCount.draw(FloatingChat.previewCount(now.glance?.unread ?? 0), palette: palette)
        // (A text field keeps 2 points either side of its text.)
        return FloatingChat.macPreviewWidth(words: ceil(words.attributedStringValue.size().width) + 4, count: newCount.wanted, room: place.right - place.title - 16)
    }

    private func drawFaces(_ now: Shown) {
        let shownFaces = Array(now.faces.prefix(FloatingChat.mostFaces)), writer = said?.userID
        var kept: [String: Face] = [:]
        for f in shownFaces {
            let face = faces[f.userID] ?? Face(model: model, userID: f.userID)
            face.idle = f.idle
            kept[f.userID] = face
        }
        if let writer, kept[writer] == nil { kept[writer] = faces[writer] ?? Face(model: model, userID: writer) }
        for (id, face) in faces where kept[id] !== face { face.removeFromSuperview() }
        faces = kept
        // Each over the one before it.
        for f in shownFaces { if let face = kept[f.userID] { shape.addSubview(face, positioned: .below, relativeTo: more) } }
        if let writer, let face = kept[writer], !shownFaces.contains(where: { $0.userID == writer }) { shape.addSubview(face, positioned: .below, relativeTo: more) }
        for (id, face) in kept {
            let live = id == now.glance?.userID ? now.glance?.liveUntil : nil
            face.avatar.agentTaskID = now.listID
            face.avatar.agentStatus = live == nil ? nil : .working
            face.avatar.agentLiveUntil = live
        }
        button.tips = now.faces.prefix(FloatingChat.mostFaces).enumerated().map { i, f in
            let at = FloatingChat.face(i, writes: false, open: 0, preview: 0, s)
            let tip = f.idle.map { $0 ? String(localized: "\(f.name) is here (idle)") : String(localized: "\(f.name) is here") } ?? f.name
            return (NSRect(x: at.x, y: at.y, width: at.size, height: at.size), tip)
        }
        let rest = now.faces.count - shownFaces.count
        others.attributedStringValue = NSAttributedString(string: rest > 0 ? "+\(rest)" : "", attributes: [.font: model.palette.font(12, .semibold), .foregroundColor: model.palette.fgSecondary])
        others.sizeToFit()
    }

    private func drawEnds(_ now: Shown) {
        let palette = model.palette
        icon.contentTintColor = palette.fgSecondary
        count.draw(FloatingChat.count(now.unread), palette: palette)
        for b in [more, close] { b.draw(palette.floating) }
        guard fillsWindow else { return }
        let words = model.list(now.listID)?.displayName ?? ""
        name.attributedStringValue = NSAttributedString(string: words, attributes: DetailLayout.attributes(palette.font(14, .semibold), line: 20, color: palette.floating.fgPrimary, wraps: false))
        name.toolTip = words
    }

    /// How wide the button is.
    private var buttonWidth: Double {
        guard let shown, !shown.faces.isEmpty else { return place.share.map { Double($0.width) } ?? s.button }
        let more = shown.faces.count > FloatingChat.mostFaces ? others.frame.width + 2 : 0
        return FloatingChat.buttonWidth(faces: min(shown.faces.count, FloatingChat.mostFaces), more: more, count: count.isHidden ? nil : count.digits, s).rounded(.up)
    }

    /// What the button takes beside the list's name.
    var room: CGFloat { shown?.faces.isEmpty == false ? buttonWidth : 0 }

    // MARK: Opening and closing

    private func openChat() { model.openItsChat() }

    /// The pointer is on the button: the chat's messages are made now, unseen, so it opens at once.
    func prepare() {
        guard let shown, !shown.open, chat.isHidden, window != nil else { return }
        chat.isHidden = false
        fitWidth()
        chat.prepare(shown.listID)
        apply()
        Deferred.after(1, DispatchWorkItem { [weak self] in if let self, open.value == 0, open.target == 0 { chat.isHidden = true } })
    }

    @objc private func closeChat() {
        model.chatOpen = false
    }

    /// The app's own sharing, over the chat.
    @objc private func share() { chat.share() }

    /// The click that closed a chat, by its number (a click's press and release have the same).
    private static var closedBy: Int?

    /// A click beside an open chat closes it: true if this one does, or did as it came in (`takes`).
    static func closes(_ model: AppModel, _ event: NSEvent?) -> Bool {
        if model.pages.contains(where: \.chatOpen) { model.closeChats(); return true }
        guard let event, [.leftMouseDown, .leftMouseUp, .leftMouseDragged].contains(event.type) else { return false }
        return event.eventNumber == closedBy
    }

    private var monitor: Any?
    private func watch(_ on: Bool) {
        guard on != (monitor != nil) else { return }
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        guard on else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.takes(event) == true } ? nil : event
        }
    }

    /// While the chat is open: Esc closes it wherever the keys go, and so does a click beside it, which then does what it
    /// does there. True: nothing else hears of it.
    func takes(_ event: NSEvent) -> Bool {
        guard shown?.open == true, let window, event.window === window, window.attachedSheet == nil else { return false }
        if event.type == .keyDown {
            guard event.keyCode == 53, !holdsFocus else { return false }
            closeChat()
            return true
        }
        let point = convert(event.locationInWindow, from: nil)
        if covers(point) { return false }
        Self.closedBy = event.eventNumber
        closeChat()
        return false
    }

    private func covers(_ point: NSPoint) -> Bool {
        shape.frame.contains(point) || !handle.isHidden && handle.frame.contains(point) || !chat.mentionList.isHidden && chat.mentionList.frame.contains(point)
    }

    /// The chat's box is being written in.
    private var holdsFocus: Bool {
        guard let first = window?.firstResponder as? NSView else { return false }
        return first.isDescendant(of: chat)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let at = superview.map { convert(point, from: $0) } ?? point
        guard !isHidden, covers(at), open.value > 0 || !button.isHidden else { return nil }
        // (Nothing of the list under it hears of a click on the card.)
        return super.hitTest(point) ?? shape
    }

    // MARK: Pulled out

    /// The header is this far from its place, with the pointer. (`pointer`: on the screen.)
    func pull(x: Double, y: Double, caught: Bool, pointer: NSPoint) {
        guard shown?.open == true, !fillsWindow, !leaves else { return }
        let to = FloatingChat.pull(x: x, y: y, caught: caught || isHeld)
        // (Only where it can be a window.)
        guard to != .still, onPullOut != nil else { return }
        isHeld = true
        pulledX.jump(to: x)
        pulledY.jump(to: y)
        chat.mentionList.hide()
        apply()
        guard to == .out, let window else { return }
        isHeld = false
        leaves = true
        onPullOut?(window.convertToScreen(convert(shape.frame, to: nil)), pointer)
        // (It closes at once: its window is there.)
        leaves = false
        if shown?.open == true { letGo() }
    }

    func letGo() {
        letGo(to: 0)
        go(animated: true, fades: false)
    }

    private func letGo(to end: Double) {
        isHeld = false
        (pulledX.target, pulledY.target) = (end, end)
    }

    /// A card that was just pulled out: × goes, and ⋯, the window's buttons and the name come. `card`: what it was.
    func arrive(from card: FloatingChatView) {
        out.jump(to: 0)
        out.target = 1
        layoutSubtreeIfNeeded()
        chat.takePictures(card.chat)
        chat.edges.waits = false
        apply()
        chat.take(card.chat.place)
    }

    /// The window's buttons, as much as they're there.
    var onLights: ((Double) -> Void)?

    /// After `arrive`, once the window shows.
    func settleIn() { go(animated: true, fades: false) }

    // MARK: Moving

    private func go(animated: Bool, fades: Bool) {
        let moves = animated && !Motion.reduced && Motion.animates(in: window)
        if !moves {
            if animated, Motion.reduced, fades, Motion.animates(in: window) { Motion.crossfade(self, duration: Motion.quick) }
            return settle()
        }
        apply()
        guard link == nil, !rests else { return }
        last = 0
        link = displayLink(target: Ticks(self), selector: #selector(Ticks.tick))
        link?.add(to: .main, forMode: .common)
    }

    private var rests: Bool { open.rests && preview.rests && wide.rests && tall.rests && pulledX.rests && pulledY.rests && out.rests }

    /// `seconds` later. (The checks step it themselves.)
    func move(_ seconds: Double) {
        open.move(seconds)
        preview.move(seconds)
        wide.move(seconds)
        tall.move(seconds)
        pulledX.move(seconds)
        pulledY.move(seconds)
        out.move(seconds)
        apply()
        if rests { settle() }
    }

    private func settle() {
        link?.invalidate()
        link = nil
        for spring in [\FloatingChatView.open, \.preview, \.wide, \.tall, \.pulledX, \.pulledY, \.out] as [ReferenceWritableKeyPath<FloatingChatView, FloatingChat.Spring>] {
            self[keyPath: spring].settle()
        }
        if open.value == 0 {
            if !chat.isHidden {
                // The keys go back to the list.
                if holdsFocus { window?.makeFirstResponder((window?.windowController as? MainWindowController)?.activeTasks.table) }
                chat.isHidden = true
            }
            chat.mentionList.hide()
        }
        apply()
        drawPointer()
        holdWindow()
        if shown?.open == true, !fillsWindow { onRest?(true) }
    }

    private final class Ticks: NSObject {
        weak var view: FloatingChatView?
        init(_ view: FloatingChatView) { self.view = view }
        @MainActor @objc func tick(_ link: CADisplayLink) {
            guard let view, view.window != nil else { return link.invalidate() }
            let time = view.last == 0 ? link.targetTimestamp - link.timestamp : link.targetTimestamp - view.last
            view.last = link.targetTimestamp
            view.move(time)
        }
    }

    // MARK: Where things are

    /// The list changed size, or its name did.
    private func placed() {
        guard let shown else { return }
        if shown.open { fitWidth() }
        if let width = shown.open ? nil : previewWidth(shown) { wide.jump(to: width); preview.target = 1 } else { preview.target = 0 }
        if link == nil { preview.settle() }
        measure(atOnce: true)
        apply()
    }

    private var drawnSize = NSSize.zero
    override func layout() {
        super.layout()
        guard bounds.size != drawnSize else { return }
        drawnSize = bounds.size
        placed()
    }

    private func card(_ tall: Double) -> FloatingChat.Box {
        // (A window has its own corners.)
        if fillsWindow { return .init(x: 0, y: 0, width: bounds.width, height: bounds.height, top: 0, bottom: 0) }
        return FloatingChat.macCard(width: bounds.width, height: bounds.height, side: place.side, button: (place.right, place.top), title: place.title, tall: tall)
    }

    /// The chat is laid out as wide as it will be from the start.
    private func fitWidth() {
        let width = card(tall.target).width
        if chat.frame.width != width { chat.frame.size.width = width }
    }

    /// How tall the chat wants to be now.
    private func measure(atOnce: Bool = false) {
        guard !fillsWindow, shown?.open == true, !chat.isHidden, chat.frame.width > 0 else { return }
        let wanted = FloatingChat.macTall(content: Double(chat.wantedHeight.rounded(.up)), bare: shown?.bare == true, set: model.chatHeight)
        guard wanted != tall.target || tall.value == 0 || atOnce else { return }
        // (From where it is: it can be less tall than it would be with more room.)
        tall.value = card(tall.value).height
        tall.target = wanted
        // (Dragged, it's where the pointer is.)
        if tall.value == 0 || open.value < 0.3 || atOnce || handle.isHeld || !Motion.animates(in: window) || Motion.reduced { tall.settle(); return apply() }
        go(animated: true, fades: false)
    }

    /// Draws it where the springs are.
    private func apply() {
        guard let shown, bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let o = open.value, v = preview.value, parts = FloatingChat.parts(open: o, preview: v, previewFloats: false)
        let small = buttonWidth, alone = shown.faces.isEmpty
        var from = FloatingChat.Box(x: place.right - small, y: place.top, width: small, height: s.button, top: s.button / 2, bottom: s.button / 2)
        if alone, let share = place.share { from = .init(x: share.minX, y: share.minY, width: share.width, height: share.height, top: share.height / 2, bottom: share.height / 2) }
        let said = FloatingChat.Box(x: place.right - wide.value, y: place.top, width: wide.value, height: s.preview, top: s.preview / 2, bottom: s.preview / 2)
        var card = card(tall.value)
        card.x += pulledX.value
        card.y += pulledY.value
        let box = FloatingChat.shape(button: from, preview: said, card: card, open: o, preview: v)
        // (On whole pixels: between them, AppKit draws everything in it again each time it moves.)
        let scale = window?.backingScaleFactor ?? 2
        func whole(_ v: Double) -> Double { (v * scale).rounded() / scale }
        let left = whole(box.x), right = whole(box.maxX)
        let rect = NSRect(x: left, y: whole(box.y), width: right - left, height: whole(box.height))
        alphaValue = alone ? FloatingChat.step(0, 0.25, o) : 1

        let palette = model.palette, lifted = palette.floating, strength = FloatingShadow.opacity(dark: palette.dark)
        let ground = parts.lift <= 0 ? palette.bgRaised : parts.lift >= 1 ? lifted.bgRaised : palette.bgRaised.blended(withFraction: parts.lift, of: lifted.bgRaised) ?? lifted.bgRaised
        let shadow = palette.dark ? NSColor.black : Palette.color(FloatingShadow.color)
        shape.frame = rect
        shape.layer?.cornerRadius = box.top
        self.ground.frame = rect
        self.ground.layer?.cornerRadius = box.top
        self.ground.layer?.backgroundColor = ground.cgColor
        shade.frame = bounds
        shade.draw(rect, radius: box.top, color: shadow, lift: fillsWindow ? 0 : parts.lift, strength: strength)
        button.frame = rect
        // (Not on the way back to it.)
        button.hasHand = !shown.open && o == 0

        stage.frame = NSRect(x: whole(card.x), y: whole(card.y), width: card.width, height: card.height)
        if chat.frame != stage.bounds { chat.frame = stage.bounds }
        stage.layer?.cornerRadius = card.top
        stage.layer?.mask = o == 1 ? nil : uncovered
        uncovered.frame = rect.offsetBy(dx: -stage.frame.minX, dy: -stage.frame.minY)
        uncovered.cornerRadius = box.top
        stage.layer?.sublayerTransform = CATransform3DMakeTranslation(0, parts.chatY, 0)
        chat.alphaValue = parts.chat
        let controls = Self.controls(box.width), gone = out.value
        let aside = lights.width * gone, down = lights.height * gone
        close.frame = controls[0]
        close.alphaValue = parts.controls * max(0, 1 - gone)
        // (⋯ takes the place of the ×.)
        more.frame = controls[1].offsetBy(dx: whole((controls[0].minX - controls[1].minX) * gone), dy: whole(down))
        more.alphaValue = parts.controls
        for b in [close, more] {
            b.isHidden = b.alphaValue == 0
            b.hasHand = shown.open && !b.isHidden
        }
        onLights?(FloatingChat.step(0.4, 1, gone))
        grip.frame = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(s.header, rect.height))
        grip.isHidden = !shown.open
        still.frame = rect
        still.isHidden = !shown.open

        // The gap under the box, and a little outside the card. (An empty chat is as tall as what it says.)
        handle.frame = NSRect(x: rect.minX, y: rect.maxY - s.inside, width: rect.width, height: s.inside + Handle.outside)
        handle.isHidden = fillsWindow || !shown.open || shown.bare || parts.controls == 0

        let writer = self.said?.userID, order = shown.faces.prefix(FloatingChat.mostFaces).map(\.userID)
        for (id, face) in faces {
            let i = order.firstIndex(of: id)
            var at = FloatingChat.face(i ?? 0, writes: id == writer, extra: i == nil, open: o, preview: v, s)
            at.x += aside
            at.y += down
            face.place(at)
        }
        // Each is cut by the next one over it. (The writer, if it isn't one of them, is over them all.)
        let stacked = (order + [writer].compactMap { id in order.contains(where: { $0 == id }) ? nil : id }).compactMap { faces[$0] }
        for (i, face) in stacked.enumerated() { face.cut(by: stacked[(i + 1)...].first { $0.alphaValue > 0 }) }
        let end = FloatingChat.face(max(0, order.count - 1), writes: false, open: o, preview: v, s)
        others.frame = NSRect(x: end.x + aside + end.size + 1, y: end.y + down + (end.size - others.frame.height) / 2, width: others.frame.width, height: others.frame.height)
        others.alphaValue = 1 - FloatingChat.step(0.1, 0.75, v)
        if fillsWindow {
            let after = order.isEmpty ? aside + s.inside : (others.stringValue.isEmpty ? end.x + aside + end.size : others.frame.maxX) + 12, high = name.intrinsicContentSize.height
            name.frame = NSRect(x: after, y: ((s.header - high) / 2 + down).rounded(), width: max(0, more.frame.minX - 12 - after), height: high)
            name.alphaValue = FloatingChat.step(0.5, 1, gone)
            if !out.rests { chat.placeBehind() }
        }

        icon.frame = NSRect(x: box.width - s.afterIcon - s.icon, y: (s.button - s.icon) / 2, width: s.icon, height: s.icon)
        icon.alphaValue = count.isHidden && !alone ? parts.icon : 0
        count.frame = NSRect(x: box.width - s.afterIcon + (s.count - s.icon) / 2 - count.wanted, y: (s.button - s.count) / 2, width: count.wanted, height: s.count)
        count.alphaValue = parts.icon
        let first = s.previewInset + s.previewFace + 8 - 2, counted = newCount.isHidden ? 13.0 : 8 + newCount.wanted + 4
        wordsRoom.frame = NSRect(x: first, y: 0, width: max(0, min(wide.target, box.width) - first - counted + 2), height: s.preview)
        words.frame = NSRect(x: 0, y: ((s.preview - words.intrinsicContentSize.height) / 2).rounded(), width: max(0, wide.target - first - counted + 2), height: words.intrinsicContentSize.height)
        wordsRoom.alphaValue = parts.words
        wordsRoom.isHidden = parts.words == 0
        newCount.frame = NSRect(x: box.width - 4 - newCount.wanted, y: (s.preview - s.previewCount) / 2, width: newCount.wanted, height: s.previewCount)
        newCount.alphaValue = parts.words
        placeMentions(card)
    }

    // MARK: The window under it

    /// The window that doesn't move now. (The system takes a drag in a title bar before the app hears of the click, so this is
    /// decided before: while the pointer is on the open card.)
    private weak var stopped: NSWindow?
    /// Where the pointer is in the window, for the checks to say.
    lazy var pointer: () -> NSPoint? = { [weak self] in self?.window?.mouseLocationOutsideOfEventStream }

    private func holdWindow() {
        let on = !fillsWindow && shown?.open == true && !isHiddenOrHasHiddenAncestor && (isHeld || pointer().map { shape.frame.contains(convert($0, from: nil)) } == true)
        let wanted = on ? window : nil
        guard wanted !== stopped else { return }
        stopped?.isMovable = true
        wanted?.isMovable = false
        stopped = wanted
    }

    override func mouseEntered(with event: NSEvent) { holdWindow() }
    override func mouseExited(with event: NSEvent) { holdWindow() }
    override func viewDidHide() { super.viewDidHide(); holdWindow() }
    override func viewDidUnhide() { super.viewDidUnhide(); holdWindow() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow !== stopped { stopped?.isMovable = true; stopped = nil }
    }

    // MARK: The pointer

    /// Whether the pointer is a hand there: on the button, and on ⋯ and × while the chat is open.
    func hasHand(at point: NSPoint) -> Bool {
        let hit = hitTest(superview.map { convert(point, to: $0) } ?? point)
        return (hit as? CardButton)?.hasHand ?? (hit as? Area)?.hasHand ?? false
    }

    /// Something else came under a pointer that hasn't moved. (The system looks again only once it does.)
    private func drawPointer() {
        guard let window, window.isKeyWindow, NSApp.isActive, !isHidden else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if hasHand(at: point) {
            NSCursor.pointingHand.set()
        } else if shape.frame.contains(point), NSCursor.current == .pointingHand {
            NSCursor.arrow.set()
        }
    }

    // MARK: How tall you want it

    private func setHeight(_ height: Double) {
        model.chatHeight = FloatingChat.macSet(height, most: card(.greatestFiniteMagnitude).height)
    }

    private var mentionsAt: NSLayoutConstraint?
    private var mentionsUnder: Bool?
    /// The names offered: over the box, or under it where the card is too low for them.
    private func placeMentions(_ card: FloatingChat.Box) {
        let under = card.height < 300
        guard under != mentionsUnder else { return }
        mentionsUnder = under
        mentionsAt?.isActive = false
        mentionsAt = under ? chat.mentionList.topAnchor.constraint(equalTo: chat.well.bottomAnchor, constant: 6) : chat.mentionList.bottomAnchor.constraint(equalTo: chat.well.topAnchor, constant: -6)
        mentionsAt?.isActive = true
    }

    /// Which faces show, from left to right, and where, for the checks.
    var facesShown: [(id: String, frame: NSRect)] { faces.filter { $0.value.alphaValue > 0 }.map { ($0.key, $0.value.at) }.sorted { $0.1.minX < $1.1.minX } }
}

extension FloatingChatView {
    /// What's in it is placed from the top left. A click on nothing in it stays here.
    final class Flipped: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        nonisolated override var isFlipped: Bool { true }
        override func mouseDown(with event: NSEvent) {}
    }

    /// ⋯ and ×: round, in the colours of a to-do's When and Who while nothing is set (ChipButton). Pointed at, only the
    /// pointer changes.
    final class CardButton: GlassButton {
        private var pressed = NSColor.clear
        var hasHand = false { didSet { if hasHand != oldValue { window?.invalidateCursorRects(for: self) } } }
        override var ground: NSColor { cell?.isHighlighted == true ? pressed : glass }

        func draw(_ palette: Palette) {
            pressed = palette.surface(\.fillBase)
            let surface = palette.surface(\.fillOver)
            if glass != surface { glass = surface }
            let dots = palette.ink(\.pills, on: \.fillOver, least: 4.5)
            if ink != dots { ink = dots }
        }

        override func resetCursorRects() { if hasHand { addCursorRect(bounds, cursor: .pointingHand) } }
    }

    /// The card's bottom edge, under the chat's box: dragged, the chat is as tall as you want it. The cursor says so. A
    /// double-click: as tall as its messages again.
    final class Handle: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        static let outside = 4.0
        /// How tall the card is now.
        var height: () -> Double = { 0 }
        var onDrag: ((Double) -> Void)?, onReset: (() -> Void)?
        private(set) var isHeld = false
        private var from: (y: Double, height: Double)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            setAccessibilityElement(true)
            setAccessibilityRole(.slider)
            setAccessibilityOrientation(.vertical)
            setAccessibilityLabel(String(localized: "Chat height"))
            setAccessibilityIdentifier("chat-height")
        }

        required init?(coder: NSCoder) { fatalError() }

        nonisolated override var isFlipped: Bool { true }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .rowResize) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { from = nil; onReset?(); return }
            from = (event.locationInWindow.y, height())
            isHeld = true
        }

        override func mouseDragged(with event: NSEvent) {
            // (A window's y goes up.)
            guard let from else { return }
            onDrag?(from.height + from.y - event.locationInWindow.y)
        }

        override func mouseUp(with event: NSEvent) { from = nil; isHeld = false }
        override func viewDidHide() { super.viewDidHide(); (from, isHeld) = (nil, false) }

        override func accessibilityValue() -> Any? { Int(height()) }
        override func accessibilityPerformIncrement() -> Bool { onDrag?(height() + 40); return true }
        override func accessibilityPerformDecrement() -> Bool { onDrag?(height() - 40); return true }
    }

    /// The open chat's header, under what's on it: nothing of the messages there is clicked.
    final class Grip: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        var movesWindow = false
        /// How far the card is from its place now.
        var from: () -> (x: Double, y: Double) = { (0, 0) }
        /// It's this far with the pointer, caught on its way or not; where the pointer is on the screen.
        var onPull: ((Double, Double, Bool, NSPoint) -> Void)?
        var onLetGo: (() -> Void)?, onScroll: ((NSEvent) -> Void)?
        private var start: (pointer: NSPoint, x: Double, y: Double)?

        nonisolated override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
        override func scrollWheel(with event: NSEvent) { onScroll?(event) }

        override func mouseDown(with event: NSEvent) {
            guard movesWindow else {
                let at = from()
                start = (event.locationInWindow, at.x, at.y)
                if at != (0, 0) { mouseDragged(with: event) }
                return
            }
            // As a title bar: a drag moves it, a double-click does what System Settings says.
            guard event.clickCount == 2 else { window?.performDrag(with: event); return }
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "None"?: break
            case "Minimize"?: window?.performMiniaturize(nil)
            default: window?.performZoom(nil)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, let window else { return }
            // (A window's y goes up.)
            let at = event.locationInWindow
            onPull?(start.x + at.x - start.pointer.x, start.y + start.pointer.y - at.y, start.x != 0 || start.y != 0, window.convertPoint(toScreen: at))
        }

        override func mouseUp(with event: NSEvent) {
            if start != nil { onLetGo?() }
            start = nil
        }
    }

    /// Where ⋯ and × are in a card this wide.
    static func controls(_ width: CGFloat) -> [NSRect] { (0..<2).map { NSRect(x: width - 10 - 28 - CGFloat($0) * (28 + 8), y: 10, width: 28, height: 28) } }

    /// A click goes through it, and no drag on what's under it moves the window.
    final class Still: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// What isn't on something in it is for what's under it.
    final class Through: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        nonisolated override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point).flatMap { $0 === self ? nil : $0 } }
        override func mouseDown(with event: NSEvent) {}
    }

    /// The button: what a click, the pointer and VoiceOver find.
    final class Area: NSView, NSViewToolTipOwner {
        var onClick: (() -> Void)?, onDoubleClick: (() -> Void)?, onPoint: ((Bool) -> Void)?
        var label = "" { didSet { if label != oldValue { setAccessibilityLabel(label); tip() } } }
        var said = "" { didSet { setAccessibilityValue(said.isEmpty ? nil : said) } }
        /// Who each face is.
        var tips: [(NSRect, String)] = [] { didSet { if !tips.elementsEqual(oldValue, by: ==) { tip() } } }
        private var secondClick: Any?

        override init(frame: NSRect) {
            super.init(frame: frame)
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityIdentifier("list-people")
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        }

        required init?(coder: NSCoder) { fatalError() }

        isolated deinit { stopWatching() }

        nonisolated override var isFlipped: Bool { true }

        private func tip() {
            removeAllToolTips()
            // (A tooltip doesn't keep its owner: the button is the owner, and keeps the words.)
            toolTips = [:]
            for (rect, words) in tips { toolTips[addToolTip(rect, owner: self, userData: nil)] = words }
            let end = tips.map(\.0.maxX).max() ?? 0
            toolTips[addToolTip(NSRect(x: end, y: 0, width: 400, height: 32), owner: self, userData: nil)] = label
        }
        private(set) var toolTips: [NSView.ToolTipTag: String] = [:]

        func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String { toolTips[tag] ?? "" }

        /// A click counts at once. The chat grows from under the pointer, so the second click of a double-click lands on
        /// something else: it's caught wherever it lands.
        func clicked() {
            onClick?()
            guard onDoubleClick != nil else { return }
            stopWatching()
            secondClick = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated { self?.takes(event) == true } ? nil : event
            }
            clicks += 1
            Deferred.after(NSEvent.doubleClickInterval, DispatchWorkItem { [weak self, watching = clicks] in
                if self?.clicks == watching { self?.stopWatching() }
            })
        }
        private var clicks = 0

        /// The next click in the app after one here: whether it was the double-click's second.
        func takes(_ click: NSEvent) -> Bool {
            stopWatching()
            guard click.clickCount == 2, click.window === window else { return false }
            onDoubleClick?()
            return true
        }

        private func stopWatching() {
            secondClick.map(NSEvent.removeMonitor)
            secondClick = nil
        }

        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { clicked() } }
        override func mouseEntered(with event: NSEvent) { onPoint?(true) }
        override func mouseExited(with event: NSEvent) { onPoint?(false) }
        var hasHand = true { didSet { if hasHand != oldValue { window?.invalidateCursorRects(for: self) } } }
        override func resetCursorRects() { if hasHand { addCursorRect(bounds, cursor: .pointingHand) } }
        override func accessibilityPerformPress() -> Bool { onClick?(); return onClick != nil }
    }

    /// A person's picture on a rim of the shape's colour, so each is cut out of the one before it. Someone who's here has a
    /// ring in the rim: green, or yellow while idle.
    final class Face: NSView {
        let avatar: AvatarView
        var idle: Bool? { didSet { if idle != oldValue { needsDisplay = true } } }
        /// The picture's own frame in the shape.
        private(set) var at = NSRect.zero
        private static let room: CGFloat = 6

        init(model: AppModel, userID: String) {
            avatar = AvatarView(model: model, size: 20)
            super.init(frame: .zero)
            // (Sized here, by frames.)
            avatar.removeConstraints(avatar.constraints)
            avatar.translatesAutoresizingMaskIntoConstraints = true
            avatar.userID = userID
            wantsLayer = true
            addSubview(avatar)
            setAccessibilityElement(false)
            avatar.setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { fatalError() }

        nonisolated override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func place(_ face: FloatingChat.Face) {
            let to = NSRect(x: face.x, y: face.y, width: face.size, height: face.size)
            alphaValue = face.opacity
            guard to != at else { return }
            if to.size != at.size {
                avatar.initialsSize = face.size * AvatarStack.header.initialsScale
                avatar.needsDisplay = true
                needsDisplay = true
            }
            at = to
            frame = to.insetBy(dx: -Self.room, dy: -Self.room)
            avatar.frame = NSRect(x: Self.room, y: Self.room, width: to.width, height: to.height)
        }

        private var gap: CGFloat { 1.4 * at.width / 28 }

        /// All of it with the gap around it, in the shape: what it cuts out of the face under it.
        private var outline: CGPath {
            if avatar.user?.isAgent == true {
                let shape = AgentFaceDrawing.hexagon(in: at, flipped: true)
                return shape.union(shape.copy(strokingWithWidth: 2 * gap, lineCap: .round, lineJoin: .round, miterLimit: 1))
            }
            let out = idle == nil ? gap : 3.2 * gap
            return CGPath(ellipseIn: at.insetBy(dx: -out, dy: -out), transform: nil)
        }

        private let rest = CAShapeLayer(), faded = CAShapeLayer()

        /// Cuts the face over it out of this one, gap and all, as far as that one shows: what's under both shows between them.
        func cut(by over: Face?) {
            guard let over, over.alphaValue > 0, over.at.insetBy(dx: -Self.room, dy: -Self.room).intersects(frame) else {
                if layer?.mask != nil { layer?.mask = nil }
                return
            }
            var here = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
            guard let hole = over.outline.copy(using: &here) else { return }
            let all = CGMutablePath()
            all.addRect(bounds)
            all.addPath(hole)
            rest.fillRule = .evenOdd
            rest.path = all
            faded.path = hole
            faded.opacity = Float(1 - over.alphaValue)
            for l in [rest, faded] { l.frame = bounds }
            guard layer?.mask == nil else { return }
            let mask = CALayer()
            mask.addSublayer(rest)
            mask.addSublayer(faded)
            layer?.mask = mask
        }

        /// Whether the one over it is cut out of it, for the checks.
        var isCut: Bool { layer?.mask != nil }

        override func draw(_ dirtyRect: NSRect) {
            guard avatar.user?.isAgent != true, let idle else { return }
            let ring = NSBezierPath(ovalIn: avatar.frame.insetBy(dx: -1.6 * gap, dy: -1.6 * gap))
            ring.lineWidth = 1.2 * gap
            (idle ? PresenceRing.idle : PresenceRing.active).setStroke()
            ring.stroke()
        }
    }

    /// How many messages you haven't read, as the count in a to-do's newest comment.
    final class Count: NSView {
        let label = NSTextField(labelWithString: "")
        /// How wide its digits are, and all of it (0: there's none).
        private(set) var digits = 0.0, wanted = 0.0

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            label.alignment = .center
            addSubview(label)
            setAccessibilityElement(false)
            label.setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { fatalError() }

        func draw(_ count: String?, palette: Palette) {
            isHidden = count == nil
            let line = NSMutableParagraphStyle()
            line.alignment = .center
            label.attributedStringValue = NSAttributedString(string: count ?? "", attributes: [.paragraphStyle: line,
                .font: palette.font(FloatingChat.mac.countText, .bold), .foregroundColor: palette.buttons])
            digits = Double(ceil(label.attributedStringValue.size().width))
            wanted = count == nil ? 0 : FloatingChat.countWidth(digits, FloatingChat.mac)
            layer?.backgroundColor = palette.bgBase.cgColor
            needsLayout = true
        }

        override func layout() {
            super.layout()
            layer?.cornerRadius = bounds.height / 2
            let size = label.intrinsicContentSize
            label.frame = NSRect(x: 0, y: ((bounds.height - size.height) / 2).rounded(), width: bounds.width, height: size.height)
        }
    }

    /// The card's shadow (WxCore's `FloatingShadow`): a wide one and a close one.
    final class Shade: NSView {
        private let wide = CALayer(), near = CALayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for l in [wide, near] { layer?.addSublayer(l) }
        }

        required init?(coder: NSCoder) { fatalError() }

        nonisolated override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func draw(_ rect: NSRect, radius: Double, color: NSColor, lift: Double, strength: (wide: Double, close: Double)) {
            isHidden = lift <= 0
            guard lift > 0 else { return }
            func round(_ r: NSRect, _ radius: Double) -> CGPath {
                let corner = min(max(0, radius), r.width / 2, r.height / 2)
                return CGPath(roundedRect: r, cornerWidth: corner, cornerHeight: corner, transform: nil)
            }
            for (l, y, blur, spread, alpha) in [(wide, FloatingShadow.wide.y, FloatingShadow.wide.blur, FloatingShadow.wide.spread, strength.wide), (near, FloatingShadow.close.y, FloatingShadow.close.blur, 0, strength.close)] {
                l.frame = bounds
                let inset = min(-spread, rect.width / 2 - 1, rect.height / 2 - 1)
                l.shadowPath = round(rect.insetBy(dx: inset, dy: inset), radius - inset)
                l.shadowColor = color.cgColor
                l.shadowRadius = blur / 2
                l.shadowOffset = CGSize(width: 0, height: y)
                l.shadowOpacity = Float(alpha * lift)
            }
        }
    }
}
