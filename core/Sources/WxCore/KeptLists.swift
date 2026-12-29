/// The lists an iPhone keeps at hand, side by side in the overview behind a list (ListDeck): OpenLists'
/// rules, with the one you're in and which were used last. Never none, at most `openListsMost`.
public struct KeptLists<Place: Hashable & Sendable>: Equatable, Sendable {
    public private(set) var lists: OpenLists<Place>
    /// The same lists, the one used last first.
    public private(set) var used: [Place]

    public init(_ first: Place) {
        lists = OpenLists(first)
        used = [first]
    }

    /// As kept from the last launch. Nil without any. One that `used` doesn't say anything about was used longest ago.
    public init?(open: [Place], used: [Place]) {
        guard let first = open.first else { return nil }
        lists = OpenLists(first, beside: Array(open.dropFirst()))
        let all = lists.open
        var seen = Set<Place>()
        self.used = (used + all).filter { all.contains($0) && seen.insert($0).inserted }
    }

    public var open: [Place] { lists.open }
    /// The one you're in.
    public var current: Place { used[0] }

    /// Opened from anywhere: goes to it when it's here, else it's added after the current one.
    public mutating func open(_ place: Place) {
        if !open.contains(place) {
            makeRoom()
            lists.insert(place, after: current)
        }
        use(place)
    }

    /// A tap in All lists: takes it out (the last one stays), or adds it last. You stay where you are.
    public mutating func toggle(_ place: Place) {
        if open.contains(place) { return close(place) }
        makeRoom()
        lists.insert(place, after: nil)
        used.insert(place, at: 1)
    }

    /// Takes one out (the last one stays). When it's the current one, the one that slides into its place is: the
    /// next, or the one before when it was last.
    public mutating func close(_ place: Place) {
        guard open.count > 1, let at = open.firstIndex(of: place) else { return }
        let wasCurrent = place == current
        lists.close(place)
        used.removeAll { $0 == place }
        if wasCurrent { use(open[min(at, open.count - 1)]) }
    }

    /// Without the ones that are gone (deleted, or left); nil when that's all of them.
    public func keeping(_ exists: (Place) -> Bool) -> KeptLists? {
        var kept = self
        let gone = open.filter { !exists($0) }
        if gone.count == open.count { return nil }
        for place in gone { kept.close(place) }
        return kept
    }

    private mutating func use(_ place: Place) {
        used.removeAll { $0 == place }
        used.insert(place, at: 0)
    }

    /// Full: the one not used for longest makes way.
    private mutating func makeRoom() {
        if open.count == openListsMost, let oldest = used.last { close(oldest) }
    }
}
