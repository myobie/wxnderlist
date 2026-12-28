import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// The right-click menu over a page's words: spelling, Cut, Copy and Paste, as in any writing, and
/// over a subtask's words what the subtask can do too.
@MainActor @Suite(.serialized) struct PageTextMenuTests {
    typealias Open = PageRedrawTests.Open

    static func open(_ subtask: String) async throws -> Open {
        try await Open { engine, task in
            try await engine.editPage(taskID: task, [.append([.text("Some writing")])])
            try await engine.addSubtaskOnPage(to: task, title: subtask)
        }
    }

    /// The menu of a right click on the middle of a word, or as far left of it as `x`.
    func menu(_ page: Open, on word: String, x: CGFloat? = nil) throws -> NSMenu {
        let layout = page.view.layoutManager!, origin = page.view.textContainerOrigin
        let range = (page.view.string as NSString).range(of: word)
        try #require(range.location != NSNotFound)
        let rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: page.view.textContainer!)
        let point = NSPoint(x: x ?? rect.midX + origin.x, y: rect.midY + origin.y)
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: page.view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                                    windowNumber: page.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        return try #require(page.view.menu(for: event))
    }

    static let text: [Selector] = [#selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.paste(_:))]
    static let own: [Selector] = [#selector(PageEditor.toggleItem(_:)), #selector(PageEditor.renameItem(_:)), #selector(PageEditor.promoteItem(_:)), #selector(PageEditor.deleteItem(_:))]
    func actions(_ menu: NSMenu) -> [Selector] { menu.items.compactMap(\.action) }

    @Test func aSubtasksWordsHaveTheTextMenuAndItsOwn() async throws {
        let page = try await Self.open("Tomatoes")
        let found = actions(try menu(page, on: "Tomatoes"))
        #expect(Self.text.allSatisfy(found.contains))
        #expect(Self.own.allSatisfy(found.contains))
        // Its own come right after Paste, not at the end of a long menu.
        let paste = try #require(found.firstIndex(of: #selector(NSText.paste(_:)))), complete = try #require(found.firstIndex(of: Self.own[0]))
        #expect(complete > paste && complete - paste <= 3)
        await page.close()
    }

    @Test func itsBoxHasOnlyItsOwnAndOtherWritingOnlyTheTexts() async throws {
        let page = try await Self.open("Tomatoes")
        let box = actions(try menu(page, on: "Tomatoes", x: PageTextView.inset.width + 4))
        #expect(Self.own.allSatisfy(box.contains))
        #expect(!Self.text.contains(where: box.contains))
        let writing = actions(try menu(page, on: "writing"))
        #expect(Self.text.allSatisfy(writing.contains))
        #expect(!Self.own.contains(where: writing.contains))
        await page.close()
    }

    @Test func aMisspelledWordInASubtaskIsUnderlinedAndTakingASuggestionSaves() async throws {
        let page = try await Self.open("Buy the milk")
        #expect(page.view.isContinuousSpellCheckingEnabled)
        page.view.setSelectedRange(NSRange(location: page.view.string.utf16.count, length: 0))
        for letter in " and wrod for the kitchen " { page.view.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        let word = (page.view.string as NSString).range(of: "wrod")
        // Checked in the background: underlined once it's done.
        func underlined() -> Bool { page.view.layoutManager?.temporaryAttribute(.spellingState, atCharacterIndex: word.location, effectiveRange: nil) != nil }
        for _ in 0..<500 where !underlined() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(underlined())
        // The suggestions come first (which ones is up to the Mac's language).
        let suggestion = try #require(menu(page, on: "wrod").items.first)
        #expect(!Self.text.contains(try #require(suggestion.action)))
        #expect(NSApp.sendAction(try #require(suggestion.action), to: suggestion.target ?? page.view, from: suggestion))
        try await page.saved()
        let title = "Buy the milk and \(suggestion.title) for the kitchen"
        #expect(suggestion.title != "wrod" && page.view.string.contains(title))
        #expect(try page.model.store.subtasks(forTask: page.taskID).map { $0.title.trimmingCharacters(in: .whitespaces) } == [title])
        await page.close()
    }

    @Test func turningTheUnderlinesOffIsForEveryPage() async throws {
        let was = UserDefaults.standard.object(forKey: PageTextView.spellingKey)
        defer { UserDefaults.standard.set(was, forKey: PageTextView.spellingKey) }
        let page = try await Self.open("Tomatoes")
        page.view.toggleContinuousSpellChecking(nil)
        #expect(!page.view.isContinuousSpellCheckingEnabled)
        #expect(!PageEditor.makeTextView(NSTextStorage()).isContinuousSpellCheckingEnabled)
        page.view.toggleContinuousSpellChecking(nil)
        #expect(PageEditor.makeTextView(NSTextStorage()).isContinuousSpellCheckingEnabled)
        await page.close()
    }
}
