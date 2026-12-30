import AppKit
import AuthenticationServices
import Security
import WxCore

/// The signed-in account, saved next to this Mac's store in Application
/// Support (or `$WX_APP_HOME`, which checks use to stay out of real data), readable by this
/// user only (PrivateFile).
struct Account: Codable {
    var server: String
    var email: String
    var token: String
    var userID: String

    /// `$WX_APP_HOME`: in releases too, for bin/update-check. A unit test that sets none gets
    /// `unitTestDirectory`.
    static var customDirectory: URL? {
        ProcessInfo.processInfo.environment["WX_APP_HOME"].map { URL(fileURLWithPath: $0) } ?? unitTestDirectory
    }

    /// While the app hosts the unit tests (make mac-test): a temporary folder, so that no test can
    /// open the data of whoever runs it.
    private static let unitTestDirectory: URL? = Checks.hostingUnitTests
        ? FileManager.default.temporaryDirectory.appendingPathComponent("wx-unit-tests-\(UUID().uuidString)") : nil

    static var directory: URL {
        customDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Wxnderlist")
    }

    static var storePath: String { directory.appendingPathComponent("store.sqlite").path }
    static var file: URL { directory.appendingPathComponent("account.json") }
    /// This app's own (DeviceID), beside its data: an app with its own folder is a device of its
    /// own. Not the Keychain, which asks before another build of the app may read it.
    static var deviceIDFile: URL { directory.appendingPathComponent("device-id") }
    static var deviceID: String? { DeviceID.kept(in: deviceIDFile) }

    static func load() -> Account? {
        chmod(file.path, 0o600)  // written by a version that left it readable
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Account.self, from: data)
    }

    func save() throws {
        try FileManager.default.createDirectory(at: Account.directory, withIntermediateDirectories: true)
        try PrivateFile.write(JSONEncoder().encode(self), to: Account.file)
        if Account.customDirectory == nil { LastServer.save(server, in: .standard) }
    }

    /// Signing out forgets the account and this Mac's copy of the data.
    static func forget() { DeviceID.emptyFolder(keeping: deviceIDFile) }

    #if DEBUG
    /// Development sign-in without a code (tests and snapshots).
    static func signIn(server: String, email: String, name: String?) async throws -> Account {
        guard let url = URL(string: server) else { throw AppError("That server address doesn't look right.") }
        let session = try await DevAuth.signIn(baseURL: url, email: email, name: name?.isEmpty == true ? nil : name)
        let account = Account(server: server, email: email, token: session.token, userID: session.userID)
        try account.save()
        return account
    }
    #endif

    /// Try It Without an Account.
    static func tryIt(server: String) async throws -> Account {
        guard let url = URL(string: server) else { throw AppError("That server address doesn't look right.") }
        do {
            let (s, address) = try await EmailAuth.tryWithoutAccount(baseURL: url, device: Host.current().localizedName ?? "Mac", deviceID: deviceID)
            let account = Account(server: server, email: address, token: s.token, userID: s.userID)
            try account.save()
            return account
        } catch let error as ApiError {
            throw AppError(UserFacingError.words(for: error))
        }
    }

    /// Step one: email a code. Returns the code when the server is a development one.
    static func sendCode(server: String, email: String) async throws -> (devCode: String?, message: String?) {
        guard let url = URL(string: server) else { throw AppError("That server address doesn't look right.") }
        let started = try await EmailAuth.start(baseURL: url, email: email)
        return (started.devCode, started.message)
    }

    /// Step two: trade the code for this Mac's token. `askName`: a new account's guessed name,
    /// for the name step (nil for an existing account: never asked).
    static func verify(server: String, email: String, code: String) async throws -> (account: Account, askName: String?) {
        guard let url = URL(string: server) else { throw AppError("That server address doesn't look right.") }
        do {
            let device = Host.current().localizedName ?? "Mac"
            let signedIn = try await EmailAuth.verifyCode(baseURL: url, email: email, code: code, device: device, deviceID: deviceID)
            let account = Account(server: server, email: email, token: signedIn.session.token, userID: signedIn.session.userID)
            try account.save()
            return (account, signedIn.newAccount ? signedIn.suggestedName : nil)
        } catch let error as ApiError where error.status == 401 {
            throw AppError(error.body["error"]?.stringValue == "wrong_code" ? "That code isn't right." : "That code has expired. Send a new one.")
        }
    }
}

