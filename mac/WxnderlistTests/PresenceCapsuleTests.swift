import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// A model with its data in a temporary folder of its own, deleted with it.
@MainActor final class OwnFolderModel {
    let home: URL
    let model: AppModel

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("presence-capsule-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let was = ProcessInfo.processInfo.environment["WX_APP_HOME"]
        setenv("WX_APP_HOME", home.path, 1)
        defer { if let was { setenv("WX_APP_HOME", was, 1) } else { unsetenv("WX_APP_HOME") } }
        try #require(Account.directory.path == home.path)
        model = try AppModel(account: Account(server: "http://127.0.0.1:9", email: "ann@example.com", token: "none", userID: "me"))
    }

    isolated deinit {
        model.stopListening()
        try? FileManager.default.removeItem(at: home)
    }
}

@MainActor struct PresenceCapsuleTests {
    /// Someone comes while the window is covered (nothing moves then): uncovered, they're there.
    @Test func whoCameWhileTheWindowWasCoveredShows() async throws {
        let own = try OwnFolderModel()
        let model = own.model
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

/// The capsule drawn into a bitmap at chosen times (no window on screen): the avatar comes in
/// before the eyes and leaves after them, and between looks it waits for the next one.
@MainActor struct PresenceCapsuleDrawingTests {
    let own: OwnFolderModel
    var model: AppModel { own.model }
    let window: NSWindow
    let view: PresenceCapsuleView
    let colors: ColorSet.Colors

    init(dark: Bool = false) throws {
        own = try OwnFolderModel()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view = PresenceCapsuleView(model: own.model)
        window.contentView?.addSubview(view)
        colors = Theme.all[0].set(dark: dark).colors
        view.fill = Palette.color(colors.fillBase)
        view.colors = PresenceCapsule.colors(colors)
    }

    static let seed = PresenceCapsule.seed("01a29e4b-8394-7587-862a-0be8d758650f")

    /// The view at `t`, 4 pixels a point.
    func drawn(at t: Double) -> NSBitmapImageRep {
        PresenceCapsuleView.clock = { t }
        view.redraw()
        let width = (view.frameNow?.width ?? PresenceCapsule.eyesOnly).rounded(.up)
        view.frame = NSRect(x: 10, y: 10, width: width, height: PresenceCapsule.height)
        view.layoutSubtreeIfNeeded()
        view.redraw()
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width) * 4, pixelsHigh: Int(PresenceCapsule.height) * 4, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// How many pixels are the eyes' whites.
    func whitePixels(_ rep: NSBitmapImageRep) -> Int {
        let white = Palette.color(PresenceCapsule.colors(colors).white).usingColorSpace(.deviceRGB)!
        var n = 0
        for x in 0..<rep.pixelsWide { for y in 0..<rep.pixelsHigh {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.alphaComponent > 0.9 else { continue }
            if abs(c.redComponent - white.redComponent) + abs(c.greenComponent - white.greenComponent) + abs(c.blueComponent - white.blueComponent) < 0.06 { n += 1 }
        } }
        return n
    }

    @Test func theAvatarComesBeforeTheEyesAndLeavesAfterThem() throws {
        defer { window.close(); PresenceCapsuleView.clock = { Date().timeIntervalSince1970 } }
        let at = 1_000_000.0
        view.capsule = PresenceTimeline.Capsule(viewers: [.init(user: "ben", joined: at)], appeared: at)
        let popping = drawn(at: at + 0.1)
        #expect(popping.pixelsWide == 22 * 4)
        #expect(whitePixels(popping) == 0)
        #expect(view.alphaValue > 0.5)
        let open = drawn(at: at + 0.6)
        #expect(open.pixelsWide == 41 * 4)
        #expect(whitePixels(open) > 200)

        view.capsule = PresenceTimeline.Capsule(viewers: [.init(user: "ben", joined: at, left: at + 10)], appeared: at, vanished: at + 10)
        #expect(whitePixels(drawn(at: at + 10.12)) == 0)              // shut
        #expect(view.alphaValue == 1)
        let closed = drawn(at: at + 10.24)                              // closed up to the avatar, still there
        #expect(closed.pixelsWide == 22 * 4)
        #expect(view.alphaValue > 0.85)                               // and only starting to fade
        _ = drawn(at: at + 10.4)
        #expect(view.alphaValue == 0)
    }

    @Test func betweenLooksItWaitsForTheNext() throws {
        defer { window.close(); PresenceCapsuleView.clock = { Date().timeIntervalSince1970 } }
        let capsule = PresenceTimeline.Capsule(viewers: [.init(user: "ben", joined: 0)], appeared: 0)
        view.capsule = capsule
        view.seed = Self.seed
        let looks = PresenceCapsule.idleLooks(capsule, seed: Self.seed, from: 1_000_000, to: 1_000_020)
        let look = try #require(looks.first)
        PresenceCapsuleView.clock = { look.start - 0.5 }
        #expect(view.schedule.moving == false)
        #expect(view.schedule.next == look.start)
        PresenceCapsuleView.clock = { look.start + 0.1 }
        #expect(view.schedule.moving)
        PresenceCapsuleView.clock = { look.end + 0.01 }
        #expect(view.schedule.moving == false)
        #expect(view.schedule.next == looks[1].start)
        // No seed (a check, or Reduce Motion): still, and nothing to wait for.
        view.seed = nil
        #expect(view.schedule.moving == false)
        #expect(view.schedule.next == nil)
    }

    /// TEST_RUNNER_WX_CAPSULE_STRIPS=<folder> make mac-test: the pull request's strips (in, a look,
    /// out; light and dark), drawn as the app draws them.
    @Test func strips() throws {
        guard let folder = ProcessInfo.processInfo.environment["WX_CAPSULE_STRIPS"] else { return }
        window.close()
        for dark in [false, true] {
            let t = try PresenceCapsuleDrawingTests(dark: dark)
            defer { t.window.close(); PresenceCapsuleView.clock = { Date().timeIntervalSince1970 } }
            let at = 1_000_000.0
            let still = PresenceTimeline.Capsule(viewers: [.init(user: "ben", joined: 0)], appeared: 0)
            let look = try #require(PresenceCapsule.idleLooks(still, seed: Self.seed, from: at, to: at + 60).first { $0.kind == .glanceBlink })
            let rows: [(String, PresenceTimeline.Capsule, [Double])] = [
                ("in", .init(viewers: [.init(user: "ben", joined: at)], appeared: at), stride(from: 0.0, through: 0.5, by: 0.05).map { at + $0 }),
                ("look", still, [0, 0.06, 0.12, 0.18, 0.26, 0.34, 0.37, 0.4, 0.45, 0.5, 0.54].map { look.start + $0 }),
                ("out", .init(viewers: [.init(user: "ben", joined: 0, left: at)], appeared: 0, vanished: at), stride(from: 0.0, through: 0.4, by: 0.04).map { at + $0 }),
            ]
            for (name, capsule, times) in rows {
                t.view.capsule = capsule
                t.view.seed = Self.seed
                let cell = 52.0, scale = 4.0
                let strip = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(cell * scale) * times.count, pixelsHigh: Int(30 * scale), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                strip.size = NSSize(width: cell * Double(times.count), height: 30)
                let frames = times.map { (t.drawn(at: $0), t.view.alphaValue) }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: strip)
                Palette.color(t.colors.bgBase).setFill()
                NSRect(origin: .zero, size: strip.size).fill()
                for (i, (rep, alpha)) in frames.enumerated() {
                    rep.draw(in: NSRect(x: cell * Double(i) + 5, y: 4, width: rep.size.width, height: rep.size.height),
                             from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
                }
                NSGraphicsContext.restoreGraphicsState()
                try strip.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder).appendingPathComponent("mac-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
