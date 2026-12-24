import Foundation

/// A row held and dragged up or down a list of rows of known heights (the Android app's long-press
/// drag): where it would land, how far each other row steps aside to make room, and the move to
/// write, in `onMove`'s terms (`from`, then `to` counted before the row is taken out).
public struct RowDrag: Equatable, Sendable {
    /// The dragged row's index, where it started.
    public let index: Int
    /// How far it has been dragged, in points (down is positive).
    public let distance: Double

    public init(index: Int, distance: Double) {
        self.index = index
        self.distance = distance
    }

    /// The index it would land at, among `heights` (each row's height, in drawn order): it passes a
    /// neighbour once its middle crosses that neighbour's middle.
    public func target(heights: [Double]) -> Int {
        guard heights.indices.contains(index) else { return index }
        var at = index
        if distance > 0 {
            var passed = 0.0
            while at + 1 < heights.count {
                // Its bottom edge has to cross the neighbour's middle.
                let needed = passed + heights[at + 1] / 2
                if distance < needed { break }
                passed += heights[at + 1]
                at += 1
            }
        } else if distance < 0 {
            var passed = 0.0
            while at > 0 {
                let needed = passed + heights[at - 1] / 2
                if -distance < needed { break }
                passed += heights[at - 1]
                at -= 1
            }
        }
        return at
    }

    /// How far the row at `row` moves to make room: the dragged row's height, up or down, for the
    /// rows it has passed; nothing for the others (the dragged row itself follows the finger).
    public func shift(of row: Int, heights: [Double]) -> Double {
        guard heights.indices.contains(index), row != index else { return 0 }
        let landing = target(heights: heights)
        if landing > index, row > index, row <= landing { return -heights[index] }
        if landing < index, row < index, row >= landing { return heights[index] }
        return 0
    }

    /// The move to write once it's let go, as SwiftUI's `onMove(from:to:)` takes it, or nil if it
    /// lands where it started.
    public func move(heights: [Double]) -> (from: IndexSet, to: Int)? {
        let landing = target(heights: heights)
        if landing == index { return nil }
        return (IndexSet(integer: index), landing > index ? landing + 1 : landing)
    }
}
