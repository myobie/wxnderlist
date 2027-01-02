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

    /// For what lies over the chat's messages (`ColorSet.Colors.surface` and `ink`). Solid with Reduce Transparency.
    func surface(_ color: KeyPath<ColorSet.Colors, String>, alpha: Double = ColorSet.Colors.surfaceAlpha) -> NSColor { Self.color(colors.surface(colors[keyPath: color], alpha: Motion.solid ? 1 : alpha)) }
    func ink(_ ink: KeyPath<ColorSet.Colors, String>, on color: KeyPath<ColorSet.Colors, String>, least: Double) -> NSColor {
        Self.color(colors.ink(colors[keyPath: ink], on: colors[keyPath: color], least: least))
    }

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
