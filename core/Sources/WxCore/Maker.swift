import Foundation

/// Who makes Wxnderlist, at the end of Settings ▸ Support Us, as on the website. The same everywhere
/// (fixtures/makers.json).
public struct Maker: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let handle: String
    public let url: URL

    /// Their picture (apple/People.xcassets).
    public var picture: String { "person-\(id)" }

    public static let line = "Made with ❤️ in Berlin by"
    public static let all = [
        Maker(id: "nathan", name: "Nathan Herald", handle: "@myobie", url: URL(string: "https://www.threads.com/@myobie")!),
        Maker(id: "julius", name: "Julius Yanik", handle: "@julius.yanik", url: URL(string: "https://www.threads.com/@julius.yanik")!),
    ]
}
