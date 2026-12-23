import Foundation
import Testing
@testable import WxCore

/// The row's meta giving way (fixtures/row_meta.json).
struct RowMetaTests {
    struct Fixture: Decodable {
        struct Case: Decodable { let name: String; let shows: [String]; let unread: Bool; let steps: [[String: String]] }
        let cases: [Case]
    }

    func fixture() throws -> Fixture {
        let url = Fixtures.repo
            .appendingPathComponent("fixtures/row_meta.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    @Test func theFixtureCasesGiveWayInOrder() throws {
        for c in try fixture().cases {
            let shown = c.shows.compactMap(RowIndicator.init(rawValue:))
            let steps = RowMeta.steps(shown, unreadComments: c.unread)
            let named = steps.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value.rawValue) }) }
            #expect(named == c.steps, "\(c.name)")
        }
    }

    @Test func theTitleKeepsAShareOfTheRowOrItsOwnWidth() {
        #expect(RowMeta.titleMinimum(rowWidth: 800, titleWidth: 500) == 400)
        #expect(RowMeta.titleMinimum(rowWidth: 200, titleWidth: 500) == RowMeta.titleFloor)
        #expect(RowMeta.titleMinimum(rowWidth: 800, titleWidth: 60) == 60)
    }
}
