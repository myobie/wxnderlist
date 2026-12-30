import Testing
@testable import WxCore

/// fixtures/open_lists.json: the same cases the web's Wx.OpenLists passes.
struct OpenListsTests {
    /// A place, or a folder's.
    enum With: Decodable {
        case one(String), many([String])
        init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            self = try (try? value.decode(String.self)).map(With.one) ?? .many(value.decode([String].self))
        }
        var places: [String] { switch self { case .one(let place): [place]; case .many(let places): places } }
    }

    struct Fixture: Decodable {
        struct Case: Decodable {
            let name: String, open: [String], `do`: String, with: With?, existing: [String]?, then: [String]
        }
        let most: Int
        let cases: [Case]
    }

    @Test func openingAndClosing() throws {
        let fixture = try Fixtures.load("open_lists.json", as: Fixture.self)
        #expect(!fixture.cases.isEmpty)
        #expect(fixture.most == openListsMost)
        for c in fixture.cases {
            var lists = OpenLists(c.open[0], beside: Array(c.open.dropFirst()))
            #expect(lists.open == c.open, "\(c.name)")
            switch c.do {
            case "only": lists.only(try #require(c.with?.places.first))
            case "toggle": lists.toggle(try #require(c.with?.places.first))
            case "beside": lists.beside(try #require(c.with?.places.first))
            case "close": lists.close(try #require(c.with?.places.first))
            case "all": lists.all(try #require(c.with).places)
            case "close_last": lists.closeLast()
            case "keep": let existing = try #require(c.existing); lists.keep { existing.contains($0) }
            default: Issue.record("\(c.name): \(c.do)?")
            }
            #expect(lists.open == c.then, "\(c.name)")
        }
    }

    /// What was open last time can hold a list twice, or more than there's room for.
    @Test func eachOnceAndNoMoreThanFit() {
        #expect(OpenLists("a", beside: ["a", "b", "b", "c"]).open == ["a", "b", "c"])
        #expect(OpenLists(0, beside: Array(0...20)).open == Array(0..<openListsMost))
    }
}

struct OpenListsLayoutTests {
    private let gap = OpenListsLayout.gap, least = OpenListsLayout.listMinimum

    /// Every page, left to right.
    private func pages(_ l: OpenListsLayout) -> [OpenListsLayout.Place] { (l.lists + (l.detail.map { [$0] } ?? [])).sorted { $0.x < $1.x } }

    /// Every width of window with every number of lists, and an open to-do in none or any of them.
    private func every(_ check: (OpenListsLayout) -> Void) {
        for width in stride(from: 472.0, through: 2600, by: 37) {
            for count in 2...openListsMost {
                for detail in [nil] + (0..<count).map(Optional.some) { check(.make(width: width, lists: count, detailAfter: detail)) }
            }
        }
    }

    @Test func noListIsNarrowerThanItMayBe() {
        every { l in
            for list in l.lists { #expect(list.width >= least) }
            if let detail = l.detail, !l.detailCovers { #expect(detail.width >= OpenListsLayout.detail.least && detail.width <= OpenListsLayout.detail.most) }
        }
    }

    @Test func pagesLieSideBySideWithOneGapBetweenAndAnOpenToDoCloseToItsList() {
        every { l in
            guard !l.detailCovers else { return }
            let row = pages(l)
            #expect(row.first?.x == gap)
            for (a, b) in zip(row, row.dropFirst()) { #expect(b.x - a.end == (b == l.detail ? OpenListsLayout.joint : gap)) }
            // They fill the room when they all fit; else the row goes on past it.
            #expect(row.last!.end == l.rowWidth - gap)
            #expect(l.scrolls || l.rowWidth == l.width)
        }
    }

    @Test func theyShareTheRoomWhileTheyFit() {
        #expect(!OpenListsLayout.make(width: 608, lists: 2).scrolls)
        #expect(OpenListsLayout.make(width: 607, lists: 2).scrolls)
        #expect(OpenListsLayout.make(width: 1200, lists: 3).lists.map(\.width) == [378, 378, 380])
    }

    /// Scrolled to any of its stops the row has a list whole at the left edge, and a bit of the next one at the right.
    @Test func everyStopHasAListAtTheLeft() {
        every { l in
            guard l.scrolls else { return #expect(l.stops.allSatisfy { $0 == 0 }) }
            #expect(l.stops.first == 0 && l.stops.last! == l.end)
            #expect(l.stops == l.stops.sorted())
            for (list, stop) in zip(l.lists, l.stops) where stop < l.end {
                #expect(list.x - stop == gap)
                #expect(list.end - stop <= l.width - gap)
            }
            if l.detail == nil, l.stops[1] < l.end, let next = l.lists.first(where: { $0.end > l.width - gap }) {
                #expect(l.width - next.x >= OpenListsLayout.edge)
            }
        }
    }

    @Test func theDetailsAreRightAfterTheirList() {
        let layout = OpenListsLayout.make(width: 1400, lists: 3, detailAfter: 1)
        #expect(layout.detail!.x == layout.lists[1].end + 2)
        #expect(layout.lists[2].x == layout.detail!.end + 16)
    }

    /// From anywhere: the list asked for is whole, with its open to-do, and what's whole already stays put.
    @Test func aListIsBroughtIntoView() {
        every { l in
            for start in l.stops {
                for i in l.lists.indices {
                    let at = l.revealing(i, from: start)
                    #expect(at == 0 || l.stops.contains(at))
                    #expect(l.lists[i].x - at >= gap && l.lists[i].end - at <= l.width - gap)
                    if l.detailAfter == i { #expect(l.detail!.x >= at && l.detail!.end - at <= l.width - gap) }
                    #expect(l.revealing(i, from: at) == at)
                }
            }
        }
    }

    @Test func withNoRoomTheDetailsCoverTheListButItsEdge() {
        let layout = OpenListsLayout.make(width: 472, lists: 2, detailAfter: 1)
        #expect(layout.detailCovers)
        #expect(layout.detail!.x == layout.lists[1].x + OpenListsLayout.edge)
        #expect(layout.detail!.end == layout.lists[1].end)
    }

    // MARK: Scrolling

    /// Five lists, two and a bit at a time.
    private let five = OpenListsLayout.make(width: 800, lists: 5)

    @Test func itAlwaysComesToRestAtAStop() {
        for at in stride(from: -80, through: five.end + 80, by: 13) {
            for speed in stride(from: -4000.0, through: 4000, by: 250) {
                #expect(five.stops.contains(five.resting(from: five.stops[1], at: at, speed: speed)))
            }
        }
    }

    @Test func aSlowPullGoesToTheNearestAndAFlickAtLeastOneOn() {
        let (a, b, c) = (five.stops[0], five.stops[1], five.stops[2])
        #expect(five.resting(from: b, at: b + 40, speed: 0) == b)
        #expect(five.resting(from: b, at: b + (c - b) * 0.6, speed: 0) == c)
        #expect(five.resting(from: b, at: b + 20, speed: 300) == c)
        #expect(five.resting(from: b, at: b - 20, speed: -300) == a)
        #expect(five.resting(from: a, at: 0, speed: 5000) == five.end)
        #expect(five.resting(from: five.end, at: five.end + 30, speed: 900) == five.end)
    }

    @Test func aWheelGoesOneAtATime() {
        #expect(five.step(true, from: 0) == five.stops[1])
        #expect(five.step(false, from: five.stops[2]) == five.stops[1])
        #expect(five.step(true, from: five.end) == five.end)
        #expect(five.step(false, from: 0) == 0)
    }

    @Test func pastTheEndsItGivesLessAndLess() {
        #expect(five.pulled(to: 100) == 100)
        #expect(five.pulled(to: -100) < 0 && five.pulled(to: -100) > -60)
        #expect(five.pulled(to: five.end + 1000) < five.end + 60)
        #expect(five.pulled(to: five.end + 200) > five.pulled(to: five.end + 100))
    }

    /// It never goes past its stop and back, whatever speed it was let go with, and it gets there soon.
    @Test func itSettlesWithoutSwinging() {
        for (from, to) in [(0.0, 300.0), (300, 0), (-40, 0), (120, 120)] {
            for speed in [-6000.0, -300, 0, 300, 6000] {
                let s = Settling(from: from, to: to, speed: speed), way = to - from
                var last = from
                for t in stride(from: 0.0, through: 1, by: 0.01) {
                    let now = s.offset(after: t)
                    #expect(way >= 0 ? now >= last - 0.001 && now <= to + 0.001 : now <= last + 0.001 && now >= to - 0.001)
                    last = now
                }
                #expect(s.rests(after: 0.8))
            }
        }
    }

    @Test func aThinStripOfAnOpenToDoIsntSeen() {
        #expect(OpenListsLayout.seen(out: 0) == 0 && OpenListsLayout.seen(out: 12) == 0)
        #expect(OpenListsLayout.seen(out: 20) < 0.05)
        // Out all the way it's whole, however narrow it may be.
        #expect(OpenListsLayout.seen(out: OpenListsLayout.detail.least) == 1)
    }

    @Test func pagesGlideFromRestToRest() {
        #expect(Glide.share(after: 0) == 0 && Glide.share(after: Glide.duration) == 1)
        #expect(Glide.speed(from: 0, to: 300, after: 0) == 0)
        // Soft at the end: hardly any way is left for the last frame.
        #expect(1 - Glide.share(after: Glide.duration - 1 / 60) < 0.002)
        // The speed is what the places say.
        for t in stride(from: 0.02, through: 0.46, by: 0.04) {
            func at(_ t: Double) -> Double { 300 * Glide.share(after: t) - 500 * Glide.carry(after: t) }
            let measured = (at(t + 0.0001) - at(t - 0.0001)) / 0.0002
            #expect(abs(measured - Glide.speed(from: 0, to: 300, speed: -500, after: t)) < 0.5)
        }
    }

    /// Sent back and forth on the way, an open to-do never comes out further than it's wide, nor goes in past its list's edge.
    @Test func sentBackOnTheWayItNeverSwingsPast() {
        for step in [0.03, 0.08, 0.17, 0.3] {
            var at = 0.0, speed = 0.0
            for turn in 0..<8 {
                let to = turn % 2 == 0 ? 1.0 : 0
                func place(_ t: Double) -> Double { at + (to - at) * Glide.share(after: t) + speed * Glide.carry(after: t) }
                for t in stride(from: 0, through: Glide.duration, by: 0.01) { #expect(place(t) > -0.003 && place(t) < 1.003, "\(step) \(turn) \(t)") }
                (at, speed) = (place(step), Glide.speed(from: at, to: to, speed: speed, after: step))
            }
        }
    }
}
