import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// Only an app from the App Store takes tips through Apple; the one from the website opens Stripe's page.
@Suite struct SupportPaneTests {
    func app(receipt: Bool) throws -> Bundle {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SupportPaneTests-\(UUID().uuidString)/Wxnderlist.app")
        let contents = root.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.wxnderlist", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        if receipt {
            let dir = contents.appendingPathComponent("_MASReceipt")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data([1]).write(to: dir.appendingPathComponent("receipt"))
        }
        return try #require(Bundle(url: root))
    }

    @Test func theAppFromTheWebsiteHasNoReceipt() throws {
        #expect(!SettingsWindowController.fromAppStore(try app(receipt: false)))
    }

    @Test func anAppFromTheAppStoreHasOne() throws {
        #expect(SettingsWindowController.fromAppStore(try app(receipt: true)))
    }

    @Test func thisBuildHasNone() {
        #expect(!SettingsWindowController.fromAppStore())
    }

    func pane(_ tips: SupportTips, fromAppStore: Bool = false) -> SupportPaneController {
        let pane = SupportPaneController(server: "https://lists.example.com", guest: { false }, fromAppStore: fromAppStore)
        pane.tips = tips
        pane.draw()
        return pane
    }

    func all<V: NSView>(_ type: V.Type, in view: NSView) -> [V] { view.subviews.flatMap { ([$0 as? V].compactMap { $0 }) + all(type, in: $0) } }
    func words(_ pane: SupportPaneController) -> [String] { all(NSTextField.self, in: pane.view).map(\.stringValue) + all(ActionButton.self, in: pane.view).map(\.title) }

    @Test func aTipOpensStripesPage() throws {
        let page = URL(string: "https://buy.stripe.com/test_coffee")!
        let pane = pane(.web([(TipJar.tiers[1], page)]))
        var opened: [URL] = []
        pane.open = { opened.append($0) }
        let cards = all(TipCard.self, in: pane.view)
        #expect(cards.count == 1)
        cards.first?.performClick(nil)
        #expect(opened == [page])
        #expect(words(pane).contains(TipJar.title) && words(pane).contains("$3") && words(pane).contains(TipJar.stripeNote))
    }

    @Test func withoutTipsOnlyYourOtherDevices() {
        let pane = pane(.none)
        #expect(all(TipCard.self, in: pane.view).isEmpty && !words(pane).contains(TipJar.title))
        #expect(words(pane).contains("lists.example.com") && words(pane).contains("Android") && words(pane).contains("Julius Yanik"))
        #expect(pane.preferredContentSize.height > 100)
    }

    /// Apple's App Review guideline 2.3.10.
    @Test func anAppFromTheAppStoreNamesNoOtherPhone() {
        #expect(!words(pane(.none, fromAppStore: true)).contains("Android"))
    }
}