/// Files only this user may read (the account, with its token).
enum PrivateFile {
    /// Writes a new file with mode 0600, then puts it in place of the old one: nobody else can
    /// read it at any moment, and a crash leaves the old file whole.
    static func write(_ data: Data, to file: URL) throws {
        let new = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString)")
        let fd = open(new.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
            guard rename(new.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(new.path)
            throw error
        }
    }
}

struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// The Mac's sign-in words. Sentence case, as the Mac window has them; the shared ones
/// (SignInText, fixtures/sign_in_text.json) stay as they are for the web and the iPhone.
enum MacSignInText {
    /// In three even lines on the picture.
    static let tagline = String(localized: "To-do lists for you and the people\nyou share them with.\nFree and run by volunteers.")
    static let heading = String(localized: "Sign in")
    static let emailButton = String(localized: "Email me a code")
    static let newHere = String(localized: "New here? Signing in makes your account.")
    static let tryIt = String(localized: "Try it without an account")
    static let codeHeading = String(localized: "Check your email")
    static let codeButton = String(localized: "Sign in")
    /// A server that sends no email: the code comes from another device.
    static let continueButton = String(localized: "Continue")
    static let otherCodeHeading = String(localized: "Enter your code")
    static let otherCodeNote = String(localized: "It's on the device you're signed in on, in Settings ▸ Account ▸ Add a Device.")
    static let otherEmail = String(localized: "Use another email")
    static let or = String(localized: "or")
    static let nameHeading = String(localized: "What should we call you?")
    static let nameNote = String(localized: "People you share lists with see this name. You can change it in Settings.")
    static let nameButton = String(localized: "Continue")
    static let skip = String(localized: "Skip for now")
}

/// Sign-in: an emailed code, Apple, or trying it without an account; then a new account's
/// one question, its name. One window: the picture on the left (SignInArt), the form on the
/// right, drawn from `step` and what the chosen server offers (`render`).
final class SignInWindowController: NSWindowController, NSTextFieldDelegate, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding, ASWebAuthenticationPresentationContextProviding {
    /// Which form shows: the email (with Apple and the rest), the emailed code, or a new
    /// account's name.
    enum Step {
        case email
        /// The code was sent to `email`; `note` says so (or that a development server filled it in).
        case code(email: String, note: String)
        /// Signed in to a new account: what should we call you? Prefilled only with a plausible
        /// name (`guess`, SignInName.guess), else empty.
        case name(account: Account, guess: String)
    }
    var step: Step = .email { didSet { render() } }

