import Foundation
import GRDB
import Testing
@testable import WxCore

struct MixedAddFixtures: Decodable {
    struct Case: Decodable {
        let input: String
        let kind: String
        let title: String
        let url: String?
        let page: String?
        let starred: Bool?
        let due_date: String?
    }
    let now: String
    let time_zone: String
    let cases: [Case]
}

@Suite struct MixedAddTests {
    @Test func sharedFixtures() throws {
        let fixtures = try Fixtures.load("mixed_add.json", as: MixedAddFixtures.self)
        let now = ISO8601DateFormatter().date(from: fixtures.now)!
        let zone = TimeZone(identifier: fixtures.time_zone)!
        for c in fixtures.cases {
            let got = MixedAdd.parse(c.input, now: now, timeZone: zone)
            #expect(got.kind.rawValue == c.kind, "\(c.input): kind")
            #expect(got.title == c.title, "\(c.input): title \(got.title)")
            #expect(got.url == c.url, "\(c.input): url")
            #expect(got.page == c.page, "\(c.input): page")
            #expect(got.starred == (c.starred ?? false), "\(c.input): starred")
            if let due = c.due_date { #expect(got.quick?.dueDate == due, "\(c.input): due") }
        }
    }

    @Test func rowsCarryTheKindAndOldRowsAreToDos() throws {
        let store = try Store()
        try store.write { db in
            try ListRecord(id: "l1", revision: 1, title: "Kitchen").insert(db)
            var link = TaskRecord(id: "t1", revision: 1, listID: "l1", title: "Grout", position: "a0")
            link.kind = .link
            link.url = "https://example.com"
            try link.insert(db)
            // A row saved before kinds existed reads as a to-do.
            try db.execute(sql: "INSERT INTO tasks (id, revision, list_id, title, position, starred, completed) VALUES ('t2', 1, 'l1', 'Old', 'a1', 0, 0)")
        }
        let tasks = try store.tasks(inList: "l1")
        #expect(tasks.map(\.kind) == [.link, .todo])
        #expect(tasks[0].url == "https://example.com")
        let row = TaskRowContent.make(tasks[0], store: store, pending: PendingCompletions(), showList: false)
        #expect(row.task.kind == .link)
    }
}

@Suite(.enabled(if: serverURL != nil), .serialized)
struct MixedListIntegrationTests {
    @Test func addingFollowsTheSameSettingsAsToDos() async throws {
        let phone = try await Device.signIn("ann")
        let list = try await phone.engine.createList(title: "House")
        try await phone.engine.setSetting("new_todo_position", "top")
        _ = try await phone.engine.addItem("Paint the hall", toList: list.id)
        let second = try await phone.engine.addItem("Fix the tap", toList: list.id)
        #expect(try phone.store.tasks(inList: list.id).first?.id == second.id)

        try await phone.engine.setSetting("smart_dates", "false")
        let plain = try await phone.engine.addItem("Call the tiler tomorrow", toList: list.id)
        #expect(plain.title == "Call the tiler tomorrow" && plain.dueDate == nil)
    }

    @Test func itemsAndLinksBetweenThem() async throws {
        let phone = try await Device.signIn("ann")
        let list = try await phone.engine.createList(title: "Kitchen")
        let link = try await phone.engine.addItem("Grout colours https://example.com/grout", toList: list.id)
        let note = try await phone.engine.addItem("Measurements\nWall: 3.2 m", toList: list.id)
        let todo = try await phone.engine.addItem("! Call the tiler tomorrow", toList: list.id)
        #expect((link.kind, link.url) == (.link, "https://example.com/grout"))
        #expect(note.kind == .page && todo.kind == .todo && todo.starred && todo.dueDate != nil)
        // A page item's text is its page, not a note row.
        #expect(try phone.store.page(forTask: note.id)?.blocks.map(\.text) == ["Wall: 3.2 m"])
        #expect(try phone.store.notes(forTask: note.id).isEmpty)
        try await phone.engine.linkItems(link.id, note.id)
        // Only to-dos complete: ticking a page item is refused by the server, never stored.
        try await phone.engine.sync()
        #expect(try phone.store.allPending().isEmpty)

        let laptop = try await phone.anotherDevice(email: try phone.email())
        try await laptop.engine.sync()
        let kinds = Dictionary(uniqueKeysWithValues: try laptop.store.tasks(inList: list.id).map { ($0.title, $0.kind) })
        #expect(kinds == ["Grout colours": .link, "Measurements": .page, "Call the tiler": .todo])
        #expect(try laptop.store.linkedItems(to: note.id).map(\.item.id) == [link.id])

        // Unlinked on the laptop, and the phone sees it.
        let linkRecord = try #require(try laptop.store.linkedItems(to: link.id).first?.link)
        try await laptop.engine.unlink(linkRecord.id)
        try await laptop.engine.sync()
        try await phone.engine.sync()
        #expect(try phone.store.linkedItems(to: note.id).isEmpty)
    }

