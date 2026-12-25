import AppKit
import QuartzCore

/// A heading that folds: "Completed" over a list's completed to-dos, or a group's heading, with an
/// arrow at the row's right: right while its rows are hidden, down while they show. A click on
/// either shows or hides them. `section`: the group it heads (nil: Completed).
final class CompletedHeading: NSView {
    let word: NSButton
    let arrow: TurningArrow
    var section: String?

    convenience init(shown: Bool, palette: Palette, baseline: CGFloat, target: AnyObject?, action: Selector?) {
        let completed = String(localized: "Completed")
        self.init(title: NSAttributedString(string: completed, attributes: [.foregroundColor: palette.buttons, .font: palette.font(13, .semibold)]),
                  label: completed, identifier: "completed-toggle", shown: shown, palette: palette, baseline: baseline, target: target, action: action)
    }

    init(title: NSAttributedString, label: String, identifier: String, shown: Bool, palette: Palette, baseline: CGFloat, target: AnyObject?, action: Selector?) {
        word = NSButton(title: title.string, target: target, action: action)
        arrow = TurningArrow(color: palette.buttons)
        super.init(frame: .zero)
        word.isBordered = false
        word.attributedTitle = title
        word.lineBreakMode = .byTruncatingTail
        word.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        word.setAccessibilityLabel(label)
        word.setAccessibilityIdentifier(identifier)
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
            // At the row's right (design feedback, Dec 25), where it turns in place.
            arrow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            word.trailingAnchor.constraint(lessThanOrEqualTo: arrow.leadingAnchor, constant: -4),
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
