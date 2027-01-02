import SwiftUI
import WxCore

extension Color {
    /// A theme role ("#rrggbb" or "rgba(r,g,b,a)") as a SwiftUI colour.
    init(css: String) {
        if css.hasPrefix("#") {
            let c = ColorSystem.M.rgb(css)
            self.init(.sRGB, red: c[0] / 255, green: c[1] / 255, blue: c[2] / 255)
            return
        }
        let parts = css.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        if parts.count == 4 {
            self.init(.sRGB, red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, opacity: parts[3])
        } else {
            self = .primary
        }
    }
}

extension Theme.Font {
    /// For UIKit's fonts (the page's writing).
    var systemDesign: UIFontDescriptor.SystemDesign {
        switch self {
        case .rounded: .rounded
        case .serif: .serif
        case .mono: .monospaced
        case .grotesk: .default
        }
    }

    var design: Font.Design {
        switch self {
        case .rounded: .rounded
        case .serif: .serif
        case .mono: .monospaced
        case .grotesk: .default
        }
    }
}

extension Session {
    /// The account's theme, font and sound setting (per account, not shared).
    /// Reading it observes the store, so a change from any device redraws.
    /// Read from the store once per version: every row asks for it on every
    /// draw, and three reads each on the main thread queued behind (and in
    /// front of) the sync's writes. A stack sample of a background refresh
    /// under load had the main thread there for most of 25 seconds.
    var appearance: WxCore.Appearance {
        let version = version
        if let read = appearanceRead, read.version == version { return read.appearance }
        let appearance = store.appearance()
        appearanceRead = (version, appearance)
        return appearance
    }
}

/// A theme's card (WxCore's `ThemePreview`), light or dark as the app draws now: a small list in its
/// colours, its title in the chosen font, its name under it.
struct ThemeCard: View {
    let theme: Theme
    /// The font setting: "theme" (each theme's own) or a font's name.
    let fontChoice: String
    let dark: Bool
    let selected: Bool

    private var font: Theme.Font { WxCore.Appearance(theme: theme, fontChoice: fontChoice, soundOn: true).font }

    var body: some View {
        let places = ThemePreview.phone
        VStack(spacing: ThemePreview.nameGap) {
            // The title in the chosen font (or the theme's own), the name in the system's.
            preview(places).fontDesign(font.design)
                .frame(width: places.box.width, height: places.box.height)
                .overlay(RoundedRectangle(cornerRadius: ThemePreview.boxRadius, style: .circular)
                    .strokeBorder(selected ? Color(css: theme.set(dark: dark).colors.ribbon) : Color(css: ThemePreview.line(dark: dark)),
                                  lineWidth: selected ? ThemePreview.ringWidth : ThemePreview.lineWidth))
            Text(theme.name).font(.system(size: ThemePreview.nameSize, weight: selected ? .semibold : .regular, design: .default))
                .fontDesign(.default)
                .foregroundStyle(Color.primary)
        }
        .frame(width: places.card.width, height: places.card.height, alignment: .top)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(theme.name)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("theme-\(theme.name)")
    }

    private func preview(_ places: ThemePreview) -> some View {
        let colors = theme.set(dark: dark).colors
        return Canvas { context, _ in
            func fill(_ rect: CGRect, _ radius: CGFloat, _ color: Color) {
                context.fill(Path(roundedRect: rect, cornerRadius: radius, style: .circular), with: .color(color))
            }
            func star(_ rect: CGRect, stroke: CGFloat, _ color: Color) {
                let path = StarShape().path(in: rect)
                context.fill(path, with: .color(color))
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: stroke, lineCap: .round, lineJoin: .round))
            }
            fill(CGRect(places.box), ThemePreview.boxRadius, Color(css: colors.bgBase))
            // Drawn from its baseline: each font has its own ascent.
            let title = context.resolve(Text(ThemePreview.words).font(.system(size: ThemePreview.titleSize, weight: .bold, design: font.design)).foregroundStyle(Color(css: colors.title)))
            let size = title.measure(in: CGSize(width: places.box.width, height: places.box.height))
            context.draw(title, at: CGPoint(x: places.title.x, y: places.title.y + ThemePreview.titleBaseline - title.firstBaseline(in: size)), anchor: .topLeading)
            for (i, place) in places.rows.enumerated() {
                let row = CGRect(place)
                fill(row, ThemePreview.rowRadius, Color(css: colors.bgRaised))
                fill(CGRect(places.checkbox, in: row), ThemePreview.checkboxRadius, Color(css: colors.fillBase))
                fill(CGRect(places.bars[i], in: row), ThemePreview.barRadius, Color(css: colors.fgPrimary).opacity(ThemePreview.barOpacity))
                if i == 0 {
                    context.fill(RowRibbonShape().path(in: CGRect(places.ribbon, in: row)), with: .color(Color(css: colors.ribbon)))
                    star(CGRect(places.ribbonStar, in: row), stroke: places.ribbonStarStroke, Color(css: colors.onRibbon))
                } else {
                    star(CGRect(places.star, in: row), stroke: places.starStroke, Color(css: colors.fillBase))
                }
            }
        }
    }
}

