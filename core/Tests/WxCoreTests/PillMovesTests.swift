import Foundation
import Testing
@testable import WxCore

/// The filter pills moving from one row to the next (PillMoves).
struct PillMovesTests {
    struct Cases: Decodable {
        struct Case: Decodable { let name, from, to, travels, refades, comes, goes: String }
        struct Times: Decodable { let duration, leaves, comes: Double; let curve: [Double] }
        let times: Times
        let cases: [Case]
    }

    func slots(_ row: String) -> [PillMoves.Slot] {
        row.split(separator: " ").map { .init(id: $0.replacingOccurrences(of: "*", with: ""), on: $0.hasSuffix("*")) }
    }

    @Test func theTimesAreTheWebsToo() throws {
        let times = try Fixtures.load("pill_moves.json", as: Cases.self).times, c = PillMoves.curve
        #expect([times.duration, times.leaves, times.comes] == [PillMoves.duration, PillMoves.leaves, PillMoves.comes])
        #expect(times.curve == [c.x1, c.y1, c.x2, c.y2])
    }

    @Test func whatEachPillDoes() throws {
        for c in try Fixtures.load("pill_moves.json", as: Cases.self).cases {
            let plan = PillMoves.plan(from: slots(c.from), to: slots(c.to))
            for (step, ids) in [(PillMoves.Step.travels, c.travels), (.refades, c.refades), (.comes, c.comes), (.goes, c.goes)] {
                #expect(Set(plan.filter { $0.value == step }.keys) == Set(ids.split(separator: " ").map(String.init)), "\(c.name): \(step)")
            }
        }
    }

    /// Every row there is for a list, and every pick in it (a pill's, the ×'s).
    var moves: [(from: ItemFilter.Bar, to: ItemFilter.Bar)] {
        let items = ["#car", "#food", "#gear"].flatMap { tag in
            [ItemFilter.Item(kind: .todo, title: "a " + tag), .init(kind: .page, title: "b " + tag), .init(kind: .link, title: "c " + tag), .init(kind: .file, title: "d " + tag, fileType: "PDF")]
        }
        var seen: Set<ItemFilter> = [], next: [ItemFilter] = [.all], out: [(ItemFilter.Bar, ItemFilter.Bar)] = []
        while let filter = next.popLast() {
            guard seen.insert(filter).inserted else { continue }
            let bar = ItemFilter.bar(for: items, chosen: filter)
            for pick in bar.pills.map(\.pick) + (bar.clears ? [.all] : []) {
                out.append((bar, ItemFilter.bar(for: items, chosen: pick)))
                next.append(pick)
            }
        }
        return out
    }

    /// Where a row's pills are, as the Mac draws them: 6 apart, a joined one's halves 2 apart and 2 narrower.
    func places(_ bar: ItemFilter.Bar) -> [(slot: PillMoves.Slot, x: Double, width: Double)] {
        var x = 0.0, out: [(PillMoves.Slot, Double, Double)] = []
        if bar.clears { out.append((.init(id: "x", on: true), 0, 26)); x = 32 }
        for (i, pill) in bar.pills.enumerated() {
            let width = Double(20 + 7 * pill.label.count - (bar.joined ? 2 : 0))
            out.append((.init(id: pill.filter.id, on: pill.on), x, width))
            x += width + (bar.joined && i == 0 ? 2 : 6)
        }
        return out
    }

    @Test func noPillPassesOneThatStays() {
        #expect(moves.count > 60)
        for (from, to) in moves {
            let was = places(from), now = places(to)
            let plan = PillMoves.plan(from: was.map(\.slot), to: now.map(\.slot))
            let travelling = now.filter { plan[$0.slot.id] == .travels }
            // What's still picked, or just was, stays in sight.
            for pill in now where pill.slot.on && was.contains(where: { $0.slot.id == pill.slot.id }) {
                #expect(plan[pill.slot.id] == .travels, "\(from.selected.id) → \(to.selected.id): \(pill.slot.id)")
            }
            for time in stride(from: 0, through: PillMoves.duration, by: 1.0 / 120) {
                let p = PillMoves.progress(at: time)
                let at = travelling.map { pill in
                    let old = was.first { $0.slot.id == pill.slot.id }!
                    return (x: old.x + (pill.x - old.x) * p, width: old.width + (pill.width - old.width) * p)
                }
                for (a, b) in zip(at, at.dropFirst()) { #expect(b.x - (a.x + a.width) > 1.99, "\(from.selected.id) → \(to.selected.id) at \(time)") }
            }
        }
    }

    @Test func theMoveStartsAndEndsWhereThePillsAre() {
        #expect(PillMoves.progress(at: 0) == 0 && PillMoves.progress(at: PillMoves.duration) == 1 && PillMoves.progress(at: 1) == 1)
        let steps = stride(from: 0, through: PillMoves.duration, by: 1.0 / 60).map(PillMoves.progress)
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func aFadeStartsFromWhatIsSeen() {
        for step in [PillMoves.Step.travels, .refades, .comes, .goes] {
            for now in [0, 0.4, 1] {
                guard let first = PillMoves.fade(step, from: now).first, let last = PillMoves.fade(step, from: now).last else {
                    #expect(step == .travels && now == 1)
                    continue
                }
                #expect(first == (0, now) && last == (1, step == .goes ? 0 : 1), "\(step) from \(now)")
            }
        }
        // What refades is moved while it can't be seen.
        #expect(PillMoves.jump > PillMoves.leaves / PillMoves.duration && PillMoves.jump < PillMoves.comes / PillMoves.duration)
    }
}
