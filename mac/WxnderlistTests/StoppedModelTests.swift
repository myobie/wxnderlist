import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// A window that's closed for good (AppModel.stop) hears nothing more: two accounts' models that both
/// heard the app's appearance change would set it back and forth, and redraw, for ever.
@MainActor @Suite(.serialized) struct StoppedModelTests {
    @Test func aStoppedModelHearsNoChange() async throws {
        let f = try await DropLandingTests.Fixture()
        defer { f.close(); NSApp.appearance = nil }
        try await f.model.engine.setSetting("appearance", "light")
        var redraws = 0
        let watch = NotificationCenter.default.addObserver(forName: .storeDidChange, object: f.model, queue: nil) { _ in MainActor.assumeIsolated { redraws += 1 } }
        defer { NotificationCenter.default.removeObserver(watch) }
        try await turns()
        #expect(redraws > 0 && NSApp.appearance?.name == .aqua)

        // Asked for just before it stops, too.
        redraws = 0
        f.model.storeChanged()
        f.model.stopListening()
        NSApp.appearance = NSAppearance(named: .darkAqua)
        _ = try await f.model.engine.createList(title: "Later")
        try await turns()
        #expect(redraws == 0 && NSApp.appearance?.name == .darkAqua)
    }

    func turns() async throws {
        for _ in 0..<4 { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
    }
}
