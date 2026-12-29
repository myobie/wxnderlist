import XCTest

/// The iPad's three panes. Run on an iPad: WX_SIMULATOR="Wx Test iPad" bin/ios-touch PadTests
/// (bin/full-run does); on an iPhone they're skipped.
final class PadTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor private func picture(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    /// Landscape: the lists, the list, and the open to-do, which is gone when it's closed (its row again),
    /// with no Back; the add field over the rows; ⌘K from anywhere. Then portrait.
    @MainActor func testThreePanes() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "an iPad's panes")
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        let demo = ProcessInfo.processInfo.environment["WX_TOUCH_EMAIL"]
        app.launchEnvironment = [
            "WX_SERVER_URL": TouchTests.server,
            "WX_SIGN_IN_EMAIL": demo ?? "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ACTIONS": demo == nil ? "new-list:Trip; add-to:Trip=Book the flat; add-to:Trip=Pack; wait:800; route:list:Trip; wait:800" : "wait:800; route:list:🏡 Home; wait:800",
        ]
        let (first, second) = demo == nil ? ("Pack", "Book the flat") : ("Repaint the hallway", "Fix the kitchen tap")
        app.launch()
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        XCTAssert(any("automation-done").waitForExistence(timeout: 60), "the launch didn't finish:\n\(app.debugDescription)")
        let add = any("addField"), comment = any("comment-text")
        func row(_ title: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch }
        XCTAssert(add.waitForExistence(timeout: 10) && row(first).waitForExistence(timeout: 10), "\(app.debugDescription)")
        XCTAssertFalse(comment.exists, "a to-do is open")
        picture("pad-list")
        XCTAssertLessThan(add.frame.maxY, row(first).frame.minY, "the add field isn't above the rows")
        let alone = any("addCapsule").frame.width

        row(first).tap()
        XCTAssert(comment.waitForExistence(timeout: 10), "its pane didn't open:\n\(app.debugDescription)")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Back'")).firstMatch.exists, "a Back button in the to-do's pane")
        sleep(1)
        picture("pad-todo")
        let window = app.windows.firstMatch.frame, beside = any("addCapsule").frame.width
        XCTAssertGreaterThan(beside, window.width * 0.38, "the list hasn't the most room")
        XCTAssertGreaterThan(alone, beside + 300, "with none open the list doesn't take the room")
        XCTAssertGreaterThan(comment.frame.minX, window.width * 0.7, "the to-do isn't at the right")
        // The lists' buttons, the list's name and … and the to-do's title are level.
        let boxes = app.buttons.matching(NSPredicate(format: "label == 'Complete'")).allElementsBoundByIndex
        let titleBox = try XCTUnwrap(boxes.max { $0.frame.midX < $1.frame.midX }).frame
        for (name, frame) in [("the list's name", any("listTitleField").frame), ("the list's …", any("list-menu").frame), ("Hide Lists", app.buttons["Hide Lists"].frame)] {
            XCTAssertEqual(frame.midY, titleBox.midY, accuracy: 1.5, "\(name) isn't level with the to-do's title")
        }
        // Hidden, the lists come back from the button beside the list's name.
        app.buttons["Hide Lists"].tap()
        let show = app.buttons["Show Lists"]
        XCTAssert(show.waitForExistence(timeout: 5), "nothing shows the lists again")
        show.tap()
        XCTAssert(app.buttons["Hide Lists"].waitForExistence(timeout: 5) && show.waitForNonExistence(timeout: 5), "the lists didn't come back")
        if demo != nil {
            // Its comments start below what shows; the newest is in the bubble over the field.
            XCTAssert(app.staticTexts.matching(NSPredicate(format: "label CONTAINS \"Coffee's on me\"")).firstMatch.isHittable, "the newest comment's bubble isn't there")
        }

        // Another row: its to-do instead. The open one's row again: closed.
        row(second).tap()
        XCTAssert(comment.waitForExistence(timeout: 5))
        row(second).tap()
        XCTAssert(comment.waitForNonExistence(timeout: 5), "tapping its row again didn't close it")
        // The empty space below the rows: closed too, and nothing being added.
        row(second).tap()
        XCTAssert(comment.waitForExistence(timeout: 5))
        let rows = [row(first).frame, row(second).frame]
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: rows[0].midX, dy: rows.map(\.maxY).max()! + 40)).tap()
        XCTAssert(comment.waitForNonExistence(timeout: 5), "a tap below the rows didn't close it")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "a tap below the rows started adding a to-do too")
        app.typeKey("k", modifierFlags: .command)
        let commands = app.navigationBars["Commands"].firstMatch
        XCTAssert(commands.waitForExistence(timeout: 5), "no commands on ⌘K:\n\(app.debugDescription)")
        sleep(1)
        picture("pad-commands")
        commands.buttons["Done"].tap()
        XCTAssert(commands.waitForNonExistence(timeout: 5), "Done didn't close the commands:\n\(app.debugDescription)")

        // Adding, at the top.
        if demo == nil {
            add.tap()
            add.typeText("Buy adapters\n")
            XCTAssert(row("Buy adapters").waitForExistence(timeout: 10), "not added:\n\(app.debugDescription)")
            XCTAssert(app.keyboards.firstMatch.exists, "adding one closed the keyboard")
            // While typing, the first tap on a row only closes the keyboard.
            row(first).tap()
            XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "a tap didn't close the keyboard")
            XCTAssertFalse(comment.exists, "the tap that closed the keyboard opened a to-do too")
        }

        // Portrait.
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        picture("pad-portrait-list")
        if !row(first).isHittable { picture("pad-portrait-covered") }
        row(first).tap()
        XCTAssert(comment.waitForExistence(timeout: 10), "its pane didn't open in portrait:\n\(app.debugDescription)")
        sleep(1)
        picture("pad-portrait-todo")
        XCTAssertGreaterThan(any("addCapsule").frame.width, comment.frame.width, "in portrait the list hasn't the most room")

        // The lists go over the rest on a small iPad, and make way for the list picked from them.
        guard demo == nil, app.frame.width < 1000 else { return }
        app.buttons["Show Lists"].firstMatch.tap()
        let hide = app.buttons["Hide Lists"].firstMatch
        XCTAssert(hide.waitForExistence(timeout: 5), "the lists didn't show:\n\(app.debugDescription)")
        app.staticTexts["Inbox"].firstMatch.tap()
        XCTAssert(hide.waitForNonExistence(timeout: 5), "the lists stayed over the picked list")
        XCTAssert(comment.waitForNonExistence(timeout: 5), "the other list's to-do stayed open")
    }

    /// Writing in the open to-do (a comment, its title, its page): it's in the middle of the window until Done, or
    /// a tap beside it. The newest comment shows over the comment field. A swipe to the right closes the to-do, a short one doesn't.
    @MainActor func testWritingInTheOpenTodo() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "an iPad's panes")
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": TouchTests.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ACTIONS": "new-list:Trip; add-to:Trip=Pack; wait:800; route:list:Trip; wait:800",
        ]
        app.launch()
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        XCTAssert(any("automation-done").waitForExistence(timeout: 60), "the launch didn't finish:\n\(app.debugDescription)")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Pack'")).firstMatch
        let field = any("comment-field"), comment = any("comment-text"), done = any("keyboard-done"), beside = app.buttons["Stop writing"].firstMatch
        XCTAssert(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssert(comment.waitForExistence(timeout: 10), "its pane didn't open:\n\(app.debugDescription)")
        sleep(1)
        let window = app.windows.firstMatch.frame, place = comment.frame
        XCTAssertGreaterThan(place.minX, window.width * 0.6, "the to-do isn't at the right")
        func inPlace() -> Bool { abs(comment.frame.minX - place.minX) < 2 }

        // A comment: the field in the middle, on the keyboard. Done: back, and nothing sent.
        comment.tap()
        XCTAssert(done.waitForExistence(timeout: 5), "no Done over the keyboard:\n\(app.debugDescription)")
        sleep(1)
        XCTAssertEqual(field.frame.midX, window.midX, accuracy: 2, "not in the middle of the window")
        XCTAssertGreaterThan(comment.frame.width, place.width + 100, "no wider")
        done.tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Done didn't close the keyboard")
        sleep(1)
        XCTAssertEqual(comment.frame.minX, place.minX, accuracy: 2, "Done didn't put the to-do back beside its list")

        // Sent: shown whole in the bubble over the field.
        comment.tap()
        XCTAssert(done.waitForExistence(timeout: 5))
        comment.typeText("Two bags at most")
        any("comment-send").tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "sending didn't close the keyboard")
        let bubble = app.buttons.matching(NSPredicate(format: "label == '1 comments. Newest: Two bags at most'")).firstMatch
        XCTAssert(bubble.waitForExistence(timeout: 5), "the comment isn't over the field:\n\(app.debugDescription)")

        // The title, left with a tap beside the to-do.
        any("detail-title").tap()
        XCTAssert(done.waitForExistence(timeout: 5), "no Done writing the title:\n\(app.debugDescription)")
        XCTAssert(beside.waitForExistence(timeout: 5))
        beside.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.3)).tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "a tap beside it didn't stop the writing")
        sleep(1)
        XCTAssert(inPlace(), "a tap beside it didn't put the to-do back")

        // The page: what a line can become is in the keyboard's row too.
        any("page-text").tap()
        XCTAssert(any("page-format").waitForExistence(timeout: 5) && any("page-attach").exists && done.isHittable, "the page's choices aren't over the keyboard:\n\(app.debugDescription)")
        any("bar:Subtask").tap()
        app.typeText("Passport")
        done.tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssert(row.label.contains("0 of 1") || app.images["0 of 1 subtasks done"].waitForExistence(timeout: 5)
            || app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '0 of 1 subtask'")).firstMatch.exists, "the subtask wasn't made:\n\(app.debugDescription)")
        sleep(1)

        // Swiped a little: still there. Swiped away: closed.
        let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: place.minX + 40, dy: window.height * 0.6))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 50, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        XCTAssert(comment.exists && inPlace(), "a short swipe didn't put it back")
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: place.width * 0.7, dy: 0)), withVelocity: .default, thenHoldForDuration: 0)
        XCTAssert(comment.waitForNonExistence(timeout: 5), "a swipe to the right didn't close it")
    }

    /// Never only the lists: a new account opens on its Inbox, the next launch on the list last open,
    /// and the Inbox again once that list is gone.
    @MainActor func testOpensOnAList() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "an iPad's panes")
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        let account = ["WX_SERVER_URL": TouchTests.server, "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com"]
        func title(_ name: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'list-title' AND label == %@", name)).firstMatch
        }
        app.launchEnvironment = account
        app.launch()
        XCTAssert(title("Inbox").waitForExistence(timeout: 60), "not on the Inbox:\n\(app.debugDescription)")

        app.terminate()
        app.launchEnvironment = account.merging(["WX_ACTIONS": "new-list:Trip; wait:800; route:list:Trip; wait:800"]) { $1 }
        app.launch()
        let trip = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'listTitleField' AND value == 'Trip'")).firstMatch
        XCTAssert(trip.waitForExistence(timeout: 60), "Trip didn't open:\n\(app.debugDescription)")

        app.terminate()
        app.launchEnvironment = account
        app.launch()
        XCTAssert(trip.waitForExistence(timeout: 30), "didn't open on the last list:\n\(app.debugDescription)")

        app.descendants(matching: .any).matching(identifier: "list-menu").firstMatch.tap()
        app.buttons["Delete List…"].firstMatch.tap()
        app.alerts.buttons["Delete"].firstMatch.tap()
        XCTAssert(title("Inbox").waitForExistence(timeout: 10), "not on the Inbox once the list is gone:\n\(app.debugDescription)")
    }

    /// A saved search is in the lists beside its rows; its field is under its name, with the offers below it, and Save keeps a change.
    @MainActor func testChangingASavedSearch() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "an iPad's panes")
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": TouchTests.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com", "WX_SIGN_IN_NAME": "Ann Avery",
            "WX_ACTIONS": "new-list:Garden; add-to:Garden=Water the roses #plants; add-to:Garden=Prune the hedge #plants; add-to:Garden=Fix the gate; star:Prune the hedge #plants; "
                + "route:query:#plants; wait:300; query-save:Plants; wait:1000",
        ]
        app.launch()
        func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        XCTAssert(any("automation-done").waitForExistence(timeout: 60), "the launch didn't finish:\n\(app.debugDescription)")
        let roses = app.buttons["Water the roses #plants"].firstMatch, field = app.textFields["query"].firstMatch
        XCTAssert(roses.waitForExistence(timeout: 10) && app.buttons["Remove #plants"].exists, "the search isn't open:\n\(app.debugDescription)")
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Plants'")).firstMatch.exists, "it isn't in the lists")
        XCTAssertLessThan(any("query-field").frame.maxY, roses.frame.minY, "the field isn't above the rows")
        any("query-field").tap()
        let starred = any("offer:is:starred")
        XCTAssert(starred.waitForExistence(timeout: 5), "Starred isn't offered:\n\(app.debugDescription)")
        picture("pad-search")
        starred.tap()
        XCTAssert(roses.waitForNonExistence(timeout: 5), "what it finds didn't change")
        any("query-save").tap()
        XCTAssert(any("query-save").waitForNonExistence(timeout: 10), "saved, it still offers Save")
        XCTAssert(app.buttons["Remove Starred"].exists && field.exists)
        picture("pad-search-saved")
    }
}
