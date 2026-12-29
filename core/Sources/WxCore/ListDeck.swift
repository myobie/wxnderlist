import Foundation

/// An iPhone's list pulled down (docs/features.md, "Search and switch lists"): the list shrinks into a card with
/// Search over it and the other lists beside it (the overview), and a second pull makes Search fill the screen.
///
/// Everything is placed from two numbers: `depth` (0 the list, 1 the overview, 2 search, and all between while a
/// finger moves it) and `shift` (how far the cards are swiped sideways, in cards).
public struct ListDeck: Equatable, Sendable {
    public enum Stage: Int, Equatable, Sendable, CaseIterable {
        case list, overview, search
        public var depth: Double { Double(rawValue) }
        /// Where Escape and Cancel go.
        public var back: Stage { Stage(rawValue: rawValue - 1) ?? .list }
    }

    /// The screen, and what the status bar takes of it.
    public var width: Double
    public var height: Double
    public var safeTop: Double
    /// The Search card's in the overview: its line and its buttons.
    public var searchHeight: Double

    public init(width: Double, height: Double, safeTop: Double, searchHeight: Double) {
        (self.width, self.height, self.safeTop, self.searchHeight) = (width, height, safeTop, searchHeight)
    }

    /// At each side of a card.
    public static let side = 28.0
    /// Between cards, and between Search and the cards.
    public static let gap = 12.0
    public static let radius = 26.0
    /// How much of the card still shows under full search.
    public static let strip = 84.0
    /// Over a list's name in its card, in the list's own points.
    static let overTitle = 10.0

    public var cardWidth: Double { max(1, width - 2 * Self.side) }
    /// How much smaller a list is as a card.
    public var cardScale: Double { cardWidth / max(1, width) }
    public var searchTop: Double { safeTop + 8 }
    /// A card's top in the overview, and under full search.
    public var overviewTop: Double { searchTop + searchHeight + Self.gap }
    public var searchedTop: Double { max(overviewTop + 1, height - Self.strip) }

    // MARK: Where things are

    /// How far a list has shrunk into its card.
    static func shrunk(_ depth: Double) -> Double { min(1, max(0, depth)) }

    public struct Card: Equatable, Sendable {
        public var scale: Double
        /// Its left and top edges on the screen.
        public var x: Double
        public var top: Double
        /// What's cut off the list's top (the status bar's room), in the list's points.
        public var cut: Double
        /// The top corners', on the screen.
        public var radius: Double
        /// How far to move the list, scaled around its own top left corner, to be there.
        public var y: Double { top - cut * scale }
    }

    /// A card `offset` cards to the right of the middle one.
    public func card(offset: Double, depth: Double, shift: Double = 0) -> Card {
        let s = Self.shrunk(depth)
        let scale = 1 - (1 - cardScale) * s
        let wide = width * scale
        // In step with the size, so what's under the finger stays under it.
        let cut = max(0, safeTop - Self.overTitle)
        let y = depth <= 1 ? (overviewTop - cut * cardScale) * s : top(depth) - cut * scale
        return Card(scale: scale, x: (width - wide) / 2 + (offset - shift) * (wide + Self.gap),
                    top: y + cut * s * scale, cut: cut * s, radius: Self.radius * min(1, s * 5))
    }

    /// The cards' top edge from the overview on.
    func top(_ depth: Double) -> Double { overviewTop + max(0, depth - 1) * (searchedTop - overviewTop) }

    public struct Search: Equatable, Sendable {
        public var height: Double
        public var opacity: Double
        public var scale: Double
    }

    /// The Search card: fading and growing in behind the list, then down to the card as that makes way.
    public func search(depth: Double) -> Search {
        let s = Self.shrunk(depth)
        return Search(height: max(searchHeight, top(depth) - Self.gap - searchTop), opacity: s, scale: 0.94 + 0.06 * s)
    }

    /// The dots' and the +'s, at the bottom: only in the overview.
    public static func dots(depth: Double) -> Double {
        max(0, min(1, depth <= 1 ? (depth - 0.4) / 0.6 : 1 - (depth - 1) * 4))
    }

    // MARK: A finger

