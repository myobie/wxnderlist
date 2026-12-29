import AppKit
import WxCore

/// A filter pill (above a list): its words on a round-ended fill. Its look is a few layers, always:
/// one outline, one set of words in one colour. At rest and on the move it's the same drawing, so
/// nothing changes when a move ends (`PillRow`).
class PillButton: NSButton {
    var fill: NSColor = .controlBackgroundColor { didSet { needsDisplay = true } }
    /// The words' (or the icon's) colour.
    var ink: NSColor = .labelColor { didSet { needsDisplay = true } }
    /// What a click on it picks (WxCore ItemFilter.Pill.pick).
    var pick = ItemFilter.all
    /// The filter pills above a list: 26 high, 10 either side of the words, 12 point.
    static let height: CGFloat = 26
    static let sidePadding: CGFloat = 10
    static let fontSize: CGFloat = 12
    /// A tag and a kind picked are one pill cut in two: the side that's cut, where the corners are
    /// `cutRadius` and the words 2 nearer; the halves are `cutGap` apart.
    enum Cut { case none, left, right }
    var cut = Cut.none { didSet { if cut != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    static let cutRadius: CGFloat = 5
    static let cutGap: CGFloat = 2
    static let gap: CGFloat = 6

    /// On its way out of the row: seen, not clicked, tabbed to or read aloud.
    var leaves = false { didSet { isEnabled = !leaves; setAccessibilityElement(!leaves) } }

    let outline = CAShapeLayer()
    /// The ink, showing through the words.
    let words = CALayer()
    private let glyphs = CALayer()
    /// What the glyphs were last drawn from.
    private var drawn: AnyHashable?

    override init(frame: NSRect) {
        super.init(frame: frame)
        super.title = ""  // the layers draw the words: a title here would be drawn a second time
        isBordered = false
        focusRingType = .none
        words.mask = glyphs
        wantsLayer = true
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Its words, in `ink`.
    func say(_ text: String, font: NSFont, ink: NSColor) {
        self.ink = ink
        let said = NSAttributedString(string: text, attributes: [.foregroundColor: NSColor.black, .font: font])
        if self.text != said { self.text = said }
    }

    /// The words, in their font (`ink` is their colour).
    private(set) var text = NSAttributedString() { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }

    override var title: String { get { text.string } set {} }

    override var intrinsicContentSize: NSSize {
        NSSize(width: glyphSize.width + 2 * Self.sidePadding - (cut == .none ? 0 : 2), height: Self.height)
    }

    /// The words' room: whole points wide, as high as the pill.
    var glyphSize: NSSize { NSSize(width: text.size().width.rounded(.up), height: Self.height) }

    /// Where the words start: as far from a round end as in a whole pill, 2 nearer to a cut one.
    var wordsX: CGFloat { cut == .left ? Self.sidePadding - 2 : Self.sidePadding }

    /// The words (or the icon), in black on nothing.
    func drawGlyphs() {
        let size = text.size()
        text.draw(at: NSPoint(x: (glyphSize.width - size.width) / 2, y: ((glyphSize.height - size.height) / 2).rounded()))
    }

    var glyphKey: AnyHashable { text }

    /// The pill's outline: round ends, but for the cut one. Always the same steps, so one becomes the other.
    static func outline(_ box: CGRect, cut: Cut) -> CGPath {
        let round = box.height / 2, left = cut == .left ? cutRadius : round, right = cut == .right ? cutRadius : round
        let path = CGMutablePath()
        func corner(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, from: CGVector, to: CGVector) {
            // From `r` before the corner to `r` after it, a quarter of a circle.
            let k = r * (1 - 0.5522847498)
            path.addLine(to: CGPoint(x: x + from.dx * r, y: y + from.dy * r))
            path.addCurve(to: CGPoint(x: x + to.dx * r, y: y + to.dy * r),
                          control1: CGPoint(x: x + from.dx * k, y: y + from.dy * k), control2: CGPoint(x: x + to.dx * k, y: y + to.dy * k))
        }
        path.move(to: CGPoint(x: box.minX + left, y: box.minY))
        corner(box.maxX, box.minY, right, from: CGVector(dx: -1, dy: 0), to: CGVector(dx: 0, dy: 1))
        corner(box.maxX, box.maxY, right, from: CGVector(dx: 0, dy: -1), to: CGVector(dx: -1, dy: 0))
        corner(box.minX, box.maxY, left, from: CGVector(dx: 1, dy: 0), to: CGVector(dx: 0, dy: -1))
        corner(box.minX, box.minY, left, from: CGVector(dx: 0, dy: 1), to: CGVector(dx: 1, dy: 0))
        path.closeSubpath()
        return path
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() { drawLayers() }

    override func layout() {
        super.layout()
        drawLayers()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    /// The layers as the pill is now. What moves them (`move`) is on top of this and ends here.
    func drawLayers() {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if outline.superlayer !== layer {
            layer.addSublayer(outline)
            layer.addSublayer(words)
        }
        outline.frame = bounds
        outline.path = Self.outline(bounds, cut: cut)
        outline.fillColor = fill.cgColor
        let scale = window?.backingScaleFactor ?? 2, size = glyphSize
        words.anchorPoint = .zero
        words.bounds = CGRect(origin: .zero, size: size)
        words.position = CGPoint(x: wordsX, y: (bounds.height - size.height) / 2)
        words.backgroundColor = ink.cgColor
        glyphs.frame = words.bounds
        outline.contentsScale = scale
        let key: AnyHashable = [glyphKey, AnyHashable(Double(scale))]
        if drawn != key {
            drawn = key
            glyphs.contentsScale = scale
            glyphs.contents = glyphImage(scale)
        }
        CATransaction.commit()
    }

    func glyphImage(_ scale: CGFloat) -> CGImage? {
        let size = glyphSize
        guard size.width > 0, let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: size.height * scale)
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        drawGlyphs()
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    /// For a picture of the view (printing, a drag, a snapshot): what the layers show.
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.addPath(Self.outline(bounds, cut: cut))
        context.setFillColor(fill.cgColor)
        context.fillPath()
        let box = CGRect(origin: CGPoint(x: wordsX, y: (bounds.height - glyphSize.height) / 2), size: glyphSize)
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.translateBy(x: box.minX, y: box.minY)
        drawGlyphs()
        context.setBlendMode(.sourceAtop)
        context.setFillColor(ink.cgColor)
        context.fill(CGRect(origin: .zero, size: box.size))
        context.endTransparencyLayer()
        context.restoreGState()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { leaves ? nil : super.hitTest(point) }

    // MARK: Moving

    /// The pill as it's on screen this moment, in the middle of a move too.
    struct Seen {
        /// Its left edge, from the row's.
        var x: CGFloat
        var path: CGPath?
        var fill, ink: CGColor?
        var wordsX: CGFloat
        var opacity: Double
    }

    var seen: Seen {
        let now = layer?.presentation(), outline = self.outline.presentation() ?? self.outline, words = self.words.presentation() ?? self.words
        return Seen(x: frame.minX + ((now?.value(forKeyPath: "transform.translation.x") as? CGFloat) ?? 0), path: outline.path, fill: outline.fillColor,
                    ink: words.backgroundColor, wordsX: words.position.x, opacity: Double(now?.opacity ?? 1))
    }

    /// Something of it is moving.
    var moving: Bool { [layer, outline, words].contains { !($0?.animationKeys() ?? []).isEmpty } }

    /// From what was seen to what it is now: place, width, corners, colours and words together
    /// (WxCore PillMoves). `inPlace` (Reduce Motion): only colours and fading.
    func move(_ step: PillMoves.Step, from old: Seen, x: CGFloat, inPlace: Bool) {
        guard let layer else { return }
        change(layer, "transform.translation.x", step, inPlace ? 0 : old.x - x, 0)
        change(outline, "path", step, inPlace ? outline.path : old.path, outline.path)
        change(outline, "fillColor", step, old.fill, outline.fillColor)
        change(words, "position.x", step, inPlace ? words.position.x : old.wordsX, words.position.x)
        change(words, "backgroundColor", step, old.ink, words.backgroundColor)
        fade(step, from: old.opacity)
    }

    /// Only its opacity: a pill that comes or goes.
    func fade(_ step: PillMoves.Step, from now: Double) {
        guard let layer else { return }
        layer.removeAnimation(forKey: "opacity")
        let points = PillMoves.fade(step, from: now)
        guard !points.isEmpty else { return }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = points.map(\.opacity)
        fade.keyTimes = points.map { NSNumber(value: $0.time) }
        fade.duration = PillMoves.duration
        if step == .goes {
            // Gone until the row takes it out.
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
        }
        layer.add(fade, forKey: "opacity")
    }

    private func change(_ layer: CALayer, _ key: String, _ step: PillMoves.Step, _ from: Any?, _ to: Any?) {
        layer.removeAnimation(forKey: key)
        guard let from, let to, !CFEqual(from as CFTypeRef, to as CFTypeRef) else { return }
        guard step == .refades else {
            let move = CABasicAnimation(keyPath: key)
            move.fromValue = from
            move.toValue = to
            move.duration = PillMoves.duration
            let c = PillMoves.curve
            move.timingFunction = CAMediaTimingFunction(controlPoints: Float(c.x1), Float(c.y1), Float(c.x2), Float(c.y2))
            return layer.add(move, forKey: key)
        }
        // It changes while it can't be seen.
        let jump = CAKeyframeAnimation(keyPath: key)
        jump.values = [from, to]
        jump.keyTimes = [0, NSNumber(value: PillMoves.jump), 1]
        jump.calculationMode = .discrete
        jump.duration = PillMoves.duration
        layer.add(jump, forKey: key)
    }
}

/// A round button as high as the filter pills: the × before them, and Group by at the row's end.
final class RoundPillButton: PillButton {
    private var symbol = "", side: CGFloat = 16

    func show(_ symbol: String, side: CGFloat, ink: NSColor) {
        self.symbol = symbol
        self.side = side
        self.ink = ink
    }

    override var glyphSize: NSSize { NSSize(width: Self.height, height: Self.height) }
    override var wordsX: CGFloat { 0 }
    override var glyphKey: AnyHashable { "\(symbol)|\(side)" }
    override var intrinsicContentSize: NSSize { glyphSize }

    override func drawGlyphs() {
        guard let icon = NSImage.icon(symbol, color: .black, side: side) else { return }
        let box = glyphSize
        icon.draw(in: NSRect(x: (box.width - side) / 2, y: (box.height - side) / 2, width: side, height: side),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// The filter pills above a list, in a row. A pill is one view for as long as it's in the row, kept
/// by its id: a pick changes the pills that stay and moves them from what's on screen that moment
/// (WxCore PillMoves), fades out the ones that go and fades in the ones that come. Only layers
/// move: the row itself is at once what a fresh draw shows.
final class PillRow: NSStackView {
    /// Pills on their way out: beside the arranged ones, under them.
    private var leaving: [PillButton] = []

    private func id(_ pill: PillButton) -> String { pill.identifier?.rawValue ?? "" }

    var pills: [PillButton] { views.compactMap { $0 as? PillButton } }

    private var scrolled: CGFloat { enclosingScrollView?.contentView.bounds.minX ?? 0 }

    /// Shows a pill per id, in this order: `make` one that's new, `update` each. `moves`: someone
    /// picked, so the row moves to this; `placed` runs before that, once the pills are in their places.
    func show(_ ids: [String], moves: Bool, inPlace: Bool = false, make: (String) -> PillButton, update: (PillButton, String) -> Void, placed: () -> Void = {}) {
        layoutSubtreeIfNeeded()
        let old = pills, there = old + leaving
        // In the middle of a move, a change that nobody picked goes on from there as well.
        let moves = moves || there.contains(where: \.moving)
        let from = scrolled
        let was = there.map { pill in
            var seen = pill.seen
            seen.x -= from
            return (pill: pill, on: pill.state == .on && !pill.leaves, seen: seen)
        }
        // What can't be seen has no place to move from: it comes in anew.
        .filter { $0.seen.opacity > 0 }
        .sorted { $0.seen.x < $1.seen.x }

        let now = ids.map { id in there.first { self.id($0) == id } ?? make(id) }
        for (pill, id) in zip(now, ids) {
            if pill.leaves {
                pill.leaves = false
                pill.removeFromSuperview()
                pill.translatesAutoresizingMaskIntoConstraints = false
            }
            pill.identifier = .init(id)
            update(pill, id)
        }
        leaving.removeAll { now.contains($0) }
        setViews(now, in: .leading)
        for (pill, next) in zip(now, now.dropFirst()) { setCustomSpacing(pill.cut == .right && next.cut == .left ? PillButton.cutGap : PillButton.gap, after: pill) }
        layoutSubtreeIfNeeded()
        placed()
        layoutSubtreeIfNeeded()
        for pill in now { pill.drawLayers() }
        guard moves else { return }

        let slot = { (pill: PillButton, on: Bool) in PillMoves.Slot(id: self.id(pill), on: on || pill is RoundPillButton) }
        let plan = PillMoves.plan(from: was.map { slot($0.pill, $0.on) }, to: now.map { slot($0, $0.state == .on) })
        let to = scrolled
        for (pill, _, seen) in was where !now.contains(pill) && !pill.leaves {
            // Where it was seen, fading, then out.
            let height = pill.frame.height, width = pill.frame.width
            pill.leaves = true
            pill.layer?.removeAnimation(forKey: "transform.translation.x")
            pill.translatesAutoresizingMaskIntoConstraints = true
            addSubview(pill, positioned: .below, relativeTo: nil)
            pill.frame = NSRect(x: seen.x + to, y: now.first?.frame.minY ?? pill.frame.minY, width: width, height: height)
            leaving.append(pill)
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self, weak pill] in
                MainActor.assumeIsolated {
                    guard let self, let pill, pill.leaves, let i = self.leaving.firstIndex(of: pill) else { return }
                    self.leaving.remove(at: i)
                    pill.removeFromSuperview()
                }
            }
            pill.fade(.goes, from: seen.opacity)
            CATransaction.commit()
        }
        for pill in now {
            let step = plan[id(pill)] ?? .comes
            // What travels is over what fades.
            pill.layer?.zPosition = step == .travels ? 1 : 0
            guard let seen = was.first(where: { $0.pill === pill })?.seen else {
                pill.fade(.comes, from: 0)
                continue
            }
            pill.move(inPlace ? .travels : step, from: seen, x: pill.frame.minX - to, inPlace: inPlace)
        }
    }
}
