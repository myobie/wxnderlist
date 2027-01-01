import AppKit
import WxCore

/// One bubble of a chat, across its width: yours on the right, anyone else's on the left with a face
/// for its run. Where its parts are is WxCore's `ChatBubbles`; what's in it is a subclass's.
class ChatBubbleView: NSView {
    let avatar: AvatarView
    let isMine: Bool
    /// The bubble itself: the view is as wide as the chat.
    let bubble = NSLayoutGuide()
    /// Told as the pointer comes to the bubble or its face, and goes.
    var onPoint: ((Bool) -> Void)?

    var fill: NSColor = .clear { didSet { needsDisplay = true } }
    /// The card's colour, around a face that's over the bubble.
    var ground: NSColor = .clear { didSet { needsDisplay = true } }
    var corners = ChatBubbles.corners(width: 0, above: nil, below: nil, ChatBubbles.mac) { didSet { if corners != oldValue { needsDisplay = true; ring?.needsDisplay = true } } }
    private(set) var face = ChatBubbles.face
    private var place: ChatBubbles.Place?
    /// What shows below it while its run is pointed at (nil: nothing does).
    private(set) var who: NSTextField?

    /// Around the bubble while its message is being changed.
    private(set) var ring: ChatBubbleRing?

    private var bubbleWidth: NSLayoutConstraint!
    private var bubbleSide: NSLayoutConstraint!
    private var faceY: [NSLayoutConstraint] = []
    private var pointing: NSTrackingArea?

