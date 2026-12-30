import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// Lists side by side: which are open, where they and an open to-do's details go, what a list keeps when it
/// becomes the first, and to-dos dragged from one to another.
@MainActor @Suite(.serialized) struct ListPagesTests {
    final class Fixture {
        let home: URL
        let model: AppModel
        let pages: ListPagesViewController
        let window: NSWindow
        var ids: [String: String] = [:]
        /// Whether the details are a page here (else they're in the window's pane), as the window is told.
        var told: [Bool] = []
        private let defaults = ["lastSelection", "lastBeside"].map { ($0, UserDefaults.standard.object(forKey: $0)) }

        @MainActor init(width: CGFloat = 1200, scale: CGFloat? = nil) async throws {
            home = FileManager.default.temporaryDirectory.appendingPathComponent("list-pages-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            let was = ProcessInfo.processInfo.environment["WX_APP_HOME"]
            setenv("WX_APP_HOME", home.path, 1)
            defer { if let was { setenv("WX_APP_HOME", was, 1) } else { unsetenv("WX_APP_HOME") } }
            try #require(Account.directory.path == home.path)
            model = try AppModel(account: Account(server: "http://127.0.0.1:9", email: "ann@example.com", token: "none", userID: "me"))
            let engine = model.engine
            try await engine.setSetting("new_todo_position", "bottom")
            for (list, titles) in [("Trip", ["Pack", "Tickets", "Map"]), ("Home", ["Laundry", "Dishes", "Plants"]), ("Shop", ["Milk", "Eggs"]), ("Work", [])] {
                let id = try await engine.createList(title: list).id
                ids[list] = id
                for title in titles { ids[title] = try await engine.createTask(listID: id, title: title).id }
            }
            model.selection = .list(ids["Trip"]!)
            pages = Self.controller(model)
            pages.mouseIsDown = { false }
            window = Self.window(pages, width: width, scale: scale)
            pages.onDetail = { [weak self] in self?.told.append($0) }
        }

        @MainActor static func controller(_ model: AppModel) -> ListPagesViewController {
            ListPagesViewController(model: model, tasks: TaskListViewController(model: model), detail: TaskDetailViewController(model: model))
        }

        @MainActor static func window(_ pages: ListPagesViewController, width: CGFloat, scale: CGFloat? = nil) -> NSWindow {
            let window = ScaledWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.scale = scale
            window.isReleasedWhenClosed = false
            window.contentViewController = pages
            window.setContentSize(NSSize(width: width, height: 600))
            window.contentView?.layoutSubtreeIfNeeded()
            return window
        }

        @MainActor func place(_ list: String) -> Selection { .list(ids[list]!) }
        @MainActor func toggle(_ list: String) { model.toggleBeside(place(list)) }
        @MainActor var open: [String] { pages.pages.map { $0.titleLabel.stringValue } }
        @MainActor func page(_ list: String) throws -> TaskListViewController { try #require(pages.pages.first { $0.titleLabel.stringValue == list }) }

        /// The to-do's selected in this list, and what that opens is there (it comes with the next turn of the main queue).
        @MainActor func select(_ title: String?, in list: String) async throws {
            try page(list).model.selectedTaskIDs = title.map { [ids[$0]!] } ?? []
            for _ in 0..<3 { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
        }

        /// The to-do's selected in this list, and the move that begins is looked at before anything else runs: other tests
        /// can hold the main queue up for longer than a move takes.
        @MainActor func select(_ title: String?, in list: String, then look: @escaping @MainActor () throws -> Void) async throws {
            try page(list).model.selectedTaskIDs = title.map { [ids[$0]!] } ?? []
            try await next(look)
        }

        /// In the main queue's next turn, right after what's queued already.
        @MainActor func next(_ look: @escaping @MainActor () throws -> Void) async throws {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                DispatchQueue.main.async { done.resume(with: Result { try MainActor.assumeIsolated(look) }) }
            }
        }

        /// Until a list's rows are these (a write takes a moment).
        @MainActor func shows(_ list: String, _ titles: [String]) async throws -> Bool {
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                let page = try page(list)
                page.reload()
                if page.rowLines == titles { return true }
                try await Task.sleep(for: .milliseconds(10))
            }
            return false
        }

        @MainActor func close() {
            window.close()
            model.stopListening()
            for (key, was) in defaults { UserDefaults.standard.set(was, forKey: key) }
            Task { [model, home] in
                while model.writing > 0 { try? await Task.sleep(for: .milliseconds(10)) }
                try? FileManager.default.removeItem(at: home)
            }
        }
    }

