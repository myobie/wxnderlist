import Foundation

/// The item detail on an iPhone, drawn for 390 × 844: a full-width sheet under the status bar, larger
/// text, and the navigation at the bottom on glass (Back · a comment capsule
/// with its + · ⋯). What isn't here is in `DetailDesign`. The iPhone draws from these, and bin/ios-check's
/// detail_latest_layout checks them. Text sizes are at the default text size
/// (the phone scales them with Dynamic Type).
public enum PhoneDetail {
    // MARK: The sheet
    /// No navigation bar: the page starts just under the status bar, the full width, to the screen's
    /// bottom, edge to edge like any pushed screen.
    public static let sheetBelowStatusBar = 0.0
    public static let paneInset = 0.0
    public static let cardRadius = 0.0
    /// The scroll view's padding: 12 top and sides, 132 at the bottom (room for the floating navigation).
    public static let cardPadding = 12.0
    public static let topSpacer = 12.0
    public static let scrollBottom = 132.0

    // MARK: Title (a row: checkbox, 12, the title; padded 4 above and below, 6 left, 40 right)
    /// 24 / 30 bold.
    public static let titleSize = 24.0
    public static let titleLine = 30.0
    public static let titlePadding = 4.0
    /// The subtasks' size, 22.
    public static let checkbox = subtaskBox
    public static let checkboxInset = 6.0
    /// The checkbox in the middle of the title's first line.
    public static let checkboxTop = titlePadding + (titleLine - checkbox) / 2
    public static let textInset = checkboxInset + checkbox + 12
    /// A page, link or file has no checkbox: its title and pills start where the checkbox would (the body's edge).
    public static func titleInset(for kind: TaskRecord.Kind) -> Double { kind == .todo ? textInset : checkboxInset }
    public static let titleTrailing = 40.0

    // MARK: Star: hangs from the sheet's top edge, 18 from its right
    public static let ribbonWidth = 26.0
    public static let ribbonHeight = 48.0
    public static let ribbonRight = 18.0
    /// Its star: the row's ribbon star (the 24-grid star in a `RibbonPath.rowStarSide` box,
    /// stroked `rowStarStroke`), the box centred 26 down.
    public static let ribbonStar = RibbonPath.rowStarSide
    public static let ribbonStarCentre = 26.0
    public static let plainStar = 24.0
    public static let plainStarTop = 16.0
    public static let starTarget = (width: 42.0, height: 52.0)

    // MARK: When / Who: 32 tall, radius 10, on c.sub, 14 / 500, 10 under the title, at the title's words
    public static let pillHeight = 32.0
    public static let pillRadius = 10.0
    public static let pillFont = 14.0
    public static let pillGap = 8.0
    public static let pillIconGap = 6.0
    public static let pillIcon = 16.0
    public static let pillAvatar = 22.0
    public static let pillsTop = 10.0
    /// With the first paragraph's 5 above its text: the page starts 18 under the pills.
    public static let pillsBottom = 13.0

    // MARK: The body (inside a 0 6 wrapper)
    public static let bodyInset = 6.0
    /// The item's picture: 220 tall, radius 14, 18 under the pills; its caption 12 in c.doneText, 6 above.
    public static let previewHeight = 220.0
    public static let previewRadius = 14.0
    public static let previewTop = 18.0
    public static let previewBottom = 10.0
    public static let metaFont = 12.0
    public static let metaLine = 16.0
    public static let metaGap = 6.0

    /// Writing: 17 / 25 at the wrapper's edge (the wrapper is the inset; nothing more).
    public static let pageText = 17.0
    public static let pageLine = 25.0
    public static let paragraphInset = 0.0
    public static let paragraphPadding = 5.0
    /// Between paragraphs written in one field (Return starts a paragraph, not a block): the same
    /// 10 as between blocks, padded 5 and 5 (the Mac's 4 and 4 at its smaller text).
    public static let paragraphGap = 2 * paragraphPadding
    public static let heading = 21.0
    public static let headingLine = 27.0
    public static let headingAbove = 12.0
    public static let subheading = 19.0
    public static let subheadingLine = 25.0
    public static let subheadingAbove = 10.0
    public static let listIndent = 29.0
    /// How much further in an item under another is, for each level (`PageText.level`).
    public static let nestIndent = 24.0
    public static let quoteBar = 3.0
    public static let quoteIndent = 12.0
    public static let dividerMargin = 12.0
    /// As the Mac's and the web's (DetailDesign.dividerWeight).
    public static let dividerWeight = DetailDesign.dividerWeight
    public static let codeSize = 15.0
    public static let pageBottom = 24.0

