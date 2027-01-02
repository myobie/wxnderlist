import Foundation

/// The item detail's measures, in
/// points: one set of measures the clients draw from, so the iPhone's detail
/// and its check (bin/ios-check detail_latest_layout) agree on every number.
/// Text sizes are at the default text size; the iPhone scales them with
/// Dynamic Type. Where a finger needs more (44 points to touch), the phone
/// keeps what's drawn and makes only the touch area bigger, or says so here.
public enum DetailDesign {
    // MARK: The card
    public static let paneInset = 12.0
    public static let cardRadius = 16.0
    public static let cardPadding = 12.0
    /// The space above the title inside the scrolling part.
    public static let topSpacer = 12.0

    // MARK: Title
    public static let titleSize = 18.0
    public static let titleLine = 24.0
    public static let titlePadding = 4.0
    /// Where the title's text starts: everything else that lines up with it (pills, subtasks' text) does too.
    public static let textInset = 38.0
    /// Room on the right for the star.
    public static let titleTrailing = 40.0
    public static let checkbox = 20.0
    /// The checkbox (or a non-to-do's icon) from the title block's top-left.
    public static let checkboxInset = 6.0
    /// Where the title and When/Who start for this kind. Only a to-do has a checkbox: a page,
    /// link or file has nothing in front of its title, so its words take the
    /// checkbox's room and start at its left edge, the page's writing's edge.
    public static func titleInset(for kind: TaskRecord.Kind) -> Double { kind == .todo ? textInset : checkboxInset }

    // MARK: Star
    public static let ribbonWidth = 26.0
    public static let ribbonHeight = 51.0
    /// The ribbon's notch: its apex, and where its tails start.
    public static let ribbonNotchApex = 46.1
    public static let ribbonTails = 49.0
    public static let ribbonCorner = 1.6
    /// The ribbon star's width with its stroke: the row's star (12 between its points, plus its 0.99 stroke).
    public static let ribbonStar = 13.0
    public static let ribbonStarCentre = 27.0
    public static let plainStar = 24.0
    public static let plainStarTop = 16.0
    /// The star button: 24 wide, its right edge 16 from the card's right edge.
    public static let starButton = 24.0
    public static let starRight = 16.0
    /// The plain star's centre line, from the card's right edge (the button's centre).
    public static let starCentreFromRight = 28.0
    /// The ribbon's right edge, from the card's right edge (it hangs 16 in, like the button).
    public static let ribbonRight = 16.0

    // MARK: One left edge
    /// Every block (related rows, subtasks, link and file blocks, a preview, the
    /// latest comment's bubble, the controls) starts at the content's left edge
    /// (the card's 12 padding) and ends at its right; only the Mac page's subtask rows reach 3
    /// past it on each side (the design's margin -3px), so their box is 10 from each edge.
    /// Inside them, marks share one column and words another:
    /// a mark's centre 16 from the content's edge (the title's 20 checkbox at 6,
    /// a row's 18 box at 7), words at 38 (`textInset`), the page's writing at 7.
    public static let markCentre = 16.0
    /// A row's mark (a subtask's box, a related item's box, page lines or tile): 18, 7 into the row.
    public static let rowMark = 18.0
    public static let rowMarkInset = 7.0
    public static let rowMarkRadius = 5.25
    /// How far a subtask's box on the page takes the pointer, from its row's start: 18 past its
    /// centre, up to where the title's words begin to come. A click there ticks it and the pointer
    /// there is the arrow (it was the text cursor, though nothing is typed there); past it is
    /// the title, typed in.
    public static let subtaskBoxReach = markCentre + 18
    public static func isOnSubtaskBox(x: Double) -> Bool { x < subtaskBoxReach }

    // MARK: When / Who pills
    public static let pillHeight = 28.0
    public static let pillRadius = 8.0
    public static let pillFont = 13.0
    public static let pillGap = 8.0
    public static let pillIconGap = 6.0
    public static let pillIcon = 16.0
    public static let pillAvatar = 18.0
    public static let pillsTop = 4.0
    public static let pillsBottom = 20.0

    // MARK: Preview (file, photo, link items)
    public static let previewHeight = 170.0
    public static let previewRadius = 10.0
    public static let previewBottom = 10.0
    public static let metaFont = 12.0
    public static let metaLine = 16.0
    public static let metaGap = 6.0

    // MARK: Related items
    /// 38 in the design; 44 on a phone (a row is a touch target).
    public static let relatedRow = 38.0
    public static let relatedGap = 2.0
    /// Related rows are subtask rows: the same 18 mark at 7, words at 38 in the page's 14.
    public static let relatedMark = rowMark
    public static let relatedLabel = pageText
    public static let unlinkButton = 26.0
    public static let relatedBottom = 8.0

