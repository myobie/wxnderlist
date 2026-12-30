import Testing
@testable import WxCore

struct SideBySideTests {
    private let beside: (String) -> Bool = { $0.hasPrefix("todo") || $0 == "chat" }

    @Test func onlyAnOpenFoldingPhoneWiderThanTallShowsHalves() {
        #expect(SideBySide.shows(width: 951, tall: true))
        // Open, turned the other way; closed; a large iPhone on its side.
        #expect(!SideBySide.shows(width: 669, tall: true))
        #expect(!SideBySide.shows(width: 466, tall: true))
        #expect(!SideBySide.shows(width: 956, tall: false))
    }

    @Test func theHalvesMeetInTheMiddleOfTheWindow() {
        #expect(SideBySide.halves(width: 951, leading: 0, trailing: 0) == (475.5, 475.5))
        // A safe area on one side only: that half has less room inside, and the middle stays.
        let uneven = SideBySide.halves(width: 900, leading: 51, trailing: 0)
        #expect(uneven == (424.5, 475.5))
        #expect(51 + uneven.left == uneven.right)
    }

    @Test func theToDosAreOnTheRight() {
        #expect(SideBySide.split(["list", "todo a", "todo b"], isBeside: beside) == (["list"], ["todo a", "todo b"]))
        #expect(SideBySide.split(["list"], isBeside: beside) == (["list"], []))
        #expect(SideBySide.split(["todo a"], isBeside: beside) == ([], ["todo a"]))
        #expect(SideBySide.split([String](), isBeside: beside) == ([], []))
        // A to-do opened from a message is over the chat: Back returns to it.
        #expect(SideBySide.split(["list", "chat", "todo a"], isBeside: beside) == (["list"], ["chat", "todo a"]))
    }

    @Test func goingSomewhereOnTheLeftClosesTheToDo() {
        let path = ["list", "todo a"]
        #expect(SideBySide.leftWent(to: [], from: path, isBeside: beside) == [])
        #expect(SideBySide.leftWent(to: ["other"], from: path, isBeside: beside) == ["other"])
        // The same place again isn't going anywhere.
        #expect(SideBySide.leftWent(to: ["list"], from: path, isBeside: beside) == path)
    }

    @Test func aLinkedToDoOpensOverTheOneOnTheRight() {
        let path = ["list", "todo a"]
        #expect(SideBySide.rightWent(to: ["todo b"], from: path, isBeside: beside) == ["list", "todo a", "todo b"])
        #expect(SideBySide.rightWent(to: [], from: ["list", "todo a", "todo b"], isBeside: beside) == path)
    }

    /// The iPad's panes: the to-do stays narrow, and in every iPad's window the list has the most room.
    @Test func padPanes() {
        #expect(PadPanes.todo(window: 1376) == 385)  // 13-inch, landscape
        #expect(PadPanes.todo(window: 1032) == 352)  // and portrait
        #expect(PadPanes.todo(window: 2000) == 440)
        for window in [1133.0, 1180, 1210, 1366, 1376] {
            let todo = PadPanes.todo(window: window)
            #expect(window - PadPanes.lists.usual - todo > max(todo, PadPanes.lists.usual), "\(window)")
        }
        for window in [744.0, 820, 834, 1024, 1032] { #expect(window - PadPanes.todo(window: window) > PadPanes.todo(window: window), "\(window)") }
    }
}

struct PadPanesTests {
    @Test func titlesAreLevel() {
        // The open to-do's title: the card's 4, 12, 4 and half a 30 line under the status bar.
        #expect(PadPanes.titleCentre == 35)
        #expect(PadPanes.titleTop + PadPanes.titleRow / 2 == PadPanes.titleCentre)
        // A list's … is as tall as the row, so it doesn't push the name down.
        #expect(PadPanes.titleRow == PhoneDetail.navControl)
    }

