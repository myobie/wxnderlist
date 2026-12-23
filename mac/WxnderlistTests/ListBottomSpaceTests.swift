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
}
