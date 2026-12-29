import SwiftUI
import WxCore

/// Someone else has the to-do open: the row's presence capsule (WxCore's PresenceCapsule),
/// drawn from the session's PresenceTimeline and the time. It redraws every frame only while it
/// moves (PresenceCapsule.movesUntil); between looks it waits for the next (nextMove) and draws
/// nothing. Off screen or in the background, SwiftUI runs neither.
struct PresenceCapsuleView: View {
    @CurrentSession var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let capsule: PresenceTimeline.Capsule
    /// How many avatars there's room for (PresenceCapsule.steps).
    var maxAvatars = Int.max
    /// The to-do's id: seeds its idle looks.
    var taskID: String? = nil

    static var now: Double { Date().timeIntervalSince1970 }

    /// Whether the eyes look about between arrivals: not while a check needs the screen still
    /// (WX_NO_ANIMATIONS), unless it asks for them (WX_CAPSULE_IDLE).
    static let idleLooks = ProcessInfo.processInfo.environment["WX_CAPSULE_IDLE"] != nil || !Automation.noAnimations

    var body: some View {
        // Still for the checks (WX_NO_ANIMATIONS: they wait for the screen to stop changing).
        let reduced = reduceMotion || Automation.noAnimations
        let seed = reduced || !Self.idleLooks ? nil : taskID.map(PresenceCapsule.seed)
        let swatch = session.swatch
        let colors = PresenceCapsule.colors(swatch.colors)
        // Drawn again each time it starts or stops moving; frames only while it moves.
        TimelineView(Moves(capsule: capsule, reduced: reduced, seed: seed)) { _ in
            let moving = PresenceCapsule.movesUntil(capsule, at: Self.now, reducedMotion: reduced, seed: seed) != nil
            TimelineView(.animation(paused: !moving)) { context in
                let f = PresenceCapsule.frame(capsule, at: max(context.date.timeIntervalSince1970, Self.now), reducedMotion: reduced, maxAvatars: maxAvatars, seed: seed)
                ZStack(alignment: .topLeading) {
                    Canvas { gc, _ in Self.draw(in: &gc, frame: f, colors: colors) }
                        .frame(width: f.width, height: PresenceCapsule.height)
                    ForEach(Array(f.avatars.enumerated()), id: \.element.user) { i, a in
                        AvatarView(userID: a.user, size: PresenceCapsule.avatarSide)
                            .padding(PresenceCapsule.separator)
                            // The ring that parts it from the one before, in the capsule's colour.
                            .background(Circle().fill(i == 0 ? .clear : Color(css: colors.capsule)))
                            .scaleEffect(a.scale)
                            .opacity(a.opacity)
                            .offset(x: a.x - PresenceCapsule.separator, y: (PresenceCapsule.height - PresenceCapsule.avatarSide) / 2 - PresenceCapsule.separator)
                    }
                }
                .frame(width: f.width, height: PresenceCapsule.height, alignment: .topLeading)
                .scaleEffect(f.scale)
                .opacity(f.opacity)
            }
        }
    }

    /// When it starts and stops moving: the outer timeline's dates.
    struct Moves: TimelineSchedule {
        let capsule: PresenceTimeline.Capsule
        let reduced: Bool
        let seed: UInt32?

        func entries(from start: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
            let (capsule, reduced, seed) = (capsule, reduced, seed)
            return AnySequence(sequence(first: start) { date in
                let t = date.timeIntervalSince1970
                if let end = PresenceCapsule.movesUntil(capsule, at: t, reducedMotion: reduced, seed: seed) { return Date(timeIntervalSince1970: max(end, t + 0.001)) }
                return PresenceCapsule.nextMove(capsule, after: t, reducedMotion: reduced, seed: seed).map { Date(timeIntervalSince1970: max($0, t + 0.001)) }
            })
        }
    }

    static func draw(in gc: inout GraphicsContext, frame f: PresenceCapsule.Frame, colors: PresenceCapsule.Colors) {
        let h = PresenceCapsule.height
        let shape = Path(roundedRect: CGRect(x: 0, y: 0, width: f.width, height: h), cornerRadius: h / 2)
        gc.fill(shape, with: .color(Color(css: colors.capsule)))
        // The eyes come in from under the avatars' side: only what's inside the capsule shows.
        gc.clip(to: shape)
        // The eyes as one layer, faded together.
        gc.opacity = f.eyesOpacity
        gc.drawLayer { gc in
            for eye in f.eyes {
                if eye.whiteOpacity > 0 {
                    gc.fill(Path(ellipseIn: CGRect(x: eye.cx - eye.whiteWidth / 2, y: eye.cy - eye.whiteHeight / 2, width: eye.whiteWidth, height: eye.whiteHeight)),
                            with: .color(Color(css: colors.white).opacity(eye.whiteOpacity)))
                }
                gc.fill(Path(ellipseIn: CGRect(x: eye.pupilX - eye.pupilWidth / 2, y: eye.cy - eye.pupilHeight / 2, width: eye.pupilWidth, height: eye.pupilHeight)),
                        with: .color(Color(css: PresenceCapsule.pupil(colors, open: eye.whiteOpacity))))
            }
        }
    }
}