    /// What's there and where, by list.
    func layout(_ pages: ListPagesViewController) -> [String] {
        pages.view.layoutSubtreeIfNeeded()
        return pages.pages.map { "\($0.titleLabel.stringValue) \($0.view.isHidden ? "hidden" : "\(NSStringFromRect($0.view.frame)) \($0.view.layer!.cornerRadius) \($0.titleLabel.frame.minX) \($0.shareButton.isHidden)")" }
            + [pages.openHost.map { NSStringFromRect($0.frame) } ?? "no details"]
    }

    @Test func listsOpenAsCardsAndTheLastOneFillsTheWindow() async throws {
        let f = try await Fixture()
        defer { f.close() }
        #expect(f.pages.tasks.view.frame == f.pages.view.bounds)
        #expect(f.pages.tasks.view.layer?.cornerRadius == 0 && !f.pages.tasks.shareButton.isHidden)
        f.toggle("Home")
        #expect(f.open == ["Trip", "Home"])
        let trip = try f.page("Trip").view, home = try f.page("Home").view
        #expect(trip.frame.minX == 16 && home.frame.minX == trip.frame.maxX + 16 && home.frame.maxX == 1200 - 16)
        #expect(home.layer?.cornerRadius == 16)
        let shares = f.pages.pages.map(\.shareButton.isHidden)
        #expect(shares == [true, true])
        #expect(f.pages.activeTasks === (try f.page("Home")))
        f.toggle("Home")
        #expect(f.open == ["Trip"])
        #expect(f.pages.tasks.view.frame == f.pages.view.bounds && f.pages.tasks.view.layer?.cornerRadius == 0)
    }

    /// Opened, closed, gone to and back: what's on screen is what a window opened now with the same lists shows.
    @Test func itShowsWhatAFreshWindowWould() async throws {
        let f = try await Fixture()
        defer { f.close() }
        func expectFresh(_ step: String) {
            // The fresh one is told of changes only while it's there.
            let told = f.model.willArrange
            defer { f.model.willArrange = told }
            let fresh = Fixture.controller(f.model), window = Fixture.window(fresh, width: 1200)
            #expect(layout(f.pages) == layout(fresh), "\(step)")
            window.close()
        }
        for list in ["Home", "Shop"] { f.toggle(list) }
        #expect(f.open == ["Trip", "Home", "Shop"])
        f.toggle("Work")
        #expect(f.open == ["Trip", "Home", "Shop", "Work"])
        f.toggle("Trip")
        f.toggle("Shop")
        #expect(f.open == ["Home", "Work"])
        expectFresh("the first closed")
        #expect(f.model.closeLastPage())
        #expect(f.open == ["Home"])
        #expect(!f.model.closeLastPage())
        expectFresh("one left")
    }