extension CGRect {
    init(_ box: ThemePreview.Box) { self.init(x: box.x, y: box.y, width: box.width, height: box.height) }
    /// A place in `row`.
    init(_ box: ThemePreview.Box, in row: CGRect) { self.init(x: row.minX + box.x, y: row.minY + box.y, width: box.width, height: box.height) }
}

// MARK: - The design's look, adapted for iPhone

/// The account's colours through the colour system (WxCore's `ColorSystem`):
/// every variable resolved, and the derived colours, as SwiftUI colours by
/// their names in `ColorSet.Colors` (`swatch.bgRaised`, `swatch.onBtn`).
@dynamicMemberLookup
struct Swatch {
    let appearance: WxCore.Appearance
    /// The theme's light or dark set (the `appearance` setting, or the iPhone's own when it's System).
    let colors: ColorSet.Colors

    init(appearance: WxCore.Appearance, systemDark: Bool) {
        self.appearance = appearance
        colors = appearance.colors(systemDark: systemDark)
    }

    private init(appearance: WxCore.Appearance, colors: ColorSet.Colors) { (self.appearance, self.colors) = (appearance, colors) }

    /// For a card floating over the rows (the chat): in dark a step lighter.
    var floating: Swatch { dark ? Swatch(appearance: appearance, colors: appearance.set(systemDark: true).floating.colors) : self }

    /// For what lies over the chat's messages (`ColorSet.Colors.ink`).
    func ink(_ ink: KeyPath<ColorSet.Colors, String>, on color: KeyPath<ColorSet.Colors, String>) -> Color {
        Color(css: colors.ink(colors[keyPath: ink], on: colors[keyPath: color], least: 4.5))
    }

    var dark: Bool { colors.dark }
    /// What to ask iOS for: nothing when following the device (so `colorScheme` stays the device's).
    var colorScheme: ColorScheme? { appearance.mode == .system ? nil : (dark ? .dark : .light) }
    subscript(dynamicMember key: KeyPath<ColorSet.Colors, String>) -> Color { Color(css: colors[keyPath: key]) }
}

extension Session {
    /// Built once per store version and device appearance: views read it many times per row.
    var swatch: Swatch {
        let version = version, systemDark = systemDark
        if let read = swatchRead, read.version == version, read.systemDark == systemDark { return read.swatch }
        let swatch = Swatch(appearance: appearance, systemDark: systemDark)
        swatchRead = (version, systemDark, swatch)
        return swatch
    }
}

/// The account's theme over everything: light or dark to match, its primary as
/// the tint, its font's design.
struct Themed: ViewModifier {
    let swatch: Swatch
    func body(content: Content) -> some View {
        content
            .preferredColorScheme(swatch.colorScheme)
            .tint(swatch.buttons)
            .fontDesign(swatch.appearance.font.design)
    }
}

/// The system's search field (`.searchable`) in the theme's font. SwiftUI hands the field the
/// font only as the app starts: a theme chosen or synced later would leave it in the
/// system's. Set here from the theme, whenever it changes.
struct SearchFieldFont: UIViewRepresentable {
    let design: Font.Design

