import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// The filter row above a list, in the real list without its window on screen: what a click on a
/// pill, on a half and on the × leaves, and where the row's round buttons sit.
@MainActor @Suite(.serialized) struct FilterRowTests {
    func click(_ id: String, _ f: DropLandingTests.Fixture) throws {
        let pill = try #require(f.list.filterBar.views.first { $0.identifier?.rawValue == id } as? NSButton)
        pill.performClick(nil)
        f.list.reload()
        f.list.view.layoutSubtreeIfNeeded()
    }

    func row(_ f: DropLandingTests.Fixture) -> String { (f.list.filterReport["pills"] as? [String] ?? []).joined(separator: " ") }

    func trip() async throws -> DropLandingTests.Fixture {
        let f = try await DropLandingTests.Fixture()
        guard case .list(let id)? = f.model.selection else { throw CancellationError() }
        for title in ["Fill up the tank #car", "Buy apples #food", "Pack the tent #gear"] { _ = try await f.model.engine.createTask(listID: id, title: title) }
        for text in ["Campfire recipes #food https://example.com/recipes", "Farm shop #food https://example.com/farm"] { _ = try await f.model.engine.addItem(text, toList: id) }
        f.list.reload()
        f.list.view.layoutSubtreeIfNeeded()
        return f
    }

    @Test func aPickedPillStandsAloneThenJoinsAKindAndTheXClears() async throws {
        let f = try await trip()
        defer { f.close() }
        #expect(row(f) == "#car #food #gear To-dos Links")
        try click("tag:food", f)
        #expect(row(f) == "× #food To-dos Links" && f.list.filterReport["on"] as? String == "#food")
        try click("links", f)
        #expect(row(f) == "× #food Links" && f.list.filterReport["on"] as? String == "#food, Links")
        // One pill cut in two, 2 apart; the × 26 across.
        let views = f.list.filterBar.views
        #expect(views[2].frame.minX - views[1].frame.maxX == 2)
        #expect(views[0].frame.size == NSSize(width: 26, height: 26))
        try click("tag:food", f)
        #expect(row(f) == "× Links #food")
        try click("clear", f)
        #expect(row(f) == "#car #food #gear To-dos Links" && f.list.filterReport["on"] as? String == "")
    }

    @Test func groupByIsRoundAtTheRowsEndAndTintedWhileItGroups() async throws {
        let f = try await trip()
        defer { f.close() }
        let quiet = f.list.groupReport
        #expect(quiet["pill"] as? String == "Group by" && quiet["on"] as? Bool == false)
        #expect(quiet["width"] as? Double == 26 && quiet["height"] as? Double == 26 && quiet["right_gap"] as? Double == 0)
        let view = try #require(f.model.groupedView)
        try await f.model.engine.setGrouping(view, .date)
        f.list.reload()
        #expect(f.list.groupReport["pill"] as? String == "Grouped by date" && f.list.groupReport["on"] as? Bool == true)
        #expect(f.list.groupPill.fill == f.model.palette.groupFill)
    }
}
