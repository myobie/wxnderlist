import SwiftUI
import UIKit
import WxCore

/// How far a list's chat has grown out of its button (WxCore's `FloatingChat`): on springs of its own, so a finger can
/// take hold of it on its way. What it goes to comes from the state (`FloatingChatLayer`); only that view and the
/// button read it, so nothing else is drawn again while it moves.
@MainActor @Observable final class ChatMotion {
    struct Now: Equatable {
        var open = 0.0, preview = 0.0, compact = 0.0
        /// How far it's pulled from as tall as its messages to down to the bar at the bottom.
        var tall = 0.0
        /// How tall the messages and the box are together.
        var content = 0.0
        /// How much of the screen the keyboard of the chat's box covers, and covers once it's up.
        var keyboard = 0.0, keyboardFull = 0.0
        func with(compact: Double) -> Now { var now = self; now.compact = compact; return now }
    }

    struct Target: Equatable { var open = false, preview = false, compact = false, tall = false }

    private(set) var now = Now()
    /// It's not just the button: the layer draws it, and the button's place in the title is empty.
    private(set) var active = false
    /// A finger is on the button: the chat is made now, unseen, so it moves at once when the finger lifts.
    private(set) var prepared = false
    /// What its words were, while they go.
    var said: ChatGlance?
    /// The chat's box has the keyboard (or had, and it's going).
    private(set) var hasKeyboard = false

    @ObservationIgnored private(set) var target = Target()
    @ObservationIgnored private var open = FloatingChat.Spring(0, FloatingChat.phonePaces.opens)
    @ObservationIgnored private var preview = FloatingChat.Spring(0, FloatingChat.phonePaces.preview)
    @ObservationIgnored private var compact = FloatingChat.Spring(0, FloatingChat.phonePaces.compact)
    @ObservationIgnored private var tall = FloatingChat.Spring(0, FloatingChat.phonePaces.compact)
    @ObservationIgnored private var content = FloatingChat.Spring(0, FloatingChat.phonePaces.opens)
    @ObservationIgnored private var heights: (messages: Double?, box: Double?) = (nil, nil)
    /// Beside or under a wide list's name: as tall as FloatingChat.macTall says.
    struct Wide: Equatable { var bare: Bool, set: Double? }
    @ObservationIgnored var wide: Wide? { didSet { if wide != oldValue { aim() } } }
    /// Its height is under a finger.
    @ObservationIgnored private var sizing = false
    @ObservationIgnored private var held: (open: Double, preview: Double)?
    /// How far a finger has pulled it, with Reduce Motion.
    @ObservationIgnored private var pulled: Double?
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last: CFTimeInterval = 0
    @ObservationIgnored private var watched = (at: 0.0, left: 0.0)
    /// The chat's box is being written in.
    @ObservationIgnored private(set) var isWriting = false
    /// Where the keyboard is on the screen right now.
    @ObservationIgnored weak var follower: KeyboardFollower.Guide?

    /// Nothing moves by itself (the checks). With Reduce Motion the layer fades between the ends.
    private static var still: Bool { Automation.noAnimations }

    func go(_ target: Target, at once: Bool = false) {
        self.target = target
        guard held == nil else { return }
        open.target = target.open ? 1 : 0
        open.pace = target.open ? FloatingChat.phonePaces.opens : FloatingChat.phonePaces.closes
        preview.target = target.preview && !target.open ? 1 : 0
        compact.target = target.compact && target.open ? 1 : 0
        tall.target = target.tall ? 1 : 0
        // (Closed, there's nothing to see of it.)
        if open.value == 0 { tall.settle() }
        open.hold(within: 8)
        if once || Self.still { settle() }
        move()
    }

    /// How tall the messages or the box came out. The first time, and while it's hardly open, without moving there.
    func measured(messages: Double? = nil, box: Double? = nil) {
        if let messages { heights.messages = messages }
        if let box { heights.box = box }
        aim()
    }

    private func aim() {
        guard !sizing, let m = heights.messages, let b = heights.box else { return }
        let header = FloatingChat.pad.header
        let wanted = wide.map { FloatingChat.macTall(content: header + m + b, bare: $0.bare, set: $0.set) - header } ?? m + b
        guard wanted != content.target else { return }
        content.target = wanted
        if content.value == 0 || open.value < 0.3 || Self.still || UIAccessibility.isReduceMotionEnabled { content.jump(to: wanted) }
        move()
    }

    /// The box took the keyboard, or let it go.
    func writes(_ now: Bool) {
        isWriting = now
        if now, !hasKeyboard { hasKeyboard = true }
        keyboardMoves()
    }

    // MARK: A finger

