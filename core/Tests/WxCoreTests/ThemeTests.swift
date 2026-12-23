import Foundation
import Testing
@testable import WxCore

/// The built-in themes are the theme builder's (fixtures/color-system.json):
/// the same eight, in its order, with exactly its sets. BuiltInThemes.swift is
/// written from the fixture by bin/gen-themes; this fails until it's rerun.
struct ThemeTests {
    struct Fixture: Decodable {
        struct Mode: Decodable { let set: [String: String] }
        struct Entry: Decodable { let id, name, note: String; let light, dark: Mode }
        let themes: [Entry]
    }

    func fixture() throws -> Fixture {
        let url = Fixtures.repo
            .appendingPathComponent("fixtures/color-system.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    @Test func theBuiltInThemesAreTheBuildersInItsOrder() throws {
        let f = try fixture()
        #expect(Theme.all.map(\.id) == f.themes.map(\.id))
        #expect(Theme.all.map(\.name) == ["Classic", "Notes", "Catppuccin", "Rosé Pine", "Ayu", "Everforest", "Mint", "Purple"])
        for (theme, entry) in zip(Theme.all, f.themes) {
            #expect(theme.name == entry.name && theme.note == entry.note, "\(entry.id)")
            #expect(theme.light == ColorSet(dark: false, values: entry.light.set), "\(entry.id) light")
            #expect(theme.dark == ColorSet(dark: true, values: entry.dark.set), "\(entry.id) dark")
        }
    }

    @Test func classicIsTheDefaultAndOlderThemesFindTheirSuccessor() {
        #expect(Theme.defaultName == "Classic")
        #expect(Theme.named(nil).name == "Classic" && Theme.named("Nope").name == "Classic")
        #expect(Theme.named("Nord").name == "Classic" && Theme.named("Red Graphite").name == "Classic")
        #expect(Theme.named("Catppuccin Latte").name == "Catppuccin" && Theme.named("Catppuccin Macchiato").name == "Catppuccin")
        #expect(Theme.named("Rosé Pine Dawn").name == "Rosé Pine" && Theme.named("Rosé Pine").name == "Rosé Pine")
        #expect(Theme.named("Ayu Mirage").name == "Ayu" && Theme.named("Dark Notes").name == "Notes")
        #expect(Theme.named("Everforest Dark").name == "Everforest" && Theme.named("Everforest Light").name == "Everforest")
        #expect(Theme.named("Mint").name == "Mint")
        // Every successor is a built-in theme.
        #expect(Theme.formerNames.values.allSatisfy { name in Theme.all.contains { $0.name == name } })
    }

    @Test func olderDarkThemesStayDarkUntilAnAppearanceIsChosen() {
        typealias Mode = Appearance.Mode
        #expect(Mode(setting: nil, theme: "Everforest Dark") == .dark && Mode(setting: nil, theme: "Nord") == .dark)
        #expect(Mode(setting: nil, theme: "Everforest Light") == .system && Mode(setting: nil, theme: "Rosé Pine") == .system)
        #expect(Mode(setting: nil, theme: nil) == .system && Mode(setting: "nonsense", theme: "Classic") == .system)
        // A chosen appearance wins, System included.
        #expect(Mode(setting: "system", theme: "Dracula") == .system && Mode(setting: "light", theme: "Dracula") == .light)
        #expect(Theme.formerDarkNames.isDisjoint(with: Theme.all.map(\.name)))
    }

    @Test func everyThemeHasAFontSoundAndWidgetLook() {
        #expect(Set(Theme.personas.keys) == Set(Theme.all.map(\.id)))
        let classic = Theme.named("Classic"), notes = Theme.named("Notes")
        #expect(classic.font == .rounded && classic.sound == .pop && classic.widget == .soft)
        #expect(notes.font == .grotesk && notes.sound == .pencil && notes.widget == .outline)
    }

    @Test func soundsAreTheDesignsEight() {
        #expect(Theme.Sound.allCases.map { $0.spec.label } == ["Pop", "Paper", "Typewriter", "Synth", "Wood", "Arcade", "Chime", "Pencil"])
        #expect(Theme.Sound.chime.spec.notes == [1047, 1319, 1568])
    }
}

/// The account's look comes from its settings (per account, never shared).
struct AppearanceTests {
    @Test func defaultsToClassicFollowingTheDevice() throws {
        let a = try Store(path: nil).appearance()
        #expect(a.theme.name == "Classic" && a.mode == .system && a.font == .rounded && a.sound == .pop && a.soundOn)
        #expect(a.colors(systemDark: false) == Theme.named("Classic").light.colors)
        #expect(a.colors(systemDark: true) == Theme.named("Classic").dark.colors)
    }

