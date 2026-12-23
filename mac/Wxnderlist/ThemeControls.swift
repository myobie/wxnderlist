import AppKit
import WxCore

// The app's controls, drawn in the account's theme. Each draws
// only from what it's given (colours and state), never from what it last showed.

/// A view drawn in the theme says which (and in which font), so the state
/// oracle (ViewDump) sees a view still drawn in an old theme.
protocol ThemeDrawn: AnyObject {
    var drawnTheme: String? { get }
}

extension Palette {
    /// What a themed view records as drawn: "Classic/rounded/light".
    var signature: String {
        let theme = appearance.theme
        let base = "\(theme.name)/\(appearance.font.rawValue)/\(dark ? "dark" : "light")"
        let set = theme.set(dark: dark)
        guard set != Theme.named(theme.name).set(dark: dark) else { return base }
        return base + "/" + String(set.hashValue)
    }

}

/// The square checkbox: a soft rounded square, filled with the accent and
/// crossed with the icon's X when on. A real (toggle) button, so its state is what ViewDump and
/// accessibility read.
final class ThemeCheckbox: NSButton {
    var empty: NSColor = .quaternaryLabelColor { didSet { needsDisplay = true } }
    var fill: NSColor = .controlAccentColor { didSet { needsDisplay = true } }
    /// The X's colour (the theme's on-accent).
    var tick: NSColor = .white { didSet { needsDisplay = true } }
    var side: CGFloat = 18
    private var playback: Task<Void, Never>?
    private var motion = ActionMotion.settled

    func animate(from start: Date?) {
        playback?.cancel()
        motion = .settled
        playback = Motion.playback(from: start) { [weak self] frame in
            self?.motion = frame
            self?.needsDisplay = true
        }
        needsDisplay = true
    }

    static func drawChecked(in box: NSRect, fill: NSColor, tick: NSColor, flipped: Bool, motion: ActionMotion) {
        let radius = box.width * 7 / 24
        let body = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
        body.pose(scale: motion.boxScale, degrees: flipped ? motion.boxTurn : -motion.boxTurn)
        fill.setFill()
        body.fill()
        let x = xPath(in: box)
        x.pose(scale: motion.crossScale, degrees: 0)
        tick.withAlphaComponent(tick.alphaComponent * motion.crossOpacity).setFill()
        x.fill()
    }

    /// Hover tints the empty box. Only a checked box shows the X.
    private(set) var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        hovering = false
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setButtonType(.toggle)
        isBordered = false
        title = ""
        imagePosition = .noImage
        focusRingType = .none
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 44, height: 44) }
    override var state: NSControl.StateValue { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        let radius = side * 7 / 24
        let on = state == .on
        if on { return Self.drawChecked(in: box, fill: fill, tick: tick, flipped: isFlipped, motion: motion) }
        let preview = hovering && isEnabled
        (preview ? (empty.blended(withFraction: 0.3, of: fill) ?? empty) : empty).setFill()
        NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
    }

    /// The landing page's X, which is the icon's X, on a 24 grid: two arms 3.2
    /// wide crossing at the centre, reaching from 6.27 to 17.73, their square
    /// ends' corners slightly rounded. Each step is a line to a point, or a
    /// curve through a control to it. Symmetric, so the same in flipped views.
    static let xSteps: [(control: (CGFloat, CGFloat)?, to: (CGFloat, CGFloat))] = [
        (nil, (15.15, 6.59)), ((15.47, 6.27), (15.79, 6.59)), (nil, (17.41, 8.21)), ((17.73, 8.53), (17.41, 8.85)), (nil, (14.26, 12)),
        (nil, (17.41, 15.15)), ((17.73, 15.47), (17.41, 15.79)), (nil, (15.79, 17.41)), ((15.47, 17.73), (15.15, 17.41)), (nil, (12, 14.26)),
        (nil, (8.85, 17.41)), ((8.53, 17.73), (8.21, 17.41)), (nil, (6.59, 15.79)), ((6.27, 15.47), (6.59, 15.15)), (nil, (9.74, 12)),
        (nil, (6.59, 8.85)), ((6.27, 8.53), (6.59, 8.21)), (nil, (8.21, 6.59)), ((8.53, 6.27), (8.85, 6.59)), (nil, (12, 9.74)),
    ]

    /// The X filling `box` (the checkbox's square).
    static func xPath(in box: NSRect) -> NSBezierPath {
        let s = box.width / 24
        func p(_ pt: (CGFloat, CGFloat)) -> NSPoint { NSPoint(x: box.minX + pt.0 * s, y: box.minY + pt.1 * s) }
        let path = NSBezierPath()
        for (i, step) in xSteps.enumerated() {
            if i == 0 { path.move(to: p(step.to)) }
            else if let c = step.control {
                // The quadratic curve as a cubic one: each control 2/3 of the way to the quadratic's.
                let from = path.currentPoint, to = p(step.to), q = p(c)
                path.curve(to: to,
                           controlPoint1: NSPoint(x: from.x + (q.x - from.x) * 2 / 3, y: from.y + (q.y - from.y) * 2 / 3),
                           controlPoint2: NSPoint(x: to.x + (q.x - to.x) * 2 / 3, y: to.y + (q.y - to.y) * 2 / 3))
            }
            else { path.line(to: p(step.to)) }
        }
        path.close()
        return path
    }
}

