import AppKit
import Testing
import WxCore
@testable import Wxnderlist

@MainActor struct PresenceCapsuleTests {
    /// Someone comes while the window is covered (nothing moves then): uncovered, they're there.
    @Test func whoCameWhileTheWindowWasCoveredShows() async throws {
        let model = try AppModel(account: Account(server: "http://127.0.0.1:9", email: "ann@example.com", token: "none", userID: "me"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        #expect(!window.occlusionState.contains(.visible))
        let view = PresenceCapsuleView(model: model)
        window.contentView?.addSubview(view)
        let now = PresenceCapsuleView.now
        let capsule = PresenceTimeline.Capsule(viewers: [.init(user: "ben", joined: now)], appeared: now)
        view.capsule = capsule
        #expect(view.alphaValue < 0.5)
        let settles = PresenceCapsule.settlesAt(capsule, reducedMotion: false)
        try await Task.sleep(for: .seconds(max(0, settles - PresenceCapsuleView.now) + 0.05))
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(view.alphaValue == 1)
    }
}
