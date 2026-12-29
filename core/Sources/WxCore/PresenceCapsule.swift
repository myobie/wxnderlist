import Foundation

/// Who has each to-do open, and since when: what a row's presence capsule is drawn from.
/// Kept by the app beside `ListPresence`'s people (the session's state, never a view's):
/// `updated` records each arrival and departure at the time it's seen, `pruned` lets go
/// of what has finished leaving. Times are seconds (any clock, the same one throughout).
/// fixtures/presence-capsule.json's "timeline" cases; `Wx.PresenceTimeline` is the web's.
public struct PresenceTimeline: Equatable, Sendable {
    public struct Viewer: Equatable, Sendable, Codable {
        public let user: String
        public var joined: Double
        public var left: Double?
        public init(user: String, joined: Double, left: Double? = nil) {
            self.user = user; self.joined = joined; self.left = left
        }
    }

    /// One to-do's: its viewers in the order they came (the newest drawn last, on the right),
    /// when the capsule appeared, and when the last one left (it then fades away whole).
    public struct Capsule: Equatable, Sendable, Codable {
        public var viewers: [Viewer]
        public var appeared: Double
        public var vanished: Double?
        public init(viewers: [Viewer], appeared: Double, vanished: Double? = nil) {
            self.viewers = viewers; self.appeared = appeared; self.vanished = vanished
        }
    }

    /// "Already there": people found on opening a list appear as they are, without arriving.
    public static let longAgo = 0.0
    /// How long after opening a list its people count as already there.
    public static let settle = 1.0

    public private(set) var listID: String?
    public private(set) var settleUntil = 0.0
    public private(set) var capsules: [String: Capsule] = [:]

    public init() {}

    /// A list was opened (or none is): call it then, not only when people change. Alone on a
    /// list nothing else tells the timeline, and the first person to come would be taken for
    /// one already there when it opened (no animation). Unchanged if it's the same list.
    public func opened(listID: String?, at now: Double) -> PresenceTimeline {
        listID == self.listID ? self : updated(people: [], listID: listID, at: now)
    }

    /// The people on the open list now (`ListPresence.Person`: who, and what they have open).
    public func updated(people: [(user: String, open: String?)], listID: String?, at now: Double) -> PresenceTimeline {
        var next = self
        if listID != self.listID {
            next = PresenceTimeline()
            next.listID = listID
            next.settleUntil = now + Self.settle
        }
        let settling = now < next.settleUntil
        var open: [String: [String]] = [:]
        var order: [String] = []
        for p in people {
            guard let task = p.open else { continue }
            if open[task] == nil { order.append(task) }
            if open[task]?.contains(p.user) != true { open[task, default: []].append(p.user) }
        }
        for task in next.capsules.keys.sorted() + order.filter({ next.capsules[$0] == nil }) {
            let users = open[task] ?? []
            var capsule = next.capsules[task]
            if capsule == nil || (capsule?.vanished != nil && !users.isEmpty) {
                if users.isEmpty { continue }
                capsule = Capsule(viewers: [], appeared: settling ? Self.longAgo : now)
            }
            guard var c = capsule, c.vanished == nil else { continue }
            for i in c.viewers.indices where c.viewers[i].left == nil && !users.contains(c.viewers[i].user) {
                c.viewers[i].left = now
            }
            for user in users {
                if let i = c.viewers.firstIndex(where: { $0.user == user }) {
                    guard c.viewers[i].left != nil else { continue }
                    c.viewers.remove(at: i)
                }
                c.viewers.append(Viewer(user: user, joined: c.appeared == now || settling ? c.appeared : now))
            }
            if users.isEmpty { c.vanished = now }
            next.capsules[task] = c
        }
        return next
    }

    /// Without what has finished leaving: viewers gone for `PresenceCapsule.leave`, capsules
    /// vanished for `PresenceCapsule.vanish`.
    public func pruned(at now: Double) -> PresenceTimeline {
        var next = self
        for (task, c) in capsules {
            if let v = c.vanished {
                if now - v >= PresenceCapsule.vanish { next.capsules[task] = nil }
                continue
            }
            next.capsules[task]?.viewers = c.viewers.filter { v in v.left.map { now - $0 < PresenceCapsule.leave } ?? true }
        }
        return next
    }

