import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// The Completed smart list in the real list without its window on screen: its tags' pills, its
/// groups, and that nothing in it is dragged to another group.
@MainActor @Suite(.serialized) struct CompletedViewTests {
    typealias Fixture = DropLandingTests.Fixture

    /// Completed, with these to-dos in it, the last one the newest.
    func completed(_ titles: [String]) async throws -> Fixture {
        let f = try await Fixture()
        guard case .list(let id)? = f.model.selection else { throw CancellationError() }
        for title in titles {
            let task = try await f.model.engine.createTask(listID: id, title: title)
            try await f.model.engine.completeTask(task.id, true)
        }
        f.model.selection = .smart(.completed)
        draw(f)
        return f
    }

    func draw(_ f: Fixture) {
        f.list.reload()
        f.list.view.layoutSubtreeIfNeeded()
    }

    func group(_ f: Fixture, _ by: Grouping) async throws {
        try await f.model.engine.setGrouping(.smart(.completed), by)
        draw(f)
    }

    func pills(_ f: Fixture) -> String { (f.list.filterReport["pills"] as? [String] ?? []).joined(separator: " ") }

    /// The rows as drawn: "# Today", then titles.
    func rows(_ f: Fixture) -> [String] {
        f.list.rows.map { row in
            switch row {
            case .task(let t): t.title
            case .header(let title, _, _): "# " + title
            case .completedToggle: "Completed ▸"
            default: "?"
            }
        }
    }

    @Test func notGroupedAtFirstThenByDateListAndTag() async throws {
        let f = try await completed(["Fence #home", "Bread #shop", "Milk #shop", "Call Sam"])
        defer { f.close() }
        #expect(pills(f) == "#home #shop")
        #expect(f.list.groupReport["pill"] as? String == "Group by" && f.list.groupReport["on"] as? Bool == false)
        #expect(rows(f) == ["Call Sam", "Milk #shop", "Bread #shop", "Fence #home"])
        try await group(f, .completed)
        #expect(f.list.groupReport["pill"] as? String == "Grouped by date completed")
        #expect(rows(f) == ["# Today", "Call Sam", "Milk #shop", "Bread #shop", "Fence #home"])
        try await group(f, .tag)
        #expect(rows(f) == ["# #home", "Fence #home", "# #shop", "Milk #shop", "Bread #shop", "# No tag", "Call Sam"])
        try await group(f, .ungrouped)
        #expect(rows(f) == ["Call Sam", "Milk #shop", "Bread #shop", "Fence #home"])
    }

    @Test func openedAgainItLeavesAndTakesItsGroupAndPickWithIt() async throws {
        let f = try await completed(["Fence #home", "Milk #shop"])
        defer { f.close() }
        try await group(f, .tag)
        f.model.itemFilter = .tag("shop")
        draw(f)
        #expect(pills(f) == "× #shop" && rows(f) == ["# #shop", "Milk #shop"])
        let milk = try #require(f.model.visibleTasks().completed.first)
        try await f.model.engine.completeTask(milk.id, false)
        draw(f)
        #expect(pills(f) == "#home" && rows(f) == ["# #home", "Fence #home"])
    }

    @Test func withItsSearchChangedPillsAndGroupsAreOfWhatItFinds() async throws {
        let f = try await completed(["Fence #home", "Paint #home #shop", "Bread #shop"])
        defer { f.close() }
        try await group(f, .tag)
        // Being changed, not saved yet: the list follows, and so do its pills.
        f.model.editQuery(of: .smart(.completed))
        f.model.look(for: ItemQuery("is:completed tag:home"))
        draw(f)
        let found = ["# #home", "Paint #home #shop", "Fence #home", "# #shop", "Paint #home #shop"]
        #expect(pills(f) == "#home #shop" && rows(f) == found)
        f.model.endEditingQuery()
        try await f.model.engine.setQuery(.completed, ItemQuery("is:completed tag:home"))
        draw(f)
        #expect(pills(f) == "#home #shop" && rows(f) == found)
        f.model.itemFilter = .tag("shop")
        draw(f)
        #expect(pills(f) == "× #shop" && !rows(f).contains("Fence #home") && !rows(f).contains("Bread #shop"))
        // Nothing found: no pills, and no completed heading.
        try await f.model.engine.setQuery(.completed, ItemQuery("is:completed tag:garden"))
        draw(f)
        #expect(pills(f) == "" && !rows(f).contains { $0.hasPrefix("#") || $0 == "Completed ▸" })
    }

    @Test func aSearchForWhatsCompletedIsNotGroupedAndHasNoPills() async throws {
        let f = try await completed(["Fence #home", "Bread #shop"])
        defer { f.close() }
        try await group(f, .tag)
        f.model.search("is:completed")
        draw(f)
        #expect(pills(f) == "" && rows(f) == ["Bread #shop", "Fence #home"])
    }

    @Test func nothingIsDraggedToAnotherGroup() async throws {
        let f = try await completed(["Fence #home", "Milk #shop"])
        defer { f.close() }
        try await group(f, .tag)
        guard case .task(let fence) = f.list.rows[1] else { throw CancellationError() }
        _ = f.list.tableView(f.list.table, pasteboardWriterForRow: 1)
        #expect(f.list.changes([fence.id], toSection: "tag:shop").isEmpty)
        #expect(f.list.landingRow([fence.id], in: "tag:shop") == nil && !f.list.move([fence.id], toSection: "tag:shop"))
        #expect(!f.list.reordersWithin([fence.id], "tag:home"))
        // In All the same drag is taken.
        try await f.model.engine.completeTask(fence.id, false)
        try await f.model.engine.setGrouping(.smart(.all), .tag)
        f.model.selection = .smart(.all)
        draw(f)
        let row = try #require(f.list.rows.firstIndex { if case .task(let t) = $0 { t.id == fence.id } else { false } })
        _ = f.list.tableView(f.list.table, pasteboardWriterForRow: row)
        #expect(!f.list.changes([fence.id], toSection: "tag:shop").isEmpty)
    }
}
