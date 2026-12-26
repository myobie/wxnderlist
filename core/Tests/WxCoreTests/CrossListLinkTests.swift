import Foundation
import GRDB
import Testing
@testable import WxCore

/// Item links to items in other lists (docs/architecture.md, item_link): made
/// offline like any other write, resolved from this device's own store, shown
/// as unavailable when the other item isn't one you can see, never by title.
struct CrossListLinkTests {
    struct World {
        let store: Store
        let engine: SyncEngine
        let kitchen: ListRecord
        let recipes: ListRecord
    }

    /// Me, with two lists of my own (Kitchen, Recipes), offline.
    func world() async throws -> World {
        let store = try Store()
        try store.setMeta("user_id", "me")
        let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
        let kitchen = try await engine.createList(title: "Kitchen")
        let recipes = try await engine.createList(title: "Recipes")
        return World(store: store, engine: engine, kitchen: kitchen, recipes: recipes)
    }

    /// A list someone else has, with one item, in my store: with my invitation
    /// (`status`), or with no membership of mine at all (nil).
    func foreignList(_ store: Store, _ id: String, item: String, status: String?) throws {
        try store.write { db in
            try ListRecord(id: id, revision: 1, title: "Carol's \(id)").insert(db)
            try TaskRecord(id: item, revision: 1, listID: id, title: "Carol's diary", position: "a0").insert(db)
            if let status {
                try MembershipRecord(id: "m-\(id)", revision: 1, userID: "me", listID: id, role: "viewer", canInvite: false,
                                     status: status, invitedByID: "carol", sidebarPosition: "a9", privateFolderID: nil).insert(db)
            }
        }
    }

    @Test func linkingToAnItemInAnotherListOfMineWorksOffline() async throws {
        let w = try await world()
        let grout = try await w.engine.createTask(listID: w.kitchen.id, title: "Grout")
        let sauce = try await w.engine.createTask(listID: w.recipes.id, title: "Secret sauce")
        let link = try #require(try await w.engine.linkItems(grout.id, sauce.id))
        #expect((link.listID, link.otherListID) == (w.kitchen.id, w.recipes.id))
        #expect(try w.store.pending(.itemLink, link.id) != nil)
        // Linking again is a no-op, either way round.
        #expect(try await w.engine.linkItems(grout.id, sauce.id) == nil)

        let related = try w.store.relatedItems(to: grout.id)
        #expect(related.count == 1)
        #expect(related[0].state == .linked && related[0].item?.id == sauce.id && related[0].list?.id == w.recipes.id && !related[0].isFrom)

        // The other item shows where it was linked from.
        let from = try w.store.relatedItems(to: sauce.id)
        #expect(from.count == 1)
        #expect(from[0].isFrom && from[0].item?.id == grout.id && from[0].list?.id == w.kitchen.id)
    }

    @Test func sameListLinksAreTwoWayAsBefore() async throws {
        let w = try await world()
        let a = try await w.engine.createTask(listID: w.kitchen.id, title: "Floor plan")
        let b = try await w.engine.createTask(listID: w.kitchen.id, title: "Measurements")
        let link = try #require(try await w.engine.linkItems(a.id, b.id))
        #expect(link.otherListID == w.kitchen.id)
        let back = try w.store.relatedItems(to: b.id)
        #expect(back.count == 1 && back[0].item?.id == a.id && back[0].list == nil && !back[0].isFrom)
        #expect(try w.store.linkedItems(to: b.id).map(\.item.id) == [a.id])

        // Deleting the other item: the link in the same list just stops showing.
        try await w.engine.deleteTask(b.id)
        #expect(try w.store.relatedItems(to: a.id).isEmpty)
    }

    @Test func notToAListYouCantOpenEvenIfAnInvitationBroughtItDown() async throws {
        let w = try await world()
        let grout = try await w.engine.createTask(listID: w.kitchen.id, title: "Grout")
        try foreignList(w.store, "carols", item: "diary", status: "pending")
        await #expect(throws: SyncEngine.EngineError.self) { try await w.engine.linkItems(grout.id, "diary") }
        try foreignList(w.store, "carols2", item: "diary2", status: nil)
        await #expect(throws: SyncEngine.EngineError.self) { try await w.engine.linkItems(grout.id, "diary2") }
    }

