import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// Search as a place in the sidebar: its field, its pills, saving it, and Settings ▸ Lists.
@MainActor @Suite(.serialized) struct SearchTests {
    typealias Fixture = ListPagesTests.Fixture

    struct Shown {
        let fixture: Fixture
        let list: TaskListViewController
        var model: AppModel { fixture.model }
        var field: QueryField { list.queryField }
        var titles: [String] { list.rows.compactMap { if case .task(let t) = $0 { t.task.title } else { nil } } }

        /// Typed into the field, a letter at a time.
        @MainActor func type(_ text: String) throws {
            if !field.isTyping { try #require(fixture.window.makeFirstResponder(field.field)) }
            for letter in text { (field.field.currentEditor() as? NSTextView)?.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        }

        @MainActor func press(_ selector: Selector) { field.field.currentEditor()?.doCommand(by: selector) }
    }

    func searching() async throws -> Shown {
        let fixture = try await Fixture()
        fixture.model.search("")
        fixture.window.contentView?.layoutSubtreeIfNeeded()
        return Shown(fixture: fixture, list: fixture.pages.pages[0])
    }

    /// Until it's so: the engine writes on its own, and the store says so with the next turn of the main queue.
    func until(_ so: () throws -> Bool) async throws {
        for _ in 0..<200 {
            if try so() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try so())
    }

    @Test func theFieldIsWhereTheAddFieldIs() async throws {
        let s = try await searching()
        defer { s.fixture.close() }
        #expect(s.list.titleLabel.stringValue == "Search")
        #expect(s.list.addField.isHidden && s.list.addWell.isHidden && !s.field.isHidden)
        #expect(s.field.frame == s.list.addWell.frame)
        #expect(s.field.frame.height == 44)
        #expect(s.titles.isEmpty)
        s.model.selection = s.fixture.place("Home")
        #expect(!s.list.addField.isHidden && s.field.isHidden)
    }

    @Test func wordsFindAsTheyreTyped() async throws {
        let s = try await searching()
        defer { s.fixture.close() }
        try s.type("la")
        #expect(s.titles == ["Laundry"])
        #expect(s.field.isTyping)
        try s.type("zz")
        #expect(s.titles.isEmpty)
        #expect(s.field.field.stringValue == "lazz")
    }

    @Test func returnMakesAPillOfWhatsMeant() async throws {
        let s = try await searching()
        defer { s.fixture.close() }
        try s.type("milk me")
        #expect(s.field.offered.chosenOffer?.label == "Me")
        s.press(#selector(NSResponder.insertNewline(_:)))
        #expect(s.model.query == ItemQuery("who:me milk"))
        #expect(s.field.pills.map(\.label) == ["Me"])
        #expect(s.field.field.stringValue == "milk ")

        // A list's name is a word until it's chosen.
        s.model.look(for: ItemQuery())
        try s.type("home")
        #expect(s.field.offered.chosenOffer == nil)
        s.press(#selector(NSResponder.moveDown(_:)))
        #expect(s.field.offered.chosenOffer?.label == "In Home")
        s.press(#selector(NSResponder.insertNewline(_:)))
        #expect(s.titles == ["Laundry", "Dishes", "Plants"])
    }

    @Test func aPillWrittenOutIsOneAfterASpace() async throws {
        let s = try await searching()
        defer { s.fixture.close() }
        try s.type("due:none")
        #expect(s.field.pills.isEmpty)
        try s.type(" ")
        #expect(s.field.pills.map(\.label) == ["No due date"])
        #expect(s.field.field.stringValue == "")
        // Backspace at the start takes it off.
        s.press(#selector(NSResponder.deleteBackward(_:)))
        #expect(s.model.query == ItemQuery())
    }

    @Test func escHidesWhatsOfferedThenLeaves() async throws {
        let s = try await searching()
        defer { s.fixture.close() }
        try s.type("due")
        #expect(!s.field.offered.isHidden)
        s.press(#selector(NSResponder.cancelOperation(_:)))
        #expect(s.field.offered.isHidden && s.field.isTyping)
        s.press(#selector(NSResponder.cancelOperation(_:)))
        #expect(!s.field.isTyping)
        #expect(s.field.offered.superview == nil)
    }

    @Test func pillsThatDontFitGoOnAnotherLine() async throws {
        let s = try await searching()
        defer { s.fixture.close() }
        s.fixture.window.setContentSize(NSSize(width: 420, height: 600))
        s.model.look(for: ItemQuery("who:me due:week is:starred assigned:none kind:todo"))
        s.fixture.window.contentView?.layoutSubtreeIfNeeded()
        #expect(s.field.frame.height > 44)
        #expect(s.field.frame.height == s.field.height)
        #expect(s.field.pills.allSatisfy { $0.frame.maxX <= s.field.bounds.width && $0.frame.maxY <= s.field.height })
        for (i, a) in s.field.pills.enumerated() { for b in s.field.pills[(i + 1)...] { #expect(!a.frame.intersects(b.frame)) } }
        #expect(s.field.pills.allSatisfy { !$0.frame.intersects(s.field.field.frame) })
        s.model.look(for: ItemQuery())
        s.fixture.window.contentView?.layoutSubtreeIfNeeded()
        #expect(s.field.frame.height == 44)
    }

    @Test func savingPutsItInTheSidebar() async throws {
        let s = try await searching()
        defer { s.fixture.close() }
        let sidebar = SidebarViewController(model: s.model)
        _ = sidebar.view
        s.model.look(for: ItemQuery("who:me milk"))
        #expect(!s.list.saveSearchButton.isHidden && s.list.saveSearchButton.title == "Save Search")
        s.list.saveSearch(nil)
        try await until { if case .saved? = s.model.selection { true } else { false } }
        let saved = try #require(try s.model.store.savedSearches().first)
        #expect(saved.title == "Me, “milk”")
        #expect(s.model.selection == .saved(saved.id))
        #expect(s.model.query == ItemQuery("who:me milk"))

        // Changed: not kept until Save, and × puts it back.
        s.model.look(for: ItemQuery("milk"))
        #expect(s.field.ends == [s.list.saveSearchButton, s.list.clearSearchButton])
        #expect(try s.model.store.savedSearch(saved.id)?.query == ItemQuery("who:me milk"))
        s.list.clearSearch(nil)
        #expect(s.model.query == ItemQuery("who:me milk") && s.field.ends.isEmpty)
        s.model.look(for: ItemQuery("eggs"))
        s.list.saveSearch(nil)
        try await until { try s.model.store.savedSearch(saved.id)?.query == ItemQuery("eggs") }
        try await until { s.model.changedQuery == nil }

        // Named with an emoji first, that's its icon.
        try await s.model.engine.updateSavedSearch(saved.id, title: "🥚 Breakfast")
        let node = try #require(sidebar.buildNodes().first { $0.id == "saved:\(saved.id)" })
        #expect(node.emoji == "🥚" && node.title == "Breakfast" && node.count == 1)
        #expect(sidebar.buildNodes().contains { $0.kind == .search })

        // Deleted: the Inbox or nothing, never a search that isn't there.
        try await s.model.engine.deleteSavedSearch(saved.id)
        s.model.repairSelection()
        #expect(s.model.selection != .saved(saved.id))
    }

    @Test func aSmartListIsOnlyMineWithOneClick() async throws {
        let s = try await searching()
        defer { s.fixture.close() }
        let id = s.fixture.ids["Milk"]!, other = s.fixture.ids["Eggs"]!
        try s.model.store.write { db in
            try db.execute(sql: "UPDATE tasks SET starred = 1, created_by_id = CASE id WHEN ? THEN 'me' ELSE 'ben' END WHERE id IN (?, ?)", arguments: [id, id, other])
        }
        s.model.selection = .smart(.starred)
        #expect(s.titles == ["Milk", "Eggs"])
        func pill() throws -> PillButton { try #require(s.list.filterBar.views.compactMap { $0 as? PillButton }.first { $0.title == "Me" }) }
        #expect(!s.list.filterScroll.isHidden)
        #expect(try pill().state == .off)
        try pill().performClick(nil)
        try await until { s.titles == ["Milk"] }
        #expect(try pill().state == .on)
        #expect(try s.model.store.setting("smart_query.starred") == "?is:starred who:me")
        try pill().performClick(nil)
        try await until { s.titles == ["Milk", "Eggs"] }
        // Assigned to me is always you.
        s.model.selection = .smart(.assigned)
        #expect(!s.list.filterBar.views.contains { ($0 as? PillButton)?.title == "Me" } || s.list.filterBar.isHidden)
    }

    @Test func settingsShowsAndChangesWhatEachLooksFor() async throws {
        let s = try await searching()
        defer { s.fixture.close() }
        let pane = ListsPane(model: s.model) { _ in }
        let window = Fixture.window(s.fixture.pages, width: 700)
        window.contentViewController = nil
        window.contentView = pane.view
        func texts(_ view: NSView) -> [String] { ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts) }
        #expect(texts(pane.view).contains("Due today") && texts(pane.view).contains("Starred") && texts(pane.view).contains("Everything"))

        let button = NSButton()
        button.identifier = .init("today")
        pane.editSmart(button)
        #expect(pane.edited == .smart(.today) && pane.field.pills.map(\.label) == ["Due today"])
        pane.field.onChange?(ItemQuery("due:today is:starred"), false)
        pane.done()
        try await until { try s.model.store.query(.today) == ItemQuery("due:today is:starred") }
        #expect(pane.edited == nil)
        pane.reload()
        #expect(texts(pane.view).contains("Due today, Starred"))

        // Its own again.
        pane.editSmart(button)
        pane.other()
        #expect(pane.draft == .standard(.today))
        pane.done()
        try await until { try s.model.store.setting("smart_query.today") == "auto" }

        // A new search needs a name and something to look for.
        pane.addNew()
        pane.done()
        #expect(pane.edited == .new)
        pane.nameField.stringValue = "🥚 Breakfast"
        pane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pane.nameField))
        pane.field.onChange?(ItemQuery("eggs"), false)
        pane.done()
        try await until { try s.model.store.savedSearches().map(\.name) == ["Breakfast"] }
        pane.reload()
        #expect(texts(pane.view).contains("🥚") && texts(pane.view).contains("Breakfast") && texts(pane.view).contains("“eggs”"))
    }
}