extension NSBezierPath {
    func pose(scale: CGFloat, degrees: CGFloat) {
        guard scale != 1 || degrees != 0 else { return }
        let centre = bounds
        var transform = AffineTransform()
        transform.translate(x: centre.midX, y: centre.midY)
        transform.rotate(byDegrees: degrees)
        transform.scale(scale)
        transform.translate(x: -centre.midX, y: -centre.midY)
        self.transform(using: transform)
    }
}

/// An image button that shows another image while the pointer is over it
/// (the row's star). Both are set together from the state, never kept.
final class HoverImageButton: NSButton {
    // AppKit can spend most of the unfurl updating the table. Give the
    // compositor the whole sequence in one transaction, at native pixel size.
    private static let animationKey = "ribbon"

    func animate(from start: Date?, now: Date = Date(), imageForFrame: (ActionMotion) -> NSImage) {
        layer?.removeAnimation(forKey: Self.animationKey)
        guard let start, !Motion.reduced else { return }
        let elapsed = max(0, now.timeIntervalSince(start))
        let remaining = ActionMotion.duration - elapsed
        guard remaining > 1 / 60.0 else { return }
        wantsLayer = true
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let count = Int(ceil(remaining * 60))
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.calculationMode = .discrete
        animation.duration = remaining
        animation.values = (0..<count).compactMap { index -> CGImage? in
            let time = elapsed + remaining * Double(index) / Double(count)
            // Ease into the drop instead of snapping to two-thirds length.
            let ms = time * 1000
            let sample = ms < 110 ? 25 + 85 * pow(ms / 110, 2) : ms
            let frame = imageForFrame(ActionMotion(milliseconds: sample))
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                pixelsWide: Int(frame.size.width * scale), pixelsHigh: Int(frame.size.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.cgContext.scaleBy(x: scale, y: scale)
            frame.draw(in: NSRect(origin: .zero, size: frame.size))
            NSGraphicsContext.restoreGraphicsState()
            return bitmap.cgImage
        }
        layer?.add(animation, forKey: Self.animationKey)
    }

    private var rest: NSImage?
    private var hover: NSImage?
    private var hovering = false { didSet { if hovering != oldValue { image = hovering ? hover ?? rest : rest } } }

    func set(_ rest: NSImage, hover: NSImage?) {
        self.rest = rest
        self.hover = hover
        image = hovering ? hover ?? rest : rest
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        hovering = false
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// Star images: a soft filled star, or the ribbon (primary) with a star on it.
enum StarImage {
    private static func starPath(in rect: NSRect, flipped: Bool = false) -> NSBezierPath {
        // The design's star on a 24 grid (y down).
        let s = rect.width / 24
        let path = NSBezierPath()
        for (i, (x, y)) in RibbonPath.starGrid.enumerated() {
            let pt = NSPoint(x: rect.minX + x * s, y: flipped ? rect.minY + y * s : rect.maxY - y * s)
            i == 0 ? path.move(to: pt) : path.line(to: pt)
        }
        path.close()
        path.lineJoinStyle = .round
        return path
    }

    /// The star as a row has it, filled and stroked with round joins, in a flipped view (a theme's card).
    static func draw(in rect: NSRect, stroke: CGFloat, color: NSColor) {
        let path = starPath(in: rect, flipped: true)
        path.lineWidth = stroke
        path.lineCapStyle = .round
        color.setFill(); color.setStroke()
        path.fill(); path.stroke()
    }

    /// A starred row's ribbon (WxCore's `RibbonPath.rowOutline`) filling `rect` in a flipped view.
    static func rowRibbonPath(in rect: NSRect) -> NSBezierPath {
        ribbonPath(RibbonPath.rowOutline, box: NSSize(width: RibbonPath.rowWidth, height: RibbonPath.rowHeight), flipped: true, in: rect)
    }

    static func drawRibbon(_ path: NSBezierPath, top: CGFloat, color: NSColor, room: CGFloat, motion: ActionMotion) {
        var transform = AffineTransform()
        transform.translate(x: 0, y: top)
        transform.scale(x: 1, y: motion.stretch(height: path.bounds.height, room: room))
        transform.translate(x: 0, y: -top)
        path.transform(using: transform)
        color.withAlphaComponent(color.alphaComponent * motion.clothOpacity).setFill()
        path.fill()
    }

    static func drawRibbonStar(_ path: NSBezierPath, color: NSColor, motion: ActionMotion) {
        path.pose(scale: motion.starScale, degrees: -motion.starTurn)
        let ink = color.withAlphaComponent(color.alphaComponent * motion.starOpacity)
        ink.setFill(); ink.setStroke()
        path.fill(); path.stroke()
    }

    /// The list row's star column: 38 × 44 at the card's right edge, from its top. Its images are
    /// drawn on that whole canvas, so they sit exactly where the design has them.
    static let rowColumn = NSSize(width: 38, height: 44)

    /// The star on a row: the 24 star at 19, filled and stroked 1.425 (round caps and joins),
    /// 8.5 in from the column's left and 12.5 down (centred on the ribbon's column, 20 from the card's right).
    static func plain(_ color: NSColor) -> NSImage {
        let image = NSImage(size: rowColumn, flipped: false) { rect in
            let side = CGFloat(RibbonPath.rowPlainStar)
            let path = starPath(in: NSRect(x: rowColumn.width - CGFloat(RibbonPath.rowInset + RibbonPath.rowWidth / 2) - side / 2,
                                           y: rect.maxY - (rowColumn.height - side) / 2 - side, width: side, height: side))
            path.lineWidth = CGFloat(RibbonPath.rowPlainStroke)
            path.lineCapStyle = .round
            color.setFill(); color.setStroke()
            path.fill(); path.stroke()
            return true
        }
        image.accessibilityDescription = "Star"
        return image
    }

    /// The ribbon on a starred row (WxCore's `RibbonPath.rowOutline`): 24 × 39 hanging from the card's
    /// top edge, its right edge 8 from the card's, top corners 1, the notch's tips curled; its star
    /// the 24 star in a `rowStarSide` box at `rowStarOrigin`, stroked 0.99 with round joins.
    static func ribbon(_ color: NSColor, star: NSColor, motion: ActionMotion = .settled) -> NSImage {
        let image = NSImage(size: rowColumn, flipped: false) { rect in
            let left = rowColumn.width - CGFloat(RibbonPath.rowInset + RibbonPath.rowWidth)
            // The design's y runs down from the column's top; AppKit's up from its bottom.
            func p(_ x: Double, _ y: Double) -> NSPoint { NSPoint(x: left + CGFloat(x), y: rect.maxY - CGFloat(y)) }
            let cloth = NSBezierPath()
            var at = NSPoint.zero
            for segment in RibbonPath.rowOutline {
                switch segment {
                case .move(let x, let y): at = p(x, y); cloth.move(to: at)
                case .line(let x, let y): at = p(x, y); cloth.line(to: at)
                case .quad(let cx, let cy, let x, let y):
                    let c = p(cx, cy), end = p(x, y)
                    cloth.curve(to: end, controlPoint1: NSPoint(x: at.x + 2 / 3 * (c.x - at.x), y: at.y + 2 / 3 * (c.y - at.y)),
                                controlPoint2: NSPoint(x: end.x + 2 / 3 * (c.x - end.x), y: end.y + 2 / 3 * (c.y - end.y)))
                    at = end
                case .cubic(let ax, let ay, let bx, let by, let x, let y):
                    at = p(x, y)
                    cloth.curve(to: at, controlPoint1: p(ax, ay), controlPoint2: p(bx, by))
                case .close: cloth.close()
                }
            }
            drawRibbon(cloth, top: rect.maxY, color: color, room: rect.height - RibbonPath.rowHeight, motion: motion)
            let side = CGFloat(RibbonPath.rowStarSide), o = RibbonPath.rowStarOrigin
            let st = starPath(in: NSRect(x: left + CGFloat(o.x), y: rect.maxY - CGFloat(o.y) - side, width: side, height: side))
            st.lineWidth = CGFloat(RibbonPath.rowStarStroke)
            drawRibbonStar(st, color: star, motion: motion)
            return true
        }
        image.accessibilityDescription = "Starred"
        return image
    }
}

/// A round "glass" button (the header's Share and ⋯).
final class GlassButton: NSButton {
    var glass: NSColor = .controlBackgroundColor { didSet { needsDisplay = true } }
    var border: NSColor = .separatorColor { didSet { needsDisplay = true } }
    var ink: NSColor = .labelColor { didSet { needsDisplay = true; contentTintColor = ink } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Drawn as a circle (the side of the smaller dimension, centred), not a capsule,
    /// so it stays round whatever size layout gives it.
    var isCircle = false { didSet { needsDisplay = true; invalidateIntrinsicContentSize() } }
    /// With `isCircle`: a square rounded this much instead of a circle (the detail's + and ⋯).
    var cornerRadius: CGFloat? { didSet { needsDisplay = true } }

    /// A symbol image gives the button its own alignment insets ("plus" and "ellipsis"
    /// differ), so the same 40-point constraints made frames of different sizes. A
    /// circle's frame is exactly its constraints.
    override var alignmentRectInsets: NSEdgeInsets { isCircle || exactFrame ? NSEdgeInsetsZero : super.alignmentRectInsets }
    /// Its frame is exactly its constraints, with a title too (the list's Share, as tall as ⋯ and the avatars).
    var exactFrame = false { didSet { invalidateIntrinsicContentSize() } }

    /// Room either side of a title, as a Mac toolbar button has.
    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return title.isEmpty ? size : NSSize(width: size.width + 24, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        var r = cornerRadius == nil ? bounds.insetBy(dx: 0.5, dy: 0.5) : bounds
        // A circle when asked, or an icon alone (whatever room it's given); with a title, a capsule.
        if isCircle || title.isEmpty {
            let side = min(r.width, r.height)
            r = NSRect(x: r.midX - side / 2, y: r.midY - side / 2, width: side, height: side)
        }
        // A square shrinking away keeps its corners in proportion (40 → 10).
        let corner = cornerRadius.map { $0 * r.height / max(bounds.height - 1, 1) } ?? r.height / 2
        let path = NSBezierPath(roundedRect: r, xRadius: corner, yRadius: corner)
        glass.setFill(); path.fill()
        border.setStroke(); path.lineWidth = 0.5; path.stroke()
        guard isCircle, let image else { return super.draw(dirtyRect) }
        // A circle's icon scales with it, from its centre (it shrinks away with the circle).
        let scale = min(1, min(bounds.width, bounds.height) / max(bounds.height, 1))
        guard scale > 0.01 else { return }
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let ink = self.ink
        let tinted = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            ink.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height))
    }
}

/// A text field that says when typing starts or stops going into it (a click in,
/// or leaving, even without typing), for drawing it active.
final class FocusField: NSTextField {
    var onFocus: (() -> Void)?

    override class var cellClass: AnyClass? {
        get { SteadyTextCell.self }
        set {}
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { DispatchQueue.main.async { [weak self] in self?.onFocus?() } }
        return ok
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        DispatchQueue.main.async { [weak self] in self?.onFocus?() }
    }
}

/// A borderless field's cell whose text doesn't move when it's focused: the field editor
/// puts the text a point left of where the cell draws it (check_add_field_text_stays_put
/// measures both), so the editor opens a point further right.
final class SteadyTextCell: NSTextFieldCell {
    static let editorShift: CGFloat = 1

    func editorFrame(_ rect: NSRect) -> NSRect {
        NSRect(x: rect.minX + Self.editorShift, y: rect.minY, width: rect.width - Self.editorShift, height: rect.height)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: editorFrame(rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: editorFrame(rect), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}

/// The add field's rounded well (the field itself is borderless inside it).
final class FieldWell: NSView {
    var fill: NSColor = .textBackgroundColor { didSet { needsDisplay = true } }
    var ring: NSColor? { didSet { needsDisplay = true } }
    /// Corner radius; never more than half the height, so a large one makes a pill.
    var radius: CGFloat = 10 { didSet { needsDisplay = true } }
    /// How far inside its bounds the well is drawn (room for the ring's stroke).
    var inset: CGFloat = 1 { didSet { needsDisplay = true } }
    /// Told when the pointer enters or leaves (the add field shows its mic on hover).
    var onHover: ((Bool) -> Void)? { didSet { updateTrackingAreas() } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        if onHover != nil { addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)) }
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    /// The field inside: a click anywhere on the well goes to it.
    weak var field: NSView?

    override func mouseDown(with event: NSEvent) {
        guard let field, window?.firstResponder !== (field as? NSTextField)?.currentEditor() else { return super.mouseDown(with: event) }
        window?.makeFirstResponder(field)
        // The caret goes at the end of what's written (not everything selected).
        if let editor = (field as? NSTextField)?.currentEditor() { editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: inset, dy: inset)
        let corner = min(radius, r.height / 2)
        let path = NSBezierPath(roundedRect: r, xRadius: corner, yRadius: corner)
        fill.setFill(); path.fill()
        if let ring { ring.setStroke(); path.lineWidth = 2; path.stroke() }
    }
}

/// A card: the row colour, rounded 16, optionally a hairline border and a
/// faint shadow (0 1 3 at 5% black). The detail pane's has neither.
final class CardView: NSView, ThemeDrawn {
    var drawnTheme: String?
    var fill: NSColor = .textBackgroundColor { didSet { needsDisplay = true } }
    var border: NSColor = .separatorColor { didSet { needsDisplay = true } }
    var radius: CGFloat = 16 { didSet { needsDisplay = true; drawShadow() } }
    var shadowed = false { didSet { if shadowed != oldValue { drawShadow() } } }
    /// The shadow when `shadowed`: the faint one unless set (`shadow(opacity:radius:y:)`).
    private var shadowLook: (opacity: Float, radius: CGFloat, y: CGFloat) = (0.05, 1.5, -1)

    /// A shadow of its own (a floating card's): opacity, blur radius, and y (AppKit's: negative is down).
    func shadow(opacity: Float, radius: CGFloat, y: CGFloat) {
        shadowLook = (opacity, radius, y)
        shadowed = true
        drawShadow()
    }

    private func drawShadow() {
        wantsLayer = true
        guard let layer else { return }
        layer.masksToBounds = false
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = shadowed ? shadowLook.opacity : 0
        // CSS blur 3 is about a 1.5 radius here; 1 down (AppKit's y is up).
        layer.shadowRadius = shadowLook.radius
        layer.shadowOffset = CGSize(width: 0, height: shadowLook.y)
        layer.shadowPath = shadowed ? CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil) : nil
    }

    override func layout() {
        super.layout()
        drawShadow()
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        fill.setFill(); path.fill()
        border.setStroke(); path.lineWidth = 0.5; path.stroke()
    }
}

/// A small rounded label (the row's "1/4" subtask chip).
final class ChipLabel: NSTextField {
    convenience init() {
        self.init(labelWithString: "")
        wantsLayer = true
        layer?.cornerRadius = 11
        alignment = .center
    }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 14, height: 22)
    }
}