    @Test func aLinkToAnItemYouCantSeeShowsOnlyThatThereIsOne() async throws {
        let w = try await world()
        let grout = try await w.engine.createTask(listID: w.kitchen.id, title: "Grout")
        // Links someone else made in Kitchen: to an item in a list I'm only invited
        // to (its rows came down with the invitation), and to one I don't have at all.
        try foreignList(w.store, "carols", item: "diary", status: "pending")
        try w.store.write { db in
            try ItemLinkRecord(id: "l1", revision: 1, taskID: grout.id, otherTaskID: "diary", listID: w.kitchen.id, otherListID: "carols", createdByID: "bob").insert(db)
            try ItemLinkRecord(id: "l2", revision: 1, taskID: grout.id, otherTaskID: "elsewhere", listID: w.kitchen.id, otherListID: "unknown", createdByID: "bob").insert(db)
            // And one made in Carol's list, on her item, to mine: I have it only because of the invitation.
            try ItemLinkRecord(id: "l3", revision: 1, taskID: "diary", otherTaskID: grout.id, listID: "carols", otherListID: w.kitchen.id, createdByID: "carol").insert(db)
        }
        let related = try w.store.relatedItems(to: grout.id)
        #expect(related.map(\.state) == [.unavailable, .unavailable])
        #expect(related.allSatisfy { $0.item == nil && $0.list == nil && $0.title == RelatedItem.unavailableText })
        #expect(try w.store.linkedItems(to: grout.id).isEmpty)
        // No "Linked from Carol's diary" (l3) either: its list is one I haven't accepted.
        #expect(related.map(\.link.id) == ["l1", "l2"])
    }

    @Test func anItemGoneFromAListYouCanOpenIsNoLongerAvailable() async throws {
        let w = try await world()
        let grout = try await w.engine.createTask(listID: w.kitchen.id, title: "Grout")
        let sauce = try await w.engine.createTask(listID: w.recipes.id, title: "Secret sauce")
        _ = try await w.engine.linkItems(grout.id, sauce.id)
        try await w.engine.deleteTask(sauce.id)
        let related = try w.store.relatedItems(to: grout.id)
        #expect(related.count == 1 && related[0].state == .gone && related[0].title == RelatedItem.goneText)
    }

    @Test func linkCandidatesSearchEverywhereForAPrivateListAndAskFirstForAShared() async throws {
        let w = try await world()
        let grout = try await w.engine.createTask(listID: w.kitchen.id, title: "Grout")
        let tiles = try await w.engine.createTask(listID: w.kitchen.id, title: "Tiles")
        let pesto = try await w.engine.createTask(listID: w.recipes.id, title: "Pesto")
        try foreignList(w.store, "carols", item: "diary", status: "pending")

        // Kitchen is mine alone: every list I can open, Kitchen's first, each with its list.
        var found = try w.store.linkCandidates(for: grout.id)
        #expect(found.isPrivate && found.everywhere)
        #expect(found.items.map(\.item.id) == [tiles.id, pesto.id])
        #expect(found.items.map { $0.list?.id } == [nil, w.recipes.id])
        found = try w.store.linkCandidates(for: grout.id, matching: "pes")
        #expect(found.items.map(\.item.id) == [pesto.id])

        // Someone else joins Kitchen: only Kitchen until "Other lists".
        try w.store.write { db in
            try MembershipRecord(id: "m-bob", revision: 1, userID: "bob", listID: w.kitchen.id, role: "editor", canInvite: false,
                                 status: "accepted", invitedByID: "me", sidebarPosition: "a0", privateFolderID: nil).insert(db)
        }
        found = try w.store.linkCandidates(for: grout.id)
        #expect(!found.isPrivate && !found.everywhere)
        #expect(found.items.map(\.item.id) == [tiles.id])
        found = try w.store.linkCandidates(for: grout.id, otherLists: true)
        #expect(found.everywhere && found.items.map(\.item.id) == [tiles.id, pesto.id])

        // What's linked already isn't offered again.
        _ = try await w.engine.linkItems(grout.id, pesto.id)
        #expect(try w.store.linkCandidates(for: grout.id, otherLists: true).items.map(\.item.id) == [tiles.id])
        #expect(try w.store.hasLinkCandidates(for: grout.id))
        try await w.engine.completeTask(tiles.id)
        #expect(try w.store.linkCandidates(for: grout.id, otherLists: true).items.isEmpty)
        #expect(try !w.store.hasLinkCandidates(for: grout.id))
    }

    @Test func linksSavedBeforeOtherListIdReadAsSameList() throws {
        let store = try Store()
        let json = #"{"id":"l1","revision":1,"task_id":"a","other_task_id":"b","list_id":"k","created_by_id":"me"}"#
        let link = try JSONDecoder().decode(ItemLinkRecord.self, from: Data(json.utf8))
        #expect(link.otherListID == nil)
        try store.write { db in try link.insert(db) }
        #expect(try store.fetch(ItemLinkRecord.self, id: "l1")?.otherListID == nil)
    }
}