    func prepare() {
        guard !prepared, !target.open else { return }
        prepared = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.prepared = false
        }
    }

    func hold() {
        guard held == nil else { return }
        held = (open.value, preview.value)
        (open.speed, preview.speed, tall.speed) = (0, 0, 0)
        move()
    }

    /// `moved`: how far down since it took hold. `reach`: how far it is from closed to open.
    func drag(_ moved: Double, reach: Double) {
        guard let held else { return }
        // (With Reduce Motion nothing follows the finger, but it opens and closes the chat all the same.)
        guard !UIAccessibility.isReduceMotionEnabled else { return pulled = FloatingChat.dragged(from: held.open, moved: moved, reach: reach) }
        open.value = FloatingChat.dragged(from: held.open, moved: moved, reach: reach)
        // Pulled open, the words make way.
        preview.value = held.preview * max(0, 1 - open.value)
        draw()
    }

    /// Let go: whether the chat is open then. The state says so next (`go`), and it goes on at this speed.
    func letGo(speed: Double, reach: Double) -> Bool {
        let opens = FloatingChat.opens(at: pulled ?? open.value, speed: speed, wasOpen: target.open)
        held = nil
        pulled = nil
        open.speed = UIAccessibility.isReduceMotionEnabled ? 0 : speed / reach
        go(target)
        return opens
    }

    /// The handle under the box, `moved` down. `span`: how much taller tall is.
    func pull(_ moved: Double, span: Double, reach: Double) {
        guard held != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        (tall.value, open.value) = FloatingChat.pulled(moved: moved, wasTall: target.tall, span: span, reach: reach)
        draw()
    }

    /// Let go of the handle: what the card is then. The state says so next (`go`).
    func letGoOfHandle(_ moved: Double, speed: Double, span: Double, reach: Double) -> FloatingChat.PhoneSize {
        let size = FloatingChat.size(moved: moved, speed: speed, wasTall: target.tall, span: span, reach: reach)
        held = nil
        if !UIAccessibility.isReduceMotionEnabled {
            if size == .closed { open.speed = speed / reach } else { tall.speed = max(-8, min(8, speed / span)) }
        }
        go(target)
        return size
    }

    /// The handle of a wide one: it's as tall as the finger has it, and stays so once `wide` says it too.
    func size(to height: Double) {
        sizing = true
        content.jump(to: height - FloatingChat.pad.header)
        move()
    }

    func sized() { sizing = false; aim() }

    // MARK: Moving

    private func settle() {
        open.settle()
        preview.settle()
        compact.settle()
        tall.settle()
    }

    private func move() {
        draw()
        guard link == nil else { return }
        last = 0
        let link = CADisplayLink(target: Ticks(self), selector: #selector(Ticks.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func tick(_ link: CADisplayLink) {
        let time = last == 0 ? link.targetTimestamp - link.timestamp : link.targetTimestamp - last
        last = link.targetTimestamp
        if held == nil {
            open.move(time)
            preview.move(time)
            tall.move(time)
        }
        compact.move(time)
        content.move(time)
        draw()
        // (The keyboard moves on its own: it's watched until it has been still for a while.)
        let keys = follower?.covers.now ?? 0
        if keys != watched.at { watched = (keys, 0.5) } else { watched.left = max(0, watched.left - time) }
        let rests = held == nil && open.rests && preview.rests && compact.rests && tall.rests && content.rests && (!hasKeyboard || watched.left == 0)
        if rests {
            link.invalidate()
            self.link = nil
            rested()
        }
    }

    private func draw() {
        let keys = follower?.covers ?? (now: 0, full: 0)
        if hasKeyboard, now.compact == 1 { hasKeyboard = false }
        let next = Now(open: open.value, preview: preview.value, compact: compact.value, tall: tall.value, content: content.value,
                       keyboard: hasKeyboard ? keys.now : 0, keyboardFull: hasKeyboard ? keys.full : 0)
        if next != now { now = next }
        let on = open.value != 0 || open.target != 0 || preview.value != 0 || preview.target != 0 || held != nil
        if on != active { active = on }
    }

    private func rested() {
        if hasKeyboard, !isWriting, follower.map({ $0.covers.now < 1 }) ?? true { hasKeyboard = false }
        if open.value == 0 { heights = (nil, nil); content.jump(to: 0) }
        draw()
    }

    /// The keyboard went somewhere.
    fileprivate func keyboardMoves() {
        watched.left = 0.5
        if active { move() }
    }

    /// The display link keeps its target: this one, not the model.
    private final class Ticks: NSObject {
        weak var motion: ChatMotion?
        init(_ motion: ChatMotion) { self.motion = motion }
        @MainActor @objc func tick(_ link: CADisplayLink) {
            guard let motion else { return link.invalidate() }
            motion.tick(link)
        }
    }
}

/// Where the keyboard is, as it's drawn: also on its way up, and under a finger that pulls it down.
struct KeyboardFollower: UIViewRepresentable {
    let motion: ChatMotion

