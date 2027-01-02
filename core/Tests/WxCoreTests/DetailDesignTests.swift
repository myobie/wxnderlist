import Foundation
import Testing
@testable import WxCore

/// The detail's rules that aren't just numbers: how attachments on a
/// page tile, where comments start, the When pill's colour, the comment line.
struct DetailDesignTests {
    /// The measured lengths the detail keeps: a change in the last digit isn't one (it redrew for ever).
    @Test func aMeasuredLengthMovesByHalfAPointOrMore() {
        #expect(!CommentsFold.moved(133.66666666666663, 133.66666666666669))
        #expect(!CommentsFold.moved(120, 120.4))
        #expect(CommentsFold.moved(120, 120.5))
        #expect(CommentsFold.moved(133.66666666666663, 253.66666666666663))
        #expect(CommentsFold.moved(.infinity, 357))
        #expect(!CommentsFold.moved(.infinity, .infinity))
        #expect(CommentsFold.moved(0, 42))
    }

    @Test func oneAttachmentIsFullWidthAndTall() {
        #expect(AttachmentGrid.rows(0) == [])
        #expect(AttachmentGrid.rows(1) == [.init(items: [0], height: 170)])
    }

    @Test func moreGoTwoToARowAndAnOddLastOneIsWide() {
        #expect(AttachmentGrid.rows(2) == [.init(items: [0, 1], height: 104)])
        #expect(AttachmentGrid.rows(3) == [.init(items: [0, 1], height: 104), .init(items: [2], height: 130)])
        #expect(AttachmentGrid.rows(4) == [.init(items: [0, 1], height: 104), .init(items: [2, 3], height: 104)])
        #expect(AttachmentGrid.rows(5).map(\.items) == [[0, 1], [2, 3], [4]])
        #expect(AttachmentGrid.rows(5).last?.height == 130)
    }

    @Test func tilesNextToEachOtherPairUpAndAnythingElseEndsTheRun() {
        let alone = AttachmentGrid.Slot(column: 0, columns: 1)
        let left = AttachmentGrid.Slot(column: 0, columns: 2)
        let right = AttachmentGrid.Slot(column: 1, columns: 2)
        #expect(AttachmentGrid.slots([]) == [])
        #expect(AttachmentGrid.slots([false, true, false]) == [nil, alone, nil])
        #expect(AttachmentGrid.slots([true, true]) == [left, right])
        #expect(AttachmentGrid.slots([true, true, true]) == [left, right, alone])
        // Writing between tiles starts a new grid: the tile after it isn't paired with the one before.
        #expect(AttachmentGrid.slots([true, false, true, true, true, true]) == [alone, nil, left, right, left, right])
    }

    @Test func commentsStartWhereTheVisiblePartEnds() {
        // A short page: the comments are pushed to just below what shows.
        #expect(CommentsFold.spacer(visible: 600, above: 250) == 350)
        // A page taller than the screen: no space added.
        #expect(CommentsFold.spacer(visible: 600, above: 900) == 0)
    }

    @Test func theNewestCommentsBubbleShowsUntilTheCommentsAreInView() {
        #expect(CommentsFold.bubbleShows(count: 2, commentsTop: 600, visibleBottom: 600))
        #expect(!CommentsFold.bubbleShows(count: 2, commentsTop: 500, visibleBottom: 600))
        #expect(!CommentsFold.bubbleShows(count: 0, commentsTop: 900, visibleBottom: 600))
    }

    @Test func theLineUnderAComment() {
        #expect(DetailDesign.commentMeta(author: "Ann", time: "just now", edited: false) == "Ann · just now")
        #expect(DetailDesign.commentMeta(author: "Ann", time: "5 minutes ago", edited: true) == "Ann · 5 minutes ago · edited")
        // No time yet (a comment whose id has no time): just who.
        #expect(DetailDesign.commentMeta(author: "Ann", time: "", edited: false) == "Ann")
    }

    struct Shared: Decodable {
        struct Ribbon: Decodable { let width, height, right: Double; let path, star: String }
        struct Columns: Decodable {
            let block_left, mark_centre, row_mark, row_mark_inset, text, item_text, writing, row_height, row_text_size: Double
        }
        struct Divider: Decodable { let weight, margin: Double; let colour: String }
        let ribbon: Ribbon
        let columns: Columns
        let divider: Divider
    }

