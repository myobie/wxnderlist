import XCTest
@testable import WxCore

/// fixtures/presence-capsule.json: the timeline kept as people come and go, and the capsule
/// drawn from it (the web's Wx.PresenceTimeline and presence_capsule.js pass the same cases).
final class PresenceCapsuleTests: XCTestCase {
    struct Person: Decodable { let user: String; let open: String? }
    struct Step: Decodable {
        let t: Double
        let list: String?
        let people: [Person]?
        let prune: Bool?
        let capsules: [String: PresenceTimeline.Capsule]
        let next_prune: Double?
    }
    struct TimelineCase: Decodable { let name: String; let steps: [Step] }
    struct Eye: Decodable { let cx, cy, whiteWidth, whiteHeight, whiteOpacity, pupilX, pupilWidth, pupilHeight: Double }
    struct Avatar: Decodable { let user: String; let x, scale, opacity: Double }
    struct Frame: Decodable { let width, scale, opacity, eyesOpacity: Double; let eyes: [Eye]; let avatars: [Avatar] }
    struct Sample: Decodable { let capsule: String; let t: Double; let reduced: Bool; let max: Int?; let seed: UInt32?; let frame: Frame }
    struct Seed: Decodable { let id: String; let seed: UInt32 }
    struct Hash: Decodable { let seed: UInt32; let k: Int; let hash: UInt32 }
    struct Look: Decodable { let start: Double; let kind: String }
    struct Idle: Decodable { let capsule: String; let seed: UInt32; let from, to: Double; let looks: [Look] }
    struct Move: Decodable { let capsule: String; let t: Double; let reduced: Bool; let seed: UInt32?; let moves_until, next_move: Double? }
    struct Settle: Decodable { let capsule: String; let reduced: Bool; let at: Double }
    struct Fit: Decodable { let n: Int; let room: Double; let avatars: Int }
    struct Label: Decodable { let names: [String]; let label: String }
    struct Geometry: Decodable { let height, eyes_only, avatar_x, avatar_side, step, first_avatar, separator: Double }
    struct Fixture: Decodable {
        let geometry: Geometry
        let timeline: [TimelineCase]
        let capsules: [String: PresenceTimeline.Capsule]
        let frames: [Sample]
        let settles: [Settle]
        let fit: [Fit]
        let labels: [Label]
        let seeds: [Seed]
        let hashes: [Hash]
        let idle: [Idle]
        let moves: [Move]
    }

    func fixture() throws -> Fixture { try Fixtures.load("presence-capsule.json", as: Fixture.self) }

    func testTheGeometryIsTheDesigns() throws {
        let g = try fixture().geometry
        XCTAssertEqual(PresenceCapsule.height, g.height)
        XCTAssertEqual(PresenceCapsule.eyesOnly, g.eyes_only)
        XCTAssertEqual(PresenceCapsule.avatarX, g.avatar_x)
        XCTAssertEqual(PresenceCapsule.avatarSide, g.avatar_side)
        XCTAssertEqual(PresenceCapsule.step, g.step)
        XCTAssertEqual(PresenceCapsule.firstAvatar, g.first_avatar)
        XCTAssertEqual(PresenceCapsule.separator, g.separator)
        XCTAssertEqual(PresenceCapsule.width(avatars: 1), 41)  // the design's first frame
        XCTAssertEqual(PresenceCapsule.width(avatars: 2), 54)  // and its second
    }

    func testTheTimeline() throws {
        for c in try fixture().timeline {
            var timeline = PresenceTimeline()
            for step in c.steps {
                if step.prune == true {
                    timeline = timeline.pruned(at: step.t)
                } else {
                    timeline = timeline.updated(people: (step.people ?? []).map { ($0.user, $0.open) }, listID: step.list, at: step.t)
                }
                XCTAssertEqual(timeline.capsules, step.capsules, "\(c.name) at \(step.t)")
                XCTAssertEqual(timeline.nextPrune, step.next_prune, "\(c.name) at \(step.t): next prune")
            }
        }
    }

