import Foundation

/// The colour system: a theme is a light and a
/// dark set, each naming colours for a fixed list of variables. Every colour
/// on screen is a variable, or one of the derived colours here computed from
/// them. Optional accents fall back along fixed chains.
///
/// `ColorSystemTests` checks every set of fixtures/color-system.json (the
/// theme builder's export): resolved and derived, byte for byte. Elixir's
/// `Wx.ColorSystem` does the same.
public enum ColorSystem {
    /// Every variable, required ones first, then the accents. What each is for is its `use` in
    /// fixtures/color-system.json. Four aren't there: `fg.danger` (Delete, errors, overdue dates),
    /// `link` (links, #tags, unread comments, the text cursor), `navSelected` (behind the selected
    /// list in the sidebar) and `dueToday` (a date that's today; nothing draws with it).
    public static let required = [
        "bg.sunken", "bg.base", "bg.raised", "bg.selected",
        "border.subtle", "border.base", "border.selected",
        "fill.base", "fill.hover", "fill.pressed",
        "solid.base", "solid.hover", "on.solid",
        "fg.primary", "fg.secondary", "fg.tertiary", "fg.danger",
    ]

    /// Optional accents, each with the variable it falls back to.
    public static let fallback: [String: String] = [
        "buttons": "fg.secondary", "navActive": "buttons", "navIcon": "buttons", "pills": "buttons",
        "filters": "buttons", "detailActions": "buttons", "ribbon": "solid.base", "title": "fg.primary",
        "due": "fg.secondary", "dueToday": "due", "link": "buttons", "navSelected": "bg.sunken",
    ]

    public static let accents = [
        "buttons", "navActive", "navIcon", "pills", "filters", "detailActions", "ribbon", "title", "due",
        "dueToday", "link", "navSelected",
    ]

    public static let variables = required + accents

    /// The variable an unset accent takes its colour from: its chain followed
    /// until a variable that is set (or required).
    static func source(of id: String, in set: [String: String]) -> String {
        var f = fallback[id]!
        while fallback[f] != nil && set[f] == nil { f = fallback[f]! }
        return f
    }

    // MARK: - Colour arithmetic

    /// The arithmetic the builder uses (source.js), with its rounding and
    /// output format: uppercase "#RRGGBB" and "rgba(r,g,b,a)".
    public enum M {
        /// "#RRGGBB" as 0–255 channels.
        public static func rgb(_ h: String) -> [Double] {
            let chars = Array(h)
            return [1, 3, 5].map { i in Double(Int(String(chars[i...i + 1]), radix: 16) ?? 0) }
        }

        /// JavaScript's Math.round: halves round up.
        static func jsRound(_ v: Double) -> Int { Int((v + 0.5).rounded(.down)) }

        static func hex(_ c: [Double]) -> String {
            "#" + c.map { String(format: "%02X", jsRound($0)) }.joined()
        }

        /// A straight per-channel sRGB mix.
        public static func mix(_ a: String, _ b: String, _ t: Double) -> String {
            hex(zip(rgb(a), rgb(b)).map { v, w in v + (w - v) * t })
        }

        public static func alpha(_ h: String, _ a: Double) -> String {
            let c = rgb(h).map { String(Int($0)) }
            let n = a == a.rounded() ? String(Int(a)) : "\(a)"
            return "rgba(\(c[0]),\(c[1]),\(c[2]),\(n))"
        }

        /// Plain luma on 0–1 sRGB (not linearised): the older "is it dark" test.
        static func lumPlain(_ h: String) -> Double {
            let c = rgb(h).map { $0 / 255 }
            return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
        }