    /// When `pruned` next has something to let go of.
    public var nextPrune: Double? {
        capsules.values.flatMap { c -> [Double] in
            if let v = c.vanished { return [v + PresenceCapsule.vanish] }
            return c.viewers.compactMap { $0.left.map { $0 + PresenceCapsule.leave } }
        }.min()
    }
}

/// The presence capsule on a to-do's row: when someone else has it open, a 22-point
/// capsule in the checkbox's colour with one pair of eyes and the viewers' 16-point
/// avatars (3 points overlapping, a 1-point ring in the capsule's colour between them).
/// Its colours are the theme's (`colors`).
///
/// In (0.5 s): the capsule pops in with just the avatars, then widens for the eyes, which open.
/// Each viewer who arrives while the list is open (the first once the capsule is in, later ones
/// as they pop in on the right) gets a look: the eyes glance at the avatars (0–180 ms), blink
/// (340–400 ms) and look back (435–540 ms). While anyone is viewing, the eyes also look about
/// now and then (`idleLooks`: one short look every 2 to 6 s, the same for a to-do on every
/// device, people already there included). A viewer leaving shrinks and fades as the capsule
/// closes up. Out (0.4 s): the eyes shut, the capsule closes up to the avatars, and those fade
/// and shrink away. With no room for avatars the eyes come and go alone (scale and fade).
/// Reduced motion: fades only, eyes still.
/// Points, y down, from the capsule's top-left. fixtures/presence-capsule.json;
/// assets/js/presence_capsule.js draws the same.
public enum PresenceCapsule {
    public static let height = 22.0
    public static let eyesOnly = 23.0
    public static let avatarX = 22.0
    public static let avatarSide = 16.0
    public static let step = 13.0
    public static let firstAvatar = 18.0
    public static let separator = 1.0
    static let eyeCenters = [7.5, 15.25]
    static let eyeY = 11.0
    static let whiteWidth = 7.0, whiteHeight = 10.5, closedHeight = 1.5
    static let pupilWidth = 3.85, pupilHeight = 6.0, closedWidth = 6.0
    /// Where the pupils look, from the white's centre: the title (left), or the avatars (right).
    static let title = -0.575, glance = 1.175

    /// The eyes alone (no room for avatars): they scale and fade in, opening, and out the same way.
    static let appear = 0.28, appearFade = 0.16, eyesOpenFrom = 0.08, eyesOpen = 0.16, eyesVanish = 0.22
    /// In with avatars: the capsule pops in as wide as they are, then widens by `eyesPart` for the eyes.
    static let popIn = 0.24, popInFade = 0.12, widenFrom = 0.2, widen = 0.24, eyesShowFrom = 0.24, eyesShow = 0.1
    static let inEyesOpenFrom = 0.32, inEyesOpen = 0.18
    /// When the capsule is in (the first arrival's look starts then).
    public static let inDone = 0.5
    /// Out with avatars: the eyes shut, the capsule closes up to the avatars, they fade and shrink.
    static let shut = 0.12, closeUpFrom = 0.08, closeUp = 0.16, eyesHideFrom = 0.14, eyesHide = 0.08, fadeFrom = 0.22, fadeOut = 0.18
    /// How long the last viewer's leaving takes the capsule (in every case).
    public static let vanish = 0.4
    /// How much narrower the capsule is without its eyes (just the avatars, 3 points around them).
    static let eyesPart = 19.0
    static let join = 0.26, pop = 0.3, popFade = 0.12
    public static let leave = 0.24
    static let leaveFade = 0.18, reducedFade = 0.15
    static let glanceEnd = 0.18, closeFrom = 0.34, closed = 0.4, openFrom = 0.435, glanceDone = 0.54
    /// A plain glance holds a little longer before looking back; a double blink's second blink.
    static let glanceBack = 0.7, glanceBackDone = 0.88, secondBlink = 0.28
    /// Idle looks: one per 4-second slot of the clock, starting 0 to 2 s into it.
    public static let slot = 4.0
    static let spread = 2.0