    // MARK: The page
    public static let pageText = 14.0
    public static let pageLine = 21.0
    public static let paragraphInset = 7.0
    public static let paragraphPadding = 4.0
    public static let heading = 17.0
    public static let headingLine = 22.0
    public static let headingAbove = 12.0
    public static let subheading = 15.0
    public static let subheadingLine = 20.0
    public static let subheadingAbove = 10.0
    public static let listIndent = 29.0
    public static let quoteBar = 3.0
    public static let quoteIndent = 12.0
    public static let dividerMargin = 12.0
    /// A page's divider ("---"): this thick, in the colour system's `pageRule` (at least 1.6:1 from
    /// the page), the same on the Mac, the iPhone and the web (fixtures/detail_design.json).
    public static let dividerWeight = 1.5
    public static let codeSize = 12.5
    /// 38 in the design; 44 on a phone.
    public static let subtaskRow = 38.0
    public static let subtaskBox = rowMark
    public static let subtaskBoxInset = rowMarkInset
    public static let subtaskTextInset = textInset
    public static let subtaskGap = 2.0
    public static let subtaskMargin = 6.0
    public static let rowRadius = 10.0
    public static let pageBottom = 24.0

    // MARK: Comments
    public static let commentsAbove = 12.0
    public static let commentsRuleGap = 16.0
    public static let commentGap = 18.0
    public static let commentAvatar = 20.0
    public static let commentAvatarGap = 8.0
    public static let commentText = 13.5
    public static let commentLine = 19.0
    public static let commentMeta = 11.0
    public static let commentMetaLine = 14.0
    public static let bubbleHeight = 46.0
    public static let bubbleRadius = 11.0
    public static let bubbleAvatar = 24.0

    // MARK: Controls (+ / comment / ⋯)
    // The Mac and the web draw the design's: 40 tall, radius 10, in the card.
    // The iPhone has its own navigation at the bottom, on glass (`PhoneDetail`).
    public static let control = 40.0
    public static let controlRadius = 10.0
    public static let controlGap = 12.0
    public static let controlsAbove = 10.0
    public static let fieldLeading = 16.0
    public static let fieldTrailing = 6.0
    public static let fieldText = 14.0

    /// What a finger needs (Apple's 44 points).
    public static let touch = 44.0

    /// The line under a comment: "Ann · 5 minutes ago", "· edited" when it was.
    public static func commentMeta(author: String, time: String, edited: Bool) -> String {
        [author, time.isEmpty ? nil : time, edited ? "edited" : nil].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The starred ribbon, in its 26 × 51 box (y down):
/// outer top corners rounded 1.6, the tails' tips rounded from 49.2 to the
/// bottom, the notch's apex at 46.1; its star (about 12 wide) centred 27 down.
/// The Mac, the iPhone and the web (an SVG path) draw these same points.
public enum RibbonPath {
    public enum Segment: Equatable, Sendable {
        case move(Double, Double)
        case line(Double, Double)
        /// A quadratic curve: its control point, then where it ends.
        case quad(Double, Double, Double, Double)
        /// A cubic curve: its two control points, then where it ends.
        case cubic(Double, Double, Double, Double, Double, Double)
        case close
    }

    /// The design's star on its 24 grid (y down), for every size the apps and widgets draw.
    public static let starGrid: [(Double, Double)] = [
        (12, 2.8), (14.8, 8.6), (21.1, 9.5), (16.5, 13.9), (17.6, 20.2),
        (12, 17.2), (6.4, 20.2), (7.5, 13.9), (2.9, 9.5), (9.2, 8.6),
    ]

    /// The cloth (fixtures/detail_design.json has it as SVG, as the web draws it).
    public static let outline: [Segment] = [
        .move(0, 1.6), .quad(0, 0, 1.6, 0), .line(24.4, 0), .quad(26, 0, 26, 1.6), .line(26, 49.2),
        .quad(26, 51, 24.4, 50.4), .line(13, 46.1), .line(1.6, 50.4), .quad(0, 51, 0, 49.2), .close,
    ]

    /// The star: the row's ribbon star (the design's 24-grid star at `rowStarSide`, filled and
    /// stroked `rowStarStroke` with round joins), centred on the ribbon, its top point 21.2 down.
    /// Points rounded to 0.01.
    public static let star: [(Double, Double)] = [
        (13, 21.2), (14.85, 25.02), (19, 25.62), (15.97, 28.51), (16.69, 32.67),
        (13, 30.69), (9.31, 32.67), (10.03, 28.51), (7, 25.62), (11.15, 25.02),
    ]
    public static let starStroke = rowStarStroke

    /// The outline as SVG path data (what the web draws).
    public static var svg: String { svg(outline) }

    /// Segments as SVG path data.
    public static func svg(_ segments: [Segment]) -> String {
        func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }
        return segments.map {
            switch $0 {
            case .move(let x, let y): "M\(n(x)) \(n(y))"
            case .line(let x, let y): "L\(n(x)) \(n(y))"
            case .quad(let cx, let cy, let x, let y): "Q\(n(cx)) \(n(cy)) \(n(x)) \(n(y))"
            case .cubic(let ax, let ay, let bx, let by, let x, let y): "C\(n(ax)) \(n(ay)) \(n(bx)) \(n(by)) \(n(x)) \(n(y))"
            case .close: "Z"
            }
        }.joined()
    }

    /// The star as SVG path data.
    public static var starSVG: String {
        func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }
        return star.enumerated().map { i, p in (i == 0 ? "M" : "L") + "\(n(p.0)) \(n(p.1))" }.joined() + "Z"
    }
}

