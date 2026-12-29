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
        #expect(deck.search(depth: 1) == .init(height: 143, opacity: 1, scale: 1))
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

    @Test func swipingSideways() {
        let card = deck.cardWidth + 12
        #expect(deck.shift(from: 0, drag: -card / 2, before: true, after: true) == 0.5)
        #expect(deck.shift(from: 0, drag: -card / 2, before: true, after: false) < 0.2)
        #expect(deck.shift(from: 0, drag: 3 * card, before: true, after: true) == -1, "one at a time")
        #expect(ListDeck.swiped(shift: 0.29, speed: 0, before: true, after: true) == 0)
        #expect(ListDeck.swiped(shift: 0.3, speed: 0, before: true, after: true) == 1)
        #expect(ListDeck.swiped(shift: 0.05, speed: -900, before: true, after: true) == 1)
        #expect(ListDeck.swiped(shift: 0.6, speed: 900, before: true, after: true) == 0, "a flick back")
        #expect(ListDeck.swiped(shift: -0.4, speed: 0, before: true, after: true) == -1)
        #expect(ListDeck.swiped(shift: -0.4, speed: 0, before: false, after: true) == 0)
    }

    @Test func theSpringRestsWhereItsGoingHoweverItsStepped() {
        var fine = DeckSpring(0, speed: 4, target: 1), coarse = fine
        for _ in 0..<60 { fine.step(1 / 240.0) }
        for _ in 0..<15 { coarse.step(1 / 60.0) }
        #expect(abs(fine.value - coarse.value) < 0.0001)
        // Carries on at the speed it was let go with.
        var start = DeckSpring(0, speed: 4, target: 1)
        start.step(0.001)
        #expect(abs(start.value - 0.004) < 0.001)
        for _ in 0..<60 { coarse.step(1 / 60.0) }
        #expect(coarse.rests && coarse.value == 1)
    }
}