    func makeUIView(context: Context) -> Guide {
        let view = Guide()
        view.motion = motion
        motion.follower = view
        return view
    }

    func updateUIView(_ view: Guide, context: Context) {}

    /// In the chat's layer only to know its window: what follows the keyboard is in the window itself, behind everything.
    /// (A keyboard layout guide in SwiftUI's views is off by the safe area.)
    final class Guide: UIView {
        weak var motion: ChatMotion?
        private let screen = Screen()
        private var full = 0.0

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            screen.changed = { [weak self] in self?.motion?.keyboardMoves() }
            NotificationCenter.default.addObserver(self, selector: #selector(changes), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            screen.removeFromSuperview()
            guard let window else { return }
            screen.frame = window.bounds
            window.insertSubview(screen, at: 0)
        }

        @objc private func changes(_ note: Notification) {
            guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect, let window else { return }
            let covers = window.bounds.maxY - window.convert(end, from: nil).minY
            if covers > 1 { full = covers }
            motion?.keyboardMoves()
        }

        /// How much of the screen's bottom it covers now, and did when it was last up.
        var covers: (now: Double, full: Double) { (screen.covered, full) }
    }

    final class Screen: UIView {
        var changed: () -> Void = {}
        private let edge = UIView()

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            autoresizingMask = [.flexibleWidth, .flexibleHeight]
            edge.translatesAutoresizingMaskIntoConstraints = false
            edge.isHidden = true
            addSubview(edge)
            keyboardLayoutGuide.usesBottomSafeArea = false
            NSLayoutConstraint.activate([
                edge.topAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor), edge.heightAnchor.constraint(equalToConstant: 1),
                edge.leadingAnchor.constraint(equalTo: leadingAnchor), edge.widthAnchor.constraint(equalToConstant: 1),
            ])
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            changed()
        }

        var covered: Double { bounds.height > 0 ? max(0, bounds.maxY - (edge.layer.presentation() ?? edge.layer).frame.minY) : 0 }
    }
}

/// A finger going up or down on something (the chat's button, its header, a new message). What's under it that scrolls
/// waits until this has given up.
struct ChatPan: UIGestureRecognizerRepresentable {
    enum Way { case down, up, both }
    let way: Way
    /// A finger came down on it.
    var touched: () -> Void = {}
    let began: () -> Void
    let moved: (Double) -> Void
    /// How far it went, and how fast it was let go (points a second, down). Interrupted: 0 and 0.
    let ended: (Double, Double) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        (context.coordinator.way, context.coordinator.touched) = (way, touched)
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { (context.coordinator.way, context.coordinator.touched) = (way, touched) }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let y = pan.translation(in: nil).y
        switch pan.state {
        case .began: began()
        case .changed: moved(y)
        case .ended: ended(y, pan.velocity(in: nil).y)
        case .cancelled, .failed: ended(0, 0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var way = Way.both, touched: () -> Void = {}
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool { touched(); return true }
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let v = (gesture as? UIPanGestureRecognizer)?.velocity(in: nil), abs(v.y) > abs(v.x) else { return false }
            switch way {
            case .down: return v.y > 0
            case .up: return v.y < 0
            case .both: return true
            }
        }
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer }
    }
}

/// A strip to hold and move up or down. It's a UIKit view: over others of those, a touch on SwiftUI's drawing goes to them.
struct ChatGrip: UIViewRepresentable {
    let began: () -> Void
    let moved: (Double) -> Void
    /// As `ChatPan`'s.
    let ended: (Double, Double) -> Void
    var tappedTwice: (() -> Void)?

    final class Strip: UIView {
        var grip: ChatGrip?
        @objc func tapTwice() { grip?.tappedTwice?() }
        @objc func pan(_ pan: UIPanGestureRecognizer) {
            // (In the window: the strip moves with the finger.)
            let y = pan.translation(in: nil).y
            switch pan.state {
            case .began: grip?.began()
            case .changed: grip?.moved(y)
            case .ended: grip?.ended(y, pan.velocity(in: nil).y)
            case .cancelled, .failed: grip?.ended(0, 0)
            default: break
            }
        }
        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let v = (gesture as? UIPanGestureRecognizer)?.velocity(in: nil) else { return true }
            return abs(v.y) > abs(v.x)
        }
    }

    func makeUIView(context: Context) -> Strip {
        let strip = Strip(), pan = UIPanGestureRecognizer(target: strip, action: #selector(Strip.pan))
        pan.maximumNumberOfTouches = 1
        strip.addGestureRecognizer(pan)
        if tappedTwice != nil {
            let taps = UITapGestureRecognizer(target: strip, action: #selector(Strip.tapTwice))
            taps.numberOfTapsRequired = 2
            strip.addGestureRecognizer(taps)
        }
        return strip
    }

    func updateUIView(_ strip: Strip, context: Context) { strip.grip = self }
}
