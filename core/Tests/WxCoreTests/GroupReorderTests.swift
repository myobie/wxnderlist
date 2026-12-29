import Foundation
import Testing
@testable import WxCore

/// The same cases as the web (fixtures/group_reorder.json).
@Suite struct GroupReorderTests {
    struct Allowed: Decodable { let smart: String?; let sort: String; let grouping: String; let allowed: Bool }
    struct Placed: Decodable { let name: String; let section: [String]; let dragged: [String]; let above: Int; let placement: [String: String]? }
    struct Between: Decodable { let smart: String?; let between: Bool }
    struct Cases: Decodable { let allowed: [Allowed]; let between: [Between]; let placement: [Placed] }

    @Test func whichViewsAllowIt() throws {
        let fixture = try Fixtures.load("group_reorder.json", as: Cases.self)
        for c in fixture.allowed {
            let grouping = try #require(Grouping(rawValue: c.grouping))
            #expect(GroupReorder.allowed(smart: c.smart, sort: c.sort, grouping: grouping) == c.allowed, "\(c.smart ?? "list") \(c.sort) by \(c.grouping)")
        }
    }

    @Test func whichViewsLetAToDoChangeGroups() throws {
        for c in try Fixtures.load("group_reorder.json", as: Cases.self).between {
            #expect(GroupReorder.between(smart: c.smart) == c.between, "\(c.smart ?? "list")")
        }
    }

    @Test func whereADropLands() throws {
        let fixture = try Fixtures.load("group_reorder.json", as: Cases.self)
        for c in fixture.placement {
            let want: SyncEngine.Placement? = c.placement.flatMap { p in p["before"].map { .before($0) } ?? p["after"].map { .after($0) } }
            #expect(GroupReorder.placement(section: c.section, dragged: c.dragged, above: c.above) == want, "\(c.name)")
        }
    }
}