        static func lum(_ h: String, threshold: Double) -> Double {
            let c = rgb(h).map { v -> Double in
                let x = v / 255
                return x <= threshold ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
        }

        /// WCAG 2 contrast with the 0.04045 threshold (markOn, the minimums).
        public static func contrast(_ a: String, _ b: String) -> Double { ratio(a, b, threshold: 0.04045) }

        /// WCAG 2 contrast with the 0.03928 threshold (pillsTint, danger).
        static func ratio(_ a: String, _ b: String, threshold: Double = 0.03928) -> Double {
            let x = lum(a, threshold: threshold), y = lum(b, threshold: threshold)
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }

        static func ensure(_ col: String, _ on: String, _ target: Double, _ toward: String) -> String {
            for k in 0...20 {
                let m = mix(col, toward, Double(k) / 20)
                if ratio(m, on) >= target { return m }
            }
            return toward.uppercased()
        }

        /// A page's divider ("---"): the raised ground mixed toward the text, from 10% up in
        /// steps of 1%, until it stands `target` apart from the ground (WCAG contrast). Every
        /// theme and appearance gets a line as visible as the others.
        public static let pageRuleContrast = 1.6

        static func rule(_ base: String, _ ink: String, _ target: Double) -> String {
            var t = 0.1
            while t < 1 && contrast(mix(base, ink, t), base) < target { t += 0.01 }
            return mix(base, ink, t)
        }

        static func tint(_ base: String, _ ink: String, _ amount: Double) -> String {
            var t = amount
            while t < 0.3 && ratio(mix(base, ink, t), base) < 1.08 { t += 0.01 }
            return mix(base, ink, t)
        }

        // OkLab, for completing a missing solid.hover (source.js C.mix).

        static func toLin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        static func toGam(_ v: Double) -> Double { v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055 }

        static func lab(_ h: String) -> [Double] {
            let c = rgb(h).map { toLin($0 / 255) }
            let l = cbrt(0.4122214708 * c[0] + 0.5363325363 * c[1] + 0.0514459929 * c[2])
            let m = cbrt(0.2119034982 * c[0] + 0.6806995451 * c[1] + 0.1073969566 * c[2])
            let s = cbrt(0.0883024619 * c[0] + 0.2817188376 * c[1] + 0.6299787005 * c[2])
            return [0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
                    1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
                    0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s]
        }

        static func linear(_ L: Double, _ C: Double, _ H: Double) -> [Double] {
            let A = C * cos(H * .pi / 180), B = C * sin(H * .pi / 180)
            let l0 = L + 0.3963377774 * A + 0.2158037573 * B
            let m0 = L - 0.1055613458 * A - 0.0638541728 * B
            let s0 = L - 0.0894841775 * A - 1.291485548 * B
            let l = l0 * l0 * l0, m = m0 * m0 * m0, s = s0 * s0 * s0
            return [4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                    -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s]
        }

        static func inGamut(_ c: [Double]) -> Bool { c.allSatisfy { $0 >= -0.0001 && $0 <= 1.0001 } }

        static func maxChroma(_ L: Double, _ H: Double) -> Double {
            if L <= 0 || L >= 1 { return 0 }
            var lo = 0.0, hi = 0.4
            for _ in 0..<18 {
                let mid = (lo + hi) / 2
                if inGamut(linear(L, mid, H)) { lo = mid } else { hi = mid }
            }
            return lo
        }

        static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

        /// OKLCH with hue in degrees. Achromatic sRGB grays have no meaningful hue.
        public static func oklch(_ hex: String) -> (lightness: Double, chroma: Double, hue: Double) {
            let v = lab(hex)
            let c = hypot(v[1], v[2])
            guard c > 0.000001 else { return (v[0], 0, 0) }
            let h = atan2(v[2], v[1]) * 180 / .pi
            return (v[0], c, h < 0 ? h + 360 : h)
        }

        /// OKLCH to sRGB, limiting chroma to the displayable range at this lightness and hue.
        public static func color(_ L0: Double, _ C0: Double, _ H: Double) -> String {
            let L = clamp(L0), C = max(0, C0)
            var c = linear(L, C, H)
            if !inGamut(c) { c = linear(L, maxChroma(L, H), H) }
            return hex(c.map { clamp(toGam(clamp($0))) * 255 })
        }

        /// Keep lightness independent of tint when tuning a neutral scale.
        public static func adjusted(_ hex: String, lightness: Double, warmth: Double, tint: Double) -> String {
            let components = lab(hex)
            let a = components[1] + tint * 0.045
            let b = components[2] + warmth * 0.045
            return color(components[0] + lightness, hypot(a, b), atan2(b, a) * 180 / .pi)
        }

        public static func mixOk(_ a: String, _ b: String, _ t: Double) -> String {
            let x = lab(a), y = lab(b)
            let L = x[0] + (y[0] - x[0]) * t, A = x[1] + (y[1] - x[1]) * t, B = x[2] + (y[2] - x[2]) * t
            var H = atan2(B, A) * 180 / .pi
            H = (H + 360).truncatingRemainder(dividingBy: 360)
            return color(L, (A * A + B * B).squareRoot(), H)
        }
    }
}

/// One mode of a theme: the variables it sets. Store this, never `resolved`:
/// whether `buttons` and `filters` are set changes how buttons and filter
/// chips are drawn, and an unset accent follows edits to its fallback.
public struct ColorSet: Sendable, Equatable, Hashable {
    public let dark: Bool
    /// The variables as defined (and `on.ribbon` where set), "#RRGGBB".
    public let values: [String: String]