    /// Its colours, every one a theme variable: the capsule is the empty checkbox's
    /// (`fill.base`, also the ring between avatars). The eyes are light with dark pupils in
    /// every theme: the whites `bg.raised` and the pupils `fg.primary` on a light set, the
    /// other way round on a dark one. Shut, an eye is a line in `fg.primary`, which stands
    /// out from the capsule in both (`pupil(_:open:)`).
    public struct Colors: Equatable, Sendable {
        public let capsule, white, pupil, line: String
    }

    public static func colors(_ c: ColorSet.Colors) -> Colors {
        Colors(capsule: c.fillBase, white: c.dark ? c.fgPrimary : c.bgRaised, pupil: c.dark ? c.bgRaised : c.fgPrimary, line: c.fgPrimary)
    }

    /// The pupil's colour as the eye opens (`Eye.whiteOpacity`): the line's when shut, the pupil's when open.
    public static func pupil(_ colors: Colors, open: Double) -> String {
        colors.pupil == colors.line ? colors.pupil : ColorSystem.M.mix(colors.line, colors.pupil, open)
    }

    public struct Eye: Equatable, Sendable {
        public var cx, cy, whiteWidth, whiteHeight, whiteOpacity, pupilX, pupilWidth, pupilHeight: Double
    }

    public struct Avatar: Equatable, Sendable {
        public var user: String
        /// Its left edge from the capsule's (its top is 3 down).
        public var x, scale, opacity: Double
    }

    public struct Frame: Equatable, Sendable {
        public var width, scale, opacity: Double
        /// The eyes' own opacity (they show as the capsule widens for them, and go as it closes up).
        public var eyesOpacity: Double
        public var eyes: [Eye]
        public var avatars: [Avatar]
    }

    /// The capsule's width with k avatars (0: the eyes alone).
    public static func width(avatars k: Int) -> Double {
        k <= 0 ? eyesOnly : eyesOnly + firstAvatar + step * Double(k - 1)
    }

    /// How many of n avatars fit in `room` points: n down to 0 (the eyes alone); -1 when not even those do.
    public static func avatarsFitting(_ n: Int, room: Double) -> Int {
        for k in stride(from: n, through: 0, by: -1) where width(avatars: k) <= room { return k }
        return -1
    }

    /// RowMeta's steps for a row with `viewers` people here: a step with presence in full
    /// becomes one per avatar count, all of them first, one fewer each time; its icon form
    /// is the eyes alone (0). Rows draw the first that fits.
    public static func steps(_ steps: [[RowIndicator: RowMeta.Form]], viewers: Int) -> [(forms: [RowIndicator: RowMeta.Form], avatars: Int)] {
        steps.flatMap { forms -> [(forms: [RowIndicator: RowMeta.Form], avatars: Int)] in
            switch forms[.here] {
            case .full?: stride(from: max(viewers, 1), through: 1, by: -1).map { (forms, $0) }
            default: [(forms, 0)]
            }
        }
    }

    /// What the hover and screen readers say.
    public static func label(names: [String]) -> String {
        guard let last = names.last else { return "" }
        if names.count == 1 { return "\(last) has it open" }
        return names.dropLast().joined(separator: ", ") + " and \(last) have it open"
    }

    static func stays(_ c: PresenceTimeline.Capsule, _ v: PresenceTimeline.Viewer) -> Bool {
        v.left == nil || v.left == c.vanished
    }

    /// When nothing in it moves any more but the idle looks: drawers redraw until then.
    public static func settlesAt(_ c: PresenceTimeline.Capsule, reducedMotion reduced: Bool) -> Double {
        var at = c.appeared + (reduced ? reducedFade : inDone)
        if let v = c.vanished { at = max(at, v + (reduced ? reducedFade : vanish)) }
        for v in c.viewers {
            if v.joined > c.appeared { at = max(at, v.joined + (reduced ? reducedFade : glanceDone)) }
            if !stays(c, v), let left = v.left { at = max(at, left + (reduced ? reducedFade : leave)) }
        }
        if !reduced, let last = arrivals(c).last { at = max(at, last + glanceDone) }
        return at
    }