    func testTheFrames() throws {
        let f = try fixture()
        for s in f.frames {
            let got = PresenceCapsule.frame(f.capsules[s.capsule]!, at: s.t, reducedMotion: s.reduced, maxAvatars: s.max ?? .max, seed: s.seed)
            let what = "\(s.capsule) at \(s.t)\(s.reduced ? ", reduced" : "")\(s.seed == nil ? "" : ", seeded")"
            for (a, b, name) in [(got.width, s.frame.width, "width"), (got.scale, s.frame.scale, "scale"), (got.opacity, s.frame.opacity, "opacity"),
                                 (got.eyesOpacity, s.frame.eyesOpacity, "eyesOpacity")] {
                XCTAssertEqual(a, b, accuracy: 0.0001, "\(what): \(name)")
            }
            XCTAssertEqual(got.eyes.count, s.frame.eyes.count, what)
            for (g, w) in zip(got.eyes, s.frame.eyes) {
                for (a, b, name) in [(g.cx, w.cx, "cx"), (g.cy, w.cy, "cy"), (g.whiteWidth, w.whiteWidth, "whiteWidth"), (g.whiteHeight, w.whiteHeight, "whiteHeight"),
                                     (g.whiteOpacity, w.whiteOpacity, "whiteOpacity"), (g.pupilX, w.pupilX, "pupilX"), (g.pupilWidth, w.pupilWidth, "pupilWidth"), (g.pupilHeight, w.pupilHeight, "pupilHeight")] {
                    XCTAssertEqual(a, b, accuracy: 0.0001, "\(what): eye \(name)")
                }
            }
            XCTAssertEqual(got.avatars.map(\.user), s.frame.avatars.map(\.user), what)
            for (g, w) in zip(got.avatars, s.frame.avatars) {
                for (a, b, name) in [(g.x, w.x, "x"), (g.scale, w.scale, "scale"), (g.opacity, w.opacity, "opacity")] {
                    XCTAssertEqual(a, b, accuracy: 0.0001, "\(what): \(g.user)'s \(name)")
                }
            }
        }
        for s in f.settles {
            XCTAssertEqual(PresenceCapsule.settlesAt(f.capsules[s.capsule]!, reducedMotion: s.reduced), s.at, accuracy: 0.000001, "\(s.capsule) settles")
        }
    }

    /// The design's four frames: reading looks at the title, the glance at the avatars, the blink is two lines.
    func testTheDesignsFrames() throws {
        let c = try fixture().capsules["second"]!
        let reading = PresenceCapsule.frame(c, at: 104, reducedMotion: false)
        XCTAssertEqual(reading.eyes[0].pupilX, 6.925, accuracy: 0.0001)
        XCTAssertEqual(reading.width, 41)
        let glance = PresenceCapsule.frame(c, at: 105.18, reducedMotion: false)
        XCTAssertEqual(glance.eyes[0].pupilX, 8.675, accuracy: 0.0001)
        XCTAssertEqual(glance.eyes[1].pupilX, 16.425, accuracy: 0.0001)
        let blink = PresenceCapsule.frame(c, at: 105.4, reducedMotion: false)
        XCTAssertEqual(blink.eyes[0].pupilWidth, 6)
        XCTAssertEqual(blink.eyes[0].pupilHeight, 1.5)
        XCTAssertEqual(blink.eyes[0].whiteOpacity, 0)
        let back = PresenceCapsule.frame(c, at: 105.54, reducedMotion: false)
        XCTAssertEqual(back.eyes[0].pupilX, 6.925, accuracy: 0.0001)
        XCTAssertEqual(back.width, 54)
        XCTAssertEqual(back.avatars.map(\.x), [22, 35])
    }

