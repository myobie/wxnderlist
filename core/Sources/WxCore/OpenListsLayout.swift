/// Where lists open side by side go in the window's room beside the sidebar, with an open to-do's details
/// as a page right after the list it was picked in.
public struct OpenListsLayout: Equatable, Sendable {
    public struct Place: Equatable, Sendable {
        public var x: Double
        public var width: Double
        /// Not when there's no room for it: it's past the edge it's nearest, and comes back when there is.
        public var shown: Bool
        public var end: Double { x + width }
    }

    public var lists: [Place]
    public var detail: Place?
    /// There's no room beside the list: the details lie over it, and its edge shows.
    public var detailCovers = false

    /// Between the pages and around them.
    public static let gap = 16.0
    /// Two lists fit beside the sidebar in the narrowest window (720 wide, 472 of it the lists').
    public static let listMinimum = 210.0
    public static let detail = (least: 300.0, most: 520.0)
    /// How much of a list shows beside details that cover it.
    public static let edge = 32.0

    /// `active`: the list in use, which always shows. `detailAfter`: the list the open to-do is in.
    public static func make(width: Double, lists count: Int, active: Int, detailAfter: Int? = nil) -> OpenListsLayout {
        let anchor = min(max(detailAfter ?? active, 0), count - 1), detailLeast = detailAfter == nil ? 0 : detail.least
        func room(_ n: Int) -> Double { width - gap * Double(n + 1 + (detailAfter == nil ? 0 : 1)) }
        func fits(_ n: Int) -> Bool { room(n) >= Double(n) * listMinimum + detailLeast }
        // The furthest from the one in use goes first; of two as far, the one on the right.
        var first = 0, last = count - 1
        while first < last, !fits(last - first + 1) {
            if last - anchor >= anchor - first { last -= 1 } else { first += 1 }
        }
        let shown = last - first + 1
        let covers = detailAfter != nil && !fits(shown)
        let detailWidth: Double? = detailAfter.map { _ in
            covers ? width - 2 * gap - edge : min(detail.most, max(detail.least, (room(shown) / Double(shown + 1)).rounded()))
        }
        let left = covers ? width - 2 * gap : room(shown) - (detailWidth ?? 0)
        let each = max(0, (left / Double(shown)).rounded(.down))
        var places: [Place] = [], x = gap, detailPlace: Place?
        for i in 0..<count {
            guard (first...last).contains(i) else {
                places.append(Place(x: i < first ? -(each + gap) * Double(first - i) : width + gap + (each + gap) * Double(i - last - 1), width: each, shown: false))
                continue
            }
            // The last one takes what rounding leaves.
            let mine = i == last ? left - each * Double(shown - 1) : each
            places.append(Place(x: x, width: mine, shown: true))
            x += mine + gap
            if i == detailAfter, let detailWidth {
                detailPlace = Place(x: covers ? gap + edge : x, width: detailWidth, shown: true)
                x += detailWidth + gap
            }
        }
        return OpenListsLayout(lists: places, detail: detailPlace, detailCovers: covers)
    }
}
