import AppKit
import WxCore

/// Settings ▸ Appearance's themes: a card per theme in its own colours (light or dark, as the app
/// draws now), four in a row, as one group of radio buttons. Click to choose.
final class ThemeGrid: NSGridView {
    let model: AppModel
    private(set) var cards: [ThemeCard] = []
    static let columns = 4

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        rowSpacing = ThemePreview.gridGap
        columnSpacing = ThemePreview.gridGap
        cards = Theme.all.map { theme in
            ThemeCard(theme: theme) { [weak self] name in self?.choose(name) }
        }
        for start in stride(from: 0, to: cards.count, by: Self.columns) {
            let row = Array(cards[start..<min(start + Self.columns, cards.count)])
            addRow(with: row + Array(repeating: NSGridCell.emptyContentView, count: Self.columns - row.count))
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(String(localized: "Theme"))
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The theme's sound plays only when theme sounds are on.
    private func choose(_ name: String) {
        model.perform { try await $0.chooseTheme(name) }
        if model.palette.appearance.soundOn { Sounds.preview(Theme.named(name).sound) }
    }

    /// The chosen theme's card is ringed, and each card's title is in the font the app would draw it in (`fontChoice`: "theme" or a font's name).
    func draw(selected: String, dark: Bool, fontChoice: String) {
        for card in cards {
            card.selected = card.theme.name == selected
            card.dark = dark
            card.fontChoice = fontChoice
        }
    }
}

/// A theme's card (WxCore's `ThemePreview`): a small list in its colours, its title in the chosen
/// font (or the theme's own), its name under it.
final class ThemeCard: NSButton {
    let theme: Theme
    let onPick: (String) -> Void
    var selected = false { didSet { if selected != oldValue { needsDisplay = true } } }
    var dark = false { didSet { if dark != oldValue { needsDisplay = true } } }
    var fontChoice = "theme" { didSet { if fontChoice != oldValue { needsDisplay = true } } }
    private let places = ThemePreview.mac

    init(theme: Theme, onPick: @escaping (String) -> Void) {
        self.theme = theme
        self.onPick = onPick
        super.init(frame: .zero)
        isBordered = false
        title = ""
        target = self
        action = #selector(pick)
        setAccessibilityLabel(theme.name)
        widthAnchor.constraint(equalToConstant: places.card.width).isActive = true
        heightAnchor.constraint(equalToConstant: places.card.height).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc func pick() { onPick(theme.name) }

    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityValue() -> Any? { NSNumber(value: selected) }
    nonisolated override var isFlipped: Bool { true }
    override var focusRingMaskBounds: NSRect { NSRect(places.box) }
    override func drawFocusRingMask() { rounded(NSRect(places.box), ThemePreview.boxRadius).fill() }

    private func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius) }

    override func draw(_ dirtyRect: NSRect) {
        let palette = Palette(WxCore.Appearance(theme: theme, mode: dark ? .dark : .light, fontChoice: fontChoice, soundOn: true))
        let box = NSRect(places.box)
        palette.bgBase.setFill()
        rounded(box, ThemePreview.boxRadius).fill()

        // Drawn from its baseline: each font has its own ascent.
        let font = palette.font(ThemePreview.titleSize, .bold)
        NSAttributedString(string: ThemePreview.words, attributes: [.font: font, .foregroundColor: palette.title])
            .draw(with: NSRect(x: places.title.x, y: places.title.y + ThemePreview.titleBaseline, width: 0, height: 0), options: [])

        for (i, place) in places.rows.enumerated() {
            let row = NSRect(place)
            palette.bgRaised.setFill()
            rounded(row, ThemePreview.rowRadius).fill()
            palette.fillBase.setFill()
            rounded(NSRect(places.checkbox, in: row), ThemePreview.checkboxRadius).fill()
            palette.fgPrimary.withAlphaComponent(ThemePreview.barOpacity).setFill()
            rounded(NSRect(places.bars[i], in: row), ThemePreview.barRadius).fill()
            if i == 0 {
                palette.ribbon.setFill()
                StarImage.rowRibbonPath(in: NSRect(places.ribbon, in: row)).fill()
                StarImage.draw(in: NSRect(places.ribbonStar, in: row), stroke: places.ribbonStarStroke, color: palette.onRibbon)
            } else {
                StarImage.draw(in: NSRect(places.star, in: row), stroke: places.starStroke, color: palette.fillBase)
            }
        }

        // Inside the box's edge: the ring when chosen, else a faint line.
        let width = selected ? ThemePreview.ringWidth : ThemePreview.lineWidth
        let edge = rounded(box.insetBy(dx: width / 2, dy: width / 2), ThemePreview.boxRadius - width / 2)
        edge.lineWidth = width
        (selected ? palette.ribbon : Palette.color(ThemePreview.line(dark: dark))).setStroke()
        edge.stroke()

        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        let top = places.box.height + ThemePreview.nameGap
        NSAttributedString(string: theme.name, attributes: [.font: NSFont.systemFont(ofSize: ThemePreview.nameSize, weight: selected ? .semibold : .regular),
                                                            .foregroundColor: NSColor.labelColor, .paragraphStyle: centred])
            .draw(in: NSRect(x: 0, y: top, width: places.card.width, height: places.card.height - top))
    }
}

extension ThemeCard: DumpDescribed {
    var dumpDescription: String { "theme card \"\(theme.name)\"\(selected ? " chosen" : "") \(dark ? "dark" : "light") font \(fontChoice)" }
}

extension NSRect {
    init(_ box: ThemePreview.Box) { self.init(x: box.x, y: box.y, width: box.width, height: box.height) }
    /// A place in `row`.
    init(_ box: ThemePreview.Box, in row: NSRect) { self.init(x: row.minX + box.x, y: row.minY + box.y, width: box.width, height: box.height) }
}
