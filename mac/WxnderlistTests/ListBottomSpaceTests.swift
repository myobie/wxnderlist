import AppKit
import Testing
@testable import Wxnderlist

/// The room under a list's last row: a scrolled list never ends flush on the window's edge.
@MainActor @Suite struct ListBottomSpaceTests {
    typealias Row = TaskListViewController.Row

    @Test func aListEndingOnShowCompletedNeedsNoMoreRoom() {
        let rows: [Row] = [.header("Today"), .completedToggle(count: 3, shown: false)]
        #expect(TaskListViewController.bottomSpace(after: rows) == 0)
    }

    @Test func aListWithNothingCompletedEndsWithTheSameRoomEmpty() {
        // A smart list: its last row is a to-do (a header stands in for one here), nothing after it.
        let rows: [Row] = [.header("Overdue"), .header("Today")]
        #expect(TaskListViewController.bottomSpace(after: rows) == TaskListViewController.endRoom)
    }

    @Test func showingCompletedEndsWithTheRoomToo() {
        // The toggle is no longer last once the completed rows follow it.
        let rows: [Row] = [.completedToggle(count: 1, shown: true), .empty("done")]
        #expect(TaskListViewController.bottomSpace(after: rows) == 40)
    }

    @Test func theFirstHeadingIsAsFarFromTheAddFieldAsTheOthersFromTheirCards() {
        // The table starts 8 under the add field, so the first heading's row is 8 shorter.
        let rows: [Row] = [.header("Overdue"), .empty("a to-do"), .header("Today")]
        #expect(TaskListViewController.headingHeight(at: 0, in: rows) + 8 == TaskListViewController.headingHeight(at: 2, in: rows))
    }

    @Test func aHeadingIsCloserToAFoldedOneThanToACard() {
        func rows(folded: Bool) -> [Row] { [.header("Home", fold: .init(section: "home", folded: folded)), .header("Work"), .completedToggle(count: 1, shown: false)] }
        #expect(TaskListViewController.headingHeight(at: 1, in: rows(folded: true)) < TaskListViewController.headingHeight(at: 1, in: rows(folded: false)))
        // Under "Work", which isn't folded, as far as under a card.
        #expect(TaskListViewController.headingHeight(at: 2, in: rows(folded: true)) == TaskListViewController.headingHeight)
    }
}
