import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// Tab and ⇧Tab in a page's list (the rules: fixtures/pages.json, `keys`): that the Mac's keys reach
/// them, and how items under items are laid out.
@MainActor @Suite(.serialized) struct PageIndentTests {
    typealias Open = PageRedrawTests.Open

    static func list(_ text: String, _ style: PageBlock.Style = .bullet) async throws -> Open {
        try await Open { engine, task in try await engine.editPage(taskID: task, [.append([.text(text, style: style)])]) }
    }

    func press(_ page: Open, _ selector: Selector, at location: Int? = nil, length: Int = 0) async {
        if let location { page.view.setSelectedRange(NSRange(location: location, length: length)) }
        page.view.doCommand(by: selector)
        await page.settle()
    }

    /// Where a line's words start, each of the lines it wraps to.
    func starts(_ page: Open, _ words: String) -> [CGFloat] {
        let layout = page.view.layoutManager!, text = page.view.string as NSString
        let paragraph = text.paragraphRange(for: text.range(of: words))
        let from = text.range(of: words).location
        var out: [CGFloat] = []
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: from, length: NSMaxRange(paragraph) - from), actualCharacterRange: nil)
        layout.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, range, _ in
            out.append(layout.location(forGlyphAt: max(range.location, glyphs.location)).x)
        }
        return out
    }

    @Test func tabIndentsTheBulletTheCaretIsIn() async throws {
        let page = try await Self.list("Fruit\nApples")
        await press(page, #selector(NSResponder.insertTab(_:)), at: 9)
        #expect(page.view.string == "Fruit\n\tApples")
        #expect(page.view.selectedRange().location == 10)
        #expect(starts(page, "Apples") == [PageEditor.listIndent + PageEditor.nestIndent])
        // What's typed goes on there, Return makes the next as deep, and it's saved so.
        page.type("!", at: 13)
        await press(page, #selector(NSResponder.insertNewline(_:)))
        page.view.insertText("Pears", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await page.saved()
        #expect(page.view.string == "Fruit\n\tApples!\n\tPears")
        #expect(try page.model.store.page(forTask: page.taskID)?.blocks.first?.text == "Fruit\n\tApples!\n\tPears")
        await press(page, #selector(NSResponder.insertBacktab(_:)))
        #expect(page.view.string == "Fruit\n\tApples!\nPears")
        #expect(starts(page, "Pears") == [PageEditor.listIndent])
        await page.close()
    }

    /// The bullet just made, nothing typed on it yet: the last line, with no characters of its own.
    @Test func tabOnAnEmptyBullet() async throws {
        let page = try await Self.list("Fruit")
        await press(page, #selector(NSResponder.insertNewline(_:)), at: 5)
        await press(page, #selector(NSResponder.insertTab(_:)))
        page.view.insertText("Apples", replacementRange: NSRange(location: NSNotFound, length: 0))
        await page.settle()
        #expect(page.view.string == "Fruit\n\tApples")
        #expect(starts(page, "Apples") == [PageEditor.listIndent + PageEditor.nestIndent])
        await page.close()
    }

    @Test func aLongItemsOtherLinesAreUnderItsWords() async throws {
        let page = try await Self.list("Fruit\n\t\t" + String(repeating: "word ", count: 40), .number)
        let x = starts(page, "word")
        #expect(x.count > 1)
        #expect(x.allSatisfy { $0 == PageEditor.listIndent + 2 * PageEditor.nestIndent })
        await page.close()
    }

    @Test func theCaretIsNeverBeforeAnItemsWords() async throws {
        let page = try await Self.list("Fruit\n\t\tApples")
        // ← from the words: the end of the line above.
        await press(page, #selector(NSResponder.moveLeft(_:)), at: 8)
        #expect(page.view.selectedRange().location == 5)
        await press(page, #selector(NSResponder.moveRight(_:)))
        #expect(page.view.selectedRange().location == 8)
        // ⌘← in the words, and again.
        page.view.setSelectedRange(NSRange(location: 11, length: 0))
        await press(page, #selector(NSResponder.moveToBeginningOfLine(_:)))
        #expect(page.view.selectedRange().location == 8)
        await press(page, #selector(NSResponder.moveToBeginningOfLine(_:)))
        #expect(page.view.selectedRange().location == 8)
        // Backspace there: a level up.
        await press(page, #selector(NSResponder.deleteBackward(_:)))
        #expect(page.view.string == "Fruit\n\tApples")
        await page.close()
    }

    @Test func severalItemsAtOnceStaySelected() async throws {
        let page = try await Self.list("Fruit\nApples\nPears")
        await press(page, #selector(NSResponder.insertTab(_:)), at: 7, length: 9)
        #expect(page.view.string == "Fruit\n\tApples\n\tPears")
        #expect((page.view.string as NSString).substring(with: page.view.selectedRange()) == "pples\n\tPea")
        let undo = try #require(page.editor.undoManager(for: page.view))
        undo.undo()
        #expect(page.view.string == "Fruit\nApples\nPears")
        await page.close()
    }

    /// Another style has no levels: the tabs go.
    @Test func anItemMadeAHeadingLosesItsLevel() async throws {
        let page = try await Self.list("Fruit\n\tApples\n\tPears")
        page.view.setSelectedRange(NSRange(location: 7, length: 6))
        page.editor.styleSelectedLines(.heading)
        #expect(page.view.string == "Fruit\nApples\n\tPears")
        await page.close()
    }

    @Test func tabInAParagraphTypesOne() async throws {
        let page = try await Open { engine, task in try await engine.editPage(taskID: task, [.append([.text("Fruit")])]) }
        await press(page, #selector(NSResponder.insertTab(_:)), at: 5)
        #expect(page.view.string == "Fruit\t")
        await page.close()
    }

    /// Backspace in an item, then Return: the next line is an item too. The last item's letters, one
    /// of the middle's, all of an item's, and an empty item joined to the one above.
    @Test func returnAfterBackspaceMakesAnItem() async throws {
        for (start, at, times, want) in [("Fruit", 5, 1, "Frui\n^"), ("Fruit\nApples", 12, 1, "Fruit\nApple\n^"), ("Fruit\nApples\nPears", 12, 2, "Fruit\nAppl\n^\nPears"),
                                          ("Fruit\nA", 7, 3, "Fruit\n^"), ("Fruit\n\tApples", 13, 1, "Fruit\n\tApple\n\t^")] {
          for saving in [false, true] {
            let page = try await Self.list(start)
            page.view.setSelectedRange(NSRange(location: at, length: 0))
            for _ in 0..<times { await press(page, #selector(NSResponder.deleteBackward(_:))) }
            if saving { try await page.saved() }
            await press(page, #selector(NSResponder.insertNewline(_:)))
            page.view.insertText("^", replacementRange: NSRange(location: NSNotFound, length: 0))
            await page.settle()
            #expect(page.view.string == want, "\(start) at \(at), \(times) times")
            let styles = page.editor.keysState().0.lines.map(\.style)
            #expect(styles.allSatisfy { $0 == .bullet }, "\(start) at \(at), \(times) times, saved \(saving): \(styles)")
            await page.close()
          }
        }
    }

    /// The line under an item deleted with a selection, and the item emptied after a line was joined to it.
    @Test func anItemStaysOneAfterTheLineUnderItGoes() async throws {
        let page = try await Open { engine, task in
            try await engine.editPage(taskID: task, [.append([.text("Fruit", style: .bullet), .text("Then")])])
        }
        await press(page, #selector(NSResponder.deleteBackward(_:)), at: 5, length: 5)
        await press(page, #selector(NSResponder.insertNewline(_:)))
        page.view.insertText("^", replacementRange: NSRange(location: NSNotFound, length: 0))
        await page.settle()
        #expect(page.view.string == "Fruit\n^")
        #expect(page.editor.keysState().0.lines.map(\.style) == [.bullet, .bullet])
        await page.close()

        let other = try await Self.list("Fruit\nA")
        other.view.setSelectedRange(NSRange(location: 7, length: 0))
        for _ in 0..<8 { await press(other, #selector(NSResponder.deleteBackward(_:))) }
        other.view.insertText("^", replacementRange: NSRange(location: NSNotFound, length: 0))
        await other.settle()
        #expect(other.view.string == "^")
        #expect(other.editor.keysState().0.lines.map(\.style) == [.bullet])
        await other.close()
    }
}
