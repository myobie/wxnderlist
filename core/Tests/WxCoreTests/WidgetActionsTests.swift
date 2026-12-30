import Foundation
import Testing
@testable import WxCore

/// A server that answers GET tasks with a revision, refuses the first PUT
/// with a 409 (someone else changed it), then accepts.
final class FakeServer: ApiTransport, @unchecked Sendable {
    var calls: [String] = []
    var revision = 3
    var conflictOnce = true

    func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue {
        calls.append("\(method) \(path)")
        switch method {
        case "GET":
            return ["objects": [["id": "t1", "revision": .number(Double(revision)), "completed": false]]]
        default:
            if conflictOnce {
                conflictOnce = false
                revision = 4
                throw ApiError(status: 409, body: "conflict")
            }
            #expect(params["revision"]?.intValue == 4)
            #expect(params["completed"]?.boolValue == true)
            return ["object": ["id": "t1"]]
        }
    }
}

struct WidgetActionsTests {
    @Test func completingFromAWidgetQueuesUpdatesTheSnapshotAndRetriesConflicts() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("widget-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        WidgetSnapshot(date: "2026-11-27", items: [
            .init(id: "t1", title: "Call mom", list: "Inbox", overdue: false, starred: false),
            .init(id: "t2", title: "Pay rent", list: "Home", overdue: true, starred: true),
        ], count: 2).save(base: base)

        let server = FakeServer()
        #expect(await WidgetActions.complete("t1", base: base, transport: server))
        #expect(server.calls == ["GET /tasks", "PUT /tasks/t1", "GET /tasks", "PUT /tasks/t1"])
        #expect(WidgetSnapshot.load(base: base)?.items.map(\.id) == ["t2"])
        #expect(WidgetSnapshot.load(base: base)?.count == 1)
        #expect(WidgetActions.queued(base: base) == ["t1"])

        // The app applies the queue to its store (and empties it).
        let engine = try SyncEngine(store: try Store(), transport: NoServer(), userID: "me")
        let list = try await engine.createList(title: "Inbox")
        let task = try await engine.createTask(listID: list.id, title: "Call mom", id: "t1")
        #expect(try await engine.applyWidgetActions(base: base) == 1)
        #expect(try engine.store.fetch(TaskRecord.self, id: task.id)?.completed == true)
        #expect(WidgetActions.queued(base: base).isEmpty)
    }

    /// The List widget: each list's open to-dos (not pages, not done) in the list's order, Inbox
    /// first; the one picked, or the Inbox when none is (or it's gone); ticking one drops it.
    @Test func listSnapshotsShowAListsOpenToDos() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("widget-lists-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let engine = try SyncEngine(store: try Store(), transport: NoServer(), userID: "me")
        let chores = try await engine.createList(title: "🧹 Chores")
        var inbox = try await engine.createList(title: "Inbox")
        inbox.isInbox = true
        let stored = inbox
        try await engine.store.write { db in try stored.update(db) }
        let dishes = try await engine.createTask(listID: chores.id, title: "Dishes")
        let laundry = try await engine.createTask(listID: chores.id, title: "Laundry")
        let done = try await engine.createTask(listID: chores.id, title: "Trash")
        try await engine.updateTask(done.id) { $0.completed = true }
        _ = try await engine.createTask(listID: inbox.id, title: "Call mom")

        let snapshot = try WidgetSnapshot.make(engine.store)
        #expect(snapshot.lists?.map(\.title) == ["Inbox", "Chores"])
        let shown = snapshot.list(chores.id)
        #expect(shown?.emoji == "🧹")
        // The list's order (a new to-do goes at the top).
        #expect(shown?.items.map(\.title) == ["Laundry", "Dishes"])
        #expect(shown?.count == 2)
        #expect(snapshot.list(nil)?.title == "Inbox")
        #expect(snapshot.list("gone")?.title == "Inbox")

        snapshot.save(base: base)
        _ = await WidgetActions.complete(dishes.id, base: base, transport: NoServer())
        let after = WidgetSnapshot.load(base: base)?.list(chores.id)
        #expect(after?.items.map(\.id) == [laundry.id])
        #expect(after?.count == 1)
    }

    /// A widget follows the list's Sort By in the app, and has the first to-dos of each of its own
    /// orders, however long the list is.
    @Test func aWidgetSortsAsTheListOrItsOwnWay() async throws {
        let engine = try SyncEngine(store: try Store(), transport: NoServer(), userID: "me")
        let trip = try await engine.createList(title: "Trip")
        // Made in this order, each at the top; every 7th due, the later made the sooner.
        var made: [TaskRecord] = []
        for i in 1...60 {
            made.append(try await engine.createTask(listID: trip.id, title: "Item \((i * 37) % 61)", dueDate: i % 7 == 0 ? Store.localDate(addingDays: 100 - i) : nil))
        }
        func ids(_ sort: WidgetSnapshot.Sort) throws -> [String] { try #require(WidgetSnapshot.make(engine.store).list(trip.id)).first(sort).map(\.id) }
        func first(_ sort: String?) throws -> [String] {
            Array(ListSort.sorted(try engine.store.tasks(inList: trip.id), sort: sort, manualOrder: [], id: \.id, title: \.title, due: \.dueDate).prefix(12)).map(\.id)
        }
        #expect(try ids(.list) == first(nil) && ids(.due) == first("due") && ids(.alpha) == first("alpha") && ids(.recent) == first("recent"))
        #expect(try Set([ids(.list), ids(.due), ids(.alpha)]).count == 3, "the orders don't differ")
        #expect(try WidgetSnapshot.make(engine.store).list(trip.id)?.count == 60)
        // The list sorted another way in the app: the widget shows it that way.
        try await engine.setSort(listID: trip.id, "alpha")
        #expect(try ids(.list) == first("alpha") && ids(.recent) == first("recent"))
    }

    /// Today in the app's order: what's overdue first, then by position across lists; or by due date.
    @Test func todaysWidgetSortsAsTheApp() async throws {
        let engine = try SyncEngine(store: try Store(), transport: NoServer(), userID: "me")
        let home = try await engine.createList(title: "Home")
        let today = Store.localDate(), tomorrow = Store.localDate(addingDays: 1)
        // (The last made is first in its list.)
        for (title, day) in [("Rent", 0), ("Late", -1), ("Dishes", 0), ("Later still", -5), ("Bins", 1), ("Ants", 1)] {
            _ = try await engine.createTask(listID: home.id, title: title, dueDate: Store.localDate(addingDays: day))
        }
        let made = try WidgetSnapshot.make(engine.store)
        func titles(_ kind: Store.SmartList, _ day: String, _ sort: WidgetSnapshot.Sort) -> [String]? { made.on(day).list(WidgetSnapshot.id(kind))?.first(sort).map(\.title) }
        #expect(titles(.today, today, .list) == ["Later still", "Late", "Dishes", "Rent"])
        #expect(titles(.today, today, .alpha) == ["Dishes", "Late", "Later still", "Rent"])
        #expect(titles(.tomorrow, today, .list) == ["Ants", "Bins"])
        // Past midnight, without the app: what was today's is overdue, above the new day's.
        #expect(titles(.today, tomorrow, .list) == ["Later still", "Dishes", "Late", "Rent", "Ants", "Bins"])
        #expect(titles(.today, tomorrow, .due) == ["Later still", "Late", "Dishes", "Rent", "Ants", "Bins"])
    }

    /// A widget can show a smart list: Today and Tomorrow on the day it's showing, the others as the app has them.
    @Test func aWidgetShowsASmartList() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("widget-smart-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let engine = try SyncEngine(store: try Store(), transport: NoServer(), userID: "me")
        let home = try await engine.createList(title: "Home")
        let today = Store.localDate(), tomorrow = Store.localDate(addingDays: 1)
        let rent = try await engine.createTask(listID: home.id, title: "Pay rent", dueDate: today)
        let flights = try await engine.createTask(listID: home.id, title: "Book flights", dueDate: tomorrow)
        _ = try await engine.createTask(listID: home.id, title: "Late", dueDate: Store.localDate(addingDays: -2))
        let fence = try await engine.createTask(listID: home.id, title: "Fence")
        try await engine.updateTask(fence.id) { $0.starred = true; $0.assigneeID = "me" }

        let made = try WidgetSnapshot.make(engine.store)
        func titles(_ kind: Store.SmartList, _ snapshot: WidgetSnapshot) -> Set<String> { Set(snapshot.list(WidgetSnapshot.id(kind))?.items.map(\.title) ?? []) }
        let now = made.on(today)
        #expect(now.smart?.map(\.title) == ["Today", "Tomorrow", "Starred", "Assigned to me", "All"])
        #expect(titles(.today, now) == ["Late", "Pay rent"] && now.list(WidgetSnapshot.id(.today))?.count == 2)
        #expect(titles(.tomorrow, now) == ["Book flights"] && now.list(WidgetSnapshot.id(.tomorrow))?.count == 1)
        #expect(titles(.starred, now) == ["Fence"] && titles(.assigned, now) == ["Fence"])
        #expect(titles(.all, now) == ["Late", "Pay rent", "Book flights", "Fence"])
        // Past midnight, without the app: tomorrow's is today's, and what was today's is late.
        let later = made.on(tomorrow)
        #expect(titles(.today, later) == ["Late", "Pay rent", "Book flights"] && titles(.tomorrow, later).isEmpty)
        #expect(later.list(WidgetSnapshot.id(.all))?.items.first { $0.id == rent.id }?.overdue == true)
        // Ticked, it goes from all of them.
        made.save(base: base)
        for id in [flights.id, fence.id] { _ = await WidgetActions.complete(id, base: base, transport: NoServer()) }
        let after = try #require(WidgetSnapshot.load(base: base)).on(today)
        #expect(titles(.tomorrow, after).isEmpty && titles(.starred, after).isEmpty && titles(.all, after) == ["Late", "Pay rent"])
        #expect(after.list(WidgetSnapshot.id(.all))?.count == 2 && after.list(WidgetSnapshot.id(.tomorrow))?.count == 0)
        // A list's id never reads as a smart list's, nor the other way round.
        #expect(WidgetSnapshot.smartList(home.id) == nil && WidgetSnapshot.smartList("smart:starred") == .starred && WidgetSnapshot.smartList("smart:nope") == nil)
    }

    /// The share sheet takes the page's title once it's read, unless a title was typed.
    @Test func shareTitleIsThePagesUnlessOneWasTyped() {
        let captured = "www.instagram.com/p/DggC3HBJ4eG"
        #expect(SharedInbox.titleAfterPreview(captured, captured: captured, previewTitle: " A photo by Ann ") == "A photo by Ann")
        #expect(SharedInbox.titleAfterPreview("Mine", captured: captured, previewTitle: "A photo by Ann") == "Mine")
        #expect(SharedInbox.titleAfterPreview(captured, captured: captured, previewTitle: nil) == captured)
        #expect(SharedInbox.titleAfterPreview(captured, captured: captured, previewTitle: "  ") == captured)
    }

    /// The add field previews what adding would make a link of.
    @Test func theAddFieldPreviewsALinkBeingTyped() {
        #expect(MixedAdd.previewAddress("https://example.com/a") == "https://example.com/a")
        #expect(MixedAdd.previewAddress("Read this https://example.com/a") == "https://example.com/a")
        #expect(MixedAdd.previewAddress("https://example.com/a for later") == "https://example.com/a")
        #expect(MixedAdd.previewAddress("call mom") == nil)
        #expect(MixedAdd.previewAddress("https://") == nil)
        #expect(MixedAdd.previewAddress("see https://example.com/a and more") == nil)
    }

    @Test func authRoundTripsAndSigningOutRemovesIt() {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("widget-auth-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        WidgetActions.saveAuth(.init(server: "http://localhost:4000", token: "abc"), base: base)
        #expect(WidgetActions.loadAuth(base: base)?.token == "abc")
        WidgetActions.saveAuth(nil, base: base)
        #expect(WidgetActions.loadAuth(base: base) == nil)
    }
}