    final class Marker: UIView {
        var design: Font.Design = .default
        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }
        func apply() {
            guard let window else { return }
            let system: UIFontDescriptor.SystemDesign = switch design {
            case .rounded: .rounded
            case .serif: .serif
            case .monospaced: .monospaced
            default: .default
            }
            func walk(_ view: UIView) {
                // The field's own font (its size and weight as the system chose them) in the theme's design.
                if let field = view as? UISearchTextField, let current = field.font,
                   let descriptor = current.fontDescriptor.withDesign(system),
                   case let font = UIFont(descriptor: descriptor, size: current.pointSize), font.fontName != current.fontName {
                    field.font = font
                    if let placeholder = field.attributedPlaceholder, placeholder.length > 0 {
                        let styled = NSMutableAttributedString(attributedString: placeholder)
                        styled.addAttribute(.font, value: font, range: NSRange(location: 0, length: styled.length))
                        field.attributedPlaceholder = styled
                    }
                }
                view.subviews.forEach(walk)
            }
            walk(window)
        }
    }

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {
        marker.design = design
        // After this update is laid out: the search field may be made in the same pass.
        DispatchQueue.main.async { marker.apply() }
    }
}

/// A finite timeline. A cell rebuilt partway through a move picks up at the same time.
struct ActionFrames<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    let start: Date?
    @ViewBuilder let content: (ActionMotion) -> Content

    var body: some View {
        if let start, !reduced {
            let dates = (0...20).map { start.addingTimeInterval(Double($0) * ActionMotion.duration / 20) }
            TimelineView(.explicit(dates)) { context in
                content(ActionMotion(since: start, now: max(context.date, Date())))
            }
            .transaction { $0.animation = nil }
        } else {
            content(.settled)
        }
    }
}

/// A page item's mark where a to-do's checkbox is (Figma "Text / Notes"): four lines in the
/// checkbox's colour, 2 high and rounded, 5/18 of the box apart, the last 13/18 long.
/// Over them, in the tertiary text colour: the title's line, then how much is on the page (`PagePreview`, in 18ths of the box).
struct PageLines: View {
    let swatch: Swatch
    var preview: [PagePreview.Bar?] = []
    var side: CGFloat = 20