/// Photos, files and links on a page: one alone is full width; more go two to
/// a row, and an odd last one is full width (lower than one alone).
public enum AttachmentGrid {
    public struct Row: Equatable, Sendable {
        /// Indexes of the attachments in this row (one or two).
        public let items: [Int]
        public let height: Double
    }

    public static let alone = 170.0
    public static let paired = 104.0
    public static let wideLast = 130.0
    public static let rowGap = 12.0
    public static let columnGap = 10.0

    public static func rows(_ count: Int) -> [Row] {
        guard count > 0 else { return [] }
        if count == 1 { return [Row(items: [0], height: alone)] }
        return stride(from: 0, to: count, by: 2).map { i in
            i + 1 < count ? Row(items: [i, i + 1], height: paired) : Row(items: [i], height: wideLast)
        }
    }

    /// Where a tile sits in its row of the grid: its column (0 or 1) of `columns` (1 or 2).
    public struct Slot: Equatable, Sendable {
        public let column: Int
        public let columns: Int
        public init(column: Int, columns: Int) {
            self.column = column
            self.columns = columns
        }
    }

    /// A page's lines in order, whether each is a tile (a file or a web link): each run of
    /// tiles next to each other becomes `rows`; anything else (writing, a subtask, a divider)
    /// ends the run and gets nil.
    public static func slots(_ isTile: [Bool]) -> [Slot?] {
        var out = [Slot?](repeating: nil, count: isTile.count)
        var i = 0
        while i < isTile.count {
            guard isTile[i] else { i += 1; continue }
            var end = i
            while end < isTile.count, isTile[end] { end += 1 }
            for row in rows(end - i) {
                for (column, item) in row.items.enumerated() { out[i + item] = Slot(column: column, columns: row.items.count) }
            }
            i = end
        }
        return out
    }
}

/// Comments start below the fold: a spacer pushes them just under what shows,
/// and until they're scrolled into view only the newest one shows, in a bubble
/// above the controls.
public enum CommentsFold {
    /// Whether a measured length moved enough to keep: half a point or more. On a screen of 3 pixels
    /// a point, a third isn't exact, so a length measured again can differ in its last digit
    /// (133.66666666666663, then …669); keeping that redraws, which measures it again, for ever
    /// (the detail on an iPhone Duo, Dec 23).
    public static func moved(_ old: Double, _ new: Double) -> Bool {
        old.isInfinite || new.isInfinite ? old != new : abs(new - old) >= 0.5
    }

    /// The space before the comments, so they start where the visible part ends.
    public static func spacer(visible: Double, above: Double) -> Double {
        max(0, visible - above)
    }

    /// Whether the newest comment's bubble shows: there are comments, and their top is below what shows.
    public static func bubbleShows(count: Int, commentsTop: Double, visibleBottom: Double) -> Bool {
        count > 0 && commentsTop >= visibleBottom - 1
    }
}

/// The list's name after When and Who, in an iPhone's open item: only when it was opened from somewhere
/// other than its own list (a smart list, a search, another item), where nothing else says which list it's in.
public enum ListPill {
    /// At least this much of it shows (its icon and a few letters) beside When and Who; with less room it goes under them.
    public static let least = 96.0
    /// The same on the Mac and a wide web page, where the pills' text is smaller.
    public static let leastOnMac = 72.0

    /// `under`: the list at the start of the path the item is open in, nil for a smart list or a search.
    /// `open`: whether the path has anything (it's empty while the item slides away to the home screen).
    public static func shows(itemList: String, under list: String?, open: Bool) -> Bool { open && list != itemList }

    /// Where it goes and how wide it is: `pills` is how wide When and Who are (they never move or shrink for it),
    /// `natural` how wide it would like to be, `width` the row's.
    public static func place(pills: Double, natural: Double, width: Double, gap: Double, least: Double = ListPill.least) -> (below: Bool, width: Double) {
        let left = width - pills - gap
        return left >= min(natural, least) ? (false, min(natural, left)) : (true, min(natural, width))
    }

    /// Whether it goes under When and Who where only its drawn width is known (Android): one that took all the
    /// room beside them may want more. `drawn` is how wide it was last drawn, beside them or under them.
    public static func below(pills: Double, drawn: Double, width: Double, gap: Double) -> Bool {
        let cut = drawn >= width - pills - gap - 0.5
        return place(pills: pills, natural: cut ? .infinity : drawn, width: width, gap: gap).below
    }
}