    /// Which server this is for (WxCore's rule, as on the iPhone).
    var server = SignInWindowController.freshServer() { didSet { if server != oldValue { render() } } }
    static func freshServer() -> SignInServer {
        // With a data folder of its own (the checks), the app neither reads nor leaves a last server.
        var last = Account.customDirectory == nil ? LastServer.saved(in: .standard) : nil
        var preset: String?
        #if DEBUG
        last = last ?? Checks.env["WX_LAST_SERVER"]
        preset = Checks.env["WX_SERVER_URL"]
        #endif
        return SignInServer(preset: preset, development: isDevelopment, lastUsed: last)
    }
    /// The address field, its label, and the server used before.
    let serverField = NSTextField(string: "")
    private let serverLabel = NSTextField(labelWithString: String(localized: "Your server's address"))
    private let lastServer = QuietLink(title: "")
    private var serverRows: NSStackView!
    /// Development builds only, in the window's corner: this Mac, staging or ours.
    private let quickServers = NSPopUpButton()
    private let quick = ServerChoice.quick(development: SignInWindowController.isDevelopment)
    static var isDevelopment: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }
    let email = NSTextField(string: "")
    /// What went wrong (empty: hidden).
    let status = NSTextField(wrappingLabelWithString: "")
    var problem = "" { didSet { render() } }
    let newHere = NSTextField(wrappingLabelWithString: MacSignInText.newHere)
    /// Our Terms and Privacy Policy, as links (our servers only).
    let agree = NSTextField(wrappingLabelWithString: "")
    let button = FilledButton(title: MacSignInText.emailButton)
    /// "Use another server…", or the way back ("Use Wxnderlist").
    let moreServers = QuietLink(title: SignInText.otherServer)
    let codeField = NSTextField(string: "")
    let codeButton = FilledButton(title: MacSignInText.codeButton)
    let codeNote = NSTextField(wrappingLabelWithString: "")
    let otherEmail = QuietLink(title: MacSignInText.otherEmail)
    let nameField = NSTextField(string: "")
    let nameNote = NSTextField(wrappingLabelWithString: MacSignInText.nameNote)
    let nameButton = FilledButton(title: MacSignInText.nameButton)
    let skipName = QuietLink(title: MacSignInText.skip)
    /// "or", between a rule on each side, and the dot between the links at the bottom.
    let orLabel = NSTextField(labelWithString: MacSignInText.or)
    let orRules = [Hairline(), Hairline()]
    let dot = NSTextField(labelWithString: "•")
    /// Built-in Apple sign-in when this copy of the app may use it; otherwise shown when the server
    /// offers Apple's web sign-in. Black on light, white on dark (one shows, by the appearance).
    let appleButton = ASAuthorizationAppleIDButton(type: .signIn, style: .black)
    let appleButtonDark = ASAuthorizationAppleIDButton(type: .signIn, style: .white)
    /// What the chosen server offers (asked when the choice changes).
    /// Which ways of signing in show, for the server (WxCore's rule).
    var offer: SignInOffer { server.offer(builtInApple: Self.canSignInWithApple) }
    /// Waits for typing to stop before asking a server what it offers.
    private var asking: Task<Void, Never>?
    private var offersApple: Bool { offer.apple }
    private var offersTryIt: Bool { offer.tryIt }
    let noEmail = NSTextField(wrappingLabelWithString: SignInText.noEmail + "\n\n" + SignInText.orCode)
    private var codeHeading: NSTextField!
    /// The sheet for Apple's web sign-in, kept while it's open.
    private var webSession: ASWebAuthenticationSession?
    /// Shown when the chosen server offers it.
    let tryButton = QuietLink(title: MacSignInText.tryIt)
    private let art = SignInArt()
    private let root = SignInRootView()
    private var emailForm: NSStackView!
    private var codeForm: NSStackView!
    private var nameForm: NSStackView!
    private var orRow: NSStackView!
    private var headings: [NSTextField] = []
    private var quiet: [NSTextField] = []
    /// Signed in: the account, whether it's new, and the name to give it (nil: keep the server's).
    var onSignIn: ((Account, _ newAccount: Bool, _ name: String?) -> Void)?

    static let size = NSSize(width: 760, height: 480)
    static let formWidth: CGFloat = 300

    convenience init() {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = String(localized: "Sign in to Wxnderlist")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        self.init(window: window)

        email.placeholderString = String(localized: "Email")
        serverField.placeholderString = SignInText.serverExample
        serverField.delegate = self
        serverField.setAccessibilityLabel(serverLabel.stringValue)
        codeField.placeholderString = String(localized: "6-digit code")
        nameField.placeholderString = String(localized: "Your name")
        for field in [email, codeField, serverField, nameField] {
            field.controlSize = .large
            field.font = .systemFont(ofSize: 14)
            field.bezelStyle = .roundedBezel
            field.widthAnchor.constraint(equalToConstant: Self.formWidth).isActive = true
        }
        serverField.stringValue = server.typed
        quickServers.addItems(withTitles: quick.map(\.title))
        quickServers.controlSize = .small
        quickServers.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        quickServers.target = self
        quickServers.action = #selector(pickQuickServer)

        button.target = self
        button.action = #selector(sendCode)
        button.keyEquivalent = "\r"
        codeButton.target = self
        codeButton.action = #selector(verifyCode)
        codeButton.keyEquivalent = "\r"
        nameButton.target = self
        nameButton.action = #selector(saveName)
        nameButton.keyEquivalent = "\r"
        for b in [button, codeButton, nameButton] { b.widthAnchor.constraint(equalToConstant: Self.formWidth).isActive = true }
        for apple in [appleButton, appleButtonDark] {
            apple.target = self
            apple.action = #selector(signInWithApple)
            apple.cornerRadius = FilledButton.radius
            apple.widthAnchor.constraint(equalToConstant: Self.formWidth).isActive = true
            apple.heightAnchor.constraint(equalToConstant: FilledButton.height).isActive = true
        }
        agree.allowsEditingTextAttributes = true
        agree.isSelectable = true
        for label in [status, newHere, agree, noEmail, codeNote, nameNote] {
            label.font = .systemFont(ofSize: 12)
            label.preferredMaxLayoutWidth = Self.formWidth
        }
        status.isHidden = true

        for link in [tryButton, moreServers, lastServer, otherEmail, skipName] {
            link.target = self
        }
        skipName.action = #selector(skipNaming)
        tryButton.action = #selector(tryIt)
        tryButton.toolTip = String(localized: "Add your email later to share lists and use other devices. Until then, signing out deletes what's in it.")
        moreServers.action = #selector(switchServerKind)
        lastServer.action = #selector(useLastServer)
        otherEmail.action = #selector(useOtherEmail)
        serverLabel.font = .systemFont(ofSize: 12)
        orLabel.font = .systemFont(ofSize: 12)
        dot.font = .systemFont(ofSize: 12)
        orRow = NSStackView(views: [orRules[0], orLabel, orRules[1]])
        orRow.orientation = .horizontal
        orRow.spacing = 10
        orRow.widthAnchor.constraint(equalToConstant: Self.formWidth).isActive = true
        orRules[0].widthAnchor.constraint(equalTo: orRules[1].widthAnchor).isActive = true

        let heading = Self.heading(MacSignInText.heading)
        codeHeading = Self.heading(MacSignInText.codeHeading)
        let nameHeading = Self.heading(MacSignInText.nameHeading)
        headings = [heading, codeHeading, nameHeading]
        quiet = [newHere, noEmail, codeNote, serverLabel, nameNote]

        serverRows = Self.column([serverLabel, serverField, lastServer], spacing: 6)
        // An even rhythm: 12 between the field and the buttons and around "or", 18 after the heading
        // and before the small print.
        emailForm = Self.column([heading, noEmail, serverRows, email, button, orRow, appleButton, appleButtonDark, newHere, agree], spacing: 12)
        emailForm.setCustomSpacing(18, after: heading)
        emailForm.setCustomSpacing(18, after: noEmail)
        emailForm.setCustomSpacing(16, after: appleButton)
        emailForm.setCustomSpacing(16, after: appleButtonDark)
        codeForm = Self.column([codeHeading, codeNote, codeField, codeButton, otherEmail], spacing: 12)
        codeForm.setCustomSpacing(18, after: codeNote)
        codeForm.setCustomSpacing(16, after: codeButton)
        nameForm = Self.column([nameHeading, nameNote, nameField, nameButton, skipName], spacing: 12)
        nameForm.setCustomSpacing(18, after: nameNote)
        nameForm.setCustomSpacing(16, after: nameButton)
        let form = Self.column([emailForm, codeForm, nameForm, status], spacing: 12)
        let footer = NSStackView(views: [tryButton, dot, moreServers])
        footer.orientation = .horizontal
        footer.spacing = 8
        footer.detachesHiddenViews = true

        for view in [art, form, footer, quickServers] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        let half = Self.size.width / 2
        let space = NSLayoutGuide()
        root.addLayoutGuide(space)
        NSLayoutConstraint.activate([
            art.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            art.topAnchor.constraint(equalTo: root.topAnchor),
            art.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            art.widthAnchor.constraint(equalToConstant: half),
            form.centerXAnchor.constraint(equalTo: root.leadingAnchor, constant: half * 1.5),
            footer.centerXAnchor.constraint(equalTo: form.centerXAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24),
            // Only its own half, whatever the server offers.
            footer.leadingAnchor.constraint(greaterThanOrEqualTo: art.trailingAnchor, constant: 16),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),
            quickServers.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            quickServers.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            // The form in the middle of the space above the links.
            space.topAnchor.constraint(equalTo: root.topAnchor),
            space.bottomAnchor.constraint(equalTo: footer.topAnchor),
            form.centerYAnchor.constraint(equalTo: space.centerYAnchor),
        ])
        root.onAppearanceChange = { [weak self] in self?.render() }
        window.contentView = root
        window.setContentSize(Self.size)
        render()
        askServer()
        window.initialFirstResponder = server.showsField && server.typed.isEmpty ? serverField : email
        window.center()
    }

    /// The shared words, small, with their two links underlined in the same ink.
    static func agreement(_ ink: NSColor) -> NSAttributedString {
        let words = SignInText.agreement, text = NSMutableAttributedString(string: "")
        for run in words.runs {
            var look: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: ink]
            if let link = run.link { look[.link] = link; look[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            text.append(NSAttributedString(string: String(words[run.range].characters), attributes: look))
        }
        return text
    }

    static func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 22, weight: .bold)
        return label
    }

    static func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.detachesHiddenViews = true
        return stack
    }

    /// Whether the window draws dark (the app's appearance, or the Mac's).
    var dark: Bool { (window?.effectiveAppearance ?? NSApp.effectiveAppearance).bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    /// Everything the form shows, from `step`, the server choice and what it offers, and the
    /// appearance (Classic's light or dark set: nobody's signed in, so no theme is chosen yet).
    func render() {
        guard emailForm != nil else { return }
        let palette = Palette(.default, systemDark: dark)
        art.palette = palette
        let ink = SignInInk(palette)
        window?.backgroundColor = ink.form
        root.ground = ink.form
        for label in headings { label.textColor = palette.fgPrimary }
        for label in quiet { label.textColor = ink.secondary }
        orLabel.textColor = ink.tertiary
        dot.textColor = ink.tertiary
        for rule in orRules { rule.color = palette.borderBase }
        status.textColor = palette.fgDanger
        for link in [tryButton, moreServers, lastServer, otherEmail, skipName] { link.ink = ink.secondary }
        for b in [button, codeButton, nameButton] { b.fill = palette.solidBase; b.pressedFill = palette.solidHover; b.ink = palette.onSolid }

        var onCode = false, onName = false
        switch step {
        case .email: break
        case .code(_, let note): onCode = true; codeNote.stringValue = note
        case .name: onName = true
        }
        let onEmail = !onCode && !onName
        emailForm.isHidden = !onEmail
        codeForm.isHidden = !onCode
        nameForm.isHidden = !onName
        orRow.isHidden = !offersApple
        let offer = offer
        noEmail.isHidden = offer.emailCodes
        newHere.stringValue = offer.newAccounts ? MacSignInText.newHere : SignInText.askToBeAdded
        newHere.isHidden = offer.newAccounts && !offer.emailCodes
        agree.isHidden = !server.asksToAgree
        agree.attributedStringValue = Self.agreement(ink.secondary)
        button.title = offer.emailCodes ? MacSignInText.emailButton : MacSignInText.continueButton
        codeHeading.stringValue = offer.emailCodes ? MacSignInText.codeHeading : MacSignInText.otherCodeHeading
        status.stringValue = problem
        status.isHidden = problem.isEmpty
        appleButton.isHidden = !offersApple || dark
        appleButtonDark.isHidden = !offersApple || !dark

        serverRows.isHidden = !server.showsField
        // Not while it's typed in: the field has it already.
        if serverField.stringValue != server.typed { serverField.stringValue = server.typed }
        lastServer.title = server.offersLastUsed ?? ""
        lastServer.isHidden = server.offersLastUsed == nil
        moreServers.title = server.link
        moreServers.toolTip = server.showsField ? nil : String(localized: "Sign in to a server you or your friends run yourselves.")
        moreServers.isHidden = !onEmail
        tryButton.isHidden = !onEmail || !offersTryIt
        dot.isHidden = tryButton.isHidden || moreServers.isHidden
        quickServers.isHidden = quick.isEmpty || !onEmail || server.showsField
        quickServers.selectItem(at: quick.firstIndex(of: server.home) ?? 0)
    }

    /// Whether this copy of the app may use Sign in with Apple. The download from our website may not
    /// (Apple allows it only in App Store apps), so there it signs in with email or tries it without an account.
    static var canSignInWithApple: Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "com.apple.developer.applesignin" as CFString, nil) != nil
    }

    /// "Use another server…": the address field shows, ready to type in. "Use Wxnderlist": it goes.
    @objc func switchServerKind() {
        problem = ""
        if server.showsField { server.useOurs() } else { server.useAnother() }
        window?.makeFirstResponder(server.showsField ? serverField : email)
        askServer()
    }

    /// Settings ▸ Sign In to Another Server… opens the window with the field showing.
    func askForServer() { if !server.showsField { switchServerKind() } }

    @objc func useLastServer() {
        server.type(lastServer.title)
        window?.makeFirstResponder(email)
        askServer()
    }

    @objc func pickQuickServer() {
        guard let choice = quick[safe: quickServers.indexOfSelectedItem] else { return }
        server.home = choice
        askServer()
    }

    func controlTextDidChange(_ note: Notification) {
        guard note.object as? NSTextField === serverField else { return }
        // First: a redraw puts the field back to what's stored.
        server.type(serverField.stringValue)
        problem = ""
        askServer(after: .milliseconds(400))
    }

    /// Asks the server what it offers (Apple, emailed codes, trying it without an account).
    private func askServer(after wait: Duration = .zero) {
        asking?.cancel()
        let (key, addresses) = (server.key, server.toAsk)
        guard !addresses.isEmpty else { return }
        asking = Task {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let found = await EmailAuth.find(addresses) else { return }
            server.answered(found.server, found.options, for: key)
        }
    }

    /// The server to sign in to, or nil after saying what's missing or that nothing answered.
    func address() async -> String? {
        problem = ""
        switch server.address {
        case .known(let address): return address
        case .missing(let why):
            problem = why
            window?.makeFirstResponder(serverField)
            return nil
        case .find(let addresses):
            let key = server.key
            guard let found = await EmailAuth.find(addresses) else {
                problem = server.nothingAnswered
                return nil
            }
            let emailed = offer.emailCodes
            server.answered(found.server, found.options, for: key)
            // It wants the code from another device after all: the window says so now.
            return key == server.key && offer.emailCodes == emailed ? found.server : nil
        }
    }

    /// Signed in: a new account is asked its name here first (`askName`: the prefill), else done.
    func signedIn(_ account: Account, askName: String?) {
        guard let guess = askName else { return onSignIn?(account, false, nil) ?? () }
        nameField.stringValue = guess
        step = .name(account: account, guess: guess)
        window?.makeFirstResponder(nameField)
    }

    /// The name step's Continue: saves a change (SignInName.toSave), as the usual rename does.
    @objc func saveName() {
        guard case .name(let account, let guess) = step else { return }
        onSignIn?(account, true, SignInName.toSave(typed: nameField.stringValue, guess: guess))
    }

    /// The name step's Skip: keeps the name the server gave it.
    @objc func skipNaming() {
        guard case .name(let account, _) = step else { return }
        onSignIn?(account, true, nil)
    }

    /// Back from the code to the email.
    @objc func useOtherEmail() {
        problem = ""
        step = .email
        window?.makeFirstResponder(email)
    }

    @objc func tryIt() {
        tryButton.isEnabled = false
        Task {
            defer { tryButton.isEnabled = true }
            guard let address = await address() else { return }
            do { onSignIn?(try await Account.tryIt(server: address), false, nil) } catch { problem = error.localizedDescription }
        }
    }

    /// What the last click on Apple's button asked for.
    private var appleAsk: AppleAsk?

    @objc func signInWithApple() {
        guard Self.canSignInWithApple else { return signInWithAppleOnTheWeb() }
        let request = ASAuthorizationAppleIDProvider().createRequest()
        let ask = AppleAsk(server: server.appleServer)
        appleAsk = ask
        request.requestedScopes = [.fullName, .email]
        request.nonce = ask.nonce
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        controller.performRequests()
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { window ?? NSWindow() }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window ?? NSWindow() }

    /// The download from our website: Apple's sign-in page in a sheet. The server ends it at
    /// wxnderlist://apple-sign-in?code=…, and the code plus our secret verifier get the token.
    func signInWithAppleOnTheWeb() {
        Task {
            if let server = await address(), let url = URL(string: server) { openAppleSheet(server, url) }
        }
    }

    private func openAppleSheet(_ server: String, _ url: URL) {
        let (start, verifier) = EmailAuth.startAppleWeb(baseURL: url, device: Host.current().localizedName ?? "Mac")
        let session = ASWebAuthenticationSession(url: start, callback: .customScheme("wxnderlist"),
                                                 completionHandler: Self.onMain { [weak self] callback, problem in
            self?.finishAppleOnTheWeb(server: server, callback: callback, problem: problem, verifier: verifier)
        })
        session.presentationContextProvider = self
        webSession = session
        session.start()
    }

    /// What went wrong in Apple's sheet: nil when it ended at our address; cancelled shows nothing.
    enum WebSignInProblem: Sendable, Equatable { case cancelled, failed(String) }

    /// Apple calls the session's handler on its own queue. A closure written in this (main-actor)
    /// class is the main actor's, and Swift stops the app when it runs anywhere else. Made here, outside the main actor, it reads the error
    /// there and hands plain values to the main actor.
    nonisolated static func onMain(_ finish: @escaping @MainActor @Sendable (URL?, WebSignInProblem?) -> Void)
        -> ASWebAuthenticationSession.CompletionHandler {
        { callback, error in
            let problem: WebSignInProblem? = error.map {
                ($0 as? ASWebAuthenticationSessionError)?.code == .canceledLogin ? .cancelled : .failed($0.localizedDescription)
            }
            Task { @MainActor in finish(callback, problem) }
        }
    }

    private func finishAppleOnTheWeb(server: String, callback: URL?, problem: WebSignInProblem?, verifier: String) {
        webSession = nil
        switch problem {
        case .cancelled?: return
        case .failed(let message)?: self.problem = message; return
        case nil: break
        }
        let items = callback.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }
        guard let code = value("code"), let url = URL(string: server) else {
            switch value("error") {
            case "cancelled": break
            case "no_email": self.problem = String(localized: "Apple didn't share an email for this account. Sign in with your email once to link it.")
            default: self.problem = String(localized: "Sign in with Apple didn't work. Try again.")
            }
            return
        }
        Task {
            do {
                let signedIn = try await EmailAuth.finishAppleWebSignIn(baseURL: url, code: code, verifier: verifier, deviceID: Account.deviceID)
                let account = Account(server: server, email: signedIn.email ?? "", token: signedIn.session.token, userID: signedIn.session.userID)
                try account.save()
                self.signedIn(account, askName: signedIn.newAccount ? signedIn.suggestedName : nil)
            } catch let error as ApiError {
                self.problem = error.body["message"]?.stringValue ?? String(localized: "Sign in with Apple didn't work. Try again.")
            } catch {
                self.problem = error.localizedDescription
            }
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let data = credential.identityToken, let token = String(data: data, encoding: .utf8) else {
            problem = "Apple didn't send a sign-in token."
            return
        }
        let fullName = [credential.fullName?.givenName, credential.fullName?.familyName].compactMap { $0 }.joined(separator: " ")
        Task {
            guard let server = await address() else { return }
            do {
                guard let url = URL(string: server) else { throw AppError("That server address doesn't look right.") }
                let signedIn = try await EmailAuth.appleSignIn(baseURL: url, identityToken: token, secret: appleAsk?.secret ?? "",
                                                                code: credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }, name: fullName, device: "Mac", deviceID: Account.deviceID)
                let account = Account(server: server, email: signedIn.email ?? "", token: signedIn.session.token, userID: signedIn.session.userID)
                try account.save()
                self.signedIn(account, askName: signedIn.newAccount ? signedIn.suggestedName : nil)
            } catch let error as ApiError {
                problem = error.body["message"]?.stringValue ?? "Sign in with Apple didn't work."
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        if (error as? ASAuthorizationError)?.code != .canceled { problem = error.localizedDescription }
    }

    /// The email step: send a code, then the code step shows.
    @objc func sendCode() {
        button.isEnabled = false
        let typed = email.stringValue
        Task {
            defer { button.isEnabled = true }
            guard let server = await address() else { return }
            guard offer.emailCodes else {
                // Nothing to send: the code is on another device.
                guard !typed.isEmpty else { return }
                codeField.stringValue = ""
                step = .code(email: typed, note: MacSignInText.otherCodeNote)
                window?.makeFirstResponder(codeField)
                return
            }
            do {
                let (devCode, noEmail) = try await Account.sendCode(server: server, email: typed)
                codeField.stringValue = devCode ?? ""
                step = .code(email: typed, note: noEmail ?? (devCode == nil
                    ? String(localized: "We emailed a code to \(typed).")
                    : String(localized: "Development server: the code is filled in.")))
                window?.makeFirstResponder(codeField)
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    /// The code step: trade the code for this Mac's token.
    @objc func verifyCode() {
        guard case .code(let address, _) = step else { return }
        codeButton.isEnabled = false
        let code = codeField.stringValue
        Task {
            defer { codeButton.isEnabled = true }
            guard let server = await self.address() else { return }
            do {
                let (account, askName) = try await Account.verify(server: server, email: address, code: code)
                signedIn(account, askName: askName)
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
