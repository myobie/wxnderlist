import Foundation
#if canImport(StoreKit)
import Observation
import StoreKit
#endif

/// Tips (docs/tip-jar.md), in Settings ▸ Support Us: a way to say thanks that buys nothing.
/// Apps from the App Store pay through Apple's in-app purchase, the Mac app from the website through
/// Stripe in the browser. The server says whether to show them (off on self-hosted servers unless their
/// owner turns them on). Without tips the page is Other Devices (`OtherDevice`).
public enum TipJar {
    public struct Tier: Sendable, Equatable, Identifiable {
        public let id: String
        public let label: String
        public let symbol: String
        /// The price on the web; the apps show the App Store's, in local currency.
        public let usd: String
    }

    /// The same everywhere (fixtures/tip_jar.json).
    public static let tiers: [Tier] = [
        Tier(id: "cookie", label: "A cookie", symbol: "🍪", usd: "1"),
        Tier(id: "coffee", label: "A coffee", symbol: "☕️", usd: "3"),
        Tier(id: "lunch", label: "A lunch", symbol: "🥪", usd: "8"),
        Tier(id: "thanks", label: "A big thank-you", symbol: "💚", usd: "20"),
    ]

    /// The App Store product for a tier: the app's bundle id plus `.tip.<tier>`.
    public static func productID(bundleID: String, tier: String) -> String { "\(bundleID).tip.\(tier)" }

    /// How buying a tip ended.
    public enum Outcome: Equatable, Sendable { case thanked, pending, cancelled, failed }

    /// What the app says afterwards, under the tips. Nil when they changed their mind, and after a
    /// tip: the top of the page says thank you (`TipProgress`).
    public static func message(_ outcome: Outcome) -> String? {
        switch outcome {
        case .thanked, .cancelled: nil
        case .pending: "Waiting for approval. Thank you!"
        case .failed: "That didn't work. Please try again later."
        }
    }

    // The words are the same everywhere (fixtures/tip_jar.json).
    /// The page's name, by whether it has tips.
    public static func page(tips: Bool) -> String { tips ? "Support Us" : "Other Devices" }
    public static func symbol(tips: Bool) -> String { tips ? "heart" : "laptopcomputer" }
    public static let title = "Thanks for using Wxnderlist"
    public static let intro = "We want to make this the best list app for everyone. You can support us with a small contribution."
    public static let thanksTitle = "Thank you!"
    public static let thanks = "Your tip helps us make Wxnderlist better for everyone."
    public static let note = "A one-time tip. It unlocks nothing: everything stays free for everyone."
    public static let stripeNote = "A one-time tip, paid on Stripe’s page; we never see your card. It unlocks nothing: everything stays free for everyone."

    /// What the server says about tips.
    public struct Config: Equatable, Sendable {
        public var enabled = false
        /// Stripe's page for each tier that has one.
        public var links: [String: URL] = [:]

        public init(enabled: Bool = false, links: [String: URL] = [:]) {
            self.enabled = enabled
            self.links = links
        }

        /// The server's answer. Only Stripe's own https pages count as links.
        public init(reply: JSONValue) {
            enabled = reply["enabled"]?.boolValue == true
            for tier in reply["web"]?.arrayValue ?? [] {
                guard let id = tier["id"]?.stringValue, let url = tier["url"]?.stringValue.flatMap(URL.init(string:)),
                      url.scheme == "https", ["buy.stripe.com", "checkout.stripe.com"].contains(url.host()) else { continue }
                links[id] = url
            }
        }

        /// The tips someone can leave in the browser.
        public var web: [(tier: Tier, url: URL)] {
            enabled ? TipJar.tiers.compactMap { tier in links[tier.id].map { (tier, $0) } } : []
        }
    }
}

/// Where someone is with a tip while Settings is open. What the page says and which cards can be
/// pressed follow from it.
public struct TipProgress: Equatable, Sendable {
    /// The tier being paid for.
    public private(set) var paying: String?
    /// The tier last given.
    public private(set) var given: String?
    private var message: String?

