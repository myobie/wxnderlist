import WxCore
import XCTest
@testable import Wxnderlist

/// The overview's swipes (DeckModel): let go, the dots show where the cards go; the open list and the cards beside it
/// follow when they rest, or before anything else is done. No finger here: the pager is told what it would hear.
@MainActor final class DeckSwipeTests: XCTestCase {
    private var session: Session!
    private var lists: [String] = []
    private var saved: [String: Any?] = [:]
    private static let keys = [Session.keptOpenKey, Session.keptUsedKey, Session.recentKey, Session.lastPlaceKey]

    override func setUp() async throws {
        for key in Self.keys { saved[key] = UserDefaults.standard.object(forKey: key) }
        Session.forgetKept()
        session = try Session(account: Account(server: "http://localhost:9", email: "ann@example.com", token: "none", userID: "ann"), storePath: nil)
        lists = []
        for name in ["Trip", "Groceries", "Films", "Garden"] {
            let list = try await session.engine.createList(title: name)
            lists.append(list.id)
            session.path = [.list(list.id)]
        }
        session.path = [.list(lists[0])]
        session.pullDeck(to: .overview)
        session.followSwipes()
        XCTAssertEqual(session.kept?.open, lists.map { .list($0) })
    }

    override func tearDown() async throws {
        await session.stop()
        session = nil
        for (key, value) in saved { UserDefaults.standard.set(value, forKey: key) }
    }

    private func letGo(to page: Int) { session.deck.pager.willRest(page) }

    /// Everything that says which list is open says this one.
    private func expectOpen(_ n: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(session.deck.going, "still on its way", file: file, line: line)
        XCTAssertEqual(session.path, [.list(lists[n])], "the path", file: file, line: line)
        XCTAssertEqual(session.deck.place, .list(lists[n]), "the card in the middle", file: file, line: line)
        XCTAssertEqual(session.kept?.current, .list(lists[n]), "the lists at hand", file: file, line: line)
        XCTAssertEqual(UserDefaults.standard.string(forKey: Session.lastPlaceKey), LastPlace.list(lists[n]).saved, "the next launch", file: file, line: line)
    }

    func testLettingGoMovesOnlyTheDots() {
        letGo(to: 1)
        XCTAssertEqual(session.deck.going?.place, .list(lists[1]))
        XCTAssertEqual(session.path, [.list(lists[0])])
        XCTAssertEqual(session.deck.place, .list(lists[0]))
        session.deck.arrived(nil)
        expectOpen(1)
    }

    func testSpringingBackGoesNowhere() {
        letGo(to: 0)
        expectOpen(0)
        // Let go to the next, caught, and let go back.
        letGo(to: 1)
        letGo(to: 0)
        expectOpen(0)
    }

    func testASecondSwipeBeforeTheFirstRests() {
        letGo(to: 1)
        // Its finger takes the cards past those made.
        session.deck.arrived(1)
        expectOpen(1)
        letGo(to: 2)
        XCTAssertEqual(session.deck.going?.place, .list(lists[2]))
        session.deck.arrived(nil)
        expectOpen(2)
    }

    func testCardsMadeOnTheWayKeepWhereItsGoing() {
        letGo(to: 2)
        session.deck.arrived(1)
        XCTAssertEqual(session.deck.place, .list(lists[1]))
        XCTAssertEqual(session.deck.going?.place, .list(lists[2]))
        session.deck.arrived(nil)
        expectOpen(2)
    }

    func testWhateverIsDoneNextIsDoneToTheCardYouSee() {
        letGo(to: 1)
        session.pullDeck(to: .list)
        expectOpen(1)
        XCTAssertEqual(session.deck.stage, .list)

        session.pullDeck(to: .overview)
        letGo(to: 2)
        session.newToDoFromDeck()
        expectOpen(2)
        XCTAssertTrue(session.focusAdd)
        session.focusAdd = false

        session.pullDeck(to: .overview)
        letGo(to: 1)
        session.wentToBackground()
        expectOpen(1)

        letGo(to: 2)
        session.moveDeck(to: 3)
        expectOpen(3)
    }

    func testTakingTheCardYouSeeOut() {
        letGo(to: 1)
        session.changeAtHand { $0.close(.list(lists[1])) }
        XCTAssertEqual(session.kept?.open, [lists[0], lists[2], lists[3]].map { .list($0) })
        expectOpen(2)
    }

    func testToAllLists() {
        letGo(to: 4)
        XCTAssertNotNil(session.deck.going)
        XCTAssertNil(session.deck.going?.place)
        XCTAssertFalse(session.deck.onAll)
        session.deck.arrived(nil)
        XCTAssertTrue(session.deck.onAll)
        // The list you came from stays open.
        expectOpen(0)
    }

    func testAListOpenedFromElsewhereStopsIt() {
        letGo(to: 1)
        session.path = [.list(lists[3])]
        expectOpen(3)
        XCTAssertEqual(session.deck.shift, 0)
        XCTAssertEqual(session.deck.pager.contentOffset.x, 3 * session.deck.layout.pitch, accuracy: 0.5)
        session.path = [.list(lists[0])]
        session.pullDeck(to: .overview)
        letGo(to: 1)
        session.path = []
        XCTAssertNil(session.deck.going)
        XCTAssertEqual(session.deck.pager.contentOffset.x, 0)
    }

    func testAListDeletedElsewhereWhileItSlides() async throws {
        letGo(to: 2)
        // One before it goes: it's still the list it was going to.
        try await session.engine.deleteList(lists[1])
        session.deckChanged()
        expectOpen(2)
        XCTAssertEqual(session.deckPages?.list, 1)
        XCTAssertEqual(session.deck.pager.contentOffset.x, session.deck.layout.pitch, accuracy: 0.5)
        // The one it's going to goes: the one in its place.
        letGo(to: 2)
        try await session.engine.deleteList(lists[3])
        session.deckChanged()
        expectOpen(2)
    }

    func testAMenusIconIsDrawnOnce() {
        let icon = UIImage.icon("trash")
        XCTAssertNotNil(icon)
        XCTAssertTrue(icon === UIImage.icon("trash"))
        XCTAssertFalse(icon === UIImage.icon("link"))
        XCTAssertEqual(icon?.renderingMode, .alwaysTemplate)
        XCTAssertEqual(icon?.size, CGSize(width: 24, height: 24))
    }
}
