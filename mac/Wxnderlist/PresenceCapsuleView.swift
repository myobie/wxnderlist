import AppKit
import WxCore

/// Someone else has the to-do open: the row's presence capsule (WxCore's PresenceCapsule),
/// drawn from the model's PresenceTimeline and the time. It draws frames only while it moves
/// (PresenceCapsule.movesUntil), with the screen's clock; between its looks one timer waits for
/// the next (nextMove). Nothing runs while it's off screen, covered or hidden. Nothing here is
/// kept but the avatars' views, reused per person.
final class PresenceCapsuleView: NSView, DumpLeaf {
    let model: AppModel
    /// The to-do's capsule (nil: nobody, and nothing leaving).
    var capsule: PresenceTimeline.Capsule? {
        didSet { if capsule != oldValue { changed() } }
    }
    /// How many avatars there's room for (RowMeta's steps, PresenceCapsule.steps).
    var maxAvatars = Int.max {
        didSet { if maxAvatars != oldValue { changed() } }
    }
    /// The capsule's colour: the empty checkbox's (the ring between avatars too).
    var fill: NSColor = .quaternaryLabelColor { didSet { needsDisplay = true; rings.values.forEach { $0.ring = fill } } }
    /// The to-do's seed for the idle looks (PresenceCapsule.seed; nil: none).
    var seed: UInt32? {
        didSet { if seed != oldValue { updateClock(); redraw() } }
    }
    /// Whether the eyes look about between arrivals: not while a check or a picture needs the
    /// screen still (WX_SNAPSHOT, WX_NO_ANIMATIONS), unless it asks for them (WX_CAPSULE_IDLE).
    static let idleLooks: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["WX_CAPSULE_IDLE"] != nil || (env["WX_SNAPSHOT"] == nil && env["WX_NO_ANIMATIONS"] == nil)
    }()
    /// The eyes' colours: the theme's (PresenceCapsule.colors).
    var colors: PresenceCapsule.Colors? { didSet { if colors != oldValue { needsDisplay = true } } }

    private var rings: [String: Ring] = [:]
    private var link: CADisplayLink?
    /// Until the next look starts.
    private var wake: Timer?
    /// The width last drawn: the row lays out again only when it changes.
    private var drawnWidth: CGFloat?
#if DEBUG
    private var timer: Timer?
#endif

    init(model: AppModel) {
        self.model = model
        super.init(frame: NSRect(x: 0, y: 0, width: PresenceCapsule.eyesOnly, height: PresenceCapsule.height))
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError() }

    nonisolated override var isFlipped: Bool { true }

    /// For the checks: who, and how many avatars it shows once it has settled.
    var dumpDescription: String {
        guard let capsule else { return "presence none" }
        let staying = capsule.viewers.filter { $0.left == nil || $0.left == capsule.vanished }.count
        return "presence \"\(accessibilityLabel() ?? "")\" avatars=\(min(staying, maxAvatars))"
    }

    /// The time (the unit tests set their own).
    static var clock: () -> Double = { Date().timeIntervalSince1970 }
    static var now: Double { clock() }

    private var seedNow: UInt32? { Motion.reduced ? nil : seed }

    var frameNow: PresenceCapsule.Frame? {
        capsule.map { PresenceCapsule.frame($0, at: Self.now, reducedMotion: Motion.reduced, maxAvatars: maxAvatars, seed: seedNow) }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: (frameNow?.width ?? PresenceCapsule.eyesOnly).rounded(.up), height: PresenceCapsule.height)
    }

    /// Whether it moves now (frames), and if not, when it next will (one timer).
    var schedule: (moving: Bool, next: Double?) {
        guard let capsule else { return (false, nil) }
        let now = Self.now
        if PresenceCapsule.movesUntil(capsule, at: now, reducedMotion: Motion.reduced, seed: seedNow) != nil { return (true, nil) }
        return (false, PresenceCapsule.nextMove(capsule, after: now, reducedMotion: Motion.reduced, seed: seedNow))
    }

    private func changed() {
        // Under a check: when its viewers change, [time, -1, viewers, on screen].
#if DEBUG
        Snapshot.capsuleFrames?.append([Self.now, -1, Double(capsule?.viewers.count ?? 0), window == nil ? 0 : 1])
#endif
        let users = Set(capsule?.viewers.map(\.user) ?? [])
        for (user, ring) in rings where !users.contains(user) {
            ring.removeFromSuperview()
            rings[user] = nil
        }
        for user in capsule?.viewers.map(\.user) ?? [] where rings[user] == nil {
            let ring = Ring(avatar: AvatarView(model: model, size: CGFloat(PresenceCapsule.avatarSide)))
            ring.avatar.userID = user
            ring.ring = fill
            addSubview(ring)
            rings[user] = ring
        }
        updateClock()
        redraw()
    }

    /// The clock: only while something in it moves, and it's on screen; else one timer to the next look.
    func updateClock() {
        let onScreen = window.map { $0.occlusionState.contains(.visible) && $0.isVisible } == true && !isHiddenOrHasHiddenAncestor
        let (moving, next) = schedule
        wake?.invalidate()
        wake = nil
        if onScreen, !moving, let next {
            let timer = Timer(timeInterval: max(next - Self.now, 0), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateClock() }
            }
            timer.tolerance = 0.01
            RunLoop.main.add(timer, forMode: .common)
            wake = timer
        }
#if DEBUG
        // Under a check with the window covered or the screen off, a timer stands in for the screen's own clock.
        if Snapshot.capsuleFrames != nil {
            let unseen = window != nil && !onScreen && !isHiddenOrHasHiddenAncestor && moving
            if unseen, timer == nil {
                let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            } else if !unseen, let timer {
                timer.invalidate()
                self.timer = nil
                redraw()
            }
        }