    init(model: AppModel, isMine: Bool) {
        self.isMine = isMine
        avatar = AvatarView(model: model, size: ChatBubbles.mac.faceSize)
        super.init(frame: .zero)
        addLayoutGuide(bubble)
        // Unclipped, a view is drawn again for every strip a scroll shows, however far from it: with a long
        // chat that's every face and every message, each frame.
        avatar.clipsToBounds = true
        addSubview(avatar)
        bubbleWidth = bubble.widthAnchor.constraint(equalToConstant: 0)
        bubbleSide = isMine ? bubble.trailingAnchor.constraint(equalTo: trailingAnchor) : bubble.leadingAnchor.constraint(equalTo: leadingAnchor, constant: face.indent(ChatBubbles.mac))
        NSLayoutConstraint.activate([
            bubbleWidth, bubbleSide,
            bubble.topAnchor.constraint(equalTo: topAnchor),
            bubble.bottomAnchor.constraint(equalTo: bottomAnchor),
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    // MARK: What a subclass has in it

    /// How wide the bubble is for what's in it, `most` at most, with its contents laid out for that.
    func fit(_ most: CGFloat) -> CGFloat { 0 }

    // MARK: Drawing

    /// Its place in its run, and where the run's face is.
    func place(_ place: ChatBubbles.Place, face: ChatBubbles.Face) {
        guard place != self.place || face != self.face else { return }
        self.place = place
        self.face = face
        if !isMine { bubbleSide.constant = face.indent(ChatBubbles.mac) }
        avatar.isHidden = isMine || !face.isOn(place)
        NSLayoutConstraint.deactivate(faceY)
        faceY = [face == .beside ? avatar.bottomAnchor.constraint(equalTo: bottomAnchor)
            : avatar.centerYAnchor.constraint(equalTo: topAnchor, constant: ChatBubbles.mac.padY + DetailLayout.commentLine / 2)]
        NSLayoutConstraint.activate(faceY)
        needsDisplay = true
    }

    func setWidth(_ width: CGFloat) {
        guard bubbleWidth.constant != width else { return }
        bubbleWidth.constant = width
        needsDisplay = true
    }

    /// A ring around the bubble in this colour; nil: none.
    func showRing(_ color: NSColor?) {
        guard let color else { ring?.removeFromSuperview(); ring = nil; return }
        let view = ring ?? ChatBubbleRing(self)
        view.color = color
        guard ring == nil else { return }
        ring = view
        let out = ChatBubbleRing.width
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: -out),
            view.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: out),
            view.topAnchor.constraint(equalTo: bubble.topAnchor, constant: -out),
            view.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: out),
        ])
    }

    /// Who and when, in the gap below: it's outside the view, so nothing moves.
    /// Whether it says something else now.
    @discardableResult func showWho(_ words: String?, palette: Palette) -> Bool {
        guard let words else { defer { who?.removeFromSuperview(); who = nil }; return who != nil }
        let label = who ?? NSTextField(labelWithString: ""), before = who?.attributedStringValue
        label.attributedStringValue = NSAttributedString(string: words, attributes: DetailLayout.attributes(
            palette.font(DetailLayout.commentMetaSize), line: DetailLayout.commentMetaLine, color: palette.fgSecondary, wraps: false))
        guard who == nil else { return before != label.attributedStringValue }
        who = label
        label.setAccessibilityElement(false)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: bottomAnchor, constant: 1),
            isMine ? label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -4) : label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 4),
            isMine ? label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor) : label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        // (It can't clip: who wrote it goes under it, outside.)
        guard dirtyRect.intersects(bounds) else { return }
        fill.setFill()
        Self.path(bubble.frame, corners: corners, nearLeft: !isMine).fill()
        guard !avatar.isHidden, face.ring > 0 else { return }
        ground.setFill()
        ground.setStroke()
        let shape = avatar.user?.isAgent == true ? NSBezierPath(cgPath: AgentFaceDrawing.hexagon(in: avatar.frame, flipped: true)) : NSBezierPath(ovalIn: avatar.frame)
        shape.lineWidth = 2 * face.ring
        shape.lineJoinStyle = .round
        shape.fill()
        shape.stroke()
    }

    /// A rectangle (y down) with a radius for each corner.
    static func path(_ rect: NSRect, corners c: ChatBubbles.Corners, nearLeft: Bool) -> NSBezierPath {
        let (topLeft, bottomLeft) = nearLeft ? (c.nearTop, c.nearBottom) : (c.farTop, c.farBottom)
        let (topRight, bottomRight) = nearLeft ? (c.farTop, c.farBottom) : (c.nearTop, c.nearBottom)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: rect.minX + topLeft, y: rect.minY))
        for (corner, next, radius) in [
            (NSPoint(x: rect.maxX, y: rect.minY), NSPoint(x: rect.maxX, y: rect.maxY), topRight),
            (NSPoint(x: rect.maxX, y: rect.maxY), NSPoint(x: rect.minX, y: rect.maxY), bottomRight),
            (NSPoint(x: rect.minX, y: rect.maxY), NSPoint(x: rect.minX, y: rect.minY), bottomLeft),
            (NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: rect.maxX, y: rect.minY), topLeft),
        ] { path.appendArc(from: corner, to: next, radius: radius) }
        path.close()
        return path
    }

    // MARK: The pointer

    override func layout() {
        super.layout()
        updateTrackingAreas()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let rect = avatar.isHidden ? bubble.frame : bubble.frame.union(avatar.frame)
        guard pointing?.rect != rect else { return }
        if let pointing { removeTrackingArea(pointing) }
        let area = NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self)
        addTrackingArea(area)
        pointing = area
    }

    override func mouseEntered(with event: NSEvent) { onPoint?(true) }
    override func mouseExited(with event: NSEvent) { onPoint?(false) }
}

/// Outside the bubble's shape, following its corners. (A view of its own: a bubble goes up to its view's edges.)
final class ChatBubbleRing: NSView {
    static let width: CGFloat = 1.5
    var color: NSColor = .clear { didSet { needsDisplay = true } }
    private weak var bubble: ChatBubbleView?

