import Foundation
import Testing
@testable import WxCore

/// The colour system must draw exactly what the theme builder exported
/// (fixtures/color-system.json): every resolved variable and every derived
/// colour of every set, byte for byte.
struct ColorSystemTests {
    struct Fixture: Decodable {
        struct Mode: Decodable {
            let set: [String: String]
            let resolved: [String: String]
            let fallbacks: [String: String]
            let derived: [String: String]
        }
        struct Entry: Decodable {
            let id, name: String
            let light, dark: Mode
        }
        struct Variable: Decodable {
            let id: String
            let required: Bool
            let fallback: String?
        }
        let variables: [Variable]
        let themes: [Entry]
    }

    func fixture() throws -> Fixture {
        let url = Fixtures.repo
            .appendingPathComponent("fixtures/color-system.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    func modes(_ f: Fixture) -> [(String, Bool, Fixture.Mode)] {
        f.themes.flatMap { [("\($0.name) light", false, $0.light), ("\($0.name) dark", true, $0.dark)] }
    }

    /// The fixture's variables are ours, minus the four added since its export
    /// (fg.danger, dueToday, link, navSelected), with the same fallbacks.
    @Test func variablesMatchTheBuilder() throws {
        let f = try fixture()
        let added: Set = ["fg.danger", "dueToday", "link", "navSelected"]
        #expect(f.variables.map(\.id) == ColorSystem.variables.filter { !added.contains($0) })
        for v in f.variables {
            #expect(v.required == ColorSystem.required.contains(v.id), "\(v.id)")
            #expect(v.fallback == ColorSystem.fallback[v.id], "\(v.id)")
        }
    }

    /// A page's divider ("---") is clearly there on every built-in theme, light and dark: its colour
    /// (pageRule) stands at least 1.6:1 (WCAG contrast) from the page it's drawn on (bg.raised: the
    /// Mac's detail card, the iPhone's detail, the web's card). border.subtle, which it was before,
    /// was as low as 1.00 (Catppuccin, Rosé Pine and Everforest dark) and 1.03 on Purple dark.
    @Test func pageDividersAreClearOnEveryTheme() throws {
        var low: [String] = []
        for (name, dark, mode) in modes(try fixture()) {
            let c = ColorSet(dark: dark, values: mode.set).colors
            let ratio = ColorSystem.M.contrast(c.pageRule, c.bgRaised)
            if ratio < ColorSystem.M.pageRuleContrast { low.append("\(name): \(c.pageRule) on \(c.bgRaised) is \(ratio)") }
            // Not much more than asked for: a divider, not a bar (the first step past 1.6 is under 1.7).
            #expect(ratio < 1.7, "\(name): \(ratio)")
        }
        #expect(ColorSystem.M.pageRuleContrast == 1.6)
        #expect(low.isEmpty, "\(low)")
    }

    @Test func everySetResolvesExactly() throws {
        var mismatches: [String] = []
        for (name, dark, mode) in modes(try fixture()) {
            let set = ColorSet(dark: dark, values: mode.set)
            let mine = set.resolved
            for (key, expected) in mode.resolved where mine[key] != expected {
                mismatches.append("\(name).\(key): \(mine[key] ?? "nil") ≠ \(expected)")
            }
            for (key, expected) in mode.fallbacks where set.fallbacks[key] != expected {
                mismatches.append("\(name) fallback \(key): \(set.fallbacks[key] ?? "nil") ≠ \(expected)")
            }
            // The added accents follow their chains.
            #expect(mine["dueToday"] == mine["due"] && mine["link"] == (mode.set["link"] ?? mine["buttons"]) && mine["navSelected"] == (mode.set["navSelected"] ?? mine["bg.sunken"]), "\(name)")
        }
        #expect(mismatches.isEmpty, "\(mismatches.count) mismatches: \(mismatches.prefix(12))")
    }

    /// Every derived colour, including danger (fg.danger, completed from the older rule).
    @Test func everyDerivedColourMatchesExactly() throws {
        var mismatches: [String] = []
        for (name, dark, mode) in modes(try fixture()) {
            let mine = ColorSet(dark: dark, values: mode.set).colors.derived
            #expect(Set(mine.keys) == Set(mode.derived.keys), "\(name): derived names")
            for (key, expected) in mode.derived where mine[key] != expected {
                mismatches.append("\(name).\(key): \(mine[key] ?? "nil") ≠ \(expected)")
            }
        }
        #expect(mismatches.isEmpty, "\(mismatches.count) mismatches: \(mismatches.prefix(12))")
    }

    /// A set that is missing required variables gets them filled as the builder does.
    @Test func completingOlderData() throws {
        let classic = try #require(try fixture().themes.first { $0.id == "classic" }).light
        var partial = classic.set
        for id in ["bg.selected", "border.selected", "solid.hover", "on.solid"] { partial[id] = nil }
        let done = ColorSet(dark: false, values: partial).completed.values
        #expect(done["bg.selected"] == classic.set["fill.base"])
        #expect(done["border.selected"] == classic.set["border.base"])
        #expect(done["on.solid"] == "#FFFFFF")
        // solid.base mixed 15% toward fg.primary in OkLab (source.js C.mix, run in node).
        #expect(done["solid.hover"] == "#C83323")
        #expect(ColorSystem.M.mixOk("#2F6FC1", "#FFFFFF", 0.5) == "#97B7E3")
    }

    /// Text on colour: white, the text colour or the well, whichever reads best.
    @Test func markOnPicksTheBestOfThree() {
        let v = ["fg.primary": "#2A2722", "bg.sunken": "#E4E4E4"]
        #expect(ColorSet.markOn(v, "#E62E1E") == "#FFFFFF")
        #expect(ColorSet.markOn(v, "#F6AE1A") == "#2A2722")
        let dark = ["fg.primary": "#EEEAE3", "bg.sunken": "#171615"]
        #expect(ColorSet.markOn(dark, "#EA3E35") == "#171615")
    }

    /// The contrast minimums of the spec hold, except the shortfalls it lists as designed.
    @Test func contrastMinimumsExceptTheKnownShortfalls() throws {
        let known: Set = [
            "Notes light solid.base", "Notes light solid.hover", "Notes light on.solid",
            "Rosé Pine light solid.base", "Rosé Pine light on.solid",
            "Ayu light solid.base", "Ayu light solid.hover", "Ayu light on.solid",
            "Everforest light solid.base", "Everforest light solid.hover", "Everforest light on.solid",
            "Notes light fg.tertiary", "Notes dark fg.tertiary", "Rosé Pine light fg.tertiary",
            "Everforest dark fg.tertiary",
        ]
        let minimums: [(String, String, Double)] = [
            ("fg.primary", "bg.raised", 4.5), ("fg.secondary", "bg.raised", 3), ("fg.tertiary", "bg.raised", 3),
            ("fg.danger", "bg.raised", 4.5), ("solid.base", "bg.raised", 3), ("solid.hover", "bg.raised", 3),
            ("on.solid", "solid.base", 3),
        ]
        var failing: Set<String> = []
        for (name, dark, mode) in modes(try fixture()) {
            let r = ColorSet(dark: dark, values: mode.set).resolved
            for (id, on, min) in minimums where ColorSystem.M.contrast(r[id]!, r[on]!) < min {
                failing.insert("\(name) \(id)")
            }
        }
        #expect(failing == known)
    }
}
