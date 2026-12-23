import Foundation
import Testing
@testable import WxCore

/// Which app icon shows: the theme's until one is picked, and the one picked until Match theme is on again.
@Suite struct AppIconChoiceTests {
    let mint = Theme.named("Mint"), notes = Theme.named("Notes")

    @Test func itFollowsTheThemeUntilOneIsPicked() {
        #expect(AppIconChoice().icon(theme: mint) == mint)
        let picked = AppIconChoice.picking(notes)
        #expect(!picked.matchesTheme)
        #expect(picked.icon(theme: mint) == notes)
    }

    @Test func turningMatchThemeOffKeepsTheIconShowing() {
        let off = AppIconChoice.matching(false, showing: mint)
        #expect(off.icon(theme: notes) == mint)
        #expect(AppIconChoice.matching(true, showing: mint).icon(theme: notes) == notes)
    }

    @Test func itIsKept() throws {
        let name = "AppIconChoiceTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AppIconChoice(from: defaults) == AppIconChoice())
        AppIconChoice.picking(mint).save(to: defaults)
        #expect(AppIconChoice(from: defaults) == .picking(mint))
    }

    /// An icon that's gone (an older app, or a theme removed) is Classic's.
    @Test func anUnknownIconIsTheAppsOwn() {
        #expect(AppIconChoice(matchesTheme: false, picked: "gone").icon(theme: mint) == Theme.named(nil))
        #expect(Theme.appIcon(named: "AppIcon-gone") == Theme.named(nil))
    }

    /// Every theme has its icon and its pictures in the repository, and the names lead back to it.
    @Test func everyThemeHasAnIcon() {
        let root = Fixtures.repo
        for theme in Theme.all {
            #expect(Theme.appIcon(named: theme.appIconName) == theme)
            let dock = theme.dockIconPicture.map { picture in ["light", "dark"].map { "apple/DockIcons.xcassets/\(picture).imageset/\($0).png" } } ?? []
            #expect(dock.isEmpty == (theme == Theme.named(nil)))
            for path in dock + ["apple/AppIcons/\(theme.appIconName ?? "AppIcon").icon/icon.json", "apple/AppIconPictures.xcassets/\(theme.appIconPicture).imageset/light.png",
                         "apple/AppIconPictures.xcassets/\(theme.appIconPicture).imageset/dark.png"] {
                #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path), "no \(path)")
            }
        }
    }
}