    init(_ bubble: ChatBubbleView) {
        self.bubble = bubble
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let bubble else { return }
        let half = Self.width / 2, c = bubble.corners
        let corners = ChatBubbles.Corners(nearTop: c.nearTop + half, nearBottom: c.nearBottom + half, farTop: c.farTop + half, farBottom: c.farBottom + half)
        let path = ChatBubbleView.path(bounds.insetBy(dx: half, dy: half), corners: corners, nearLeft: !bubble.isMine)
        path.lineWidth = Self.width
        color.setStroke()
        path.stroke()
    }
}

/// A message: its text as a comment's (links, selecting, a menu on a right-click).
final class ChatMessageView: ChatBubbleView, CommentMenuOwner {
    let text = CommentTextField(wrappingLabelWithString: "")
    /// Said by VoiceOver: who and when, as of now.
    var spoken: () -> String = { "" }
    /// What its menu has after Copy Text, as of now.
    var menuItems: () -> [NSMenuItem] = { [] }
    private var textWidth: NSLayoutConstraint!
    private var fitted: (most: CGFloat, width: CGFloat)?

    /// A text field draws its text this far in, on each side.
    private static let cellInset: CGFloat = 2

    override init(model: AppModel, isMine: Bool) {
        super.init(model: model, isMine: isMine)
        text.isSelectable = true
        text.allowsEditingTextAttributes = true
        text.translatesAutoresizingMaskIntoConstraints = false
        text.clipsToBounds = true
        addSubview(text, positioned: .below, relativeTo: avatar)
        let inset = text.alignmentRectInsets
        textWidth = text.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            textWidth,
            text.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: ChatBubbles.mac.padX - Self.cellInset + inset.left),
            text.topAnchor.constraint(equalTo: topAnchor, constant: ChatBubbles.mac.padY),
            text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -ChatBubbles.mac.padY),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func draw(_ words: NSAttributedString) {
        guard !text.attributedStringValue.isEqual(to: words) else { return }
        text.attributedStringValue = words
        fitted = nil
    }

    /// As wide as its longest line.
    override func fit(_ most: CGFloat) -> CGFloat {
        if let fitted, fitted.most == most { return fitted.width }
        let room = most - 2 * ChatBubbles.mac.padX
        let longest = min(room, ceil(text.attributedStringValue.boundingRect(with: NSSize(width: room, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).width))
        let inset = text.alignmentRectInsets, frame = longest + 2 * Self.cellInset
        text.preferredMaxLayoutWidth = frame
        textWidth.constant = frame - inset.left - inset.right
        let width = longest + 2 * ChatBubbles.mac.padX
        fitted = (most, width)
        return width
    }

    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(CommentView.copyItem(text.stringValue))
        for item in menuItems() { menu.addItem(item) }
        return menu
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu() }
    override func accessibilityLabel() -> String? { spoken() }
}

/// What an agent is doing with what it was asked, at the chat's end: three dots while it works (its eyes
/// move too), else a line; not picked up for a while, why that may be and how to start it.
final class ChatStatusView: ChatBubbleView {
    let dots = ChatDots()
    let line = NSTextField(wrappingLabelWithString: "")
    let detail = NSTextField(wrappingLabelWithString: "")
    private(set) var start: ChatPill?
    private let model: AppModel
    private let stack = NSStackView()
    private var stackWidth: NSLayoutConstraint!

