import XCTest

/// Real touches in a list's chat (docs/features.md, "Chat"): what automation can't show there is where a tap or a long
/// press on a bubble goes, and where the messages are while the keyboard comes and goes.
///
///     bin/ios-touch TouchTests/testTheChatOpensFromTheFaces
///     WX_SIMULATOR="Wx Test iPad" bin/ios-touch TouchTests/testTheChatOverItsListOnAnIPad
extension TouchTests {
    /// Ann's "Weekend trip", with Ben on it; Ann is who the app signs in.
    struct Trip {
        let list: String, email: String, ann: String, ben: String
        /// The to-dos' ids, by title.
        let tasks: [String: String]
    }

    /// Ids in the order they're made, as the apps make them (UUIDv7).
    private func id() -> String {
        Thread.sleep(forTimeInterval: 0.002)
        let time = String(format: "%012llx", UInt64(Date().timeIntervalSince1970 * 1000)), random = UUID().uuidString.lowercased().dropFirst(15)
        return "\(time.prefix(8))-\(time.suffix(4))-7\(random)"
    }

    @discardableResult private func add(_ kind: String, as token: String, _ row: [String: String]) async throws -> [String: Any] {
        let answer = try await ask(kind, token: token, row.merging(["id": row["id"] ?? id()]) { $1 })
        return try XCTUnwrap(answer["object"] as? [String: Any], "the server didn't take \(kind) \(row): \(answer)")
    }

    func trip() async throws -> Trip {
        let tag = UUID().uuidString.prefix(8).lowercased(), list = id()
        func person(_ name: String) async throws -> (email: String, token: String) {
            let email = "\(name.prefix(3).lowercased())-\(tag)@example.com"
            let session = try await ask("dev/session", ["email": email, "name": name])
            return (email, try XCTUnwrap(session["token"] as? String))
        }
        let ann = try await person("Ann Avery"), ben = try await person("Ben Okafor")
        try await add("lists", as: ann.token, ["id": list, "title": "Weekend trip"])
        let link = try await ask("invite_links", token: ann.token, ["list_id": list, "role": "editor"])["link"] as? [String: Any]
        let joining = try XCTUnwrap(URL(string: try XCTUnwrap(link?["url"] as? String))).lastPathComponent
        _ = try await ask("invite_links/join", token: ben.token, ["token": joining])
        var tasks: [String: String] = [:]
        for title in ["Book the cabin", "Buy firewood"] { tasks[title] = try await add("tasks", as: ann.token, ["list_id": list, "title": title])["id"] as? String }
        return Trip(list: list, email: ann.email, ann: ann.token, ben: ben.token, tasks: tasks)
    }

    func say(_ text: String, as token: String, in trip: Trip) async throws { try await add("messages", as: token, ["list_id": trip.list, "text": text]) }

    @MainActor private func open(_ trip: Trip, route: String = "chat", animations: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["WX_SERVER_URL": Self.server, "WX_SIGN_IN_EMAIL": trip.email, "WX_ROUTE": "\(route):Weekend trip", "WX_ACTIONS": "wait:500; route:\(route):Weekend trip; wait:800"]
        if !animations { app.launchEnvironment["WX_NO_ANIMATIONS"] = "1" }
        app.launch()
        waitForAutomation(app)
        XCTAssert(element(app, route == "chat" ? "chat-box" : "addField").waitForExistence(timeout: 20), "the \(route) didn't open:\n\(app.debugDescription)")
        return app
    }

    /// The message with these words.
    @MainActor private func message(_ words: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'chat-message' AND label ENDSWITH %@", ": " + words)).firstMatch
    }

    @MainActor private func box(_ app: XCUIApplication) -> XCUIElement { element(app, "chat-text") }
    @MainActor private func written(_ app: XCUIApplication) -> String { box(app).value as? String ?? "" }