#endif
        if onScreen && moving, link == nil {
            let link = displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !(onScreen && moving), let link {
            link.invalidate()
            self.link = nil
            redraw()
        }
    }

    @objc private func tick() {
        redraw()
        if !schedule.moving { updateClock() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window { NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window) }
        updateClock()
        redraw()
    }

    /// Covered, it stood still: uncovered, it's as it is now.
    @objc private func visibilityChanged() {
        updateClock()
        redraw()
    }
    override func viewDidHide() { super.viewDidHide(); updateClock() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateClock() }

    /// One frame: the width (the row makes room), the avatars where they are now, the eyes.
    func redraw() {
        let frame = frameNow
        let laidOut = CGFloat(frame?.width ?? PresenceCapsule.eyesOnly).rounded(.up)
        if laidOut != drawnWidth {
            drawnWidth = laidOut
            invalidateIntrinsicContentSize()
        }
#if DEBUG
        if Snapshot.capsuleFrames != nil, window != nil, let frame {
            Snapshot.capsuleFrames?.append([Self.now, frame.width, frame.scale, frame.opacity, frame.eyes[0].whiteHeight, frame.eyes[0].pupilX])
            // WX_SNAPSHOT_CAPSULES=<folder>: each frame as a picture too, named by its time (the pull requests' strips).
            if let folder = ProcessInfo.processInfo.environment["WX_SNAPSHOT_CAPSULES"] {
                let at = Self.now
                DispatchQueue.main.async { [weak self] in
                    guard let self, let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return }
                    cacheDisplay(in: bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(String(format: "%.4f.png", at)))
                }
            }
        }
#endif
        alphaValue = CGFloat(frame?.opacity ?? 0)
        let scale = CGFloat(frame?.scale ?? 1)
        let width = CGFloat(frame?.width ?? PresenceCapsule.eyesOnly)
        let centre = NSPoint(x: width / 2, y: CGFloat(PresenceCapsule.height) / 2)
        let drawn = Dictionary((frame?.avatars ?? []).map { ($0.user, $0) }, uniquingKeysWith: { a, _ in a })
        var last: NSView?
        for user in capsule?.viewers.map(\.user) ?? [] {
            guard let ring = rings[user] else { continue }
            guard let a = drawn[user] else { ring.isHidden = true; continue }
            ring.isHidden = false
            // The avatar's 16 and its 1-point ring, scaled about its own centre, then the capsule's about its own.
            let side = CGFloat(PresenceCapsule.avatarSide + 2 * PresenceCapsule.separator) * CGFloat(a.scale) * scale
            let mid = NSPoint(x: centre.x + (CGFloat(a.x + PresenceCapsule.avatarSide / 2) - centre.x) * scale, y: centre.y)
            ring.frame = NSRect(x: mid.x - side / 2, y: mid.y - side / 2, width: side, height: side)
            ring.alphaValue = CGFloat(a.opacity)
            ring.ringed = last != nil
            // Later ones on top.
            if let last { addSubview(ring, positioned: .above, relativeTo: last) }
            last = ring
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let frame = frameNow else { return }
        let scale = CGFloat(frame.scale)
        let width = CGFloat(frame.width), height = CGFloat(PresenceCapsule.height)
        let context = NSGraphicsContext.current!.cgContext
        context.saveGState()
        context.translateBy(x: width / 2, y: height / 2)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -width / 2, y: -height / 2)
        fill.setFill()
        let shape = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: height), xRadius: height / 2, yRadius: height / 2)
        shape.fill()
        guard let colors else { context.restoreGState(); return }
        // The eyes come in from under the avatars' side: only what's inside the capsule shows.
        shape.addClip()
        let white = Palette.color(colors.white)
        if frame.eyesOpacity < 1 {
            context.setAlpha(CGFloat(frame.eyesOpacity))
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        for eye in frame.eyes {
            if eye.whiteOpacity > 0 {
                white.withAlphaComponent(CGFloat(eye.whiteOpacity)).setFill()
                NSBezierPath(ovalIn: NSRect(x: eye.cx - eye.whiteWidth / 2, y: eye.cy - eye.whiteHeight / 2, width: eye.whiteWidth, height: eye.whiteHeight)).fill()
            }
            Palette.color(PresenceCapsule.pupil(colors, open: eye.whiteOpacity)).setFill()
            NSBezierPath(ovalIn: NSRect(x: eye.pupilX - eye.pupilWidth / 2, y: eye.cy - eye.pupilHeight / 2, width: eye.pupilWidth, height: eye.pupilHeight)).fill()
        }
        if frame.eyesOpacity < 1 { context.endTransparencyLayer() }
        context.restoreGState()
    }

    /// An avatar with the 1-point ring in the capsule's colour that parts it from the one before.
    final class Ring: NSView {
        let avatar: AvatarView
        var ring: NSColor = .clear { didSet { needsDisplay = true } }
        var ringed = false { didSet { if ringed != oldValue { needsDisplay = true } } }

        init(avatar: AvatarView) {
            self.avatar = avatar
            super.init(frame: .zero)
            // Sized by the capsule, frame by frame.
            avatar.removeConstraints(avatar.constraints)
            avatar.translatesAutoresizingMaskIntoConstraints = true
            avatar.autoresizingMask = [.width, .height]
            addSubview(avatar)
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            let inset = bounds.width * CGFloat(PresenceCapsule.separator / (PresenceCapsule.avatarSide + 2 * PresenceCapsule.separator))
            avatar.frame = bounds.insetBy(dx: inset, dy: inset)
        }

        override func draw(_ dirtyRect: NSRect) {
            guard ringed else { return }
            ring.setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
    }
}
