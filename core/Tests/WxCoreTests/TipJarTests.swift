import Foundation
import Testing
@testable import WxCore

/// The tip jar's tiers match the shared fixture (fixtures/tip_jar.json).
struct TipJarTests {
    @Test func tiersMatchTheFixture() throws {
        let url = Fixtures.repo
            .appendingPathComponent("fixtures/tip_jar.json")
        let fixture = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url))
        let tiers = fixture["tiers"]?.arrayValue ?? []
        #expect(tiers.map { $0["id"]?.stringValue } == TipJar.tiers.map(\.id))
        #expect(tiers.map { $0["label"]?.stringValue } == TipJar.tiers.map(\.label))
        #expect(tiers.map { $0["symbol"]?.stringValue } == TipJar.tiers.map(\.symbol))
        #expect(tiers.map { $0["usd"]?.stringValue } == TipJar.tiers.map(\.usd))
        let suffix = try #require(fixture["product_suffix"]?.stringValue)
        #expect(TipJar.productID(bundleID: "app.example", tier: "coffee") == "app.example\(suffix)coffee")
    }

    @Test func saysHowItWent() {
        #expect(TipJar.message(.thanked) == "Thank you! That means a lot.")
        #expect(TipJar.message(.pending) == "Waiting for approval. Thank you!")
        #expect(TipJar.message(.failed) == "That didn't work. Please try again later.")
        // Changing your mind needs no words.
        #expect(TipJar.message(.cancelled) == nil)
    }
}