/// The row's subtask chip ("1/4"): an icon and a count in a capsule, drawn
/// so both sit optically centred. The text is centred on its cap height (the
/// capitals' top to the baseline; descenders don't count), the icon on the
/// same line, with equal padding either side.
final class CountChip: NSView {
    var symbol = "checklist" { didSet { needsDisplay = true; invalidateIntrinsicContentSize() } }
    var text = "" { didSet { needsDisplay = true; invalidateIntrinsicContentSize() } }
    var font = NSFont.systemFont(ofSize: 12, weight: .semibold) { didSet { needsDisplay = true; invalidateIntrinsicContentSize() } }
    var ink: NSColor = .secondaryLabelColor { didSet { needsDisplay = true } }
    /// The number's colour, where it isn't the icon's.
    var textInk: NSColor? { didSet { needsDisplay = true } }
    var fill: NSColor = .clear { didSet { needsDisplay = true } }
    /// Off: the icon alone (a row short of room, WxCore's RowMeta `.icon`).
    var showsText = true { didSet { if showsText != oldValue { needsDisplay = true; invalidateIntrinsicContentSize() } } }
    /// No padding (rows draw no pill behind the count); the icon beside its number (RowMeta.iconGap).
    static let padding: CGFloat = 0, gap = CGFloat(RowMeta.iconGap), height: CGFloat = 22

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var icon: NSImage? {
        NSImage.icon(symbol, pointSize: font.pointSize - 1, weight: .semibold)
    }
    private var shownText: String { showsText ? text : "" }

