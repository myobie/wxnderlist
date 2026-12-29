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

    /// Every name whole: none is cut short while there's room.
    @Test func namesAreShownWhole() async throws {
        let s = try await searching()
        defer { s.fixture.close() }
        func whole(_ label: NSTextField) -> Bool { label.cell!.cellSize.width <= label.frame.width + 0.01 }
        s.model.look(for: ItemQuery("who:me due:week"))
        try s.type("due")
        s.fixture.window.contentView?.layoutSubtreeIfNeeded()
        #expect(s.field.pills.count == 2 && s.field.offered.rows.count > 3)
        for pill in s.field.pills { #expect(whole(pill.text), "\(pill.label)") }
        for row in s.field.offered.rows { #expect(whole(row.label), "\(row.label.stringValue)") }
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

    @Test func aHiddenSmartListOpenLightsNoRow() async throws {
        let s = try await searching()
        defer { s.fixture.close() }
        let sidebar = SidebarViewController(model: s.model)
        sidebar.view.frame = NSRect(x: 0, y: 0, width: 240, height: 700)
        sidebar.view.layoutSubtreeIfNeeded()
        func lit() -> [Int] { (0..<sidebar.outline.numberOfRows).filter { (sidebar.outline.rowView(atRow: $0, makeIfNecessary: true) as? SidebarRowView)?.open == true } }
        s.model.selection = .search
        sidebar.selectCurrent()
        #expect(lit().count == 1)
        s.model.editQuery(of: .smart(.completed))
        sidebar.selectCurrent()
        #expect(lit().isEmpty && sidebar.outline.selectedRow == -1)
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

    @Test func aSmartListIsChangedWhereItsResultsShow() async throws {
        let s = try await searching()
        defer { s.fixture.close() }
        try s.model.store.write { db in try db.execute(sql: "UPDATE tasks SET starred = 1, created_by_id = CASE title WHEN 'Milk' THEN 'me' ELSE 'ben' END WHERE title IN ('Milk', 'Eggs')") }
        s.model.editQuery(of: .smart(.starred))
        #expect(s.list.titleLabel.stringValue == "Starred" && s.list.addField.isHidden && !s.field.isHidden)
        #expect(s.field.isTyping && s.field.pills.map(\.label) == ["Starred"])
        #expect(s.titles == ["Milk", "Eggs"])
        #expect(s.list.saveSearchButton.title == "Done")
        // Its rows aren't covered until something is typed or asked for.
        #expect(s.field.offered.isHidden)
        s.press(#selector(NSResponder.moveDown(_:)))
        #expect(!s.field.offered.isHidden)
        s.press(#selector(NSResponder.cancelOperation(_:)))
        #expect(s.field.offered.isHidden && s.model.editingSmart)

        // What it finds follows, and nothing is kept until Save.
        try s.type("me")
        s.press(#selector(NSResponder.insertNewline(_:)))
        #expect(s.titles == ["Milk"])
        #expect(try s.model.store.query(.starred) == .standard(.starred))
        #expect(s.field.ends == [s.list.defaultSearchButton, s.list.saveSearchButton, s.list.clearSearchButton])
        s.list.clearSearch(nil)
        #expect(s.titles == ["Milk", "Eggs"])

        s.model.look(for: ItemQuery("is:starred who:me"))
        s.list.saveSearch(nil)
        try await until { !s.model.editingSmart }
        #expect(try s.model.store.query(.starred) == ItemQuery("is:starred who:me"))
        #expect(!s.list.addField.isHidden && s.field.isHidden && s.titles == ["Milk"])

        // Its own again.
        s.model.editQuery(of: .smart(.starred))
        s.list.useDefaultQuery(nil)
        #expect(s.titles == ["Milk", "Eggs"])
        // Going elsewhere lets go of what wasn't saved.
        s.model.selection = .smart(.today)
        s.model.selection = .smart(.starred)
        #expect(s.model.query == nil && s.titles == ["Milk"])

        // Esc with nothing changed is done.
        s.model.editQuery(of: .smart(.starred))
        s.press(#selector(NSResponder.cancelOperation(_:)))
        #expect(!s.model.editingSmart)
    }

    @Test func settingsSaysWhatEachLooksForAndItsPencilsOpenThem() async throws {
        let s = try await searching()
        defer { s.fixture.close() }
        let pane = ListsPane(model: s.model) { _ in }
        func texts(_ view: NSView) -> [String] { ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts) }
        func tips(_ view: NSView) -> [String] { ((view as? NSTextField)?.toolTip.map { [$0] } ?? []) + view.subviews.flatMap(tips) }
        #expect(tips(pane.view).contains("Due today") && tips(pane.view).contains("Everything") && tips(pane.view).contains("Assigned to my agents"))
        // Every smart list has its pencil, and the menus end on one line.
        pane.view.frame = NSRect(x: 0, y: 0, width: 520, height: 600)
        pane.view.layoutSubtreeIfNeeded()
        func all<V: NSView>(_ type: V.Type, _ view: NSView) -> [V] { ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { all(type, $0) } }
        let menus = all(NSPopUpButton.self, pane.view)
        #expect(menus.count == Store.SmartList.allCases.count)
        #expect(Set(menus.map { $0.convert($0.bounds, to: pane.view).maxX.rounded() }).count == 1)
        try await s.model.engine.setQuery(.today, ItemQuery("due:today is:starred"))
        let saved = try await s.model.engine.addSavedSearch("🥚 Breakfast", ItemQuery("eggs"))
        pane.reload()
        #expect(tips(pane.view).contains("Due today, Starred"))
        #expect(texts(pane.view).contains("🥚") && texts(pane.view).contains("Breakfast") && tips(pane.view).contains("“eggs”"))

        let button = NSButton()
        button.identifier = .init("today")
        pane.editSmart(button)
        #expect(s.model.selection == .smart(.today) && s.field.pills.map(\.label) == ["Due today", "Starred"])
        button.identifier = .init(saved.id)
        pane.editSaved(button)
        #expect(s.model.selection == .saved(saved.id) && s.titles == ["Eggs"] && s.field.isTyping)
        pane.addNew()
        #expect(s.model.selection == .search && s.model.query == ItemQuery())

        // Renamed there: its icon stays unless another is typed.
        func rename(_ text: String) throws {
            func field(_ view: NSView) -> NSTextField? { (view as? NSTextField).flatMap { $0.identifier?.rawValue == saved.id ? $0 : nil } ?? view.subviews.lazy.compactMap(field).first }
            let name = try #require(field(pane.view))
            name.stringValue = text
            pane.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: name))
        }
        try rename("Brunch")
        try await until { try s.model.store.savedSearch(saved.id)?.title == "🥚 Brunch" }
        try rename("🥐 Brunch")
        try await until { try s.model.store.savedSearch(saved.id)?.title == "🥐 Brunch" }
        try rename(" ")
        #expect(try s.model.store.savedSearch(saved.id)?.title == "🥐 Brunch")
    }
}