    /// When each arrival's look starts: the first viewer's once the capsule is in (it arrived
    /// while the list was open), each later viewer's as they join. In order. None for people
    /// already there.
    static func arrivals(_ c: PresenceTimeline.Capsule) -> [Double] {
        var starts = c.appeared > PresenceTimeline.longAgo ? [c.appeared + inDone] : []
        starts += c.viewers.map(\.joined).filter { $0 > c.appeared }
        return starts.sorted()
    }

    public enum Kind: String, Sendable, CaseIterable {
        /// An arrival's look, or an idle glance with a blink: glance, blink, look back.
        case arrival, glanceBlink
        /// A glance at the avatars and back; one blink; two.
        case glance, blink, doubleBlink

        var duration: Double {
            switch self {
            case .arrival, .glanceBlink: glanceDone
            case .glance: glanceBackDone
            case .blink: glanceDone - closeFrom
            case .doubleBlink: secondBlink + glanceDone - closeFrom
            }
        }
    }

    public struct Look: Equatable, Sendable {
        public var start: Double
        public var kind: Kind
        public var end: Double { start + kind.duration }
    }

    /// The to-do's seed for its idle looks (FNV-1a of its id's UTF-8): rows differ, and every
    /// device shows a to-do's the same.
    public static func seed(_ id: String) -> UInt32 {
        var h: UInt32 = 2_166_136_261
        for b in id.utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        return h
    }

    /// Slot k's number for this seed (a 32-bit mix; assets/js/presence_capsule.js has the same).
    static func hash(_ seed: UInt32, _ k: Int) -> UInt32 {
        var x = seed ^ (UInt32(truncatingIfNeeded: k) &* 0x9E37_79B9)
        x ^= x >> 16
        x = x &* 0x7FEB_352D
        x ^= x >> 15
        x = x &* 0x846C_A68B
        x ^= x >> 16
        return x
    }

    /// The idle looks starting from `a` to `b`: in slot k, one starts 0 to 2 s in, its kind from
    /// the same number (glance 45%, glance and blink 20%, blink 30%, double blink 5%). None before
    /// the capsule is in, during an arrival's look, or once it's leaving.
    public static func idleLooks(_ c: PresenceTimeline.Capsule, seed: UInt32, from a: Double, to b: Double) -> [Look] {
        let arrived = arrivals(c)
        var looks: [Look] = []
        for k in Int((a / slot).rounded(.down))...Int((b / slot).rounded(.down)) {
            let h = hash(seed, k)
            let start = Double(k) * slot + Double(h % 2001) / 1000
            guard start >= a, start <= b, start >= c.appeared + inDone else { continue }
            if let v = c.vanished, start >= v { continue }
            if arrived.contains(where: { $0 <= start && start < $0 + glanceDone }) { continue }
            let r = (h >> 12) % 20
            looks.append(Look(start: start, kind: r < 9 ? .glance : r < 13 ? .glanceBlink : r < 19 ? .blink : .doubleBlink))
        }
        return looks
    }

    /// The looks that may still show at `now`: every arrival's and the idle ones of the last second.
    static func looks(_ c: PresenceTimeline.Capsule, at now: Double, seed: UInt32?) -> [Look] {
        var looks = arrivals(c).map { Look(start: $0, kind: .arrival) }
        if let seed { looks += idleLooks(c, seed: seed, from: now - glanceBackDone, to: now) }
        return looks.sorted { $0.start < $1.start }
    }

    /// Until when it moves, if it moves at `now` (nil: it's still). Drawers draw frames until then.
    public static func movesUntil(_ c: PresenceTimeline.Capsule, at now: Double, reducedMotion reduced: Bool, seed: UInt32?) -> Double? {
        var until: Double? = nil
        let settles = settlesAt(c, reducedMotion: reduced)
        if now < settles { until = settles }
        if !reduced, let seed {
            for look in idleLooks(c, seed: seed, from: now - glanceBackDone, to: now) where now < look.end {
                until = max(until ?? look.end, look.end)
            }
        }
        return until
    }

