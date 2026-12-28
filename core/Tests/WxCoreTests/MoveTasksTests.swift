import Testing
@testable import WxCore

/// To-dos moved to a place in another list, several in one write (dragging between lists side by side).
struct MoveTasksTests {
    struct Lists {
        let engine: SyncEngine, from: String, to: String
        func titles(_ list: String) throws -> [String] { try engine.store.sortedTasks(inList: list).map(\.title) }
        func shared(_ list: String) throws -> [String] { try engine.store.tasks(inList: list).map(\.title) }
        func id(_ title: String) throws -> String { try #require(try engine.store.fetchAll(TaskRecord.self).first { $0.title == title }).id }
    }

    func lists() async throws -> Lists {
        let engine = try SyncEngine(store: try Store(), transport: NoServer(), userID: "me")
        try await engine.setSetting("new_todo_position", "bottom")
        let from = try await engine.createList(title: "Trip"), to = try await engine.createList(title: "Home")
        for title in ["Pack", "Tickets", "Map"] { _ = try await engine.createTask(listID: from.id, title: title) }
        for title in ["Water plants", "Laundry", "Dishes"] { _ = try await engine.createTask(listID: to.id, title: title) }
        return Lists(engine: engine, from: from.id, to: to.id)
    }

    @Test func theyGoToTheirPlaceInTheOrderTheyWereIn() async throws {
        let l = try await lists()
        try await l.engine.moveTasks([l.id("Pack"), l.id("Map")], toList: l.to, .before(l.id("Laundry")))
        #expect(try l.titles(l.to) == ["Water plants", "Pack", "Map", "Laundry", "Dishes"])
        #expect(try l.titles(l.from) == ["Tickets"])
        try await l.engine.moveTasks([l.id("Tickets")], toList: l.to, .bottom)
        #expect(try l.titles(l.to).last == "Tickets")
    }

    @Test func undoingPutsThemBackWhereTheyWere() async throws {
        let l = try await lists()
        let before = try l.engine.store.tasks(inList: l.from).filter { $0.title != "Tickets" }.map { (id: $0.id, listID: $0.listID, position: $0.position) }
        try await l.engine.moveTasks(before.map(\.id), toList: l.to, .top)
        try await l.engine.putBack(before)
        #expect(try l.titles(l.from) == ["Pack", "Tickets", "Map"])
        #expect(try l.titles(l.to) == ["Water plants", "Laundry", "Dishes"])
    }

    /// In a list I order by hand the place is in my order; everyone else sees them at the end.
    @Test func inMyOwnOrderThePlaceIsMine() async throws {
        let l = try await lists()
        try await l.engine.setSort(listID: l.to, "manual")
        try await l.engine.moveTasks([l.id("Pack"), l.id("Map")], toList: l.to, .before(l.id("Laundry")), privately: true)
        #expect(try l.titles(l.to) == ["Water plants", "Pack", "Map", "Laundry", "Dishes"])
        #expect(try l.shared(l.to) == ["Water plants", "Laundry", "Dishes", "Pack", "Map"])
    }

    /// One that's gone: nothing moves.
    @Test func allOfThemOrNone() async throws {
        let l = try await lists()
        let pack = try l.id("Pack")
        await #expect(throws: (any Error).self) { try await l.engine.moveTasks([pack, "gone"], toList: l.to, .top) }
        #expect(try l.titles(l.from) == ["Pack", "Tickets", "Map"])
        #expect(try l.titles(l.to) == ["Water plants", "Laundry", "Dishes"])
    }
}
