import Foundation
import Testing
@testable import WxCore

/// A server that keeps settings and allows only `themes`. With `together` it takes several at
/// once (PUT /settings), all or none; without, it predates that and answers 404 there.
final class SettingsServer: ApiTransport, @unchecked Sendable {
    var themes: Set<String>
    let together: Bool
    var rows: [String: [String: JSONValue]] = [:]
    var requests: [String] = []
    /// Off: a server from before the `languages` setting.
    var knowsLanguages = true

    init(themes: Set<String>, together: Bool) {
        self.themes = themes
        self.together = together
    }

    func request(_ method: String, _ path: String, _ params: JSONValue) async throws -> JSONValue {
        if method == "GET", path == "/root" { return ["object": ["id": "root", "revision": 1]] }
        requests.append("\(method) \(path)")
        if method == "PUT", path == "/settings" {
            guard together else { throw ApiError(status: 404, body: ["error": "not_found"]) }
            let items = params["settings"]?.arrayValue ?? []
            for item in items { try check(item) }
            let written = items.map(write)
            return ["object": written[0], "changes": .array(written)]
        }
        try check(params)
        var item = params.objectValue ?? [:]
        if item["id"] == nil, let id = path.split(separator: "/").last { item["id"] = .string(String(id)) }
        let written = write(.object(item))
        return ["object": written, "changes": [written]]
    }

    func check(_ item: JSONValue) throws {
        let id = item["id"]?.stringValue ?? ""
        let key = item["key"]?.stringValue ?? rows[id]?["key"]?.stringValue
        if key == "languages", !knowsLanguages {
            throw ApiError(status: 422, body: ["error": "invalid", "fields": ["key": ["is not a known setting"]]])
        }
        if key == "theme", let value = item["value"]?.stringValue, !themes.contains(value) {
            throw ApiError(status: 422, body: ["error": "invalid", "fields": ["value": ["is not allowed for theme"]]])
        }
    }

    func write(_ item: JSONValue) -> JSONValue {
        let id = item["id"]?.stringValue ?? ""
        var row = rows[id] ?? ["id": .string(id), "type": "setting", "user_id": "me", "revision": 0]
        for (k, v) in item.objectValue ?? [:] where k != "revision" { row[k] = v }
        row["revision"] = .number(Double((row["revision"]?.intValue ?? 0) + 1))
        rows[id] = row
        return .object(row)
    }
}

struct SettingsTogetherTests {
    /// Rosé Pine (its font, serif, shown because the font follows the theme), stored on the server too.
    func setUp(_ server: SettingsServer) throws -> (Store, SyncEngine) {
        let store = try Store()
        try store.write { db in
            try RootRecord(id: "root", revision: 1).insert(db)
            try SettingRecord(id: "s-theme", revision: 3, userID: "me", key: "theme", value: "Rosé Pine").insert(db)
            try SettingRecord(id: "s-font", revision: 2, userID: "me", key: "font", value: "theme").insert(db)
        }
        server.rows["s-theme"] = ["id": "s-theme", "type": "setting", "user_id": "me", "key": "theme", "value": "Rosé Pine", "revision": 3]
        server.rows["s-font"] = ["id": "s-font", "type": "setting", "user_id": "me", "key": "font", "value": "theme", "revision": 2]
        return (store, try SyncEngine(store: store, transport: server, userID: "me"))
    }

    final class Told: @unchecked Sendable { var refusals: [Refusal] = [] }

    @Test func choosingAThemeSendsItAndTheKeptFontAsOneWrite() async throws {
        let server = SettingsServer(themes: ["Rosé Pine", "Classic"], together: true)
        let (store, engine) = try setUp(server)
        try await engine.chooseTheme("Classic")
        try await engine.pushPending()
        #expect(server.requests == ["PUT /settings"])
        #expect(try store.settings()["theme"] == "Classic")
        #expect(try store.settings()["font"] == "serif")
        #expect(try store.allPending().isEmpty)
        #expect(server.rows["s-theme"]?["value"]?.stringValue == "Classic" && server.rows["s-font"]?["value"]?.stringValue == "serif")
    }