    /// When it next starts to move after `now` (nil: not until someone comes or goes). Drawers
    /// sleep until then.
    public static func nextMove(_ c: PresenceTimeline.Capsule, after now: Double, reducedMotion reduced: Bool, seed: UInt32?) -> Double? {
        if now < settlesAt(c, reducedMotion: reduced) { return now }
        guard !reduced, let seed, c.vanished == nil else { return nil }
        return idleLooks(c, seed: seed, from: now, to: now + 2 * slot).first { $0.start > now }?.start
    }

    /// The eyes: openness (0 shut, 1 open) and where the pupils look. The latest look started
    /// leads the gaze, from wherever an earlier one had it; a blink still under way finishes.
    static func eyes(_ c: PresenceTimeline.Capsule, at now: Double, reduced: Bool, withAvatars: Bool, seed: UInt32?) -> (open: Double, gaze: Double) {
        if reduced { return (1, title) }
        var open = withAvatars ? easeOut(clamp((now - c.appeared - inEyesOpenFrom) / inEyesOpen))
                               : easeOut(clamp((now - c.appeared - eyesOpenFrom) / eyesOpen))
        if withAvatars, let v = c.vanished { open = min(open, 1 - easeInOut(clamp((now - v) / shut))) }
        let all = looks(c, at: now, seed: seed)
        for look in all where look.start <= now { open = min(open, lookOpen(look.kind, now - look.start)) }
        return (open, gaze(all, at: now))
    }

    /// Where the pupils are at `now`: the latest look started, from where the earlier ones had them then.
    static func gaze(_ looks: [Look], at now: Double) -> Double {
        guard let last = looks.last(where: { $0.start <= now }) else { return title }
        return lookGaze(last.kind, now - last.start, from: gaze(looks.filter { $0.start < last.start }, at: last.start))
    }

    static func lookGaze(_ kind: Kind, _ s: Double, from: Double) -> Double {
        switch kind {
        case .arrival, .glanceBlink: return look(s, from: from).gaze
        case .blink, .doubleBlink: return from
        case .glance:
            if s < glanceEnd { return mix(from, glance, easeInOut(s / glanceEnd)) }
            if s < glanceBack { return glance }
            if s < glanceBackDone { return mix(glance, title, easeInOut((s - glanceBack) / (glanceBackDone - glanceBack))) }
            return title
        }
    }

    static func lookOpen(_ kind: Kind, _ s: Double) -> Double {
        switch kind {
        case .arrival, .glanceBlink: look(s, from: title).open
        case .glance: 1
        case .blink: blink(s)
        case .doubleBlink: min(blink(s), blink(s - secondBlink))
        }
    }

    /// One blink, `s` seconds in: the look's shutting and opening.
    static func blink(_ s: Double) -> Double {
        s < 0 || s >= glanceDone - closeFrom ? 1 : look(s + closeFrom, from: title).open
    }

    /// One look, `s` seconds in, starting with the pupils at `from`: glance, blink, look back.
    static func look(_ s: Double, from: Double) -> (open: Double, gaze: Double) {
        if s < glanceEnd { return (1, mix(from, glance, easeInOut(s / glanceEnd))) }
        if s < closeFrom { return (1, glance) }
        if s < closed { return (1 - easeIn((s - closeFrom) / (closed - closeFrom)), glance) }
        if s < openFrom { return (0, glance) }
        if s < glanceDone {
            let p = (s - openFrom) / (glanceDone - openFrom)
            return (easeOut(p), mix(glance, title, easeInOut(p)))
        }
        return (1, title)
    }