    override var intrinsicContentSize: NSSize { NSSize(width: width(showingText: showsText), height: Self.height) }

    /// Its width with or without its number (a row measures both before choosing).
    func width(showingText: Bool) -> CGFloat {
        let iconWidth = icon.map { $0.size.width + (showingText ? Self.gap : 0) } ?? 0
        let textWidth = showingText ? (text as NSString).size(withAttributes: [.font: font]).width : 0
        return (Self.padding * 2 + iconWidth + textWidth).rounded(.up)
    }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let mid = bounds.midY
        var x = Self.padding
        if let icon {
            let tinted = NSImage(size: icon.size, flipped: false) { rect in
                icon.draw(in: rect)
                self.ink.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            let r = NSRect(x: x, y: (mid - icon.size.height / 2).rounded(), width: icon.size.width, height: icon.size.height)
            tinted.draw(in: isFlipped ? r.offsetBy(dx: 0, dy: 0) : r)
            x += icon.size.width + Self.gap
        }
        // The baseline sits half the cap height below the middle (above it, when flipped).
        let baseline = isFlipped ? mid + font.capHeight / 2 : mid - font.capHeight / 2
        let origin = NSPoint(x: x, y: isFlipped ? baseline - font.ascender : baseline + font.descender)
        (shownText as NSString).draw(at: NSPoint(x: origin.x, y: origin.y.rounded()), withAttributes: [.font: font, .foregroundColor: textInk ?? ink])
    }
}

