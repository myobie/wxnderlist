import Foundation

/// The contrast template: how strong each surface and its text are, worked out the same way for
/// every theme from its variables, in OKLCH lightness (a point is 0.01). `ColorSet.Colors` has the
/// results, fixtures/color-system.json lists them for each theme (`derived`), and Elixir's
/// `Wx.ColorSystem` works them out the same.
enum ColorTemplate {
    typealias M = ColorSystem.M
    typealias Colors = ColorSet.Colors

    /// How far a neutral fill is from the card: `points`, less half of what its chroma adds to
    /// the card's. A colourful one (Purple) looks heavier at the same step.
    static func step(_ points: Double, chroma: Double, _ c: Colors) -> Double {
        points - max(0, chroma - M.oklch(c.bgRaised).chroma) / 2
    }

    /// `fill.base` at 5 points from the card, not 8 (never further than it was), and as much less colourful.
    static func area(_ c: Colors) -> String {
        let card = M.oklch(c.bgRaised), fill = M.oklch(c.fillBase)
        let chroma = fill.chroma > card.chroma ? card.chroma + (fill.chroma - card.chroma) * 5 / 8 : fill.chroma
        let step = step(0.05, chroma: chroma, c)
        guard abs(fill.lightness - card.lightness) > step else { return c.fillBase }
        return M.color(card.lightness + (fill.lightness < card.lightness ? -step : step), chroma, fill.hue)
    }

    /// 2 points from the page (3 on a dark one, where the same step looks weaker), in `border.subtle`'s hue.
    static func emptyRule(_ c: Colors) -> String {
        let line = M.oklch(c.borderSubtle)
        return M.color(M.oklch(c.bgBase).lightness + (c.dark ? 0.03 : -0.02), line.chroma, line.hue)
    }

    /// A neutral (`fill.base`, `fill.hover`) on a selected row: at least as far from that row as
    /// `fill.base` is from the others.
    static func onSelected(_ hex: String, _ c: Colors) -> String {
        let row = M.oklch(c.bgSelected).lightness, fill = M.oklch(hex)
        let step = M.oklch(c.fillBase).lightness - M.oklch(c.bgRaised).lightness
        guard c.dark ? fill.lightness < row + step : fill.lightness > row + step else { return hex }
        return M.color(row + step, fill.chroma, fill.hue)
    }

    // MARK: A bright accent

    /// Whether `link` is bright on purpose (Notes light's yellow, under 3:1 on a row). Dark words go
    /// on it and beside it.
    static func isBright(link: String, on row: String) -> Bool { M.contrast(link, row) < 3 }
    static func isBright(_ c: Colors) -> Bool { isBright(link: c.link, on: c.bgRaised) }

    /// A bright `link` as a surface: a yellow darker than Notes' looks brown over an area, so it's
    /// lighter there and a little nearer pure yellow (Rosé Pine light, Everforest light).
    static func brightFill(link: String) -> String {
        let ink = M.oklch(link)
        return ink.lightness >= 0.8 ? link : M.color(0.83, 0.18, ink.hue + 4)
    }

    /// A bright `link` as a faint surface: 6 points from the card (a set When or Who), or 5 from
    /// the darker page and yellower (the current list).
    static func faintFill(_ c: Colors, onPage: Bool = false) -> String {
        let ground = M.oklch(onPage ? c.bgBase : c.bgRaised).lightness
        return M.color(ground - (onPage ? 0.05 : 0.06), onPage ? 0.10 : 0.07, max(81, M.oklch(brightFill(link: c.link)).hue))
    }

    // MARK: A set When or Who

    /// The theme's accent: its current list's colour in the sidebar. Not `solid.base`, the completion
    /// colour, which can be another one (Rosé Pine), unless the current list's is only the secondary
    /// text's (Everforest dark).
    static func accent(_ c: Colors) -> String { c.navActive == c.fgSecondary ? c.solidBase : c.navActive }

    /// What's written on a tint of the accent: the accent; on a bright one, the primary text's colour. 4.5:1.
    static func accentInk(_ c: Colors, on fill: String) -> String {
        readable(isBright(c) ? c.fgPrimary : accent(c), on: fill, dark: c.dark)
    }

    /// `area` in the accent's hue, a little colourful: less where the neutral has the opposite hue
    /// (Rosé Pine dark's gold on violet), which turns to mud. As light as an empty one, or further
    /// from the card (7 points at most) until the two are 4.5 apart. A bright accent is `faintFill`.
    static func setFill(_ c: Colors) -> String {
        if isBright(c) { return faintFill(c) }
        let empty = area(c), card = M.oklch(c.bgRaised).lightness
        let fill = M.oklch(c.fillBase), ink = M.oklch(accent(c))
        let chroma = min(ink.chroma, 0.05 + min(0, fill.chroma * cos((ink.hue - fill.hue) * .pi / 180)))
        var l = M.oklch(empty).lightness
        var out = M.color(l, chroma, ink.hue)
        while apart(out, empty) < 0.045 && abs(l - card) < 0.07 {
            l += c.dark ? 0.002 : -0.002
            out = M.color(l, chroma, ink.hue)
        }
        return out
    }

    /// `fg.danger` as a quiet fill: 5 points from the row, its hue and a small share of its chroma.
    static func lateFill(_ c: Colors) -> String {
        let row = M.oklch(c.bgRaised), ink = M.oklch(c.fgDanger)
        return M.color(row.lightness + (c.dark ? 0.05 : -0.05), min(ink.chroma, 0.2) * (c.dark ? 0.25 : 0.18), ink.hue)
    }

    // MARK: Arithmetic

    /// How different two colours look: their distance in OKLab.
    static func apart(_ a: String, _ b: String) -> Double {
        let (l, c, h) = M.oklch(a), (m, d, i) = M.oklch(b)
        let between = c * c + d * d - 2 * c * d * cos((h - i) * .pi / 180)
        return ((l - m) * (l - m) + max(0, between)).squareRoot()
    }

    /// `color` with its lightness moved (hue and chroma kept) until it stands `target`:1 from `bg` (4.5 for words, 3 for an icon).
    static func readable(_ color: String, on bg: String, dark: Bool, target: Double = 4.5) -> String {
        var (l, c, h) = M.oklch(color)
        var out = color
        while M.contrast(out, bg) < target && l > 0 && l < 1 {
            l += dark ? 0.002 : -0.002
            out = M.color(l, c, h)
        }
        return out
    }
}
