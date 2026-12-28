import Testing
@testable import WxCore

/// fixtures/open_lists.json: the same cases the web's Wx.OpenLists passes.
struct OpenListsTests {
    struct Fixture: Decodable {
        struct Case: Decodable {
            let name: String, open: [String], `do`: String, with: String?, existing: [String]?, then: [String]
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
            case "only": lists.only(try #require(c.with))
            case "toggle": lists.toggle(try #require(c.with))
            case "close": lists.close(try #require(c.with))
            case "close_last": lists.closeLast()
            case "keep": let existing = try #require(c.existing); lists.keep { existing.contains($0) }
            default: Issue.record("\(c.name): \(c.do)?")
            }
            #expect(lists.open == c.then, "\(c.name)")
        }
    }

    /// What was open last time can hold a list twice, or more than there's room for.
    @Test func eachOnceAndNoMoreThanFit() {
        #expect(OpenLists("a", beside: ["a", "b", "b", "c", "d"]).open == ["a", "b", "c"])
    }
}

struct OpenListsLayoutTests {
    /// Every page that shows, left to right.
    private func pages(_ l: OpenListsLayout) -> [OpenListsLayout.Place] { (l.lists.filter(\.shown) + (l.detail.map { [$0] } ?? [])).sorted { $0.x < $1.x } }

    @Test func pagesFillTheRoomWithOneGapBetween() {
        for width in stride(from: 472.0, through: 2400, by: 37) {
            for count in 2...openListsMost {
                for detail in [nil] + (0..<count).map(Optional.some) {
                    let layout = OpenListsLayout.make(width: width, lists: count, active: detail ?? 0, detailAfter: detail)
                    guard !layout.detailCovers else { continue }
                    let row = pages(layout)
                    #expect(row.first?.x == 16)
                    #expect(row.last?.end == width - 16)
                    for (a, b) in zip(row, row.dropFirst()) { #expect(b.x - a.end == 16) }
                    for list in layout.lists where list.shown { #expect(list.width >= OpenListsLayout.listMinimum) }
                    for hidden in layout.lists where !hidden.shown { #expect(hidden.end <= 0 || hidden.x >= width) }
                }
            }
        }
    }

    @Test func theDetailsAreRightAfterTheirList() {
        let layout = OpenListsLayout.make(width: 1400, lists: 3, active: 0, detailAfter: 1)
        #expect(layout.detail!.x == layout.lists[1].end + 16)
        #expect(layout.lists[2].x == layout.detail!.end + 16)
    }

    @Test func twoFitInTheNarrowestWindow() {
        #expect(OpenListsLayout.make(width: 472, lists: 2, active: 0).lists.map(\.shown) == [true, true])
    }

    @Test func theOneInUseStaysAndTheFurthestGoes() {
        func shown(_ active: Int, detail: Int? = nil, width: Double = 500) -> [Bool] {
            OpenListsLayout.make(width: width, lists: 3, active: active, detailAfter: detail).lists.map(\.shown)
        }
        #expect(shown(0) == [true, true, false])
        #expect(shown(1) == [true, true, false])
        #expect(shown(2) == [false, true, true])
        #expect(shown(0, detail: 2, width: 800) == [false, true, true])
        #expect(shown(0, detail: 1, width: 600) == [false, true, false])
    }

    @Test func withNoRoomTheDetailsCoverTheListButItsEdge() {
        let layout = OpenListsLayout.make(width: 472, lists: 2, active: 1, detailAfter: 1)
        #expect(layout.detailCovers)
        #expect(layout.lists.map(\.shown) == [false, true])
        #expect(layout.detail!.x == layout.lists[1].x + OpenListsLayout.edge)
        #expect(layout.detail!.end == layout.lists[1].end)
    }
}