    /// The capsule `now`: its width, and its scale and opacity about its centre; the two
    /// eyes; each avatar drawn (scale and opacity about its own centre). At most `maxAvatars`
    /// of those staying (the first ones); the rest give way. `seed` (`seed(_:)` of the to-do's
    /// id) turns the idle looks on; nil leaves them off (the apps' checks, which need a still screen).
    public static func frame(_ c: PresenceTimeline.Capsule, at now: Double, reducedMotion reduced: Bool, maxAvatars: Int = .max, seed: UInt32? = nil) -> Frame {
        var shown = 0
        var avatars: [Avatar] = []
        var x = avatarX, total = 0.0
        for v in c.viewers {
            let staying = stays(c, v)
            if staying && shown >= maxAvatars { continue }
            if staying { shown += 1 }
            let withCapsule = v.joined <= c.appeared
            var weight = withCapsule || reduced ? 1 : easeOut(clamp((now - v.joined) / join))
            var scale = 1.0
            var opacity = withCapsule ? 1 : clamp((now - v.joined) / (reduced ? reducedFade : popFade))
            if !withCapsule && !reduced { scale = 0.4 + 0.6 * easeOutBack(clamp((now - v.joined) / pop)) }
            if !staying, let left = v.left {
                let gone = now - left
                if gone >= (reduced ? reducedFade : leave) { continue }
                weight = min(weight, reduced ? 0 : 1 - easeInOut(clamp(gone / leave)))
                let fade = clamp(gone / (reduced ? reducedFade : leaveFade))
                opacity = min(opacity, 1 - fade)
                if !reduced { scale = min(scale, 1 - 0.5 * easeIn(fade)) }
            }
            avatars.append(Avatar(user: v.user, x: x, scale: scale, opacity: opacity))
            x += step * weight
            total += weight
        }
        let withAvatars = !reduced && shown > 0
        // How much of the eyes' part is open: all of it, but while the capsule comes in and goes.
        var eyesWeight = 1.0, eyesOpacity = 1.0
        var scale: Double, opacity: Double
        if reduced {
            scale = 1
            opacity = clamp((now - c.appeared) / reducedFade)
            if let v = c.vanished { opacity = min(opacity, 1 - clamp((now - v) / reducedFade)) }
        } else if withAvatars {
            let t = now - c.appeared
            scale = 0.6 + 0.4 * easeOutBack(clamp(t / popIn))
            opacity = clamp(t / popInFade)
            eyesWeight = easeInOut(clamp((t - widenFrom) / widen))
            eyesOpacity = clamp((t - eyesShowFrom) / eyesShow)
            if let v = c.vanished {
                let o = now - v
                eyesWeight = min(eyesWeight, 1 - easeInOut(clamp((o - closeUpFrom) / closeUp)))
                eyesOpacity = min(eyesOpacity, 1 - clamp((o - eyesHideFrom) / eyesHide))
                let q = clamp((o - fadeFrom) / fadeOut)
                scale = min(scale, 1 - 0.4 * easeIn(q))
                opacity = min(opacity, 1 - q)
            }
        } else {
            scale = 0.6 + 0.4 * easeOutBack(clamp((now - c.appeared) / appear))
            opacity = clamp((now - c.appeared) / appearFade)
            if let v = c.vanished {
                let q = clamp((now - v) / eyesVanish)
                scale = min(scale, 1 - 0.4 * easeIn(q))
                opacity = min(opacity, 1 - q)
            }
        }
        let shift = eyesPart * (1 - eyesWeight)
        let width = eyesOnly + firstAvatar * min(total, 1) + step * max(total - 1, 0) - shift
        for i in avatars.indices { avatars[i].x -= shift }
        let (open, gaze) = eyes(c, at: now, reduced: reduced, withAvatars: withAvatars, seed: reduced ? nil : seed)
        let eyes = eyeCenters.map { centre in
            let cx = centre - shift
            return Eye(cx: cx, cy: eyeY, whiteWidth: whiteWidth, whiteHeight: mix(closedHeight, whiteHeight, open),
                       whiteOpacity: smoothstep(0, 0.3, open), pupilX: cx + gaze * open,
                       pupilWidth: mix(closedWidth, pupilWidth, open), pupilHeight: mix(closedHeight, pupilHeight, open))
        }
        return Frame(width: width, scale: scale, opacity: opacity, eyesOpacity: eyesOpacity, eyes: eyes, avatars: avatars)
    }

    static func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
    static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    static func easeOut(_ t: Double) -> Double { 1 - pow(1 - t, 3) }
    static func easeIn(_ t: Double) -> Double { t * t * t }
    static func easeInOut(_ t: Double) -> Double { t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
    /// A small overshoot: the avatars' spring.
    static func easeOutBack(_ t: Double) -> Double { 1 + 2.2 * pow(t - 1, 3) + 1.2 * pow(t - 1, 2) }
    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = clamp((x - a) / (b - a))
        return t * t * (3 - 2 * t)
    }
}
