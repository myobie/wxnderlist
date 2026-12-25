import Foundation
import Testing
@testable import WxCore

/// The page's "/" menu on a page kept as lines (Android's): which line is a command, and what a choice makes.
@Suite struct PageSlashTests {
    func page(_ texts: [String]) -> [PageKeys.Line] {
        texts.enumerated().map { PageKeys.Line.text($1, block: "b\($0)") }
    }

    func ids() -> () -> String {
        var n = 0
        return { n += 1; return "n\(n)" }
    }

    @Test func aSlashLineWithTheCaretAtItsEndIsACommand() throws {
        let lines = page(["Packing", "/he"])
        let found = try #require(PageSlashLines.find(in: lines, caret: PageKeys.Caret(line: 1, offset: 3)))
        #expect(found.line == 1 && found.query == "he")
        #expect(PageSlashItem.matching(found.query) == [.heading, .subheading])
    }

    @Test func notACommand() {
        let lines = page(["/he", "a/b", "/he!"])
        // The caret isn't at the end, the "/" isn't first, or something besides letters follows it.
        #expect(PageSlashLines.find(in: lines, caret: PageKeys.Caret(line: 0, offset: 1)) == nil)
        #expect(PageSlashLines.find(in: lines, caret: PageKeys.Caret(line: 1, offset: 3)) == nil)
        #expect(PageSlashLines.find(in: lines, caret: PageKeys.Caret(line: 2, offset: 4)) == nil)
        // A subtask's title isn't writing.
        let sub = [PageKeys.Line.subtask("/he", ref: "s", block: "b")]
        #expect(PageSlashLines.find(in: sub, caret: PageKeys.Caret(line: 0, offset: 3)) == nil)
    }

    @Test func aStyleTakesTheLineAndTheSlashGoes() {
        for (item, style) in [(PageSlashItem.heading, PageBlock.Style.heading), (.subheading, .subheading), (.bullet, .bullet),
                              (.number, .number), (.quote, .quote)] {
            let after = PageSlashLines.choose(item, line: 1, in: page(["Packing", "/x"]), newID: ids())
            #expect(after.lines.count == 2, "\(item)")
            #expect(after.lines[1].kind == .text && after.lines[1].style == style && after.lines[1].text == "", "\(item)")
            #expect(after.lines[0].text == "Packing" && after.caret == PageKeys.Caret(line: 1, offset: 0), "\(item)")
        }
    }

    @Test func subtaskMakesAnUntitledSubtask() {
        let after = PageSlashLines.choose(.subtask, line: 0, in: page(["/sub"]), newID: ids())
        #expect(after.lines.first?.kind == .subtask && after.lines.first?.text == "" && after.lines.first?.ref != nil)
        #expect(after.caret == PageKeys.Caret(line: 0, offset: 0))
    }

    @Test func dividerMakesADividerAndALineAfterIt() {
        let after = PageSlashLines.choose(.divider, line: 0, in: page(["/div"]), newID: ids())
        #expect(after.lines.map(\.kind).contains(.divider))
        #expect(after.lines.filter { $0.kind == .text }.allSatisfy { $0.text.isEmpty })
    }

    @Test func linkPhotoAndFileOnlyTakeTheSlashAway() {
        for item in [PageSlashItem.link, .photo, .file] {
            let after = PageSlashLines.choose(item, line: 1, in: page(["Packing", "/li"]), newID: ids())
            #expect(after.lines.map(\.text) == ["Packing", ""], "\(item)")
            #expect(after.lines[1].kind == .text && after.lines[1].style == nil, "\(item)")
        }
    }

    @Test func everyChoiceMatchesItsOwnTitle() {
        for item in PageSlashItem.allCases {
            #expect(PageSlashItem.matching(String(item.title.prefix(3))).contains(item), "\(item)")
        }
        #expect(PageSlashItem.matching("").count == PageSlashItem.allCases.count)
    }
}
