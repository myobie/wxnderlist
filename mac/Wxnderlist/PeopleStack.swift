import AppKit
import WxCore

/// A list's people as overlapping pictures, each cut out of the one before it: the list's header, and its
/// chat's. One button: a click anywhere on it.
final class PeopleStack: NSStackView {
    private(set) var stack: AvatarStack
    var onClick: (() -> Void)?
    /// The second click of a double-click (the first was a click).
    var onDoubleClick: (() -> Void)?
    /// What the button does, for the tooltip and VoiceOver.
    var label = "" {
        didSet { toolTip = label; setAccessibilityLabel(label) }
    }
    private var drawn: [String] = []
    private var shown: (ids: [String], here: [String: Bool]) = ([], [:])

    init(_ stack: AvatarStack) {
        self.stack = stack
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = -CGFloat(stack.overlap)
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked)))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    isolated deinit { stopWatching() }

    private var secondClick: Any?

    /// A click counts at once. It can open the chat, and the people move aside for it, so the second click of a
    /// double-click lands on something else: it's caught wherever it lands.
    @objc func clicked() {
        onClick?()
        guard onDoubleClick != nil else { return }
        stopWatching()
        secondClick = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated { self?.takes(event) == true } ? nil : event
        }
        Deferred.after(NSEvent.doubleClickInterval, DispatchWorkItem { [weak self, watching = clicks + 1] in
            if self?.clicks == watching { self?.stopWatching() }
        })
        clicks += 1
    }
    private var clicks = 0

    /// The next click in the app after one here: whether it was the double-click's second.
    func takes(_ click: NSEvent) -> Bool {
        stopWatching()
        guard click.clickCount == 2, click.window === window else { return false }
        onDoubleClick?()
        return true
    }

    private func stopWatching() {
        secondClick.map(NSEvent.removeMonitor)
        secondClick = nil
    }

    override func accessibilityPerformPress() -> Bool { onClick?(); return onClick != nil }

    /// The same people, larger or smaller.
    func resize(_ stack: AvatarStack, model: AppModel) {
        guard stack != self.stack else { return }
        self.stack = stack
        spacing = -CGFloat(stack.overlap)
        drawn = []
        show(shown.ids, here: shown.here, model: model)
    }

    /// `here`: who has the list open now, and whether they're idle (a ring round their picture).
    func show(_ ids: [String], here: [String: Bool] = [:], model: AppModel) {
        let agents = Set(ids.filter { (try? model.store.fetch(UserRecord.self, id: $0))??.isAgent == true })
        let key = ids.map { "\($0):\(here[$0].map { $0 ? "idle" : "here" } ?? "away"):\(agents.contains($0))" }
        shown = (ids, here)
        guard key != drawn else { return }
        drawn = key
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        for id in ids {
            let avatar = AvatarView(model: model, size: CGFloat(stack.size))
            avatar.initialsSize = CGFloat(stack.initialsSize)
            avatar.userID = id
            avatar.toolTip = switch here[id] {
            case false?: String(localized: "\(model.member(id).plain) is here")
            case true?: String(localized: "\(model.member(id).plain) is here (idle)")
            case nil: model.member(id).plain
            }
            let box = NSView()
            avatar.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(avatar)
            NSLayoutConstraint.activate([
                avatar.topAnchor.constraint(equalTo: box.topAnchor), avatar.bottomAnchor.constraint(equalTo: box.bottomAnchor),
                avatar.leadingAnchor.constraint(equalTo: box.leadingAnchor), avatar.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            ])
            if let idle = here[id] {
                // A ring just outside the picture, with a gap of the background between.
                let ring = PresenceRing()
                ring.color = idle ? PresenceRing.idle : PresenceRing.active
                ring.setAccessibilityElement(true)
                ring.setAccessibilityLabel(idle ? "\(model.member(id).plain) is here (idle)" : "\(model.member(id).plain) is here")
                ring.translatesAutoresizingMaskIntoConstraints = false
                box.addSubview(ring)
                NSLayoutConstraint.activate([
                    ring.centerXAnchor.constraint(equalTo: avatar.centerXAnchor), ring.centerYAnchor.constraint(equalTo: avatar.centerYAnchor),
                    ring.widthAnchor.constraint(equalTo: avatar.widthAnchor, constant: 7), ring.heightAnchor.constraint(equalTo: avatar.heightAnchor, constant: 7),
                ])
            }
            addArrangedSubview(box)
        }
        // Each picture cut out of the one before it by a gap: a cut, not a ring of a
        // colour, so it reads on any theme; little enough overlap
        // that the initials of one partly under the next stay whole.
        // The cut follows the next picture's shape: a hexagon in front of an agent.
        for (box, nextID) in zip(arrangedSubviews, ids.dropFirst()) {
            box.wantsLayer = true
            box.layer?.mask = TaskListViewController.cutout(stack, next: agents.contains(nextID) ? .hexagon : .circle)
        }
    }
}
