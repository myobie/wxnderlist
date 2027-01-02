import AppKit
import WxCore

/// What bin/mac-check, bin/site-screenshots and the unit tests ask of the app, through
/// environment variables (WX_…). Development builds only: a release reads none of them, and
/// has none of the code that drives the app (Snapshot, SnapshotDialogs, ViewDump).
@MainActor enum Checks {
    #if DEBUG
    nonisolated static let env = ProcessInfo.processInfo.environment
    /// A check or a picture is driving the app (WX_SNAPSHOT): no animations, no system prompts.
    nonisolated static let running = env["WX_SNAPSHOT"] != nil
    /// Hosting the unit tests (make mac-test).
    nonisolated static let hostingUnitTests = env["XCTestConfigurationFilePath"] != nil
    /// Where copying puts things: a pasteboard of its own in a check or a unit test, which leaves the
    /// clipboard of whoever is at the Mac alone.
    static let pasteboard: NSPasteboard = running || hostingUnitTests
        ? NSPasteboard(name: .init("com.wxnderlist.mac-check.\(ProcessInfo.processInfo.processIdentifier)")) : .general
    #else
    nonisolated static let running = false
    nonisolated static let hostingUnitTests = false
    static var pasteboard: NSPasteboard { .general }
    #endif

    /// With WX_SIGN_IN_EMAIL, signs in without the window. False when nothing asked for it.
    static func signIn(_ app: AppDelegate) -> Bool {
        #if DEBUG
        guard let email = env["WX_SIGN_IN_EMAIL"] else { return false }
        Task {
            do {
                let server = env["WX_SERVER_URL"] ?? "http://localhost:4000"
                // "guest": Try It Without an Account.
                if email == "guest" { return app.open(try await Account.tryIt(server: server)) }
                if env["WX_SIGN_IN_WITH_CODE"] == "1" { return signInThroughTheWindow(app, email: email) }
                app.open(try await Account.signIn(server: server, email: email, name: env["WX_SIGN_IN_NAME"]))
            } catch {
                NSLog("sign in failed: \(error)")
                app.showSignIn()
            }
        }
        return true
        #else
        return false
        #endif
    }

    /// Once the app has launched: WX_DIALOG_ANSWERS are the buttons to press on the questions that
    /// come.
    static func launched(_ app: AppDelegate) {
        #if DEBUG
        if let answers = env["WX_DIALOG_ANSWERS"], let picture = env["WX_DIALOG_PICTURE"] {
            SnapshotDialogs.answer(answers.split(separator: "|").map(String.init), picturePath: picture)
        }
        #endif
    }

    /// macOS gave the app links: noted next to WX_DIALOG_PICTURE (<name>-link), so a check can tell
    /// a link that never arrived from one the app did nothing with.
    static func opened(_ urls: [URL]) {
        #if DEBUG
        guard !urls.isEmpty, let picture = env["WX_DIALOG_PICTURE"] else { return }
        try? Data().write(to: URL(fileURLWithPath: picture.replacingOccurrences(of: ".png", with: "-link")))
        #endif
    }

    /// Signed in, the main window up: the steps in WX_SNAPSHOT_ACTIONS.
    static func run(_ controller: MainWindowController) {
        #if DEBUG
        Snapshot.scheduleIfRequested(controller)
        #endif
    }

    /// Pictures of the sign-in window pick light or dark (WX_SNAPSHOT_APPEARANCE).
    static func pickSignInAppearance() {
        #if DEBUG
        if running, let mode = env["WX_SNAPSHOT_APPEARANCE"] {
            NSApp.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        }
        #endif
    }

    /// WX_SNAPSHOT with nobody signed in: draws the sign-in window and quits. WX_SNAPSHOT_PICK=other
    /// shows the address field, empty (WX_SNAPSHOT_TYPE types in it, WX_SNAPSHOT_PRESS=1 presses the
    /// button), =production our server; WX_SNAPSHOT_SIGN_IN=code or name shows that step.
    static func drawSignIn(_ controller: SignInWindowController) {
        #if DEBUG
        guard let path = env["WX_SNAPSHOT"], env["WX_SIGN_IN_EMAIL"] == nil else { return }
        if let pick = env["WX_SNAPSHOT_PICK"] {
            controller.server = SignInServer(lastUsed: env["WX_LAST_SERVER"])
            if pick == "other" { controller.askForServer() }
            if let typed = env["WX_SNAPSHOT_TYPE"] {
                controller.serverField.stringValue = typed
                controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: controller.serverField))
            }
            if env["WX_SNAPSHOT_PRESS"] != nil { controller.button.performClick(nil) }
        }
        if env["WX_SNAPSHOT_SIGN_IN"] == "code" {
            controller.email.stringValue = "you@example.com"
            controller.step = .code(email: "you@example.com", note: String(localized: "We emailed a code to you@example.com."))
            controller.window?.makeFirstResponder(controller.codeField)
        } else if env["WX_SNAPSHOT_SIGN_IN"] == "name" {
            // Nothing is saved: the picture quits before Continue.
            controller.signedIn(Account(server: "", email: "nora@example.com", token: "", userID: ""), askName: "Nora")
        }
        // Drawn once the server has said what it offers (a slow machine takes longer than 1.5 s), or after 10 s.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            for _ in 0..<40 {
                guard !controller.server.hasAnswered else { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            try? await Task.sleep(for: .milliseconds(500))
            guard let view = controller.window?.contentView?.superview ?? controller.window?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            if let dump = env["WX_SNAPSHOT_DUMP"] { try? ViewDump.dump().write(toFile: dump, atomically: true, encoding: .utf8) }
            exit(0)
        }
        #endif
    }

    #if DEBUG
    /// What the sign-in window's name step showed, for the report (WX_SIGN_IN_WITH_CODE).
    static var signInSteps: [[String: String]] = []

    /// WX_SIGN_IN_WITH_CODE=1: signs in through the sign-in window as a person would, pressing its
    /// buttons. The code is WX_SIGN_IN_CODE, or the one a development server fills in. At a new
    /// account's name step, WX_SIGN_IN_NAME_TYPE is typed, then WX_SIGN_IN_NAME_ANSWER (Continue,
    /// the default, or Skip) pressed; the step's picture goes next to the report.
    private static func signInThroughTheWindow(_ app: AppDelegate, email: String) {
        app.showSignIn()
        guard let controller = app.signInWindow else { return }
        Task {
            func waitFor(_ done: () -> Bool) async {
                for _ in 0..<80 { guard !done() else { break }; try? await Task.sleep(for: .milliseconds(125)) }
            }
            controller.email.stringValue = email
            controller.button.performClick(nil)
            await waitFor { if case .code = controller.step { true } else { false } }
            if let code = env["WX_SIGN_IN_CODE"] { controller.codeField.stringValue = code }
            controller.codeButton.performClick(nil)
            await waitFor { if case .name = controller.step { true } else { app.signInWindow == nil } }
            guard case .name = controller.step, let window = controller.window else { return }
            if let path = env["WX_SNAPSHOT"] { Snapshot.writeWindow(window, to: path.replacingOccurrences(of: ".png", with: "-name-step.png")) }
            let held = controller.nameField.stringValue
            if let typed = env["WX_SIGN_IN_NAME_TYPE"] { controller.nameField.stringValue = typed }
            let answer = env["WX_SIGN_IN_NAME_ANSWER"] ?? MacSignInText.nameButton
            signInSteps.append(["step": "name", "field": held, "pressed": answer])
            (answer == MacSignInText.skip ? controller.skipName : controller.nameButton).performClick(nil)
        }
    }
    #endif
}