    /// Waits for something that isn't an element's coming or going.
    @MainActor private func wait(_ what: String, in app: XCUIApplication, _ timeout: TimeInterval = 5, until: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !until() {
            guard Date() < deadline else { keep(app, "chat-failed"); return XCTFail("\(what):\n\(app.debugDescription)") }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    /// A message is wholly in view: below the card's header, above the box.
    @MainActor private func inView(_ message: XCUIElement, _ app: XCUIApplication) -> Bool {
        guard message.exists else { return false }
        let frame = message.frame
        return !frame.isEmpty && frame.minY >= element(app, "chat-share").frame.maxY && frame.maxY <= element(app, "chat-box").frame.minY
    }

    @MainActor private func choose(_ item: String, on message: XCUIElement, _ app: XCUIApplication) {
        XCTAssert(message.waitForExistence(timeout: 10), "no message to hold:\n\(app.debugDescription)")
        message.press(forDuration: 1.2)
        let button = app.buttons[item].firstMatch
        XCTAssert(button.waitForExistence(timeout: 5), "no \(item) in the menu:\n\(app.debugDescription)")
        Thread.sleep(forTimeInterval: 0.6)
        button.tap()
        XCTAssert(button.waitForNonExistence(timeout: 5), "the menu stayed open after \(item)")
    }

    @MainActor private func isOpen(_ app: XCUIApplication) -> Bool { element(app, "chat-box").exists }

    /// The button beside the title opens the chat over the list, which stays where it is. Done, a tap beside the card and
    /// a push on its header close it; pulled down, the button opens it too. Let go early, it goes back.
    @MainActor func testTheChatOpensFromTheFaces() async throws {
        let trip = try await trip()
        try await say("Who drives?", as: trip.ben, in: trip)
        let app = open(trip, route: "list")
        let button = element(app, "listPeople"), row = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Buy firewood'")).firstMatch
        let (place, rowPlace) = (button.frame, row.frame)
        func closed(_ how: String) {
            wait("\(how) didn't close the chat", in: app) { !isOpen(app) && button.isHittable }
            XCTAssertEqual(row.frame, rowPlace, "the list moved")
            XCTAssertEqual(button.frame.maxX, place.maxX, accuracy: 0.5, "the button moved")
        }
        button.tap()
        XCTAssert(message("Who drives?", in: app).waitForExistence(timeout: 10), "the chat didn't open:\n\(app.debugDescription)")
        keep(app, "chat-open")
        element(app, "chat-done").tap()
        closed("Done")

        button.tap()
        XCTAssert(element(app, "chat-box").waitForExistence(timeout: 5), "the chat didn't open again")
        try await Task.sleep(for: .seconds(0.6))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()
        closed("a tap beside it")

        // Pulled a little and held, it goes back; further, it opens.
        let on = button.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        on.press(forDuration: 0.05, thenDragTo: on.withOffset(CGVector(dx: 0, dy: 50)), withVelocity: .slow, thenHoldForDuration: 0.3)
        closed("letting go early")
        on.press(forDuration: 0.05, thenDragTo: on.withOffset(CGVector(dx: 0, dy: 260)), withVelocity: .default, thenHoldForDuration: 0.1)
        XCTAssert(element(app, "chat-box").waitForExistence(timeout: 5), "pulling the button down didn't open it")
        try await Task.sleep(for: .seconds(0.6))

        let header = element(app, "chat-share").coordinate(withNormalizedOffset: CGVector(dx: -2, dy: 0.5))
        header.press(forDuration: 0.05, thenDragTo: header.withOffset(CGVector(dx: 0, dy: -30)), withVelocity: .slow, thenHoldForDuration: 0.3)
        try await Task.sleep(for: .seconds(0.6))
        XCTAssert(isOpen(app), "a small push closed it")
        header.press(forDuration: 0.05, thenDragTo: header.withOffset(CGVector(dx: 0, dy: -120)), withVelocity: .fast, thenHoldForDuration: 0)
        closed("a push on its header")
    }

    /// The handle under the box: pulled down, the card reaches the bar at the bottom, with its newest message still in view,
    /// and after the keyboard it's as tall again. Pushed up it's as before, and pushed up once more it closes.
    @MainActor func testTheHandleMakesTheChatTall() async throws {
        let trip = try await trip()
        for i in 0..<14 { try await say("Message \(i), with a few words more", as: i % 3 == 0 ? trip.ann : trip.ben, in: trip) }
        try await say("The last one", as: trip.ann, in: trip)
        let app = open(trip), handle = element(app, "chat-height"), box = element(app, "chat-box")
        let last = message("The last one", in: app)
        XCTAssert(handle.waitForExistence(timeout: 10), "no handle:\n\(app.debugDescription)")
        if element(app, "chat-latest").isHittable { element(app, "chat-latest").tap() }
        wait("the newest message isn't in view", in: app) { inView(last, app) }
        let normal = box.frame.maxY
        func drag(_ dy: Double, _ speed: XCUIGestureVelocity = .slow) {
            let on = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            on.press(forDuration: 0.05, thenDragTo: on.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: speed, thenHoldForDuration: 0.2)
        }
        drag(40)
        wait("a small pull didn't go back", in: app) { abs(box.frame.maxY - normal) < 1 }
        drag(170)
        wait("it isn't tall", in: app) { box.frame.maxY > normal + 120 && handle.value as? String == "Tall" }
        // (It springs there.)
        var tall = 0.0
        wait("it doesn't come to rest", in: app) { let now = box.frame.maxY; defer { tall = now }; return now == tall }
        XCTAssert(tall < element(app, "addField").frame.minY, "it's over the bar at the bottom")
        XCTAssert(inView(last, app), "the newest message left")
        keep(app, "chat-tall")
        self.box(app).tap()
        wait("the handle stays with the keyboard", in: app) { app.keyboards.firstMatch.exists && !handle.exists }
        wait("the newest message left with the keyboard", in: app) { inView(last, app) }
        last.tap()
        wait("it isn't as tall as before the keyboard", in: app) { handle.exists && abs(box.frame.maxY - tall) < 1 }
        drag(-170)
        wait("it isn't as before", in: app) { isOpen(app) && abs(box.frame.maxY - normal) < 1 && handle.value as? String == "Normal" }
        XCTAssert(inView(last, app), "the newest message left on the way back")
        try await Task.sleep(for: .seconds(0.4))
        drag(-200, .default)
        wait("pushing it up didn't close the chat", in: app) { !isOpen(app) }
    }

    /// Beside the open card the list scrolls, and the chat stays. A tap there still only closes it, and then the rows work.
    @MainActor func testTheListScrollsBesideTheOpenChat() async throws {
        let trip = try await trip()
        for i in 0..<24 { try await add("tasks", as: trip.ann, ["list_id": trip.list, "title": "Thing \(i) to pack"]) }
        let app = open(trip)
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Thing 12 '")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 10), "no row beside the chat:\n\(app.debugDescription)")
        let before = row.frame, from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: .default, thenHoldForDuration: 0.2)
        try await Task.sleep(for: .seconds(0.6))
        keep(app, "chat-list-scrolled")
        XCTAssert(isOpen(app), "scrolling the list closed the chat")
        XCTAssert(!row.exists || row.frame.minY < before.minY - 80, "the list didn't scroll: \(row.frame), was \(before)")
        // Sideways nothing happens.
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: -200, dy: 0)), withVelocity: .default, thenHoldForDuration: 0.1)
        try await Task.sleep(for: .seconds(0.6))
        XCTAssert(isOpen(app), "a drag sideways closed the chat")
        from.tap()
        wait("a tap beside it didn't close the chat", in: app) { !isOpen(app) }
        XCTAssert(element(app, "addField").exists, "the tap opened a to-do")
        // The list has its scrolling back.
        let other = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Thing '")).allElementsBoundByIndex.last { $0.isHittable }
        let last = try XCTUnwrap(other), place = last.frame.minY
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 100)), withVelocity: .default, thenHoldForDuration: 0.2)
        try await Task.sleep(for: .seconds(0.6))
        XCTAssert(!last.exists || last.frame.minY > place + 40, "the list doesn't scroll any more")
    }

    /// Adding a to-do makes the card small; a tap on it goes back to writing there, with both drafts kept. Added, the chat
    /// is away and the keyboard still up.
    @MainActor func testAddingAToDoWhileTheChatIsOpen() async throws {
        let trip = try await trip()
        try await say("We need marshmallows", as: trip.ben, in: trip)
        let app = open(trip)
        box(app).tap()
        app.typeText("On it")
        // The keyboard covers the add field: away with it, then into that.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.1)).tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "a tap beside the card left the keyboard up")
        XCTAssert(isOpen(app), "the tap that put the keyboard away closed the chat too")
        element(app, "addField").tap()
        XCTAssert(element(app, "chat-small").waitForExistence(timeout: 5), "the card stayed large:\n\(app.debugDescription)")
        element(app, "addField").typeText("Marshmallows")
        keep(app, "chat-small")
        element(app, "chat-small").tap()
        XCTAssert(element(app, "chat-small").waitForNonExistence(timeout: 5), "the card stayed small")
        wait("what was written in the chat is gone", in: app) { written(app) == "On it" }
        element(app, "addField").tap()
        XCTAssert(element(app, "chat-small").waitForExistence(timeout: 5), "the card stayed large the second time")
        XCTAssertEqual(element(app, "addField").value as? String, "Marshmallows", "the to-do's words are gone")
        app.typeText("\n")
        XCTAssert(app.buttons["Marshmallows"].waitForExistence(timeout: 5), "not added:\n\(app.debugDescription)")
        wait("the chat didn't make way", in: app) { !isOpen(app) && !element(app, "chat-small").exists }
        XCTAssert(app.keyboards.firstMatch.exists, "adding put the keyboard away")
    }

    /// The last message stays in sight as the keyboard comes, as one is sent, and as the keyboard is pulled down.
    @MainActor func testWritingInTheChatKeepsItsEndInSight() async throws {
        let trip = try await trip()
        // (It opens at the first message Ann hasn't seen: the last.)
        for n in 1...16 { try await say("Message \(n)", as: n < 16 ? trip.ann : trip.ben, in: trip) }
        let app = open(trip)
        let last = message("Message 16", in: app)
        wait("the chat isn't at its end", in: app, 10) { inView(last, app) }
        box(app).tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        wait("the keyboard covers the last message", in: app) { inView(last, app) }
        // With nothing written the keyboard's Return is Done: it puts the keyboard away, and the chat stays.
        let done = app.keyboards.buttons["Done"].firstMatch, returnKey = app.keyboards.buttons["Return"].firstMatch
        XCTAssert(done.waitForExistence(timeout: 5) && !returnKey.exists, "no Done in an empty box:\n\(app.debugDescription)")
        done.tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Done left the keyboard up")
        XCTAssert(isOpen(app), "Done closed the chat")
        box(app).tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard after Done")
        app.typeText("I will bring the tent")
        XCTAssert(returnKey.waitForExistence(timeout: 5) && !done.exists, "no Return with words written")
        element(app, "chat-send").tap()
        let sent = message("I will bring the tent", in: app)
        wait("what was sent isn't in sight", in: app) { inView(sent, app) }
        XCTAssertEqual(written(app), "", "the box isn't empty")
        XCTAssert(app.keyboards.firstMatch.exists, "sending put the keyboard away")
        XCTAssert(done.waitForExistence(timeout: 5), "Done isn't back once it's sent")
        keep(app, "chat-sent")
        // With messages all the way down, a tap on one puts the keyboard away; a drag up in them scrolls.
        sent.tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "a tap on a message left the keyboard up")
        box(app).tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard the second time")
        wait("the keyboard covers what was sent", in: app) { inView(sent, app) }
        let there = sent.frame.minY, middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        middle.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)), withVelocity: .default, thenHoldForDuration: 0.2)
        wait("a drag in the messages didn't scroll them", in: app) { !sent.exists || sent.frame.minY > there + 60 }
        XCTAssert(app.keyboards.firstMatch.exists, "the drag above the keyboard put it away")
        // Pulled down from the messages, past the keyboard's top.
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)), withVelocity: .default, thenHoldForDuration: 0)
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard stayed:\n\(app.debugDescription)")
        XCTAssert(isOpen(app), "the chat went with the keyboard")
        keep(app, "chat-pulled")
    }

    /// @ offers people and to-dos; a to-do in a message opens on a tap, and a swipe goes back to the chat.
    @MainActor func testNamesAndToDosInTheChat() async throws {
        let trip = try await trip()
        try await say("[Buy firewood](wx://task/\(try XCTUnwrap(trip.tasks["Buy firewood"])))", as: trip.ben, in: trip)
        let app = open(trip)
        box(app).tap()
        app.typeText("@Be")
        let ben = element(app, "mention:Ben Okafor")
        XCTAssert(ben.waitForExistence(timeout: 5), "Ben isn't offered:\n\(app.debugDescription)")
        ben.tap()
        app.typeText("please @cabin")
        let cabin = element(app, "mention-task:Book the cabin")
        XCTAssert(cabin.waitForExistence(timeout: 5), "the to-do isn't offered:\n\(app.debugDescription)")
        keep(app, "chat-offers")
        cabin.tap()
        element(app, "chat-send").tap()
        XCTAssert(message("@Ben Okafor please Book the cabin", in: app).waitForExistence(timeout: 5), "not sent as picked:\n\(app.debugDescription)")
        // Writing, the box is as wide as the bar, with nothing beside it. A tap on the to-do above it only puts the
        // keyboard away, and what's typed stays.
        app.typeText("Later")
        let bar = element(app, "chat-box").frame
        XCTAssertFalse(app.buttons["Stop writing"].exists, "there's an × beside the box")
        XCTAssert(bar.minX <= 20 && abs(bar.minX - (app.frame.width - bar.maxX)) < 1.5, "the box isn't the full width: \(bar)")
        keep(app, "chat-writing")
        message("Buy firewood", in: app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "a tap above the box left the keyboard up")
        XCTAssertFalse(element(app, "comment-text").waitForExistence(timeout: 1), "the tap opened the to-do too")
        XCTAssert(((box(app).value as? String) ?? "").contains("Later"), "the tap didn't keep what was typed")
        // Under the messages too, where nothing is.
        box(app).tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard the second time")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 120, dy: element(app, "chat-box").frame.minY - 40)).tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "a tap under the messages left the keyboard up")
        message("Buy firewood", in: app).tap()
        XCTAssert(element(app, "comment-text").waitForExistence(timeout: 10), "the to-do didn't open:\n\(app.debugDescription)")
        swipeBack(app, y: 0.4)
        XCTAssert(message("Buy firewood", in: app).waitForExistence(timeout: 5) && element(app, "comment-text").waitForNonExistence(timeout: 5), "the swipe didn't go back to the chat:\n\(app.debugDescription)")
    }

    /// A tap on a bubble shows who wrote it, and when, under it; another tap hides that. (VoiceOver reads it with
    /// the message, so it's no element of its own: the room under the bubble is compared.)
    @MainActor func testATapOnABubbleSaysWhoAndWhen() async throws {
        let trip = try await trip()
        try await say("Who drives?", as: trip.ben, in: trip)
        let app = open(trip)
        let bubble = message("Who drives?", in: app)
        XCTAssert(bubble.waitForExistence(timeout: 10), "no message:\n\(app.debugDescription)")
        try await Task.sleep(for: .seconds(1))
        func under() -> Data? {
            let picture = app.screenshot().image, scale = picture.scale, frame = bubble.frame
            return picture.cgImage?.cropping(to: CGRect(x: frame.minX * scale, y: (frame.maxY + 1) * scale, width: 140 * scale, height: 14 * scale)).flatMap { UIImage(cgImage: $0).pngData() }
        }
        let before = under()
        bubble.tap()
        wait("nothing shows under the bubble", in: app) { under() != before }
        try await Task.sleep(for: .seconds(0.5))
        keep(app, "chat-who")
        bubble.tap()
        wait("it stayed after another tap", in: app) { under() == before }
        // Writing, a tap on it only puts the keyboard away.
        box(app).tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        bubble.tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "a tap on a message left the keyboard up")
        try await Task.sleep(for: .seconds(0.5))
        XCTAssertEqual(under(), before, "the tap said who wrote it too")
    }

    /// A new message shows under the title while the chat is closed: pushed up it folds away, a tap opens the chat.
    @MainActor func testANewMessageUnderTheTitleOpensTheChat() async throws {
        let trip = try await trip()
        let app = open(trip, route: "list")
        let glance = element(app, "chat-glance")
        try await say("Do we need blankets?", as: trip.ben, in: trip)
        XCTAssert(glance.waitForExistence(timeout: 15), "nothing under the title:\n\(app.debugDescription)")
        let on = glance.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        on.press(forDuration: 0.05, thenDragTo: on.withOffset(CGVector(dx: 0, dy: -60)), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssert(glance.waitForNonExistence(timeout: 2), "pushed up, it stayed")
        XCTAssertEqual(element(app, "listPeople").value as? String, "1 unread", "the button doesn't count it")
        try await say("And pillows?", as: trip.ben, in: trip)
        XCTAssert(glance.waitForExistence(timeout: 15), "the next one didn't show")
        keep(app, "chat-glance")
        glance.tap()
        XCTAssert(message("And pillows?", in: app).waitForExistence(timeout: 10), "the chat didn't open:\n\(app.debugDescription)")
        element(app, "chat-done").tap()
        let button = element(app, "listPeople")
        wait("it's still new after it was read", in: app) { button.isHittable && !glance.exists && button.value as? String == "" }
    }

    // ── Changing messages ──

    /// Hold a message: yours can be copied, changed and deleted; someone else's copied and reported.
    @MainActor func testHoldingAMessage() async throws {
        let trip = try await trip()
        try await say("Who drives?", as: trip.ben, in: trip)
        try await say("I will", as: trip.ann, in: trip)
        let app = open(trip, animations: false)
        choose("Copy Text", on: message("Who drives?", in: app), app)
        box(app).tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        box(app).press(forDuration: 1.2)
        let paste = app.menuItems["Paste"].firstMatch
        XCTAssert(paste.waitForExistence(timeout: 5), "no Paste:\n\(app.debugDescription)")
        paste.tap()
        wait("the copied words aren't what was held", in: app) { written(app) == "Who drives?" }

        message("Who drives?", in: app).press(forDuration: 1.2)
        let report = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Report Message'")).firstMatch
        XCTAssert(report.waitForExistence(timeout: 5), "Ben's can't be reported:\n\(app.debugDescription)")
        XCTAssertFalse(app.buttons["Edit"].exists || app.buttons["Delete Message"].exists, "Ben's can be changed")
        keep(app, "chat-menu")
        try await Task.sleep(for: .seconds(0.6))
        report.tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssert(cancel.waitForExistence(timeout: 5), "Report Message… opened nothing:\n\(app.debugDescription)")
        keep(app, "chat-report")
        cancel.tap()
        XCTAssert(cancel.waitForNonExistence(timeout: 5), "Cancel left the report open")

        choose("Delete Message", on: message("I will", in: app), app)
        XCTAssert(message("I will", in: app).waitForNonExistence(timeout: 5), "it's still there:\n\(app.debugDescription)")
        XCTAssert(message("Who drives?", in: app).exists, "Ben's went too")
    }

    /// Edit puts a message in the box; saved or stopped, what was half written there comes back.
    @MainActor func testEditingAMessage() async throws {
        let trip = try await trip()
        try await say("I will", as: trip.ann, in: trip)
        let app = open(trip, animations: false)
        editsAMessage(app)
        // The keyboard put away with a tap: the message is still being changed.
        choose("Edit", on: message("I will on Friday", in: app), app)
        wait("the message isn't in the box", in: app) { written(app) == "I will on Friday" }
        app.typeText("?")
        message("I will on Friday", in: app).tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "a tap above the box left the keyboard up")
        XCTAssert(element(app, "chat-stop-editing").exists && written(app) == "I will on Friday?", "the tap stopped the change: \(written(app))")
    }

    @MainActor private func editsAMessage(_ app: XCUIApplication) {
        box(app).tap()
        app.typeText("Half")
        choose("Edit", on: message("I will", in: app), app)
        wait("the message isn't in the box", in: app) { written(app) == "I will" }
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard to change it with")
        app.typeText(" on Friday")
        keep(app, "chat-editing")
        element(app, "chat-send").tap()
        XCTAssert(message("I will on Friday", in: app).waitForExistence(timeout: 5), "not changed:\n\(app.debugDescription)")
        wait("what was half written didn't come back", in: app) { written(app) == "Half" }
        choose("Edit", on: message("I will on Friday", in: app), app)
        wait("the message isn't in the box", in: app) { written(app) == "I will on Friday" }
        app.typeText(" or not")
        element(app, "chat-stop-editing").tap()
        wait("what was half written didn't come back after ×", in: app) { written(app) == "Half" }
        XCTAssert(message("I will on Friday", in: app).exists, "stopping changed the message:\n\(app.debugDescription)")
    }

    /// An iPad: the chat floats in its list's corner, and a to-do stays open beside both. It's as tall as it's dragged, until its
    /// handle is tapped twice. ×, Esc, a push on its header and a tap beside it close it; the tap also does what it does there.
    @MainActor func testTheChatOverItsListOnAnIPad() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "an iPad's panes")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let trip = try await trip()
        try await say("Who drives?", as: trip.ben, in: trip)
        let app = open(trip, route: "list")
        let people = element(app, "listPeople"), handle = element(app, "chat-height"), close = element(app, "chat-done")
        func row(_ title: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND identifier != 'chat-message'", title)).firstMatch }
        func closed(_ how: String) { wait("\(how) didn't close it", in: app) { !self.isOpen(app) } }
        row("Book the cabin").tap()
        XCTAssert(element(app, "comment-field").waitForExistence(timeout: 5), "the to-do didn't open:\n\(app.debugDescription)")

        let button = people.frame
        people.tap()
        XCTAssert(message("Who drives?", in: app).waitForExistence(timeout: 10), "the chat didn't open:\n\(app.debugDescription)")
        try await Task.sleep(for: .seconds(0.6))
        XCTAssert(element(app, "comment-field").exists, "the to-do went")
        // ⋯ and × are 32 wide, 10 from the card's right edge and 10 apart.
        let share = element(app, "chat-share"), edge = handle.frame.maxX
        XCTAssertEqual(edge - close.frame.midX, 26, accuracy: 1)
        XCTAssertEqual(close.frame.midX - share.frame.midX, 42, accuracy: 1)
        XCTAssert(close.frame.midY > button.maxY, "it isn't under the name, where it has no room beside it")
        keep(app, "pad-chat")

        // (As tall as its messages, also where it was dragged before.)
        func twice() { handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).doubleTap() }
        twice()
        try await Task.sleep(for: .seconds(0.8))

        // Written in: a tap in the box isn't one beside the card, though the card moves away under it.
        let height = handle.frame.midY
        box(app).tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        XCTAssert(isOpen(app), "a tap in the box closed it")
        XCTAssertFalse(handle.exists, "a handle over the keyboard")
        try await Task.sleep(for: .seconds(0.6))
        // (On its keys: after typeText iPadOS shrinks its keyboard to a bar, and the next touch only puts that away.)
        func press(_ keys: String...) { for key in keys { app.keyboards.keys[key].firstMatch.tap() } }
        press("I")
        element(app, "chat-send").tap()
        XCTAssert(message("I", in: app).waitForExistence(timeout: 5), "not sent:\n\(app.debugDescription)")
        app.keyboards.buttons["Hide keyboard"].firstMatch.tap()
        wait("the card isn't as tall again", in: app) { handle.exists && abs(handle.frame.midY - height) < 1 }
        try await Task.sleep(for: .seconds(0.6))

        func drag(_ y: CGFloat) {
            let at = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            at.press(forDuration: 0.1, thenDragTo: at.withOffset(CGVector(dx: 0, dy: y)), withVelocity: 300, thenHoldForDuration: 0.2)
        }
        drag(90)
        wait("it isn't taller", in: app) { handle.frame.midY > height + 60 }
        drag(-170)
        wait("it isn't less tall", in: app) { handle.frame.midY < height - 40 }
        twice()
        wait("it isn't as tall as its messages again", in: app) { abs(handle.frame.midY - height) < 1 }

        close.tap()
        closed("×")
        XCTAssert(element(app, "comment-field").exists, "× closed the to-do too")
        people.tap()
        XCTAssert(element(app, "chat-box").waitForExistence(timeout: 5))
        // (XCUITest's Esc doesn't reach the app; ⌘. is the same shortcut.)
        app.typeKey(".", modifierFlags: .command)
        closed("⌘.")
        people.tap()
        XCTAssert(element(app, "chat-box").waitForExistence(timeout: 5))
        // (Near the start of its title: the card covers the middle where the list is narrow, and the checkbox takes the very start.)
        let title = row("Buy firewood").frame, firewood = row("Buy firewood").coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        XCTAssert(title.minX + title.width * 0.3 < element(app, "chat-box").frame.minX - 12, "the card covers \(title), the to-do's title")
        firewood.tap()
        closed("a tap on a to-do")
        XCTAssert(row("Buy firewood").exists && element(app, "comment-field").waitForExistence(timeout: 5), "no to-do open")
        // Writing in the chat, a tap in the to-do closes it and writes there.
        people.tap()
        XCTAssert(element(app, "chat-box").waitForExistence(timeout: 5))
        let comment = element(app, "comment-field"), resting = comment.frame
        box(app).tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertEqual(comment.frame.minY, resting.minY, accuracy: 1, "the to-do moved for the chat's keyboard")
        app.textViews.matching(NSPredicate(format: "label == 'Page'")).firstMatch.tap()
        closed("a tap in the to-do")
        try await Task.sleep(for: .seconds(0.6))
        press("N", "o")
        XCTAssert(app.textViews.matching(NSPredicate(format: "value CONTAINS 'No'")).firstMatch.waitForExistence(timeout: 5), "not written in the to-do:\n\(app.debugDescription)")
        element(app, "keyboard-done").tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Done left the keyboard up")
        // The to-do closed, there's room beside the name: the card is in the button's place.
        row("Buy firewood").tap()
        XCTAssert(element(app, "comment-field").waitForNonExistence(timeout: 5), "the to-do stayed")
        try await Task.sleep(for: .seconds(0.6))
        let place = people.frame
        people.tap()
        wait("it isn't where the button was", in: app) { handle.exists && abs(handle.frame.maxX - place.maxX) < 7 && close.frame.midY < place.maxY }
        keep(app, "pad-chat-alone")
    }

    /// The to-do's buttons stay as far above its card's bottom as beside its edge, whatever the chat next to it does.
    @MainActor func testTheToDoBesideTheChatStaysPut() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "an iPad's panes")
        defer { XCUIDevice.shared.orientation = .portrait }
        let trip = try await trip()
        try await say("Who drives?", as: trip.ben, in: trip)
        var wrong: [String] = []
        for way in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = way
            let app = open(trip, route: "list")
            let people = element(app, "listPeople"), more = element(app, "detail-more"), comment = element(app, "comment-field")
            let keyboard = app.keyboards.firstMatch
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Book the cabin' AND identifier != 'chat-message'")).firstMatch
            func measure(_ when: String) async throws {
                try await Task.sleep(for: .seconds(0.8))
                // The card ends 12 from the window's edges (PadPanes.cardMargin); its buttons are 12 in from there (cardNavigation).
                let window = app.windows.firstMatch.frame, below = window.maxY - 12 - more.frame.maxY, beside = window.maxX - 12 - more.frame.maxX
                let line = "\(way == .portrait ? "upright" : "sideways"), \(when): \(below) below, \(beside) beside"
                print("MEASURED \(line)")
                if abs(below - 12) > 0.5 || abs(beside - 12) > 0.5 { wrong.append(line) }
            }
            row.tap()
            XCTAssert(comment.waitForExistence(timeout: 5), "the to-do didn't open:\n\(app.debugDescription)")
            try await measure("no chat yet")
            people.tap()
            XCTAssert(element(app, "chat-box").waitForExistence(timeout: 10), "the chat didn't open:\n\(app.debugDescription)")
            try await measure("the chat open")
            box(app).tap()
            XCTAssert(keyboard.waitForExistence(timeout: 5), "no keyboard")
            try await measure("writing in the chat")
            app.keyboards.buttons["Hide keyboard"].firstMatch.tap()
            XCTAssert(keyboard.waitForNonExistence(timeout: 5), "the keyboard stayed")
            try await measure("the chat's keyboard gone")
            box(app).tap()
            XCTAssert(keyboard.waitForExistence(timeout: 5), "no keyboard")
            element(app, "chat-done").tap()
            wait("× didn't close it", in: app) { !self.isOpen(app) && !keyboard.exists }
            try await measure("the chat closed as it was written in")
            row.tap()
            XCTAssert(comment.waitForNonExistence(timeout: 5), "the to-do stayed")
            row.tap()
            XCTAssert(comment.waitForExistence(timeout: 5), "the to-do didn't open again")
            try await measure("the to-do opened again")
            people.tap()
            XCTAssert(element(app, "chat-box").waitForExistence(timeout: 5))
            row.tap()
            row.tap()
            XCTAssert(comment.waitForExistence(timeout: 5), "the to-do isn't open")
            try await measure("the to-do opened again from the chat")
            keep(app, "pad-to-do-\(way == .portrait ? "upright" : "sideways")")
        }
        XCTAssert(wrong.isEmpty, "the to-do's buttons aren't 12 from its card's edges:\n\(wrong.joined(separator: "\n"))")
    }
}