    /// How round a page's left and right corners are, by what they leave out at the top.
    private func corners(_ view: NSView) throws -> [Int] {
        let layer = try #require(view.layer)
        guard let path = (layer.mask as? CAShapeLayer)?.path else { return [Int(layer.cornerRadius), Int(layer.cornerRadius)] }
        #expect(path.boundingBox.size == view.frame.size)
        // The first point along the diagonal that's inside: 0.293 of the radius in.
        func radius(_ x: (CGFloat) -> CGFloat) -> Int {
            let d = stride(from: CGFloat(0), to: 20, by: 0.05).first { path.contains(CGPoint(x: x($0), y: $0)) } ?? 20
            return Int((d / 0.293).rounded())
        }
        let sides = [radius { $0 }, radius { view.frame.width - $0 }]
        return sides.map { r in [5, 8, 16].min { abs($0 - r) < abs($1 - r) }! }
    }

    @Test func detailsAreAPageBesideTheirList() async throws {
        let f = try await Fixture(width: 1400)
        defer { f.close() }
        f.toggle("Home")
        #expect(f.told == [true])
        #expect(f.pages.openHost == nil)
        try await f.select("Pack", in: "Trip")
        var trip = try f.page("Trip").view.frame, home = try f.page("Home").view.frame, detail = try #require(f.pages.openHost).frame
        #expect(detail.minX == trip.maxX + 2 && home.minX == detail.maxX + 16)
        #expect(try corners(f.page("Trip").view) == [16, 8] && corners(#require(f.pages.openHost)) == [8, 16] && corners(f.page("Home").view) == [16, 16])
        #expect(f.pages.activeDetail.titleField.stringValue == "Pack")
        // Another list's to-do: the first's isn't selected any more, and the page is beside that list.
        try await f.select("Dishes", in: "Home")
        #expect(f.model.selectedTaskIDs.isEmpty)
        trip = try f.page("Trip").view.frame; home = try f.page("Home").view.frame; detail = try #require(f.pages.openHost).frame
        #expect(home.minX == trip.maxX + 16 && detail.minX == home.maxX + 2)
        #expect(try corners(f.page("Trip").view) == [16, 16] && corners(#require(f.pages.openHost)) == [8, 16] && corners(f.page("Home").view) == [16, 8])
        #expect(f.pages.activeDetail.titleField.stringValue == "Dishes")
        #expect(f.pages.openHost?.subviews == [f.pages.activeDetail.view])
        // With its list the first and only one, they're in the window's pane.
        f.toggle("Trip")
        #expect(f.told == [true, false] && f.pages.openHost == nil && !f.pages.detailInPages)
        #expect(f.model.selectedTaskIDs == [f.ids["Dishes"]!])
    }

