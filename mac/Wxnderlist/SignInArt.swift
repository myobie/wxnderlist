import AppKit
import WxCore

/// The sign-in window's picture (its left half): the website's warm glow behind the app icon,
/// the name and the one line. Light: the site's peach glow on its warm paper; dark: the theme's
/// red, low, on a deep warm dark. Drawn from `palette` (SignInWindowController.render).
final class SignInArt: NSView {
    var palette: Palette? { didSet { apply() } }
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "Wxnderlist")
    private let tagline = NSTextField(wrappingLabelWithString: MacSignInText.tagline)

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.wantsLayer = true
        name.font = .systemFont(ofSize: 34, weight: .heavy)
        name.alignment = .center
        tagline.font = .systemFont(ofSize: 14)
        tagline.alignment = .center
        tagline.preferredMaxLayoutWidth = 300
        let stack = NSStackView(views: [icon, name, tagline])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.setCustomSpacing(18, after: icon)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 150),
            icon.heightAnchor.constraint(equalToConstant: 150),
            tagline.widthAnchor.constraint(equalToConstant: 300),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 4),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    nonisolated override var isFlipped: Bool { true }

    private var dark: Bool { palette?.dark ?? false }

    private func apply() {
        guard let palette else { return }
        let ink = SignInInk(palette)
        name.textColor = palette.fgPrimary
        tagline.textColor = ink.tagline
        let shadow = NSShadow()
        shadow.shadowColor = ink.iconShadow
        shadow.shadowBlurRadius = 28
        shadow.shadowOffset = NSSize(width: 0, height: -16)
        icon.shadow = shadow
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let palette else { return }
        let ink = SignInInk(palette)
        ink.paper.setFill()
        bounds.fill()
        // Behind the icon: a wide soft glow, then a tighter, warmer one in its middle, each fading
        // smoothly to nothing (eased stops, so no band where it ends).
        let center = NSPoint(x: bounds.midX, y: bounds.minY + bounds.height * 0.37)
        let big = max(bounds.width, bounds.height)
        glow(ink.glow, at: center, radius: big * (dark ? 0.78 : 0.66), stretch: 1.15)
        glow(ink.highlight, at: center, radius: big * (dark ? 0.36 : 0.34), stretch: 1.1)
    }

    private func glow(_ color: NSColor, at center: NSPoint, radius: CGFloat, stretch: CGFloat) {
        // An ease-out falloff: alpha × (1 − t)², in steps.
        let stops: [CGFloat] = [0, 0.15, 0.3, 0.45, 0.6, 0.75, 0.9, 1]
        let colors = stops.map { color.withAlphaComponent(color.alphaComponent * pow(1 - $0, 2)) }
        guard let gradient = NSGradient(colors: colors, atLocations: stops, colorSpace: .sRGB) else { return }
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: center.x, yBy: center.y)
        transform.scaleX(by: stretch, yBy: 1)
        transform.translateX(by: -center.x, yBy: -center.y)
        transform.concat()
        gradient.draw(fromCenter: center, radius: 0, toCenter: center, radius: radius, options: [])
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// The sign-in window's colours, every one from the theme's set (Classic: nobody's signed in, so
/// no theme is chosen yet): its colours as they are, or mixed from them. The glows turn the
/// theme's red a little (toward peach in light, toward wine in dark): Classic has no orange.
struct SignInInk {
    /// The form's ground: bg.raised (in dark, warmed 4% with solid.base).
    let form: NSColor
    /// Small print and the links: fg.secondary in light; in dark fg.primary mixed 45% into the
    /// form (Classic dark's fg.secondary is 2.65:1 on bg.raised, too faint for 12pt text).
    let secondary: NSColor
    /// "or" and the dots between the links: fg.tertiary in light; fg.primary 62% into the form in dark.
    let tertiary: NSColor
    /// The picture's ground: light, bg.base with 5% of the gold; dark, the wine (a near-black from
    /// bg.sunken with 17% of the red turned toward crimson).
    let paper: NSColor
    /// The wide glow and the tight one behind the icon.
    let glow: NSColor
    let highlight: NSColor
    let tagline: NSColor
    let iconShadow: NSColor

