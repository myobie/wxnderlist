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
        #expect(TipJar.message(.pending) == "Waiting for approval. Thank you!")
        #expect(TipJar.message(.failed) == "That didn't work. Please try again later.")
        // Changing your mind needs no words; a tip is thanked for at the top of the page.
        #expect(TipJar.message(.cancelled) == nil)
        #expect(TipJar.message(.thanked) == nil)
    }

    @Test func theWordsMatchTheFixture() throws {
        let words = try #require(try Fixtures.load("tip_jar.json", as: JSONValue.self)["words"])
        #expect(words["page"]?.stringValue == TipJar.page(tips: true))
        #expect(words["page_without_tips"]?.stringValue == TipJar.page(tips: false))
        #expect(words["title"]?.stringValue == TipJar.title)
        #expect(words["intro"]?.stringValue == TipJar.intro)
        #expect(words["thanks_title"]?.stringValue == TipJar.thanksTitle)
        #expect(words["thanks"]?.stringValue == TipJar.thanks)
        #expect(words["note"]?.stringValue == TipJar.note)
        #expect(words["stripe_note"]?.stringValue == TipJar.stripeNote)
    }

    @Test func onlyStripesPagesAreLinks() {
        let web: JSONValue = .array([
            .object(["id": .string("coffee"), "url": .string("https://buy.stripe.com/test_coffee")]),
            .object(["id": .string("lunch"), "url": .string("https://example.com/lunch")]),
            .object(["id": .string("cookie"), "url": .string("http://buy.stripe.com/test_cookie")]),
        ])
        #expect(TipJar.Config(reply: .object(["enabled": .bool(true), "web": web])).web.map(\.tier.id) == ["coffee"])
        #expect(TipJar.Config(reply: .object(["enabled": .bool(false), "web": web])).web.isEmpty)
        // A server from before it sent the links.
        #expect(TipJar.Config(reply: .object(["enabled": .bool(true)])).web.isEmpty)
    }

    @Test func aTipFromStartToThanks() {
        var progress = TipProgress()
        #expect(progress.title == TipJar.title && progress.card("coffee") == .ready)
        let started = progress.start("coffee"), another = progress.start("lunch")
        #expect(started && !another)
        #expect(progress.card("coffee") == .paying && progress.card("lunch") == .waiting)
        progress.end(.thanked)
        #expect(progress.title == TipJar.thanksTitle && progress.intro == TipJar.thanks)
        #expect(progress.card("coffee") == .given && progress.card("lunch") == .ready)
        #expect(progress.note() == TipJar.note)
    }

    @Test func aTipThatDidNotHappen() {
        var progress = TipProgress()
        _ = progress.start("lunch")
        progress.end(.failed)
        #expect(progress.title == TipJar.title && progress.card("lunch") == .ready)
        #expect(progress.note() == "That didn't work. Please try again later.")
        // Trying again takes the words away, and changing your mind leaves none.
        _ = progress.start("lunch")
        progress.end(.cancelled)
        #expect(progress == TipProgress())
    }
}
