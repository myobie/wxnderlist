import XCTest

/// For bin/app-store-screenshots: the iPhone Duo's App Store pictures, open. Only XCUITest can
/// open the simulator's hinge, and only its own screenshots show the open screen (simctl's are
/// black then). Skipped unless the script sends the screens (WX_OPEN_SHOTS), so the touch tests
/// never run it.
final class DuoOpenShots: XCTestCase {
    struct Screen: Decodable { let name: String; let route: String }

    @MainActor func testTakeTheOpenScreens() throws {
        let env = ProcessInfo.processInfo.environment
        guard let spec = env["WX_OPEN_SHOTS"], let out = env["WX_SHOTS_OUT"] else { throw XCTSkip("only for bin/app-store-screenshots") }
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("this simulator doesn't fold") }
        let screens = try JSONDecoder().decode([Screen].self, from: Data(spec.utf8))
        hinge.angle = .pi
        defer { hinge.angle = 0 }
        for screen in screens {
            let app = XCUIApplication()
            app.launchEnvironment = [
                "WX_SERVER_URL": env["WX_SERVER_URL"] ?? "",
                "WX_SIGN_IN_EMAIL": env["WX_SIGN_IN_EMAIL"] ?? "",
                "WX_SIGN_IN_NAME": env["WX_SIGN_IN_NAME"] ?? "",
                "WX_ROUTE": screen.route,
                "WX_ACTIONS": "open-folder:Work; wait:2500",
                "WX_NO_ANIMATIONS": "1",
            ]
            app.launch()
            let done = app.descendants(matching: .any)["automation-done"].firstMatch
            XCTAssert(done.waitForExistence(timeout: 90), "\(screen.name): the app never said it had drawn \(screen.route)")
            // The screen once two screenshots in a row are the same.
            var last = XCUIScreen.main.screenshot().pngRepresentation
            for _ in 0..<15 {
                Thread.sleep(forTimeInterval: 0.4)
                let now = XCUIScreen.main.screenshot().pngRepresentation
                if now == last { break }
                last = now
            }
            try last.write(to: URL(fileURLWithPath: out).appendingPathComponent(screen.name + ".png"))
            app.terminate()
        }
    }
}
