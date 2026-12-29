import Foundation

/// Where lists open side by side go in the window's room beside the sidebar, with an open to-do's details
/// as a page right after the list it was picked in. They share the room, each as wide as the next; when
/// that would make them too narrow, the row is wider than the room and scrolls sideways, and always comes
/// to rest with a list at the left edge (`stops`).
public struct OpenListsLayout: Equatable, Sendable {
    public struct Place: Equatable, Sendable {
        /// From the row's start: on screen it's this far less what's scrolled past.
        public var x: Double
        public var width: Double
        public var end: Double { x + width }
    }

    public var lists: [Place]
    public var detail: Place?
    /// The list the open to-do is in.
    public var detailAfter: Int?
    /// There's no room beside the list: the details lie over it, and its edge shows.
    public var detailCovers = false
    /// The room, and the whole row.
    public var width: Double
    public var rowWidth: Double
    /// How far the row is scrolled with each list at the left edge (the last ones: as far as it goes).
    public var stops: [Double]

    public var scrolls: Bool { rowWidth > width }
    public var end: Double { max(0, rowWidth - width) }

    /// Between the pages and around them.
    public static let gap = 16.0
    /// Between a list and its open to-do: the two read as one thing, cut in two.
    public static let joint = 2.0
    /// A list is never narrower, unless the room itself is.
    public static let listMinimum = 280.0
    public static let detail = (least: 300.0, most: 520.0)
    /// How much of a list shows beside details that cover it, and of the next list past the edge.
    public static let edge = 32.0

    /// `detailAfter`: the list the open to-do is in.
    public static func make(width: Double, lists count: Int, detailAfter: Int? = nil) -> OpenListsLayout {
        let details = detailAfter == nil ? 0 : 1
        func room(_ n: Int, _ peek: Double = 0) -> Double { width - gap * Double(n + 1) - joint * Double(details) - peek }
        func fits(_ n: Int, _ peek: Double = 0) -> Bool { room(n, peek) >= Double(n) * listMinimum + (detailAfter == nil ? 0 : detail.least) }
        // How many are whole at once, and how much of the next one shows.
        var shown = count, peek = 0.0
        if !fits(count) {
            peek = edge
            while shown > 1, !fits(shown, peek) { shown -= 1 }
            if details == 1, !fits(shown, peek) { peek = 0 }
        }
        let covers = details == 1 && !fits(shown, peek)
        let detailWidth: Double? = detailAfter.map { _ in
            covers ? width - 2 * gap - edge : min(detail.most, max(detail.least, (room(shown, peek) / Double(shown + 1)).rounded()))
        }
        let left = max(0, covers ? width - 2 * gap : room(shown, peek) - (detailWidth ?? 0))
        let each = (left / Double(shown)).rounded(.down)
        var places: [Place] = [], x = gap, detailPlace: Place?
        for i in 0..<count {
            // The last one takes what rounding leaves, when they all show.
            let mine = i == count - 1 && shown == count ? left - each * Double(count - 1) : each
            places.append(Place(x: x, width: mine))
            if i == detailAfter, let detailWidth {
                if covers {
                    detailPlace = Place(x: x + edge, width: detailWidth)
                } else {
                    detailPlace = Place(x: x + mine + joint, width: detailWidth)
                    x += detailWidth + joint
                }
            }
            x += mine + gap
        }
        let end = max(0, x - width)
        return OpenListsLayout(lists: places, detail: detailPlace, detailAfter: detailAfter, detailCovers: covers,
                               width: width, rowWidth: max(x, width), stops: places.map { min(end, $0.x - gap) })
    }

    /// How far to scroll, from `offset`, so this list is whole, and its open to-do too: no further than it takes.
    public func revealing(_ list: Int, from offset: Double) -> Double {
        guard scrolls, lists.indices.contains(list) else { return 0 }
        let start = lists[list].x - Self.gap
        let finish = max(lists[list].end, detailAfter == list ? detail?.end ?? 0 : 0) + Self.gap
        if start < offset { return stops[list] }
        if finish > offset + width { return stops.first { finish <= $0 + width } ?? stops[list] }
        return offset
    }

    /// Where the row comes to rest when let go at `offset`, moving at `speed` (points a second), having
    /// rested at `start`: the nearest stop to where it was going. A flick goes at least one further.
    public func resting(from start: Double, at offset: Double, speed: Double) -> Double {
        guard scrolls else { return 0 }
        let going = offset + speed * 0.2
        let nearest = stops.min { abs($0 - going) < abs($1 - going) } ?? 0
        guard abs(speed) > 150, nearest == start else { return nearest }
        return (speed > 0 ? stops.first { $0 > start } : stops.last { $0 < start }) ?? nearest
    }

    /// A step to the next list or the one before (a mouse wheel's notch).
    public func step(_ forward: Bool, from offset: Double) -> Double {
        (forward ? stops.first { $0 > offset + 0.5 } : stops.last { $0 < offset - 0.5 }) ?? (forward ? end : 0)
    }

    /// Pulled past either end, the row gives less and less.
    public func pulled(to offset: Double) -> Double {
        func give(_ past: Double) -> Double { past * 60 / (past + 120) }
        return offset < 0 ? -give(-offset) : offset > end ? end + give(offset - end) : offset
    }
}

/// The row on its way to rest: on at the speed it was let go with, and to its stop without going past and back.
public struct Settling: Equatable, Sendable {
    public let from: Double, to: Double, speed: Double
    static let quickness = 14.0
    public init(from: Double, to: Double, speed: Double = 0) {
        self.from = from
        self.to = to
        // Away from where it's going, or faster than it can stop: it would swing past.
        let way = from - to, most = -way * Self.quickness
        self.speed = way == 0 ? 0 : most > 0 ? min(max(0, speed), most) : max(min(0, speed), most)
    }

    public func offset(after t: Double) -> Double {
        let way = from - to
        return to + (way + (speed + Self.quickness * way) * t) * exp(-Self.quickness * t)
    }
    /// Less than half a pixel left.
    public func rests(after t: Double) -> Bool { t > 0.05 && abs(offset(after: t) - to) < 0.25 }
}
