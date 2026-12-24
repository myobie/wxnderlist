import Foundation
import Testing
@testable import WxCore

struct PageOneWritesTests {
    let base: [PageBlock] = [
        .text("Pack the night before", id: "t1"),
        .child(.subtask, ref: "s1", id: "b1"),
    ]
    var lines: [PageKeys.Line] {
        [.text("Pack the night before", block: "t1"), .subtask("Passport", ref: "s1", block: "b1")]
    }

    /// The text run a change makes, by the page's rules.
    func typed(_ text: String, at index: Int, in lines: [PageKeys.Line]) -> [PageKeys.Line] {
        PageFlat.replace(NSRange(location: index, length: 0), with: text, in: PageKeys.State(lines: lines, caret: .init(line: 0, offset: 0))).state.lines
    }

    @Test func typingWritesOnlyTheBlocksText() {
        let new = typed("!", at: 21, in: lines)
        let w = PageOneWrites.between(lines, new, base: base, known: ["s1"])
        #expect(w.page == [.setText(block: "t1", text: "Pack the night before!")])
        #expect(w.made.isEmpty && w.titles.isEmpty && w.done.isEmpty && w.removed.isEmpty)
        #expect(w.written == new)
    }

    @Test func nothingChangedWritesNothing() {
        #expect(PageOneWrites.between(lines, lines, base: base, known: ["s1"]).isEmpty)
    }

    @Test func aSubtaskWaitsForItsTitle() {
        var new = lines
        new.append(.subtask("", ref: "s2", block: "b2"))
        let w = PageOneWrites.between(lines, new, base: base, known: ["s1"])
        #expect(w.isEmpty)
        #expect(w.written == lines)

        // Given a title, its row and its block are written together, after the subtask above it.
        new[2].text = "Charger"
        let later = PageOneWrites.between(w.written, new, base: base, known: ["s1"])
        #expect(later.made == [.init(ref: "s2", title: "Charger", done: false, placement: .after("s1"))])
        #expect(later.page == [.insert(after: "b1", block: .child(.subtask, ref: "s2", id: "b2"))])
        #expect(later.written == new)
    }

    @Test func tickingAndRenamingASubtask() {
        var new = lines
        new[1].done = true
        new[1].text = "Passport and visa "
        let w = PageOneWrites.between(lines, new, base: base, known: ["s1"])
        #expect(w.done == ["s1": true])
        #expect(w.titles == ["s1": "Passport and visa"])
        #expect(w.page.isEmpty)
    }

    @Test func anEmptiedTitleKeepsTheOldOne() {
        var new = lines
        new[1].text = "  "
        #expect(PageOneWrites.between(lines, new, base: base, known: ["s1"]).titles.isEmpty)
    }

    @Test func aLineDeletedTakesItsRow() {
        let new = Array(lines.prefix(1))
        let w = PageOneWrites.between(lines, new, base: base, known: ["s1"])
        #expect(w.removed == [.init(kind: .subtask, ref: "s1")])
        #expect(w.page == [.remove(block: "b1")])
    }

    @Test func aBulletTypedMakesAListBlock() {
        // "- " at a line's start: the page's rules make it a bulleted line of its own block.
        var new = typed("\n", at: 21, in: lines)
        new = typed("-", at: 22, in: new)
        new = typed(" ", at: 23, in: new)
        #expect(new[1].style == .bullet)
        let w = PageOneWrites.between(lines, new, base: base, known: ["s1"])
        #expect(w.page.contains { if case .insert(after: "t1", block: let b) = $0 { b.style == .bullet } else { false } })
    }
}
