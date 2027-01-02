import Foundation
import Testing
@testable import WxCore

/// A to-do dropped into another group: it changes to belong there and stays where it was dropped, in one write.
struct GroupDropPlaceTests {
    func engine(_ titles: [String], due: String? = nil) async throws -> (engine: SyncEngine, list: String) {
        let engine = try SyncEngine(store: try Store(), transport: NoServer(), userID: "me")
        try await engine.setSetting("new_todo_position", "bottom")
        let list = try await engine.createList(title: "Errands").id
        try await add(titles, to: list, engine, due: due)
        return (engine, list)
    }

    func add(_ titles: [String], to list: String, _ engine: SyncEngine, due: String? = nil) async throws {
        for title in titles {
            let task = try await engine.createTask(listID: list, title: title)
            if let due { try await engine.updateTask(task.id) { $0.dueDate = due } }
        }
    }

    /// Drops `title` into `section`, above its `above`th to-do, as the iPhone does.
    func drop(_ title: String, from: String, into section: String, above: Int, by grouping: Grouping = .tag,
              shown: [TaskRecord], _ engine: SyncEngine, in order: SyncEngine.PlaceOrder = .shared) async throws {
        let store = engine.store
        let task = try #require(shown.first { $0.title == title })
        let ids = try #require(try store.sections(shown, by: grouping)?.first { $0.id == section }).tasks.map(\.id)
        let change = try #require(try store.groupDrop([(task: task, from: from)], on: section, by: grouping).first)
        let placement = try #require(GroupReorder.placement(section: ids, dragged: [task.id], above: above))
        try await engine.apply(change.change, to: task.id, at: placement, in: order)
    }

    func titles(_ tasks: [TaskRecord], in section: String, by grouping: Grouping = .tag, _ store: Store) throws -> [String] {
        try store.sections(tasks, by: grouping)?.first { $0.id == section }?.tasks.map(\.title) ?? []
    }

    @Test(arguments: [(0, ["Oats #shop", "Milk #shop", "Rice #shop"]), (1, ["Milk #shop", "Oats #shop", "Rice #shop"]), (2, ["Milk #shop", "Rice #shop", "Oats #shop"])])
    func itStaysWhereItWasDropped(above: Int, wanted: [String]) async throws {
        let (engine, list) = try await engine(["Milk #shop", "Rice #shop", "Stamps", "Oats"])
        let store = engine.store, writes = Writes()
        let observer = store.observeChanges { _ in writes.add() }
        defer { observer.cancel() }
        try await drop("Oats", from: "tag", into: "tag:shop", above: above, shown: store.tasks(inList: list), engine)
        #expect(try titles(store.tasks(inList: list), in: "tag:shop", store) == wanted)
        #expect(writes.count == 1, "its tag and its place are one write")
    }

    /// In two groups, dragged from one to the other, where it already is: it loses the first tag and moves there.
    @Test func oneInBothGroups() async throws {
        let (engine, list) = try await engine(["Milk #shop", "Rice #shop", "Tape #home #shop"])
        try await drop("Tape #home #shop", from: "tag:home", into: "tag:shop", above: 0, shown: engine.store.tasks(inList: list), engine)
        #expect(try engine.store.tasks(inList: list).map(\.title) == ["Tape #shop", "Milk #shop", "Rice #shop"])
    }

    @Test func inMyOwnOrderThePlaceIsMine() async throws {
        let (engine, list) = try await engine(["Milk #shop", "Rice #shop", "Oats"])
        try await engine.setSort(listID: list, "manual")
        try await drop("Oats", from: "tag", into: "tag:shop", above: 0, shown: engine.store.sortedTasks(inList: list), engine, in: .mine)
        #expect(try engine.store.sortedTasks(inList: list).map(\.title) == ["Oats #shop", "Milk #shop", "Rice #shop"])
        #expect(try engine.store.tasks(inList: list).map(\.title) == ["Milk #shop", "Rice #shop", "Oats #shop"])
    }

    /// Starring puts a to-do at the top; dropped lower among the starred ones, it stays lower.
    @Test(arguments: [SyncEngine.PlaceOrder.shared, .mine]) func aStarDoesntMoveIt(order: SyncEngine.PlaceOrder) async throws {
        let (engine, list) = try await engine(["Milk", "Rice", "Oats"])
        for task in try engine.store.tasks(inList: list) where task.title != "Oats" { try await engine.updateTask(task.id) { $0.starred = true } }
        if order == .mine { try await engine.setSort(listID: list, "manual") }
        let before = try engine.store.sortedTasks(inList: list)
        try await drop("Oats", from: "starred:no", into: "starred:yes", above: 1, by: .starred, shown: before, engine, in: order)
        #expect(try engine.store.sortedTasks(inList: list).map(\.title) == [before[0].title, "Oats", before[1].title])
    }

    /// Today is by position across lists: the place is among all of its to-dos.
    @Test func inTodayAcrossLists() async throws {
        let today = Store.localDate()
        let (engine, _) = try await engine(["Milk #shop", "Rice #shop"], due: today)
        let other = try await engine.createList(title: "Home").id
        try await add(["Paint", "Oats"], to: other, engine, due: today)
        try await drop("Oats", from: "tag", into: "tag:shop", above: 1, shown: engine.store.smartList(.today), engine, in: .smart(.today))
        #expect(try titles(engine.store.smartList(.today), in: "tag:shop", engine.store) == ["Milk #shop", "Oats #shop", "Rice #shop"])
    }

    /// By list, it moves to that list, to that place in it.
    @Test func intoAnotherList() async throws {
        let today = Store.localDate()
        let (engine, list) = try await engine(["Milk", "Rice"], due: today)
        let other = try await engine.createList(title: "Home").id
        try await add(["Oats"], to: other, engine, due: today)
        try await drop("Oats", from: "list:" + other, into: "list:" + list, above: 1, by: .list, shown: engine.store.smartList(.today), engine, in: .smart(.today))
        #expect(try engine.store.tasks(inList: list).map(\.title) == ["Milk", "Oats", "Rice"])
        #expect(try titles(engine.store.smartList(.today), in: "list:" + list, by: .list, engine.store) == ["Milk", "Oats", "Rice"])
    }

    /// A neighbour that's gone: neither the tag nor the place changes.
    @Test func bothOrNeither() async throws {
        let (engine, list) = try await engine(["Milk #shop", "Oats"])
        let oats = try #require(try engine.store.tasks(inList: list).last)
        await #expect(throws: (any Error).self) { try await engine.apply(.title("Oats #shop"), to: oats.id, at: .before("gone"), in: .shared) }
        #expect(try engine.store.tasks(inList: list).map(\.title) == ["Milk #shop", "Oats"])
    }

    final class Writes: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add() { lock.withLock { n += 1 } }
        var count: Int { lock.withLock { n } }
    }
}