    /// How far a finger that took hold at `y` goes from the list to the overview, for what's under it to stay under it.
    func pull(at y: Double) -> Double {
        let end = card(offset: 0, depth: 1)
        return max(60, end.y - y * (1 - end.scale))
    }

    /// The depth after a finger that took hold at `y`, at `start`, has moved `drag` down. From the list it goes to
    /// the overview and gives only a little past it: search takes a second pull.
    public func depth(from start: Double, drag: Double, at y: Double) -> Double {
        let first = pull(at: y), second = searchedTop - overviewTop
        let begun = start <= 1 ? start * first : first + (start - 1) * second
        let most = Self.stage(at: start) == .list ? first : first + second
        var now = max(0, begun + drag)
        if now > most { now = most + Self.give(now - most) }
        return now <= first ? now / first : 1 + (now - first) / second
    }

    /// Past an end, less and less.
    static func give(_ past: Double) -> Double { past * 60 / (past + 120) }

    /// The stage a depth is nearest to.
    public static func stage(at depth: Double) -> Stage { depth < 0.5 ? .list : depth < 1.5 ? .overview : .search }

    /// Far enough to go on when let go: the first pull, and any other.
    public static let firstPull = 90.0
    public static let nextPull = 70.0
    /// Points a second.
    public static let flick = 500.0

    /// Where it goes when let go: `from` is the stage it was taken at, `depth` where it is now.
    public static func letGo(from: Stage, drag: Double, speed: Double, depth: Double) -> Stage {
        let need = from == .list ? firstPull : nextPull
        // A flick back takes back a long pull.
        let down = drag > 0 && speed > -flick && (drag >= need || speed >= flick)
        let up = drag < 0 && speed < flick && (drag <= -need || speed <= -flick)
        switch from {
        case .list: return down ? .overview : .list
        case .overview: return down ? .search : up ? .list : .overview
        case .search: return !up ? .search : depth < 0.6 ? .list : .overview
        }
    }

    /// The cards after a finger has moved `drag` sideways, from `start`: with none at that side, they give only a little.
    public func shift(from start: Double, drag: Double, before: Bool, after: Bool) -> Double {
        let card = cardWidth + Self.gap
        let moved = start * card - drag
        if moved > 0, !after { return Self.give(moved) / card }
        if moved < 0, !before { return -Self.give(-moved) / card }
        return min(1, max(-1, moved / card))
    }

    /// One card on (1), back (-1) or neither: past 30 % of a card, or with a flick.
    public static func swiped(shift: Double, speed: Double, before: Bool, after: Bool) -> Int {
        let on = after && shift > 0 && speed < flick && (shift >= 0.3 || speed <= -flick)
        let back = before && shift < 0 && speed > -flick && (shift <= -0.3 || speed >= flick)
        return on ? 1 : back ? -1 : 0
    }

    /// How fast the depth changes under a finger moving at `speed` points a second.
    public func depthSpeed(_ speed: Double, depth: Double, at y: Double) -> Double {
        speed / (depth <= 1 ? pull(at: y) : searchedTop - overviewTop)
    }
}

/// A value on its way to rest, at the speed the finger left it with: SwiftUI's `.snappy(duration: 0.3)`, kept as
/// numbers so a finger can take hold of it anywhere on the way.
public struct DeckSpring: Equatable, Sendable {
    public var value: Double
    public var speed: Double
    public var target: Double
    static let frequency = 2 * Double.pi / 0.3
    static let damping = 0.85

    public init(_ value: Double, speed: Double = 0, target: Double? = nil) {
        (self.value, self.speed, self.target) = (value, speed, target ?? value)
    }

    public var rests: Bool { abs(value - target) < 0.0005 && abs(speed) < 0.01 }

    /// On by `time` seconds.
    public mutating func step(_ time: Double) {
        let w = Self.frequency, decay = Self.damping * w, turn = w * (1 - Self.damping * Self.damping).squareRoot()
        let away = value - target, b = (speed + decay * away) / turn
        let fade = exp(-decay * time), c = cos(turn * time), s = sin(turn * time)
        value = target + fade * (away * c + b * s)
        speed = fade * ((b * turn - decay * away) * c - (away * turn + decay * b) * s)
        if rests { (value, speed) = (target, 0) }
    }
}