    /// One viewer arriving gets the same look once the capsule is in (design feedback, Dec 22);
    /// people already there when the list opened get none, and Reduce Motion only fades.
    func testOneViewerGetsALook() throws {
        let f = try fixture()
        let one = f.capsules["arriving"]!
        func eye(_ t: Double, reduced: Bool = false) -> PresenceCapsule.Eye { PresenceCapsule.frame(one, at: t, reducedMotion: reduced).eyes[0] }
        XCTAssertEqual(eye(100.5).pupilX, 6.925, accuracy: 0.0001)     // in, reading
        XCTAssertEqual(eye(100.68).pupilX, 8.675, accuracy: 0.0001)    // glanced at the avatar
        XCTAssertEqual(eye(100.92).whiteOpacity, 0)                    // shut
        XCTAssertEqual(eye(100.92).pupilHeight, 1.5)
        XCTAssertEqual(eye(101.04).pupilX, 6.925, accuracy: 0.0001)    // back to reading
        XCTAssertEqual(eye(101.04).whiteHeight, 10.5)
        XCTAssertEqual(PresenceCapsule.settlesAt(one, reducedMotion: false), 101.04, accuracy: 0.000001)
        XCTAssertEqual(eye(100.68, reduced: true).pupilX, 6.925, accuracy: 0.0001)
        XCTAssertEqual(PresenceCapsule.settlesAt(one, reducedMotion: true), 100.15, accuracy: 0.000001)

        let already = f.capsules["already"]!
        for t in [50, 50.2, 50.46] {
            XCTAssertEqual(PresenceCapsule.frame(already, at: t, reducedMotion: false).eyes[0].pupilX, 6.925, accuracy: 0.0001, "already there at \(t)")
        }
        XCTAssertEqual(PresenceCapsule.settlesAt(already, reducedMotion: false), 0.5, accuracy: 0.000001)
    }

    /// In (design feedback, Dec 29): the capsule pops in as wide as the avatar (a 22-point circle),
    /// then widens for the eyes, which show and open; in by 0.5 s. Out: the eyes shut, it closes
    /// up to the avatar, which fades and shrinks; gone by 0.4 s. With no room for avatars the eyes
    /// come and go alone, as before.
    func testInAndOut() throws {
        let f = try fixture()
        let one = f.capsules["arriving"]!, going = f.capsules["vanishing"]!
        func at(_ c: PresenceTimeline.Capsule, _ t: Double, max: Int = .max) -> PresenceCapsule.Frame { PresenceCapsule.frame(c, at: t, reducedMotion: false, maxAvatars: max) }
        XCTAssertEqual(at(one, 100.1).width, 22)
        XCTAssertEqual(at(one, 100.1).avatars[0].x, 3)
        XCTAssertEqual(at(one, 100.1).eyesOpacity, 0)
        XCTAssertGreaterThan(at(one, 100.1).opacity, 0.5)
        XCTAssertEqual(at(one, 100.5).width, 41)
        XCTAssertEqual(at(one, 100.5).avatars[0].x, 22)
        XCTAssertEqual(at(one, 100.5).eyesOpacity, 1)
        XCTAssertEqual(at(one, 100.5).eyes[0].whiteHeight, 10.5)
        XCTAssertEqual(at(one, 100.1, max: 0).width, 23)                // the eyes alone: as before
        XCTAssertEqual(at(one, 100.28, max: 0).eyes[0].whiteHeight, 10.5)

        XCTAssertEqual(PresenceCapsule.vanish, 0.4)
        XCTAssertEqual(at(going, 110.12).eyes[0].whiteOpacity, 0)        // shut
        XCTAssertEqual(at(going, 110.12).opacity, 1)
        XCTAssertEqual(at(going, 110.24).width, 22)                      // closed up to the avatar
        XCTAssertEqual(at(going, 110.24).eyesOpacity, 0)
        XCTAssertEqual(at(going, 110.4).opacity, 0)
        XCTAssertLessThan(at(going, 110.3).scale, 1)
    }

    /// The to-do's seed and each slot's number are the web's (seeds, hashes).
    func testSeedsAndHashes() throws {
        let f = try fixture()
        for c in f.seeds { XCTAssertEqual(PresenceCapsule.seed(c.id), c.seed, c.id) }
        for c in f.hashes { XCTAssertEqual(PresenceCapsule.hash(c.seed, c.k), c.hash, "\(c.seed) \(c.k)") }
    }

