import Foundation
import Testing
@testable import WxCore

/// Dragging a to-do to another section: the same cases as the web (fixtures/group_moves.json).
struct GroupMovesTests {
    struct Cases: Decodable {
        struct Item: Decodable {
            let title: String
            let due: String?
            let assignee: String?
            let list: String?
            let starred: Bool?
        }
        struct Case: Decodable {
            let name: String
            let by: String
            let item: Item
            let from: String
            let to: String
            let change: JSONValue?
        }
        let today: String
        let cases: [Case]
    }

    @Test func whatADropChanges() throws {
        let fixture = try Fixtures.load("group_moves.json", as: Cases.self)
        #expect(!fixture.cases.isEmpty)
        for c in fixture.cases {
            let item = Grouping.Item(id: "a", title: c.item.title, listID: c.item.list ?? "", dueDate: c.item.due, starred: c.item.starred ?? false, assigneeID: c.item.assignee)
            let change = try #require(Grouping(rawValue: c.by)).change(item, from: c.from, to: c.to, today: fixture.today)
            func json(_ key: String, _ value: String?) -> JSONValue { .object([key: value.map(JSONValue.string) ?? .null]) }
            let got: JSONValue? = switch change {
            case nil: nil
            case .title(let t)?: json("title", t)
            case .due(let d)?: json("due", d)
            case .assignee(let a)?: json("assignee", a)
            case .list(let l)?: json("list", l)
            case .starred(let on)?: .object(["starred": .bool(on)])
            }
            #expect(got == c.change, "\(c.name)")
        }
    }
}
