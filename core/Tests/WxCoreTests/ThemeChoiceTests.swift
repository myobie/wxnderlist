import Foundation
import Testing
@testable import WxCore

/// Choosing a theme keeps the font on screen (fixtures/theme-choice.json,
/// shared with the server's Wx.ThemeChoiceTest).
struct ThemeChoiceTests {
    struct Case: Decodable {
        let theme, font: String?
        let choose: String
        let writes: [[String]]
    }

    func cases() throws -> [Case] {
        struct File: Decodable { let cases: [Case] }
        let url = Fixtures.repo
            .appendingPathComponent("fixtures/theme-choice.json")
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).cases
    }

    @Test func everyCaseWritesWhatTheFixtureSays() throws {
        for c in try cases() {
            let appearance = Appearance(theme: Theme.named(c.theme), fontChoice: c.font ?? "theme", soundOn: true)
            let writes = appearance.settingsToChoose(theme: c.choose).map { [$0.key, $0.value] }
            #expect(writes == c.writes, "\(c.theme ?? "nil")/\(c.font ?? "nil") → \(c.choose)")
        }
    }

    /// Through the engine and the store: the font drawn before and after is the same.
    @Test func theFontDrawnStaysWhenTheThemeChanges() async throws {
        for c in try cases() {
            let store = try Store()
            try store.setMeta("user_id", "me")
            let engine = try SyncEngine(store: store, transport: NoServer(), userID: "me")
            if let theme = c.theme { try await engine.setSetting("theme", theme) }
            if let font = c.font { try await engine.setSetting("font", font) }
            let before = store.appearance()
            try await engine.chooseTheme(c.choose)
            let after = store.appearance()
            #expect(after.theme == Theme.named(c.choose), "\(c.choose)")
            #expect(after.font == before.font, "\(c.theme ?? "nil")/\(c.font ?? "nil") → \(c.choose): \(before.font) → \(after.font)")
        }
    }
}
