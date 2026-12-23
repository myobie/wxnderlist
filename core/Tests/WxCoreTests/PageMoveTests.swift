import Testing
@testable import WxCore

/// Moving a block on the page, and where new subtask rows go (the Mac's and
/// the iPhone's editors both use these).
struct PageMoveTests {
    let blocks: [PageBlock] = [
        .text("Plan", id: "plan"),
        .child(.subtask, ref: "s1", id: "taxi"),
        .text("After", id: "after"),
        .child(.link, ref: "l1", id: "link"),
    ]

    func moved(_ id: String, before target: String?) -> [String]? {
        guard let edit = PageText.move(id, before: target, in: blocks) else { return nil }
        return PageText.applying([edit], to: blocks).map(\.id)
    }

    @Test func toTheTop() {
        #expect(PageText.move("link", before: "plan", in: blocks) == .move(block: "link", after: nil))
        #expect(moved("link", before: "plan") == ["link", "plan", "taxi", "after"])
    }

    @Test func toTheEnd() {
        #expect(moved("taxi", before: nil) == ["plan", "after", "link", "taxi"])
    }

    @Test func downPastOthers() {
        #expect(moved("taxi", before: "link") == ["plan", "after", "taxi", "link"])
    }

    /// A drag on the iPhone: dropped on a row's top half goes before it, on its bottom half after it.
    @Test func droppingOnARowsTopOrBottomHalf() {
        #expect(PageText.dropTarget(on: "after", below: false, in: blocks) == "after")
        #expect(PageText.dropTarget(on: "after", below: true, in: blocks) == "link")
        #expect(PageText.dropTarget(on: "link", below: true, in: blocks) == nil)
        // The link dropped on the bottom half of Plan: right after Plan.
        #expect(moved("link", before: PageText.dropTarget(on: "plan", below: true, in: blocks)) == ["plan", "link", "taxi", "after"])
        // Dropped on its own row, or just below the block above it: nothing to do.
        #expect(PageText.move("taxi", before: PageText.dropTarget(on: "taxi", below: true, in: blocks), in: blocks) == nil)
        #expect(PageText.move("taxi", before: PageText.dropTarget(on: "plan", below: true, in: blocks), in: blocks) == nil)
    }

    func stepped(_ id: String, up: Bool, in page: [PageBlock]? = nil) -> [String]? {
        let page = page ?? blocks
        guard let edit = PageText.step(id, up: up, in: page) else { return nil }
        return PageText.applying([edit], to: page).map(\.id)
    }

    @Test func moveUpAndDownGoOneStep() {
        #expect(stepped("link", up: true) == ["plan", "taxi", "link", "after"])
        #expect(stepped("taxi", up: true) == ["taxi", "plan", "after", "link"])
        #expect(stepped("taxi", up: false) == ["plan", "after", "taxi", "link"])
        #expect(stepped("after", up: false) == ["plan", "taxi", "link", "after"])
    }

    @Test func moveUpAtTheTopAndDownAtTheBottomAreNoEdit() {
        #expect(PageText.step("plan", up: true, in: blocks) == nil)
        #expect(PageText.step("link", up: false, in: blocks) == nil)
        #expect(PageText.step("gone", up: true, in: blocks) == nil)
    }

    /// Line `from` moved by ⌥⌘↑ or ⌥⌘↓, as the Mac's page does: the lines in their new order.
    func lineStepped(_ lines: [String], _ from: Int, up: Bool) -> [String]? {
        guard let target = PageText.lineStep(from: from, up: up, blank: lines.map { $0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        var out = lines
        let line = out.remove(at: from)
        out.insert(line, at: target > from ? target - 1 : target)
        return out
    }

    @Test func optionCommandArrowsMoveALineOneLine() {
        let lines = ["[ ] Eggs", "[ ] Bread", "Ask about oat milk", "[ ] Butter"]
        #expect(lineStepped(lines, 1, up: true) == ["[ ] Bread", "[ ] Eggs", "Ask about oat milk", "[ ] Butter"])
        #expect(lineStepped(lines, 1, up: false) == ["[ ] Eggs", "Ask about oat milk", "[ ] Bread", "[ ] Butter"])
        #expect(lineStepped(lines, 3, up: true) == ["[ ] Eggs", "[ ] Bread", "[ ] Butter", "Ask about oat milk"])
        // At the top and at the bottom: nothing.
        #expect(lineStepped(lines, 0, up: true) == nil)
        #expect(lineStepped(lines, 3, up: false) == nil)
    }

    @Test func optionCommandArrowsSkipEmptyLinesAndKeepTheEmptyLastLine() {
        let lines = ["[ ] Eggs", "", "[ ] Bread", ""]
        #expect(lineStepped(lines, 2, up: true) == ["[ ] Bread", "[ ] Eggs", "", ""])
        #expect(lineStepped(lines, 0, up: false) == ["", "[ ] Bread", "[ ] Eggs", ""])
        // Only the empty last line below: the bottom already.
        #expect(lineStepped(lines, 2, up: false) == nil)
    }

    @Test func aStepSkipsBlankWriting() {
        // An empty line between two subtasks: one step goes past it and the subtask.
        let page: [PageBlock] = [.child(.subtask, ref: "a", id: "a"), .text("", id: "gap"), .child(.subtask, ref: "b", id: "b"), .text(" ", id: "end")]
        #expect(stepped("b", up: true, in: page) == ["b", "a", "gap", "end"])
        #expect(stepped("a", up: false, in: page) == ["gap", "b", "a", "end"])
        // Only blank writing below: the bottom already.
        #expect(PageText.step("b", up: false, in: page) == nil)
    }

    @Test func whereItAlreadyIsIsNoEdit() {
        // Before itself, or before the block right after it: nothing moves.
        #expect(PageText.move("taxi", before: "taxi", in: blocks) == nil)
        #expect(PageText.move("taxi", before: "after", in: blocks) == nil)
        #expect(PageText.move("link", before: nil, in: blocks) == nil)
        #expect(PageText.move("gone", before: "plan", in: blocks) == nil)
    }

    @Test func aMoveKeepsTheBlock() {
        // The same block (its id, its text), not a copy.
        let after = PageText.applying([PageText.move("after", before: "plan", in: blocks)!], to: blocks)
        #expect(after.first == blocks[2])
        #expect(after.count == blocks.count)
    }

    @Test func newRowsGoInPageOrder() {
        // Two subtasks made in one save, below one that has a row: each after the one above it
        // (the second after the first, though the first has no row yet when the batch is worked out).
        let p = PageText.subtaskPlacements(refs: ["a", "b", "c"], known: ["a"], making: ["b", "c"])
        #expect(p == ["b": .after("a"), "c": .after("b")])
    }

    @Test func aNewRowAboveTheOthersGoesBeforeThem() {
        let p = PageText.subtaskPlacements(refs: ["new", "a", "b"], known: ["a", "b"], making: ["new"])
        #expect(p == ["new": .before("a")])
    }

    @Test func theFirstRowsGoAtTheBottom() {
        let p = PageText.subtaskPlacements(refs: ["x", "y"], known: [], making: ["x", "y"])
        #expect(p == ["x": .bottom, "y": .after("x")])
    }

    @Test func refsCompareWithoutCase() {
        let p = PageText.subtaskPlacements(refs: ["A", "b"], known: ["a"], making: ["b"])
        #expect(p == ["b": .after("A")])
    }
}