    /// A page's divider is as thick, and as far from what's around it, on the Mac and the iPhone
    /// (and the web: detail_page_test), in the colour system's pageRule.
    @Test func dividersAreTheSameWeightOnEveryClient() throws {
        let d = try Fixtures.load("detail_design.json", as: Shared.self).divider
        #expect(DetailDesign.dividerWeight == d.weight && PhoneDetail.dividerWeight == d.weight)
        #expect(DetailDesign.dividerMargin == d.margin && PhoneDetail.dividerMargin == d.margin)
        #expect(Theme.named("Classic").set(dark: false).colors.derived[d.colour] != nil)
    }

    @Test func theRibbonIsTheDesignsShapeOnEveryClient() throws {
        let shared = try Fixtures.load("detail_design.json", as: Shared.self)
        #expect(RibbonPath.svg == shared.ribbon.path)
        #expect(RibbonPath.starSVG == shared.ribbon.star)
        #expect(DetailDesign.ribbonWidth == shared.ribbon.width && DetailDesign.ribbonHeight == shared.ribbon.height)
        #expect(DetailDesign.ribbonRight == shared.ribbon.right)
        // The notch: its apex at 46.1 in the middle; the tails' tips reach 49–51.
        #expect(RibbonPath.outline.contains(.line(13, DetailDesign.ribbonNotchApex)))
        #expect(RibbonPath.outline.contains(.line(26, 49.2)) && RibbonPath.outline.contains(.quad(26, 51, 24.4, 50.4)))
        // Top corners 1.6.
        #expect(Array(RibbonPath.outline.prefix(2)) == [.move(0, DetailDesign.ribbonCorner), .quad(0, 0, DetailDesign.ribbonCorner, 0)])
        // The star: about 12 wide, centred across the ribbon and about 27 down.
        let xs = RibbonPath.star.map(\.0), ys = RibbonPath.star.map(\.1)
        let width = xs.max()! - xs.min()! + RibbonPath.starStroke
        #expect(abs(width - DetailDesign.ribbonStar) < 0.5)
        #expect(abs((xs.max()! + xs.min()!) / 2 - 13) < 0.01)
        #expect(abs((ys.max()! + ys.min()!) / 2 - DetailDesign.ribbonStarCentre) < 0.3)
    }

    @Test func marksShareAColumnAndWordsAnother() throws {
        let c = try Fixtures.load("detail_design.json", as: Shared.self).columns
        typealias D = DetailDesign
        // The title's 20 checkbox and a row's 18 box (subtask or related) share a centre.
        #expect(D.checkboxInset + D.checkbox / 2 == c.mark_centre)
        #expect(D.rowMarkInset + D.rowMark / 2 == c.mark_centre)
        #expect(D.subtaskBoxInset == c.row_mark_inset && D.subtaskBox == c.row_mark)
        // Related rows are drawn as subtask rows: the same mark, words, size and height.
        #expect(D.relatedMark == D.subtaskBox && D.relatedLabel == D.pageText && D.relatedLabel == c.row_text_size)
        #expect(D.relatedRow == D.subtaskRow && D.subtaskRow == c.row_height)
        // Words: the title's, pills', subtasks' and related rows' at 38; writing at 7 (the boxes' left).
        #expect(D.textInset == c.text && D.subtaskTextInset == c.text)
        #expect(D.paragraphInset == c.writing && D.paragraphInset == D.rowMarkInset)
    }

    @Test func onlyAToDoHasACheckboxBeforeItsTitle() throws {
        let c = try Fixtures.load("detail_design.json", as: Shared.self).columns
        #expect(DetailDesign.titleInset(for: .todo) == c.text)
        for kind in [TaskRecord.Kind.page, .link, .file] {
            // No checkbox or icon: the words start at the checkbox's left edge, on the iPhone too.
            #expect(DetailDesign.titleInset(for: kind) == c.item_text && DetailDesign.titleInset(for: kind) == DetailDesign.checkboxInset, "\(kind)")
            #expect(PhoneDetail.titleInset(for: kind) == PhoneDetail.checkboxInset && PhoneDetail.checkboxInset == PhoneDetail.bodyInset, "\(kind)")
        }
        #expect(PhoneDetail.titleInset(for: .todo) == PhoneDetail.textInset)
    }
}

/// The iPhone's detail (PhoneDetail).
@Suite struct PhoneDetailTests {
    typealias P = PhoneDetail

