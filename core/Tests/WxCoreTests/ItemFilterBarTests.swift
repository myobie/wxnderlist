import Testing
@testable import WxCore

/// The filter pills above a list: its tags, then its kinds; a picked one alone, narrowed
/// once more by one of the other sort. The same cases as the web
/// (fixtures/item_filters.json).
struct ItemFilterBarTests {
    struct Cases: Decodable {
        struct Item: Decodable {
            let kind: String
            let title: String
            let file: String?
            let completed: Bool?
        }
        struct Case: Decodable {
            let name: String
            let view: String?
            let items: [Item]
            let chosen: String
            let pills: [[Pill]]
            let on: [String]
            let selected: String
        }
        enum Pill: Decodable, Equatable {
            case text(String), number(Int)
            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let n = try? c.decode(Int.self) { self = .number(n) } else { self = .text(try c.decode(String.self)) }
            }
        }
        let cases: [Case]
    }

    struct Adding: Decodable {
        struct Case: Decodable { let name, chosen, title, adds: String }
        let adding: [Case]
    }

    /// A tag picked: what's added gets its #tag (the add field's title, dates already read).
    @Test func addingWithATagPickedAddsTheTag() throws {
        for c in try Fixtures.load("item_filters.json", as: Adding.self).adding {
            #expect(ItemFilter(id: c.chosen).adding(c.title) == c.adds, "\(c.name)")
        }
    }

    @Test func pillsForTagsAndKinds() throws {
        for c in try Fixtures.load("item_filters.json", as: Cases.self).cases {
            let items = c.items.map {
                ItemFilter.Item(kind: TaskRecord.Kind(rawValue: $0.kind) ?? .todo, title: $0.title, fileType: $0.file, completed: $0.completed ?? false)
            }
            let bar = ItemFilter.bar(for: items, chosen: ItemFilter(id: c.chosen), completed: c.view == "completed")
            let pills = bar.pills.map { [Cases.Pill.text($0.filter.id), .text($0.label), .number($0.count), .text($0.pick.id)] }
            #expect(pills == c.pills, "\(c.name)")
            #expect(bar.selected.id == c.selected, "\(c.name)")
            #expect(bar.pills.filter(\.on).map(\.filter.id) == c.on, "\(c.name)")
            #expect(bar.clears == !c.on.isEmpty && bar.joined == (c.on.count == 2), "\(c.name)")
        }
    }

    /// Added with a tag pill picked (the Mac's and iPhone's add field): a to-do and a page get
    /// the tag, after the dates are read; a link doesn't (its title becomes its page's).
    @Test func addingWithATagPickedGivesTheItemTheTag() async throws {
        let store = try Store()
        try store.setMeta("user_id", "me")
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        let list = try await engine.createList(title: "House")
        let home = ItemFilter.tag("home")
        let todo = try await engine.addItem("Paint the door tomorrow", toList: list.id, filter: home)
        #expect(todo.title == "Paint the door #home" && todo.dueDate != nil, "\(todo.title)")
        let page = try await engine.addItem("Measurements\nWall: 3.2 m", toList: list.id, filter: home)
        #expect(page.title == "Measurements #home")
        let link = try await engine.addItem("https://example.com/hinge", toList: list.id, filter: home)
        #expect(link.title == "example.com")
        #expect(try await engine.addItem("Sweep", toList: list.id, filter: .all).title == "Sweep")
        // Added from Completed it doesn't show there, so it isn't tagged.
        #expect(try await engine.addItem("Mop", toList: list.id, smart: .completed, filter: home).title == "Mop")
    }

    @Test func aTagPickedShowsOnlyItsItems() {
        let items = [ItemFilter.Item(kind: .todo, title: "Milk #shop"), ItemFilter.Item(kind: .todo, title: "Call Sam"),
                     ItemFilter.Item(kind: .page, title: "List #Shop")]
        #expect(items.filter(ItemFilter.tag("shop").matches).map(\.title) == ["Milk #shop", "List #Shop"])
        #expect(items.filter(ItemFilter.both(tag: "shop", kind: .pages).matches).map(\.title) == ["List #Shop"])
        #expect(items.filter(ItemFilter.all.matches).count == 3)
    }

    @Test func idsRoundTrip() {
        for f in [ItemFilter.all, .todos, .pages, .links, .files("PDF"), .tag("home"), .both(tag: "home", kind: .links), .both(tag: "home", kind: .files("PDF")), .both(tag: "home", kind: .links, kindFirst: true)] {
            #expect(ItemFilter(id: f.id) == f)
        }
        #expect(ItemFilter(id: "notes") == .pages)
    }

    @Test func listsAndSmartListsHavePillsButAgents() {
        #expect(ItemFilter.filters(smart: nil))
        for kind in Store.SmartList.allCases {
            // Agents' row is its switcher.
            #expect(ItemFilter.filters(smart: kind) == (kind != .agents), "\(kind)")
        }
    }

    @Test func smartListsToDosShowTheirTagsAndNothingWithoutTags() {
        // Smart lists hold only to-dos: one kind, so their row is their tags, or no row at all.
        let tagged = [ItemFilter.Item(kind: .todo, title: "Milk #shop"), .init(kind: .todo, title: "Fence #home"), .init(kind: .todo, title: "Call Sam")]
        #expect(ItemFilter.bar(for: tagged, chosen: .all).pills.map(\.label) == ["#home", "#shop"])
        let plain = [ItemFilter.Item(kind: .todo, title: "Pay rent"), .init(kind: .todo, title: "Call mom")]
        #expect(ItemFilter.bar(for: plain, chosen: .all).pills.isEmpty)
    }
}