    init(_ palette: Palette) {
        typealias M = ColorSystem.M
        let c = palette.colors
        if c.dark {
            let formHex = M.mix(c.bgRaised, c.solidBase, 0.04)
            form = Palette.color(formHex)
            secondary = Palette.color(M.mix(c.fgPrimary, formHex, 0.45))
            tertiary = Palette.color(M.mix(c.fgPrimary, formHex, 0.62))
            let crimson = Self.turn(c.solidBase, degrees: -10)
            paper = Palette.color(M.mix(M.mix(c.bgSunken, "#000000", 0.5), crimson, 0.17))
            glow = Palette.color(crimson).withAlphaComponent(0.34)
            highlight = Palette.color(c.solidBase).withAlphaComponent(0.42)
            tagline = Palette.color(M.mix(c.fgPrimary, M.mix(c.bgSunken, crimson, 0.2), 0.25))
            iconShadow = NSColor.black.withAlphaComponent(0.5)
        } else {
            form = palette.bgRaised
            secondary = palette.fgSecondary
            tertiary = palette.fgTertiary
            // The site's glow (#FF8A5C) is Classic's red turned 13° toward orange, at full brightness.
            let peach = Self.turn(c.solidBase, degrees: 13, saturation: 0.64)
            let gold = Self.turn(c.solidBase, degrees: 33, saturation: 0.45)
            paper = Palette.color(M.mix(c.bgBase, gold, 0.05))
            glow = Palette.color(peach).withAlphaComponent(0.4)
            highlight = Palette.color(gold).withAlphaComponent(0.7)
            tagline = Palette.color(M.mix(c.fgPrimary, c.fgSecondary, 0.35))
            iconShadow = Palette.color(M.mix(c.solidBase, "#000000", 0.5)).withAlphaComponent(0.14)
        }
    }

    /// The colour `hex` with its hue turned (and its saturation set, at full brightness, when given).
    static func turn(_ hex: String, degrees: CGFloat, saturation: CGFloat? = nil) -> String {
        guard let color = Palette.color(hex).usingColorSpace(.sRGB) else { return hex }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let hue = (h + degrees / 360 + 1).truncatingRemainder(dividingBy: 1)
        let turned = NSColor(colorSpace: .sRGB, hue: hue, saturation: saturation ?? s, brightness: saturation == nil ? b : 1, alpha: 1)
        let r = Int((turned.redComponent * 255).rounded()), g = Int((turned.greenComponent * 255).rounded()), bl = Int((turned.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, bl)
    }
}

/// A one-point rule (the "or" divider's).
final class Hairline: NSView {
    var color: NSColor = .separatorColor { didSet { needsDisplay = true } }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 1) }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSRect(x: 0, y: (bounds.height - 1) / 2, width: bounds.width, height: 1).fill()
    }
}

/// The sign-in window's content: the form's ground, and a redraw when the appearance changes.
final class SignInRootView: NSView {
    var ground: NSColor = .windowBackgroundColor { didSet { needsDisplay = true } }
    var onAppearanceChange: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        ground.setFill()
        dirtyRect.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}

/// A full-width button filled with the theme's solid colour (the brand red in Classic).
final class FilledButton: NSButton {
    static let height: CGFloat = 36
    static let radius: CGFloat = 8
    var fill: NSColor = .controlAccentColor { didSet { needsDisplay = true } }
    var pressedFill: NSColor = .controlAccentColor { didSet { needsDisplay = true } }
    var ink: NSColor = .white { didSet { needsDisplay = true } }

    convenience init(title: String) {
        self.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.momentaryPushIn)
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
    }

    override var isEnabled: Bool { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let pressed = isHighlighted
        (pressed ? pressedFill : fill).withAlphaComponent(isEnabled ? 1 : 0.55).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius).fill()
        let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: ink])
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

/// A quiet link: its words only, no padding (so it lines up with the form's left edge).
final class QuietLink: NSButton {
    static let font = NSFont.systemFont(ofSize: 12)
    var ink: NSColor = .secondaryLabelColor { didSet { needsDisplay = true } }

    convenience init(title: String) {
        self.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.momentaryChange)
    }

    override var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }

    private var text: NSAttributedString {
        NSAttributedString(string: title, attributes: [.font: Self.font, .foregroundColor: isHighlighted ? ink.withAlphaComponent(0.6) : ink])
    }

    override var intrinsicContentSize: NSSize {
        let size = text.size()
        return NSSize(width: ceil(size.width), height: ceil(size.height) + 4)
    }

    override func draw(_ dirtyRect: NSRect) {
        let size = text.size()
        text.draw(at: NSPoint(x: 0, y: (bounds.height - size.height) / 2))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
