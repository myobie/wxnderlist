/// Lists open next to each other, left to right: never none, at most `most`, each once.
/// The same rules as the web (fixtures/open_lists.json).
public struct OpenLists<Place: Equatable & Sendable>: Equatable, Sendable {
    public private(set) var open: [Place]

    public init(_ first: Place, beside: [Place] = []) {
        open = [first]
        for place in beside where !open.contains(place) && open.count < openListsMost { open.append(place) }
    }

    public var first: Place { open[0] }
    public var beside: [Place] { Array(open.dropFirst()) }

    /// A plain click: just that one.
    public mutating func only(_ place: Place) { open = [place] }

    /// An Option click on a folder: its lists, as many as there may be. A folder without any changes nothing.
    public mutating func all(_ places: [Place]) {
        guard let first = places.first else { return }
        self = OpenLists(first, beside: Array(places.dropFirst()))
    }

    /// Option-Return in the command bar: opens it beside the others. One that's open stays where it is.
    public mutating func beside(_ place: Place) {
        if !open.contains(place) { toggle(place) }
    }

    /// A Shift or Command click: opens it on the right (in the last place when the row is full), or closes it.
    public mutating func toggle(_ place: Place) {
        if open.contains(place) { return close(place) }
        if open.count == openListsMost { open.removeLast() }
        open.append(place)
    }

    /// A new one right after another (nil: last). Does nothing when it's open already, or the row is full.
    public mutating func insert(_ place: Place, after other: Place?) {
        guard !open.contains(place), open.count < openListsMost else { return }
        let at = other.flatMap(open.firstIndex).map { $0 + 1 } ?? open.count
        open.insert(place, at: at)
    }

    /// The last one open stays.
    public mutating func close(_ place: Place) {
        guard open.count > 1 else { return }
        open.removeAll { $0 == place }
    }

    /// Esc.
    public mutating func closeLast() { close(open[open.count - 1]) }

    /// Closes the ones that are gone, unless that's all of them.
    public mutating func keep(_ exists: (Place) -> Bool) {
        let left = open.filter(exists)
        if !left.isEmpty { open = left }
    }
}

/// The most lists open side by side (docs/limits.md).
public let openListsMost = 12
