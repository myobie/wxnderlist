import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// ⌥⌘↑ and ⌥⌘↓ on a to-do's page move the subtask the caret is in a line up or down (design feedback, Dec 23).
@MainActor @Suite(.serialized) struct PageMoveKeysTests {
    typealias Open = PageRedrawTests.Open

    static func groceries(_ engine: SyncEngine, _ task: String) async throws {
        try await engine.addSubtaskOnPage(to: task, title: "Eggs")
        try await engine.addSubtaskOnPage(to: task, title: "Bread")
        try await engine.editPage(taskID: task, [.append([.text("Ask about oat milk")])])
        try await engine.addSubtaskOnPage(to: task, title: "Butter")
    }

    func press(_ page: Open, up: Bool, modifiers: NSEvent.ModifierFlags = [.command, .option]) {
        let key = String(UnicodeScalar(up ? NSUpArrowFunctionKey : NSDownArrowFunctionKey)!)
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers.union([.numericPad, .function]), timestamp: 0,
                                     windowNumber: page.window.windowNumber, context: nil, characters: key,
                                     charactersIgnoringModifiers: key, isARepeat: false, keyCode: up ? 126 : 125)!
        page.view.keyDown(with: event)
    }

    func lines(_ page: Open) -> [String] {
        page.view.string.components(separatedBy: "\n").filter { !$0.isEmpty }
    }

    func caret(in page: Open, on line: String, at offset: Int) {
        let start = (page.view.string as NSString).range(of: line).location
        page.view.setSelectedRange(NSRange(location: start + offset, length: 0))
    }

    @Test func optionCommandUpAndDownMoveTheSubtaskWithTheCaretInIt() async throws {
        let page = try await Open(Self.groceries)
        defer { Task { await page.close() } }
        #expect(lines(page) == ["Eggs", "Bread", "Ask about oat milk", "Butter"])

        caret(in: page, on: "Bread", at: 2)
        press(page, up: true)
        #expect(lines(page) == ["Bread", "Eggs", "Ask about oat milk", "Butter"])
        // The caret stays where it was in the subtask's title, so the keys can go again.
        #expect(page.view.selectedRange().location == (page.view.string as NSString).range(of: "Bread").location + 2)
        press(page, up: true)
        #expect(lines(page) == ["Bread", "Eggs", "Ask about oat milk", "Butter"])

        press(page, up: false)
        press(page, up: false)
        #expect(lines(page) == ["Eggs", "Ask about oat milk", "Bread", "Butter"])

        try await page.saved()
        let stored = try page.model.store.page(forTask: page.taskID)?.plainText ?? ""
        #expect(stored.range(of: "Ask about oat milk")!.lowerBound < stored.range(of: "Bread")!.lowerBound)
        #expect(stored.range(of: "Bread")!.lowerBound < stored.range(of: "Butter")!.lowerBound)
    }

    @Test func onWritingOrWithOtherKeysNothingMoves() async throws {
        let page = try await Open(Self.groceries)
        defer { Task { await page.close() } }
        let before = lines(page)
        caret(in: page, on: "Ask about oat milk", at: 3)
        press(page, up: true)
        #expect(lines(page) == before)
        caret(in: page, on: "Butter", at: 0)
        press(page, up: true, modifiers: [.command])
        press(page, up: true, modifiers: [.option])
        #expect(lines(page) == before)
    }
}
