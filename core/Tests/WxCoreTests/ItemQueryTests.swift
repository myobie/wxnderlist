import Foundation
import Testing
@testable import WxCore

struct ItemQueryTests {
    struct Spec: Decodable {
        struct Case: Decodable { let query: String; let finds: [String] }
        struct Written: Decodable { let typed: String; let kept: String; let pills: Int }
        let today: String, me: String
        let items: [String: ItemQuery.Facts]
        let cases: [Case]
        let written: [Written]
        struct Names: Decodable { let people: [String: String]; let lists: [String: String] }
        struct Said: Decodable { let query: String; let says: String }
        struct Smart: Decodable { let kind: String; let setting: String; let looks_for: String }
        let names: Names
        let said: [Said]
        let smart: [Smart]
    }

    @Test func aQueryInWordsAndWhatASmartListLooksFor() throws {
        let spec = try Fixtures.load("item_queries.json", as: Spec.self)
        let words = QueryWords(lists: spec.names.lists.map { ($0.key, $0.value) }, people: spec.names.people.map { ($0.key, $0.value) })
        for c in spec.said { #expect(words.describe(ItemQuery(c.query)) == c.says) }
        for c in spec.smart { #expect(ItemQuery.smart(try #require(Store.SmartList(rawValue: c.kind)), setting: c.setting).text == c.looks_for, "\(c.kind) \(c.setting)") }
    }

    @Test func pillsFindWhatTheFixtureSays() throws {
        let spec = try Fixtures.load("item_queries.json", as: Spec.self)
        for c in spec.cases {
            let query = ItemQuery(c.query)
            #expect(query.text == c.query)
            let found = spec.items.filter { query.matches($0.value, me: spec.me, today: spec.today) }.map(\.key)
            #expect(Set(found) == Set(c.finds), "\(c.query)")
        }
        for w in spec.written {
            let query = ItemQuery(w.typed)
            #expect(query.text == w.kept, "\(w.typed)")
            #expect(query.pills.count == w.pills, "\(w.typed)")
            #expect(ItemQuery(query.text) == query, "\(w.typed)")
        }
    }

    static let words = QueryWords(lists: [("l1", "Home"), ("l2", "Paris trip")], people: [("u1", "Ben Brooks")], tags: ["home", "shop"])

    func offered(_ typed: String, in query: ItemQuery = ItemQuery()) -> [String] { Self.words.suggestions(typed, in: query).map(\.label) }

    @Test func typingOffersPills() throws {
        #expect(offered("").first == "Me")
        #expect(offered("me").first == "Me")
        #expect(offered("due").prefix(2) == ["Due today", "Due tomorrow"])
        #expect(offered("due:to").prefix(2) == ["Due today", "Due tomorrow"])
        #expect(offered("today") == ["Due today"])
        #expect(offered("ben") == ["Assigned to Ben Brooks", "Added by Ben Brooks"])
        #expect(offered("assigned:be") == ["Assigned to Ben Brooks"])
        #expect(offered("paris") == ["In Paris trip"])
        #expect(offered("#sh") == ["#shop"])
        #expect(offered("zebra").isEmpty)
        #expect(offered("milk ").isEmpty)
        // One that's there already isn't offered again.
        #expect(!offered("due", in: ItemQuery("due:today")).contains("Due today"))
    }

    /// Return takes only what was surely meant: a word that's also a list's name is still a word.
    @Test func returnTakesWhatWasSurelyMeant() throws {
        func sure(_ typed: String) -> String? { Self.words.suggestions(typed, in: ItemQuery()).first.flatMap { $0.sure ? $0.label : nil } }
        #expect(sure("me") == "Me")
        #expect(sure("today") == "Due today")
        #expect(sure("due to") == "Due today")
        #expect(sure("list:pa") == "In Paris trip")
        #expect(sure("home") == nil)
        #expect(sure("ben") == nil)
        #expect(sure("mi") == nil)
        #expect(sure("b") == nil && sure("in") == nil && sure("assigned to b") == "Assigned to Ben Brooks")
        #expect(sure("") == nil)
    }

    @Test func whatWasTypedBeforeStays() throws {
        #expect(Self.words.suggestions("oat milk me", in: ItemQuery()).first?.rest == "oat milk")
        #expect(Self.words.suggestions("oat milk due to", in: ItemQuery()).first?.rest == "oat milk")
    }

    @Test func aQueryInWords() throws {
        #expect(Self.words.describe(ItemQuery("due:today who:me milk")) == "Due today, Me, “milk”")
        #expect(Self.words.describe(ItemQuery("list:l1 assigned:u1")) == "In Home, Assigned to Ben Brooks")
        #expect(Self.words.describe(ItemQuery("list:gone")) == "In a list that's gone")
        #expect(Self.words.describe(ItemQuery()) == "Everything")
    }

    // MARK: In the store

    func account() async throws -> (Store, SyncEngine) {
        let store = try Store()
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        try store.write { db in
            try UserRecord(id: "me", revision: 1, rootID: "r", name: "Ann", email: "ann@example.com", avatarKey: nil, kind: "person", ownerID: nil).insert(db)
        }
        return (store, engine)
    }

    struct NoServer: ApiTransport {
        func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue { throw ApiError(status: 503, body: [:]) }
    }

    @Test func aSmartListFollowsItsQuery() async throws {
        let (store, engine) = try await account()
        let list = try await engine.createList(title: "Home")
        let today = Store.localDate()
        func add(_ title: String, by: String, due: String? = today) async throws -> String {
            let id = try await engine.createTask(listID: list.id, title: title).id
            try store.write { db in try db.execute(sql: "UPDATE tasks SET due_date = ?, created_by_id = ? WHERE id = ?", arguments: [due, by, id]) }
            return id
        }
        let mine = try await add("Milk", by: "me"), bens = try await add("Paint", by: "ben"), later = try await add("Milk run", by: "me", due: nil)

        #expect(Set(try store.smartList(.today).map(\.id)) == [mine, bens])
        var query = try store.query(.today)
        #expect(query == .standard(.today))
        query.add(.me)
        try await engine.setQuery(.today, query)
        #expect(try store.smartList(.today).map(\.id) == [mine])
        #expect(try store.setting("smart_query.today") == "?due:today who:me")

        // Its own again.
        query.remove(.me)
        try await engine.setQuery(.today, query)
        #expect(try store.setting("smart_query.today") == "auto")
        #expect(Set(try store.smartList(.today).map(\.id)) == [mine, bens])

        // Everything, narrowed to nothing at all, is still a query of yours.
        try await engine.setQuery(.starred, ItemQuery())
        #expect(try store.smartList(.starred).count == 3)
        // Completed stays what's completed.
        try await engine.setQuery(.completed, ItemQuery("who:me"))
        #expect(try store.smartList(.completed).isEmpty)

        #expect(Set(try store.items(ItemQuery("who:me milk")).map(\.id)) == [mine, later])
        #expect(try store.items(ItemQuery("mil due:today")).map(\.id) == [mine])
        #expect(try store.items(ItemQuery()).isEmpty)
    }

    @Test func aChangedCompletedHasThePillsAndGroupsOfWhatItFinds() async throws {
        let (store, engine) = try await account()
        let list = try await engine.createList(title: "Home")
        for title in ["Fence #home", "Paint #home #shop", "Bread #shop"] {
            try await engine.completeTask(try await engine.createTask(listID: list.id, title: title).id, true)
        }
        try await engine.setQuery(.completed, ItemQuery("is:completed tag:home"))
        let found = try store.smartList(.completed)
        #expect(found.map(\.title) == ["Paint #home #shop", "Fence #home"])
        #expect(ItemFilter.bar(for: found, chosen: .all, smart: .completed, store: store).pills.map(\.label) == ["#home", "#shop"])
        #expect(ItemFilter.applied(.tag("shop"), for: found, smart: .completed, store: store) == .tag("shop"))
        let sections = try #require(try store.sections(found, by: .tag))
        #expect(sections.map { $0.tasks.count } == [2, 1])
    }

    @Test func savedSearchesAreKeptRenamedAndDeleted() async throws {
        let (store, engine) = try await account()
        let one = try await engine.addSavedSearch(" 🏡 Home stuff ", ItemQuery("tag:home who:me"))
        let two = try await engine.addSavedSearch("Overdue", ItemQuery("due:overdue"))
        #expect(try store.savedSearches().map(\.id) == [one.id, two.id])
        #expect(one.emoji == "🏡" && one.name == "Home stuff")
        #expect(two.emoji == nil && two.name == "Overdue")

        try await engine.updateSavedSearch(one.id, title: "🥕 Mine")
        try await engine.updateSavedSearch(one.id, query: ItemQuery("who:me \"quoted\" words"))
        let now = try #require(try store.savedSearch(one.id))
        #expect(now.name == "Mine" && now.query == ItemQuery("who:me \"quoted\" words") && now.position == one.position)

        await #expect(throws: (any Error).self) { try await engine.addSavedSearch("  ", ItemQuery("milk")) }
        await #expect(throws: (any Error).self) { try await engine.addSavedSearch("Nothing", ItemQuery()) }

        try await engine.deleteSavedSearch(one.id)
        #expect(try store.savedSearches().map(\.id) == [two.id])
        for n in 2...SavedSearch.most { _ = try await engine.addSavedSearch("Search \(n)", ItemQuery("milk")) }
        await #expect(throws: (any Error).self) { try await engine.addSavedSearch("One more", ItemQuery("milk")) }
    }
}