    public init(dark: Bool, values: [String: String]) {
        self.dark = dark
        self.values = values.mapValues { $0.uppercased() }
    }

    typealias M = ColorSystem.M

    /// Text or a glyph on a fill: white, the text colour or the well, whichever reads best (ties keep the earlier).
    static func markOn(_ v: [String: String], _ fill: String) -> String {
        [v["fg.primary"]!, v["bg.sunken"]!].reduce("#FFFFFF") { a, b in
            M.contrast(b, fill) > M.contrast(a, fill) ? b : a
        }
    }

    /// The older danger rule, for a set without `fg.danger`.
    static func danger(_ v: [String: String]) -> String {
        let bg = v["bg.raised"]!, text0 = v["fg.primary"]!
        let dark = M.lumPlain(bg) < 0.4
        let row = dark ? M.mix(bg, text0, 0.07) : bg
        let text = M.ensure(text0, row, 4.5, dark ? "#FFFFFF" : "#000000")
        return M.ensure(dark ? "#FF7A7A" : "#C9372C", row, 4.5, text)
    }

    /// The set with any missing required variable filled in, as the builder
    /// does once for older data.
    public var completed: ColorSet {
        var x = values
        if x["bg.selected"] == nil { x["bg.selected"] = x["fill.base"] }
        if x["border.selected"] == nil { x["border.selected"] = x["border.base"] }
        if x["solid.hover"] == nil { x["solid.hover"] = M.mixOk(x["solid.base"]!, x["fg.primary"]!, 0.15) }
        if x["on.solid"] == nil { x["on.solid"] = Self.markOn(x, x["solid.base"]!) }
        if x["fg.danger"] == nil { x["fg.danger"] = Self.danger(x) }
        return ColorSet(dark: dark, values: x)
    }

    /// Every variable, with unset accents taken from their fallbacks.
    public var resolved: [String: String] {
        var x = completed.values
        for id in ColorSystem.accents where x[id] == nil {
            x[id] = x[ColorSystem.source(of: id, in: values)]
        }
        return x
    }

    /// For each unset accent, the variable it resolved to.
    public var fallbacks: [String: String] {
        var out: [String: String] = [:]
        for id in ColorSystem.accents where values[id] == nil { out[id] = ColorSystem.source(of: id, in: values) }
        return out
    }

    /// The resolved and derived colours, ready to draw (computed once per set).
    public var colors: Colors { ColorsCache.shared.colors(for: self) }

    /// What a screen draws with: every variable resolved, and the derived colours.
    public struct Colors: Sendable, Equatable {
        public let dark: Bool
        public let bgSunken, bgBase, bgRaised, bgSelected: String
        public let borderSubtle, borderBase, borderSelected: String
        public let fillBase, fillHover, fillPressed: String
        public let solidBase, solidHover, onSolid: String
        public let fgPrimary, fgSecondary, fgTertiary, fgDanger: String
        public let buttons, navActive, navIcon, pills, filters, detailActions, ribbon, title, due: String
        public let dueToday, link, navSelected: String