    init(model: AppModel) {
        self.model = model
        super.init(model: model, isMine: false)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        for l in [line, detail] { l.isSelectable = false }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack, positioned: .below, relativeTo: avatar)
        stackWidth = stack.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            stackWidth,
            stack.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: ChatBubbles.mac.padX),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: ChatBubbles.mac.padY),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -ChatBubbles.mac.padY),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    var isWorking: Bool { dots.superview != nil }

    func draw(_ status: ChatStatus, mine: Agent?, isMine: Bool, palette: Palette, now: Date) {
        let late = status.doing == .notPickedUp
        start = nil
        var views: [NSView] = [line]
        line.attributedStringValue = NSAttributedString(string: status.text, attributes: DetailLayout.attributes(
            palette.font(DetailLayout.commentSize), line: DetailLayout.commentLine, color: late ? palette.fgPrimary : palette.fgSecondary))
        if case .working(let until) = status.doing {
            dots.show(palette.fgSecondary, until: until)
            views = [dots]
        }
        if late {
            detail.attributedStringValue = NSAttributedString(string: status.detail(mine: mine, isMine: isMine, now: now), attributes: DetailLayout.attributes(
                palette.font(13), line: DetailLayout.commentLine, color: palette.fgSecondary))
            views.append(detail)
            // Only its owner can start it.
            if isMine {
                let id = status.agent.id
                if let prompt = status.setupPrompt(mine: mine) {
                    start = ChatPill(AgentSetup.copy, height: 28, fill: palette.bgRaised, palette: palette) { [model] _ in
                        TaskLinks.write(prompt, title: nil, to: TaskLinks.pasteboard)
                        model.say(.done(String(localized: "Copied"), message: String(localized: "Copied the prompt.")))
                    }
                } else {
                    start = ChatPill(String(localized: "How to start \(status.agent.name)"), height: 28, fill: palette.bgRaised, palette: palette) { [model] _ in
                        SettingsWindowController.show(model: model)
                        SettingsWindowController.shared?.choose(agent: id)
                    }
                }
                views.append(start!)
            }
        }
        stack.setViews(views, in: .top)
        if let start {
            stack.setCustomSpacing(6, after: detail)
            start.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        stack.edgeInsets.bottom = start == nil ? 0 : 3
        setAccessibilityLabel(isWorking ? "\(status.agent.name): \(status.text)" : status.agent.name)
    }

    override func fit(_ most: CGFloat) -> CGFloat {
        let room = most - 2 * ChatBubbles.mac.padX
        var width = isWorking ? ChatDots.size.width : 0
        for l in [line, detail] where l.superview != nil {
            width = max(width, ceil(l.attributedStringValue.boundingRect(with: NSSize(width: room, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).width))
        }
        width = min(room, max(width, start?.intrinsicContentSize.width ?? 0))
        for l in [line, detail] { l.preferredMaxLayoutWidth = width + 4 }
        stackWidth.constant = width
        return width + 2 * ChatBubbles.mac.padX
    }
}

/// Three dots that rise one after the other until `until`, when nothing says it's still at work; still with Reduce motion.
final class ChatDots: NSView {
    static let dot: CGFloat = 6, gap: CGFloat = 4
    static let size = NSSize(width: 3 * dot + 2 * gap, height: DetailLayout.commentLine)
    private let dots = (0..<3).map { _ in CALayer() }
    private var until = Date.distantPast

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        for (i, dot) in dots.enumerated() {
            dot.frame = NSRect(x: CGFloat(i) * (Self.dot + Self.gap), y: (Self.size.height - Self.dot) / 2, width: Self.dot, height: Self.dot)
            dot.cornerRadius = Self.dot / 2
            layer?.addSublayer(dot)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { Self.size }

    func show(_ color: NSColor, until: Date) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for dot in dots { dot.backgroundColor = color.cgColor }
        CATransaction.commit()
        guard until != self.until else { return }
        self.until = until
        move()
    }

    /// (A layer out of a window loses its animations.)
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        move()
    }

    private func move() {
        let left = until.timeIntervalSinceNow
        for (i, dot) in dots.enumerated() {
            dot.removeAnimation(forKey: "rise")
            guard window != nil, left > 0, !Motion.reduced else { continue }
            let rise = CAKeyframeAnimation(keyPath: "transform.translation.y")
            rise.values = [0, 3, 0, 0]
            rise.keyTimes = [0, 0.2, 0.4, 1]
            rise.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 3)
            rise.duration = 1.2
            rise.beginTime = dot.convertTime(CACurrentMediaTime(), from: nil) + Double(i) * 0.15
            rise.repeatDuration = left
            dot.add(rise, forKey: "rise")
        }
    }
}
