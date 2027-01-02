import Observation
import Synchronization
import Testing
@testable import WxCore

/// Each row is drawn from its own to-do's capsule: only that one's changes draw it again.
struct PresenceRowsTests {
    private final class Drawn: Sendable {
        let again = Mutex(false)
    }

    /// Whether a row that read `task` is drawn again by `change`.
    private func redraws(_ rows: PresenceRows, _ task: String, _ change: () -> Void) -> Bool {
        let drawn = Drawn()
        withObservationTracking { _ = rows[task] } onChange: { drawn.again.withLock { $0 = true } }
        change()
        return drawn.again.withLock { $0 }
    }

    private func open(_ rows: PresenceRows, _ people: [(user: String, open: String?)], at now: Double, list: String = "trip") {
        rows.set(rows.timeline.updated(people: people, listID: list, at: now))
    }

    @Test func aRowFollowsItsOwnCapsule() {
        let rows = PresenceRows()
        rows.set(rows.timeline.opened(listID: "trip", at: 0))
        #expect(redraws(rows, "milk") { open(rows, [("ann", "milk")], at: 5) }, "someone came")
        #expect(rows["milk"]?.viewers.map(\.user) == ["ann"])
        #expect(redraws(rows, "milk") { open(rows, [("ann", "milk"), ("ben", "milk")], at: 6) }, "someone else came")
        #expect(redraws(rows, "milk") { open(rows, [], at: 7) }, "they left")
        #expect(rows["milk"]?.vanished == 7)
        #expect(redraws(rows, "milk") { rows.set(rows.timeline.pruned(at: 8)) }, "the capsule has gone")
        #expect(rows["milk"] == nil)
    }

    @Test func anothersCapsuleOrAnotherListLeavesItAlone() {
        let rows = PresenceRows()
        rows.set(rows.timeline.opened(listID: "trip", at: 0))
        #expect(!redraws(rows, "bread") { open(rows, [("ann", "milk")], at: 5) })
        #expect(!redraws(rows, "milk") { open(rows, [("ann", "milk"), ("ben", "bread")], at: 6) })
        #expect(!redraws(rows, "eggs") { rows.set(rows.timeline.opened(listID: "home", at: 7)) }, "another list opened")
        #expect(rows.timeline.listID == "home" && rows["milk"] == nil)
    }

    @Test func openingAnotherListTakesTheCapsulesOfTheLast() {
        let rows = PresenceRows()
        open(rows, [("ann", "milk")], at: 5)
        #expect(redraws(rows, "milk") { rows.set(rows.timeline.opened(listID: "home", at: 7)) })
    }
}