        /// Filled buttons and selected choices: `buttons` (accent) or neutral fills.
        public let accentButtons: Bool
        /// The selected filter chip: `filters` (accent) or `fg.secondary`.
        public let accentFilters: Bool
        public let btn, onBtn, btnOn, onBtnOn, filterOn, onFilterOn: String
        public let onButtons, onPills, onRibbon: String
        public let glass, rowDone, pillsTint, smartChipBg, smartRing, dropBg, fileIcon: String
        public let toastBg, toastFg, scrim, widgetBg: String
        /// A page's divider ("---"): at least `pageRuleContrast` from `bg.raised`.
        public let pageRule: String

        // The contrast template's (`ColorTemplate`).

        /// Behind the detail's controls (an empty When or Who, the comment field) and the comment preview.
        /// A smaller step from the card than `fill.base` (an empty checkbox, a star), which looks stronger the larger it is.
        public private(set) var fillArea = ""
        /// A set When or Who, and what's written on it. An overdue date's are `lateFill` and `lateText`.
        public private(set) var setFill = "", setText = "", lateFill = "", lateText = ""
        /// The Group by button while a list is grouped: a light tint of the selected filter's colour, and its icon.
        public private(set) var groupFill = "", groupText = ""
        /// The lines under a list, where more rows would be.
        public private(set) var emptyRule = ""
        /// `fill.base` and `fill.hover` as an empty checkbox or star draws them on a selected row.
        public private(set) var fillOnSelected = "", fillHoverOnSelected = ""
        /// Behind the current list in the sidebar, its name and icon, and its count. A tint of the accent where
        /// the accent is bright or the theme sets `navSelected`; else that neutral, with the accent as the text.
        public private(set) var navFill = "", navText = "", navCount = ""
        /// The number beside the filled bubble of new comments (the bubble is `link`).
        public private(set) var unreadCount = ""
        /// Behind your own messages in a chat. (Other people's are on `fillArea`.)
        public private(set) var myBubble = ""

        init(_ set: ColorSet) {
            let v = set.resolved, dark = set.dark
            func c(_ id: String) -> String { v[id]! }
            self.dark = dark
            bgSunken = c("bg.sunken"); bgBase = c("bg.base"); bgRaised = c("bg.raised"); bgSelected = c("bg.selected")
            borderSubtle = c("border.subtle"); borderBase = c("border.base"); borderSelected = c("border.selected")
            fillBase = c("fill.base"); fillHover = c("fill.hover"); fillPressed = c("fill.pressed")
            solidBase = c("solid.base"); solidHover = c("solid.hover"); onSolid = c("on.solid")
            fgPrimary = c("fg.primary"); fgSecondary = c("fg.secondary"); fgTertiary = c("fg.tertiary"); fgDanger = c("fg.danger")
            buttons = c("buttons"); navActive = c("navActive"); navIcon = c("navIcon"); pills = c("pills")
            filters = c("filters"); detailActions = c("detailActions"); ribbon = c("ribbon"); title = c("title"); due = c("due")
            dueToday = c("dueToday"); link = c("link"); navSelected = c("navSelected")

            let on = { (fill: String) in ColorSet.markOn(v, fill) }
            let auto = set.values["buttons"] == nil, autoFilter = auto && set.values["filters"] == nil
            accentButtons = !auto
            // A bright accent fills the selected filter itself, unless the theme sets `filters`.
            let bright = ColorTemplate.isBright(link: v["link"]!, on: v["bg.raised"]!)
            let brightFilter = bright && set.values["filters"] == nil
            accentFilters = !autoFilter || brightFilter
            btn = auto ? fillBase : buttons
            onBtn = auto ? fgSecondary : on(buttons)
            btnOn = auto ? fillPressed : buttons
            onBtnOn = onBtn
            filterOn = brightFilter ? ColorTemplate.brightFill(link: link) : autoFilter ? fgSecondary : filters
            onFilterOn = brightFilter ? ColorTemplate.readable(fgPrimary, on: filterOn, dark: dark) : on(filterOn)
            onButtons = on(buttons)
            onPills = on(pills)
            onRibbon = set.values["ribbon"] != nil ? (set.values["on.ribbon"] ?? on(ribbon)) : onSolid

            glass = M.alpha(bgRaised, 0.78)
            rowDone = M.alpha(bgRaised, 0.6)
            pillsTint = M.tint(bgRaised, pills, 0.1)
            smartChipBg = M.mix(bgRaised, buttons, dark ? 0.2 : 0.12)
            smartRing = M.alpha(buttons, 0.45)
            dropBg = M.alpha(buttons, 0.06)
            fileIcon = M.mix(fillBase, buttons, 0.1)
            toastBg = dark ? M.mix(bgRaised, "#FFFFFF", 0.86) : M.mix(fgPrimary, "#000000", 0.35)
            toastFg = dark ? "#141414" : "#FFFFFF"
            scrim = M.alpha(bgBase, 0.55)
            widgetBg = M.mix(M.mix(bgBase, bgRaised, 0.45), buttons, dark ? 0.08 : 0.05)
            pageRule = M.rule(bgRaised, fgPrimary, M.pageRuleContrast)

            fillArea = ColorTemplate.area(self)
            setFill = ColorTemplate.setFill(self)
            setText = ColorTemplate.accentInk(self, on: setFill)
            lateFill = ColorTemplate.lateFill(self)
            lateText = ColorTemplate.readable(fgDanger, on: lateFill, dark: dark)
            groupFill = M.mix(bgBase, filterOn, dark ? 0.16 : 0.12)
            groupText = brightFilter && M.contrast(filterOn, groupFill) < 3 ? fgPrimary : ColorTemplate.readable(filterOn, on: groupFill, dark: dark, target: 3)
            emptyRule = ColorTemplate.emptyRule(self)
            fillOnSelected = ColorTemplate.onSelected(fillBase, self)
            fillHoverOnSelected = ColorTemplate.onSelected(fillHover, self)
            let tinted = bright || set.values["navSelected"] != nil
            navFill = bright && set.values["navSelected"] == nil ? ColorTemplate.faintFill(self, onPage: true) : navSelected
            navText = tinted ? ColorTemplate.accentInk(self, on: navFill) : navActive
            navCount = tinted ? navText : fgSecondary
            unreadCount = bright ? fgPrimary : link
            myBubble = ColorTemplate.myBubble(self)
        }

