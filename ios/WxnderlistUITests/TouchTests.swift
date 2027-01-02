import Network
import StoreKitTest
import XCTest

/// Real touches in the simulator, for what launch-time automation (Automation.swift)
/// can't show: where a tap goes while the keyboard is up, and editing in place.
/// Each test signs a new account in to the test server (`bin/test-server start`);
/// run them with bin/ios-touch.
final class TouchTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        MainActor.assumeIsolated { Self.cancelLeftQuestions() }
    }

    override func tearDown() { MainActor.assumeIsolated { Self.cancelLeftQuestions() } }

    /// A question iOS asked over the app and nobody answered ("Open in “Wxnderlist”?",
    /// from a link opened elsewhere) stays up on the simulator: over the next test, the
    /// next run and bin/ios-check, whose screenshots it dims. Each test starts and ends without one.
    @MainActor static func cancelLeftQuestions() {
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        for _ in 0..<3 {
            guard alert.exists else { break }
            let cancel = alert.buttons["Cancel"].firstMatch
            if cancel.exists { cancel.tap() } else { alert.buttons.firstMatch.tap() }
            _ = alert.waitForNonExistence(timeout: 5)
        }
    }

    /// The server the app signs in to: bin/ios-touch passes it (TEST_RUNNER_WX_SERVER_URL).
    static let server = ProcessInfo.processInfo.environment["WX_SERVER_URL"] ?? "WX_SERVER_URL not set: run these with bin/ios-touch"

    /// Taps it if it's on screen now, and does nothing if it's gone. (`exists` then
    /// `isHittable` fails the test when it disappears in between, as the sidebar's
    /// list button does once the route opens the list; a snapshot just throws.)
    @MainActor func tapIfThere(_ element: XCUIElement, in app: XCUIApplication) {
        guard let s = try? element.snapshot(), !s.frame.isEmpty, app.frame.contains(CGPoint(x: s.frame.midX, y: s.frame.midY)) else { return }
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: s.frame.midX, dy: s.frame.midY)).tap()
    }

    /// Waits until the app's launch-time automation has done its steps and opened its route
    /// (WX_ROUTE, a list): opened later, the route would take the test off a screen it opened
    /// itself. Then until the push to the list is over (the home screen's search field goes
    /// with it): a tap while the list slides in is dropped, and the add field never took the keyboard.
    @MainActor func waitForAutomation(_ app: XCUIApplication, timeout: TimeInterval = 60) {
        // Not done: the step it stopped at ("automation-step") says where.
        XCTAssert(element(app, "automation-done").waitForExistence(timeout: timeout),
                  "the app's automation didn't finish (stopped at \(element(app, "automation-step").value ?? "?")):\n\(app.debugDescription)")
        XCTAssert(app.searchFields.firstMatch.waitForNonExistence(timeout: 10), "the list didn't finish opening:\n\(app.debugDescription)")
    }

    /// Signed out, and the app's own server is one where nothing answers (not whatever runs on this Mac's port 4000).
    static let signedOut = ["WX_SIGNED_OUT": "1", "WX_THIS_MAC_URL": "http://localhost:1"]

    /// UIKit can say that an animation started twice and stopped once. The app settles XCUITest's count
    /// then (AnimationsLeft); without that, each step here waits a minute.
    @MainActor func testLostStopsHoldNothingUp() {
        let app = launch(with: ["WX_LOSE_STOPS": "1"])
        Thread.sleep(forTimeInterval: 4)
        let began = Date()
        app.buttons["stamps"].firstMatch.tap()
        XCTAssert(app.buttons["Add to this to-do"].firstMatch.waitForExistence(timeout: 10), "the to-do didn't open")
        XCTAssertLessThan(Date().timeIntervalSince(began), 30, "steps wait for an animation that's over")
    }

    /// Opens a new account's "Errands" list with two to-dos in it. `animations: false` for
    /// rows held with their menu open: UIKit's lift keeps animating, and XCUITest waits out
    /// its idle timeout (a minute) at each step.
    @MainActor func launch(animations: Bool = true, then more: String = "", timeout: TimeInterval = 60, with extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "list:Errands",
            "WX_ACTIONS": "new-list:Errands; add-to:Errands=stamps; add-to:Errands=batteries" + (more.isEmpty ? "" : "; " + more),
        ]
        if !animations { app.launchEnvironment["WX_NO_ANIMATIONS"] = "1" }
        app.launchEnvironment.merge(extra) { $1 }
        app.launch()
        waitForAutomation(app, timeout: timeout)
        // The route may have opened already; if not, open the list from the sidebar (or, when the
        // last run's to-do is still open, go back to its list: the detail's Back is at the bottom).
        let errands = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Errands' OR label == 'Back to Errands'")).firstMatch
        let row = app.buttons["stamps"].firstMatch
        let deadline = Date().addingTimeInterval(60)
        while !row.exists, Date() < deadline {
            tapIfThere(errands, in: app)
            _ = row.waitForExistence(timeout: 2)
        }
        XCTAssert(row.exists, "the list didn't open:\n\(app.debugDescription)")
        return app
    }

    /// A phone turned sideways keeps the list it shows, and Back still goes to the lists. On a large
    /// iPhone (Air, Pro Max) landscape is a regular width, which drew the iPad's columns: only
    /// "No to-do selected". Run it on one of those (WX_SIMULATOR) to mean something.
    @MainActor func testTurningThePhoneSidewaysKeepsTheList() {
        let app = launch()
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        waitForStill(app.buttons["stamps"].firstMatch)
        XCTAssert(app.buttons["stamps"].firstMatch.waitForExistence(timeout: 5), "the list went away sideways:\n\(app.debugDescription)")
        XCTAssertFalse(app.staticTexts["No to-do selected"].exists, "the iPad's columns on a phone")
        let back = app.buttons["Back"].firstMatch
        XCTAssert(back.waitForExistence(timeout: 5), "no Back:\n\(app.debugDescription)")
        back.tap()
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Errands'")).firstMatch.waitForExistence(timeout: 5),
                  "Back didn't show the lists:\n\(app.debugDescription)")
    }

    /// An iPhone that folds (iPhone Duo): open, it has the iPad's panes: a list, and the lists over it when asked for. An open to-do
    /// is a card in the right half, with its ⋯ in the strip under the clock; its row tapped again, or a swipe to the right, closes
    /// it. Folded with a to-do open, that to-do shows, with Back to its list in the strip, and what was being written.
    @MainActor func testAnOpenFoldingPhoneShowsTheListBesideTheToDo() throws {
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("this simulator doesn't fold") }
        let app = launch()
        defer { hinge.angle = 0 }
        hinge.angle = .pi
        /// As it's turned now (the app's own frame stays as it was launched).
        func screen() -> CGRect { app.windows.firstMatch.frame }
        // (Xcode 27.3 ignores the hinge: "unsupported on this device".)
        for _ in 0..<20 where screen().width < 800 { usleep(250_000) }
        guard screen().width >= 800 else { throw XCTSkip("this Xcode can't open the phone") }
        let row = app.buttons["stamps"].firstMatch, settings = app.buttons["Settings"].firstMatch, bar = element(app, "addCapsule")
        let show = app.buttons["Show Lists"].firstMatch
        /// Just the list, as wide as the screen.
        func justTheList(_ when: String) {
            XCTAssert(show.waitForExistence(timeout: 10), "\(when), no list:\n\(app.debugDescription)")
            waitForStill(bar)
            XCTAssertFalse(settings.exists && settings.isHittable, "\(when): the lists are there")
            XCTAssertLessThan(show.frame.maxX, 64, when)
            XCTAssertGreaterThan(bar.frame.maxX, screen().width * 0.85, when)
        }
        justTheList("open")
        // The lists go over it, and its own row there puts them away.
        show.tap()
        XCTAssert(settings.waitForExistence(timeout: 5), "no lists:\n\(app.debugDescription)")
        waitForStill(settings)
        XCTAssert(settings.isHittable, "the lists aren't there")
        XCTAssertGreaterThan(bar.frame.maxX, screen().width * 0.85, "the list made way for the lists")
        keep(app, "open-lists")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Errands'")).firstMatch.tap()
        justTheList("its row picked")
        XCTAssertGreaterThanOrEqual(element(app, "listTitleField").frame.minY, 16, "the title is at the screen's edge")
        keep(app, "open")

        row.tap()
        let comment = element(app, "comment-field"), more = app.buttons["More"].firstMatch, back = app.buttons["Back to Errands"].firstMatch
        XCTAssert(comment.waitForExistence(timeout: 5), "the to-do didn't open:\n\(app.debugDescription)")
        XCTAssert(row.isHittable, "the list went away")
        waitForStill(row)
        XCTAssertLessThanOrEqual(bar.frame.maxX, screen().midX)
        XCTAssertFalse(settings.exists && settings.isHittable, "the lists are there")
        XCTAssertFalse(back.exists, "Back on a to-do that wasn't opened from another")
        /// The comment field is 12 in from its card, which ends 12 above the screen's bottom; ⋯ is beside the card.
        func inItsCard(_ when: String) {
            waitForStill(comment)
            XCTAssertEqual(screen().maxY - comment.frame.maxY, 24, accuracy: 0.5, "\(when): the room below the comment field")
            XCTAssertGreaterThan(comment.frame.minX, screen().midX, when)
            XCTAssertGreaterThan(more.frame.minX, comment.frame.maxX + 12, "\(when): ⋯ isn't in the strip")
        }
        inItsCard("open")
        keep(app, "open-todo")
        // Written in, it's on the keyboard; the list's own bar stays where it is.
        let resting = bar.frame.minY
        comment.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssert(keyboard.waitForExistence(timeout: 5), "no keyboard")
        waitForStill(comment)
        XCTAssertLessThanOrEqual(comment.frame.maxY, keyboard.frame.minY)
        XCTAssertEqual(bar.frame.minY, resting, accuracy: 1, "the list's bar moved for the to-do's keyboard")
        keep(app, "open-writing")
        app.keyboards.buttons["Done"].firstMatch.tap()
        XCTAssert(keyboard.waitForNonExistence(timeout: 5), "the keyboard stayed")
        inItsCard("written in")

        // The other to-do takes its place.
        app.buttons["batteries"].firstMatch.tap()
        XCTAssert(app.textViews.matching(NSPredicate(format: "value == 'batteries'")).firstMatch.waitForExistence(timeout: 5)
                  || app.textFields.matching(NSPredicate(format: "value == 'batteries'")).firstMatch.exists, "batteries didn't open:\n\(app.debugDescription)")

        // Half folded, the halves stay equal.
        hinge.angle = .pi / 2
        waitForStill(comment)
        XCTAssertGreaterThanOrEqual(comment.frame.minX, screen().midX)
        XCTAssertLessThanOrEqual(row.frame.maxX, screen().midX)
        keep(app, "half-folded")
        comment.tap()
        XCTAssert(keyboard.waitForExistence(timeout: 5), "no keyboard")
        comment.typeText("Size AA")

        hinge.angle = 0
        XCTAssert(row.waitForNonExistence(timeout: 5), "folded, the list is still beside it:\n\(app.debugDescription)")
        XCTAssert(back.waitForExistence(timeout: 5), "folded, the to-do closed:\n\(app.debugDescription)")
        waitForStill(comment)
        XCTAssertGreaterThan(back.frame.minX, comment.frame.maxX, "Back isn't in the strip")
        XCTAssertGreaterThan(more.frame.minY, back.frame.minY, "⋯ isn't under Back")
        XCTAssertEqual(element(app, "comment-text").value as? String, "Size AA", "folding lost the comment being written")
        keep(app, "folded")
        back.tap()
        XCTAssert(row.waitForExistence(timeout: 5), "Back didn't show the list")
        XCTAssertGreaterThan(app.buttons["Back"].firstMatch.frame.minX, element(app, "addCapsule").frame.maxX, "the list's Back isn't in the strip")
        keep(app, "folded-list")

        // Open again: its row tapped again closes the to-do, and so does a swipe; the list stays.
        hinge.angle = .pi
        justTheList("opened again")
        for close in ["its row", "a swipe"] {
            row.tap()
            XCTAssert(comment.waitForExistence(timeout: 5), "opened again, the to-do didn't open:\n\(app.debugDescription)")
            waitForStill(comment)
            if close == "its row" { row.tap() } else {
                let from = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.58, dy: 0.5))
                from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 260, dy: 0)), withVelocity: .fast, thenHoldForDuration: 0)
            }
            XCTAssert(comment.waitForNonExistence(timeout: 5), "\(close) didn't close the to-do:\n\(app.debugDescription)")
            justTheList("closed by \(close)")
        }
    }

    /// The screen, kept with the test's results.
    @MainActor func keep(_ app: XCUIApplication, _ name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
        if let folder = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] { try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")) }
    }

    @MainActor func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// While typing, a tap on a row only closes the keyboard; without it, a tap opens the to-do.
    @MainActor func testATapWhileTypingOnlyClosesTheKeyboard() {
        let app = launch()
        element(app, "addField").tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard:\n\(app.debugDescription)")
        app.buttons["stamps"].firstMatch.tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard stayed up")
        XCTAssert(element(app, "listTitleField").exists, "the tap opened the to-do")

        app.buttons["stamps"].firstMatch.tap()
        XCTAssert(element(app, "listTitleField").waitForNonExistence(timeout: 5), "a tap without the keyboard didn't open the to-do")
    }

    /// Typed, the keyboard put away, then the add arrow: added with the keyboard staying down
    /// (as after dictating).
    @MainActor func testTheAddArrowLeavesTheKeyboardDown() {
        let app = launch()
        element(app, "addField").tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard:\n\(app.debugDescription)")
        app.typeText("Postcards")
        app.buttons["stamps"].firstMatch.tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard stayed up")
        let submit = element(app, "add-submit")
        XCTAssert(submit.waitForExistence(timeout: 5), "no add arrow with the keyboard down:\n\(app.debugDescription)")
        submit.tap()
        XCTAssert(app.buttons["Postcards"].firstMatch.waitForExistence(timeout: 5), "it wasn't added:\n\(app.debugDescription)")
        XCTAssertFalse(app.keyboards.firstMatch.waitForExistence(timeout: 2), "adding brought the keyboard up")
    }

    /// "/" first in the add field: the choices show and narrow as you type, Return picks the first,
    /// and what's typed after "/page " is added as a page (design feedback, Dec 17: typing "page"
    /// after "/" used to add "Page").
    @MainActor func testSlashChoicesNarrowAsYouType() {
        let app = launch()
        let field = element(app, "addField")
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard:\n\(app.debugDescription)")
        app.typeText("/")
        XCTAssert(element(app, "add-slash:page").waitForExistence(timeout: 5), "no choices after \"/\":\n\(app.debugDescription)")
        XCTAssert(element(app, "add-slash:todo").exists, "To-do isn't offered")
        app.typeText("pa")
        XCTAssert(element(app, "add-slash:todo").waitForNonExistence(timeout: 5), "the choices didn't narrow")
        XCTAssert(element(app, "add-slash:page").exists, "Page went")
        app.typeText("\n")
        XCTAssert(element(app, "add-slash:page").waitForNonExistence(timeout: 5), "the choices stayed after Return")
        XCTAssertEqual(field.value as? String, "/page ", "Return didn't pick Page")
        app.typeText("Packing list\n")
        XCTAssert(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Packing list'")).firstMatch.waitForExistence(timeout: 5),
                  "the page wasn't added:\n\(app.debugDescription)")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS '/page'")).firstMatch.exists, "added with \"/page\" in its title")
    }

    /// With a tag pill on, what's added gets the tag, so it stays in view under the pill.
    @MainActor func testAddingWithATagPillAddsTheTag() {
        let app = launch(then: "add-to:Errands=Bread #shop")
        let pill = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '#shop'")).firstMatch
        XCTAssert(pill.waitForExistence(timeout: 10), "no #shop pill:\n\(app.debugDescription)")
        pill.tap()
        let field = element(app, "addField")
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard:\n\(app.debugDescription)")
        app.typeText("Eggs\n")
        XCTAssert(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Eggs #shop'")).firstMatch.waitForExistence(timeout: 10),
                  "not added with the tag, or not in view:\n\(app.debugDescription)")
    }

    /// A title longer than the add field's four lines scrolls with the caret, and never jumps back to
    /// its top and down again as each key is typed (TestFlight feedback, Dec 22: it flashed).
    @MainActor func testALongTitleInTheAddFieldDoesntJump() {
        let app = launch()
        let field = element(app, "addField")
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard:\n\(app.debugDescription)")
        let words = "Try the new detail page on the phone, you can select across blocks and it feels a lot better because of your work too, this is really getting good and I like it a lot more than before".split(separator: " ")
        for word in words { app.typeText(word + " ") }
        let typed = words.joined(separator: " ") + " "
        XCTAssertEqual(field.value as? String, typed, "what was typed")
        // Past four lines: what follows is typed into a field that scrolls.
        for word in words.prefix(12) { app.typeText(word + " ") }
        let jumps = element(app, "add-jumps")
        XCTAssert(jumps.waitForExistence(timeout: 2), "no add-jumps:\n\(app.debugDescription)")
        XCTAssertEqual(jumps.value as? String, "0", "the field scrolled back up while typing")
    }

    /// Return with the cursor in the middle of what's typed adds it whole.
    @MainActor func testReturnInTheMiddleAdds() {
        let app = launch()
        let field = element(app, "addField")
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard:\n\(app.debugDescription)")
        app.typeText("Oat milk and bread")
        // The cursor to near the start of the words.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        app.typeText("\n")
        XCTAssert(app.buttons["Oat milk and bread"].firstMatch.waitForExistence(timeout: 5), "it wasn't added whole:\n\(app.debugDescription)")
        XCTAssertEqual(field.value as? String ?? "", "", "the field kept what was typed")
    }

    /// A tap on the ruled lines below the rows starts adding a to-do, as the add field does.
    @MainActor func testTapBelowTheRowsAdds() {
        let app = launch()
        let field = element(app, "addField")
        XCTAssert(field.waitForExistence(timeout: 10), "no add field:\n\(app.debugDescription)")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "the keyboard was up already")
        // Between the last row and the add field: the lines.
        let window = app.windows.firstMatch
        let rows = app.buttons.allElementsBoundByIndex.filter { $0.frame.minY > 100 && $0.frame.maxY < field.frame.minY - 60 && $0.frame.height >= 40 }
        let below = (rows.map(\.frame.maxY).max() ?? 200) + 80
        XCTAssertLessThan(below, field.frame.minY - 20, "no empty space below the rows to tap")
        window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.frame.midX, dy: below)).tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "a tap below the rows didn't start adding:\n\(app.debugDescription)")
        app.typeText("Tapped in\n")
        XCTAssert(app.buttons["Tapped in"].firstMatch.waitForExistence(timeout: 5), "it wasn't added")
    }

    /// Dragging the list while typing scrolls it (and closes the keyboard) without opening anything.
    @MainActor func testADragWhileTypingScrolls() {
        let app = launch()
        element(app, "addField").tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard:\n\(app.debugDescription)")
        // A flick up, starting on a row.
        let row = app.buttons["batteries"].firstMatch
        row.swipeUp()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard stayed up")
        XCTAssert(element(app, "listTitleField").exists, "the drag opened the to-do:\n\(app.debugDescription)")
    }

    /// Tap the list's name, type a new one, Return: the list is renamed.
    @MainActor func testTapTheTitleToRenameTheList() {
        let app = launch()
        let title = element(app, "listTitleField")
        // A double tap selects the one word, so typing replaces it.
        title.doubleTap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard for the title")
        title.typeText("Chores\n")
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Return didn't end editing")
        XCTAssertEqual(title.value as? String, "Chores")
        // Back in the sidebar (Back is at the bottom), under its new name.
        app.buttons["Back"].firstMatch.tap()
        XCTAssert(app.staticTexts["Chores"].waitForExistence(timeout: 10), "the sidebar doesn't show the new name")
    }

    /// Renaming the list, a tap in its name moves the cursor: the keyboard stays. A tap below it closes it.
    @MainActor func testATapInTheNameKeepsRenaming() {
        let app = launch()
        let title = element(app, "listTitleField"), keyboard = app.keyboards.firstMatch
        title.tap()
        XCTAssert(keyboard.waitForExistence(timeout: 5), "no keyboard for the title")
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        XCTAssertFalse(keyboard.waitForNonExistence(timeout: 2), "a tap in the name put the keyboard away")
        app.buttons["stamps"].firstMatch.tap()
        XCTAssert(keyboard.waitForNonExistence(timeout: 5), "a tap on a row didn't put the keyboard away")
        XCTAssert(title.exists, "the tap opened the to-do")
    }

    /// A list tapped on the Home screen opens (heard as a report, Dec 24: on a phone a Debug build
    /// crashed here, out of main-thread stack; the Debug simulator build has a phone's 1 MB).
    @MainActor func testTappingAListOpensIt() {
        let app = launch()
        let back = app.buttons["Back"].firstMatch
        XCTAssert(back.waitForExistence(timeout: 10), "no Back:\n\(app.debugDescription)")
        back.tap()
        let errands = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Errands'")).firstMatch
        XCTAssert(errands.waitForExistence(timeout: 5), "no Errands row:\n\(app.debugDescription)")
        errands.tap()
        let title = element(app, "listTitleField")
        XCTAssert(title.waitForExistence(timeout: 10), "the list didn't open:\n\(app.debugDescription)")
        XCTAssertEqual(title.value as? String, "Errands")
        XCTAssertEqual(app.state, .runningForeground, "the app quit")
    }

    /// The Home screen's rows are compact: 44 at most (the system's are taller).
    @MainActor func testTheHomeRowsAreCompact() {
        let app = launch()
        let back = app.buttons["Back"].firstMatch
        XCTAssert(back.waitForExistence(timeout: 10), "no Back:\n\(app.debugDescription)")
        back.tap()
        let errands = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Errands'")).firstMatch
        XCTAssert(errands.waitForExistence(timeout: 5), "no Errands row:\n\(app.debugDescription)")
        // Errands is its group's only row: 3 more above it and below it (`cardEdges`), on a row of 52.
        let height = errands.frame.height - 6
        XCTAssertEqual(height, 52, accuracy: 0.5, "the Home screen's rows are \(height) tall (without the group's 6)")
    }

    /// The list's … is in the bottom bar, at its right (as a to-do's is), with no bar above; the
    /// title has the screen's width to itself, and a long one wraps.
    @MainActor func testTheListsTitleRow() {
        let app = launch()
        let title = element(app, "listTitleField")
        let more = app.buttons["list-menu"].firstMatch
        XCTAssert(more.waitForExistence(timeout: 10), "no …:\n\(app.debugDescription)")
        XCTAssertFalse(app.navigationBars.firstMatch.exists, "there's still a bar at the top")
        XCTAssert(more.frame.minY > app.frame.height * 0.8 && more.frame.maxX > app.frame.width - 40,
                  "… isn't in the bottom bar at the right: \(more.frame)")
        title.doubleTap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard for the title")
        title.typeText("Errands for the whole long weekend away\n")
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Return didn't end editing")
        let wrapped = NSPredicate { _, _ in title.frame.height > 60 && title.frame.maxX > app.frame.width - 60 }
        XCTAssert(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: wrapped, object: nil)], timeout: 5) == .completed,
                  "a long title didn't wrap across the screen's width: \(title.frame)")
        more.tap()
        XCTAssert(app.buttons["Share…"].firstMatch.waitForExistence(timeout: 5) && app.buttons["Group By"].firstMatch.exists,
                  "… didn't open the list's menu:\n\(app.debugDescription)")
    }

    /// With the pill row (a tag), the round Group by button sits at its right end; its menu is
    /// Group By's choices, and a pick sections the rows and turns the button on. The ⋯ keeps Group By.
    @MainActor func testTheGroupByPillGroupsTheList() {
        let app = launch(then: "add-to:Errands=milk #shop")
        let pill = app.buttons["group-by"].firstMatch
        XCTAssert(pill.waitForExistence(timeout: 10), "no Group by pill with a tag:\n\(app.debugDescription)")
        XCTAssertEqual(pill.label, "Group by")
        XCTAssert(pill.frame.maxX > app.frame.width - 40, "the Group by pill isn't at the row's right end: \(pill.frame)")
        XCTAssert(abs(pill.frame.width - 30) < 1 && abs(pill.frame.height - 30) < 1, "the button isn't 30 by 30: \(pill.frame)")
        pill.tap()
        let date = app.buttons["Date"].firstMatch
        XCTAssert(date.waitForExistence(timeout: 5) && app.buttons["Date added"].exists, "the pill's menu isn't Group By's:\n\(app.debugDescription)")
        date.tap()
        let grouped = NSPredicate { _, _ in pill.label == "Grouped by date" }
        XCTAssert(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: grouped, object: nil)], timeout: 5) == .completed,
                  "the pill after Date: \(pill.label)")
        XCTAssert(pill.isSelected, "the button isn't on while it groups")
        XCTAssert(app.staticTexts.matching(NSPredicate(format: "label ==[c] 'No date'")).firstMatch.waitForExistence(timeout: 5),
                  "picking Date didn't section the rows:\n\(app.debugDescription)")
        app.buttons["list-menu"].firstMatch.tap()
        XCTAssert(app.buttons["Group By"].firstMatch.waitForExistence(timeout: 5), "the ⋯ lost Group By:\n\(app.debugDescription)")
    }

    /// A tag tapped stands alone after a ×, at the row's left; the × brings the others back.
    @MainActor func testATagTappedStandsAloneUntilTheX() {
        let app = launch(then: "add-to:Errands=milk #shop; add-to:Errands=fence #home")
        let shop = app.buttons["filter-tag:shop"].firstMatch, home = app.buttons["filter-tag:home"].firstMatch, clear = app.buttons["filter-clear"].firstMatch
        XCTAssert(shop.waitForExistence(timeout: 10) && home.exists && !clear.exists, "no tag pills:\n\(app.debugDescription)")
        XCTAssertEqual(shop.label, "#shop, 1")
        shop.tap()
        XCTAssert(clear.waitForExistence(timeout: 5) && home.waitForNonExistence(timeout: 5) && shop.isSelected, "#shop doesn't stand alone:\n\(app.debugDescription)")
        XCTAssertEqual(clear.label, "Show everything")
        let settled = NSPredicate { _, _ in abs(shop.frame.minX - clear.frame.maxX - 6) < 1 }
        XCTAssert(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 5) == .completed, "#shop isn't beside the ×: \(clear.frame) \(shop.frame)")
        clear.tap()
        XCTAssert(home.waitForExistence(timeout: 5) && clear.waitForNonExistence(timeout: 5) && !shop.isSelected, "the × didn't bring the others back:\n\(app.debugDescription)")
    }

    /// More tags than fit: one picked further along the row stands at its left, beside the ×.
    @MainActor func testATagPickedInAScrolledRowComesToTheLeft() {
        let tags = ["campsite", "ferry", "groceries", "headlamps", "paperwork", "tickets"]
        let app = launch(then: tags.map { "add-to:Errands=errand #\($0)" }.joined(separator: "; "))
        let first = app.buttons["filter-tag:campsite"].firstMatch, last = app.buttons["filter-tag:tickets"].firstMatch, clear = app.buttons["filter-clear"].firstMatch
        XCTAssert(first.waitForExistence(timeout: 10) && last.waitForExistence(timeout: 5), "no tag pills:\n\(app.debugDescription)")
        let y = first.frame.midY, screen = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<3 where !(last.frame.maxX < app.frame.width - 50) {
            screen.withOffset(CGVector(dx: 280, dy: y)).press(forDuration: 0.05, thenDragTo: screen.withOffset(CGVector(dx: 40, dy: y)))
        }
        XCTAssert(last.frame.maxX < app.frame.width - 50 && first.frame.minX < 0, "the row didn't scroll: \(first.frame) \(last.frame)")
        last.tap()
        let settled = NSPredicate { _, _ in clear.exists && clear.frame.minX >= 0 && clear.frame.minX < 40 && abs(last.frame.minX - clear.frame.maxX - 6) < 1 }
        XCTAssert(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 5) == .completed,
                  "#tickets isn't at the left beside the ×: \(clear.exists ? clear.frame : .zero) \(last.frame)")
    }

    /// Holding a to-do lifts just its card: the preview is no bigger than the row.
    /// (`WX_TOUCH_HOLD` seconds of holding, for screenshots from outside.)
    @MainActor func testHoldingAToDoLiftsItsCard() {
        // No animations: with the menu open, the lift keeps animating and XCUITest waits a minute for idle.
        let app = launch(animations: false)
        let row = app.buttons["stamps"].firstMatch
        row.press(forDuration: 1.2)
        XCTAssert(app.buttons["Complete"].waitForExistence(timeout: 5) || app.buttons["Star"].exists, "no menu:\n\(app.debugDescription)")
        Thread.sleep(forTimeInterval: hold)
    }

    /// Holding a list in the sidebar lifts its card with its menu: alone in its group
    /// and in the middle of three. (`WX_TOUCH_HOLD` seconds of holding,
    /// for screenshots from outside.)
    @MainActor func testHoldingAListLiftsItsCard() { holdSidebarRow("Groceries", actions: "new-list:Groceries") }
    @MainActor func testHoldingAMiddleListLiftsItsCard() { holdSidebarRow("Chores", actions: "new-list:Errands; new-list:Chores; new-list:Books") }

    @MainActor func holdSidebarRow(_ name: String, actions: String = "") {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ACTIONS": actions,
            // With the menu open, the lift keeps animating and XCUITest waits a minute for idle.
            "WX_NO_ANIMATIONS": "1",
        ]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        XCTAssert(row.waitForExistence(timeout: 60), "no \(name) in the sidebar:\n\(app.debugDescription)")
        waitForQuiet(app)
        row.press(forDuration: 1.2)
        XCTAssert(app.buttons["Rename"].waitForExistence(timeout: 5), "no menu:\n\(app.debugDescription)")
        Thread.sleep(forTimeInterval: hold)
    }

    /// A to-do's long-press menu acts on it without opening it: Star stars it, and the list stays.
    @MainActor func testLongPressMenuDoesNotOpenTheToDo() {
        let app = launch(animations: false)
        let row = app.buttons["stamps"].firstMatch
        XCTAssertFalse(app.buttons["Unstar"].exists, "a to-do is starred already")
        row.press(forDuration: 1.2)
        // Due Today is only in the menu; its Star is the "Star" in the same column (each row's
        // star button is called Star too).
        let due = app.buttons["Due Today"].firstMatch
        XCTAssert(due.waitForExistence(timeout: 5), "no menu:\n\(app.debugDescription)")
        let stars = app.buttons.matching(NSPredicate(format: "label == 'Star'")).allElementsBoundByIndex
        guard let star = stars.first(where: { abs($0.frame.minX - due.frame.minX) < 2 }) else {
            return XCTFail("no Star in the menu:\n\(app.debugDescription)")
        }
        star.tap()
        XCTAssert(due.waitForNonExistence(timeout: 5), "the menu stayed open")
        // The row's own star now says Unstar: Star acted on it. The list is still showing.
        XCTAssert(app.buttons["Unstar"].firstMatch.waitForExistence(timeout: 5), "Star from the menu didn't star it:\n\(app.debugDescription)")
        XCTAssert(element(app, "listTitleField").exists, "the menu opened the to-do:\n\(app.debugDescription)")
    }

    /// Long-press ▸ Move to… has the lists as the sidebar does: Garden under its folder, Home, which isn't
    /// a choice; not the to-do's own list. Garden takes the to-do.
    @MainActor func testMoveToShowsFolders() {
        let app = launch(animations: false, then: "new-folder:Home; new-list:Garden; file-list:Home=Garden; new-list:Books")
        app.buttons["stamps"].firstMatch.press(forDuration: 1.2)
        let move = app.buttons["Move to…"].firstMatch
        XCTAssert(move.waitForExistence(timeout: 5), "no Move to… in the menu:\n\(app.debugDescription)")
        move.tap()
        let garden = app.buttons["Garden"].firstMatch
        XCTAssert(garden.waitForExistence(timeout: 5), "no Garden to move to:\n\(app.debugDescription)")
        XCTAssert(app.staticTexts["Home"].exists && !app.buttons["Home"].exists, "Home isn't the name over its lists:\n\(app.debugDescription)")
        XCTAssert(app.buttons["Books"].exists && app.buttons["Inbox"].exists, "a list outside folders is missing:\n\(app.debugDescription)")
        Thread.sleep(forTimeInterval: hold)
        garden.tap()
        XCTAssert(app.buttons["stamps"].firstMatch.waitForNonExistence(timeout: 5), "the to-do didn't move:\n\(app.debugDescription)")
    }

    /// Long-press ▸ Due Date… opens When over the list; a day picked there is the to-do's, and the list stays.
    @MainActor func testLongPressSetsAnyDueDate() {
        let app = launch(animations: false)
        app.buttons["stamps"].firstMatch.press(forDuration: 1.2)
        let item = app.buttons["Due Date…"].firstMatch
        XCTAssert(item.waitForExistence(timeout: 5), "no Due Date… in the menu:\n\(app.debugDescription)")
        item.tap()
        // The 15th of next month: no shortcut sets it.
        let calendar = Calendar.current
        let next = calendar.date(byAdding: .month, value: 1, to: Date())!
        let parts = calendar.dateComponents([.year, .month], from: next)
        let next15 = app.buttons["day-" + String(format: "%04d-%02d-15", parts.year!, parts.month!)].firstMatch
        let forward = app.buttons["Next month"].firstMatch
        XCTAssert(forward.waitForExistence(timeout: 5), "When didn't open:\n\(app.debugDescription)")
        forward.tap()
        XCTAssert(next15.waitForExistence(timeout: 5), "no 15th:\n\(app.debugDescription)")
        next15.tap()
        let picked = NSPredicate(format: "isSelected == true")
        wait(for: [expectation(for: picked, evaluatedWith: next15)], timeout: 5)
        app.buttons["Done"].firstMatch.tap()
        XCTAssert(forward.waitForNonExistence(timeout: 5), "When stayed open")
        XCTAssert(element(app, "listTitleField").exists, "the menu opened the to-do:\n\(app.debugDescription)")
    }

    /// A date picked in an open to-do's When, and Settings: both stay as they are when the app is left
    /// and opened again, and on a phone that folds, when it's opened and closed meanwhile.
    @MainActor func testSheetsStayThroughLeavingAndFolding() {
        let app = launch(animations: false)
        let elsewhere = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        defer { elsewhere.terminate() }
        func away(_ shown: XCUIElement, _ what: String) {
            func stays(_ after: String) { XCTAssert(shown.waitForExistence(timeout: 10), "\(what) was gone after \(after):\n\(app.debugDescription)") }
            /// In the background, running or suspended; not stopped.
            func left(_ how: String) {
                let gone = NSPredicate { _, _ in app.state == .runningBackground || app.state == .runningBackgroundSuspended || app.state == .notRunning }
                wait(for: [expectation(for: gone, evaluatedWith: nil)], timeout: 10)
                XCTAssertNotEqual(app.state, .notRunning, "the app stopped when it was left\(how)")
            }
            elsewhere.activate()
            left("")
            app.activate()
            stays("leaving the app")
            if #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge {
                defer { hinge.angle = 0 }
                hinge.angle = .pi
                stays("opening the phone")
                elsewhere.activate()
                left(", open")
                hinge.angle = 0
                app.activate()
                stays("closing the phone")
            }
        }
        app.buttons["stamps"].firstMatch.tap()
        let when = app.buttons["When"].firstMatch
        XCTAssert(when.waitForExistence(timeout: 5), "no When:\n\(app.debugDescription)")
        when.tap()
        let forward = app.buttons["Next month"].firstMatch
        XCTAssert(forward.waitForExistence(timeout: 5), "When didn't open:\n\(app.debugDescription)")
        let today = app.buttons["day-" + String(format: "%04d-%02d-%02d", Calendar.current.component(.year, from: Date()), Calendar.current.component(.month, from: Date()), Calendar.current.component(.day, from: Date()))].firstMatch
        today.tap()
        wait(for: [expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: today)], timeout: 5)
        away(forward, "When")
        XCTAssert(today.isSelected, "the date was gone")
        app.buttons["Done"].firstMatch.tap()
        XCTAssert(forward.waitForNonExistence(timeout: 5), "When stayed open")
        app.buttons["Back to Errands"].firstMatch.tap()
        let back = app.buttons["Back"].firstMatch
        XCTAssert(back.waitForExistence(timeout: 5), "no Back:\n\(app.debugDescription)")
        back.tap()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssert(settings.waitForExistence(timeout: 5), "no Settings:\n\(app.debugDescription)")
        settings.tap()
        let account = element(app, "settings-account")
        XCTAssert(account.waitForExistence(timeout: 10), "Settings didn't open:\n\(app.debugDescription)")
        away(account, "Settings")
    }

    /// A to-do with two files: Download All in its ⋯ fetches them both and asks where they go.
    @MainActor func testDownloadAllAsksWhereTheFilesGo() {
        let app = launch(animations: false, then: "attach:stamps=one.txt; attach:stamps=two.txt; wait:1000")
        app.buttons["stamps"].firstMatch.tap()
        let more = app.buttons["To-do options"].firstMatch
        XCTAssert(more.waitForExistence(timeout: 5), "no ⋯:\n\(app.debugDescription)")
        more.tap()
        let all = app.buttons["Download All"].firstMatch
        XCTAssert(all.waitForExistence(timeout: 5), "no Download All:\n\(app.debugDescription)")
        all.tap()
        XCTAssert(app.otherElements["ActivityListView"].firstMatch.waitForExistence(timeout: 15), "nothing asked where they go:\n\(app.debugDescription)")
        XCTAssert(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '2 '")).firstMatch.waitForExistence(timeout: 5), "not both files:\n\(app.debugDescription)")
    }

    /// The newest comment's bubble over the page's files: a tap anywhere on it goes to the comments,
    /// and never to the file scrolled under it (design feedback, Dec 29).
    @MainActor func testTheCommentBubbleTakesItsTaps() {
        let files = (1...16).map { "attach:stamps=file\($0).png" }.joined(separator: "; ")
        let app = launch(animations: false, then: files + "; comment:stamps=Two rolls; wait:1000")
        app.buttons["stamps"].firstMatch.tap()
        let bubble = app.buttons["1 comments. Newest: Two rolls"].firstMatch
        // (The to-do's own place on an iPad: beside its list.)
        XCTAssert(bubble.waitForExistence(timeout: 10), "no bubble:\n\(app.debugDescription)")
        let above = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: bubble.frame.midX, dy: bubble.frame.midY - 380))
        if let dir = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/bubble-over-pictures.png"))
        }
        for across in [0.08, 0.5, 0.95] {
            for down in [0.1, 0.5, 0.9] {
                XCTAssert(bubble.waitForExistence(timeout: 5), "no bubble:\n\(app.debugDescription)")
                waitForStill(bubble)
                bubble.coordinate(withNormalizedOffset: CGVector(dx: across, dy: down)).tap()
                XCTAssert(bubble.waitForNonExistence(timeout: 5), "a tap at \(across), \(down) didn't go to the comments:\n\(app.debugDescription)")
                XCTAssert(app.descendants(matching: .any).matching(identifier: "comment-text").firstMatch.isHittable, "a tap at \(across), \(down) opened the file under the bubble:\n\(app.debugDescription)")
                for _ in 0..<2 { above.press(forDuration: 0.02, thenDragTo: above.withOffset(CGVector(dx: 0, dy: 350)), withVelocity: .fast, thenHoldForDuration: 0) }
            }
        }
    }

    /// Long-press ▸ Turn Into Page makes the to-do a page without opening it; its menu then offers
    /// Turn Into To-Do instead.
    @MainActor func testLongPressTurnsIntoAPage() {
        let app = launch(animations: false)
        let row = app.buttons["stamps"].firstMatch
        row.press(forDuration: 1.2)
        let turn = app.buttons["Turn Into Page"].firstMatch
        XCTAssert(turn.waitForExistence(timeout: 5), "no Turn Into Page in the menu:\n\(app.debugDescription)")
        Thread.sleep(forTimeInterval: hold)
        turn.tap()
        XCTAssert(turn.waitForNonExistence(timeout: 5), "the menu stayed open")
        XCTAssert(element(app, "listTitleField").exists, "Turn Into Page opened the to-do:\n\(app.debugDescription)")
        row.press(forDuration: 1.2)
        XCTAssert(app.buttons["Turn Into To-Do"].firstMatch.waitForExistence(timeout: 5), "it isn't a page:\n\(app.debugDescription)")
        XCTAssertFalse(turn.exists, "a page offers Turn Into Page")
        Thread.sleep(forTimeInterval: hold)
    }

    /// Long-press ▸ Copy Link copies the to-do's link (bin/ios-check's task_links reads what's
    /// copied) and says so, without opening the to-do.
    @MainActor func testLongPressCopyLink() {
        let app = launch(animations: false)
        app.buttons["stamps"].firstMatch.press(forDuration: 1.2)
        let copy = app.buttons["Copy Link"].firstMatch
        XCTAssert(copy.waitForExistence(timeout: 5), "no Copy Link in the menu:\n\(app.debugDescription)")
        copy.tap()
        // The toast first: it's gone after 2 s.
        XCTAssert(app.staticTexts["Copied a link to “stamps”"].firstMatch.waitForExistence(timeout: 5), "no toast:\n\(app.debugDescription)")
        XCTAssert(copy.waitForNonExistence(timeout: 5), "the menu stayed open")
        XCTAssert(element(app, "listTitleField").exists, "Copy Link opened the to-do:\n\(app.debugDescription)")
    }

    /// Settings ▸ Support Us, with a pretend App Store that sells the tips (the test server has them
    /// on): the store's prices, and a thank-you once one is bought. With no tips to buy (every other
    /// build outside the App Store), it's Other Devices.
    @MainActor func testTippingSaysThankYou() throws {
        let bundleID = try XCTUnwrap(Bundle(for: Self.self).bundleIdentifier).replacingOccurrences(of: ".uitests", with: "")
        let tips = [("cookie", "A cookie", "0.99"), ("coffee", "A coffee", "2.99"), ("lunch", "A lunch", "7.99"), ("thanks", "A big thank-you", "19.99")]
        let config: [String: Any] = [
            "identifier": "7C0FFEE1", "nonRenewingSubscriptions": [], "settings": [:] as [String: Any], "subscriptionGroups": [], "version": ["major": 4, "minor": 0],
            "products": tips.map { id, name, price in
                ["displayPrice": price, "familyShareable": false, "internalID": "tip-\(id)", "productID": "\(bundleID).tip.\(id)", "referenceName": name, "type": "Consumable",
                 "localizations": [["description": "A tip. It unlocks nothing.", "displayName": name, "locale": "en_US"]]] as [String: Any]
            },
        ]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tips.storekit")
        try JSONSerialization.data(withJSONObject: config).write(to: file)
        let store = try SKTestSession(contentsOf: file)
        store.resetToDefaultState()
        store.clearTransactions()
        store.disableDialogs = true

        func settings() -> XCUIApplication {
            let app = XCUIApplication()
            app.launchEnvironment = ["WX_SERVER_URL": Self.server, "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com", "WX_ROUTE": "app-settings"]
            app.launch()
            return app
        }
        let app = settings()
        let row = element(app, "settings-support")
        XCTAssert(row.waitForExistence(timeout: 30), "no Support Us in Settings:\n\(app.debugDescription)")
        row.tap()
        let coffee = element(app, "tip-coffee")
        XCTAssert(coffee.waitForExistence(timeout: 10), "no tips:\n\(app.debugDescription)")
        XCTAssert(element(app, "tip-cookie").label.contains("0.99") && coffee.label.contains("2.99") && element(app, "tip-lunch").label.contains("7.99") && element(app, "tip-thanks").label.contains("19.99"), "not the store's prices:\n\(app.debugDescription)")
        keep(app, "support-us")
        keepPicture(app, "support-us")
        coffee.tap()
        XCTAssert(app.staticTexts["Thank you!"].firstMatch.waitForExistence(timeout: 15), "nothing said after a tip:\n\(app.debugDescription)")
        keepPicture(app, "support-us-thanks")
        XCTAssertEqual(store.allTransactions().map(\.productIdentifier), ["\(bundleID).tip.coffee"])
    }

    /// A reminder's notification, held, has Snooze buttons; one puts it off without opening the app, and
    /// Remind Me says until when.
    @MainActor func testSnoozingAReminderFromItsNotification() {
        let app = launch(then: "allow-notifications; remind:stamps=25")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // Asked only the first time on a simulator.
        let allow = springboard.alerts.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        XCUIDevice.shared.press(.home)
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'stamps'")).firstMatch
        XCTAssert(banner.waitForExistence(timeout: 60), "no notification:\n\(springboard.debugDescription)")
        banner.press(forDuration: 1)
        let snooze = springboard.buttons["Snooze 1 Hour"].firstMatch
        XCTAssert(snooze.waitForExistence(timeout: 5), "no Snooze buttons:\n\(springboard.debugDescription)")
        waitForStill(snooze)
        keepPicture(springboard, "snooze-notification")
        snooze.tap()
        XCTAssert(snooze.waitForNonExistence(timeout: 5), "the notification stayed")
        XCTAssertNotEqual(app.state, .runningForeground, "snoozing opened the app")
        app.activate()
        // A tap while the app comes back in is dropped.
        XCTAssert(app.wait(for: .runningForeground, timeout: 10), "the app didn't come back")
        waitForQuiet(app)
        app.buttons["stamps"].firstMatch.tap()
        let when = app.buttons["When"].firstMatch
        XCTAssert(when.waitForExistence(timeout: 10), "no When:\n\(app.debugDescription)")
        when.tap()
        let note = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Snoozed until'")).firstMatch
        XCTAssert(note.waitForExistence(timeout: 5), "Remind Me doesn't say it's snoozed:\n\(app.debugDescription)")
        keepPicture(app, "snooze-when")
    }

    /// A wx://task/… link opened from elsewhere reaches the app (iOS asks "Open in Wxnderlist?"
    /// first). One to a to-do that isn't in this account says so; bin/ios-check's task_links
    /// opens one that is.
    @MainActor func testOpeningATaskLink() {
        let app = launch()
        // As a tap on the link in another app (the app keeps running; XCUIApplication.open relaunches it).
        XCUIDevice.shared.system.open(URL(string: "wx://task/0193a5b2-7c1d-7e2f-8a3b-4c5d6e7f8091")!)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // iOS asks "Open in Wxnderlist?" only sometimes (not with the app in front), and the
        // toast lasts 6 s from the link: look for both at once, so a question that never comes
        // doesn't use up the toast's time (waiting 5 s for it first found the toast at 6.2 s,
        // in its fade, or just after).
        let open = springboard.buttons["Open"].firstMatch
        let toast = app.staticTexts["That to-do isn't in this account"].firstMatch
        let deadline = Date().addingTimeInterval(15)
        while !toast.exists && Date() < deadline {
            if open.exists { open.tap() }
            _ = toast.waitForExistence(timeout: 0.5)
        }
        XCTAssert(toast.exists, "no toast:\n\(app.debugDescription)")
        XCTAssert(element(app, "listTitleField").exists, "the list didn't stay open:\n\(app.debugDescription)")
    }

    /// Dragging a list in the sidebar shows the row itself under the finger (no dark box around it).
    @MainActor func testDraggingAListInTheSidebar() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ACTIONS": "new-list:Errands; new-list:Chores; new-list:Books",
        ]
        app.launch()
        let errands = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Errands'")).firstMatch
        XCTAssert(errands.waitForExistence(timeout: 60), "no Errands in the sidebar:\n\(app.debugDescription)")
        let books = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Books'")).firstMatch
        let from = errands.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let to = books.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
        from.press(forDuration: 1.0, thenDragTo: to, withVelocity: 40, thenHoldForDuration: hold)
    }

    /// Today can be reordered: the lowest to-do held and dragged above the highest goes to the top.
    @MainActor func testDraggingInTodayReorders() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "smart:today",
            "WX_ACTIONS": "route:smart:today; add:Eggs; add:Milk; add:Report",
        ]
        app.launch()
        waitForAutomation(app)
        let rows = ["Eggs", "Milk", "Report"].map { app.buttons[$0].firstMatch }
        XCTAssert(rows.allSatisfy { $0.waitForExistence(timeout: 30) }, "not all in Today:\n\(app.debugDescription)")
        let sorted = rows.sorted { $0.frame.minY < $1.frame.minY }
        let (top, bottom) = (sorted.first!, sorted.last!)
        let name = bottom.label
        bottom.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 1.0, thenDragTo: top.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)), withVelocity: 40, thenHoldForDuration: hold)
        let first = NSPredicate { _, _ in rows.min { $0.frame.minY < $1.frame.minY }?.label == name }
        XCTAssert(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: first, object: nil)], timeout: 10) == .completed,
                  "\(name) didn't go to the top of Today:\n\(app.debugDescription)")
    }

    /// Grouped, a to-do dragged within its own section moves there: the lower of #home's two held
    /// and dragged above the higher goes first in #home (GroupReorder), and stays in #home.
    @MainActor func testDraggingWithinAGroupReorders() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "list:Errands",
            "WX_ACTIONS": "new-list:Errands; add-to:Errands=Paint #home; add-to:Errands=Milk #shop; add-to:Errands=Fence #home; group:Errands=tag",
        ]
        app.launch()
        waitForAutomation(app)
        let rows = ["Paint #home", "Fence #home"].map { app.buttons[$0].firstMatch }
        XCTAssert(rows.allSatisfy { $0.waitForExistence(timeout: 30) }, "not both in #home:\n\(app.debugDescription)")
        let sorted = rows.sorted { $0.frame.minY < $1.frame.minY }
        let (top, bottom) = (sorted.first!, sorted.last!)
        let name = bottom.label
        bottom.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 1.0, thenDragTo: top.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)), withVelocity: 40, thenHoldForDuration: hold)
        // What's stored, not what the drop left on screen: launched again (the same account), the
        // app draws the list from its data.
        sleep(3)
        app.terminate()
        app.launchEnvironment["WX_ACTIONS"] = "group:Errands=tag"
        app.launch()
        waitForAutomation(app)
        XCTAssert(rows.allSatisfy { $0.waitForExistence(timeout: 30) }, "not both in #home again:\n\(app.debugDescription)")
        XCTAssertEqual(rows.min { $0.frame.minY < $1.frame.minY }?.label, name, "\(name) isn't first in #home, launched again:\n\(app.debugDescription)")
        let home = app.staticTexts["#home"].firstMatch
        XCTAssert(home.exists && rows.allSatisfy { $0.frame.minY > home.frame.minY }, "they left #home:\n\(app.debugDescription)")
    }

    /// Grouped by date, Later takes no drops: a to-do dropped there goes back to No date, its own
    /// section, once the drop is over (not left where it was dropped).
    @MainActor func testADropNothingTakesGoesBack() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "list:Errands",
            "WX_ACTIONS": "new-list:Errands; route:list:Errands; add:Fence; add-dated:Book flights in 5 days; group:Errands=date",
        ]
        app.launch()
        waitForAutomation(app)
        let fence = app.buttons["Fence"].firstMatch, flights = app.buttons["Book flights"].firstMatch
        let later = app.staticTexts["Later"].firstMatch, none = app.staticTexts["No date"].firstMatch
        XCTAssert(fence.waitForExistence(timeout: 30) && flights.exists && later.exists && none.exists, "not grouped by date:\n\(app.debugDescription)")
        XCTAssert(flights.frame.minY < none.frame.minY && none.frame.minY < fence.frame.minY, "Later isn't above No date:\n\(app.debugDescription)")
        fence.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 1.0, thenDragTo: flights.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)), withVelocity: 40, thenHoldForDuration: hold)
        sleep(3)
        XCTAssert(none.frame.minY < fence.frame.minY, "Fence stayed where it was dropped (Later):\n\(app.debugDescription)")
    }

    /// The ⋯ menu's Group By lies over the add field: a tap on it there opens its choices.
    @MainActor func testGroupByOpensOverTheAddField() {
        let app = launch()
        app.buttons["list-menu"].firstMatch.tap()
        let group = app.buttons["Group By"].firstMatch
        XCTAssert(group.waitForExistence(timeout: 5), "no Group By in the ⋯:\n\(app.debugDescription)")
        let capsule = element(app, "addCapsule").frame, over = group.frame.intersection(capsule)
        XCTAssert(over.height > 10, "Group By (\(group.frame)) isn't over the field (\(capsule)): this test shows nothing")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: over.midX - app.frame.minX, dy: over.midY - app.frame.minY)).tap()
        XCTAssert(app.buttons["Person"].firstMatch.waitForExistence(timeout: 5), "its choices didn't open:\n\(app.debugDescription)")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "the add field took the tap")
    }

    /// Grouped by tag: a to-do held and dragged into another section joins it (its tag changes)
    /// where it was dropped, at the top, between two and at the end; dropped among No tag's, the tag goes.
    @MainActor func testDraggingToAnotherGroup() {
        // New ones go on top: #shop is Rice, Milk, Bread, and what's in No tag is below them in the list's own order.
        let app = launch(then: "add-to:Errands=Oats; add-to:Errands=Bread #shop; add-to:Errands=Milk #shop; add-to:Errands=Rice #shop; add-to:Errands=Jam #cafe; group:Errands=tag")
        func row(_ title: String) -> XCUIElement { app.buttons[title].firstMatch }
        func drag(_ title: String, to target: XCUIElement, at y: CGFloat) {
            XCTAssert(row(title).waitForExistence(timeout: 10) && target.waitForExistence(timeout: 10), "no \(title) or its target:\n\(app.debugDescription)")
            row(title).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                // Moving before the menu is all there (later, the finger picks from the menu).
                .press(forDuration: 0.6, thenDragTo: target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)), withVelocity: .slow, thenHoldForDuration: 1.0)
        }
        /// #shop's to-dos from the top, once the drop has settled.
        func check(_ wanted: [String], _ message: String) {
            XCTAssert(wanted.allSatisfy { row($0).waitForExistence(timeout: 10) }, "\(message): a tag didn't change:\n\(app.debugDescription)")
            sleep(2)
            XCTAssertEqual(wanted.sorted { row($0).frame.minY < row($1).frame.minY }, wanted, message)
        }
        drag("Oats", to: row("Rice #shop"), at: 0.2)
        check(["Oats #shop", "Rice #shop", "Milk #shop", "Bread #shop"], "at the top")
        drag("stamps", to: row("Milk #shop"), at: 0.2)
        check(["Oats #shop", "Rice #shop", "stamps #shop", "Milk #shop", "Bread #shop"], "between two")
        // From the group above, over its last row.
        drag("Jam #cafe", to: row("Bread #shop"), at: 0.8)
        check(["Oats #shop", "Rice #shop", "stamps #shop", "Milk #shop", "Bread #shop", "Jam #shop"], "at the end")
        drag("Jam #shop", to: row("batteries"), at: 0.5)
        XCTAssert(row("Jam").waitForExistence(timeout: 10), "its tag didn't go:\n\(app.debugDescription)")
    }

    /// A list dragged to just under an open folder goes into it (drawn indented, under the folder's name).
    @MainActor func testDraggingAListIntoAFolder() {
        let app = XCUIApplication()
        // Names of their own (a new account each run: the app signs the last one out).
        let run = UUID().uuidString.prefix(4)
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ACTIONS": "new-list:Errands \(run); new-list:Chores \(run); new-folder:Home \(run)",
        ]
        app.launch()
        let home = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Home \(run)")).firstMatch
        let errands = app.staticTexts["Errands \(run)"].firstMatch
        let chores = app.staticTexts["Chores \(run)"].firstMatch
        _ = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Inbox'")).firstMatch.waitForExistence(timeout: 60)
        // Made last, they're at the bottom of the sidebar.
        for _ in 0..<6 {
            guard !(home.exists && home.isHittable && errands.exists && chores.exists) else { break }
            app.swipeUp()
            _ = home.waitForExistence(timeout: 3)
        }
        XCTAssert(chores.exists && home.exists, "no folder and lists:\n\(app.debugDescription)")
        XCTAssertEqual(chores.frame.minX, errands.frame.minX, accuracy: 2, "both lists start at the top level")
        // Open the folder, and wait until it says so (dropped under a closed folder, the list
        // would stay at the top level).
        if home.value as? String != "Open" {
            home.tap()
            let opened = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Open'"), object: home)
            _ = XCTWaiter().wait(for: [opened], timeout: 5)
        }
        XCTAssertEqual(home.value as? String, "Open", "the folder didn't open:\n\(app.debugDescription)")

        // A list that isn't already right under the open folder, dragged to just under the
        // folder's row: into the folder. (A long press, then a slow drag: faster isn't a drag.)
        guard let moving = [errands, chores].first(where: { abs($0.frame.midY - (home.frame.maxY + 26)) > 20 }) else {
            return XCTFail("both lists are under the folder:\n\(app.debugDescription)")
        }
        let other = moving == errands ? chores : errands
        let from = moving.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let to = home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.15))
        from.press(forDuration: 0.6, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 1.0)
        let deadline = Date().addingTimeInterval(10)
        // In the folder: indented (by 10, the folder's indent).
        while moving.frame.minX < other.frame.minX + 5, Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertGreaterThanOrEqual(moving.frame.minX, other.frame.minX + 5, "it isn't in the folder:\n\(app.debugDescription)")
        XCTAssertGreaterThan(moving.frame.minY, home.frame.minY, "it isn't under the folder")
    }

    /// Who opens a native menu of people (as Reminders does it); a tap assigns and closes it.
    @MainActor func testWhoIsAMenuOfPeople() {
        // Helper is on the list; Scout, also yours, isn't, so it isn't offered.
        let app = launch(then: "make-agent:Helper; add-agent:Errands=Helper; make-agent:Scout")
        app.buttons["stamps"].firstMatch.tap()
        // The page's Who chip.
        let who = app.buttons["Who"].firstMatch
        XCTAssert(who.waitForExistence(timeout: 10), "no Who:\n\(app.debugDescription)")
        who.tap()
        let me = app.buttons["Me"].firstMatch
        XCTAssert(me.waitForExistence(timeout: 5) && app.buttons["None"].exists, "no people in the menu:\n\(app.debugDescription)")
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Helper'")).firstMatch.waitForExistence(timeout: 10), "your agent isn't in the menu:\n\(app.debugDescription)")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Scout'")).firstMatch.exists, "an agent that isn't on the list is offered")
        Thread.sleep(forTimeInterval: hold)
        me.tap()
        XCTAssert(me.waitForNonExistence(timeout: 5), "the menu stayed open")
        XCTAssert(app.buttons["Assigned to Me"].waitForExistence(timeout: 10), "not assigned:\n\(app.debugDescription)")
    }

    /// A to-do's long-press menu has Assign To: the same people as its page's Who.
    @MainActor func testLongPressAssignsTo() {
        // Animations off, as the other long-press tests: XCUITest never sees an open menu go idle.
        let app = launch(animations: false, then: "make-agent:Helper")
        app.buttons["stamps"].firstMatch.press(forDuration: 1.0)
        let item = app.buttons["Assign To"].firstMatch
        XCTAssert(item.waitForExistence(timeout: 5), "no Assign To in the menu:\n\(app.debugDescription)")
        item.tap()
        let me = app.buttons["Me"].firstMatch
        XCTAssert(me.waitForExistence(timeout: 5), "no people in Assign To:\n\(app.debugDescription)")
        me.tap()
        XCTAssert(me.waitForNonExistence(timeout: 5), "the menu stayed open")
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Assigned to'")).firstMatch.waitForExistence(timeout: 10)
                  || app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Assigned to'")).firstMatch.waitForExistence(timeout: 5),
                  "not assigned:\n\(app.debugDescription)")
    }

    /// Link an Item opens a search; typing narrows it, a tap links and closes it.
    @MainActor func testLinkAnItemSearches() {
        let app = launch()
        app.buttons["stamps"].firstMatch.tap()
        let plus = app.buttons["Add to this to-do"].firstMatch
        XCTAssert(plus.waitForExistence(timeout: 10), "no + button:\n\(app.debugDescription)")
        plus.tap()
        app.buttons["Link an Item"].firstMatch.tap()
        let batteries = element(app, "link-item-batteries")
        XCTAssert(batteries.waitForExistence(timeout: 5), "batteries isn't offered:\n\(app.debugDescription)")
        app.typeText("batt")
        Thread.sleep(forTimeInterval: hold)
        batteries.tap()
        XCTAssert(batteries.waitForNonExistence(timeout: 5), "the sheet stayed open")
        XCTAssert(app.staticTexts["batteries"].waitForExistence(timeout: 10) || app.buttons["batteries"].exists, "not linked:\n\(app.debugDescription)")
    }

    /// The detail's navigation at the bottom: tapping the comment capsule hides
    /// Back and ⋯ for Send and ×; Return makes a new line; Send posts the comment (the field empties, the
    /// keyboard goes, the comment shows), × leaves the field
    /// (Back and ⋯ come back), and Back goes to the list.
    /// Someone's own server was put back from a backup: exporting what's on the device comes back
    /// to the question, saved or not, and Keep Going ends it for this restore.
    @MainActor func testARestoredServerAsksAgainAfterExporting() {
        let app = launch(then: "restored-server:a1")
        let question = app.alerts["This server was restored from a backup"]
        XCTAssert(question.waitForExistence(timeout: 10), "no question:\n\(app.debugDescription)")
        question.buttons["Export First…"].tap()
        XCTAssert(question.waitForNonExistence(timeout: 5), "the question stayed over the export")
        // iOS's own place to save a file.
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssert(cancel.waitForExistence(timeout: 20), "nowhere to save the export:\n\(app.debugDescription)")
        cancel.tap()
        XCTAssert(question.waitForExistence(timeout: 10), "it didn't ask again after the export:\n\(app.debugDescription)")
        question.buttons["Keep Going"].tap()
        XCTAssert(question.waitForNonExistence(timeout: 5), "the question stayed")
        app.buttons["stamps"].firstMatch.tap()
        XCTAssert(app.buttons["Back to Errands"].firstMatch.waitForExistence(timeout: 10), "the app doesn't work after the answer")
    }

    /// Settings ▸ Account ▸ Download Backup gets as far as iOS's own place to save it.
    @MainActor func testDownloadingABackupOffersToSaveIt() {
        let app = XCUIApplication()
        app.launchEnvironment = ["WX_SERVER_URL": Self.server, "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
                                 "WX_ROUTE": "settings:account"]
        app.launch()
        XCTAssert(app.navigationBars["Account"].waitForExistence(timeout: 60), "Settings ▸ Account didn't open")
        let button = app.buttons["Download Backup"].firstMatch
        for _ in 0..<12 { guard !(button.exists && button.isHittable) else { break }; app.swipeUp() }
        button.tap()
        // Files' own bar: where it saves to.
        XCTAssert(app.buttons["Save"].firstMatch.waitForExistence(timeout: 30) || app.buttons["Move"].firstMatch.exists, "nowhere to save the backup:\n\(app.debugDescription)")
    }

    /// Settings ▸ Account ▸ Import offers Microsoft To Do when the server does (bin/test-server does).
    @MainActor func testImportOffersMicrosoftToDoWhereTheServerDoes() {
        let app = XCUIApplication()
        app.launchEnvironment = ["WX_SERVER_URL": Self.server, "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
                                 "WX_ROUTE": "settings:account"]
        app.launch()
        XCTAssert(app.navigationBars["Account"].waitForExistence(timeout: 60), "Settings ▸ Account didn't open")
        let button = app.buttons["Import"].firstMatch
        for _ in 0..<12 { guard !(button.exists && button.isHittable) else { break }; app.swipeUp() }
        button.tap()
        XCTAssert(app.buttons["Import from Microsoft To Do…"].firstMatch.waitForExistence(timeout: 15), "it isn't offered:\n\(app.debugDescription)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testTheDetailsNavigationAtTheBottom() {
        let app = launch()
        app.buttons["stamps"].firstMatch.tap()
        let back = app.buttons["Back to Errands"].firstMatch
        let more = app.buttons["To-do options"].firstMatch
        XCTAssert(back.waitForExistence(timeout: 10), "no Back:\n\(app.debugDescription)")
        XCTAssert(more.exists && app.buttons["Add to this to-do"].exists, "no ⋯ or +")
        XCTAssertFalse(app.navigationBars.firstMatch.exists, "there's still a bar at the top")
        let field = element(app, "comment-text")
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard for the comment")
        // (Not the keyboard's Send key: the capsule's own.)
        let send = app.buttons.matching(identifier: "comment-send").firstMatch, cancel = app.buttons["Stop writing"].firstMatch
        XCTAssert(send.waitForExistence(timeout: 5), "no Send:\n\(app.debugDescription)")
        XCTAssert(back.waitForNonExistence(timeout: 5) && !more.exists, "Back and ⋯ stayed while writing")
        // No × beside it: the field is as wide as the bar, the same room at both sides.
        XCTAssertFalse(cancel.exists, "there's still an × beside the field")
        // (Once the keyboard is up and Back has moved aside: both slide.)
        // (Nothing is written: the keyboard's Return is Done.)
        let returnKey = app.keyboards.buttons["Return"].firstMatch, done = app.keyboards.buttons["Done"].firstMatch
        func wide() -> Bool { field.frame.minX < 40 && send.frame.maxX > app.frame.width - 30 }
        let settled = Date().addingTimeInterval(10)
        while Date() < settled, !(wide() && done.exists && done.frame.maxY <= app.frame.height) { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssert(wide(), "the field isn't the full width: \(field.frame) \(send.frame)")
        XCTAssertFalse(send.isEnabled, "Send works with nothing typed")
        XCTAssertFalse(returnKey.exists, "Return is there with nothing written")
        done.tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Done didn't put the keyboard away")
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard after Done")
        field.typeText("Bring the receipt")
        // Return is a new line, not Send.
        XCTAssert(returnKey.waitForExistence(timeout: 5), "no Return with words typed:\n\(app.debugDescription)")
        returnKey.tap()
        field.typeText("and the bag")
        XCTAssertEqual(field.value as? String, "Bring the receipt\nand the bag", "Return didn't make a new line")
        XCTAssert(send.isEnabled, "Send doesn't work with words typed")
        send.tap()
        // Sent: the field is empty at once, the keyboard goes and the comment shows in the thread.
        XCTAssert(app.staticTexts["Bring the receipt\nand the bag"].waitForExistence(timeout: 10), "the comment isn't there:\n\(app.debugDescription)")
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard stayed after sending")
        let left = (field.value as? String) ?? ""
        XCTAssert(left.isEmpty || left == "Add a comment…", "the field kept \(left) after sending")
        XCTAssert(back.waitForExistence(timeout: 5) && more.exists, "Back and ⋯ didn't come back after sending")
        // A tap above the field, on the page, puts the keyboard away and keeps what's typed. It doesn't write on the
        // page; nor does one on the box complete the to-do.
        let title = element(app, "detail-title")
        for onTheBox in [false, true] {
            field.tap()
            XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard again")
            field.typeText("Later")
            // Where they are now, with the keyboard up: halfway between the title and the field, or the title's box.
            let place = onTheBox ? CGPoint(x: 36, y: title.frame.midY) : CGPoint(x: app.frame.midX, y: (title.frame.maxY + field.frame.minY) / 2)
            XCTAssert(place.y > 50 && place.y < field.frame.minY, "\(place) isn't on the screen above the field")
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: place.x, dy: place.y)).tap()
            XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "a tap at \(place) didn't put the keyboard away")
            XCTAssert(((field.value as? String) ?? "").contains("Later"), "the tap didn't keep what was typed")
            XCTAssert(back.waitForExistence(timeout: 5), "Back didn't come back after a tap at \(place)")
        }
        XCTAssertFalse(app.buttons["Reopen"].exists || app.buttons["Undo Complete"].exists, "the tap on the box completed the to-do too")
        XCTAssert(back.waitForExistence(timeout: 5) && more.exists, "Back and ⋯ didn't come back")
        back.tap()
        XCTAssert(app.buttons["batteries"].firstMatch.waitForExistence(timeout: 5) && !back.exists, "Back didn't go to the list:\n\(app.debugDescription)")
    }

    /// The comment keyboard keeps what was in view: the comment just above the field stays just
    /// above it as the keyboard comes up (the writing moves up with it), and is still there when
    /// the keyboard goes (design feedback, Dec 22).
    @MainActor func testTheCommentKeyboardKeepsWhatWasInView() {
        let app = XCUIApplication()
        let lines = (1...12).flatMap { i in ["## Part \(i)", "Some writing for part \(i)."] }
        let comments = (1...8).map { "comment:stamps=Comment \($0)" }.joined(separator: "; ")
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "task:stamps",
            "WX_ACTIONS": "new-list:Errands; add-to:Errands=stamps; page:stamps=" + lines.joined(separator: "\\n") + "; " + comments + "; route:task:stamps",
        ]
        app.launch()
        waitForAutomation(app, timeout: 90)
        XCTAssert(element(app, "page-text").waitForExistence(timeout: 30), "no page:\n\(app.debugDescription)")
        XCTAssert(app.staticTexts["Comment 8"].waitForExistence(timeout: 30), "no comments")
        let field = element(app, "comment-text")
        // The to-do's own scroll view (the keyboard has one too), and its comments (not the latest
        // comment's bubble over the page, which goes while writing).
        let sheet = app.scrollViews.containing(NSPredicate(format: "identifier == 'page-text'")).firstMatch
        func comment(_ n: Int) -> CGRect { sheet.staticTexts["Comment \(n)"].firstMatch.frame }
        // The lowest comment wholly above the comment field.
        func lowest() -> Int? {
            (1...8).reversed().first { n in let f = comment(n); return !f.isEmpty && f.maxY <= field.frame.minY && f.minY > 120 }
        }
        func inView(_ n: Int) -> Bool { let f = comment(n); return !f.isEmpty && f.maxY <= field.frame.minY + 1 && f.minY > 120 }
        // With the first comments just in view, then at the thread's end.
        for place in ["with the first comments in view", "at the end"] {
            for _ in 0..<12 {
                let first = inView(1), last = inView(8)
                if place == "at the end" ? last : (first && !last) { break }
                sheet.swipeUp(velocity: place == "at the end" ? .fast : 300)
                Thread.sleep(forTimeInterval: 0.8)
            }
            guard let n = lowest() else { XCTFail("\(place): no comment above the field to watch:\n\(app.debugDescription)"); continue }
            field.tap()
            XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "\(place): no keyboard")
            Thread.sleep(forTimeInterval: 1.5)
            XCTAssert(inView(n), "\(place): Comment \(n) went out of view with the keyboard (it's at \(comment(n)), the field at \(field.frame.minY))")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "\(place): the keyboard stayed")
            Thread.sleep(forTimeInterval: 1)
            XCTAssert(inView(n), "\(place): Comment \(n) went out of view when the keyboard went (it's at \(comment(n)))")
        }
    }

    /// Writing a comment, holding one opens its menu, and what's half written stays.
    @MainActor func testHoldingACommentWhileWritingOne() {
        let app = launch(then: "comment:stamps=Two sheets please; comment:stamps=The post office shuts at six")
        app.buttons["stamps"].firstMatch.tap()
        let field = element(app, "comment-text"), keyboard = app.keyboards.firstMatch
        XCTAssert(field.waitForExistence(timeout: 10), "the to-do didn't open:\n\(app.debugDescription)")
        field.tap()
        XCTAssert(keyboard.waitForExistence(timeout: 5), "no keyboard")
        field.typeText("Later")
        let comment = app.scrollViews.staticTexts["Two sheets please"].firstMatch
        for _ in 0..<6 where !(comment.exists && comment.frame.maxY < field.frame.minY - 40) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
            Thread.sleep(forTimeInterval: 0.7)
        }
        XCTAssert(keyboard.exists && comment.frame.maxY < field.frame.minY, "a drag didn't scroll the comments over the keyboard: \(comment.frame) \(field.frame)")
        comment.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).press(forDuration: 1.2)
        let edit = app.buttons["Edit"].firstMatch
        let opened = edit.waitForExistence(timeout: 5)
        Thread.sleep(forTimeInterval: 0.6)
        keepPicture(app, "comment-held")
        XCTAssert(opened, "holding it opened no menu:\n\(app.debugDescription)")
        edit.tap()
        let alert = app.alerts["Edit Comment"]
        XCTAssert(alert.waitForExistence(timeout: 5), "Edit did nothing:\n\(app.debugDescription)")
        alert.buttons["Cancel"].tap()
        XCTAssert(alert.waitForNonExistence(timeout: 5), "Cancel left it open")
        XCTAssert(((field.value as? String) ?? "").contains("Later"), "what was half written went")
    }

    /// Writing a comment, a tap on the page only puts the keyboard away: it doesn't write there, tick a box, open a
    /// link or change the title. Not writing, the same taps do.
    @MainActor func testTappingThePageWhileWritingAComment() {
        let app = openPage("Before\\n[ ] Buy milk\\nhttps://example.com/stamps\\nAfter")
        let field = element(app, "comment-text"), keyboard = app.keyboards.firstMatch, back = app.buttons["Back to Errands"].firstMatch
        let box = subtaskBlock(app), title = element(app, "detail-title")
        let places: [(String, XCUIElement, CGVector)] = [
            ("the page's text", pageLine(app, "Before"), CGVector(dx: 20, dy: 0)), ("a subtask's box", box, CGVector(dx: 22, dy: 0)),
            ("a subtask's words", pageLine(app, "Buy milk"), CGVector(dx: 30, dy: 0)), ("a link", pageLine(app, "https://example.com/stamps"), CGVector(dx: 60, dy: 0)),
            ("the title", title, CGVector(dx: 30, dy: 0)), ("the to-do's box", title, CGVector(dx: 36 - title.frame.minX, dy: 0)),
        ]
        func tap(_ place: XCUIElement, _ at: CGVector) { place.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(at).tap() }
        for (name, place, at) in places {
            field.tap()
            XCTAssert(keyboard.waitForExistence(timeout: 5), "\(name): no keyboard")
            waitForStill(field)
            XCTAssert(place.frame.midY < field.frame.minY && place.frame.midY > 50, "\(name) isn't above the field: \(place.frame)")
            tap(place, at)
            XCTAssert(keyboard.waitForNonExistence(timeout: 5), "a tap on \(name) left a keyboard up")
            // (What else it did would show by now.)
            Thread.sleep(forTimeInterval: 0.8)
            XCTAssert(app.state == .runningForeground && back.exists && !keyboard.exists, "a tap on \(name) did something else too:\n\(app.debugDescription)")
            XCTAssertEqual(box.value as? String, "unchecked", "a tap on \(name) ticked the subtask")
        }
        XCTAssertFalse(app.buttons["Reopen"].exists || app.buttons["Undo Complete"].exists, "a tap completed the to-do")
        tap(box, places[1].2)
        XCTAssert(box.waitForValue("checked"), "not writing, a tap on the box doesn't tick it: \(box.value ?? "")")
        tap(places[3].1, places[3].2)
        XCTAssert(app.wait(for: .runningBackground, timeout: 10), "not writing, a tap on the link doesn't open it")
        app.activate()
        XCTAssert(back.waitForExistence(timeout: 10), "the to-do isn't there after the link")
        tap(pageLine(app, "Before"), places[0].2)
        XCTAssert(keyboard.waitForExistence(timeout: 5), "not writing, a tap on the page doesn't write there")
    }

    /// A completed to-do opens on a tap, as an open one does (the Completed heading, then its title).
    @MainActor func testTappingACompletedToDoOpensIt() {
        let app = launch(then: "complete:batteries")
        let toggle = app.buttons["completed-toggle"].firstMatch
        XCTAssert(toggle.waitForExistence(timeout: 10), "no Completed heading:\n\(app.debugDescription)")
        XCTAssertEqual(toggle.value as? String, "Hidden")
        // Past its words: the whole row is the button.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)).tap()
        XCTAssert(toggle.waitForValue("Shown"), "the Completed heading didn't show them:\n\(app.debugDescription)")
        let row = app.buttons["batteries"].firstMatch
        XCTAssert(row.waitForExistence(timeout: 5), "the completed to-do isn't showing:\n\(app.debugDescription)")
        // Its title, left of centre: where people tap a row.
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
        let back = app.buttons["Back to Errands"].firstMatch
        if !back.waitForExistence(timeout: 5) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "completed-not-opened"; shot.lifetime = .keepAlways; add(shot)
            XCTFail("tapping the completed to-do didn't open it:\n\(app.debugDescription)")
        }
    }

    /// A tap on the Completed heading lists the completed to-dos under it (its chevron
    /// points down then), and another hides them again. A screenshot after each tap.
    @MainActor func testShowAndHideCompleted() {
        let app = launch(then: "add-to:Errands=light bulbs; add-to:Errands=postcards; add-to:Errands=milk; complete:batteries; complete:light bulbs; complete:milk", timeout: 120)
        let completed = ["batteries", "light bulbs", "milk"]
        func shot(_ name: String) {
            let s = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            s.name = name; s.lifetime = .keepAlways; add(s)
        }
        let toggle = app.buttons["completed-toggle"].firstMatch
        XCTAssert(toggle.waitForExistence(timeout: 10), "no Completed heading:\n\(app.debugDescription)")
        XCTAssertEqual(toggle.value as? String, "Hidden")
        XCTAssert(app.buttons["postcards"].firstMatch.exists, "the open to-dos aren't listed")
        for title in completed { XCTAssertFalse(app.buttons[title].firstMatch.exists, "\(title) shows before the heading is tapped") }
        toggle.tap()
        _ = toggle.waitForValue("Shown")
        waitForQuiet(app)
        shot("after-show")
        XCTAssertEqual(toggle.value as? String, "Shown", "the Completed heading didn't show them:\n\(app.debugDescription)")
        for title in completed { XCTAssert(app.buttons[title].firstMatch.waitForExistence(timeout: 5), "\(title) isn't showing:\n\(app.debugDescription)") }
        toggle.tap()
        XCTAssert(toggle.waitForValue("Hidden"), "a second tap didn't hide them:\n\(app.debugDescription)")
        for title in completed { XCTAssert(app.buttons[title].firstMatch.waitForNonExistence(timeout: 5), "\(title) still shows after the second tap") }
        Thread.sleep(forTimeInterval: 1)
        shot("after-hide")
        XCTAssert(app.buttons["postcards"].firstMatch.exists && app.buttons["stamps"].firstMatch.exists, "the open to-dos went too")
    }

    /// In the Completed smart list, a tap on the card (past its title) opens the to-do.
    @MainActor func testTappingAToDoInCompletedOpensIt() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "smart:completed",
            "WX_ACTIONS": "new-list:Errands; add-to:Errands=stamps; add-to:Errands=batteries; complete:batteries",
        ]
        app.launch()
        waitForAutomation(app)
        let title = app.buttons["batteries"].firstMatch
        XCTAssert(title.waitForExistence(timeout: 10), "batteries isn't in Completed:\n\(app.debugDescription)")
        // The card's empty middle, on the title's line.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.width * 0.6, dy: title.frame.midY)).tap()
        if !app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Back'")).firstMatch.waitForExistence(timeout: 5) || !element(app, "comment-text").exists {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "completed-not-opened"; shot.lifetime = .keepAlways; add(shot)
            XCTFail("tapping the to-do in Completed didn't open it:\n\(app.debugDescription)")
        }
    }

    /// A quick swipe in from the left edge, all the way across at `y` (0 to 1). When the finger lifts, iOS
    /// works out where it would be 0.35 seconds later, from its speed and how hard it slows down, and
    /// goes back only if that's far enough (about half the screen). XCUITest's drags slow down at their
    /// end: one at `.fast` to 80% comes out at about half, so iOS sometimes cancels it. This one comes
    /// out at more than twice the screen.
    @MainActor func swipeBack(_ app: XCUIApplication, y: CGFloat) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: y)).withOffset(CGVector(dx: 2, dy: 0))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: y)),
                   withVelocity: XCUIGestureVelocity(rawValue: 1500), thenHoldForDuration: 0)
    }

    /// A list pulled down (docs/features.md, "Search and switch lists"): a short pull springs back, a longer one shows
    /// Search and the lists at hand; they swipe, All lists puts one in, a second pull types, and up closes it all.
    @MainActor func testPullingAListDownShowsTheOthers() {
        let app = launch(then: "new-list:Kitchen refurb; new-list:Groceries; add-to:Groceries=milk; route:list:Groceries")
        let dots = element(app, "deck-dots"), field = element(app, "command-field")
        func card(_ name: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "identifier == 'deck-card' AND label == %@", name)).firstMatch }
        func drag(_ x: CGFloat, _ y: CGFloat, by dx: CGFloat, _ dy: CGFloat, _ speed: XCUIGestureVelocity = 400) {
            let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
            from.press(forDuration: 0.01, thenDragTo: from.withOffset(CGVector(dx: dx, dy: dy)), withVelocity: speed, thenHoldForDuration: 0.1)
        }
        func middle(_ name: String) {
            XCTAssert(card(name).waitForExistence(timeout: 5), "no card \(name):\n\(app.debugDescription)")
            waitForStill(card(name))
            XCTAssertEqual(card(name).frame.midX, app.frame.midX, accuracy: 2, "\(name) isn't the middle card")
        }
        let row = app.buttons["stamps"].firstMatch
        waitForStill(row)
        let there = row.frame

        // Well under a flick, which opens it however short.
        drag(200, 400, by: 0, 60, 150)
        waitForStill(row)
        XCTAssertFalse(dots.exists, "a short pull opened the overview")
        XCTAssertEqual(row.frame.minY, there.minY, accuracy: 1, "the list didn't spring back to where it was")

        drag(200, 400, by: 0, 180)
        XCTAssert(dots.waitForExistence(timeout: 5), "a pull didn't open the overview:\n\(app.debugDescription)")
        middle("Errands")
        XCTAssertEqual(card("Errands").frame.width, app.frame.width - 56, accuracy: 1)
        keep(app, "overview")

        // The other list, back, and on to All lists.
        drag(80, 550, by: 260, 0)
        middle("Groceries")
        drag(340, 550, by: -260, 0)
        middle("Errands")
        drag(340, 550, by: -260, 0)
        let kitchen = app.switches["Kitchen refurb"].firstMatch
        XCTAssert(kitchen.waitForExistence(timeout: 5), "no All lists:\n\(app.debugDescription)")
        waitForStill(kitchen)
        XCTAssertEqual(kitchen.value as? String, "0")
        // Anywhere on the row, and it stays there.
        kitchen.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).tap()
        XCTAssert(expectation(kitchen, value: "1"), "a tap on the row didn't put the list in")
        XCTAssert(dots.isHittable, "a tap on the row left the overview")
        keep(app, "all lists")

        // A second pull types.
        drag(200, 420, by: 0, 150)
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "a second pull didn't bring the keyboard")
        keep(app, "search")
        app.typeText("groc")
        XCTAssertEqual(field.value as? String, "groc")
        element(app, "deck-cancel").tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Cancel kept the keyboard")
        XCTAssert(dots.waitForExistence(timeout: 5))
        drag(80, 550, by: 260, 0)
        middle("Kitchen refurb")
        drag(200, 600, by: 0, -200)
        XCTAssert(dots.waitForNonExistence(timeout: 5), "a drag up didn't close the overview")
        XCTAssertEqual(element(app, "listTitleField").value as? String, "Kitchen refurb")
        // Back is still the home screen.
        waitForStill(app.buttons["Back"].firstMatch)
        app.buttons["Back"].firstMatch.tap()
        XCTAssert(app.searchFields.firstMatch.waitForExistence(timeout: 5), "Back didn't go to the home screen:\n\(app.debugDescription)")
    }

    /// Two swipes end two cards on, with the cards beside it there, and a tap or a drag up after a swipe is on the card it
    /// went to. XCTest leaves about 0.7 s between touches, so the cards have come to rest: what's done before that is in
    /// DeckSwipeTests.
    @MainActor func testSwipingBetweenTheOverviewsCards() {
        let names = ["Films", "Garden", "Groceries", "Kitchen refurb"]
        let app = launch(then: (names.map { "new-list:\($0); route:list:\($0)" } + ["route:list:Films"]).joined(separator: "; "))
        let dots = element(app, "deck-dots"), title = element(app, "listTitleField")
        func card(_ name: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "identifier == 'deck-card' AND label == %@", name)).firstMatch }
        func pull() {
            waitForStill(app.buttons["Back"].firstMatch)
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            from.press(forDuration: 0.01, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 180)), withVelocity: 400, thenHoldForDuration: 0.1)
            XCTAssert(dots.waitForExistence(timeout: 5), "a pull didn't open the overview:\n\(app.debugDescription)")
            waitForStill(app.buttons["deck-card"].firstMatch)
        }
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
        func swipe(_ dx: CGFloat) {
            let from = middle.withOffset(CGVector(dx: -dx / 2, dy: 0))
            from.press(forDuration: 0.01, thenDragTo: from.withOffset(CGVector(dx: dx, dy: 0)), withVelocity: 1300, thenHoldForDuration: 0)
        }
        func opened(_ name: String) {
            XCTAssert(dots.waitForNonExistence(timeout: 10), "the overview stayed")
            XCTAssert(title.waitForExistence(timeout: 5) && expectation(title, value: name), "\(name) didn't open, but \(title.value ?? "?")")
        }

        pull()
        swipe(-150)
        swipe(-150)
        XCTAssert(expectation(dots, value: "Groceries"), "two swipes ended at \(dots.value ?? "?")")
        waitForStill(card("Groceries"))
        XCTAssertEqual(card("Groceries").frame.midX, app.frame.midX, accuracy: 2, "Groceries isn't the middle card")
        // Both beside it are there.
        XCTAssert(card("Garden").exists && card("Kitchen refurb").exists, "no cards beside it:\n\(app.debugDescription)")

        swipe(150)
        middle.tap()
        opened("Garden")

        pull()
        swipe(-150)
        middle.press(forDuration: 0.01, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: -200)), withVelocity: 900, thenHoldForDuration: 0)
        opened("Groceries")
    }

    /// The overview's own buttons: New list asks its name and opens it, a card's x takes it out, New to-do types in the
    /// list, and a list found in search opens beside the one it was found from.
    @MainActor func testTheOverviewsButtons() {
        let app = launch(then: "new-list:Kitchen refurb; new-list:Groceries; route:list:Groceries")
        let dots = element(app, "deck-dots"), long = "Everything to sort out before we leave"
        func pull() {
            waitForStill(app.buttons["Back"].firstMatch)
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            from.press(forDuration: 0.01, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 180)), withVelocity: 400, thenHoldForDuration: 0.1)
            XCTAssert(dots.waitForExistence(timeout: 5), "a pull didn't open the overview:\n\(app.debugDescription)")
            waitForStill(app.buttons["deck-card"].firstMatch)
        }
        func opened(_ name: String) {
            XCTAssert(dots.waitForNonExistence(timeout: 10), "the overview stayed")
            let title = element(app, "listTitleField")
            XCTAssert(title.waitForExistence(timeout: 5) && expectation(title, value: name), "\(name) didn't open, but \(title.value ?? "?")")
        }
        pull()
        app.buttons["New list"].firstMatch.tap()
        let ask = app.alerts["New List"].firstMatch
        XCTAssert(ask.waitForExistence(timeout: 5))
        ask.textFields.firstMatch.typeText(long)
        // Typing from here can hide the keyboard until the next touch, which brings it back and moves the alert
        // (a press on Create would be lost): so touch the title first.
        ask.staticTexts["New List"].firstMatch.tap()
        waitForStill(ask.buttons["Create"])
        ask.buttons["Create"].tap()
        opened(long)
        // The card is the same list, smaller: there its x starts 46 from the side, and the name ends 12 before it.
        XCTAssertLessThanOrEqual(element(app, "listTitleField").frame.maxX, app.frame.maxX - 46 - 12 + 0.5, "the name takes the x's room")

        // It's after Errands, which its x takes out.
        pull()
        let close = app.buttons["Take \(long) out"].firstMatch
        XCTAssert(close.waitForExistence(timeout: 5), "no x:\n\(app.debugDescription)")
        close.tap()
        XCTAssert(close.waitForNonExistence(timeout: 5), "the x left the list")
        XCTAssert(dots.exists, "the x closed the overview")

        // The ring goes to All lists, and a tap on a dot to its list: at the glass's edge too, which is lower than the room to tap.
        let ring = element(app, "deck-all"), groceries = app.buttons.matching(NSPredicate(format: "identifier == 'deck-card' AND label == 'Groceries'")).firstMatch
        XCTAssert(ring.frame.height >= 44 && ring.frame.width >= 44, "too small to tap: \(ring.frame)")
        ring.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.1)).tap()
        XCTAssert(app.switches["Groceries"].firstMatch.waitForExistence(timeout: 5), "the ring didn't go to All lists")
        XCTAssert(ring.isSelected, "the ring isn't marked")
        waitForStill(app.switches["Groceries"].firstMatch)
        dots.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.1)).tap()
        waitForStill(groceries)
        XCTAssertEqual(groceries.frame.midX, app.frame.midX, accuracy: 2, "the first dot didn't go to the first list")

        element(app, "command-field").tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "a tap in the field didn't type")
        app.typeText("kitchen\n")
        opened("Kitchen refurb")

        pull()
        app.buttons["New to-do"].firstMatch.tap()
        opened("Kitchen refurb")
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "New to-do didn't type in the list")
        app.typeText("measure\n")
        XCTAssert(app.buttons["measure"].firstMatch.waitForExistence(timeout: 5), "New to-do didn't add to the list:\n\(app.debugDescription)")
    }

    /// An item opened from a smart list says which list it's in: its pill opens that list, where the item's own
    /// screen has no pill. Back says where it goes.
    @MainActor func testTheListPillOpensTheItemsList() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "smart:all",
            "WX_ACTIONS": "new-list:Errands; route:list:Errands; add:Buy stamps",
        ]
        app.launch()
        let row = app.buttons["Buy stamps"].firstMatch, pill = app.buttons["Open the list Errands"].firstMatch
        XCTAssert(element(app, "automation-done").waitForExistence(timeout: 60), "not ready")
        XCTAssert(row.waitForExistence(timeout: 10), "no to-do in All:\n\(app.debugDescription)")
        row.tap()
        XCTAssert(pill.waitForExistence(timeout: 10), "no pill:\n\(app.debugDescription)")
        let toAll = app.buttons["Back to All"].firstMatch
        XCTAssert(toAll.exists, "Back doesn't say All:\n\(app.debugDescription)")
        toAll.tap()
        XCTAssert(toAll.waitForNonExistence(timeout: 10) && row.waitForExistence(timeout: 10), "Back didn't go to All")
        row.tap()
        XCTAssert(pill.waitForExistence(timeout: 10), "no pill the second time")
        pill.tap()
        XCTAssert(pill.waitForNonExistence(timeout: 10), "the item is still open")
        XCTAssert(row.waitForExistence(timeout: 10), "the list doesn't show the item:\n\(app.debugDescription)")
        row.tap()
        XCTAssert(app.buttons["Back to Errands"].firstMatch.waitForExistence(timeout: 10), "it didn't open in its list:\n\(app.debugDescription)")
        XCTAssertFalse(pill.exists, "the pill shows in the item's own list")
    }

    /// Pulling a list down leaves its other drags alone: a row's swipe, and scrolling a long list. Scrolled, its small
    /// title is what's pulled.
    @MainActor func testPullingAListLeavesScrollingAndSwipingRowsAlone() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "list:Long",
            "WX_ACTIONS": "new-list:Long; add-numbered:Long=thing|30",
        ]
        app.launch()
        waitForAutomation(app)
        let dots = element(app, "deck-dots"), title = element(app, "bar-title")
        let first = app.buttons["thing 30"].firstMatch
        XCTAssert(first.waitForExistence(timeout: 5))
        waitForStill(first)
        first.swipeLeft()
        XCTAssert(app.buttons["Delete"].firstMatch.waitForExistence(timeout: 5), "a row didn't swipe:\n\(app.debugDescription)")
        app.buttons["thing 28"].firstMatch.swipeRight()
        XCTAssertFalse(dots.exists)

        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.01, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: -350)), withVelocity: 900, thenHoldForDuration: 0.2)
        XCTAssert(title.waitForExistence(timeout: 5), "no small title once scrolled:\n\(app.debugDescription)")
        middle.press(forDuration: 0.01, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 120)), withVelocity: 400, thenHoldForDuration: 0.2)
        XCTAssertFalse(dots.exists, "scrolling back up pulled the list down")
        keep(app, "scrolled")
        XCTAssert(title.isHittable, "scrolled 120 back of 350, the small title is still there")
        let bar = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        bar.press(forDuration: 0.01, thenDragTo: bar.withOffset(CGVector(dx: 0, dy: 200)), withVelocity: 400, thenHoldForDuration: 0.1)
        XCTAssert(dots.waitForExistence(timeout: 5), "pulling the small title didn't open the overview:\n\(app.debugDescription)")
        keep(app, "overview of a scrolled list")
    }

    @MainActor private func expectation(_ element: XCUIElement, value: String) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)], timeout: 5) == .completed
    }

    /// A swipe in from the left edge goes back from a to-do to its list, as on any pushed
    /// screen (hiding the navigation bar had turned iOS's swipe off).
    @MainActor func testSwipeFromTheLeftEdgeGoesBack() {
        let app = launch()
        app.buttons["stamps"].firstMatch.tap()
        let back = app.buttons["Back to Errands"].firstMatch
        XCTAssert(back.waitForExistence(timeout: 10), "the to-do didn't open:\n\(app.debugDescription)")
        swipeBack(app, y: 0.5)
        XCTAssert(app.buttons["batteries"].firstMatch.waitForExistence(timeout: 5) && back.waitForNonExistence(timeout: 5),
                  "the swipe didn't go back to the list:\n\(app.debugDescription)")
    }

    /// Swiping back while writing on a to-do's page: the list's add field is at the bottom all
    /// along (the page's keyboard doesn't lift it).
    @MainActor func testSwipingBackWhileWritingKeepsTheAddFieldAtTheBottom() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "list:Groceries",
            "WX_ACTIONS": "new-list:Groceries; add-to:Groceries=Milk; add-to:Groceries=Eggs; add-to:Groceries=Bread",
        ]
        app.launch()
        waitForAutomation(app)
        let row = app.buttons["Milk"].firstMatch
        XCTAssert(row.waitForExistence(timeout: 10), "no list:\n\(app.debugDescription)")
        row.tap()
        let end = element(app, "page-end")
        XCTAssert(end.waitForExistence(timeout: 10), "the to-do didn't open:\n\(app.debugDescription)")
        end.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        waitForStill(app.keyboards.firstMatch)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.3)).withOffset(CGVector(dx: 2, dy: 0))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.3)),
                   withVelocity: XCUIGestureVelocity(rawValue: 150), thenHoldForDuration: 1)
        XCTAssert(end.waitForNonExistence(timeout: 5), "the swipe didn't go back:\n\(app.debugDescription)")
        XCTAssertEqual(element(app, "add-bar-highest").value as? String, "bottom", "the keyboard lifted the list's add field (its bottom, of \(app.frame.height))")
        // The list's own keyboard still does.
        let field = element(app, "addField"), keyboard = app.keyboards.firstMatch
        XCTAssert(keyboard.waitForNonExistence(timeout: 5), "the page's keyboard stayed")
        field.tap()
        XCTAssert(keyboard.waitForExistence(timeout: 5), "no keyboard for the add field")
        waitForStill(keyboard)
        XCTAssertLessThan(field.frame.maxY, keyboard.frame.minY, "the add field is under its keyboard")
    }

    /// A swipe in from the left edge across a tile on the page (a picture or a web link,
    /// full width) goes back too.
    @MainActor func testSwipeFromTheEdgeAcrossATileGoesBack() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "task:stamps",
            // Nothing answers there, so no preview arrives and redraws the tile during the swipe.
            "WX_ACTIONS": "new-list:Errands; add-to:Errands=stamps; route:task:stamps; add-link:http://localhost:1/example|Example",
        ]
        app.launch()
        waitForAutomation(app)
        let tile = app.buttons["Open localhost"].firstMatch
        XCTAssert(tile.waitForExistence(timeout: 30), "no tile for the link:\n\(app.debugDescription)")
        swipeBack(app, y: tile.frame.midY / app.frame.height)
        XCTAssert(tile.waitForNonExistence(timeout: 5), "the swipe across the tile didn't go back:\n\(app.debugDescription)")
        XCTAssertFalse(app.wait(for: .runningBackground, timeout: 1), "the swipe opened the tile")
    }

    /// A swipe back begun and let go (staying on the list) keeps the list's Back
    /// (`isPresented`, which a cancelled swipe turns off, isn't what shows it).
    @MainActor func testACancelledSwipeBackKeepsBack() {
        let app = launch()
        let back = app.buttons["Back"].firstMatch
        XCTAssert(back.waitForExistence(timeout: 10), "no Back:\n\(app.debugDescription)")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.5)
        let row = app.buttons["stamps"].firstMatch
        XCTAssert(row.waitForExistence(timeout: 5) && row.isHittable, "the swipe went back instead of cancelling:\n\(app.debugDescription)")
        XCTAssert(back.waitForExistence(timeout: 5), "Back went with the cancelled swipe:\n\(app.debugDescription)")
        back.tap()
        XCTAssert(row.waitForNonExistence(timeout: 5), "Back didn't go back")
    }

    /// A web page's tile on a to-do's page opens only on a tap: a finger dragged across it
    /// (scrolling, swiping its row) leaves it be.
    @MainActor func testPageTilesOpenOnlyOnATap() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "task:stamps",
            "WX_ACTIONS": "new-list:Errands; add-to:Errands=stamps; route:task:stamps; add-link:https://example.com|Example",
        ]
        app.launch()
        waitForAutomation(app)
        let tile = app.buttons["Open example.com"].firstMatch
        XCTAssert(tile.waitForExistence(timeout: 30), "no tile for the link:\n\(app.debugDescription)")
        // A slow scroll up and back down, a flick, and a sideways swipe, each starting on the tile.
        let drags: [(String, CGVector, CGVector, XCUIGestureVelocity)] = [
            ("a slow scroll", CGVector(dx: 0.5, dy: 0.7), CGVector(dx: 0.5, dy: 0.2), .slow),
            ("a slow scroll back", CGVector(dx: 0.5, dy: 0.2), CGVector(dx: 0.5, dy: 0.8), .slow),
            ("a flick", CGVector(dx: 0.5, dy: 0.8), CGVector(dx: 0.5, dy: 0.1), .fast),
            ("a sideways swipe", CGVector(dx: 0.8, dy: 0.5), CGVector(dx: 0.3, dy: 0.5), .default),
        ]
        for (what, a, b, velocity) in drags {
            XCTAssert(tile.waitForExistence(timeout: 5), "the tile went:\n\(app.debugDescription)")
            tile.coordinate(withNormalizedOffset: a).press(forDuration: 0.05, thenDragTo: tile.coordinate(withNormalizedOffset: b),
                                                           withVelocity: velocity, thenHoldForDuration: 0)
            XCTAssertFalse(app.wait(for: .runningBackground, timeout: 2), "\(what) over the tile opened it")
        }
        XCTAssert(tile.waitForExistence(timeout: 5), "the tile went:\n\(app.debugDescription)")
        tile.tap()
        XCTAssert(app.wait(for: .runningBackground, timeout: 10), "a tap on the tile didn't open it")
    }

    /// A drag that starts on a block (a link's tile, a divider) scrolls the page, as anywhere
    /// else on it: nothing on the page swipes (TestFlight feedback, Dec 22: touching a link or
    /// another block often didn't scroll, and a link's Delete showed instead).
    @MainActor func testADragOnABlockScrollsThePage() {
        let app = XCUIApplication()
        let lines = (1...20).flatMap { i in ["Some writing for part \(i), long enough to wrap onto a second line on a phone.", "---"] }
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "task:stamps",
            "WX_ACTIONS": "new-list:Errands; add-to:Errands=stamps; page:stamps=" + lines.joined(separator: "\\n")
                + "; route:task:stamps; add-link:https://example.com|Example",
        ]
        app.launch()
        waitForAutomation(app, timeout: 90)
        let tile = app.buttons["Open example.com"].firstMatch
        XCTAssert(tile.waitForExistence(timeout: 30), "no tile for the link:\n\(app.debugDescription)")
        let first = pageLine(app, "Some writing for part 1, long enough to wrap onto a second line on a phone.")
        XCTAssert(first.waitForExistence(timeout: 10), "no writing on the page:\n\(app.debugDescription)")
        // A slow drag up (or down, below zero) from a point: the page moves with it, and no Delete shows.
        func drag(from start: XCUICoordinate, up points: CGFloat, watching element: XCUIElement, _ what: String) {
            let before = element.frame.minY
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -points)), withVelocity: .slow, thenHoldForDuration: 0.2)
            Thread.sleep(forTimeInterval: 0.5)
            let moved = before - element.frame.minY
            XCTAssertGreaterThan(moved / points, 1.0 / 3, "\(what) didn't scroll the page (\(moved)):\n\(app.debugDescription)")
            XCTAssertFalse(app.buttons["Delete"].exists, "\(what) showed a Delete:\n\(app.debugDescription)")
        }
        // From the divider under part 1's writing (on screen at first).
        let second = pageLine(app, "Some writing for part 2, long enough to wrap onto a second line on a phone.")
        let window = app.windows.firstMatch
        let gap = (first.frame.maxY + second.frame.minY) / 2
        XCTAssert(gap > 0 && gap < window.frame.height * 0.7, "the divider isn't on screen (\(gap)):\n\(app.debugDescription)")
        drag(from: window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.frame.midX, dy: gap)), up: 150, watching: first, "a drag up from a divider")
        // The link's tile is at the page's end: there first, and at rest, then down from the tile.
        var last = tile.frame.minY
        for _ in 0..<12 {
            app.scrollViews.firstMatch.swipeUp(velocity: .fast)
            Thread.sleep(forTimeInterval: 0.5)
            if tile.frame.minY == last { break }
            last = tile.frame.minY
        }
        XCTAssert(tile.isHittable && tile.frame.midY < window.frame.height - 250, "the tile isn't on screen (\(tile.frame)):\n\(app.debugDescription)")
        drag(from: tile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), up: -150, watching: tile, "a drag down from the link's tile")
        // Sideways across the tile: nothing moves, nothing is deleted.
        tile.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).press(forDuration: 0.05,
            thenDragTo: tile.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)), withVelocity: .default, thenHoldForDuration: 0.2)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(app.buttons["Delete"].exists, "a sideways swipe on the tile showed a Delete:\n\(app.debugDescription)")
        XCTAssert(tile.exists, "the tile went after a sideways swipe:\n\(app.debugDescription)")
    }

    /// Photos and videos from the photo library go on the to-do's page as files, several at once,
    /// in the order they were picked, named for what they are (TestFlight feedback, Dec 22: the
    /// picker offered photos only; Dec 23: one at a time). bin/ios-touch puts a short video in the
    /// simulator's library.
    @MainActor func testPhotosAndAVideoFromTheLibraryAttach() {
        let app = openPage()
        let plus = app.buttons["Add to this to-do"].firstMatch
        XCTAssert(plus.waitForExistence(timeout: 10), "no + by the comment field:\n\(app.debugDescription)")
        plus.tap()
        let photo = app.buttons["Photo"].firstMatch
        XCTAssert(photo.waitForExistence(timeout: 5), "no Photo in the + menu:\n\(app.debugDescription)")
        photo.tap()
        // The picker's grid: the video is the newest item, and the only video; then a photo.
        let video = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Video,'")).firstMatch
        XCTAssert(video.waitForExistence(timeout: 20), "no video in the photo picker:\n\(app.debugDescription)")
        video.tap()
        let picture = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'")).firstMatch
        XCTAssert(picture.waitForExistence(timeout: 5), "no photo in the photo picker:\n\(app.debugDescription)")
        picture.tap()
        let lines = element(app, "page-lines")
        XCTAssertFalse((lines.value as? String ?? "").contains("block:"), "a pick was added before the ✓: \(lines.value ?? "")")
        let add = app.buttons.matching(NSPredicate(format: "label IN {'Add', 'Done'}")).firstMatch
        XCTAssert(add.waitForExistence(timeout: 5), "no ✓ in the photo picker:\n\(app.debugDescription)")
        add.tap()
        let both = NSPredicate(format: "value MATCHES '.*block:Video .*block:Photo .*'")
        expectation(for: both, evaluatedWith: lines)
        waitForExpectations(timeout: 30) { _ in }
        XCTAssert(both.evaluate(with: lines), "not the video, then the photo, on the page: \(lines.value ?? "")\n\(app.debugDescription)")
    }

    /// Writing on a to-do's empty page: the keyboard stays up from the first letter on
    /// (the first letter makes the page's first block).
    /// Repeat ▸ Custom…: every n units, and for weeks the days (at least one stays on); the
    /// editor goes with a choice from the menu (design feedback, Dec 22).
    @MainActor func testCustomRepeat() {
        let app = launch()
        app.buttons["stamps"].firstMatch.tap()
        let when = app.buttons["When"].firstMatch
        XCTAssert(when.waitForExistence(timeout: 10), "no When:\n\(app.debugDescription)")
        when.tap()
        let repeatMenu = element(app, "when-repeat")
        XCTAssert(repeatMenu.waitForExistence(timeout: 10), "no Repeat:\n\(app.debugDescription)")
        func result() -> String { (element(app, "when-repeat-result").label) }
        func pick(_ choice: String) {
            repeatMenu.tap()
            let item = app.buttons[choice].firstMatch
            XCTAssert(item.waitForExistence(timeout: 5), "no \(choice) in the menu:\n\(app.debugDescription)")
            item.tap()
        }
        // An undated to-do: Custom… makes it due today, every week on today's weekday.
        let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let w = Calendar(identifier: .gregorian).component(.weekday, from: Date())
        let today = w == 1 ? 7 : w - 1, other = today % 7 + 1
        pick("Custom…")
        XCTAssert(element(app, "when-repeat-result").waitForExistence(timeout: 5), "no editor after Custom…:\n\(app.debugDescription)")
        XCTAssertEqual(result(), "Every week on \(names[today - 1])")
        if let folder = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] {   // a picture of the editor
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("custom-repeat.png"))
        }
        // Another day on, then today's off: the other stays, and the last can't go.
        element(app, "when-day-\(other)").tap()
        let both = [today, other].sorted().map { names[$0 - 1] }.joined(separator: ", ")
        XCTAssert(app.staticTexts["Every week on \(both)"].waitForExistence(timeout: 5), "not \(both): \(result())")
        element(app, "when-day-\(today)").tap()
        XCTAssert(app.staticTexts["Every week on \(names[other - 1])"].waitForExistence(timeout: 5), "today stayed: \(result())")
        element(app, "when-day-\(other)").tap()
        waitForQuiet(app)
        XCTAssertEqual(result(), "Every week on \(names[other - 1])", "the last day went")
        // Every 3 weeks.
        let more = element(app, "when-every-Increment")
        XCTAssert(more.waitForExistence(timeout: 5), "no Every stepper:\n\(app.debugDescription)")
        more.tap()
        more.tap()
        XCTAssert(app.staticTexts["Every 3 weeks on \(names[other - 1])"].waitForExistence(timeout: 5), "not every 3 weeks: \(result())")
        // Months: no days.
        element(app, "when-unit").tap()
        let months = app.buttons["months"].firstMatch
        XCTAssert(months.waitForExistence(timeout: 5), "no months:\n\(app.debugDescription)")
        months.tap()
        XCTAssert(app.staticTexts["Every 3 months"].waitForExistence(timeout: 5), "not every 3 months: \(result())")
        XCTAssertFalse(element(app, "when-day-1").exists, "days for a monthly repeat")
        // A choice from the menu: the editor goes.
        pick("Weekly")
        XCTAssert(element(app, "when-repeat-result").waitForNonExistence(timeout: 5), "the editor stayed after Weekly")
        XCTAssertEqual(repeatMenu.value as? String, "Weekly")
        // What it counts from: its due date until the day it's completed is picked. Never takes the line away.
        let from = element(app, "when-counts-from")
        XCTAssertEqual(from.value as? String, "Due date")
        from.tap()
        let completion = app.buttons["Completion date"].firstMatch
        XCTAssert(completion.waitForExistence(timeout: 5), "no Completion date:\n\(app.debugDescription)")
        completion.tap()
        expectation(for: NSPredicate(format: "value == 'Completion date'"), evaluatedWith: from)
        waitForExpectations(timeout: 5)
        waitForQuiet(app)
        if let folder = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] {
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("counts-from.png"))
        }
        pick("Never")
        XCTAssert(from.waitForNonExistence(timeout: 5), "Counts from stayed after Never")
    }

    @MainActor func testWritingOnAnEmptyPageKeepsTheKeyboard() {
        let app = launch()
        app.buttons["stamps"].firstMatch.tap()
        let end = element(app, "page-end")
        XCTAssert(end.waitForExistence(timeout: 10), "no page to write on:\n\(app.debugDescription)")
        end.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard for the page")
        let hides = element(app, "keyboard-hides")
        let before = hides.value as? String
        // "Write something here" shows until the first letter, then goes (TestFlight feedback, Dec 22: it stayed under the words).
        XCTAssert(element(app, "page-hint").waitForExistence(timeout: 2), "no hint on the empty page:\n\(app.debugDescription)")
        app.typeText("H")
        XCTAssert(element(app, "page-hint").waitForNonExistence(timeout: 2), "the hint stayed after a letter was typed")
        // On the line that's there now: the letter deleted brings the hint back, one typed takes it away.
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssert(element(app, "page-hint").waitForExistence(timeout: 2), "the hint didn't come back on the emptied line:\n\(app.debugDescription)")
        app.typeText("H")
        XCTAssert(element(app, "page-hint").waitForNonExistence(timeout: 2), "the hint stayed after typing on the emptied line")
        app.typeText("ello there")
        XCTAssertEqual(hides.value as? String, before, "the keyboard went away while writing (and came back)")
        let text = element(app, "page-text")
        XCTAssert(text.waitForExistence(timeout: 5), "no writing on the page:\n\(app.debugDescription)")
        XCTAssertEqual(text.value as? String, "Hello there")
        XCTAssert(app.keyboards.firstMatch.exists, "the keyboard went")
    }

    /// Writing on a page, the keyboard dragged slowly down, held halfway, back up, then all the way;
    /// and the phone turned on its side and back: the app keeps answering and comes to rest (heard as
    /// reports, Dec 21 and 23: it froze both ways).
    @MainActor func testDraggingTheKeyboardAndTurningThePhoneWhileWriting() {
        defer { XCUIDevice.shared.orientation = .portrait }
        for page in ["short", "long"] {
            let app = XCUIApplication()
            let lines = page == "short" ? ["One line"] : (1...30).map { "Some writing for line \($0)." }
            app.launchEnvironment = [
                "WX_SERVER_URL": Self.server,
                "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
                "WX_ROUTE": "task:stamps",
                "WX_ACTIONS": "new-list:Errands; add-to:Errands=stamps; page:stamps=" + lines.joined(separator: "\\n") + "; route:task:stamps",
            ]
            app.launch()
            waitForAutomation(app, timeout: 90)
            let text = element(app, "page-text")
            XCTAssert(text.waitForExistence(timeout: 30), "\(page): no page:\n\(app.debugDescription)")
            let keys = app.keyboards.firstMatch
            func write(_ letters: String) {
                if !keys.exists { text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 60, dy: 12)).tap() }
                XCTAssert(keys.waitForExistence(timeout: 5), "\(page): no keyboard")
                app.typeText(letters)
                XCTAssert((text.value as? String ?? "").contains(letters), "\(page): \(letters) isn't on the page")
            }
            write("aa")
            let screen = app.coordinate(withNormalizedOffset: .zero), height = app.frame.height
            func drag(from: CGFloat, to: CGFloat) {
                screen.withOffset(CGVector(dx: 200, dy: from)).press(forDuration: 0.05, thenDragTo: screen.withOffset(CGVector(dx: 200, dy: to)), withVelocity: 250, thenHoldForDuration: 1)
            }
            // Into the keyboard and held there, halfway down; let go, it goes or comes back.
            for down in [0.7, 0.8, 0.95] {
                drag(from: height * 0.35, to: height * down)
                waitForQuiet(app)
                write("b\(Int(down * 100))")
            }
            for side in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portrait] {
                XCUIDevice.shared.orientation = side
                waitForQuiet(app)
            }
            write("cc")
        }
    }

    /// A link (or file, or photo) added first: there's a place to write below it, and one above it,
    /// by Return with it selected (Backspace below it) or Write Above in its menu.
    /// (WX_TOUCH_SHOTS: a folder for pictures.)
    @MainActor func testWritingAroundAnAttachmentAddedFirst() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "task:stamps",
            "WX_ACTIONS": "new-list:Errands; add-to:Errands=stamps; route:task:stamps; add-link:https://example.com|Example",
            // Held, a link (which can be dragged) keeps an animation going in iOS's menu while it's
            // open, so every step waited a minute for it (Dec 23). Still, as the other block tests are.
            "WX_NO_ANIMATIONS": "1",
        ]
        app.launch()
        waitForAutomation(app)
        let block = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'page-block:Example'")).firstMatch
        XCTAssert(block.waitForExistence(timeout: 30), "no link on the page:\n\(app.debugDescription)")
        func shot(_ name: String) {
            guard let folder = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] else { return }
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
        shot("attachment-first")
        let end = element(app, "page-end")
        XCTAssert(end.waitForExistence(timeout: 5), "no place to write below the link:\n\(app.debugDescription)")
        end.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        expectation(for: NSPredicate(format: "value == 'selected'"), evaluatedWith: block)
        waitForExpectations(timeout: 5)
        app.typeText("\n")
        app.typeText("Above")
        expectLines(app, ["text:Above", "block:Example"], "the page isn\'t as written")
        element(app, "page-end").tap()
        app.typeText("Below")
        expectLines(app, ["text:Above", "block:Example", "text:Below"], "the page isn\'t as written")
        shot("attachment-between")
        waitForQuiet(app)
        block.press(forDuration: 1)
        let item = app.buttons["Write Above"]
        XCTAssert(item.waitForExistence(timeout: 5), "no Write Above in the menu:\n\(app.debugDescription)")
        shot("attachment-menu")
        item.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard after Write Above")
        app.typeText("More")
        expectLines(app, ["text:Above", "text:More", "block:Example", "text:Below"], "the page isn\'t as written")
    }

    /// The bar above the keyboard turns the line into a block: Heading styles the line written,
    /// Subtask makes it a subtask (its words the title), one tap each, no "/".
    @MainActor func testTheKeyboardBarTurnsALineIntoABlock() {
        let app = launch()
        app.buttons["stamps"].firstMatch.tap()
        let end = element(app, "page-end")
        XCTAssert(end.waitForExistence(timeout: 10), "no page to write on:\n\(app.debugDescription)")
        end.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard for the page")
        app.typeText("Plans")
        let heading = app.buttons["bar:Heading"].firstMatch
        XCTAssert(heading.waitForExistence(timeout: 5), "no bar above the keyboard:\n\(app.debugDescription)")
        heading.tap()
        expectLines(app, ["heading:Plans"], "the line isn't a heading")
        app.typeText("\nBuy stamps")
        app.buttons["bar:Subtask"].firstMatch.tap()
        XCTAssert(element(app, "page-block:Buy stamps").waitForExistence(timeout: 10), "no subtask from the bar:\n\(app.debugDescription)")
        expectLines(app, ["heading:Plans", "subtask:[ ] Buy stamps"], "the heading changed")
    }

    /// In a list, the bar above the keyboard starts with Outdent and Indent; outside one it doesn't.
    @MainActor func testTheKeyboardBarIndentsABullet() {
        let app = launch()
        app.buttons["stamps"].firstMatch.tap()
        let end = element(app, "page-end")
        XCTAssert(end.waitForExistence(timeout: 10), "no page to write on:\n\(app.debugDescription)")
        end.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard for the page")
        XCTAssert(app.buttons["bar:Heading"].firstMatch.waitForExistence(timeout: 5), "no bar above the keyboard")
        XCTAssertFalse(app.buttons["bar:Indent"].exists, "Indent outside a list")
        app.typeText("- Fruit\nApples")
        let indent = app.buttons["bar:Indent"].firstMatch
        XCTAssert(indent.waitForExistence(timeout: 5), "no Indent in a list:\n\(app.debugDescription)")
        indent.tap()
        app.typeText("\nPears and enough words after them to need another line")
        expectLines(app, ["bullet:Fruit", "bullet:\tApples", "bullet:\tPears and enough words after them to need another line"], "Apples isn't under Fruit")
        if hold > 0 { Thread.sleep(forTimeInterval: hold) }
        app.typeText("\nBread")
        app.buttons["bar:Outdent"].firstMatch.tap()
        expectLines(app, ["bullet:Fruit", "bullet:\tApples", "bullet:\tPears and enough words after them to need another line", "bullet:Bread"], "Bread isn't back out")
    }

    /// "/" and a name, then Return, turns the line into that block (the first that matches).
    @MainActor func testSlashTurnsALineIntoABlock() {
        let app = launch()
        app.buttons["stamps"].firstMatch.tap()
        let end = element(app, "page-end")
        XCTAssert(end.waitForExistence(timeout: 10), "no page to write on:\n\(app.debugDescription)")
        end.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard for the page")
        app.typeText("/head\nPlans")
        expectLines(app, ["heading:Plans"], "the line isn't a heading")
    }

    /// An address written on a page is a link: not writing, a tap on it opens it (Safari);
    /// a tap beside it writes as usual.
    @MainActor func testATapOnALinkInAPageOpensIt() {
        let app = launch()
        app.buttons["stamps"].firstMatch.tap()
        let end = element(app, "page-end")
        XCTAssert(end.waitForExistence(timeout: 10), "no page to write on:\n\(app.debugDescription)")
        end.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard for the page")
        app.typeText("https://example.com/wx and more words")
        app.buttons["Stop writing"].firstMatch.tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard stayed")
        let text = element(app, "page-text")
        XCTAssert(text.waitForExistence(timeout: 5), "no writing on the page:\n\(app.debugDescription)")
        pageLine(app, "https://example.com/wx and more words").coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssert(safari.wait(for: .runningForeground, timeout: 10), "a tap on the link didn't open it")
        app.activate()
    }

    /// A tap on the empty space below a to-do's page writes on the page: on an empty page in
    /// its end, then (the keyboard put away) at the end of what's written.
    @MainActor func testTappingBelowThePageWritesOnIt() {
        let app = launch()
        app.buttons["stamps"].firstMatch.tap()
        XCTAssert(element(app, "page-end").waitForExistence(timeout: 10), "no page to write on:\n\(app.debugDescription)")
        let below = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
        below.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "a tap below the page didn't start writing")
        app.typeText("Hi")
        let text = element(app, "page-text")
        XCTAssert(text.waitForExistence(timeout: 5), "no writing on the page:\n\(app.debugDescription)")
        // Put the keyboard away (a drag down the page), then tap below again: the caret goes to the end.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard stayed up")
        below.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "a tap below the page didn't start writing again")
        app.typeText(" there")
        XCTAssertEqual(text.value as? String, "Hi there", "the caret wasn't at the end")
    }

    /// Writing on the page or the title: the keyboard has only an × above it (no Back, no
    /// comment field, no ⋯); the × puts the keyboard away and the navigation comes back.
    @MainActor func testWritingThePageShowsOnlyAnX() {
        let app = launch()
        app.buttons["stamps"].firstMatch.tap()
        let back = app.buttons["Back to Errands"].firstMatch, comment = element(app, "comment-text")
        let stop = app.buttons["Stop writing"].firstMatch
        XCTAssert(back.waitForExistence(timeout: 10), "the to-do didn't open:\n\(app.debugDescription)")
        for (what, field) in [("the page", element(app, "page-end")), ("the title", element(app, "detail-title"))] {
            XCTAssert(field.waitForExistence(timeout: 5), "no \(what):\n\(app.debugDescription)")
            field.tap()
            XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard for \(what)")
            XCTAssert(stop.waitForExistence(timeout: 5), "no × while writing \(what):\n\(app.debugDescription)")
            XCTAssert(back.waitForNonExistence(timeout: 5) && !comment.exists, "Back or the comment field stayed while writing \(what)")
            stop.tap()
            XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "× didn't put the keyboard away (\(what))")
            XCTAssert(back.waitForExistence(timeout: 5) && comment.exists && !stop.exists, "the navigation didn't come back after \(what)")
        }
    }

    /// Scrolling a to-do with a long page redraws neither the detail nor its page: what's
    /// drawn doesn't change as it moves, and reading the store on every frame would make it choppy.
    @MainActor func testScrollingALongPageRedrawsNothing() {
        let app = XCUIApplication()
        let lines = (1...40).flatMap { i in
            ["## Part \(i)", "Some writing for part \(i), long enough to wrap onto a second line on a phone.", "[ ] step \(i)", "---"]
        }
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "task:stamps",
            "WX_ACTIONS": "new-list:Errands; add-to:Errands=stamps; page:stamps=" + lines.joined(separator: "\\n") + "; route:task:stamps",
        ]
        app.launch()
        waitForAutomation(app, timeout: 90)
        XCTAssert(element(app, "page-text").waitForExistence(timeout: 30), "no page:\n\(app.debugDescription)")
        waitForQuiet(app)
        let draws = element(app, "draws")
        func counts() -> [String: Int] {
            return Dictionary(uniqueKeysWithValues: ((draws.value as? String) ?? "").split(separator: " ").compactMap { pair in
                let kv = pair.split(separator: "=")
                return kv.count == 2 ? (String(kv[0]), Int(kv[1]) ?? 0) : nil
            })
        }
        let before = counts()
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<3 { scroll.swipeUp(velocity: .fast) }
        for _ in 0..<3 { scroll.swipeDown(velocity: .fast) }
        waitForQuiet(app)
        let after = counts()
        let detail = after["detail", default: 0] - before["detail", default: 0]
        let page = after["page", default: 0] - before["page", default: 0]
        print("measured redraws while scrolling: detail \(detail), page \(page) (before \(before), after \(after), scroll \(scroll.frame))")
        XCTAssertLessThanOrEqual(detail, 2, "the detail redrew \(detail) times while scrolling")
        XCTAssertLessThanOrEqual(page, 2, "the page redrew \(page) times while scrolling")
    }

    /// Typing on a long page redraws neither the detail nor the page for each letter: the field
    /// holds what's typed, and the page draws again only when a line's blocks change (redrawing it
    /// reads the store, a lag after every letter on a long page).
    @MainActor func testTypingOnALongPageRedrawsNothing() {
        let app = XCUIApplication()
        let lines = (1...40).flatMap { i in
            ["## Part \(i)", "Some writing for part \(i), long enough to wrap onto a second line on a phone.", "[ ] step \(i)", "---"]
        }
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "task:stamps",
            "WX_ACTIONS": "new-list:Errands; add-to:Errands=stamps; page:stamps=" + lines.joined(separator: "\\n") + "; route:task:stamps",
        ]
        app.launch()
        waitForAutomation(app, timeout: 90)
        let text = element(app, "page-text")
        XCTAssert(text.waitForExistence(timeout: 30), "no page:\n\(app.debugDescription)")
        text.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        waitForQuiet(app)
        let draws = element(app, "draws")
        func counts() -> [String: Int] {
            return Dictionary(uniqueKeysWithValues: ((draws.value as? String) ?? "").split(separator: " ").compactMap { pair in
                let kv = pair.split(separator: "=")
                return kv.count == 2 ? (String(kv[0]), Int(kv[1]) ?? 0) : nil
            })
        }
        let before = counts()
        let started = Date()
        app.typeText("quickly")
        let took = Date().timeIntervalSince(started)
        waitForQuiet(app)
        let after = counts()
        let detail = after["detail", default: 0] - before["detail", default: 0]
        let page = after["page", default: 0] - before["page", default: 0]
        print("measured redraws typing 7 letters: detail \(detail), page \(page), typing took \(took)s (before \(before), after \(after))")
        XCTAssertLessThanOrEqual(detail, 2, "the detail redrew \(detail) times for 7 letters")
        // The save after the pause: the draft going and the stored page changing, once or twice
        // (they can land in separate passes).
        XCTAssertLessThanOrEqual(page, 2, "the page redrew \(page) times for 7 letters")
        // Without the page drawing again, a line typed onto another still grows its field.
        let tall = text.frame.height
        app.typeText(" and then a few more words, enough to wrap onto one more line")
        waitForStill(text)
        XCTAssertGreaterThan(text.frame.height, tall + 10, "the field didn't grow for a new line")
        XCTAssert((text.value as? String ?? "").contains("quickly and then a few more words, enough to wrap onto one more line"), "the field lost letters: \(text.value ?? "")")
    }

    /// A screenshot pasted into the add field is added as a photo item;
    /// text pastes as text.
    @MainActor func testPastingAnImageAddsAPhoto() {
        let app = launch()
        let field = element(app, "addField")
        XCTAssert(field.waitForExistence(timeout: 10), "no add field")
        let photos = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Photo '"))
        let before = photos.count
        UIPasteboard.general.image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { c in
            UIColor.systemTeal.setFill(); c.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        field.tap()
        let paste = app.menuItems["Paste"].exists ? app.menuItems["Paste"] : app.buttons["Paste"]
        XCTAssert(paste.waitForExistence(timeout: 5), "no Paste for an image:\n\(app.debugDescription)")
        paste.tap()
        XCTAssert(XCTWaiter().wait(for: [expectation(for: NSPredicate(format: "count > %d", before), evaluatedWith: photos)], timeout: 10) == .completed, "no photo item:\n\(app.debugDescription)")

        UIPasteboard.general.string = "pasted words"
        field.tap()
        let pasteText = app.menuItems["Paste"].exists ? app.menuItems["Paste"] : app.buttons["Paste"]
        XCTAssert(pasteText.waitForExistence(timeout: 5), "no Paste for text:\n\(app.debugDescription)")
        pasteText.tap()
        XCTAssertEqual(field.value as? String, "pasted words", "text didn't paste")
    }

    /// A date typed in the add field is set (Return takes it, as Reminders does): added, the to-do
    /// has the date and not its words. Its chip tapped turns it off (the … menu offers it back):
    /// then the words stay, and no date.
    @MainActor func testTypingADateSetsIt() {
        let app = launch()
        let field = element(app, "addField")
        field.tap()
        field.typeText("buy milk tomorrow")
        let set = app.buttons["Don't use the date Tomorrow"]
        XCTAssert(set.waitForExistence(timeout: 5), "the date isn't set:\n\(app.debugDescription)")
        field.typeText("\n")
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'buy milk'")).firstMatch.waitForExistence(timeout: 5), "not added")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'buy milk tomorrow'")).firstMatch.exists, "added with the date's words")
        XCTAssert(set.waitForNonExistence(timeout: 5), "the date stayed once added")

        field.typeText("pay rent today")
        let today = app.buttons["Don't use the date Today"]
        XCTAssert(today.waitForExistence(timeout: 5), "today isn't set:\n\(app.debugDescription)")
        today.tap()
        // Off, it leaves the chips (the … menu offers it back).
        XCTAssert(today.waitForNonExistence(timeout: 5), "the date didn't turn off:\n\(app.debugDescription)")
        field.typeText("\n")
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'pay rent today'")).firstMatch.waitForExistence(timeout: 5),
                  "not added with its words:\n\(app.debugDescription)")
    }

    /// With no date typed the add field offers Today and Tomorrow, then Star and Assign: tapped,
    /// the to-do is added starred, assigned (to me) and due today, with its words as typed.
    @MainActor func testTheAddFieldsChips() {
        let app = launch()
        let field = element(app, "addField")
        field.tap()
        field.typeText("buy milk")
        // Nothing applies yet: no chips, only the … menu with every choice.
        let more = app.buttons["chip:more"]
        XCTAssert(more.waitForExistence(timeout: 5), "no … menu:\n\(app.debugDescription)")
        XCTAssertFalse(app.buttons["chip:star"].exists || app.buttons["chip:assign"].exists, "chips that don't apply are showing")
        more.tap()
        let today = app.buttons["Today"].firstMatch
        XCTAssert(today.waitForExistence(timeout: 5) && app.buttons["Tomorrow"].exists, "no Today and Tomorrow in the menu:\n\(app.debugDescription)")
        today.tap()
        XCTAssert(app.buttons["Remove the date Today"].waitForExistence(timeout: 5), "Today isn't set")
        XCTAssertEqual(field.value as? String, "buy milk", "Today changed the words")
        more.tap()
        let star = app.buttons["Star"].firstMatch
        XCTAssert(star.waitForExistence(timeout: 5), "no Star in the menu:\n\(app.debugDescription)")
        star.tap()
        XCTAssert(app.buttons["Don't star it"].waitForExistence(timeout: 5), "the star isn't set")
        more.tap()
        let assign = app.buttons["Assign To"].firstMatch
        XCTAssert(assign.waitForExistence(timeout: 5), "no Assign To in the menu:\n\(app.debugDescription)")
        assign.tap()
        let me = app.buttons["Me"].firstMatch
        XCTAssert(me.waitForExistence(timeout: 5), "no people to assign:\n\(app.debugDescription)")
        me.tap()
        XCTAssert(app.buttons["Assigned to Me"].waitForExistence(timeout: 5), "Assign doesn't show who")
        field.typeText("\n")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'buy milk'")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 5), "not added")
        // The chips go once it's added (before looking at the row: a chip says "Assigned to" too).
        XCTAssert(app.buttons["chip:star"].waitForNonExistence(timeout: 5) && !app.buttons["chip:assign"].exists, "the chips stayed once added:\n\(app.debugDescription)")
        XCTAssert(app.buttons["Unstar"].waitForExistence(timeout: 5), "not starred:\n\(app.debugDescription)")
        XCTAssert(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Assigned to'")).firstMatch.waitForExistence(timeout: 5),
                  "not assigned:\n\(app.debugDescription)")
    }

    /// A search on the iPhone: what's typed in the lists' field is offered as pills; one taken opens the search with it,
    /// in the field, where Backspace and × take it out. Save Search… keeps it, and Save keeps a change to it.
    @MainActor func testASearchWithPillsIsKeptAndChanged() {
        let app = XCUIApplication()
        app.launchEnvironment = ["WX_SERVER_URL": Self.server, "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com", "WX_SIGN_IN_NAME": "Ann Avery", "WX_ROUTE": "home",
                                 "WX_ACTIONS": "new-list:Garden; add-to:Garden=Water the roses #plants; add-to:Garden=Fix the gate; star:Water the roses #plants"]
        app.launch()
        XCTAssert(element(app, "automation-done").waitForExistence(timeout: 60))
        let home = app.searchFields.firstMatch
        XCTAssert(home.waitForExistence(timeout: 10))
        home.tap()
        home.typeText("star")
        let starred = element(app, "offer:is:starred")
        XCTAssert(starred.waitForExistence(timeout: 5), "Starred isn't offered:\n\(app.debugDescription)")
        waitForStill(starred)
        keep(app, "offered")
        starred.tap()

        let field = app.textFields["query"].firstMatch
        XCTAssert(field.waitForExistence(timeout: 5), "the search didn't open:\n\(app.debugDescription)")
        XCTAssert(app.buttons["Remove Starred"].waitForExistence(timeout: 5), "no pill")
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard went away")
        XCTAssert(app.buttons["Water the roses #plants"].firstMatch.waitForExistence(timeout: 5), "the starred to-do isn't found:\n\(app.debugDescription)")
        XCTAssertFalse(app.buttons["Fix the gate"].exists)
        XCTAssertFalse(app.navigationBars.firstMatch.exists, "there's a bar above its name")

        // A second pill by Return, and Backspace takes it out again.
        field.typeText("#plants\n")
        XCTAssert(app.buttons["Remove #plants"].waitForExistence(timeout: 5), "Return didn't take the tag")
        keep(app, "two-pills")
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssert(app.buttons["Remove #plants"].waitForNonExistence(timeout: 5), "Backspace left the pill")

        // Kept with a name.
        element(app, "list-menu").tap()
        app.buttons["Save Search…"].firstMatch.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssert(name.waitForExistence(timeout: 5), "no name is asked")
        XCTAssertEqual(name.value as? String, "Starred")
        keep(app, "named")
        name.tap()
        name.typeText(" things")
        app.alerts.buttons["Save"].tap()
        XCTAssert(app.staticTexts["Starred things"].firstMatch.waitForExistence(timeout: 10), "the saved search didn't open:\n\(app.debugDescription)")

        // Changed, and saved again.
        field.tap()
        field.typeText("gate")
        let save = element(app, "query-save")
        XCTAssert(save.waitForExistence(timeout: 5), "a change offers no Save")
        keep(app, "changed")
        element(app, "query-clear").tap()
        XCTAssert(save.waitForNonExistence(timeout: 5), "undone, it still offers Save")
        app.buttons["Remove Starred"].tap()
        field.typeText("gate")
        XCTAssert(save.waitForExistence(timeout: 5))
        save.tap()
        XCTAssert(save.waitForNonExistence(timeout: 10), "saved, it still offers Save")
        XCTAssert(app.buttons["Fix the gate"].firstMatch.waitForExistence(timeout: 5), "it doesn't find the gate:\n\(app.debugDescription)")

        // In the lists, under the smart lists; a long press renames and deletes it.
        app.buttons["Back"].firstMatch.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Starred things'")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 5), "it isn't in the lists:\n\(app.debugDescription)")
        XCTAssertLessThan(row.frame.minY, app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Garden'")).firstMatch.frame.minY)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "back at the lists, their search is still open")
        waitForStill(row)
        keep(app, "kept")
        // The screen's edge goes back from a search too.
        row.tap()
        XCTAssert(field.waitForExistence(timeout: 5), "it didn't open")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssert(row.waitForExistence(timeout: 5) && field.waitForNonExistence(timeout: 5), "the edge didn't go back")
        waitForStill(row)
        row.press(forDuration: 1.2)
        app.buttons["Delete Saved Search…"].firstMatch.tap()
        XCTAssert(app.alerts.buttons["Delete"].waitForExistence(timeout: 5), "it isn't asked first")
        app.alerts.buttons["Delete"].tap()
        XCTAssert(row.waitForNonExistence(timeout: 10), "it's still in the lists")
    }

    /// A smart list's ⋯ ▸ Edit What It Shows… puts its pills in the field; Save keeps them, and Use Default takes them back.
    @MainActor func testChangingWhatASmartListShows() {
        let app = XCUIApplication()
        app.launchEnvironment = ["WX_SERVER_URL": Self.server, "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com", "WX_SIGN_IN_NAME": "Ann Avery", "WX_ROUTE": "smart:today",
                                 "WX_ACTIONS": "route:smart:today; add:Pay rent; add:Call mom; star:Call mom"]
        app.launch()
        waitForAutomation(app)
        let rent = app.buttons["Pay rent"].firstMatch
        XCTAssert(rent.waitForExistence(timeout: 10))
        element(app, "list-menu").tap()
        app.buttons["Edit What It Shows…"].firstMatch.tap()
        let field = app.textFields["query"].firstMatch
        XCTAssert(field.waitForExistence(timeout: 5) && app.buttons["Remove Due today"].waitForExistence(timeout: 5), "no field:\n\(app.debugDescription)")
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        let starred = element(app, "offer:is:starred")
        XCTAssert(starred.waitForExistence(timeout: 5), "Starred isn't offered")
        waitForStill(starred)
        starred.tap()
        XCTAssert(rent.waitForNonExistence(timeout: 5), "what it finds didn't change")
        keep(app, "smart")
        element(app, "query-save").tap()
        XCTAssert(field.waitForNonExistence(timeout: 10), "saved, the field stays")
        XCTAssert(app.textViews["addField"].firstMatch.waitForExistence(timeout: 5), "the add field isn't back:\n\(app.debugDescription)")
        XCTAssertFalse(rent.exists)
        element(app, "list-menu").tap()
        app.buttons["Use Default"].firstMatch.tap()
        XCTAssert(rent.waitForExistence(timeout: 10), "its own again, it doesn't show everything due")
    }

    /// A list's Back is at the bottom beside the add field (none at the top); typing a to-do,
    /// Back steps aside and an × puts the keyboard away.
    @MainActor func testTheListsBackIsAtTheBottom() {
        let app = launch()
        let back = app.buttons["Back"].firstMatch, stop = app.buttons["Stop writing"].firstMatch
        XCTAssert(back.waitForExistence(timeout: 10), "no Back:\n\(app.debugDescription)")
        let field = element(app, "addField")
        XCTAssert(back.frame.minY > app.frame.height / 2 && abs(back.frame.midY - field.frame.midY) < 4,
                  "Back isn't at the bottom beside the field: \(back.frame) \(field.frame)")
        XCTAssertFalse(app.navigationBars.buttons["Lists"].exists || app.navigationBars.buttons["BackButton"].exists, "still a Back at the top")
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        XCTAssert(stop.waitForExistence(timeout: 5) && back.waitForNonExistence(timeout: 5), "typing: Back stayed or no ×:\n\(app.debugDescription)")
        stop.tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "× didn't put the keyboard away")
        XCTAssert(back.waitForExistence(timeout: 5), "Back didn't come back")
        back.tap()
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Errands'")).firstMatch.waitForExistence(timeout: 5),
                  "Back didn't go to the sidebar:\n\(app.debugDescription)")
    }

    /// A long list scrolls: flicks up and down through 40 to-dos. (Scrolling
    /// doesn't run TasksView's body: the scroll position lives in RuledLinesBehind.)
    @MainActor func testScrollingALongList() {
        let app = XCUIApplication()
        let adds = "add-numbered:Long=thing|40"
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "list:Long",
            "WX_ACTIONS": "new-list:Long; " + adds,
        ]
        app.launch()
        waitForAutomation(app, timeout: 90)
        let first = app.buttons["thing 40"].firstMatch
        let long = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Long'")).firstMatch
        let deadline = Date().addingTimeInterval(90)
        while !first.exists, Date() < deadline {
            tapIfThere(long, in: app)
            _ = first.waitForExistence(timeout: 2)
        }
        XCTAssert(first.exists, "the list didn't open:\n\(app.debugDescription)")
        waitForQuiet(app)
        let list = app.collectionViews.firstMatch
        for _ in 0..<3 { list.swipeUp(velocity: .fast) }
        for _ in 0..<3 { list.swipeDown(velocity: .fast) }
        // How far a slow swipe goes depends on how busy the machine is.
        let last = app.buttons["thing 1"].firstMatch
        for _ in 0..<12 where !last.exists { list.swipeUp(velocity: .slow) }
        Thread.sleep(forTimeInterval: hold)
        XCTAssert(last.exists, "didn't reach the end")
    }

    /// How smoothly a long list scrolls, over flicks through 40 to-dos: Apple's
    /// scroll metric. On a phone it reports the hitch ratio (milliseconds of
    /// late frames per second of scrolling; under 5 is good); the simulator
    /// reports only how long the scroll took to settle.
    /// The numbers are in the log: grep "measured" "$(bin/test-server out)/ios-touch.log"
    @MainActor func testScrollPerformance() {
        let app = XCUIApplication()
        let adds = "add-numbered:Long=thing|40"
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "list:Long",
            "WX_ACTIONS": "new-list:Long; " + adds,
        ]
        app.launch()
        waitForAutomation(app, timeout: 90)
        let first = app.buttons["thing 40"].firstMatch
        let long = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Long'")).firstMatch
        let deadline = Date().addingTimeInterval(90)
        while !first.exists, Date() < deadline {
            tapIfThere(long, in: app)
            _ = first.waitForExistence(timeout: 2)
        }
        XCTAssert(first.exists, "the list didn't open:\n\(app.debugDescription)")
        waitForQuiet(app)
        let list = app.collectionViews.firstMatch
        let options = XCTMeasureOptions()
        options.invocationOptions = [.manuallyStop]
        options.iterationCount = 5
        measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric], options: options) {
            list.swipeUp(velocity: .fast)
            stopMeasuring()
            list.swipeDown(velocity: .fast)
        }
    }

    /// Settings ▸ Account.
    @MainActor private func openAccount(_ app: XCUIApplication) {
        app.buttons["Settings"].firstMatch.tap()
        let account = app.descendants(matching: .any)["settings-account"].firstMatch
        XCTAssert(account.waitForExistence(timeout: 10), "no Account in Settings:\n\(app.debugDescription)")
        account.tap()
        XCTAssert(app.navigationBars["Account"].waitForExistence(timeout: 10), "Account didn't open:\n\(app.debugDescription)")
    }

    /// Settings ▸ Account ▸ Sign Out asks, then goes back to the sign-in screen.
    @MainActor func testSignOut() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
        ]
        app.launch()
        // Your picture opens Settings.
        let settings = app.buttons["Settings"].firstMatch
        XCTAssert(settings.waitForExistence(timeout: 30), "not signed in:\n\(app.debugDescription)")
        openAccount(app)
        let signOut = app.buttons["Sign Out"].firstMatch
        let form = app.collectionViews.firstMatch
        var tries = 0
        while !(signOut.exists && signOut.isHittable), tries < 12 { form.swipeUp(); tries += 1 }
        XCTAssert(signOut.isHittable, "no Sign Out button:\n\(app.debugDescription)")
        signOut.tap()
        XCTAssert(app.staticTexts["Sign out?"].waitForExistence(timeout: 5), "it didn't ask:\n\(app.debugDescription)")
        app.buttons.matching(identifier: "Sign Out").allElementsBoundByIndex.last?.tap()
        XCTAssert(app.textFields["Email"].waitForExistence(timeout: 5), "still signed in after Sign Out:\n\(app.debugDescription)")
    }

    /// Settings ▸ Agents ▸ an agent: rename it on its page (Return), go back and open
    /// it again from the list, rename it again (the agent's page,
    /// pushed inside Settings, needs AgentsPaneModel in its environment). (The agent is
    /// made by launch automation: XCUITest loses the sheet once its Add menu is open.)
    @MainActor func testRenamingAnAgentAndItsSetupPrompt() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "app-settings",
            "WX_ACTIONS": "agents-pane:add=claude",
        ]
        app.launch()
        XCTAssert(element(app, "automation-done").waitForExistence(timeout: 60), "the app's launch didn't finish:\n\(app.debugDescription)")
        XCTAssert(app.navigationBars["Settings"].waitForExistence(timeout: 10), "Settings didn't open:\n\(app.debugDescription)")
        let agents = app.buttons["Agents"].firstMatch
        let form = app.collectionViews.firstMatch
        var tries = 0
        while !(agents.exists && agents.isHittable), tries < 12 { form.swipeUp(); tries += 1 }
        agents.tap()

        func open(_ name: String) {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            XCTAssert(row.waitForExistence(timeout: 15), "\(name) isn't in the list of agents:\n\(app.debugDescription)")
            row.tap()
        }
        func rename(to name: String) {
            let field = app.textFields["Name"].firstMatch
            XCTAssert(field.waitForExistence(timeout: 15), "no Name field on the agent's page:\n\(app.debugDescription)")
            field.tap()
            // To the end, then delete what's there.
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20))
            field.typeText(name + "\n")
            XCTAssertEqual(app.state, .runningForeground, "the app quit renaming the agent")
        }
        open("Claude")
        rename(to: "Helper")
        app.navigationBars["Agent"].buttons.firstMatch.tap()
        open("Helper")
        rename(to: "Scout")

        // Its page: the setup prompt, its lists and folders, and where it's connected (nothing yet).
        func shows(_ label: String) -> Bool {
            let found = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
            for _ in 0..<4 { guard !found.exists else { break }; form.swipeUp() }
            return found.exists
        }
        func shot(_ name: String) {
            if let dir = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] {
                try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            }
        }
        shot("agent")
        // Copy is above the prompt.
        let copy = app.buttons["agent-copy-watch-prompt"].firstMatch, prompt = app.staticTexts["agent-watch-prompt"].firstMatch
        for _ in 0..<4 { guard !(copy.exists && copy.isHittable && prompt.exists) else { break }; form.swipeUp() }
        XCTAssertEqual(copy.label, "Copy Setup Prompt", "no Copy Setup Prompt:\n\(app.debugDescription)")
        // (Its tap area is larger than the button.)
        XCTAssertLessThan(copy.frame.midY, prompt.frame.minY, "Copy isn't above the prompt")
        shot("agent-setup")
        XCTAssert(shows("It can't sign in? Make a token instead"), "no way to make a token instead:\n\(app.debugDescription)")
        XCTAssert(shows("Add to a List or Folder") || shows("It's on every list you can add it to"), "nothing adds it to a list:\n\(app.debugDescription)")
        XCTAssert(shows("Nothing yet."), "it doesn't say it's connected nowhere yet:\n\(app.debugDescription)")
        XCTAssertEqual(app.state, .runningForeground, "the app quit")
    }

    /// Share ▸ Add an Agent ▸ New Agent…: a name, then its page asks to add it to that list; Add, and it's on it.
    @MainActor func testANewAgentFromAListsShareSheet() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ACTIONS": "new-list:Harbour; make-agent:Helper; wait:500; route:list:Harbour",
            "WX_NO_ANIMATIONS": "1",
        ]
        app.launch()
        waitForAutomation(app)
        func shot(_ name: String) {
            if let dir = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] {
                try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            }
        }
        let share = app.buttons["Share"].firstMatch
        if !share.waitForExistence(timeout: 5) { app.buttons["List options"].firstMatch.tap(); app.buttons["Share…"].firstMatch.tap() } else { share.tap() }
        let add = app.descendants(matching: .any)["addAgent"].firstMatch
        XCTAssert(add.waitForExistence(timeout: 15), "no Add an Agent in the Share sheet:\n\(app.debugDescription)")
        shot("share")
        add.tap()
        let new = app.buttons["New Agent…"].firstMatch
        XCTAssert(new.waitForExistence(timeout: 10), "Add an Agent didn't open its menu:\n\(app.debugDescription)")
        XCTAssert(app.buttons["Helper"].exists, "the menu doesn't have your agent:\n\(app.debugDescription)")
        shot("share-menu")
        new.tap()
        let name = app.textFields["new-agent-name"].firstMatch
        XCTAssert(name.waitForExistence(timeout: 15), "New Agent… didn't open Add Agent:\n\(app.debugDescription)")
        name.tap()
        name.typeText("Robin")
        app.buttons["Add Agent"].firstMatch.tap()
        let copy = app.buttons["agent-copy-watch-prompt"].firstMatch
        XCTAssert(copy.waitForExistence(timeout: 20), "no setup prompt on the new agent's page:\n\(app.debugDescription)")
        shot("new-agent")
        let asked = app.staticTexts["agent-confirm-place"].firstMatch, yes = app.buttons["Add"].firstMatch
        // At the top of its page: no scrolling to find it.
        XCTAssert(yes.isHittable && asked.label.contains("Harbour"), "it doesn't ask to add it to Harbour:\n\(app.debugDescription)")
        shot("new-agent-asks")
        yes.tap()
        let on = app.buttons["Remove Robin from Harbour"].firstMatch
        for _ in 0..<4 { guard !on.waitForExistence(timeout: 5) else { break }; app.swipeUp() }
        XCTAssert(on.exists, "it isn't on Harbour:\n\(app.debugDescription)")
        shot("new-agent-on")
    }

    /// In a list with no agents, Who and typing @ offer yours, and ask first: Cancel adds nothing, Add
    /// puts it on the list and then assigns the to-do, or writes its name in the comment.
    @MainActor func testAnAgentIsOfferedInAListWithNone() {
        let app = launch(animations: false, then: "new-list:Garden; add-to:Garden=roses; make-agent:Helper; wait:500")
        func shot(_ name: String) {
            if let dir = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] {
                try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            }
        }
        func wait(_ element: XCUIElement, _ why: String) {
            XCTAssert(element.waitForExistence(timeout: 15), "\(why):\n\(app.debugDescription)")
        }
        let row = app.buttons["stamps"].firstMatch
        wait(row, "no to-do")
        row.tap()
        let offer = app.buttons["Add Helper…"].firstMatch, asked = app.alerts["Add Helper?"], who = app.buttons["Who"].firstMatch
        wait(who, "no Who")
        who.tap()
        wait(offer, "Who doesn't offer your agent")
        shot("agent-offer-who")
        offer.tap()
        wait(asked, "it didn't ask first")
        XCTAssert(asked.staticTexts["Add Helper to “Errands”? It can see and edit everything in this list."].exists, app.debugDescription)
        shot("agent-offer-asks")
        asked.buttons["Cancel"].tap()
        wait(who, "Cancel assigned it")

        // An @ offers it too; Add writes its name where the @ was.
        let comment = app.textViews["comment-text"].firstMatch
        wait(comment, "no comment box")
        comment.tap()
        comment.typeText("Hi @he")
        wait(offer, "@ doesn't offer your agent")
        shot("agent-offer-mention")
        offer.tap()
        wait(asked, "it didn't ask first")
        asked.buttons["Add"].tap()
        let written = app.descendants(matching: .any).matching(NSPredicate(format: "value BEGINSWITH 'Hi @Helper'")).firstMatch
        wait(written, "its name isn't in the comment")
        shot("agent-offer-mentioned")
    }

    // MARK: - The page's blocks

    /// Opens "stamps", whose page is "Before", a subtask "Buy milk", then "After".
    @MainActor func openPage(_ page: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            // Straight on the to-do: no list to find it in.
            "WX_ROUTE": "task:stamps",
            "WX_ACTIONS": "new-list:Errands; add-to:Errands=stamps; page:stamps=\(page ?? "Before\\n[ ] Buy milk\\nAfter"); route:task:stamps",
            "WX_NO_ANIMATIONS": "1",
        ]
        app.launch()
        waitForAutomation(app)
        if let page {
            let first = String(page.prefix { $0 != "\\" })
            XCTAssert(pageLine(app, first).waitForExistence(timeout: 30), "no \(first) on the page:\n\(app.debugDescription)")
        } else {
            XCTAssert(subtaskBlock(app).waitForExistence(timeout: 30), "no subtask on the page:\n\(app.debugDescription)")
        }
        waitForQuiet(app)
        return app
    }

    /// Waits until `element`'s frame stays the same for half a second (a keyboard that finished
    /// coming up, a row after the phone turned).
    @MainActor func waitForStill(_ element: XCUIElement, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        var last = element.frame, since = Date()
        let start = Date()
        while Date().timeIntervalSince(since) < 0.5, Date().timeIntervalSince(start) < timeout {
            usleep(100_000)
            let now = element.frame
            if now != last { (last, since) = (now, Date()) }
        }
        XCTAssert(Date().timeIntervalSince(since) >= 0.5, "still moving after \(Int(timeout)) s: \(last)", file: file, line: line)
    }

    /// Waits until nothing redraws for a second (the "draws" counts stay the same): the first
    /// sync has landed. A touch while the page is still being made can land on a view that goes
    /// (a hold on a subtask's box became a tap and completed it, full run Dec 22).
    @MainActor func waitForQuiet(_ app: XCUIApplication, timeout: TimeInterval = 15) {
        let draws = element(app, "draws")
        var last = draws.value as? String, since = Date()
        let start = Date()
        while Date().timeIntervalSince(since) < 1, Date().timeIntervalSince(start) < timeout {
            usleep(200_000)
            let now = draws.value as? String
            if now != last { (last, since) = (now, Date()) }
        }
        XCTAssert(Date().timeIntervalSince(since) >= 1, "still redrawing after \(Int(timeout)) s: \(last ?? "?")")
        print("quiet after \(String(format: "%.1f", Date().timeIntervalSince(start))) s: \(last ?? "?")")
    }

    /// A line of the page, by its words.
    @MainActor func pageLine(_ app: XCUIApplication, _ words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'page-line' AND label == %@", words)).firstMatch
    }

    /// Taps just after a line's words: the caret goes at its end.
    @MainActor func tapEnd(of line: XCUIElement) {
        line.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: 8, dy: 0)).tap()
    }

    /// Waits for the page to have these lines.
    @MainActor func expectLines(_ app: XCUIApplication, _ lines: [String], _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        while pageLines(app).lines != lines, Date() < deadline { usleep(200_000) }
        XCTAssertEqual(pageLines(app).lines, lines, what, file: file, line: line)
    }

    @MainActor func subtaskBlock(_ app: XCUIApplication) -> XCUIElement { element(app, "page-block:Buy milk") }

    /// A selection runs across the page's blocks: Select All takes the whole page, a handle dragged
    /// carries it over the subtask; Copy (as Markdown) and Paste make its blocks again, Backspace
    /// deletes it all at once, typing goes over it.
    @MainActor func testASelectionAcrossBlocks() {
        let app = openPage()
        func selection() -> String { (element(app, "page-end").value as? String) ?? "" }
        func menu(_ name: String, _ line: UInt = #line) {
            let item = app.menuItems[name].firstMatch
            XCTAssert(item.waitForExistence(timeout: 5), "no \(name) in the menu:\n\(app.debugDescription)", line: line)
            item.tap()
        }
        func expectSelection(_ want: String, _ what: String, _ line: UInt = #line) {
            let deadline = Date().addingTimeInterval(5)
            while selection() != want, Date() < deadline { usleep(200_000) }
            XCTAssertEqual(selection(), want, what, line: line)
        }
        let page = ["text:Before", "subtask:[ ] Buy milk", "text:After"]
        expectLines(app, page, "the page to start with")
        tapEnd(of: pageLine(app, "After"))
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        expectSelection("21,0", "the caret isn't at the page's end")
        sleep(1)
        tapEnd(of: pageLine(app, "After"))
        menu("Select All")
        expectSelection("0,21", "Select All didn't take the whole page")
        menu("Copy")
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeText("\n")
        app.typeKey("v", modifierFlags: .command)
        expectLines(app, page + page, "the page pasted after itself")
        // From the end up over the subtask: it goes, and the writing on both sides joins.
        for _ in 0..<2 { app.typeKey(.upArrow, modifierFlags: .shift) }
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        app.typeText("^")
        let deadline = Date().addingTimeInterval(5)
        while pageLines(app).lines.count != 4, Date() < deadline { usleep(200_000) }
        let left = pageLines(app).lines
        XCTAssertEqual(Array(left.prefix(3)), page, "the lines above the selection changed")
        XCTAssert(left.count == 4 && left[3].hasPrefix("text:Be") && left[3].hasSuffix("^"), "the selection didn't go: \(left)")
        // (The selection ends about two lines above the finger.)
        // A word, then its end handle dragged down past the subtask, into the writing after it.
        let before = pageLine(app, "Before"), after = pageLine(app, "After")
        before.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        expectSelection("0,6", "a double tap didn't take the word")
        before.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: 0, dy: 6))
            .press(forDuration: 0.3, thenDragTo: after.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: 30, dy: 45)),
                   withVelocity: .slow, thenHoldForDuration: 0.3)
        expectSelection("0,21", "the handle didn't carry the selection over the subtask")
        if let dir = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] {
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("page-selection.png"))
        }
        app.typeText("New")
        expectLines(app, ["text:New"] + left.suffix(1), "typing didn't go over the selection")
    }

    /// A selection grows up as well as down: a word's start handle dragged up over the subtask,
    /// into the writing before it (heard as a report: it could only be extended down).
    @MainActor func testASelectionGrowsUp() {
        let app = openPage()
        func selection() -> String { (element(app, "page-end").value as? String) ?? "" }
        func expectSelection(_ want: String, _ what: String, _ line: UInt = #line) {
            let deadline = Date().addingTimeInterval(5)
            while selection() != want, Date() < deadline { usleep(200_000) }
            XCTAssertEqual(selection(), want, what, line: line)
        }
        expectLines(app, ["text:Before", "subtask:[ ] Buy milk", "text:After"], "the page to start with")
        let before = pageLine(app, "Before"), after = pageLine(app, "After")
        tapEnd(of: after)
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        sleep(1)
        after.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        expectSelection("16,5", "a double tap didn't take the word")
        // The start handle's knob sits above the word's first letter.
        after.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: 0, dy: -6))
            .press(forDuration: 0.3, thenDragTo: before.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: -2, dy: -6)),
                   withVelocity: .slow, thenHoldForDuration: 0.3)
        if let dir = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] {
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("page-selection-up.png"))
        }
        expectSelection("0,21", "the start handle didn't carry the selection up over the subtask")
    }

    /// On a page longer than the screen, a selection handle held at the screen's edge scrolls the
    /// page and keeps growing: up from the top edge as down from the bottom one. Lines are
    /// "Line 01"…"Line 40", 8 characters each with their line break.
    @MainActor func longPageSelection(up: Bool) -> (selection: (start: Int, end: Int), visible: (first: Int, last: Int)) {
        let lines = (1...40).map { String(format: "Line %02d", $0) }
        let app = openPage(lines.joined(separator: "\\n"))
        func selection() -> (start: Int, end: Int) {
            let parts = ((element(app, "page-end").value as? String) ?? "").split(separator: ",").compactMap { Int($0) }
            return parts.count == 2 ? (parts[0], parts[0] + parts[1]) : (-1, -1)
        }
        let window = app.windows.firstMatch.frame
        // To the middle of the page, then a word there.
        let middle = pageLine(app, "Line 22")
        var tries = 0
        while (!middle.exists || middle.frame.midY > window.midY) && tries < 8 { app.swipeUp(velocity: .slow); tries += 1 }
        tapEnd(of: middle)
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        sleep(1)
        middle.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).doubleTap()
        let deadline = Date().addingTimeInterval(5)
        while selection().end - selection().start != 4, Date() < deadline { usleep(200_000) }
        XCTAssertEqual(selection().start, 21 * 8, "a double tap didn't take Line 22's first word")
        // The lines on the screen now, above the keyboard.
        let keyboardTop = app.keyboards.firstMatch.frame.minY
        let shown = lines.indices.filter { i in
            let f = pageLine(app, lines[i]).frame
            return f.minY >= window.minY + 90 && f.maxY <= keyboardTop
        }
        let visible = (first: shown.first ?? -1, last: shown.last ?? -1)
        let from = up ? middle.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: 0, dy: -6))
                      : middle.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 1)).withOffset(CGVector(dx: 14, dy: 6))
        let edge = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            .withOffset(CGVector(dx: middle.frame.minX + 20, dy: up ? window.minY + 100 : keyboardTop - 8))
        from.press(forDuration: 0.3, thenDragTo: edge, withVelocity: .slow, thenHoldForDuration: 4)
        if let dir = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] {
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("page-selection-\(up ? "up" : "down").png"))
        }
        return (selection(), visible)
    }

    @MainActor func testASelectionHandleAtTheTopScrollsUp() {
        let (selection, visible) = longPageSelection(up: true)
        XCTAssert(visible.first > 0, "the page didn't scroll to its middle (first line on screen: \(visible.first))")
        XCTAssertLessThan(selection.start, visible.first * 8, "held at the top, the start handle didn't scroll up past the lines on the screen (selection \(selection), lines \(visible))")
        XCTAssertEqual(selection.end, 21 * 8 + 4, "the selection's end moved")
    }

    @MainActor func testASelectionHandleAtTheBottomScrollsDown() {
        let (selection, visible) = longPageSelection(up: false)
        XCTAssert(visible.last < 39, "the page shows every line (last on screen: \(visible.last))")
        XCTAssertGreaterThan(selection.end, (visible.last + 1) * 8, "held at the bottom, the end handle didn't scroll down past the lines on the screen (selection \(selection), lines \(visible))")
        XCTAssertEqual(selection.start, 21 * 8, "the selection's start moved")
    }

    /// A subtask doesn't swipe (it got in the way of scrolling): a swipe across it either way shows
    /// no action and leaves the page as it was. Its menu is on its box (testLongPressMenuDeletesABlock).
    @MainActor func testASubtaskDoesntSwipe() {
        let app = openPage()
        let block = subtaskBlock(app)
        let row = pageLine(app, "Buy milk").coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        // (The to-do's own box is a Complete button too.)
        let completes = app.buttons.matching(identifier: "Complete").count
        row.withOffset(CGVector(dx: 260, dy: 0)).press(forDuration: 0.05, thenDragTo: row.withOffset(CGVector(dx: 100, dy: 0)))
        XCTAssertFalse(app.buttons["Delete"].firstMatch.waitForExistence(timeout: 2), "a swipe left showed Delete:\n\(app.debugDescription)")
        row.withOffset(CGVector(dx: 60, dy: 0)).press(forDuration: 0.05, thenDragTo: row.withOffset(CGVector(dx: 220, dy: 0)))
        waitForQuiet(app)
        XCTAssertEqual(app.buttons.matching(identifier: "Complete").count, completes, "a swipe right showed Complete:\n\(app.debugDescription)")
        XCTAssert(block.exists, "the subtask went")
        XCTAssertEqual(block.value as? String, "unchecked", "the subtask was completed")
        expectLines(app, ["text:Before", "subtask:[ ] Buy milk", "text:After"], "the page changed")
    }

    /// "[] " on an empty line makes the subtask's block at once (its box, the caret in its
    /// title), with no "[ ]" left in the writing; Return after a title starts the next one.
    @MainActor func testTypingASubtaskPrefixMakesTheBlockAtOnce() {
        let app = openPage()
        let after = pageLine(app, "After")
        XCTAssert(after.waitForExistence(timeout: 5), "no writing after the subtask:\n\(app.debugDescription)")
        tapEnd(of: after)
        app.typeText("\n[] ")
        let untitled = element(app, "page-block:")
        XCTAssert(untitled.waitForExistence(timeout: 5), "no subtask block after \"[] \":\n\(app.debugDescription)")
        XCTAssertFalse(app.textViews.matching(NSPredicate(format: "value CONTAINS '[ ]' OR value CONTAINS '[]'")).firstMatch.exists,
                       "the [ ] stayed in the writing:\n\(app.debugDescription)")
        // The caret is in its title: what's typed next is the subtask's.
        app.typeText("Stamps\n")
        XCTAssert(element(app, "page-block:Stamps").waitForExistence(timeout: 5), "the title didn't go in the subtask:\n\(app.debugDescription)")
        XCTAssert(element(app, "page-block:").waitForExistence(timeout: 5), "Return after a title didn't start the next subtask:\n\(app.debugDescription)")
        // Its title field has the caret (its row's name follows when the title is written).
        app.typeText("Envelopes")
        XCTAssert(pageLine(app, "Envelopes").waitForExistence(timeout: 5),
                  "the next subtask didn't take its title:\n\(app.debugDescription)")
    }

    /// The caret is drawn where the line's text starts: in a new subtask's title (beside its box),
    /// back at the page's edge on writing, on a new list line after its marker (TestFlight
    /// feedback, Dec 22: after Return the caret stayed at the edge, left of the new box).
    @MainActor func testTheCaretIsDrawnWhereItsLineStarts() {
        let app = openPage()
        let after = pageLine(app, "After")
        XCTAssert(after.waitForExistence(timeout: 5), "no writing after the subtask:\n\(app.debugDescription)")
        tapEnd(of: after)
        let caret = element(app, "page-caret")
        XCTAssert(caret.waitForExistence(timeout: 5), "no caret probe:\n\(app.debugDescription)")
        func drawnWhereItBelongs(_ step: String, file: StaticString = #filePath, line: UInt = #line) {
            // The caret's place after a change, once UIKit has drawn it.
            var value = ""
            let deadline = Date().addingTimeInterval(2)
            repeat {
                value = caret.value as? String ?? ""
                // Where its line starts, and over its letters (TestFlight feedback, Dec 22: in a
                // subtask it sat a line too high).
                let xs = value.split(separator: ",").compactMap { Int($0) }
                if xs.count == 6, abs(xs[0] - xs[1]) <= 2, abs(xs[2] - xs[4]) <= 3, abs(xs[3] - xs[5]) <= 3 { return }
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            } while Date() < deadline
            XCTFail("\(step): the caret is drawn at \(value) (x drawn, x it belongs, its top and bottom, its letters' top and bottom)", file: file, line: line)
        }
        drawnWhereItBelongs("at the end of writing")
        app.typeText("\n[] ")
        drawnWhereItBelongs("in a new subtask from [ ]")
        app.typeText("Stamps\n")
        drawnWhereItBelongs("in the next subtask, after Return")
        app.typeText("\n")
        drawnWhereItBelongs("on writing, after Return on an empty subtask")
        app.typeText("- ")
        drawnWhereItBelongs("on a new bullet")
        app.typeText("Milk\n")
        drawnWhereItBelongs("on the next bullet, after Return")
        app.typeText("\n")
        drawnWhereItBelongs("on writing, after Return on an empty bullet")
        app.typeText("> ")
        drawnWhereItBelongs("in a new quote")
        app.typeText("\n")
        drawnWhereItBelongs("on writing, after Return on an empty quote")
        // The keyboard's bar changes the caret's line where the caret is: the caret moves with
        // the line's start (the video: it stayed at the edge, left of the new box).
        func bar(_ name: String) {
            let button = app.buttons["bar:" + name]
            XCTAssert(button.waitForExistence(timeout: 5), "no \(name) on the keyboard's bar:\n\(app.debugDescription)")
            button.tap()
        }
        bar("Subtask")
        drawnWhereItBelongs("in a subtask from the keyboard's bar")
        app.typeText("Glue")
        drawnWhereItBelongs("after the bar's subtask's title")
        app.typeText("\n\n")
        bar("Bulleted List")
        drawnWhereItBelongs("on a bullet from the keyboard's bar")
        bar("Quote")
        drawnWhereItBelongs("on a quote from the keyboard's bar")
        bar("Numbered List")
        drawnWhereItBelongs("on a numbered line from the keyboard's bar")
        app.typeText("Tape")
        bar("Subtask")
        drawnWhereItBelongs("after the words of a line the bar made a subtask")
        app.typeText("\n\n")
        bar("Heading")
        drawnWhereItBelongs("on a heading from the keyboard's bar")
        app.typeText("Plans")
        drawnWhereItBelongs("after a heading's words")
    }

    /// Return after a subtask's title starts the next one with the keyboard staying up.
    @MainActor func testReturnInASubtaskKeepsTheKeyboard() {
        let app = openPage()
        let after = pageLine(app, "After")
        XCTAssert(after.waitForExistence(timeout: 5), "no writing after the subtask:\n\(app.debugDescription)")
        tapEnd(of: after)
        app.typeText("\n[] ")
        XCTAssert(element(app, "page-block:").waitForExistence(timeout: 5), "no subtask block after \"[] \":\n\(app.debugDescription)")
        let hides = element(app, "keyboard-hides")
        XCTAssert(hides.exists, "no keyboard counter:\n\(app.debugDescription)")
        let before = hides.value as? String
        app.typeText("Stamps\n")
        XCTAssert(element(app, "page-block:Stamps").waitForExistence(timeout: 5), "the title didn't go in the subtask:\n\(app.debugDescription)")
        app.typeText("Envelopes\n")
        XCTAssert(element(app, "page-block:Envelopes").waitForExistence(timeout: 5), "the next subtask didn't take its title:\n\(app.debugDescription)")
        app.typeText("Glue")
        XCTAssert(pageLine(app, "Glue").waitForExistence(timeout: 5),
                  "the third subtask didn't take its title:\n\(app.debugDescription)")
        XCTAssertEqual(hides.value as? String, before, "the keyboard went down (and came back) on Return")
    }

    /// A subtask added in another app (no block on the page yet): Return after its title
    /// starts the next subtask, the caret in it and the keyboard up.
    @MainActor func testReturnInASubtaskFromElsewhereAddsTheNext() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "WX_SERVER_URL": Self.server,
            "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
            "WX_ROUTE": "list:Errands",
            "WX_ACTIONS": "new-list:Errands; add-to:Errands=stamps; subtask:stamps=Buy milk",
            "WX_NO_ANIMATIONS": "1",
        ]
        app.launch()
        waitForAutomation(app)
        let errands = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Errands' OR label == 'Back to Errands'")).firstMatch
        let row = app.buttons["stamps"].firstMatch
        let deadline = Date().addingTimeInterval(60)
        while !row.exists, Date() < deadline {
            tapIfThere(errands, in: app)
            _ = row.waitForExistence(timeout: 2)
        }
        row.tap()
        let title = pageLine(app, "Buy milk")
        XCTAssert(title.waitForExistence(timeout: 30), "no subtask on the page:\n\(app.debugDescription)")
        func shot(_ name: String) {
            guard let folder = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] else { return }
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
        tapEnd(of: title)
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard:\n\(app.debugDescription)")
        shot("subtask-return-before")
        let hides = element(app, "keyboard-hides")
        let before = hides.value as? String
        app.typeText("\n")
        XCTAssert(element(app, "page-block:").waitForExistence(timeout: 5), "Return didn't start the next subtask:\n\(app.debugDescription)")
        app.typeText("Eggs")
        XCTAssert(pageLine(app, "Eggs").waitForExistence(timeout: 5),
                  "the next subtask didn't take its title:\n\(app.debugDescription)")
        shot("subtask-return-after")
        XCTAssertEqual(hides.value as? String, before, "the keyboard went down on Return")
        XCTAssert(pageLine(app, "Buy milk").exists, "the first subtask lost its title")
    }

    /// Long-press a block: its menu's Delete deletes it.
    @MainActor func testLongPressMenuDeletesABlock() {
        let app = openPage()
        let block = subtaskBlock(app)
        // On the box's side of the row (holding the title would select its words).
        block.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let delete = app.buttons["Delete"].firstMatch
        XCTAssert(delete.waitForExistence(timeout: 5), "no menu:\n\(app.debugDescription)")
        XCTAssert(app.buttons["Make a To-Do"].exists && app.buttons["Rename"].exists, "the subtask's menu is missing items:\n\(app.debugDescription)")
        delete.tap()
        XCTAssert(block.waitForNonExistence(timeout: 5), "the subtask is still on the page:\n\(app.debugDescription)")
    }

    /// Long-press a block: Move Up takes it above the writing before it (the
    /// menu still opens: no drag takes the long press).
    @MainActor func testLongPressMenuMovesABlockUp() {
        let app = openPage()
        let block = subtaskBlock(app)
        let before = pageLine(app, "Before")
        XCTAssert(before.waitForExistence(timeout: 5), "no writing before the subtask:\n\(app.debugDescription)")
        XCTAssert(block.frame.minY > before.frame.minY, "the subtask isn't below the writing to start with")
        block.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let up = app.buttons["Move Up"].firstMatch
        XCTAssert(up.waitForExistence(timeout: 5), "no Move Up in the menu:\n\(app.debugDescription)")
        XCTAssert(app.buttons["Move Down"].exists, "no Move Down in the menu (there's writing below):\n\(app.debugDescription)")
        up.tap()
        let moved = NSPredicate { _, _ in block.exists && before.exists && block.frame.minY < before.frame.minY }
        expectation(for: moved, evaluatedWith: nil)
        waitForExpectations(timeout: 5)
        // At the top now: no Move Up.
        block.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        XCTAssert(app.buttons["Move Down"].firstMatch.waitForExistence(timeout: 5), "no menu:\n\(app.debugDescription)")
        XCTAssertFalse(app.buttons["Move Up"].exists, "Move Up at the top")
    }

    /// Hold a block and drag it: it goes where it's dropped (here, onto the top
    /// half of the writing above it, so before it). The long press still opens
    /// the menu when the finger doesn't move (the test above).
    @MainActor func testDraggingABlockMovesIt() {
        let app = openPage()
        let block = subtaskBlock(app)
        let before = pageLine(app, "Before")
        XCTAssert(before.waitForExistence(timeout: 5), "no writing before the subtask:\n\(app.debugDescription)")
        XCTAssert(block.frame.minY > before.frame.minY, "the subtask isn't below the writing to start with")
        let from = block.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // Well to the right of the words, on their line's top half: a long press turns into a drag
        // only once the finger has moved a good way.
        let to = before.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.1)).withOffset(CGVector(dx: 110, dy: 0))
        // Moving as the block lifts: at 0.8 s the menu is just opening, and iOS sometimes keeps the finger for it.
        from.press(forDuration: 0.6, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.8)
        let deadline = Date().addingTimeInterval(5)
        while !(block.exists && before.exists && block.frame.minY < before.frame.minY), Date() < deadline { usleep(200_000) }
        XCTAssert(block.exists && before.exists && block.frame.minY < before.frame.minY, "the block didn't move:\n\(app.debugDescription)")
    }

    /// Backspace at the start of the line after a block selects the block
    /// (a ring); Backspace again deletes it.
    @MainActor func testBackspaceUnderASubtaskGoesToItsTitle() {
        // (A divider, link or file is selected by it instead: testThePageEditingRules.)
        let app = openPage()
        let after = pageLine(app, "After")
        XCTAssert(after.waitForExistence(timeout: 5), "no writing after the subtask:\n\(app.debugDescription)")
        // The caret at the end of "After", then Backspace back to the line's start.
        tapEnd(of: after)
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5))
        // Backspace on the emptied line: the line goes, the caret at the end of the title (no ring).
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        app.typeText("!")
        expectLines(app, ["text:Before", "subtask:[ ] Buy milk!"], "the caret isn't at the end of the subtask's title")
        XCTAssertEqual(pageLines(app).selected, "", "the subtask was selected")
        Thread.sleep(forTimeInterval: hold)
    }

    /// Every bottom bar is the system's bottom search field's size and place: the list's Back and add
    /// field and the to-do's Back, comment capsule and ⋯ are 48 tall (the search field's glass; its
    /// text field inside is 28), their middles on the search field's; the bars' outer edges 16 in, at
    /// least as wide as the rows (the search field, iOS's, stays 28 in). The × while writing is 48 too.
    /// (WX_TOUCH_SHOTS: a folder for a picture of each screen.)
    @MainActor func testTheBottomControlsAreOneHeight() {
        let app = launch()
        func frame(_ what: String, _ e: XCUIElement) -> CGRect {
            XCTAssert(e.waitForExistence(timeout: 10), "no \(what):\n\(app.debugDescription)")
            return e.frame
        }
        func shot(_ name: String) {
            guard let dir = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] else { return }
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        let listBack = frame("the list's Back", app.buttons["Back"].firstMatch)
        let add = frame("the add field", element(app, "addCapsule"))
        // The list's ⋯ ends its bar, as a to-do's does.
        let listMore = frame("the list's ⋯", app.buttons["list-menu"].firstMatch)
        shot("list")
        element(app, "addField").tap()
        let stop = frame("× while adding", app.buttons["Stop writing"].firstMatch)
        app.buttons["Stop writing"].firstMatch.tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "× didn't put the keyboard away")
        app.buttons["stamps"].firstMatch.tap()
        let back = frame("the to-do's Back", app.buttons["Back to Errands"].firstMatch)
        let comment = frame("the comment field", element(app, "comment-field"))
        let more = frame("⋯", element(app, "detail-more"))
        shot("detail")
        app.buttons["Back to Errands"].firstMatch.tap()
        XCTAssert(app.buttons["Back"].firstMatch.waitForExistence(timeout: 10), "not back in the list")
        app.buttons["Back"].firstMatch.tap()
        let search = frame("the search field", app.searchFields.firstMatch)
        shot("home")
        for (what, f) in [("the list's Back", listBack), ("the add field", add), ("the to-do's Back", back), ("the comment field", comment),
                          ("⋯", more), ("× while adding", stop)] {
            XCTAssertEqual(f.height, 48, accuracy: 0.5, "\(what) is \(f.height) tall")
        }
        for (what, f) in [("the list's Back", listBack), ("the add field", add), ("the to-do's Back", back), ("the comment field", comment), ("⋯", more)] {
            XCTAssertEqual(f.midY, search.midY, accuracy: 0.5, "\(what)'s middle is at \(f.midY), the search field's at \(search.midY)")
        }
        let width = app.windows.firstMatch.frame.width
        for (what, left, right) in [("the list's bar", listBack, listMore), ("the to-do's bar", back, more)] {
            XCTAssertEqual(left.minX, 16, accuracy: 0.5, "\(what) starts at \(left.minX), not 16 in")
            XCTAssertEqual(right.maxX, width - 16, accuracy: 0.5, "\(what) ends at \(right.maxX), not 16 from the right (\(width))")
        }
    }

    /// With the keyboard up, every × sits as far above the keyboard as the list's add field does, and
    /// on the middle line of the field beside it: adding a to-do, renaming the list, writing the page,
    /// the to-do's title. A comment's field sits there too, with no × beside it.
    /// (The keyboard's frame starts under its row of suggestions, 44 below what's drawn: the add
    /// field is 50 above it, 6 above the suggestions.)
    /// (WX_TOUCH_SHOTS: a folder for a picture of each.)
    @MainActor func testTheXSitsAsHighAsTheAddField() {
        let app = launch()
        let keyboard = app.keyboards.firstMatch, stop = app.buttons["Stop writing"].firstMatch
        func shot(_ name: String) {
            guard let dir = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] else { return }
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        /// Writes in `field` (tapped, or double-tapped), and returns how far above the keyboard the ×
        /// and `beside` (if any) end, and the ×'s middle and `beside`'s; then × puts the keyboard away.
        func gaps(_ what: String, _ field: XCUIElement, doubleTap: Bool = false, beside: XCUIElement? = nil) -> (x: CGFloat, field: CGFloat?, xMid: CGFloat, fieldMid: CGFloat?) {
            XCTAssert(field.waitForExistence(timeout: 10), "no \(what):\n\(app.debugDescription)")
            shot("before-" + what.replacingOccurrences(of: " ", with: "-"))
            if doubleTap { field.doubleTap() } else { field.tap() }
            XCTAssert(keyboard.waitForExistence(timeout: 5) && stop.waitForExistence(timeout: 5), "no keyboard and × for \(what):\n\(app.debugDescription)")
            // Once the keyboard has finished coming up.
            waitForStill(keyboard)
            let top = keyboard.frame.minY, x = stop.frame, b = beside?.frame
            print("keyboard-gap \(what): keyboard \(top), × \(x), beside \(String(describing: b))")
            shot(what.replacingOccurrences(of: " ", with: "-"))
            stop.tap()
            XCTAssert(keyboard.waitForNonExistence(timeout: 5), "× didn't put the keyboard away (\(what))")
            // The ×'s bottom from its middle: over the page and the title, its accessibility frame stays
            // the size it grew from (its transition scales it from its middle), though it's drawn 48.
            return (top - (x.midY + 24), b.map { top - $0.maxY }, x.midY, b?.midY)
        }
        let add = gaps("adding", element(app, "addField"), beside: element(app, "addCapsule"))
        let addGap = try! XCTUnwrap(add.field)
        var all = [("adding", add), ("renaming the list", gaps("renaming the list", element(app, "listTitleField"), doubleTap: true))]
        app.buttons["stamps"].firstMatch.tap()
        XCTAssert(app.buttons["Back to Errands"].firstMatch.waitForExistence(timeout: 10), "the to-do didn't open")
        // A comment's field has no × beside it: a tap above it puts the keyboard away.
        element(app, "comment-text").tap()
        XCTAssert(keyboard.waitForExistence(timeout: 5), "no keyboard for a comment")
        waitForStill(keyboard)
        shot("a-comment")
        XCTAssertFalse(stop.exists, "a × beside a comment's field")
        // Its Send is on its middle line (the field's own frame, for VoiceOver, is larger than the 48 drawn).
        XCTAssertEqual(keyboard.frame.minY - (app.buttons["Send"].firstMatch.frame.midY + 24), addGap, accuracy: 0.5, "writing a comment, its field isn't as far above the keyboard as the add field")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        XCTAssert(keyboard.waitForNonExistence(timeout: 5), "a tap above a comment didn't put the keyboard away")
        all += [("the page", gaps("the page", element(app, "page-end"), beside: element(app, "page-bar"))),
                ("the title", gaps("the title", element(app, "detail-title")))]
        for (what, g) in all {
            XCTAssertEqual(g.x, addGap, accuracy: 0.5, "writing \(what), the × is \(g.x) above the keyboard; the add field \(addGap)")
            if let field = g.field { XCTAssertEqual(field, addGap, accuracy: 0.5, "writing \(what), its field is \(field) above the keyboard; the add field \(addGap)") }
            if let mid = g.fieldMid { XCTAssertEqual(g.xMid, mid, accuracy: 0.5, "writing \(what), the × isn't on its field's middle line") }
        }
        // The page's block buttons are in a capsule beside the × (as the add field is), not under it.
        element(app, "page-end").tap()
        let bar = element(app, "page-bar")
        XCTAssert(bar.waitForExistence(timeout: 5) && stop.waitForExistence(timeout: 5), "no bar and × above the keyboard for the page")
        XCTAssertEqual(stop.frame.minX - bar.frame.maxX, 10, accuracy: 0.5, "the page's bar ends at \(bar.frame.maxX), the × starts at \(stop.frame.minX)")
        stop.tap()
    }

    // MARK: - Writing on the page: the editing rules

    /// The page as drawn, a line per thing (as the Mac's check reports it): "text:…", "heading:…",
    /// "bullet:…" (the other styles too), "subtask:[ ] …", "divider", "block:<name>" (a link or a
    /// file); blank lines of writing left out. And the block selected (its ring), by name.
    /// The page's lines as the app lists them for automation ("page-lines": "text:…", "bullet:…",
    /// "subtask:[ ] …", "divider", "block:<name>"), and the block selected.
    @MainActor func pageLines(_ app: XCUIApplication) -> (lines: [String], selected: String) {
        let dump = (element(app, "page-lines").value as? String) ?? ""
        var lines = dump.components(separatedBy: "\n")
        let selected = lines.last.map { String($0.dropFirst("selected=".count)) } ?? ""
        lines.removeLast()
        return (lines, selected)
    }


    /// The editing rules (docs/architecture.md, "Writing on the page"; WxCore's PageKeys and
    /// fixtures/pages.json `keys` prove each one): here, that the iPhone's keys reach them, typed
    /// on the keyboard. One to-do per case; a "^" typed last shows where the caret was left. Every
    /// case runs; the failures are listed together. (WX_TOUCH_SHOTS: a folder for a picture of each.)
    @MainActor func testThePageEditingRules() {
        let delete = XCUIKeyboardKey.delete.rawValue
        // (name, what's typed: "⌫" a Backspace, "@start:<line>" a tap at the start of a line of writing,
        //  "@end:<line>" at its end; the lines drawn; the block selected)
        // The rules themselves are checked in the app's unit tests (PageEditorTests, in seconds);
        // these few prove real keys reach them.
        let all: [(String, [String], [String], String)] = [
            // (Each piece typed when the one before it has landed: a key that makes a block moves the
            //  caret to another field, as a person sees before typing on.)
            ("backspace-under-subtask", ["[ ] ", "Buy milk", "\n", "\n", "⌫", "^"], ["subtask:[ ] Buy milk^"], ""),
            ("return-empty-middle-item", ["- ", "One\nTwo", "@end:One", "\n", "\n", "^"], ["bullet:One", "text:^", "bullet:Two"], ""),
            ("dashes-make-a-divider", ["Intro\n--", "-", "^"], ["text:Intro", "divider", "text:^"], ""),
            ("return-on-empty-subtask", ["[ ] ", "Pack", "\n", "\n", "^"], ["subtask:[ ] Pack", "text:^"], ""),
        ]
        // WX_RULES_ONLY=name,name: just those.
        let only = ProcessInfo.processInfo.environment["WX_RULES_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        let cases = all.filter { only?.contains($0.0) ?? true }
        var failed: [String] = []
        // Each case on its own: the app opened straight on a new to-do of its own (nothing left
        // from the case before, no list to scroll to find it).
        for (name, keys, expected, selected) in cases {
            let app = XCUIApplication()
            app.launchEnvironment = [
                "WX_SERVER_URL": Self.server,
                "WX_SIGN_IN_EMAIL": "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com",
                "WX_ROUTE": "task:\(name)",
                "WX_ACTIONS": "new-list:Rules; add-to:Rules=\(name); route:task:\(name)",
            ]
            app.launch()
            waitForAutomation(app, timeout: 90)
            let end = element(app, "page-end")
            XCTAssert(end.waitForExistence(timeout: 10), "no page to write on (\(name)):\n\(app.debugDescription)")
            end.tap()
            XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard for the page (\(name))")
            for key in keys {
                if key == "⌫" {
                    app.typeText(delete)
                } else if key.hasPrefix("@start:") || key.hasPrefix("@end:") {
                    // A tap at the start (or the end) of the line of writing that reads so.
                    let atEnd = key.hasPrefix("@end:")
                    let line = String(key.drop { $0 != ":" }.dropFirst())
                    let found = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'page-line' AND label == %@", line)).firstMatch
                    guard found.exists else { failed.append("\(name): no line \(line)"); continue }
                    // The line's words start at its left: a tap just inside them (or after the last one).
                    found.coordinate(withNormalizedOffset: CGVector(dx: atEnd ? 1 : 0, dy: 0.5)).withOffset(CGVector(dx: atEnd ? 8 : 1, dy: 0)).tap()
                } else {
                    app.typeText(key)
                }
            }
            // The page as it reads once the last key has landed (no fixed wait).
            var (lines, sel) = pageLines(app)
            let deadline = Date().addingTimeInterval(5)
            while (lines != expected || sel != selected), Date() < deadline {
                Thread.sleep(forTimeInterval: 0.2)
                (lines, sel) = pageLines(app)
            }
            if let dir = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] {
                try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("rules-\(name).png"))
            }
            if lines != expected || sel != selected {
                failed.append("\(name): draws \(lines) selected \(sel.debugDescription) (expected \(expected) selected \(selected.debugDescription))")
            }
            print("page rule \(name): \(lines) selected \(sel.debugDescription)")
            app.terminate()
        }
        XCTAssert(failed.isEmpty, "\n  " + failed.joined(separator: "\n  "))
    }

    // ── Sign-in links (SignInLinks.swift) ──

    /// The server's API, as another device or a browser would ask it.
    func ask(_ path: String, token: String? = nil, _ body: [String: String] = [:]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: Self.server + "/api/" + path)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(body)
        let (data, _) = try await URLSession.shared.data(for: request)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// A new person, and the app button's link from the page of a sign-in link of theirs.
    func personWithLink(_ name: String) async throws -> (email: String, link: URL) {
        let email = "\(name)-\(UUID().uuidString.prefix(8).lowercased())@example.com"
        let me = try await ask("dev/session", ["email": email, "name": name.capitalized])
        return (email, try await appLink(userID: try XCTUnwrap(me["user_id"] as? String), token: try XCTUnwrap(me["token"] as? String)))
    }

    func appLink(userID: String, token: String) async throws -> URL {
        let made = try await ask("users/\(userID)/sign_in_code", token: token)
        let page = try XCTUnwrap(made["link"] as? String)
        var request = URLRequest(url: URL(string: page)!)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        let html = String(decoding: try await URLSession.shared.data(for: request).0, as: UTF8.self)
        let href = try XCTUnwrap(html.firstMatch(of: /id="open-app" href="([^"]+)"/)).1
        return try XCTUnwrap(URL(string: href.replacingOccurrences(of: "&amp;", with: "&")))
    }

    /// Opens a link as a tap on it in another app does, answering iOS's own "Open in Wxnderlist?".
    @MainActor func openLink(_ url: URL, until element: XCUIElement) {
        XCUIDevice.shared.system.open(url)
        let open = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"].firstMatch
        let deadline = Date().addingTimeInterval(20)
        while !element.exists && Date() < deadline {
            if open.exists { open.tap() }
            _ = element.waitForExistence(timeout: 0.5)
        }
    }

    @MainActor func keepPicture(_ app: XCUIApplication, _ name: String) {
        if let dir = ProcessInfo.processInfo.environment["WX_TOUCH_SHOTS"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    var serverName: String { URL(string: Self.server).map { "\($0.host() ?? ""):\($0.port ?? 0)" } ?? "" }

    /// Signed out: the link asks, with the server and the email; No does nothing, Yes signs in.
    @MainActor func testASignInLinkSignedOut() async throws {
        let (email, link) = try await personWithLink("ann")
        let app = XCUIApplication()
        app.launchEnvironment = Self.signedOut
        app.launch()
        XCTAssert(app.buttons["Email Me a Code"].firstMatch.waitForExistence(timeout: 30), "not the sign-in screen:\n\(app.debugDescription)")

        let question = app.alerts.containing(NSPredicate(format: "label CONTAINS %@", "Sign in to \(serverName) as \(email)?")).firstMatch
        openLink(link, until: question)
        XCTAssert(question.exists, "no question:\n\(app.debugDescription)")
        keepPicture(app, "link-question-signed-out")
        question.buttons["Cancel"].tap()
        XCTAssert(question.waitForNonExistence(timeout: 5))
        XCTAssert(app.buttons["Email Me a Code"].firstMatch.exists, "Cancel left the sign-in screen")

        openLink(link, until: question)
        question.buttons["Sign In"].tap()
        XCTAssert(app.buttons["Inbox"].firstMatch.waitForExistence(timeout: 30), "not signed in:\n\(app.debugDescription)")

        // Used: it says so, and Ann stays signed in.
        let problem = app.alerts["Couldn’t sign in with that link"].firstMatch
        openLink(link, until: problem)
        XCTAssert(problem.staticTexts.element(matching: NSPredicate(format: "label CONTAINS 'already used'")).exists, "\(app.debugDescription)")
        problem.buttons["OK"].tap()
        XCTAssert(app.buttons["Inbox"].firstMatch.exists)
    }

    /// Signed in already, with Settings up: another account's link asks over it. No keeps
    /// everything; Yes sends what's there, then it's the other account.
    @MainActor func testASignInLinkSignedIn() async throws {
        let mine = "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com"
        let app = XCUIApplication()
        app.launchEnvironment = ["WX_SERVER_URL": Self.server, "WX_SIGN_IN_EMAIL": mine, "WX_ROUTE": "home", "WX_ACTIONS": "new-list:Packing"]
        app.launch()
        waitForHome(app)
        let packing = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Packing'")).firstMatch
        XCTAssert(packing.waitForExistence(timeout: 10), "no Packing:\n\(app.debugDescription)")

        // My own account's: nothing to do.
        let me = try await ask("dev/session", ["email": mine])
        let already = app.alerts["You're already signed in"].firstMatch
        openLink(try await appLink(userID: try XCTUnwrap(me["user_id"] as? String), token: try XCTUnwrap(me["token"] as? String)), until: already)
        XCTAssert(already.exists, "\(app.debugDescription)")
        already.buttons["OK"].tap()

        let (email, link) = try await personWithLink("bob")
        app.buttons["Settings"].firstMatch.tap()
        XCTAssert(app.navigationBars["Settings"].firstMatch.waitForExistence(timeout: 10), "no Settings:\n\(app.debugDescription)")
        let question = app.alerts["Switch accounts?"].firstMatch
        openLink(link, until: question)
        XCTAssert(question.exists, "no question over Settings:\n\(app.debugDescription)")
        XCTAssert(question.staticTexts.element(matching: NSPredicate(format: "label CONTAINS %@", "signs in to \(serverName) as \(email)")).exists, "it doesn't say the server and the email:\n\(app.debugDescription)")
        keepPicture(app, "link-question-switch")
        question.buttons["Cancel"].tap()
        XCTAssert(app.navigationBars["Settings"].firstMatch.waitForExistence(timeout: 5), "Cancel closed Settings")

        openLink(link, until: question)
        question.buttons["Sign Out and Switch"].tap()
        XCTAssert(app.buttons["Inbox"].firstMatch.waitForExistence(timeout: 30), "not signed in:\n\(app.debugDescription)")
        XCTAssert(packing.waitForNonExistence(timeout: 10), "the last account's list is still here")
    }

    /// Settings ▸ Account ▸ Add a Device: a QR code, a link to share and a code.
    @MainActor func testAddADevice() {
        let app = XCUIApplication()
        app.launchEnvironment = ["WX_SERVER_URL": Self.server, "WX_SIGN_IN_EMAIL": "ann@example.com", "WX_ROUTE": "home", "WX_ACTIONS": "wait:1"]
        app.launch()
        waitForHome(app)
        openAccount(app)
        let add = app.buttons["add-device"].firstMatch
        // Below the devices already signed in (the form makes rows as they're scrolled to).
        for _ in 0..<12 { guard !(add.waitForExistence(timeout: 1) && add.isHittable) else { break }; app.swipeUp() }
        XCTAssert(add.exists, "no Add a Device:\n\(app.debugDescription)")
        add.tap()
        XCTAssert(app.images["QR code of the sign-in link"].firstMatch.waitForExistence(timeout: 10), "no QR code:\n\(app.debugDescription)")
        XCTAssert(app.buttons["Share the Link"].firstMatch.exists)
        keepPicture(app, "add-a-device")
    }

    /// "Use another server…": one field for the address, ready to type in. While it's there signing in
    /// never goes to our server, and what's offered is what the typed server has (here: no Apple, no
    /// guests, no email). "Use Wxnderlist" goes back.
    @MainActor func testUseAnotherServer() throws {
        let stub = try OptionsServer(#"{"apple":false,"apple_web":false,"email_codes":false,"new_accounts":false,"try_without_account":false}"#)
        defer { stub.stop(); XCUIDevice.shared.appearance = .light }
        let app = XCUIApplication()
        app.launchEnvironment = Self.signedOut
        app.launch()
        let more = app.buttons["use-another-server"].firstMatch
        XCTAssert(more.waitForExistence(timeout: 30), "\(app.debugDescription)")
        let address = app.textFields["server-address"].firstMatch
        XCTAssertFalse(address.exists, "an address field before it's asked for")
        for (style, name) in [(XCUIDevice.Appearance.dark, "dark"), (.light, "light")] {
            XCUIDevice.shared.appearance = style
            sleep(1)
            keepPicture(app, "server/ios-after-normal-\(name)")
        }
        more.tap()
        XCTAssert(address.waitForExistence(timeout: 5), "\(app.debugDescription)")
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the field isn't ready to type in")
        XCTAssertEqual(address.value as? String, "", "the field isn't empty")
        XCTAssertEqual(address.placeholderValue, "wx.example.com")
        for (style, name) in [(XCUIDevice.Appearance.dark, "dark"), (.light, "light")] {
            XCUIDevice.shared.appearance = style
            sleep(1)
            keepPicture(app, "server/ios-after-another-\(name)")
        }

        // An email and no address: it says what's missing.
        let email = app.textFields["Email"].firstMatch
        email.tap()
        email.typeText("ann@example.com")
        app.buttons["Email Me a Code"].firstMatch.tap()
        let problem = app.staticTexts["server-problem"].firstMatch
        XCTAssert(problem.waitForExistence(timeout: 5), "it doesn't say the address is missing:\n\(app.debugDescription)")
        XCTAssert(problem.label.contains("Type your server's address first"), problem.label)
        keepPicture(app, "server/ios-after-missing")

        address.typeText("localhost:\(stub.port)")
        XCTAssert(app.staticTexts["no-email"].firstMatch.waitForExistence(timeout: 10), "it doesn't say the server sends no email:\n\(app.debugDescription)")
        XCTAssertFalse(problem.exists, "the old problem is still there")
        XCTAssertFalse(app.buttons["Sign in with Apple"].firstMatch.exists, "the Apple button is still there")
        XCTAssertFalse(app.buttons["Try It Without an Account"].firstMatch.exists)
        XCTAssertFalse(app.buttons["Email Me a Code"].firstMatch.exists)
        XCTAssert(app.textFields["Code from another device"].firstMatch.exists)
        XCTAssert(app.buttons["Sign In"].firstMatch.exists)
        keepPicture(app, "server/ios-after-no-email")

        let back = app.buttons["use-ours"].firstMatch
        for _ in 0..<4 { guard !back.isHittable else { break }; app.swipeUp() }
        back.tap()
        XCTAssert(address.waitForNonExistence(timeout: 5))
        XCTAssert(app.buttons["Email Me a Code"].firstMatch.waitForExistence(timeout: 5), "not our server's screen:\n\(app.debugDescription)")
    }

    /// Typed without http://, a server at home is found and signed in to; next time it's offered, and
    /// Settings ▸ Account ▸ Server ▸ Sign In to Another Server… opens with the field showing.
    @MainActor func testSigningInToAnotherServer() async throws {
        let email = "touch-\(UUID().uuidString.prefix(8).lowercased())@example.com"
        _ = try await ask("dev/session", ["email": email, "name": "Ann"])
        let app = XCUIApplication()
        app.launchEnvironment = Self.signedOut
        app.launch()
        let more = app.buttons["use-another-server"].firstMatch
        XCTAssert(more.waitForExistence(timeout: 30), "\(app.debugDescription)")
        more.tap()
        let address = app.textFields["server-address"].firstMatch
        XCTAssert(address.waitForExistence(timeout: 5))
        address.typeText(serverName + "\n")
        app.textFields["Email"].firstMatch.typeText(email)
        app.buttons["Email Me a Code"].firstMatch.tap()
        // A development server fills the code in.
        let signIn = app.buttons["Sign In"].firstMatch
        XCTAssert(signIn.waitForExistence(timeout: 20), "no code step:\n\(app.debugDescription)")
        signIn.tap()
        XCTAssert(app.buttons["Inbox"].firstMatch.waitForExistence(timeout: 30), "not signed in:\n\(app.debugDescription)")

        openAccount(app)
        let server = app.buttons["server"].firstMatch
        for _ in 0..<15 { guard !(server.exists && server.isHittable) else { break }; app.swipeUp() }
        server.tap()
        let switchServer = app.buttons["Sign In to Another Server…"].firstMatch
        XCTAssert(switchServer.waitForExistence(timeout: 5), "\(app.debugDescription)")
        switchServer.tap()
        app.buttons["Sign Out and Switch"].firstMatch.tap()
        XCTAssert(address.waitForExistence(timeout: 10), "the address field isn't there:\n\(app.debugDescription)")
        let last = app.buttons["last-server"].firstMatch
        XCTAssert(last.waitForExistence(timeout: 5), "the server used before isn't offered:\n\(app.debugDescription)")
        XCTAssertEqual(last.label, "http://" + serverName)
        keepPicture(app, "server/ios-after-last-server")
        last.tap()
        XCTAssertEqual(address.value as? String, "http://" + serverName)
    }

    /// What the App Store's reviewer is told to do: Try It Without an Account, the Welcome list's to-dos,
    /// one of their own, then Settings ▸ Account ▸ Delete Account, which asks once (there's no email to send a code to).
    /// `WX_CONFIGURATION=Release bin/ios-touch TouchTests/testTheReviewersPath` does it with a release
    /// build, freshly installed, on the hosted server.
    @MainActor func testTheReviewersPath() {
        let app = XCUIApplication()
        let released = Self.server == "hosted"
        if !released { app.launchEnvironment = Self.signedOut }
        app.launch()
        if !released {
            let another = app.buttons["use-another-server"].firstMatch
            XCTAssert(another.waitForExistence(timeout: 30), "not the sign-in screen:\n\(app.debugDescription)")
            another.tap()
            let address = app.textFields["server-address"].firstMatch
            XCTAssert(address.waitForExistence(timeout: 5))
            address.typeText(serverName + "\n")
        }
        let tryIt = app.buttons["Try It Without an Account"].firstMatch
        XCTAssert(tryIt.waitForExistence(timeout: 30), "it doesn't offer trying it without an account:\n\(app.debugDescription)")
        if released { XCTAssert(tryIt.isHittable, "trying it without an account is off the screen:\n\(app.debugDescription)") }
        keepPicture(app, "review-1-sign-in")
        for _ in 0..<4 { guard !tryIt.isHittable else { break }; app.swipeUp() }
        tryIt.tap()

        // In, with the Welcome list in the lists.
        XCTAssert(app.buttons["Settings"].firstMatch.waitForExistence(timeout: 30), "not signed in:\n\(app.debugDescription)")
        let welcome = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Welcome to Wxnderlist'")).firstMatch
        XCTAssert(welcome.waitForExistence(timeout: 30), "no Welcome list:\n\(app.debugDescription)")
        keepPicture(app, "review-2-lists")
        welcome.tap()
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Complete a to-do by ticking its box'")).firstMatch
        XCTAssert(first.waitForExistence(timeout: 15), "the Welcome list has no to-dos:\n\(app.debugDescription)")
        let add = element(app, "addField")
        add.tap()
        add.typeText("Buy milk\n")
        let milk = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Buy milk'")).firstMatch
        XCTAssert(milk.waitForExistence(timeout: 10), "the new to-do isn't in the list:\n\(app.debugDescription)")
        keepPicture(app, "review-3-welcome")

        // A fresh start: still in, and the account can go.
        app.terminate()
        app.launchEnvironment = [:]
        app.launch()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssert(settings.waitForExistence(timeout: 30), "not signed in, or not at the lists, after a fresh start:\n\(app.debugDescription)")
        openAccount(app)
        XCTAssert(app.staticTexts["Keep your lists"].firstMatch.waitForExistence(timeout: 10), "Account doesn't offer keeping the lists:\n\(app.debugDescription)")
        keepPicture(app, "review-4-account")
        let delete = app.buttons["Delete Account"].firstMatch
        for _ in 0..<12 { guard !(delete.exists && delete.isHittable) else { break }; app.swipeUp() }
        delete.tap()
        XCTAssert(app.staticTexts["Delete your account?"].firstMatch.waitForExistence(timeout: 5), "it didn't ask:\n\(app.debugDescription)")
        keepPicture(app, "review-5-delete")
        // The question's button; the page's is the other with these words.
        app.buttons.matching(identifier: "Delete Account").allElementsBoundByIndex.last?.tap()
        XCTAssert(app.textFields["Email"].firstMatch.waitForExistence(timeout: 30) && settings.waitForNonExistence(timeout: 5),
                  "not back at the sign-in screen:\n\(app.debugDescription)")
        keepPicture(app, "review-6-gone")
    }

    /// The home screen, once launch-time automation is done.
    @MainActor func waitForHome(_ app: XCUIApplication) {
        XCTAssert(element(app, "automation-done").waitForExistence(timeout: 60),
                  "the app's automation didn't finish (stopped at \(element(app, "automation-step").value ?? "?")):\n\(app.debugDescription)")
    }

    /// How long to keep a screen up at the end, for screenshots from outside (WX_TOUCH_HOLD; none otherwise).
    var hold: TimeInterval { Double(ProcessInfo.processInfo.environment["WX_TOUCH_HOLD"] ?? "") ?? 0 }
}

/// A server that answers every request with one JSON body.
final class OptionsServer: @unchecked Sendable {
    private let listener: NWListener
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init(_ body: String) throws {
        listener = try NWListener(using: .tcp, on: .any)
        let reply = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .global())
        _ = ready.wait(timeout: .now() + 5)
    }

    func stop() { listener.cancel() }
}

extension XCUIElement {
    /// Waits until the element's accessibility value is `value`.
    func waitForValue(_ value: String, timeout: TimeInterval = 5) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: self)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
