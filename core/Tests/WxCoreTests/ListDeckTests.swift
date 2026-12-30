import Testing
@testable import WxCore

struct KeptListsTests {
    private func kept(_ open: String...) -> KeptLists<String> { KeptLists(open: open, used: [])! }

    @Test func openingAddsAfterTheCurrentOneOrGoesToIt() {
        var lists = kept("a", "b", "c")
        lists.open("x")
        #expect(lists.open == ["a", "x", "b", "c"])
        #expect(lists.current == "x")
        lists.open("c")
        #expect(lists.open == ["a", "x", "b", "c"])
        #expect(lists.used == ["c", "x", "a", "b"])
    }

    @Test func aTapInAllListsAddsLastAndStaysWhereYouAre() {
        var lists = kept("a", "b")
        lists.toggle("x")
        #expect(lists.open == ["a", "b", "x"])
        #expect(lists.current == "a")
        lists.toggle("b")
        #expect(lists.open == ["a", "x"])
        lists.toggle("a")
        #expect(lists.current == "x")
        lists.toggle("x")
        #expect(lists.open == ["x"], "the last one stays")
    }

    @Test func closingTheCurrentOneGoesToTheOneInItsPlace() {
        var lists = kept("a", "b", "c")
        lists.open("b")
        lists.close("b")
        #expect(lists.current == "c")
        lists.close("c")
        #expect(lists.current == "a")
        #expect(lists.open == ["a"])
    }

    @Test func whenFullTheOneNotUsedForLongestMakesWay() {
        var lists = KeptLists(0)
        for n in 1..<openListsMost { lists.open(n) }
        lists.open(0)
        lists.open(99)
        #expect(lists.open.count == openListsMost)
        #expect(!lists.open.contains(1))
        #expect(lists.open.prefix(2) == [0, 99])
        lists.toggle(100)
        #expect(lists.open.count == openListsMost && lists.open.last == 100 && !lists.open.contains(2))
        #expect(lists.current == 99)
    }

    @Test func theOnesThatAreGoneDropOut() {
        var lists = kept("a", "b", "c")
        lists.open("b")
        #expect(lists.keeping { $0 != "b" }?.current == "c")
        #expect(lists.keeping { $0 == "a" }?.open == ["a"])
        #expect(lists.keeping { _ in false } == nil)
        #expect(lists.keeping { _ in true } == lists)
    }

    @Test func keptAcrossLaunches() {
        #expect(KeptLists<String>(open: [], used: ["a"]) == nil)
        let lists = KeptLists(open: ["a", "b", "b", "c"], used: ["c", "gone", "c"])
        #expect(lists?.open == ["a", "b", "c"])
        #expect(lists?.used == ["c", "a", "b"])
    }
}

struct ListDeckTests {
    private let deck = ListDeck(width: 402, height: 874, safeTop: 62, searchHeight: 143)

    @Test func atRestTheListIsTheScreen() {
        #expect(deck.card(offset: 0, depth: 0) == .init(scale: 1, x: 0, top: 0, cut: 0, radius: 0))
        // The others are past its edges.
        #expect(deck.card(offset: 1, depth: 0).x >= 402)
        #expect(deck.search(depth: 0).opacity == 0)
    }

    @Test func theOverview() {
        let card = deck.card(offset: 0, depth: 1)
        #expect(card.x == 28 && card.radius == 26)
        #expect(abs(card.scale * 402 - 346) < 0.001)
        #expect(card.top == 62 + 8 + 143 + 12)
        #expect(abs(deck.card(offset: 1, depth: 1).x - (28 + 346 + 12)) < 0.001)
        #expect(deck.search(depth: 1) == .init(x: 28, width: 346, height: 143, opacity: 1, scale: 1))
        #expect(ListDeck.dots(depth: 1) == 1 && ListDeck.dots(depth: 0) == 0 && ListDeck.dots(depth: 2) == 0)
    }

    /// Whatever the phone, and on its side, a card runs off the bottom of the screen.
    @Test func cardsRunOffTheBottom() {
        for (w, h, top) in [(320.0, 568.0, 20.0), (375, 667, 20), (402, 874, 62), (440, 956, 62), (874, 402, 0)] {
            let deck = ListDeck(width: w, height: h, safeTop: top, searchHeight: 143)
            let card = deck.card(offset: 0, depth: 1)
            #expect(card.y + h * card.scale > h)
        }
    }