/// A filter pill: a rounded button filled with its colour.
final class PillButton: NSButton {
    var fill: NSColor = .controlBackgroundColor { didSet { needsDisplay = true } }
    /// The filter pills above a list: 26 high, 10 either side of the words, 12 point.
    static let height: CGFloat = 26
    static let sidePadding: CGFloat = 10
    static let fontSize: CGFloat = 12

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        focusRingType = .none
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 2 * Self.sidePadding, height: Self.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        super.draw(dirtyRect)
    }
}

/// The All pill in a list with tags and kinds: a split button. The words ("All tags  25") pick
/// All; the ▾ at the end, past a hairline, opens the menu (All tags, All types).
final class SplitPillButton: NSButton {
    var fill: NSColor = .controlBackgroundColor { didSet { needsDisplay = true } }
    /// What the ▾ does: show the menu under the pill.
    var showMenu: ((SplitPillButton) -> Void)?
    /// The ▾'s part: 26 wide, so the menu is easy to hit beside the words.
    static let menuWidth: CGFloat = 26

    enum Part { case main, menu }

    /// Which part a click at x lands in, in a pill this wide: the ▾ is the last `menuWidth`.
    static func part(at x: CGFloat, width: CGFloat) -> Part {
        x >= width - menuWidth ? .menu : .main
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        focusRingType = .none
        setButtonType(.momentaryChange)
        heightAnchor.constraint(equalToConstant: PillButton.height).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let words = attributedTitle.size()
        return NSSize(width: ceil(words.width) + 2 * PillButton.sidePadding + Self.menuWidth, height: PillButton.height)
    }