    @Test func aRefusedThemeLeavesTheFontAsItWasAndSaysWhy() async throws {
        let server = SettingsServer(themes: ["Rosé Pine"], together: true)
        let (store, engine) = try setUp(server)
        let told = Told()
        await engine.setRefusalHandler { told.refusals.append($0) }
        try await engine.chooseTheme("Classic")
        try await engine.pushPending()
        // Both are back as the server has them: one click, one change, kept or not as a whole.
        #expect(try store.settings()["theme"] == "Rosé Pine")
        #expect(try store.settings()["font"] == "theme")
        #expect(try store.allPending().isEmpty)
        #expect(server.rows["s-font"]?["value"]?.stringValue == "theme")
        #expect(told.refusals.map(\.message) == ["The server doesn't know the theme “Classic”, so it wasn't saved. The server may need updating."])
    }

    /// Nobody chose it, so nobody is told; what's sent with it is kept, and it isn't tried again.
    @Test func aServerThatDoesntKnowLanguagesKeepsTheRestQuietly() async throws {
        let server = SettingsServer(themes: ["Rosé Pine"], together: true)
        server.knowsLanguages = false
        let (store, engine) = try setUp(server)
        let told = Told()
        await engine.setRefusalHandler { told.refusals.append($0) }
        #expect(try await engine.adoptTimeZone("Europe/Berlin"))
        #expect(try await engine.adoptLanguages(["de-DE"]))
        try await engine.pushPending()
        #expect(told.refusals.isEmpty)
        #expect(try store.allPending().isEmpty)
        #expect(try store.setting("time_zone") == "Europe/Berlin")
        #expect(try store.setting("languages") == "")
        #expect(try await !engine.adoptLanguages(["de-DE"]))
    }

    @Test func aServerFromBeforeGetsThemOneByOneAndARefusalStillSaysWhy() async throws {
        let server = SettingsServer(themes: ["Rosé Pine"], together: false)
        let (store, engine) = try setUp(server)
        let told = Told()
        await engine.setRefusalHandler { told.refusals.append($0) }
        try await engine.chooseTheme("Classic")
        try await engine.pushPending()
        #expect(server.requests.first == "PUT /settings")
        #expect(server.requests.dropFirst().allSatisfy { $0.hasPrefix("PUT /settings/") })
        #expect(try store.settings()["theme"] == "Rosé Pine")
        #expect(told.refusals.map(\.settings) == [["theme": "Classic"]])
        // Later settings go one by one straight away.
        try await engine.setSetting("appearance", "dark")
        server.requests = []
        try await engine.pushPending()
        #expect(server.requests.allSatisfy { $0 != "PUT /settings" })
    }

    @Test func aNewSettingAndAChangedOneGoTogether() async throws {
        let server = SettingsServer(themes: ["Rosé Pine", "Mint"], together: true)
        let (store, engine) = try setUp(server)
        try await engine.setSettings([("theme", "Mint"), ("appearance", "light")])
        try await engine.pushPending()
        #expect(server.requests == ["PUT /settings"])
        #expect(try store.settings()["appearance"] == "light")
        #expect(try store.allPending().isEmpty)
    }

    @Test func whatARefusalSays() {
        #expect(Refusal(type: .setting, settings: ["font": "serif", "theme": "Purple"], reason: "is not allowed for theme", status: 422).message
            == "The server doesn't know the theme “Purple”, so it wasn't saved. The server may need updating.")
        #expect(Refusal(type: .setting, settings: ["appearance": "dark"], reason: "forbidden", status: 403).message
            == "The server didn't save the appearance “Dark”: forbidden.")
        #expect(Refusal(type: .task, reason: nil, status: 422).message == "The server didn't save a change.")
        #expect(Refusal.reason(ApiError(status: 422, body: ["error": "invalid", "fields": ["value": ["is not allowed for theme"]]])) == "is not allowed for theme")
    }
}