    @Test func theRibbonIsTheBoardsPath() {
        #expect(RibbonPath.svg(RibbonPath.phoneOutline)
                == "M0 2Q0 0 2 0L24 0Q26 0 26 2L26 46Q26 48 24.18 47.16L13 42L1.82 47.16Q0 48 0 46Z")
        #expect(P.ribbonWidth == 26 && P.ribbonHeight == 48 && P.ribbonRight == 18)
        // Its star: the 24 star at 0.72, centred 26 down.
        #expect(P.ribbonStar == RibbonPath.rowStarSide && P.ribbonStarCentre == 26)
    }

    /// The row's ribbon and star, as the design has them.
    @Test func theRowRibbonIsTheDesigns() {
        // The design's path (M0 1.0001C0 -9.57e-05 0.500109 0 1 0H23C23.5 0 24 0 24 1.0001V37C24 38.3333
        // 23.3833 38.7433 22.15 38.23L12 34L1.85 38.23C0.616667 38.7433 0 38.3333 0 37V1.0001Z), to 4 places.
        #expect(RibbonPath.svg(RibbonPath.rowOutline)
                == "M0 1C0 0 0.5 0 1 0L23 0C23.5 0 24 0 24 1L24 37C24 38.3333 23.3833 38.7433 22.15 38.23L12 34L1.85 38.23C0.616667 38.7433 0 38.3333 0 37Z")
        #expect(RibbonPath.rowWidth == 24 && RibbonPath.rowHeight == 39 && RibbonPath.rowInset == 8)
        // The 24 star (every client's StarShape), drawn in the row star's box, lands on the design's points.
        let star24: [(Double, Double)] = [(12, 2.8), (14.8, 8.6), (21.1, 9.5), (16.5, 13.9), (17.6, 20.2), (12, 17.2), (6.4, 20.2), (7.5, 13.9), (2.9, 9.5), (9.2, 8.6)]
        let design: [(Double, Double)] = [(11.998, 14.1952), (13.8432, 18.0174), (17.9949, 18.6105), (14.9635, 21.5101), (15.6884, 25.6618),
                                         (11.998, 23.6848), (8.3076, 25.6618), (9.0325, 21.5101), (6.0011, 18.6105), (10.1528, 18.0174)]
        let s = RibbonPath.rowStarSide / 24, o = RibbonPath.rowStarOrigin
        for (p, f) in zip(star24, design) {
            #expect(abs(o.x + p.0 * s - f.0) < 0.06 && abs(o.y + p.1 * s - f.1) < 0.06, "\(p) → \(f)")
        }
        // The plain star: the 24 star at 19 (its top point 9.5, 2.2167), centred on the ribbon's column.
        #expect(abs(2.8 * RibbonPath.rowPlainStar / 24 - 2.2167) < 0.001)
        #expect(abs(RibbonPath.rowPlainStroke - 1.5 * RibbonPath.rowPlainStar / 20) < 1e-9)
    }

    @Test func columnsAndRows() {
        // The title row: 6 in, a 22 checkbox (the subtasks' size), 12, the words (where the pills start too).
        #expect(P.textInset == 40 && P.checkbox == P.subtaskBox)
        // Subtasks: a 22 box at the body's edge, 12, then the words; related rows 48 tall, 17-point words.
        #expect(P.subtaskTextInset == 0 + 22 + 12)
        // A subtask's box under the title's checkbox, its words under the title's (the body is 6 in, as the checkbox).
        #expect(P.bodyInset + P.subtaskBoxInset == P.checkboxInset && P.bodyInset + P.subtaskTextInset == P.textInset)
        #expect(P.relatedRow == P.subtaskRow && P.subtaskRow == 48 && P.relatedLabel == P.pageText && P.pageText == 17)
        // The page's tiles: two to a row 132, an odd last one 190.
        #expect(AttachmentGrid.rows(3).map(P.tileHeight) == [132, 190])
        #expect(AttachmentGrid.rows(1).map(P.tileHeight) == [190])
    }

    @Test func relatedRowsWordsAre12AfterTheirMark() {
        // A related row's mark is 14 in (not a subtask's 0), so its words are its own 12 after it,
        // not at a subtask's words (that gap went to -2 and put the words over the mark).
        #expect(P.markGap == 12)
        #expect(P.rowMarkInset + P.rowMark + P.markGap == 48)
        #expect(P.subtaskBoxInset + P.subtaskBox + P.markGap == P.subtaskTextInset)
    }

    @Test func subtasksAreAGroup() {
        // 8 apart inside the group; 12 above and below it (17 from the writing around it, more than paragraphs' 10).
        let alone = P.subtaskPadding(subtaskAbove: false, subtaskBelow: false), first = P.subtaskPadding(subtaskAbove: false, subtaskBelow: true)
        let middle = P.subtaskPadding(subtaskAbove: true, subtaskBelow: true), last = P.subtaskPadding(subtaskAbove: true, subtaskBelow: false)
        #expect(alone == (12, 12) && first == (12, 4) && middle == (4, 4) && last == (4, 12))
        #expect(first.bottom + middle.top == P.subtaskItemGap && last.bottom + P.paragraphPadding > P.paragraphGap)
    }

    @Test func paragraphsInOneFieldAreAsFarApartAsBlocks() {
        #expect(P.paragraphGap == 2 * P.paragraphPadding)
    }

    @Test func theNavigationAndTheBubbleStack() {
        // The navigation is the system's bottom search field's height, 28 from the screen's bottom, and
        // 16 from its sides (at least as wide as a list's rows, 16 in, and a to-do's, 18); the bubble 10 above it: 86.
        #expect(P.navControl == 48 && P.navControl >= P.touch && P.navSide == 16 && P.navSide(writing: true) == (0 + P.cardPadding + P.bodyInset) / 2 && P.navAbove == 28 && P.bubbleAbove == 86)
        // 28 from the bottom: 6 into a home indicator's 34, 28 up without one.
        #expect(P.navBottom(homeIndicator: 34) == -6 && P.navBottom(homeIndicator: 0) == 28)
        // On the keyboard, every bar and its × 6 above it (the add field's).
        #expect(P.navAboveKeyboard == 6)
        // The 28 + and the 32 Send sit centred in the 48 capsule, 10 and 8 in; the comment's 22 line 13 in.
        #expect((P.navControl - P.navPlus) / 2 == 10 && (P.navControl - P.navSend) / 2 == 8 && P.navFieldVertical == 13)
        // The title's checkbox in the middle of its first line (24 / 30).
        #expect(P.titleSize == 24 && P.checkboxTop + P.checkbox / 2 == P.titlePadding + P.titleLine / 2)
    }

    @Test func subtaskBoxTakesThePointerUpToTheTitle() {
        // The 18 box at 7 (centre 16), the row's edge 3 out before it, and the gap up to 34: the box.
        for x in [-3.0, 0, 7, 16, 25, 33.9] { #expect(DetailDesign.isOnSubtaskBox(x: x), "x \(x)") }
        // From 34, short of the title's words at 38, it's the title (typed in).
        for x in [34.0, DetailDesign.textInset, 200] { #expect(!DetailDesign.isOnSubtaskBox(x: x), "x \(x)") }
        #expect(DetailDesign.subtaskBoxReach < DetailDesign.textInset)
    }

    @Test func theListPillShowsOnlyAwayFromTheItemsOwnList() {
        #expect(ListPill.shows(itemList: "trip", under: nil, open: true))
        #expect(ListPill.shows(itemList: "trip", under: "home", open: true))
        #expect(!ListPill.shows(itemList: "trip", under: "trip", open: true))
        // Sliding away to the home screen, it doesn't appear on its way out.
        #expect(!ListPill.shows(itemList: "trip", under: nil, open: false))
    }

    @Test func theListPillNeverTakesRoomFromWhenAndWho() {
        func place(_ pills: Double, _ natural: Double) -> [Double] {
            let p = ListPill.place(pills: pills, natural: natural, width: 338, gap: 8)
            return [p.below ? 1 : 0, p.width]
        }
        // All of it fits.
        #expect(place(160, 80) == [0, 80])
        #expect(place(250, 80) == [0, 80])
        // A long name is cut short beside them.
        #expect(place(160, 400) == [0, 170])
        #expect(place(234, 400) == [0, 96])
        // Less than its icon and a few letters: under them, with the whole row.
        #expect(place(235, 400) == [1, 338])
        #expect(place(330, 120) == [1, 120])
        #expect(place(338, 60) == [1, 60])
        // The Mac's text is smaller, and so is the least of it.
        #expect(!ListPill.place(pills: 170, natural: 400, width: 250, gap: 8, least: ListPill.leastOnMac).below)
        #expect(ListPill.place(pills: 171, natural: 400, width: 250, gap: 8, least: ListPill.leastOnMac).below)
    }

    /// Drawn again where it was put, it stays there: it never goes back and forth.
    @Test func theListPillSettlesFromItsDrawnWidth() {
        for pills in stride(from: 100.0, through: 338, by: 1) {
            for natural in [40.0, 80, 95, 96, 120, 400] {
                let left = max(0, 338 - pills - 8)
                let below = ListPill.below(pills: pills, drawn: min(natural, left), width: 338, gap: 8)
                let again = ListPill.below(pills: pills, drawn: below ? min(natural, 338) : min(natural, left), width: 338, gap: 8)
                #expect(again == below, "\(pills) \(natural)")
                // Where it's put when its own width is known, but for the half point that says it was cut short.
                if abs(natural - left) > 0.5 { #expect(below == ListPill.place(pills: pills, natural: natural, width: 338, gap: 8).below, "\(pills) \(natural)") }
            }
        }
    }
}