    /// Subtask rows: at least 48 tall, 4 apart, padded 14, radius 12, on c.sub; a 22 box (radius 7), 12 from 17-point words.
    public static let subtaskRow = 48.0
    public static let subtaskGap = 4.0
    public static let subtaskMargin = 8.0
    public static let rowRadius = 12.0
    public static let rowMark = 22.0
    public static let rowMarkRadius = 7.0
    public static let rowMarkInset = 14.0
    public static let subtaskBox = rowMark
    /// A subtask's box under the title's, at the body's edge (a subtask has no background), so its words line up with the title's too: 0 in, 12, the words.
    public static let subtaskBoxInset = 0.0
    public static let subtaskTextInset = subtaskBoxInset + rowMark + 12
    /// Between a row's mark and its words: 12 (a subtask's box, a related row's mark).
    public static let markGap = 12.0
    /// Subtasks in a row are a group, a paragraph of their own: 8 apart (4 above and below each), and
    /// 12 above and below the group, so 17 from the writing around it, against 10 between paragraphs.
    public static let subtaskItemGap = 8.0
    public static let subtaskGroupMargin = 12.0
    public static func subtaskPadding(subtaskAbove: Bool, subtaskBelow: Bool) -> (top: Double, bottom: Double) {
        (subtaskAbove ? subtaskItemGap / 2 : subtaskGroupMargin, subtaskBelow ? subtaskItemGap / 2 : subtaskGroupMargin)
    }

    /// Related items are drawn as subtask rows.
    public static let relatedRow = subtaskRow
    public static let relatedGap = subtaskGap
    public static let relatedMark = rowMark
    public static let relatedLabel = pageText
    public static let relatedBottom = 8.0
    public static let unlinkButton = 26.0

    /// Photos, files and links on the page: two to a row 132 tall, 8 apart; one alone (or an odd last one) 190.
    public static let tileRadius = 12.0
    public static let tilePaired = 132.0
    public static let tileWide = 190.0
    public static let tileGap = 8.0
    public static let wideTileAbove = 12.0
    /// The phone's height for a row of the shared grid (`AttachmentGrid`).
    public static func tileHeight(_ row: AttachmentGrid.Row) -> Double { row.items.count == 2 ? tilePaired : tileWide }

    // MARK: Comments: 26 under the page, a 1 rule, 18, then 16 apart
    public static let commentsAbove = 26.0
    public static let commentsRuleGap = 18.0
    public static let commentGap = 16.0
    public static let commentAvatar = 28.0
    public static let commentAvatarGap = 10.0
    public static let commentText = 16.0
    public static let commentLine = 22.0
    public static let commentMeta = 13.0
    public static let commentMetaLine = 16.0
    public static let commentMetaGap = 3.0

    // MARK: The newest comment's bubble: a glass capsule 10 above the navigation, as wide as it
    public static let bubbleHeight = 52.0
    public static let bubbleRadius = bubbleHeight / 2
    public static let bubbleAvatar = 32.0
    public static let bubbleAbove = navAbove + navControl + navGap
    public static let bubbleText = 15.0
    public static let bubbleTextLine = 20.0
    public static let bubbleBadge = 36.0