    /// Opened, closed, or opened in another list instead: an open to-do comes out of its own list's right edge and
    /// goes back in there, as wide as it is all the way, and nothing overlaps.
    @Test func detailsComeOutOfTheirListAndGoBackIn() async throws {
        let f = try await Fixture(width: 1400)
        Motion.watched = true
        defer { Motion.watched = false; f.close() }
        f.toggle("Home")
        f.pages.place(at: 1)
        func watch(_ step: String, opens: String?, closes: String?) throws {
            var widths: [String: [CGFloat]] = [:]
            for p in stride(from: 0.0, through: 0.95, by: 0.05) {
                f.pages.place(at: p)
                var last = 0.0
                for name in ["Trip", "Home"] {
                    let page = try f.page(name), host = f.pages.detailHost(of: page.model)
                    #expect(page.view.frame.minX >= last + 16, "\(step) \(p): \(name) is over what's before it")
                    last = page.view.frame.maxX
                    guard !host.isHidden else { continue }
                    #expect(host.frame.minX >= last && host.frame.minX <= last + 2, "\(step) \(p): \(name)'s to-do isn't at its edge")
                    #expect(host.subviews.allSatisfy { $0.frame.width == host.full && $0.frame.maxX == host.bounds.maxX }, "\(step) \(p)")
                    last = max(last, host.frame.maxX)
                    widths[name, default: []].append(host.frame.width)
                }
                #expect(abs(last - (1400 - 16)) <= 1, "\(step) \(p): the row ends at \(last)")
            }
            #expect(Set(widths.keys) == Set([opens, closes].compactMap { $0 }), "\(step)")
            if let opens { #expect(widths[opens] == widths[opens]?.sorted() && widths[opens]?.last ?? 0 > 300, "\(step)") }
            if let closes { #expect(widths[closes] == widths[closes]?.sorted(by: >) && widths[closes]?.first ?? 0 > 300, "\(step)") }
        }
        func select(_ title: String?, in list: String, _ look: @escaping @MainActor () throws -> Void) async throws {
            // Where the move before this one ended.
            f.pages.place(at: 1)
            try await f.select(title, in: list, then: look)
        }
        try await select("Pack", in: "Trip") { try watch("the first", opens: "Trip", closes: nil) }
        try await select("Dishes", in: "Home") {
            #expect(f.pages.detailHost(of: f.model).picture != nil)
            try watch("another list's instead", opens: "Home", closes: "Trip")
        }
        try await select(nil, in: "Home") {
            #expect(f.pages.openHost == nil)
            try watch("none", opens: nil, closes: "Home")
        }
    }

    /// A to-do closes, and the row is laid out (or the move before ends) before the move that closes it begins: it's
    /// still there, as it was, and goes back in from there.
    @Test func aToDoThatClosesStaysUntilItsMoveBegins() async throws {
        let f = try await Fixture(width: 1400)
        Motion.watched = true
        defer { Motion.watched = false; f.close() }
        f.toggle("Home")
        try await f.select("Dishes", in: "Home")
        f.pages.place(at: 1)
        let page = try f.page("Home"), host = f.pages.detailHost(of: page.model), was = [page.view.frame, host.frame]
        page.model.selectedTaskIDs = []
        f.pages.place(at: 1)
        #expect(!host.isHidden && [page.view.frame, host.frame] == was)
        try await f.next {
            f.pages.place(at: 0.5)
            #expect(!host.isHidden && host.picture != nil && host.frame.width > 0 && host.frame.width < was[1].width)
        }
    }

    /// A click on the open to-do closes it at once. A second one right after is a double-click on that to-do, wherever its row is by then.
    @Test func aClickOnTheOpenToDoClosesItAtOnce() async throws {
        let f = try await Fixture(width: 1400)
        defer { f.close() }
        f.toggle("Home")
        try await f.select("Dishes", in: "Home")
        let page = try f.page("Home"), row = try #require(page.table.selectedRowIndexes.first)
        page.table.click(row: row)
        #expect(page.model.selectedTaskIDs.isEmpty)
        func click(_ count: Int, after seconds: TimeInterval) -> NSEvent? {
            NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + seconds,
                               windowNumber: 0, context: nil, eventNumber: 0, clickCount: count, pressure: 1)
        }
        #expect(TaskTableView.closedByFirstClick(click(2, after: 0)) == f.ids["Dishes"])
        #expect(TaskTableView.closedByFirstClick(click(1, after: 0)) == nil)
        #expect(TaskTableView.closedByFirstClick(click(2, after: NSEvent.doubleClickInterval + 0.1)) == nil)
    }

    /// The first closes: the next one goes on in the first's view as it was.
    @Test func theNextListBecomesTheFirstAsItWas() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.toggle("Home")
        let home = try f.page("Home")
        home.addField.stringValue = "Vacuum"
        try await f.select("Dishes", in: "Home")
        f.toggle("Trip")
        #expect(f.open == ["Home"])
        #expect(f.pages.tasks.addField.stringValue == "Vacuum")
        #expect(f.pages.tasks.rowLines == ["Laundry", "Dishes", "Plants"])
        #expect(f.model.selectedTaskIDs == [f.ids["Dishes"]!])
    }

