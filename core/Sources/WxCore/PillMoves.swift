import Foundation

/// How the filter pills get from one row to the next after a pick. A pill that stays is the same
/// pill: its place, width, corners and colours change together. Nothing passes over a pill that
/// stays: one that would have to fades out where it was and in at its new place.
/// `fixtures/pill_moves.json`; the web's is `plan` in `assets/js/pills.js`.
public enum PillMoves {
    /// A pill in a row, from the left. `on`: it's picked. The × is one too, always on.
    public struct Slot: Equatable, Sendable {
        public var id: String
        public var on: Bool
        public init(id: String, on: Bool) { self.id = id; self.on = on }
    }

    public enum Step: String, Sendable {
        /// Moves to its new place, changing on the way.
        case travels
        /// Fades out where it was, then in at its new place.
        case refades
        /// New in the row: fades in once the others have left.
        case comes
        /// Not in the row any more: fades out where it was.
        case goes
    }

    /// The whole move, how long a pill takes to fade out, and when others start to fade in (seconds).
    public static let duration = 0.28
    public static let leaves = 0.08
    public static let comes = 0.16
    /// The curve all of a pill's values follow (a cubic Bézier's two control points). It starts slowly:
    /// what goes has faded before anything gets to its place.
    public static let curve = (x1: 0.45, y1: 0.0, x2: 0.2, y2: 1.0)

    /// What each pill does, by its id.
    public static func plan(from: [Slot], to: [Slot]) -> [String: Step] {
        let places = Dictionary(uniqueKeysWithValues: to.enumerated().map { ($1.id, $0) })
        var plan: [String: Step] = [:]
        for slot in to where !from.contains(where: { $0.id == slot.id }) { plan[slot.id] = .comes }
        for slot in from where places[slot.id] == nil { plan[slot.id] = .goes }
        // Of those that stay, the ones that keep their order travel: as many as can, picked ones first.
        let kept = from.filter { places[$0.id] != nil }
        let weights = kept.map { slot in to[places[slot.id]!].on ? 10_000 : slot.on ? 100 : 1 }
        var best = weights, before = [Int?](repeating: nil, count: kept.count)
        for i in kept.indices {
            for j in 0..<i where places[kept[j].id]! < places[kept[i].id]! && best[j] + weights[i] > best[i] {
                best[i] = best[j] + weights[i]
                before[i] = j
            }
        }
        for slot in kept { plan[slot.id] = .refades }
        // As good either way: the one further right, which has the shorter way (tags are before kinds).
        var next = best.lastIndex(of: best.max() ?? 0)
        while let i = next {
            plan[kept[i].id] = .travels
            next = before[i]
        }
        return plan
    }

    /// How far along the values are `time` seconds in: 0 to 1.
    public static func progress(at time: Double) -> Double {
        let x = min(max(time / duration, 0), 1)
        guard x > 0, x < 1 else { return x }
        func bezier(_ a: Double, _ b: Double, _ s: Double) -> Double { 3 * a * s * (1 - s) * (1 - s) + 3 * b * s * s * (1 - s) + s * s * s }
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if bezier(curve.x1, curve.x2, mid) < x { low = mid } else { high = mid }
        }
        return bezier(curve.y1, curve.y2, low)
    }

    /// The opacities a pill goes through and when, as shares of `duration`, from the opacity it has now.
    /// A step that has its whole time to be seen (`travels`) only finishes a fade-in it was in the middle of.
    public static func fade(_ step: Step, from now: Double) -> [(time: Double, opacity: Double)] {
        let out = leaves / duration, back = comes / duration
        switch step {
        case .travels: return now >= 1 ? [] : [(0, now), (1, 1)]
        case .refades: return [(0, now), (out, 0), (back, 0), (1, 1)]
        case .comes: return now > 0 ? [(0, now), (1, 1)] : [(0, 0), (back, 0), (1, 1)]
        case .goes: return [(0, now), (out, 0), (1, 0)]
        }
    }

    /// When a pill that `refades` is at its new place: while it can't be seen.
    public static let jump = (leaves + comes) / 2 / duration
}
