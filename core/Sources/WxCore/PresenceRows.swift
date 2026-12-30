import Observation

/// The presence timeline as rows read it: a row that reads its to-do's capsule is drawn again when that capsule
/// changes, and not when another's does or another list opens.
public final class PresenceRows: Observable {
    private let registrar = ObservationRegistrar()
    public private(set) var timeline = PresenceTimeline()

    public init() {}

    public subscript(task: String) -> PresenceTimeline.Capsule? {
        registrar.access(self, keyPath: \.[task])
        return timeline.capsules[task]
    }

    public func set(_ next: PresenceTimeline) {
        let before = timeline.capsules
        let changed = Set(before.keys).union(next.capsules.keys).filter { before[$0] != next.capsules[$0] }
        for task in changed { registrar.willSet(self, keyPath: \.[task]) }
        timeline = next
        for task in changed { registrar.didSet(self, keyPath: \.[task]) }
    }
}