    @Test func backAndForwardBringTheListsBack() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.toggle("Home")
        try await f.select("Dishes", in: "Home")
        f.model.openOnly(f.place("Shop"))
        #expect(f.open == ["Shop"])
        f.model.goBack()
        #expect(f.open == ["Trip", "Home"])
        #expect(try f.page("Home").model.selectedTaskIDs == [f.ids["Dishes"]!])
        f.model.goForward()
        #expect(f.open == ["Shop"])
    }

    @Test func aListThatsGoneClosesAndTheOthersStay() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.toggle("Home")
        f.toggle("Shop")
        try await f.model.engine.deleteList(f.ids["Trip"]!)
        f.model.repairSelection()
        #expect(f.open == ["Home", "Shop"])
        #expect(UserDefaults.standard.stringArray(forKey: "lastBeside") == [f.place("Shop").saved!])
    }

    /// The lists open when the app was quit are open again, without one deleted in the meantime.
    @Test func theyreOpenAgainNextTime() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.toggle("Home")
        f.toggle("Shop")
        let defaults = UserDefaults.standard
        let saved = [try #require(defaults.string(forKey: "lastSelection"))] + (defaults.stringArray(forKey: "lastBeside") ?? [])
        f.model.openOnly(f.place("Work"))
        #expect(defaults.stringArray(forKey: "lastBeside") == [])
        f.model.openAgain(saved)
        #expect(f.open == ["Trip", "Home", "Shop"])
        #expect(f.pages.activeTasks === f.pages.tasks)
        try await f.model.engine.deleteList(f.ids["Trip"]!)
        f.model.openOnly(f.place("Work"))
        f.model.openAgain(saved)
        #expect(f.open == ["Home", "Shop"])
    }

    /// At every moment of a move the lists lie side by side, and each row is as wide as its list has room for.
    /// On a Retina screen and on one that isn't (whole points only).
    @Test(arguments: [1.0, 2.0]) func nothingOverlapsOnTheWay(scale: Double) async throws {
        let f = try await Fixture(scale: scale)
        Motion.watched = true
        defer { Motion.watched = false; f.close() }
        func watch(_ step: String) throws {
            for p in stride(from: 0.0, through: 0.95, by: 0.05) {
                f.pages.place(at: p)
                f.pages.view.layoutSubtreeIfNeeded()
                let shown = f.pages.pages.filter { !$0.view.isHidden }
                for (a, b) in zip(shown, shown.dropFirst()) { #expect(a.view.frame.maxX <= b.view.frame.minX, "\(step) \(p)") }
                for page in shown {
                    let row = try #require(page.table.rowView(atRow: 0, makeIfNecessary: true)), room = page.view.bounds
                    let frame = row.convert(row.bounds, to: page.view)
                    #expect(frame.minX >= 11 && frame.maxX <= room.maxX - 11, "\(step) \(p): the row is \(frame.minX)–\(frame.maxX) of \(room.maxX)")
                    #expect(page.menuButton.frame.maxX < room.maxX, "\(step) \(p)")
                }
            }
            f.pages.place(at: 1)
        }
        f.toggle("Home")
        try watch("one beside another")
        f.toggle("Shop")
        try watch("a third")
        f.toggle("Home")
        try watch("the middle one closes")
        f.toggle("Trip")
        try watch("the first closes")
    }

    // MARK: More than fit

    /// The lists on screen and where each starts, left to right.
    func onScreen(_ f: Fixture) -> [String] {
        f.pages.pages.filter { !$0.view.isHidden }.map { "\($0.titleLabel.stringValue) \(Int($0.view.frame.minX))" }
    }

    /// Four in 800: two whole ones, 360 wide, and 32 of the next. The one just opened is in view, as far right as it goes.
    @Test func moreThanFitScrollSideways() async throws {
        let f = try await Fixture(width: 800)
        defer { f.close() }
        f.toggle("Home")
        #expect(onScreen(f) == ["Trip 16", "Home 408"])
        f.toggle("Shop")
        f.toggle("Work")
        #expect(onScreen(f) == ["Home -328", "Shop 48", "Work 424"])
        #expect(f.pages.pages.allSatisfy { $0.view.frame.width == 360 })
        // The first is brought back when it's the one in use, at the left edge.
        f.model.activate()
        #expect(onScreen(f) == ["Trip 16", "Home 392", "Shop 768"])
    }

    /// A click in a list partly past the edge: the lists move once the button is up.
    @Test func theListsWaitForTheMouseButton() async throws {
        let f = try await Fixture(width: 800)
        defer { f.close() }
        for list in ["Home", "Shop", "Work"] { f.toggle(list) }
        var held = true
        f.pages.mouseIsDown = { held }
        f.model.activate()
        #expect(onScreen(f) == ["Home -328", "Shop 48", "Work 424"])
        held = false
        for _ in 0..<100 where onScreen(f).first != "Trip 16" { try await Task.sleep(for: .milliseconds(20)) }
        #expect(onScreen(f) == ["Trip 16", "Home 392", "Shop 768"])
    }

    @Test func itComesToRestWithAListAtTheLeft() async throws {
        let f = try await Fixture(width: 800)
        defer { f.close() }
        f.model.openAll(["Trip", "Home", "Shop", "Work"].map(f.place))
        #expect(onScreen(f) == ["Trip 16", "Home 392", "Shop 768"])
        // Under the fingers it goes where they go.
        f.pages.grab()
        f.pages.pull(by: 100)
        #expect(try f.page("Trip").view.frame.minX == -84)
        // Let go near where it was: back. Further on: the next one. A flick: the next one too.
        f.pages.letGo(speed: 0)
        #expect(onScreen(f) == ["Trip 16", "Home 392", "Shop 768"])
        f.pages.grab()
        f.pages.pull(by: 250)
        f.pages.letGo(speed: 0)
        #expect(onScreen(f) == ["Home 16", "Shop 392", "Work 768"])
        f.pages.grab()
        f.pages.pull(by: -20)
        f.pages.letGo(speed: -400)
        #expect(onScreen(f) == ["Trip 16", "Home 392", "Shop 768"])
        // Past the start it gives a little, and comes back.
        f.pages.grab()
        f.pages.pull(by: -300)
        let pulled = try f.page("Trip").view.frame.minX
        #expect(pulled > 16 && pulled < 80)
        f.pages.letGo(speed: -2000)
        #expect(onScreen(f) == ["Trip 16", "Home 392", "Shop 768"])
    }

    /// Scrolled away, the list in use is one you see; not while a to-do is open in it.
    @Test func keysGoToAListOnScreen() async throws {
        let f = try await Fixture(width: 800)
        defer { f.close() }
        f.model.openAll(["Trip", "Home", "Shop", "Work"].map(f.place))
        #expect(f.pages.activeTasks === (try f.page("Trip")))
        f.pages.step(forward: true)
        #expect(f.pages.activeTasks === (try f.page("Home")))
        #expect(onScreen(f) == ["Home 16", "Shop 392", "Work 768"])
        try await f.select("Dishes", in: "Home")
        f.pages.step(forward: true)
        #expect(f.pages.activeTasks === (try f.page("Home")))
    }

    /// An open to-do is in view with its list, and a window made wider or narrower keeps the same list at the left.
    @Test func theOpenToDoIsInViewAndTheWindowsWidthChangesNothing() async throws {
        let f = try await Fixture(width: 800)
        defer { f.close() }
        f.model.openAll(["Trip", "Home", "Shop", "Work"].map(f.place))
        f.pages.step(forward: true)
        for width in [700.0, 900, 640] {
            f.window.setContentSize(NSSize(width: width, height: 600))
            f.pages.view.layoutSubtreeIfNeeded()
            #expect(try f.page("Home").view.frame.minX == 16, "\(width)")
        }
        try await f.select("Milk", in: "Shop")
        f.pages.view.layoutSubtreeIfNeeded()
        let shop = try f.page("Shop").view.frame, detail = try #require(f.pages.openHost).frame
        #expect(shop.minX >= 16 && detail.minX == shop.maxX + 2 && detail.maxX <= 640 - 16)
    }

    @Test func aFolderOpensItsLists() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let family = try await f.model.engine.createPrivateFolder(title: "Family")
        func folder(_ lists: [String]) throws -> SidebarNode {
            SidebarNode(.privateFolder(family), title: "Family", children: try lists.map { SidebarNode(.list(try #require(f.model.list(f.ids[$0]!))), title: $0) })
        }
        f.model.openAll(try folder([]).lists)
        #expect(f.open == ["Trip"])
        f.model.openAll(try folder(["Shop", "Home"]).lists)
        #expect(f.open == ["Shop", "Home"])
        #expect(f.pages.activeTasks === f.pages.tasks)
        f.model.goBack()
        #expect(f.open == ["Trip"])
    }

    /// Esc as the keyboard sends it: the open item, then a list each time, from the right, until there's one.
    @Test func escClosesTheItemThenAListEachTime() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.model.openAll(["Trip", "Home", "Shop", "Work"].map(f.place))
        try await f.select("Milk", in: "Shop")
        f.window.makeFirstResponder(try f.page("Work").table)
        func esc() throws {
            let keys = try #require(f.window.firstResponder as? TaskTableView, "the keys are nobody's")
            keys.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: f.window.windowNumber, context: nil,
                                                             characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
        }
        try esc()
        #expect(f.open == ["Trip", "Home", "Shop", "Work"] && f.model.pages.allSatisfy(\.selectedTaskIDs.isEmpty))
        for left in [["Trip", "Home", "Shop"], ["Trip", "Home"], ["Trip"], ["Trip"]] {
            try esc()
            #expect(f.open == left)
            #expect(f.window.firstResponder === f.pages.activeTasks.table)
        }
    }

    /// Option-Return in the command bar: a list, or an item with its list.
    @Test func theCommandBarOpensAColumn() async throws {
        let f = try await Fixture(width: 1400)
        defer { f.close() }
        f.model.openBeside(f.place("Home"))
        #expect(f.open == ["Trip", "Home"])
        #expect(f.pages.activeTasks === (try f.page("Home")))
        f.model.openBeside(f.place("Shop"), item: f.ids["Milk"]!)
        #expect(f.open == ["Trip", "Home", "Shop"])
        try await f.select("Milk", in: "Shop")
        #expect(f.pages.activeDetail.titleField.stringValue == "Milk")
        // One that's open stays, and is the one in use.
        f.model.openBeside(f.place("Trip"), item: f.ids["Pack"]!)
        #expect(f.open == ["Trip", "Home", "Shop"])
        #expect(f.model.selectedTaskIDs == [f.ids["Pack"]!] && f.pages.activeTasks === f.pages.tasks)
    }

    /// To-dos held at the edge bring the next list in.
    @Test func draggingToTheEdgeGoesOn() async throws {
        let f = try await Fixture(width: 800)
        defer { f.close() }
        f.model.openAll(["Trip", "Home", "Shop", "Work"].map(f.place))
        let edge = f.pages.view.convert(NSPoint(x: 790, y: 300), to: nil)
        // Seven looks, 0.1 s apart, by a clock of its own: other tests can hold the main queue up for longer.
        for i in 0..<7 { f.pages.dragged(over: edge, now: 100 + Double(i) * 0.1) }
        #expect(onScreen(f) == ["Home 16", "Shop 392", "Work 768"])
    }

    // MARK: Dragging from one list to another

    @Test func aToDoGoesToItsPlaceInTheOtherList() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.toggle("Home")
        let home = try f.page("Home"), undo = try #require(f.window.undoManager)
        #expect(home.take([f.ids["Pack"]!, f.ids["Map"]!], above: 1))
        #expect(try await f.shows("Home", ["Laundry", "Pack", "Map", "Dishes", "Plants"]))
        #expect(try await f.shows("Trip", ["Tickets"]))
        undo.undo()
        #expect(try await f.shows("Home", ["Laundry", "Dishes", "Plants"]))
        #expect(try await f.shows("Trip", ["Pack", "Tickets", "Map"]))
        undo.redo()
        #expect(try await f.shows("Home", ["Laundry", "Pack", "Map", "Dishes", "Plants"]))
    }

    /// Until the to-do is there, its row is unseen in the list it goes to, and only there, however often both are drawn.
    @Test func onlyTheRowItLandsInIsUnseen() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.toggle("Home")
        let trip = try f.page("Trip"), home = try f.page("Home"), pack = f.ids["Pack"]!
        let frame = trip.table.rect(ofRow: 0), picture = NSImage(size: frame.size)
        trip.dragMorphs = [pack: DragLook.Morph(rowFrame: frame, rowImage: picture, cardFrame: frame, cardImage: picture)]
        #expect(home.take([pack], above: 1))
        #expect(try await f.shows("Home", ["Laundry", "Pack", "Dishes", "Plants"]))
        #expect(try await f.shows("Trip", ["Tickets", "Map"]))
        func unseen(_ page: TaskListViewController) -> [Int] {
            var rows: [Int] = []
            page.table.layoutSubtreeIfNeeded()
            page.table.enumerateAvailableRowViews { view, row in if view.alphaValue < 1 { rows.append(row) } }
            return rows
        }
        trip.beginLanding(moved: .zero, on: home)
        for page in [trip, home] { page.table.reloadData() }
        #expect(unseen(trip) == [] && unseen(home) == [1])
        trip.endLanding()
        #expect(unseen(trip) == [] && unseen(home) == [])
    }

    @Test func aSortedListPutsItWhereItsOrderDoes() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.model.engine.setSort(listID: f.ids["Home"]!, "alpha")
        f.toggle("Home")
        let home = try f.page("Home"), pack = f.ids["Pack"]!
        #expect(home.arrival([pack], above: 0) == .anywhere)
        #expect(home.take([pack], above: 0))
        #expect(try await f.shows("Home", ["Dishes", "Laundry", "Pack", "Plants"]))
        // It's there already: there's nothing to drop.
        #expect(home.arrival([pack], above: 0) == nil)
    }

    @Test func aSmartListMarksItAndASearchTakesNothing() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.model.toggleBeside(.smart(.completed))
        #expect(try #require(f.pages.pages.last).arrival([f.ids["Pack"]!], above: 0) == nil)
        f.model.arrange(OpenLists(f.place("Trip"), beside: [.search]))
        #expect(try #require(f.pages.pages.last).arrival([f.ids["Pack"]!], above: 0) == nil)
        f.model.arrange(OpenLists(f.place("Trip"), beside: [.smart(.starred)]))
        #expect(try #require(f.pages.pages.last).arrival([f.ids["Pack"]!], above: 0) == .anywhere)
    }

    /// While to-dos are dragged neither list moves its rows, whatever syncs; both are drawn anew once let go.
    @Test func bothListsHoldStillDuringADrag() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.toggle("Home")
        let trip = try f.page("Trip"), home = try f.page("Home")
        trip.draggingBegan()
        try await f.model.engine.deleteTask(f.ids["Laundry"]!)
        home.reload()
        #expect(home.rowLines == ["Laundry", "Dishes", "Plants"])
        trip.draggingEnded()
        #expect(try await f.shows("Home", ["Dishes", "Plants"]))
        #expect(!home.heldForDrag)
    }
}

/// A window as on a screen with this many pixels to a point.
private final class ScaledWindow: NSWindow {
    var scale: CGFloat?
    override var backingScaleFactor: CGFloat { scale ?? super.backingScaleFactor }
}