    var body: some View {
        Canvas { context, _ in
            let unit = side / CGFloat(PagePreview.side)
            for (i, width) in PagePreview.widths.enumerated() {
                let y = CGFloat(i * PagePreview.gap) * unit
                context.fill(Path(roundedRect: CGRect(x: 0, y: y, width: CGFloat(width) * unit, height: 2), cornerRadius: 1), with: .color(swatch.fillBase))
                if i < preview.count, let bar = preview[i] {
                    let rect = CGRect(x: CGFloat(bar.x) * unit, y: y, width: CGFloat(bar.width) * unit, height: 2)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(swatch.fgTertiary))
                }
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// The design's checkbox: a soft rounded square, the accent with the icon's X when on.
struct ThemeCheckbox: View {
    let checked: Bool
    let swatch: Swatch
    /// On a selected row (an iPad's open to-do), where an empty one is drawn a little stronger.
    var onSelected = false
    var side: CGFloat = 20
    var start: Date? = nil

    var body: some View {
        ActionFrames(start: checked ? start : nil) { frame in
            ZStack {
                RoundedRectangle(cornerRadius: side * 7 / 24, style: .continuous)
                    .fill(checked ? swatch.solidBase : onSelected ? swatch.fillOnSelected : swatch.fillBase)
                    .scaleEffect(frame.boxScale)
                    .rotationEffect(.degrees(frame.boxTurn))
                if checked {
                    XMark().fill(swatch.onSolid)
                        .scaleEffect(frame.crossScale)
                        .opacity(frame.crossOpacity)
                }
            }
            .frame(width: side, height: side)
        }
    }

    /// The landing page's X, which is the icon's X, on a 24 grid: two arms 3.2
    /// wide crossing at the centre, reaching from 6.27 to 17.73, their square
    /// ends' corners slightly rounded. Each step is a line to a point, or a
    /// curve through a control to it.
    nonisolated struct XMark: Shape {
        static let steps: [(control: (CGFloat, CGFloat)?, to: (CGFloat, CGFloat))] = [
            (nil, (15.15, 6.59)), ((15.47, 6.27), (15.79, 6.59)), (nil, (17.41, 8.21)), ((17.73, 8.53), (17.41, 8.85)), (nil, (14.26, 12)),
            (nil, (17.41, 15.15)), ((17.73, 15.47), (17.41, 15.79)), (nil, (15.79, 17.41)), ((15.47, 17.73), (15.15, 17.41)), (nil, (12, 14.26)),
            (nil, (8.85, 17.41)), ((8.53, 17.73), (8.21, 17.41)), (nil, (6.59, 15.79)), ((6.27, 15.47), (6.59, 15.15)), (nil, (9.74, 12)),
            (nil, (6.59, 8.85)), ((6.27, 8.53), (6.59, 8.21)), (nil, (8.21, 6.59)), ((8.53, 6.27), (8.85, 6.59)), (nil, (12, 9.74)),
        ]

        func path(in r: CGRect) -> Path {
            let s = r.width / 24
            func p(_ pt: (CGFloat, CGFloat)) -> CGPoint { CGPoint(x: r.minX + pt.0 * s, y: r.minY + pt.1 * s) }
            var path = Path()
            for (i, step) in Self.steps.enumerated() {
                if i == 0 { path.move(to: p(step.to)) }
                else if let c = step.control { path.addQuadCurve(to: p(step.to), control: p(c)) }
                else { path.addLine(to: p(step.to)) }
            }
            path.closeSubpath()
            return path
        }
    }
}

/// The design's star (24 grid).
nonisolated struct StarShape: Shape {
    func path(in r: CGRect) -> Path {
        let s = r.width / 24
        var p = Path()
        for (i, (x, y)) in RibbonPath.starGrid.enumerated() {
            let pt = CGPoint(x: r.minX + x * s, y: r.minY + y * s)
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        p.closeSubpath()
        return p
    }
}

/// The ribbon a starred row wears (WxCore's `RibbonPath.rowOutline`): 24 × 39, top corners 1,
/// a notch with curled tips.
nonisolated struct RowRibbonShape: Shape {
    func path(in r: CGRect) -> Path {
        DetailRibbonShape.path(RibbonPath.rowOutline, box: CGSize(width: RibbonPath.rowWidth, height: RibbonPath.rowHeight), in: r)
    }
}

/// The row's star: a plain 19 star
/// centred in the row when not starred; when starred, the 24 × 39 ribbon
/// hanging from the card's top edge with its white star. Both sit on one
/// column 24 wide whose right edge is 8 from the card's (the row places it).
struct ThemeStar: View {
    let starred: Bool
    let swatch: Swatch
    /// On a selected row (an iPad's open to-do), where an empty one is drawn a little stronger.
    var onSelected = false
    /// The row's height (the ribbon hangs from its top; the plain star is centred in it).
    var height: CGFloat = 48
    var start: Date? = nil

    var body: some View {
        let w = RibbonPath.rowWidth, h = RibbonPath.rowHeight
        // The stars are drawn at exact places inside frames that start on whole points: a star's own
        // frame at 2.5, 14.5 (or the ribbon star's at 5.9, 12.4) would be moved to the nearest pixel,
        // half a pixel off at 3x.
        if starred {
            let side = RibbonPath.rowStarSide, o = RibbonPath.rowStarOrigin
            ActionFrames(start: start) { frame in
                ZStack(alignment: .topLeading) {
                    RowRibbonShape().fill(swatch.ribbon)
                        .scaleEffect(x: 1, y: frame.stretch(height: h, room: height - h), anchor: .top)
                        .opacity(frame.clothOpacity)
                    let star = StarIn(rect: CGRect(x: o.x, y: o.y, width: side, height: side), motion: frame)
                    star.fill(swatch.onRibbon)
                        .overlay(star.stroke(swatch.onRibbon, style: StrokeStyle(lineWidth: RibbonPath.rowStarStroke, lineJoin: .round)))
                        .opacity(frame.starOpacity)
                }
                .frame(width: w, height: h)
            }
            .frame(width: w, height: height, alignment: .top)
        } else {
            let side = RibbonPath.rowPlainStar
            let star = StarIn(rect: CGRect(x: (w - side) / 2, y: (height - side) / 2, width: side, height: side))
            let color = onSelected ? swatch.fillOnSelected : swatch.fillBase
            ZStack {
                star.fill(color)
                star.stroke(color, style: StrokeStyle(lineWidth: RibbonPath.rowPlainStroke, lineCap: .round, lineJoin: .round))
            }
            .frame(width: w, height: height)
        }
    }

    /// The design's star in `rect` of the frame it's drawn in (not a frame of its own).
    nonisolated struct StarIn: Shape {
        let rect: CGRect
        var motion = ActionMotion.settled

        func path(in r: CGRect) -> Path {
            let box = rect.offsetBy(dx: r.minX, dy: r.minY)
            let path = StarShape().path(in: box)
            guard motion.starTurn != 0 || motion.starScale != 1 else { return path }
            return path.applying(CGAffineTransform(translationX: box.midX, y: box.midY)
                .rotated(by: motion.starTurn * .pi / 180)
                .scaledBy(x: motion.starScale, y: motion.starScale)
                .translatedBy(x: -box.midX, y: -box.midY))
        }
    }
}

/// A ruled line (the design's empty state, below the last row).
/// The ruled lines below a list's rows: one per empty row slot, on the slot's
/// bottom edge (where the gap between two cards would be), down to the bottom
/// of the screen. `from` is where the rows end, from the top of the list.
struct RuledLines: View {
    let from: CGFloat
    let swatch: Swatch
    /// A row (44 points) and the gap after it (2), as in the list.
    static let pitch: CGFloat = PhoneRow.card + PhoneRow.gap

    /// Whether a tap at `y` (from the top of the list) is on the lines or the
    /// space below the rows, not on a row: past the end of the rows and the gap after the last.
    static func tapIsBelowRows(_ y: CGFloat, rowsEnd: CGFloat?) -> Bool {
        guard let rowsEnd else { return false }
        return y > rowsEnd + PhoneRow.gap
    }

    var body: some View {
        Canvas { context, size in
            var y = from + Self.pitch
            while y < size.height + Self.pitch {
                let line = CGRect(x: 24, y: y - 0.75, width: size.width - 48, height: 1.5)
                context.fill(Capsule().path(in: line), with: .color(swatch.emptyRule))
                y += Self.pitch
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}


/// A count with its icon on a row (subtasks, links, comments): no pill; the icon
/// 4 points from the number, its centre on the number's cap height (the
/// capitals' middle, descenders not counted), as on the Mac.
struct CountChipView: View {
    let symbol: String
    let text: String
    let color: Color
    /// The number's colour, where it isn't the icon's.
    var textColor: Color? = nil
    var bold = false

    var body: some View {
        // The icon beside its number (RowMeta.iconGap); no text: the icon alone (a row short of room).
        HStack(alignment: .firstTextBaseline, spacing: RowMeta.iconGap) {
            WxImage(symbol, size: .iconMeta)
                .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + Self.capHeight / 2 }
            if !text.isEmpty {
                Text(text)
                    .font(.caption.weight(bold ? .bold : .semibold))
                    .monospacedDigit()
                    .foregroundStyle(textColor ?? color)
            }
        }
        .foregroundStyle(color)
    }

    static var capHeight: CGFloat { UIFont.preferredFont(forTextStyle: .caption1).capHeight }
}

/// A screen's big title in the theme's font (the system's large title can't
/// take it); the bar shows the name only once this has scrolled away.
struct ScreenTitle: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.largeTitle.bold())
            .foregroundStyle(color)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A section heading, as the "Completed" one looks ("Lists", a list's name over its to-dos).
/// Settings and signing in keep the system's.
struct Heading: View {
    /// From the screen's edge: 12 in from the cards', which are 16 in (a letter has a little room at its left).
    static let leading: CGFloat = 27.5
    @CurrentSession private var session
    let text: Text
    init(_ text: String) { self.text = Text(LocalizedStringKey(text)) }
    /// Words people wrote (a list's name), shown as they are.
    init(verbatim text: String) { self.text = Text(verbatim: text) }
    var body: some View {
        text.headingStyle(session.swatch)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The chevron after a heading that folds: down while its rows show, right while they're hidden.
/// Pointing down it's 10 across and 8 from the words; it turns around its centre.
struct HeadingArrow: View {
    let open: Bool
    var body: some View {
        WxImage("chevron.right.bold.16", size: 15.25)
            .rotationEffect(.degrees(open ? 90 : 0))
            .padding(.leading, 5.4)
            .accessibilityHidden(true)
    }
}

extension View {
    /// What every section heading looks like: 15 semibold in the buttons' colour, in the case it's written in.
    func headingStyle(_ swatch: Swatch) -> some View {
        font(.subheadline.weight(.semibold)).textCase(nil).foregroundStyle(swatch.buttons)
    }

    /// A heading's place among a list's cards: 24 from the card above to its capitals, 16 from its baseline to the card below.
    /// `underFolded`: right under a folded heading, 32 from that one's baseline to its capitals.
    func headingRoom(underFolded: Bool = false) -> some View {
        frame(maxWidth: .infinity, minHeight: 39, alignment: .leading).padding(.top, underFolded ? 1.5 : 7.5)
    }
}

extension Section where Parent == Heading, Footer == EmptyView, Content: View {
    /// `Section(heading: "Members") { … }`: a section under a `Heading`.
    init(heading: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Heading(heading) })
    }
}

extension View {
    /// The bar's title, shown once the screen's own big title has scrolled away.
    func barTitleWhenScrolled(_ title: String, pushed: Bool = false) -> some View { modifier(BarTitleWhenScrolled(title: title, pushed: pushed)) }
}

/// Whether the title shows in the bar is kept here, not in the screen: a screen that kept
/// it would be made again (every row of the home screen with it) each time it scrolls past.
struct BarTitleWhenScrolled: ViewModifier {
    @Environment(\.inDeck) private var inDeck
    @Environment(\.hasStrip) private var hasStrip
    /// A folding iPhone's list: its bar is only the buttons in the strip, with no room kept for a name (DeckBarTitle has it).
    /// The same in its panes, where the list and the to-do have theirs on the page.
    private var nameless: Bool { hasStrip && (pushed || inDeck || splitNavigation || inCard) }
    @Environment(\.splitNavigation) private var splitNavigation
    @Environment(\.inCard) private var inCard
    let title: String
    /// Over the lists, with its name on the page: not the lists themselves, whose bar has your picture.
    let pushed: Bool
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .navigationTitle(nameless ? "" : title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !nameless { ToolbarItem(placement: .principal) {
                    Text(title).font(.headline).lineLimit(1)
                        .opacity(shown ? 1 : 0)
                        .animation(.easeInOut(duration: 0.15), value: shown)
                        .accessibilityHidden(!shown)
                } }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 44
            } action: { _, past in
                shown = past
            }
    }
}

/// The ruled lines behind a list, following its scroll. The scroll position is
/// kept here, not in the list's view, so scrolling redraws only the lines: a
/// list view that kept it would rebuild every row on every frame. Once the end
/// of the rows is a line below the screen nothing changes, so a long list
/// scrolls without redrawing anything.
struct RuledLinesBehind: ViewModifier {
    let shown: Bool
    let swatch: Swatch
    /// A tap on the lines or the empty space below the rows; nil: nothing.
    var onTapBelowRows: (() -> Void)? = nil
    @State private var rowsEnd: CGFloat?
    /// What's over the list (the status bar, an iPad's header): the rows are measured from behind it, a tap from below it.
    @State private var above: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                min(geometry.contentSize.height - geometry.contentOffset.y, geometry.containerSize.height + RuledLines.pitch)
            } action: { _, bottom in
                rowsEnd = bottom
            }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { above = $0 }
            // Alongside the rows' own taps: one above the end of the rows is theirs.
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                if RuledLines.tapIsBelowRows(tap.location.y + above, rowsEnd: rowsEnd) { onTapBelowRows?() }
            }, including: onTapBelowRows == nil ? .subviews : .all)
            .background {
                // The screen's height, like the scroll view the rows are measured in, but only the rows'
                // width: an iPad's list runs on behind the lists' pane, and its rows don't.
                if shown, let rowsEnd { RuledLines(from: rowsEnd, swatch: swatch).ignoresSafeArea(edges: .vertical) }
            }
    }
}