    @Test func searchFillsDownToTheCard() {
        #expect(deck.card(offset: 0, depth: 2).top == 874 - 84)
        #expect(deck.card(offset: 0, depth: 2).scale == deck.cardScale)
        let search = deck.search(depth: 2)
        #expect(deck.searchTop + search.height + 12 == 874 - 84)
    }

    /// It widens with the second pull, and stays in the middle.
    @Test(arguments: [(0.5, 28.0), (1, 28), (1.5, 18), (2, 8), (2.2, 8)]) func searchWidens(depth: Double, side: Double) {
        let search = deck.search(depth: depth)
        #expect(search.x == side && search.x + search.width + side == 402)
    }

    /// What's under the finger stays under it, from the list to the overview and from there to search.
    @Test func theCardFollowsTheFinger() {
        for y in [80.0, 300, 600] {
            for drag in stride(from: 0.0, through: 60, by: 10) {
                let card = deck.card(offset: 0, depth: deck.depth(from: 0, drag: drag, at: y))
                #expect(abs(card.y + y * card.scale - (y + drag)) < 0.001)
            }
        }
        let card = deck.card(offset: 0, depth: deck.depth(from: 1, drag: 100, at: 300))
        #expect(abs(card.top - deck.overviewTop - 100) < 0.001)
    }

    @Test func theFirstPullStopsAtTheOverview() {
        let far = deck.depth(from: 0, drag: 700, at: 100)
        #expect(far > 1 && far < 1.2)
        #expect(deck.depth(from: 1, drag: 300, at: 100) > 1.5)
        #expect(deck.depth(from: 0, drag: -50, at: 100) == 0)
        // From search all the way back up in one drag.
        #expect(deck.depth(from: 2, drag: -2000, at: 100) == 0)
        // Taken hold of on the way: it's where it was.
        for start in [0.3, 0.8, 1.4, 1.9] { #expect(abs(deck.depth(from: start, drag: 0, at: 200) - start) < 0.0001) }
    }

    @Test func lettingGo() {
        func go(_ from: ListDeck.Stage, _ drag: Double, _ speed: Double = 0, depth: Double = 1) -> ListDeck.Stage {
            ListDeck.letGo(from: from, drag: drag, speed: speed, depth: depth)
        }
        #expect(go(.list, 89) == .list && go(.list, 90) == .overview)
        #expect(go(.list, 30, 800) == .overview)
        #expect(go(.list, 150, -800) == .list, "a flick back")
        #expect(go(.overview, 69) == .overview && go(.overview, 70) == .search && go(.overview, 20, 800) == .search)
        #expect(go(.overview, -69) == .overview && go(.overview, -70) == .list && go(.overview, -20, -800) == .list)
        #expect(go(.search, -80, depth: 1.8) == .overview && go(.search, -700, depth: 0.2) == .list)
        #expect(go(.search, 50, depth: 2) == .search)
        #expect(ListDeck.Stage.search.back == .overview && ListDeck.Stage.list.back == .list)
    }

    @Test func aFingerThatTakesTheCardsPastThoseMadeMovesTheMiddle() {
        // At rest on the next card, and a little give: the ones made are enough.
        for shift in [0, 0.5, 1, 1.01, -1, -1.01] { #expect(ListDeck.onward(shift: shift, reach: 1) == nil) }
        #expect(ListDeck.onward(shift: 1.05, reach: 1) == 1)
        #expect(ListDeck.onward(shift: -1.4, reach: 1) == -1)
        #expect(ListDeck.onward(shift: 1.7, reach: 1) == 2)
        #expect(ListDeck.onward(shift: 1.7, reach: 2) == nil)
        // From there enough are made again.
        for shift in stride(from: 1.03, through: 4, by: 0.09) {
            let on = ListDeck.onward(shift: shift, reach: 1)!
            #expect(ListDeck.onward(shift: shift - Double(on), reach: 1) == nil)
        }
    }

    @Test func aSwipeEndsOnTheCardItWentTo() {
        let lists = ["a", "b", "c"]
        let move = DeckMove(to: 1, of: lists)
        #expect(move.place == "b" && move.page(in: lists) == 1)
        // The lists change on the way.
        #expect(move.page(in: ["b", "c"]) == 0)
        #expect(move.page(in: ["a", "x", "b", "c"]) == 2)
        // It's gone: the one in its place, or the last.
        #expect(move.page(in: ["a", "c"]) == 1)
        #expect(move.page(in: ["a"]) == 0)
        // All lists is after the last, however many there are.
        let all = DeckMove(to: 3, of: lists)
        #expect(all.place == nil && all.page(in: lists) == 3 && all.page(in: ["a"]) == 1)
    }
}
