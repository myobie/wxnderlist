import AppKit
import WxCore

/// The account's theme as AppKit colours and fonts. Every view that draws a
/// themed colour reads it from here (via the model's store), so a theme change
/// from any device redraws everything on the next store change.
/// Every colour of `ColorSet.Colors` reads as an `NSColor` by its name
/// (`palette.bgRaised`, `palette.onBtn`).
@dynamicMemberLookup
struct Palette {
    let appearance: WxCore.Appearance
    /// The colours drawn: the theme's light or dark set (the `appearance`
    /// setting, or the Mac's own when it's System), every variable resolved,
    /// and the derived colours (`ColorSystem`).
    let colors: ColorSet.Colors

    init(_ appearance: WxCore.Appearance, systemDark: Bool = Palette.systemDark) {
        self.appearance = appearance
        colors = appearance.colors(systemDark: systemDark)
    }

    private init(_ appearance: WxCore.Appearance, colors: ColorSet.Colors) { (self.appearance, self.colors) = (appearance, colors) }

    /// For a card floating over the rows (the chat): in dark a step lighter.
    var floating: Palette { dark ? Palette(appearance, colors: appearance.set(systemDark: true).floating.colors) : self }

    /// How much of its own colour something that lies over the chat's messages has (the box, the round buttons), and how
    /// much of the card's colour lies over the blurred messages behind it.
    static let surfaceAlpha = 0.88, surfaceVeil = 0.4

    /// `color` for something that lies over the messages: they come through a little, and where there are none it looks like
    /// `color` on the card.
    func surface(_ color: NSColor, alpha a: Double = surfaceAlpha) -> NSColor {
        let ground = Self.parts(self.bgRaised), own = Self.parts(color, over: ground)
        let c = zip(own, ground).map { min(1, max(0, ($0 - $1 * (1 - a)) / a)) }
        return NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: a)
    }

    /// `ink` on the surface of `color`, nearer the text's colour where it would have less contrast than `least`: on the card,
    /// and with one of your own messages behind it.
    func ink(_ ink: NSColor, on color: NSColor, least: Double) -> NSColor {
        let ground = Self.parts(self.bgRaised), bubble = Self.parts(self.myBubble, over: ground)
        let behind = zip(bubble, ground).map { $0 * (1 - Self.surfaceVeil) + $1 * Self.surfaceVeil }
        let grounds = [ground, behind].map { Self.hex(Self.parts(surface(color), over: $0)) }
        let from = Self.parts(ink, over: ground), to = Self.parts(self.fgPrimary, over: ground)
        // (A few themes' text has less than that too: on from there to white or black.)
        let end = [Double](repeating: dark ? 1 : 0, count: 3)
        for step in 0...40 {
            let t = Double(step) / 20, c = t <= 1 ? zip(from, to).map { $0 * (1 - t) + $1 * t } : zip(to, end).map { $0 * (2 - t) + $1 * (t - 1) }
            if grounds.allSatisfy({ ColorSystem.M.contrast(Self.hex(c), $0) >= least }) { return step == 0 ? ink : NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: 1) }
        }
        return dark ? .white : .black
    }

    private static func parts(_ color: NSColor, over ground: [Double] = [0, 0, 0]) -> [Double] {
        guard let c = color.usingColorSpace(.sRGB) else { return ground }
        let a = Double(c.alphaComponent)
        return zip([c.redComponent, c.greenComponent, c.blueComponent], ground).map { Double($0) * a + $1 * (1 - a) }
    }

    private static func hex(_ c: [Double]) -> String { "#" + c.map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined() }

    /// Whether the Mac is in Dark Mode now. Only asked for System, when the app's
    /// own appearance is left unset and so follows the Mac (`appAppearance`).
    static var systemDark: Bool { NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    var dark: Bool { colors.dark }

    /// The app's own appearance (`NSApp.appearance`) for an Appearance setting: unset for System,
    /// to follow the Mac, else Light's or Dark's. Every window, panel, popover and sheet takes it
    /// from the app, so Settings, History, ⌘K and the rest draw as the setting says.
    static func appAppearance(_ mode: WxCore.Appearance.Mode) -> NSAppearance.Name? {
        switch mode {
        case .system: nil
        case .light: .aqua
        case .dark: .darkAqua
        }
    }

    subscript(dynamicMember key: KeyPath<ColorSet.Colors, String>) -> NSColor { Self.color(colors[keyPath: key]) }

    nonisolated(unsafe) static var colorCache: [String: NSColor] = [:]

    /// "#rrggbb" or "rgba(r,g,b,a)" as an sRGB colour (parsed once each).
    static func color(_ css: String) -> NSColor {
        if let hit = colorCache[css] { return hit }
        let parsed = parse(css)
        if colorCache.count >= 2048 { colorCache.removeAll(keepingCapacity: true) }
        colorCache[css] = parsed
        return parsed
    }

    static func parse(_ css: String) -> NSColor {
        if css.hasPrefix("#") {
            let c = ColorSystem.M.rgb(css)
            return NSColor(srgbRed: c[0] / 255, green: c[1] / 255, blue: c[2] / 255, alpha: 1)
        }
        let parts = css.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 4 else { return .labelColor }
        return NSColor(srgbRed: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: parts[3])
    }

    /// The theme's font (or the chosen one) at a size and weight.
    func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        Self.font(appearance.font, size, weight)
    }

    static func font(_ font: Theme.Font, _ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let design: NSFontDescriptor.SystemDesign? = switch font {
        case .rounded: .rounded
        case .serif: .serif
        case .mono: .monospaced
        case .grotesk: nil
        }
        guard let design, let descriptor = base.fontDescriptor.withDesign(design) else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }
}

extension AppModel {
    /// The account's theme as colours: read from the store once per change
    /// (views ask for it constantly), refreshed when the store changes.
    var palette: Palette {
        if let cached = paletteCache { return cached }
        let fresh = Palette(store.appearance())
        paletteCache = fresh
        return fresh
    }

    /// Redraws in the theme's other set when the Mac switches between Light
    /// and Dark (for the System appearance).
    func watchSystemAppearance() {
        applyAppAppearance()
        systemAppearanceObserver = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.storeChanged() }
        }
    }

    /// Sets the app's appearance from the stored setting (one rule for every window). Before the
    /// palette is read again: for System it asks the app's effective appearance, the Mac's only
    /// once the app's own is unset.
    func applyAppAppearance() {
        let name = Palette.appAppearance(store.appearance().mode)
        if NSApp.appearance?.name != name { NSApp.appearance = name.flatMap { NSAppearance(named: $0) } }
    }
}
