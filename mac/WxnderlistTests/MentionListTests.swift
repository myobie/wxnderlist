import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// The @ list above the comment box (design feedback, Dec 21): on a solid card, Up and Down move
/// the choice, Return or Tab takes it (the key check is bin/mac-check check_comment_mentions).
@MainActor @Suite struct MentionListTests {
    let palette = Palette(WxCore.Appearance(theme: Theme.named("Classic"), mode: .light, fontChoice: "", soundOn: false), systemDark: false)
    let three = ["Ann Avery", "Ben Bishop", "Cleo Castillo"].map { MentionList.Name(name: $0) }

    @Test func theFirstIsChosenAndUpAndDownGoRound() {
        let list = MentionList()
        list.show(three, palette: palette)
        #expect(list.chosenName?.name == "Ann Avery")
        list.move(1)
        #expect(list.chosenName?.name == "Ben Bishop")
        list.move(1); list.move(1)
        #expect(list.chosenName?.name == "Ann Avery")
        list.move(-1)
        #expect(list.chosenName?.name == "Cleo Castillo")
        // Only the chosen row is drawn chosen.
        #expect(list.rows.map { ($0 as? MentionList.Row)?.chosen } == [false, false, true])
    }

    @Test func theChoiceStaysWhileTheNamesDoAndStartsOverWhenTheyChange() {
        let list = MentionList()
        list.show(three, palette: palette)
        list.move(1)
        list.show(three, palette: palette)
        #expect(list.chosenName?.name == "Ben Bishop")
        list.show(Array(three.prefix(2)), palette: palette)
        #expect(list.chosenName?.name == "Ann Avery")
    }

    @Test func itIsSolidAndHidesWithNoNames() {
        let list = MentionList()
        list.show(three, palette: palette)
        #expect(!list.isHidden)
        #expect(list.layer?.backgroundColor == palette.bgRaised.cgColor)
        list.hide()
        #expect(list.isHidden && list.chosenName == nil && list.rows.isEmpty)
        list.show([], palette: palette)
        #expect(list.isHidden)
    }

    @Test func anAgentShowsWhoseItIsAndAClickPicksIt() {
        let list = MentionList()
        var picked: String?
        list.onPick = { picked = $0.name }
        list.show([MentionList.Name(name: "Claude for Wx", owner: "Ann", spoken: "Claude for Wx, Ann's agent")], palette: palette)
        let row = list.rows.first as? MentionList.Row
        #expect(row?.title == "@Claude for Wx Ann")
        #expect(row?.accessibilityLabel() == "Mention Claude for Wx, Ann's agent")
        _ = row?.accessibilityPerformPress()
        #expect(picked == "Claude for Wx")
    }
}
