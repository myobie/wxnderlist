import AppKit
import QuartzCore

/// "Completed" over a list's completed to-dos, as the other headings look, with an arrow after it:
/// right while they're hidden, down while they show. A click on either shows or hides them.
final class CompletedHeading: NSView {
    let word: NSButton
    let arrow: TurningArrow

    init(shown: Bool, palette: Palette, baseline: CGFloat, target: AnyObject?, action: Selector?) {
        word = NSButton(title: String(localized: "Completed"), target: target, action: action)
        arrow = TurningArrow(color: palette.buttons)
        super.init(frame: .zero)
        word.isBordered = false
        word.attributedTitle = NSAttributedString(string: word.title, attributes: [.foregroundColor: palette.buttons, .font: palette.font(13, .semibold)])
        word.setAccessibilityLabel(String(localized: "Completed"))
        word.setAccessibilityIdentifier("completed-toggle")
        arrow.target = target
        arrow.action = action
        // The word is the one accessible button; the arrow (and its cell, which AppKit reports) are hidden.
        arrow.setAccessibilityElement(false)
        arrow.cell?.setAccessibilityElement(false)
        for v in [arrow, word] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            // A button draws its title 2 in from its edge; a label doesn't.
            word.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            word.firstBaselineAnchor.constraint(equalTo: bottomAnchor, constant: -baseline),
            // The arrow turns in place: 6 from the word when it points down, a little more when it points right.
            arrow.leadingAnchor.constraint(equalTo: word.trailingAnchor),
            arrow.widthAnchor.constraint(equalToConstant: 17),
            arrow.heightAnchor.constraint(equalToConstant: 17),
            arrow.centerYAnchor.constraint(equalTo: word.centerYAnchor),
        ])
        show(shown, animated: false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ shown: Bool, animated: Bool) {
        word.setAccessibilityValue(shown ? String(localized: "Shown") : String(localized: "Hidden"))
        let turn: CGFloat = shown ? 1 : 0
        guard animated, !Motion.reduced else { arrow.turn = turn; return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.standard
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            arrow.animator().turn = turn
        }
    }
}

/// An arrow that turns around its centre: right at 0, down at 1.
final class TurningArrow: NSButton {
    private let drawing: NSImage?
    /// The drawing's side: a little over its own 16, so the arrow is 11 wide pointing down.
    static let side: CGFloat = 16.75

    @objc dynamic var turn: CGFloat = 0 { didSet { needsDisplay = true } }

    init(color: NSColor) {
        drawing = NSImage.icon("chevron.right", color: color, side: 16)
        super.init(frame: .zero)
        title = ""
        isBordered = false
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override class func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        key == "turn" ? CABasicAnimation() : super.defaultAnimation(forKey: key)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let place = NSAffineTransform()
        place.translateX(by: bounds.midX, yBy: bounds.midY)
        place.rotate(byDegrees: (isFlipped ? 90 : -90) * turn)
        place.concat()
        let side = Self.side
        drawing?.draw(in: NSRect(x: -side / 2, y: -side / 2, width: side, height: side), from: .zero, operation: .sourceOver, fraction: 1,
                      respectFlipped: true, hints: nil)
    }
}