    /// Idle looks (design feedback, Dec 29): the fixture's, and when it moves and next starts to.
    func testIdleLooksAndWhenItMoves() throws {
        let f = try fixture()
        for c in f.idle {
            let got = PresenceCapsule.idleLooks(f.capsules[c.capsule]!, seed: c.seed, from: c.from, to: c.to)
            XCTAssertEqual(got.map(\.kind.rawValue), c.looks.map(\.kind), c.capsule)
            XCTAssertEqual(got.count, c.looks.count, c.capsule)
            for (g, w) in zip(got, c.looks) { XCTAssertEqual(g.start, w.start, accuracy: 0.000001, c.capsule) }
        }
        for m in f.moves {
            let c = f.capsules[m.capsule]!
            let what = "\(m.capsule) at \(m.t)"
            let until = PresenceCapsule.movesUntil(c, at: m.t, reducedMotion: m.reduced, seed: m.seed)
            let next = PresenceCapsule.nextMove(c, after: m.t, reducedMotion: m.reduced, seed: m.seed)
            XCTAssertEqual(until == nil, m.moves_until == nil, what)
            if let a = until, let b = m.moves_until { XCTAssertEqual(a, b, accuracy: 0.000001, what) }
            XCTAssertEqual(next == nil, m.next_move == nil, what)
            if let a = next, let b = m.next_move { XCTAssertEqual(a, b, accuracy: 0.000001, what) }
        }
    }

    /// Over a day of slots: a look every 2 to 6 s, every kind, each over before the next starts,
    /// the width never changes, and the eyes are back where they rest between looks.
    func testIdleLooksAreCalm() throws {
        let c = try fixture().capsules["already"]!
        let seed = PresenceCapsule.seed("01a29e4b-8394-7587-862a-0be8d758650f")
        let looks = PresenceCapsule.idleLooks(c, seed: seed, from: 1_000_000, to: 1_086_400)
        XCTAssertGreaterThan(looks.count, 21_000)
        for (a, b) in zip(looks, looks.dropFirst()) {
            XCTAssertGreaterThanOrEqual(b.start - a.start, 2)
            XCTAssertLessThanOrEqual(b.start - a.start, 6)
            XCTAssertLessThan(a.end, b.start)
        }
        let kinds = Dictionary(grouping: looks, by: \.kind).mapValues(\.count)
        XCTAssertEqual(Set(kinds.keys), [.glance, .glanceBlink, .blink, .doubleBlink])
        XCTAssertLessThan(kinds[.doubleBlink]!, kinds[.blink]!)
        for look in looks.prefix(50) {
            let rest = PresenceCapsule.frame(c, at: look.end + 0.01, reducedMotion: false, seed: seed)
            XCTAssertEqual(rest.eyes[0].pupilX, 6.925, accuracy: 0.0001)
            XCTAssertEqual(rest.eyes[0].whiteHeight, 10.5)
            for s in stride(from: 0.0, to: look.kind == .glance ? 0.88 : 0.54, by: 0.02) {
                XCTAssertEqual(PresenceCapsule.frame(c, at: look.start + s, reducedMotion: false, seed: seed).width, 54)
            }
            XCTAssertEqual(PresenceCapsule.frame(c, at: look.start + 0.15, reducedMotion: true, seed: seed).eyes[0].pupilX, 6.925, accuracy: 0.0001)
        }
    }

    /// Someone joining during an idle look: the pupils go on from where they are (no jump), and no
    /// idle look starts during an arrival's.
    func testAnArrivalDuringAnIdleLook() throws {
        let f = try fixture()
        let c = f.capsules["joiningMidLook"]!
        let seed = PresenceCapsule.seed("01a29e4b-8394-7587-862a-0be8d758650f")
        let joined = c.viewers[1].joined
        var last: Double?
        // Up to its blink (which is quick by design).
        for t in stride(from: joined - 0.1, to: joined + 0.34, by: 0.004) {
            let x = PresenceCapsule.frame(c, at: t, reducedMotion: false, seed: seed).eyes[0].pupilX
            if let last { XCTAssertLessThan(abs(x - last), 0.2, "a jump at \(t)") }
            last = x
        }
        XCTAssertFalse(PresenceCapsule.idleLooks(c, seed: seed, from: joined, to: joined + 0.54).contains { $0.start >= joined })
    }

