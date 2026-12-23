import Foundation

/// Loads JSON files from the repository's shared `fixtures/` folder.
enum Fixtures {
    /// The repository: WX_REPO when it's set (on Android, `bin/android test` copies what the tests
    /// read to the emulator), else the folder these files are in.
    static var repo: URL {
        if let repo = ProcessInfo.processInfo.environment["WX_REPO"] { return URL(fileURLWithPath: repo) }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // WxCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // core
            .deletingLastPathComponent() // repo root
    }

    static var directory: URL { repo.appendingPathComponent("fixtures") }

    static func load<T: Decodable>(_ name: String, as type: T.Type) throws -> T {
        let data = try Data(contentsOf: directory.appendingPathComponent(name))
        return try JSONDecoder().decode(T.self, from: data)
    }
}