    // MARK: Navigation at the bottom, on glass: Back · the comment capsule (its + at the end) · ⋯
    // Where and how big the system puts its own bottom search field (the Home screen's, iOS 26):
    // 48 tall, 28 from the screen's sides and bottom. Every bottom bar matches its height and bottom: the list's (Back, the add
    // field, ×) and the to-do's (Back, the comment capsule, ⋯, ×).
    public static let navAbove = 28.0
    /// From the screen's sides: 16, so every bar is at least as wide as the rows above it (a list's
    /// rows are 16 in, a to-do's 18). (The Home screen's own
    /// search field stays 28 in: iOS draws it.)
    public static let navSide = 16.0
    /// On the keyboard, the bars are wider: 9 from the screen's sides, halfway between its edge and
    /// a to-do's writing (18 in), closer to the keyboard's own keys.
    public static let navSideAboveKeyboard = 9.0
    public static func navSide(writing: Bool) -> Double { writing ? navSideAboveKeyboard : navSide }
    public static let navGap = 10.0
    /// The search field's 48.
    public static let navControl = 48.0
    /// How far a bottom bar sits from the bottom of the safe area while no keyboard is up: 28 from
    /// the screen's bottom, so into the home indicator's room (34 on a phone with one: -6).
    public static func navBottom(homeIndicator: Double) -> Double { navAbove - homeIndicator }
    /// How far a bottom bar sits above the keyboard while writing: the list's add field's 6, for
    /// every bar and its ×.
    public static let navAboveKeyboard = 6.0
    public static let navFieldLeading = 20.0
    public static let navFieldTrailing = 7.0
    public static let navPlus = 28.0
    public static let navSend = 32.0
    /// The comment's one line (17 type, 22 tall) in the middle of the capsule.
    public static let navFieldVertical = (navControl - 22) / 2
    public static let fieldText = 17.0

    /// What a finger needs (Apple's 44 points).
    public static let touch = DetailDesign.touch

    /// The line under a comment (the same words everywhere).
    public static func commentMeta(author: String, time: String, edited: Bool) -> String {
        DetailDesign.commentMeta(author: author, time: time, edited: edited)
    }
}

/// The iPhone's ribbon in the to-do: 26 × 48, top corners 2, a 6 notch.
extension RibbonPath {
    /// "M0,2 Q0,0 2,0 L24,0 Q26,0 26,2 L26,46 Q26,48 24.18,47.16 L13,42 L1.82,47.16 Q0,48 0,46 Z".
    public static let phoneOutline: [Segment] = [
        .move(0, 2), .quad(0, 0, 2, 0), .line(24, 0), .quad(26, 0, 26, 2), .line(26, 46),
        .quad(26, 48, 24.18, 47.16), .line(13, 42), .line(1.82, 47.16), .quad(0, 48, 0, 46), .close,
    ]
}

/// The ribbon on a starred iPhone row (24 × 39): hangs
/// from the card's top edge, its right edge 8 from the card's, top corners 1,
/// a notch 5 deep whose tips curl round. The plain star (19, the 24 star
/// scaled) sits centred on the same column, 20 from the card's right edge.
extension RibbonPath {
    public static let rowWidth = 24.0
    public static let rowHeight = 39.0
    /// From the card's right edge to the ribbon's.
    public static let rowInset = 8.0
    /// The design's path: the top corners are cubics pulled
    /// tight to the corner (controls at the corner and halfway along the top), squarer than a
    /// quadratic through the corner; the notch's curled tips.
    public static let rowOutline: [Segment] = [
        .move(0, 1), .cubic(0, 0, 0.5, 0, 1, 0), .line(23, 0), .cubic(23.5, 0, 24, 0, 24, 1), .line(24, 37),
        .cubic(24, 38.3333, 23.3833, 38.7433, 22.15, 38.23), .line(12, 34), .line(1.85, 38.23),
        .cubic(0.616667, 38.7433, 0, 38.3333, 0, 37), .close,
    ]
    /// The star on it: the 24-grid star drawn in a box this wide, from here
    /// (its points land on 12, 14.2 at the top; 6, 18.6 and 18, 18.6 at the arms),
    /// filled and stroked 0.99 with round joins.
    public static let rowStarSide = 24 * (11.9938 / 18.2)
    public static let rowStarOrigin = (x: 11.998 - 12 * (11.9938 / 18.2), y: 14.1952 - 2.8 * (11.9938 / 18.2))
    public static let rowStarStroke = 0.9885
    /// The plain star when not starred: 19, filled and stroked 1.425 (round caps and joins).
    public static let rowPlainStar = 19.0
    public static let rowPlainStroke = 1.425
}