    @Test func turningANoteIntoAToDoAndKindEditsMerge() async throws {
        let phone = try await Device.signIn("ann")
        let list = try await phone.engine.createList(title: "Kitchen")
        let note = try await phone.engine.addItem("Measurements\nWall: 3.2 m", toList: list.id)
        try await phone.engine.sync()
        let laptop = try await phone.anotherDevice(email: try phone.email())
        try await laptop.engine.sync()

        // Concurrently: one device turns it into a to-do, the other stars it. Both survive.
        try await phone.engine.setKind(note.id, .todo)
        try await laptop.engine.updateTask(note.id) { $0.starred = true }
        try await phone.engine.sync()
        try await laptop.engine.sync()
        try await phone.engine.sync()
        for device in [phone, laptop] {
            let t = try #require(try device.store.fetch(TaskRecord.self, id: note.id))
            #expect(t.kind == .todo && t.starred)
        }
    }
}


@Suite struct PreviewAddressTests {
    @Test func aLinkKeepsItsPreviewAsAToDoOrAPageButNotAsAFile() {
        var item = TaskRecord(id: "t1", revision: 1, listID: "l1", title: "Lisbon guide", position: "a0")
        #expect(item.previewAddress == nil)
        item.url = "https://example.com/lisbon"
        for kind in [TaskRecord.Kind.link, .todo, .page] {
            item.kind = kind
            #expect(item.previewAddress == "https://example.com/lisbon", "\(kind)")
        }
        item.kind = .file
        #expect(item.previewAddress == nil)
        item.kind = .todo
        item.url = "  "
        #expect(item.previewAddress == nil)
    }
}

@Suite struct ItemFilterTests {
    @Test func pillsCountWhatsThereAndFilterByKindAndFileType() throws {
        let store = try Store()
        try store.write { db in
            try ListRecord(id: "l1", revision: 1, title: "Kitchen").insert(db)
            func item(_ id: String, _ kind: TaskRecord.Kind) throws {
                var t = TaskRecord(id: id, revision: 1, listID: "l1", title: id, position: "a\(id)")
                t.kind = kind
                try t.insert(db)
            }
            try item("1", .todo); try item("2", .todo); try item("3", .page); try item("4", .file); try item("5", .file)
            try FileRecord(id: "f4", revision: 1, taskID: "4", listID: "l1", uploaderID: "u", name: "plan.pdf", contentType: "application/pdf", byteSize: 1, state: "ready").insert(db)
            try FileRecord(id: "f5", revision: 1, taskID: "5", listID: "l1", uploaderID: "u", name: "tile.JPG", contentType: "image/jpeg", byteSize: 1, state: "ready").insert(db)
        }
        let tasks = try store.tasks(inList: "l1")
        let pills = ItemFilter.bar(for: tasks, chosen: .all, smart: nil, store: store).pills
        #expect(pills.map(\.label) == ["To-dos", "Pages", "JPG", "PDF"])
        #expect(pills.map(\.count) == [2, 1, 1, 1])
        #expect(tasks.filter { ItemFilter.files("PDF").matches($0, store: store) }.map(\.id) == ["4"])
        #expect(ItemFilter(id: ItemFilter.files("PDF").id) == .files("PDF"))
        #expect(ItemFilter(id: "nonsense") == .all)
        #expect(ItemFilter.applied(.pages, for: tasks, smart: nil, store: store) == .pages)

        // Only to-dos: nothing to filter, so no pills, and a chosen filter hides nothing.
        let todos = tasks.filter { $0.kind == .todo }
        #expect(ItemFilter.bar(for: todos, chosen: .all, smart: nil, store: store).pills.isEmpty)
        #expect(ItemFilter.bar(for: [TaskRecord](), chosen: .all, smart: nil, store: store).pills.isEmpty)
        #expect(ItemFilter.applied(.pages, for: todos, smart: nil, store: store) == .all)
        #expect(ItemFilter.applied(.todos, for: todos, smart: nil, store: store) == .all)
    }

    /// A page item was called a note: "note" (from older rows, older apps and old
    /// saved filters) reads as a page, and the store rewrites its own rows.
    @Test func noteIsWhatAPageItemWasCalled() throws {
        #expect(TaskRecord.Kind(rawValue: "note") == .page)
        #expect(TaskRecord.Kind(rawValue: "page") == .page)
        #expect(TaskRecord.Kind.page.rawValue == "page")
        #expect(TaskRecord.Kind(rawValue: "nonsense") == nil)
        let decoded = try JSONDecoder().decode(TaskRecord.self, from: Data(#"{"id":"t1","revision":1,"list_id":"l1","title":"Ideas","position":"a0","starred":false,"completed":false,"kind":"note"}"#.utf8))
        #expect(decoded.kind == .page)
        #expect(ItemFilter(id: "notes") == .pages && ItemFilter.pages.id == "pages")
        #expect(WatchEvent.Kind(rawValue: "new-note") == .newPage && WatchEvent.Kind.newPage.rawValue == "new-page")

        // A store from before v23 with a note item, and the copy merges start from.
        let db = try DatabaseQueue()
        try Store.migrator.migrate(db, upTo: "v22 page search")
        try db.write { db in
            try db.execute(sql: "INSERT INTO lists (id, revision, title, position, is_inbox) VALUES ('l1', 1, 'Kitchen', 'a0', 0)")
            try db.execute(sql: """
                INSERT INTO tasks (id, revision, list_id, title, position, starred, completed, kind)
                VALUES ('t1', 1, 'l1', 'Ideas', 'a0', 0, 0, 'note'), ('t2', 1, 'l1', 'Milk', 'a1', 0, 0, 'todo')
                """)
            try db.execute(sql: #"INSERT INTO bases (entity_type, entity_id, json) VALUES ('task', 't1', '{"id":"t1","kind":"note","title":"Ideas"}')"#)
        }
        try Store.migrator.migrate(db)
        let kinds = try db.read { db in try String.fetchAll(db, sql: "SELECT kind FROM tasks ORDER BY id") }
        let base = try db.read { db in try String.fetchOne(db, sql: "SELECT json_extract(json, '$.kind') FROM bases WHERE entity_id = 't1'") }
        #expect(kinds == ["page", "todo"])
        #expect(base == "page")
    }
}