    /// Every colour is a theme variable, and in all eight themes, light and dark, the eyes read as
    /// eyes: light whites, dark pupils (4.5:1 between them), whites apart from the capsule, and a
    /// shut eye's line standing out from the capsule (3:1, WCAG's for what isn't text).
    func testTheColoursAreTheThemesInEveryTheme() {
        XCTAssertEqual(Theme.all.count, 8)
        for theme in Theme.all {
            for dark in [false, true] {
                let c = theme.set(dark: dark).colors
                let p = PresenceCapsule.colors(c)
                let what = "\(theme.name) \(dark ? "dark" : "light")"
                let variables = [c.fillBase, c.bgRaised, c.fgPrimary]
                for colour in [p.capsule, p.white, p.pupil, p.line] { XCTAssertTrue(variables.contains(colour), what) }
                XCTAssertEqual(p.capsule, c.fillBase, "\(what): the checkbox's colour")
                let contrast = ColorSystem.M.contrast
                XCTAssertGreaterThan(ColorSystem.M.lum(p.white, threshold: 0.04045), ColorSystem.M.lum(p.pupil, threshold: 0.04045), "\(what): light whites, dark pupils")
                XCTAssertGreaterThanOrEqual(contrast(p.white, p.pupil), 4.5, "\(what): pupils on whites")
                XCTAssertGreaterThanOrEqual(contrast(p.line, p.capsule), 3, "\(what): a shut eye on the capsule")
                XCTAssertGreaterThanOrEqual(contrast(p.white, p.capsule), 1.1, "\(what): whites on the capsule")
                XCTAssertEqual(PresenceCapsule.pupil(p, open: 1), p.pupil)
                XCTAssertEqual(PresenceCapsule.pupil(p, open: 0).uppercased(), p.line.uppercased())
            }
        }
    }

    func testFitAndLabels() throws {
        let f = try fixture()
        for c in f.fit { XCTAssertEqual(PresenceCapsule.avatarsFitting(c.n, room: c.room), c.avatars, "\(c.n) in \(c.room)") }
        for c in f.labels { XCTAssertEqual(PresenceCapsule.label(names: c.names), c.label) }
    }

    /// Presence in full becomes one step per avatar count (all of them first); its icon is the eyes alone.
    func testStepsCollapseTheAvatarsBeforeTheEyes() {
        let steps = RowMeta.steps([.here, .comments], unreadComments: false)
        let expanded = PresenceCapsule.steps(steps, viewers: 3)
        XCTAssertEqual(expanded.map(\.avatars), [3, 2, 1, 0, 0, 0, 0])
        XCTAssertEqual(expanded.map { $0.forms[.here] }, [.full, .full, .full, .icon, .icon, .hidden, .hidden])
        XCTAssertEqual(PresenceCapsule.steps(RowMeta.steps([.comments], unreadComments: false), viewers: 0).map(\.avatars), [0, 0, 0])
    }

    /// Someone opening a to-do a while after you opened the list arrives (animated), even when
    /// nobody was there before them; told only when people change, they'd be taken as already there.
    func testTheFirstToComeArrivesWhenTheListWasOpenedAlone() {
        let ann = [(user: "ann", open: Optional("milk"))]
        let told = PresenceTimeline().opened(listID: "trip", at: 100).updated(people: ann, listID: "trip", at: 106)
        XCTAssertEqual(told.capsules["milk"]?.appeared, 106)
        XCTAssertGreaterThan(PresenceCapsule.settlesAt(told.capsules["milk"]!, reducedMotion: false), 106)
        let untold = PresenceTimeline().updated(people: ann, listID: "trip", at: 106)
        XCTAssertEqual(untold.capsules["milk"]?.appeared, PresenceTimeline.longAgo)
        // Opening the same list again changes nothing.
        XCTAssertEqual(told.opened(listID: "trip", at: 107), told)
    }
}