/// A theme's card in Settings ▸ Appearance: a small list in the theme's colours with its name
/// under it. The Mac, the iPhone and the web draw these same places (fixtures/theme-preview.json),
/// in points, y down; only the size differs.
public struct ThemePreview: Codable, Equatable, Sendable {
    public struct Box: Codable, Equatable, Sendable {
        public let x, y, width, height: Double
        public init(_ x: Double, _ y: Double, _ width: Double, _ height: Double) { (self.x, self.y, self.width, self.height) = (x, y, width, height) }
    }

    /// The whole card, its name included.
    public let card: Box
    /// The preview: `bg.base`.
    public let box: Box
    /// "Groceries", in the chosen font (or the theme's own) and its title colour.
    public let title: Box
    /// Three to-dos (`bg.raised`), in the box.
    public let rows: [Box]
    /// In a row: its empty checkbox, and its title as a bar (one per row).
    public let checkbox: Box
    public let bars: [Box]
    /// In the first row, which is starred: the ribbon and the star on it.
    public let ribbon, ribbonStar: Box
    /// In the other two: the plain star (the box its 24 grid is drawn in).
    public let star: Box

    enum CodingKeys: String, CodingKey { case card, box, title, rows, checkbox, bars, ribbon, ribbonStar = "ribbon_star", star }

    init(width: Double, height: Double, boxHeight: Double, titleHeight: Double, rows ys: [Double], bars: [Double]) {
        let row = width - 16, column = row - 15
        card = Box(0, 0, width, height)
        box = Box(0, 0, width, boxHeight)
        title = Box(8, 8, 68, titleHeight)
        rows = ys.map { Box(8, $0, row, 20) }
        checkbox = Box(5, 5, 10, 10)
        self.bars = bars.map { Box(22, 8, $0, 4) }
        ribbon = Box(column, 0, 11, 17)
        ribbonStar = Box(column + 2, 6, 7, 7)
        star = Box(column + 1, 5, 9, 9)
    }

    /// The Mac's, and a wide web page's.
    public static let mac = ThemePreview(width: 118, height: 120, boxHeight: 100, titleHeight: 14, rows: [26, 49, 72], bars: [44, 60, 36])
    /// The iPhone's, and a narrow web page's.
    public static let phone = ThemePreview(width: 157, height: 122, boxHeight: 102, titleHeight: 16, rows: [28, 51, 74], bars: [60, 84, 48])

    /// The title's words, size (bold) and baseline, down from the title's top.
    public static let words = "Groceries"
    public static let titleSize = 14.0
    public static let titleBaseline = 12.0
    public static let boxRadius = 10.0
    public static let rowRadius = 5.0
    public static let checkboxRadius = 3.0
    public static let barRadius = 2.0
    /// Of `fg.primary`.
    public static let barOpacity = 0.79
    /// A card that isn't chosen has a faint inner line, the same in every theme.
    public static let lineWidth = 1.0
    public static func line(dark: Bool) -> String { dark ? "rgba(255,255,255,0.08)" : "rgba(0,0,0,0.04)" }
    /// The chosen card's inner ring, in the theme's `ribbon`.
    public static let ringWidth = 2.0
    public static let nameGap = 5.0
    public static let nameSize = 12.0
    /// Between cards, both ways.
    public static let gridGap = 12.0
    /// Two of the iPhone's cards beside each other.
    public static let phoneGridWidth = phone.card.width * 2 + gridGap
    /// The room around those two in a settings card this wide: the same above and below as at the
    /// sides. On an iPad, where the sides are far away, no more than 44 above and below.
    public static func phoneGridEdge(in width: Double) -> Double { min(44, max(0, (width - phoneGridWidth) / 2)) }
    /// The stars' outlines, as on a list's rows, at these sizes.
    public var ribbonStarStroke: Double { RibbonPath.rowStarStroke * ribbonStar.width / RibbonPath.rowStarSide }
    public var starStroke: Double { RibbonPath.rowPlainStroke * star.width / RibbonPath.rowPlainStar }
}