    var ink: NSColor {
        (attributedTitle.length > 0 ? attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor : nil) ?? .secondaryLabelColor
    }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        if Self.part(at: x, width: bounds.width) == .menu {
            showMenu?(self)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func accessibilityPerformShowMenu() -> Bool {
        showMenu?(self)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let words = attributedTitle.size()
        attributedTitle.draw(at: NSPoint(x: PillButton.sidePadding, y: ((bounds.height - words.height) / 2).rounded()))
        // The hairline between the parts, 7 short of the top and bottom.
        let split = bounds.maxX - Self.menuWidth
        let scale = window?.backingScaleFactor ?? 2
        ink.withAlphaComponent(0.35).setFill()
        NSRect(x: split, y: 7, width: 1 / scale, height: bounds.height - 14).fill()
        // The ▾: 16, in the middle of its part (a little left of it: the pill's round end).
        let box = NSRect(x: (split + Self.menuWidth / 2 - 1).rounded() - 8, y: bounds.midY - 8, width: 16, height: 16)
        NSImage.icon("chevron.down", color: ink, side: 16)?.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// The ring around an avatar (presence): green while they're here, yellow while they're here but idle.
final class PresenceRing: NSView {
    static let active = NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1)
    static let idle = NSColor(srgbRed: 0.96, green: 0.77, blue: 0.09, alpha: 1)
    var color = PresenceRing.active { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        color.setStroke()
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
        ring.lineWidth = 2
        ring.stroke()
    }
}