    public init() {}

    public enum Card: Equatable, Sendable { case ready, paying, waiting, given }

    public func card(_ tier: String) -> Card {
        if let paying { return paying == tier ? .paying : .waiting }
        return given == tier ? .given : .ready
    }

    public var title: String { given == nil ? TipJar.title : TipJar.thanksTitle }
    public var intro: String { given == nil ? TipJar.intro : TipJar.thanks }
    /// Under the tips: how it went when there's something to say, else `usual`.
    public func note(_ usual: String = TipJar.note) -> String { message ?? usual }

    /// False while another tip is being paid for.
    public mutating func start(_ tier: String) -> Bool {
        guard paying == nil else { return false }
        paying = tier
        message = nil
        return true
    }

    public mutating func end(_ outcome: TipJar.Outcome) {
        if outcome == .thanked { given = paying }
        paying = nil
        message = TipJar.message(outcome)
    }
}

extension SyncEngine {
    /// Whether this server has tips, and Stripe's pages for them (online; nil when it can't say).
    public func tipJar() async -> TipJar.Config? {
        guard let reply = try? await transport.request("GET", "/tip_jar", [:]) else { return nil }
        return TipJar.Config(reply: reply)
    }
}

#if canImport(StoreKit)
/// Buying a tip with StoreKit. Only builds from the App Store or TestFlight can, and only once the
/// products are set up in App Store Connect. Elsewhere (the Mac app from the website, development
/// builds) there are none.
@MainActor @Observable
public final class TipJarStore {
    public private(set) var products: [String: Product] = [:]
    /// The tip being left now, and the last one: kept as long as Settings is open.
    public private(set) var progress = TipProgress()
    let bundleID: String

    public init(bundleID: String = Bundle.main.bundleIdentifier ?? "") {
        self.bundleID = bundleID
    }

    /// Asks the App Store for the tiers' products and local prices.
    public func load() async {
        let ids = TipJar.tiers.map { TipJar.productID(bundleID: bundleID, tier: $0.id) }
        let found = (try? await Product.products(for: ids)) ?? []
        products = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// The tips to show: nil when the server has them off, or the App Store has nothing to sell here.
    public static func open(_ engine: SyncEngine) async -> TipJarStore? {
        guard await engine.tipJar()?.enabled == true else { return nil }
        let store = TipJarStore()
        await store.load()
        return store.tiers.isEmpty ? nil : store
    }

    /// The tiers the App Store sells, each with its price in local currency.
    public var tiers: [(tier: TipJar.Tier, price: String)] {
        TipJar.tiers.compactMap { tier in product(tier).map { (tier, $0.displayPrice) } }
    }

    private func product(_ tier: TipJar.Tier) -> Product? { products[TipJar.productID(bundleID: bundleID, tier: tier.id)] }

    /// For the app's whole life, from launch: finishes tips that came through outside `tip`
    /// (a parent approved it later, or the app was closed halfway). Apple offers them again until they're finished.
    public static func finishLateTips() -> Task<Void, Never> {
        Task { for await result in Transaction.updates { if case .verified(let tip) = result { await tip.finish() } } }
    }

    /// Leaves a tip, one at a time.
    public func tip(_ tier: TipJar.Tier) async {
        guard progress.start(tier.id) else { return }
        progress.end(await buy(tier))
    }

    /// Settings closed: next time it starts with the usual words.
    public func reset() { if progress.paying == nil { progress = TipProgress() } }

    /// A tip is consumable: it's finished at once, and nothing is unlocked or stored.
    private func buy(_ tier: TipJar.Tier) async -> TipJar.Outcome {
        guard let product = product(tier), let result = try? await product.purchase() else { return .failed }
        switch result {
        case .success(.verified(let transaction)):
            await transaction.finish()
            return .thanked
        case .success(.unverified): return .failed
        case .pending: return .pending
        case .userCancelled: return .cancelled
        @unknown default: return .failed
        }
    }
}
#endif
