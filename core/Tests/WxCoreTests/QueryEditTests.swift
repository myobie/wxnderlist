import Testing
@testable import WxCore

struct QueryEditTests {
    func edit(_ place: QueryEdit.Place, _ kept: String = "") -> QueryEdit { QueryEdit(place, kept: ItemQuery(kept)) }

    @Test func aSavedSearchSavesOnlyAChangeThatLooksForSomething() {
        var e = edit(.saved("s"), "tag:home")
        #expect(!e.changed && !e.saves)
        e.change { $0.type("milk") }
        #expect(e.changed && e.saves && e.query.text == "tag:home milk")
        e.change { $0.type("") }
        #expect(!e.changed)
        e.change { $0.remove(.tag("home")) }
        #expect(e.changed && !e.saves)
        e.undo()
        #expect(!e.changed && e.query.text == "tag:home")
    }

    @Test func undoIsOfferedOnlyWhenItDoesSomething() {
        // Its words are in the field, and are what's kept.
        var e = edit(.saved("s"), "is:starred gate")
        #expect(!e.undoes && e.typing.text == "gate")
        e.change { $0.type("gate ") }
        #expect(!e.undoes)
        e.change { $0.type("gates") }
        #expect(e.undoes)
        e.undo()
        #expect(!e.undoes && e.query.text == "is:starred gate")
        e.change { $0.remove(.starred) }
        #expect(e.undoes)
        e.keep(e.query)
        #expect(!e.undoes)
        var new = edit(.search)
        #expect(!new.undoes)
        new.change { $0.type("milk") }
        #expect(new.undoes)
        // A pill half written looks for nothing yet, and goes too.
        new.undo()
        new.change { $0.type("due:to") }
        #expect(new.undoes && !new.changed)
        new.undo()
        #expect(!new.undoes && new.typing.text.isEmpty)
    }

    @Test func aNewSearchHasNothingToSaveOver() {
        var e = edit(.search)
        e.change { $0.type("due:today milk") }
        #expect(e.changed && !e.saves && e.query.text == "due:today milk")
        e.undo()
        #expect(e.query.isEmpty && e.typing.text.isEmpty)
    }

    @Test func aSmartListMayShowEverythingButStaysThatList() {
        var e = edit(.smart(.today), "due:today")
        e.change { $0.removeLast() }
        #expect(e.query.isEmpty && e.saves)
        var completed = edit(.smart(.completed), "is:completed")
        completed.change { $0.removeLast() }
        #expect(completed.query.text == "is:completed" && !completed.changed)
        var agents = edit(.smart(.agents), "assigned:my-agents")
        agents.change { $0.type("assigned:agents ") }
        #expect(agents.query.text == "assigned:agents" && agents.typing.fixed == [.assigned(.agents)])
        agents.change { $0.type("assigned:me ") }
        #expect(agents.query.text == "assigned:my-agents")
    }

    @Test func aChangeElsewhereShowsUnlessYouAreMakingOne() {
        var e = edit(.saved("s"), "tag:home")
        e.keep(ItemQuery("tag:garden"))
        #expect(e.query.text == "tag:garden" && !e.changed)
        e.change { $0.type("milk") }
        e.keep(ItemQuery("is:starred"))
        #expect(e.query.text == "tag:garden milk" && e.changed)
        // Saved here: the same again.
        e.keep(e.query)
        #expect(!e.changed && e.typing.text == "milk")
    }

    @Test func savedAndCounted() async throws {
        let store = try Store()
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        let search = try await engine.addSavedSearch("⭐️ Best", ItemQuery("is:starred"))
        var e = try #require(QueryEdit(.saved(search.id), in: store))
        e.change { $0.type("milk") }
        try await engine.save(e)
        #expect(store.kept(.saved(search.id))?.text == "is:starred milk")
        #expect(try store.countedSearches().map(\.count) == [0])
        try await engine.deleteSavedSearch(search.id)
        #expect(QueryEdit(.saved(search.id), in: store) == nil)
        var today = try #require(QueryEdit(.smart(.today), in: store))
        today.change { $0.type("is:starred ") }
        try await engine.save(today)
        #expect(try store.query(.today).text == "due:today is:starred")
    }

    @Test func thePhonesMenus() {
        func titles(_ s: ListMenu.Subject, standard: Bool = true) -> [[String]] { ListMenu.phoneSections(s, standard: standard).map { $0.map(\.title) } }
        #expect(titles(.search(empty: true)).isEmpty)
        #expect(titles(.search(empty: false)) == [["Save Search…"]])
        #expect(titles(.saved) == [["Edit What It Shows…", "Rename…"], ["Delete Saved Search…"]])
        #expect(titles(.smart(.today)) == [["Group By"], ["Edit What It Shows…"]])
        #expect(titles(.smart(.today), standard: false) == [["Group By"], ["Edit What It Shows…", "Use Default"]])
        #expect(titles(.list(inbox: true, leaving: nil)) == ListMenu.sections(.list(inbox: true, leaving: nil)).map { $0.map(\.title) })
    }

    @Test func aSearchIsAlwaysGroupedByList() async throws {
        let store = try Store()
        #expect(GroupedView.search("s").fixed == .list && GroupedView.smart(.today).fixed == nil)
        #expect(try store.chosenGrouping(.search("s")) == nil)
        #expect(SectionFolds.key(.search("s"), .list, section: "x") == "search:s|list|x")
    }
}
