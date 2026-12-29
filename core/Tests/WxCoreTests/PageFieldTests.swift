import Foundation
import Testing
@testable import WxCore

/// The page as Android's field holds it (PageField): no tabs, so a new item leaves the text as typed.
@Suite struct PageFieldTests {
    let lines: [PageKeys.Line] = [.text("Fruit", style: .bullet, block: "a"), .text("\tApples", style: .bullet, block: "b"),
                                  .text("\t\tGreen 🍏", style: .number, block: "c"), .text("Bread", style: .bullet, block: "d")]

    @Test func theTabsAreBesideTheText() {
        #expect(PageField.string(lines) == "Fruit\nApples\nGreen 🍏\nBread")
        #expect(PageField.levels(lines) == "0120")
        // A tab in plain writing is writing.
        #expect(PageField.string([.text("\tcode", block: "x")]) == "\tcode")
    }

    @Test func placesMapBothWays() {
        let length = (PageField.string(lines) as NSString).length
        for at in 0...length { #expect(PageField.place(PageField.flat(at, in: lines), in: lines) == at) }
        #expect(PageField.flat(6, in: lines) == 7)   // the start of "Apples", after its tab
        #expect(PageField.place(6, in: lines) == 6)  // among the tabs: the words
    }

    @Test func looksArePlacedInTheFieldsText() {
        let page: [PageKeys.Line] = [.text("\tSee https://example.com", style: .bullet, block: "a")]
        #expect(PageField.looks(page) == "l:4-23")
    }

    /// Typing as a keyboard does: each key at the caret, and the field must keep its own text each
    /// time. Other text there makes Android drop the keys typed meanwhile (Return, then a fast letter).
    @Test func returnAndTypingInANestedItemKeepTheFieldsText() {
        var page = lines
        var at = (PageField.string(Array(page.prefix(3))) as NSString).length
        for key in ["\n", "B", "r", "e", "a", "d", "\n", "J"] {
            let edit = PageField.edit(at, at, key, back: false, in: page)
            #expect(PageField.keeps(at, at, key, from: page, to: edit.state.lines, caret: edit.state.caret), "after \(key.debugDescription)")
            page = edit.state.lines
            at += 1
        }
        #expect(page.map(\.text) == ["Fruit", "\tApples", "\t\tGreen 🍏", "\t\tBread", "\t\tJ", "Bread"])
        #expect(PageField.levels(page) == "012220")
    }

    @Test func aRuleThatChangesTheWordsPutsItsOwnTextThere() {
        // "- " makes a bullet: the two characters go.
        let page: [PageKeys.Line] = [.text("-", block: "a")]
        let edit = PageField.edit(1, 1, " ", back: false, in: page)
        #expect(edit.state.lines[0].style == .bullet)
        #expect(!PageField.keeps(1, 1, " ", from: page, to: edit.state.lines, caret: edit.state.caret))
    }

    @Test func backspaceAtAnItemsWordsTakesItBackALevel() {
        let edit = PageField.edit(5, 6, "", back: true, in: lines)
        #expect(edit.state.lines[1].text == "Apples")
        #expect(!PageField.keeps(5, 6, "", from: lines, to: edit.state.lines, caret: edit.state.caret))
    }

    @Test func aSelectionAcrossItemsIsReplaced() {
        // "ruit\nApp" → "x"
        let edit = PageField.edit(1, 9, "x", back: false, in: lines)
        #expect(edit.state.lines.map(\.text) == ["Fxles", "\t\tGreen 🍏", "Bread"])
    }
}