        /// The derived colours by their names in the fixture (`derived`).
        public var derived: [String: String] {
            [
                "buttonStyle": accentButtons ? "accent" : "neutral", "filterStyle": accentFilters ? "accent" : "neutral",
                "btn": btn, "onBtn": onBtn, "btnOn": btnOn, "onBtnOn": onBtnOn, "filterOn": filterOn, "onFilterOn": onFilterOn,
                "onButtons": onButtons, "onPills": onPills, "onRibbon": onRibbon, "glass": glass, "rowDone": rowDone,
                "danger": fgDanger, "pillsTint": pillsTint, "smartChipBg": smartChipBg, "smartRing": smartRing,
                "dropBg": dropBg, "fileIcon": fileIcon, "toastBg": toastBg, "toastFg": toastFg, "scrim": scrim,
                "widgetBg": widgetBg, "pageRule": pageRule,
                "fillArea": fillArea, "setFill": setFill, "setText": setText, "lateFill": lateFill, "lateText": lateText,
                "groupFill": groupFill, "groupText": groupText,
                "emptyRule": emptyRule, "fillOnSelected": fillOnSelected, "fillHoverOnSelected": fillHoverOnSelected,
                "navFill": navFill, "navText": navText, "navCount": navCount, "unreadCount": unreadCount,
                "myBubble": myBubble,
            ]
        }
    }
}

/// Derived colours per set, computed once (contrast loops are costly and views
/// read colours constantly). Sets are values, so a cache can't go stale.
final class ColorsCache: @unchecked Sendable {
    static let shared = ColorsCache()
    private let lock = NSLock()
    private var cache: [ColorSet: ColorSet.Colors] = [:]

    func colors(for set: ColorSet) -> ColorSet.Colors {
        lock.lock()
        if let hit = cache[set] { lock.unlock(); return hit }
        lock.unlock()
        let colors = ColorSet.Colors(set)
        lock.lock()
        // A live color picker can produce hundreds of unique sets in a single drag.
        if cache.count >= 128 { cache.removeAll(keepingCapacity: true) }
        cache[set] = colors
        lock.unlock()
        return colors
    }
}