    /// All three are side by side where they fit; on a smaller iPad in portrait the lists go over the rest, to-do open or not.
    @Test func listsGoOverTheRestWhereAllThreeDontFit() {
        for window in [1032.0, 1133, 1180, 1376] { #expect(!PadPanes.listsGoOver(window: window), "\(window)") }
        for window in [744.0, 820, 834] { #expect(PadPanes.listsGoOver(window: window), "\(window)") }
    }

    @Test func yourPictureAndNameAreInTheRowsColumns() {
        #expect(PadPanes.avatarInset + PadPanes.avatar / 2 == PadPanes.rowInset + PadPanes.rowIcon / 2)
        #expect(PadPanes.avatarInset + PadPanes.avatar + PadPanes.avatarGap == PadPanes.rowInset + PadPanes.rowIcon + PadPanes.rowIconGap)
    }
}

struct LastPlaceTests {
    func opening(_ saved: String?, inbox: String? = "inbox", lists: Set<String> = ["inbox", "trip"]) -> LastPlace? {
        LastPlace.opening(saved: saved, inbox: inbox, exists: lists.contains)
    }

    @Test func theInboxTheFirstTimeThenTheLastOne() {
        #expect(opening(nil) == .list("inbox"))
        #expect(opening("list:trip") == .list("trip"))
        #expect(opening("smart:today") == .smart(.today))
    }

    @Test func theInboxWhenItsGoneOrUnreadable() {
        #expect(opening("list:deleted") == .list("inbox"))
        #expect(opening("smart:unheard-of") == .list("inbox"))
        #expect(opening("nonsense") == .list("inbox"))
    }

    @Test func aSavedSearchWhileItsThere() {
        #expect(LastPlace.opening(saved: "saved:s", inbox: "inbox", exists: { _ in false }, searchExists: { $0 == "s" }) == .saved("s"))
        #expect(opening("saved:s") == .list("inbox"))
    }

    @Test func nothingBeforeTheListsAreHere() {
        #expect(opening("list:trip", inbox: nil, lists: []) == nil)
        #expect(opening(nil, inbox: nil, lists: []) == nil)
    }

    @Test(arguments: [LastPlace.list("trip"), .smart(.starred), .saved("s")]) func savedAndRead(place: LastPlace) {
        #expect(LastPlace(saved: place.saved) == place)
    }
}

struct SwipeCloseTests {
    @Test func farOrFastEnoughCloses() {
        #expect(PadPanes.swipeCloses(dragged: 200, speed: 0, width: 400))
        #expect(PadPanes.swipeCloses(dragged: 40, speed: 900, width: 400))
    }

    @Test func aLittleOrBackAgainDoesNot() {
        #expect(!PadPanes.swipeCloses(dragged: 60, speed: 0, width: 400))
        #expect(!PadPanes.swipeCloses(dragged: 300, speed: -500, width: 400))
        #expect(!PadPanes.swipeCloses(dragged: 0, speed: 0, width: 400))
    }
}

struct WritingCardTests {
    /// Every iPad's widths, and a window's: in the middle, the card is clear of the lists beside it.
    @Test(arguments: [744.0, 834, 972, 1024, 1133, 1210, 1376]) func clearOfTheLists(window: Double) {
        let lists = PadPanes.listsGoOver(window: window) ? 0 : PadPanes.lists.usual
        let wide = PadPanes.writing(window: window, lists: lists, above: 36)
        #expect(wide >= PadPanes.todo(window: window))
        #expect((window - wide) / 2 >= lists)
    }

    /// On an iPad mini held upright, the ground at its sides is as wide as above it.
    @Test(arguments: [744.0, 756]) func evenOnASmallIPad(window: Double) {
        #expect((window - PadPanes.writing(window: window, lists: 0, above: 36)) / 2 == 36)
    }
}

struct WindowButtonsTests {
    /// As iPadOS gives them: the buttons reach 50 into the line and 42 down.
    @Test func theNameIsUnderThem() {
        let buttons = PadPanes.WindowButtons(width: 50, height: 42)
        #expect(buttons.width == 50)
        #expect(buttons.centre == 11)
        #expect(buttons.below > buttons.centre)
    }

    /// At the screen's top the insets count the status bar twice; the buttons are where they always are.
    @Test func atTheScreensTop() {
        #expect(PadPanes.WindowButtons(width: 50, height: 64) == PadPanes.WindowButtons(width: 50, height: 42))
    }

    /// Full screen, the corner's insets are only its roundness: the name stays on the first line.
    @Test func aRoundCornerIsNotButtons() {
        #expect(PadPanes.WindowButtons(width: 21, height: 21) == PadPanes.WindowButtons())
        #expect(PadPanes.WindowButtons().below == 0)
    }
}