    @Test func lightAndDarkIgnoreTheDevice() {
        let ef = Theme.named("Everforest")
        let dark = Appearance(theme: ef, mode: .dark, fontChoice: "theme", soundOn: true)
        #expect(dark.isDark(systemDark: false) && dark.set(systemDark: false) == ef.dark)
        let light = Appearance(theme: ef, mode: .light, fontChoice: "theme", soundOn: true)
        #expect(!light.isDark(systemDark: true) && light.set(systemDark: true) == ef.light)
        let system = Appearance(theme: ef, fontChoice: "theme", soundOn: true)
        #expect(system.set(systemDark: true) == ef.dark && system.set(systemDark: false) == ef.light)
    }

    @Test func aChosenFontOverridesTheThemesOwn() {
        let rp = Appearance(theme: Theme.named("Rosé Pine"), fontChoice: "theme", soundOn: true)
        #expect(rp.font == .serif && rp.sound == .chime)
        #expect(Appearance(theme: Theme.named("Rosé Pine"), fontChoice: "mono", soundOn: false).font == .mono)
    }

    /// The server only accepts settings in fixtures/settings.json: every theme name and font must be there.
    @Test func everyThemeAndFontIsAnAllowedSetting() throws {
        struct Spec: Decodable { let settings: [String: AllowedValues] }
        enum AllowedValues: Decodable {
            case list([String]), pattern
            init(from decoder: Decoder) throws {
                if let l = try? [String](from: decoder) { self = .list(l) } else { self = .pattern }
            }
        }
        let spec = try Fixtures.load("settings.json", as: Spec.self)
        guard case .list(let themes)? = spec.settings["theme"], case .list(let fonts)? = spec.settings["font"],
              case .list(let modes)? = spec.settings["appearance"] else {
            Issue.record("theme, appearance and font must be listed settings"); return
        }
        // The built-in themes first; then the older names, still accepted from older apps.
        #expect(Array(themes.prefix(Theme.all.count)) == Theme.all.map(\.name))
        #expect(Set(Theme.formerNames.keys).isSubset(of: Set(themes)))
        #expect(modes == Appearance.Mode.allCases.map(\.rawValue))
        #expect(Set(fonts) == Set(["theme"] + Theme.Font.allCases.map(\.rawValue)))
    }

    @Test func soundsSynthesizeAudibleShortClips() {
        for sound in Theme.Sound.allCases {
            let s = ThemeSoundSynth.samples(sound.spec)
            let peak = s.map { abs($0) }.max() ?? 0
            #expect(peak > 0.01 && peak <= Float(sound.spec.volume) * Float(sound.spec.notes.count) + 0.001, "\(sound)")
            #expect(Double(s.count) / ThemeSoundSynth.sampleRate < 1, "\(sound) is short")
        }
    }

    @Test func soundsAsWAVHoldTheSamePCM() {
        let spec = Theme.Sound.allCases[0].spec
        let samples = ThemeSoundSynth.samples(spec)
        let wav = [UInt8](ThemeSoundSynth.wav(spec))
        func u32(_ at: Int) -> Int { Int(wav[at]) | Int(wav[at + 1]) << 8 | Int(wav[at + 2]) << 16 | Int(wav[at + 3]) << 24 }
        func i16(_ at: Int) -> Int16 { Int16(bitPattern: UInt16(wav[at]) | UInt16(wav[at + 1]) << 8) }
        #expect(String(decoding: wav[0..<4], as: UTF8.self) == "RIFF")
        #expect(String(decoding: wav[8..<16], as: UTF8.self) == "WAVEfmt ")
        #expect(u32(4) == wav.count - 8)
        #expect(u32(24) == 44_100)                  // sample rate
        #expect(Int(i16(22)) == 1 && Int(i16(34)) == 16) // mono, 16-bit
        #expect(String(decoding: wav[36..<40], as: UTF8.self) == "data")
        #expect(u32(40) == samples.count * 2)
        #expect(wav.count == 44 + samples.count * 2)
        let loudest = samples.indices.max { abs(samples[$0]) < abs(samples[$1]) }!
        #expect(abs(Int(i16(44 + loudest * 2)) - Int((samples[loudest] * 32767).rounded())) <= 1)
    }
}
