import AuthenticationServices
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import WxCore

// MARK: - Root and sign-in

struct RootView: View {
    var app: AppState { .instance }
    @Environment(\.scenePhase) var scenePhase

    var body: some View {
        Group {
            if let session = app.session {
                HomeView().modifier(SearchPrompts()).environment(session)
                    // Another account (a sign-in link switched to it) is another home screen.
                    .id(ObjectIdentifier(session))
                    .modifier(Themed(swatch: session.swatch))                    .task {
                        // Opened after iOS launched the app in the background for a refresh.
                        if UIApplication.shared.applicationState != .background { session.cameToForeground() }
                        session.applyWidgetActions()
                        await session.importShared()
                        await Automation.runAtLaunch(session)
                    }
                    .onChange(of: scenePhase) { _, phase in
                        // Presence: idle while the app isn't in front (others see a yellow dot).
                        let presence = session.presence
                        Task { await presence?.setIdle(phase != .active) }
                        if phase == .active {
                            // A fresh socket and a sync at once (BackgroundSync).
                            session.cameToForeground()
                            session.applyWidgetActions()
                            Task { await session.importShared() }
                        }
                        // One sync on the way out, then the socket closes; the next background refresh is asked for.
                        if phase == .background { session.wentToBackground() }
                    }
                    // A Spotlight result or a widget row opens the to-do.
                    .onContinueUserActivity(SpotlightIndex.activityType) { activity in
                        if let id = SpotlightIndex.taskID(from: activity) { session.open(taskID: id) }
                    }
                    .background { ToastHost(session: session) }
                    #if DEBUG
                    // Checks (WX_NO_ANIMATIONS): SwiftUI's animations off too (Automation turns off UIKit's),
                    // so what's drawn once automation says so is the screen, not a frame of a movement.
                    .transaction { if Automation.noAnimations { $0.disablesAnimations = true; $0.animation = nil } }
                    // For touch tests: launch-time automation is done (Session.automationDone).
                    .overlay(alignment: .topLeading) {
                        if session.automationDone {
                            Color.clear.frame(width: 1, height: 1)
                                .accessibilityElement()
                                .accessibilityIdentifier("automation-done")
                                .allowsHitTesting(false)
                        } else if !session.automationStep.isEmpty {
                            Color.clear.frame(width: 1, height: 1)
                                .accessibilityElement()
                                .accessibilityIdentifier("automation-step")
                                .accessibilityValue(session.automationStep)
                                .allowsHitTesting(false)
                        }
                    }
                    // For touch tests: how many times the keyboard went away (a drop and return is too quick to see).
                    .overlay(alignment: .topTrailing) { KeyboardHides() }
                    .overlay(alignment: .leading) { Draws() }
                    .overlay(alignment: .trailing) { AddBarPlace.Reader() }
                    #endif
                    // Deleting the account (Settings) ends with signing out here.
                    .onChange(of: session.accountDeleted) { _, gone in if gone { Task { await app.signOut() } } }
                    // A new account: what should we call you? Asked once; an existing account never sees it.
                    .sheet(isPresented: Binding(get: { session.askName != nil }, set: { if !$0 { session.askName = nil } })) {
                        NameStepView().environment(session)
                    }
                    // A row's Due Date…: here and not on the row, which can leave the list as the date changes.
                    .sheet(isPresented: Binding(get: { session.duePlanFor.flatMap(session.task) != nil }, set: { if !$0 { session.duePlanFor = nil } })) {
                        if let id = session.duePlanFor { DuePlanView(taskID: id).environment(session) }
                    }
                    // Report or Block (an invitation, a person, someone else's comment).
                    .reportSheet(session, host: .root)
                    .modifier(RestoredServerPrompt(session: session))
            } else {
                SignInView()
            }
        }
        // Signed out too: a sign-in link.
        .onOpenURL { app.open(url: $0) }
        .task {
            await Automation.signInIfRequested(app)
            #if DEBUG
            Automation.Channel.start(app)
            #endif
        }
    }
}

/// A new account's one question after signing in, prefilled only with a plausible name
/// (SignInName.guess), else empty with a placeholder. Continue saves a change (the usual rename); Skip keeps the guess.
struct NameStepView: View {
    @CurrentSession var session
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Your name", text: $name)
                        .textContentType(.name)
                        .submitLabel(.continue)
                        .focused($focused)
                        .onSubmit(save)
                        .accessibilityIdentifier("name-step-field")
                } header: {
                    Text("What should we call you?")
                } footer: {
                    Text("People you share lists with see this name. You can change it in Settings.")
                }
            }
            .navigationTitle("Welcome")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Skip") { session.askName = nil } }
                ToolbarItem(placement: .confirmationAction) { Button("Continue", action: save).accessibilityIdentifier("name-step-continue") }
            }
        }
        .presentationDetents([.medium])
        // Starts from the guess, as signing in left it.
        .onAppear { name = session.askName ?? ""; focused = true }
    }

    func save() { Self.finish(session, typed: name) }

    /// Continue: saves a changed name (the usual rename), and the step is done.
    static func finish(_ session: Session, typed: String) {
        if let new = SignInName.toSave(typed: typed, guess: session.askName) {
            session.perform({ try await $0.renameNewAccount(to: new) })
        }
        session.askName = nil
    }
}

struct SignInView: View {
    var app: AppState { .instance }
    @State private var email = ""
    @State private var code = ""
    /// Debug builds offer staging; "This Mac" only in the simulator (on a phone, localhost is the phone).
    static var isDevelopment: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }
    static var thisMacReachable: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }
    /// Typing in the server's address, the email or the code.
    enum Field { case server, email, code }
    @FocusState private var focused: Field?
    /// What's missing or wrong about the server, under its field.
    @State private var serverProblem: String?
    @State private var codeSent = false
    @State private var busy = false
    /// Which ways of signing in show, for the server (WxCore's rule).
    var offer: SignInOffer { app.signInServer.offer(builtInApple: true) }
    /// Without emailed codes, the code (from another device) is asked for with the email.
    var asksCode: Bool { codeSent || !offer.emailCodes }
    @State private var message: String?
    /// What happened with Sign in with Apple, under its button (every outcome says something).
    @State private var appleMessage: String?
    /// What the last tap on Apple's button asked for.
    @State private var appleAsk: AppleAsk?

    var body: some View {
        let server = app.signInServer
        NavigationStack {
            Form {
                if server.showsField {
                    Section {
                        TextField(SignInText.serverExample, text: Binding(get: { app.signInServer.typed }, set: { typed in
                            guard typed != app.signInServer.typed else { return }
                            app.signInServer.type(typed)
                            serverProblem = nil
                            // A code is from the server it was asked of.
                            if codeSent { codeSent = false; code = ""; message = nil }
                        }))
                        .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focused, equals: .server)
                        .onSubmit { focused = .email }
                        .accessibilityIdentifier("server-address")
                        if let last = server.offersLastUsed {
                            Button(last) { app.signInServer.type(last); focused = .email }
                                .accessibilityIdentifier("last-server")
                        }
                    } header: {
                        Text("Your server's address")
                    } footer: {
                        if let serverProblem { Text(serverProblem).foregroundStyle(.red).accessibilityIdentifier("server-problem") }
                    }
                }
                Section {
                    TextField("Email", text: $email)
                        .focused($focused, equals: .email)
                        .textContentType(.emailAddress)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        #endif
                    if asksCode {
                        TextField(offer.emailCodes ? "Code from the email" : "Code from another device", text: $code)
                            .focused($focused, equals: .code)
                            .textContentType(.oneTimeCode)
                    }
                } header: {
                    // The same words on every client's sign-in (SignInText).
                    VStack(alignment: .leading, spacing: 8) {
                        if !server.showsField { Text(SignInText.tagline) }
                        if !offer.emailCodes {
                            Text(SignInText.noEmail).accessibilityIdentifier("no-email")
                            Text(SignInText.orCode)
                        }
                    }
                    .textCase(nil).font(.subheadline).padding(.bottom, 6)
                } footer: {
                    if let message { Text(message) } else if !offer.newAccounts { Text(SignInText.askToBeAdded) } else if offer.emailCodes { Text(SignInText.newHere) }
                }
                Section {
                    // A filled button, as tall as Sign in with Apple's: disabled, it's a grey button
                    // (a plain row reads as an empty field with a placeholder).
                    Button { Task { await submit() } } label: {
                        Text(asksCode ? SignInText.codeButton : SignInText.emailButton).font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 10))
                    .disabled(busy || email.isEmpty || (asksCode && code.isEmpty))
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                if offer.apple {
                Section {
                    SignInWithAppleButton(.signIn) { request in
                        let ask = AppleAsk(server: app.signInServer.appleServer)
                        appleAsk = ask
                        request.requestedScopes = [.fullName, .email]
                        request.nonce = ask.nonce
                    } onCompletion: { result in
                        Task { await apple(result) }
                    }
                    .frame(height: 44)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                } footer: {
                    if let appleMessage { Text(appleMessage).accessibilityIdentifier("apple-message") }
                }
                }
                if offer.tryIt {
                    Section {
                        Button("Try It Without an Account") { Task { await tryIt() } }.disabled(busy)
                    } footer: {
                        Text("Add your email later to share lists and use other devices. Until then, deleting the app deletes what's in it.")
                    }
                }
                if server.asksToAgree {
                    Section {
                        Text(SignInText.agreement).font(.footnote).foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                            .accessibilityIdentifier("agree")
                    }
                }
                Section {
                    Button(server.link) {
                        if app.signInServer.showsField { app.signInServer.useOurs() } else { app.signInServer.useAnother() }
                        serverProblem = nil
                        if codeSent { codeSent = false; code = ""; message = nil }
                    }
                    .font(.footnote)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier(server.showsField ? "use-ours" : "use-another-server")
                }
                #if DEBUG
                // Only in development builds: a quick way to this Mac and staging.
                if !server.showsField {
                    Section("Development build") {
                        Picker("Server", selection: Binding(get: { app.signInServer.home }, set: { app.signInServer.home = $0 })) {
                            ForEach(ServerChoice.quick(development: true, thisMac: Self.thisMacReachable), id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                }
                #endif
            }
            .navigationTitle("Wxnderlist")
            // What the server offers, asked once typing stops for a moment.
            .task(id: server.key) {
                let key = server.key, asked = server.toAsk
                guard !asked.isEmpty else { return }
                if server.showsField { try? await Task.sleep(for: .milliseconds(400)) }
                guard !Task.isCancelled, let found = await EmailAuth.find(asked) else { return }
                app.signInServer.answered(found.server, found.options, for: key)
            }
            // The field is there to type in: also when Settings opened this screen with it.
            .onChange(of: server.showsField, initial: true) { _, shows in if shows, app.signInServer.typed.isEmpty { focused = .server } }
        }
    }

    /// The server to sign in to, or nil after saying what's missing or that nothing answered.
    func address() async -> URL? {
        serverProblem = nil
        switch app.signInServer.address {
        case .known(let server): return URL(string: server)
        case .missing(let why):
            serverProblem = why
            focused = .server
            return nil
        case .find(let addresses):
            let key = app.signInServer.key
            guard let found = await EmailAuth.find(addresses) else {
                serverProblem = app.signInServer.nothingAnswered
                return nil
            }
            let emailed = offer.emailCodes
            app.signInServer.answered(found.server, found.options, for: key)
            // It wants the code from another device after all: the screen asks for it now.
            return key == app.signInServer.key && offer.emailCodes == emailed ? URL(string: found.server) : nil
        }
    }

    func tryIt() async {
        busy = true
        defer { busy = false }
        guard let url = await address() else { return }
        let server = url.absoluteString
        do {
            let (s, address) = try await EmailAuth.tryWithoutAccount(baseURL: url, device: ThisDevice.name, deviceID: ThisDevice.id)
            try app.signedIn(Account(server: server, email: address, token: s.token, userID: s.userID))
        } catch let error as ApiError {
            message = UserFacingError.words(for: error)
        } catch {
            message = "Couldn't reach \(url.host() ?? server): \(error.localizedDescription)"
        }
    }

    func apple(_ result: Result<ASAuthorization, Error>) async {
        guard let url = await address() else { return }
        let server = url.absoluteString
        switch result {
        case .success(let auth):
            guard let credential = auth.credential as? ASAuthorizationAppleIDCredential,
                  let data = credential.identityToken, let token = String(data: data, encoding: .utf8) else {
                return appleMessage = "Apple didn't send a sign-in token."
            }
            let fullName = [credential.fullName?.givenName, credential.fullName?.familyName].compactMap { $0 }.joined(separator: " ")
            busy = true
            appleMessage = "Signing in to \(url.host() ?? server)…"
            defer { busy = false }
            let signedIn: SignedIn
            do {
                signedIn = try await EmailAuth.appleSignIn(baseURL: url, identityToken: token, secret: appleAsk?.secret ?? "",
                                                          code: credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }, name: fullName, device: ThisDevice.name, deviceID: ThisDevice.id)
            } catch let error as ApiError {
                return appleMessage = error.message ?? "Sign in with Apple didn't work. \(UserFacingError.words(for: error))"
            } catch {
                return appleMessage = "Couldn't reach \(url.host() ?? server): \(error.localizedDescription)"
            }
            do {
                let session = signedIn.session
                try app.signedIn(Account(server: server, email: signedIn.email ?? "", token: session.token, userID: session.userID),
                                 askName: signedIn.newAccount ? signedIn.suggestedName : nil)
                appleMessage = nil
            } catch {
                appleMessage = "Signed in, but this iPhone couldn't keep the account: \(error.localizedDescription)"
            }
        case .failure(let error):
            // Apple answers "cancelled" for more than a tap on Cancel, so say it rather than nothing.
            appleMessage = appleSignInProblem(error) ?? "Sign in with Apple was cancelled (ASAuthorizationError 1001)."
        }
    }

    func submit() async {
        busy = true
        defer { busy = false }
        guard let url = await address() else { return }
        let server = url.absoluteString
        do {
            if !asksCode {
                let started = try await EmailAuth.start(baseURL: url, email: email)
                codeSent = true
                code = started.devCode ?? ""
                message = started.message ?? (started.devCode == nil ? "We emailed you a code." : "Development server: the code is filled in.")
            } else {
                let signedIn = try await EmailAuth.verifyCode(baseURL: url, email: email, code: code, device: ThisDevice.name, deviceID: ThisDevice.id)
                try app.signedIn(Account(server: server, email: email, token: signedIn.session.token, userID: signedIn.session.userID),
                                 askName: signedIn.newAccount ? signedIn.suggestedName : nil)
            }
        } catch let error as ApiError where error.status == 401 {
            message = error.body["error"]?.stringValue == "wrong_code" ? "That code isn't right." : "That code expired. Ask for a new one."
        } catch let error as ApiError {
            message = UserFacingError.words(for: error)
        } catch {
            // Say why: "couldn't reach" hides the difference between no route, a refused connection and a blocked one.
            message = "Couldn't reach \(url.host() ?? server): \(error.localizedDescription)"
        }
    }
}

// MARK: - Home: lists and smart lists

enum Destination: Hashable {
    case list(String)
    case smart(Store.SmartList)
    /// A saved search, by its id.
    case saved(String)
    /// A search that isn't kept (Session.queryEdit has what it looks for).
    case search
    case task(String)
    /// A list's chat, by the list's id (after its `.list`).
    case chat(String)
    /// A shared folder you're invited to (its folder membership): Accept or Decline.
    case folderInvitation(String)
    /// The open list on an iPhone, whichever it is (DeckView): the stack doesn't see one make way for another.
    case deck

    var isChat: Bool { if case .chat = self { true } else { false } }

    /// What's opened beside a list where there's room (SideBySide).
    var isBeside: Bool {
        switch self {
        case .task: true
        case .chat, .list, .smart, .saved, .search, .folderInvitation, .deck: false
        }
    }
}

struct HomeView: View {
    @CurrentSession var session
    /// The home screen's big title has scrolled away (the bar shows the name then).
    var homeTitle: String { ((try? session.store.fetch(UserRecord.self, id: session.me)) ?? nil)?.name ?? "Lists" }
    @State private var renaming: (kind: String, id: String, title: String)?
    /// New List in Folder: which folder ("private" or "shared", its id, its sidebar item's id).
    @State private var newListIn: (kind: String, id: String, item: String)?
    @State private var newListName = ""
    /// A delete or leave waiting for its confirmation (the same words as the Mac's).
    @State private var confirming: Confirmation?
    struct Confirmation {
        let title: String
        let message: String
        let button: String
        let action: () -> Void
    }
    @State private var newName = ""
    /// Whether an iPad shows its lists beside the list.
    @State private var listsShown = NavigationSplitViewVisibility.automatic
    /// Something is being written in an iPad's open to-do.
    @State private var cardWriting = false
    /// Open folders: the session's (saved for the next launch). Not @AppStorage: a stored
    /// value's change reaches the view outside the toggle's animation, so the folder's lists
    /// would pop in instead of sliding.
    var openFolders: Set<String> { session.openFolders }
    /// A list moving into or out of a shared folder, waiting for you to confirm.
    @State private var sharedMove: SharedFolderMove?

    @Environment(\.horizontalSizeClass) var sizeClass
    @Environment(\.verticalSizeClass) var heightClass
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    /// The iPad's lists are a pane beside the list, drawn as the Mac's sidebar: no cards, the open one tinted.
    /// A folding iPhone's too, open and wider than it's tall.
    var pane: Bool { sizeClass == .regular && (UIDevice.current.userInterfaceIdiom == .pad || folding) }
    /// (Another large iPhone turned sideways is regular too, but not in height.)
    private var folding: Bool { UIDevice.current.userInterfaceIdiom == .phone && heightClass == .regular && hasStrip }
    @Environment(\.hasStrip) private var hasStrip
    /// The screens before the panes were one at a time: folded, or open and taller than wide. (Not at launch.)
    @State private var oneAtATime = false

    var body: some View {
        let _ = session.version
        #if DEBUG
        let _ = Draws.count("home")
        #endif
        @Bindable var session = session
        if pane {
            // iPad, and a folding iPhone, open: lists, to-dos and the open to-do side by side (PadPanes), driven by the
            // same path as the phone (so Spotlight, widgets and links work alike).
            GeometryReader { window in
                let beside = SideBySide.split(session.screens, isBeside: \.isBeside).right
                // On a folding iPhone an open to-do meets its list at the fold, and the lists go over them.
                let half = folding ? SideBySide.halves(width: window.size.width, leading: window.safeAreaInsets.leading,
                                                       trailing: window.safeAreaInsets.trailing).right : nil
                let rest = half.map { PadPanes.rest(half: $0) } ?? PadPanes.rest(window: window.size.width)
                    NavigationSplitView(columnVisibility: $listsShown) {
                        sidebar(selection: Binding(
                            get: { session.path.first },
                            set: { new in
                                // The list writes nil when it's hidden or rebuilt; that isn't a choice.
                                guard let new, new != session.path.first else { return }
                                session.path = [new]
                            }))
                            .modifier(BelowScreenEdge(on: folding, room: cardTop(window.safeAreaInsets) - PadPanes.cardMargin.top))
                            // Nothing here is typed in: the keyboard goes over it.
                            .ignoresSafeArea(.keyboard)
                            // To the screen's bottom: hidden and shown again, the system's own colour showed under Add List.
                            .background(session.swatch.bgBase.ignoresSafeArea())
                            .overlay { if cardWriting, !folding { WritingScrim() } }
                            // (A list's name has its own button for the lists.)
                            .toolbar(removing: .sidebarToggle)
                            .environment(\.putListsAway, folding ? { withAnimation { listsShown = .detailOnly } } : nil)
                            .navigationSplitViewColumnWidth(min: PadPanes.lists.least, ideal: PadPanes.lists.usual, max: PadPanes.lists.most)
                    } detail: {
                        // The lists are beside this one when they take room at its left; else its header has a button for them.
                        GeometryReader { list in
                            HStack(spacing: 0) {
                                SwiftUI.Group {
                                    switch session.path.first {
                                    case .list(let id)?: TasksView(selection: .list(id)).id(id).environment(\.splitNavigation, true)
                                    case .smart(let kind)?: TasksView(selection: .smart(kind)).id(kind.rawValue).environment(\.splitNavigation, true)
                                    case .saved(let id)?: TasksView(selection: .saved(id)).id(id).environment(\.splitNavigation, true)
                                    case .search?: TasksView(selection: .search).id("search").environment(\.splitNavigation, true)
                                    case .folderInvitation(let id)?: FolderInvitationView(membershipID: id).id(id)
                                    default: ContentUnavailableView("Choose a list", icon: "list.bullet")
                                    }
                                }
                                .modifier(BelowScreenEdge(on: folding, room: cardTop(window.safeAreaInsets) - PadPanes.cardMargin.top))
                                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midX } action: { ToastPlace.shared.listMiddle = $0 }
                                .onDisappear { ToastPlace.shared.listMiddle = nil }
                                .environment(\.showLists, list.safeAreaInsets.leading > 0 ? nil : ShowLists { withAnimation { listsShown = .all } })
                                // The open to-do; none, and the list has its room (as on the Mac). In the split view's
                                // own pane, so where the lists only fit over the rest, all of the rest is dimmed.
                                if let open = beside.last, let half {
                                    // Its buttons are in the strip: the split view's own bar puts them there, and not one of a
                                    // stack inside it. Written in, the card stays where it is.
                                    inHalf(screen(open), window.safeAreaInsets).id(open)
                                        .geometryGroup()
                                        .frame(width: half)
                                        .background(session.swatch.bgBase.ignoresSafeArea())
                                        .environment(\.closeDetail, CloseDetail(goesBack: beside.count > 1) { session.path.removeLast() })
                                        .modifier(SwipeToClose(on: !cardWriting) { session.screens = Array(session.path.prefix(1)) })
                                        // From the screen's edge, past the strip.
                                        .transition(.offset(x: half + window.safeAreaInsets.trailing))
                                        .zIndex(1)
                                } else if let open = beside.last {
                                    let writing = cardWriting, usual = PadPanes.todo(window: window.size.width)
                                    let wide = PadPanes.writing(window: window.size.width, lists: window.size.width - list.size.width,
                                                                above: window.safeAreaInsets.top + PadPanes.cardMargin.top)
                                    // A card on the list's ground, as on the Mac: no border, no shadow.
                                    NavigationStack { screen(open) }.id(open)
                                        // What shows up in it while it slides in (the newest comment) moves with it.
                                        .geometryGroup()
                                        .modifier(TodoCard(writing: $cardWriting, top: PadPanes.cardMargin.top, trailing: writing ? 0 : PadPanes.cardMargin.side))
                                        .frame(width: writing ? wide : usual)
                                        .offset(x: writing ? -(window.size.width - wide) / 2 : 0)
                                        // The list keeps its width; the card goes over it.
                                        .frame(width: usual, alignment: .trailing)
                                        .background(alignment: .trailing) { if writing { WritingScrim().frame(width: list.size.width) } }
                                        .background(session.swatch.bgBase.ignoresSafeArea())
                                        // Back only to the to-do it was opened from; its row in the list, tapped again, closes it.
                                        .environment(\.closeDetail, CloseDetail(goesBack: beside.count > 1) { session.path.removeLast() })
                                        .modifier(SwipeToClose(on: !writing) { session.screens = Array(session.path.prefix(1)) })
                                        .transition(.move(edge: .trailing))
                                        .zIndex(1)
                                }
                            }
                        }
                        // Less than this beside the lists, and they go over it instead.
                        .navigationSplitViewColumnWidth(min: rest, ideal: window.size.width)
                    }
                    // Opening or closing a to-do moves the list and the card together.
                    .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: beside.isEmpty)
                    // Picked from the lists over it: they make way for the list.
                    .onChange(of: session.path.first) {
                        if PadPanes.listsGoOver(window: window.size.width, rest: rest) { withAnimation { listsShown = .detailOnly } }
                    }
            }
            .onAppear {
                session.besideList = true
                // Unfolded with the lists on screen, they're still there, over the list last open.
                if folding { listsShown = oneAtATime && session.path.isEmpty ? .all : .detailOnly }
            }
            // Never nothing: the list last open, or the Inbox.
            .onAppear { session.openSomething(last: true) }
            // Its lists are here (a first sign-in).
            .onChange(of: session.inbox?.id) { _, _ in session.openSomething(last: true) }
            .onChange(of: session.path.isEmpty) { _, none in if none { session.openSomething(last: false) } }
            .background {
                // Hardware keyboard, whatever is open: ⌘K commands.
                Button("Commands") { session.showCommandBar = true }.keyboardShortcut("k").opacity(0).accessibilityHidden(true)
            }
        } else if sizeClass == .regular && heightClass == .regular {
            // An iPhone that folds, open and taller than it's wide: one screen at a time, as on any iPhone.
            GeometryReader { window in
                // Nothing above a list's title: room from the edge, given inside the stack (it takes only the window's safe area).
                let room = max(0, 20 - window.safeAreaInsets.top)
                NavigationStack(path: floatingPath) {
                    sidebar(selection: nil).safeAreaPadding(.top, room)
                        .navigationDestination(for: Destination.self) { screen($0).safeAreaPadding(.top, room) }
                }
                .environment(\.horizontalSizeClass, .compact)
            }
            .onAppear { session.besideList = false; oneAtATime = true }
        } else {
            NavigationStack(path: Session.hasDeck && sizeClass != .regular ? deckPath : floatingPath) {
                sidebar(selection: nil)
                    .navigationDestination(for: Destination.self) { screen($0).modifier(BelowWindowButtons(todo: $0.isBeside)) }
            }
            .modifier(WindowButtons())
            .onAppear { session.besideList = false; oneAtATime = true }
            // Turned sideways or folded open, there's no overview: it's closed when that's over.
            .onChange(of: sizeClass) { session.deck.reset() }
        }
    }

    /// Under the screen's edge, where there's no status bar, a card has as much ground as at its side.
    private func cardTop(_ insets: EdgeInsets) -> CGFloat { max(PadPanes.cardMargin.top, PadPanes.cardMargin.side - insets.top) }

    /// A folding iPhone's card, in its half.
    private func inHalf(_ todo: some View, _ insets: EdgeInsets) -> some View {
        todo.modifier(TodoCard(writing: $cardWriting, top: cardTop(insets),
                               trailing: max(0, PadPanes.cardMargin.side - insets.trailing)))
            .ignoresSafeArea(.container, edges: .top)
            .background(session.swatch.bgBase.ignoresSafeArea())
    }

    /// The path without the list's chat, which floats over the list.
    private var floatingPath: Binding<[Destination]> {
        Binding(get: { session.screens }, set: { session.screens = $0 })
    }

    /// That, with the list as the deck it's in.
    private var deckPath: Binding<[Destination]> {
        Binding(get: { floatingPath.wrappedValue.enumerated().map { $0.offset == 0 && $0.element.place != nil ? .deck : $0.element } },
                set: { new in
                    let path = new.map { $0 == .deck ? session.path.first ?? $0 : $0 }
                    if !path.contains(.deck) { floatingPath.wrappedValue = path }
                })
    }

    @ViewBuilder func screen(_ destination: Destination) -> some View {
        switch destination {
        case .list(let id): TasksView(selection: .list(id))
        case .smart(let kind): TasksView(selection: .smart(kind))
        case .saved(let id): TasksView(selection: .saved(id)).id(id)
        // Not in the overview (DeckView), and with nothing above its name either: Back is at the bottom, or in the strip.
        case .search: TasksView(selection: .search).navigationBarBackButtonHidden(true)
        // Keyed by the to-do: replacing one detail with another starts fresh.
        case .task(let id): TaskDetailView(taskID: id).id(id)
        // (It floats over its list: no screen of its own.)
        case .chat: EmptyView()
        case .folderInvitation(let id): FolderInvitationView(membershipID: id).id(id)
        case .deck: DeckView()
        }
    }

    /// Inbox, smart lists, lists and folders, with the home toolbar and sheets.
    @ViewBuilder func sidebar(selection: Binding<Destination?>?) -> some View {
        @Bindable var session = session
        Group {
            if let selection {
                List(selection: selection) { sidebarRows }
            } else {
                List { sidebarRows }
            }
        }
            .modifier(HomeListStyle(pane: pane))
            .scrollContentBackground(.hidden)
            // The title close under the bar's controls (the system leaves a group's top margin too).
            .contentMargins(.top, 0, for: .scrollContent)
            // Every row as tall as a folder row with its +, 52 (a pane's 40). Nothing in a row is taller.
            .environment(\.defaultMinListRowHeight, pane ? 40 : 52)
            .background(session.swatch.bgBase)
            .modifier(HomeTop(pane: pane, title: homeTitle) {
                withAnimation { listsShown = .detailOnly }
            })
            .toolbar {
                // Icons in the theme's colour (the bar draws them plain white or black otherwise).
                // Your picture (or initials) opens Settings, in place of a gear: the app's AvatarView,
                // as everywhere a person is shown, filling the bar's circle (no glass behind it).
                ToolbarItem(placement: .topBarLeading) {
                    Button { session.showSettings = true } label: { AvatarView(userID: session.me, size: 44) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Settings")
                }
                .sharedBackgroundVisibility(.hidden)
                // Syncing (the first sign-in too), Offline, or the server limiting: beside Settings, as the Mac's is beside your name.
                SyncToolbarItem(session: session)
                ToolbarItem { ActivityButton() }.inStrip()
                ToolbarItem { FolderActions().foregroundStyle(session.swatch.buttons).buttonStyle(.plain) }
            }
            .refreshable { await session.syncNow() }
            // Settings and every page pushed in it (an agent's page too) share what Settings ▸ Agents showed once.
            .sheet(isPresented: Bindable(session).showSettings) { SettingsView() }
            // Sharing a list or shared folder: one sheet, from the list's people, its settings or a folder's menu.
            .sheet(isPresented: Binding(get: { session.sharing != nil }, set: { if !$0 { session.sharing = nil } })) {
                if let target = session.sharing { ShareSheetView(target: target) }
            }
            .modifier(SharedFolderMovePrompt(move: $sharedMove))
            .sheet(isPresented: $session.showActivity) { ActivityView() }
            .sheet(isPresented: $session.showCommandBar) { CommandBarView() }
            .alert(confirming?.title ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { c in
                Button(c.button, role: .destructive) { c.action() }
                Button("Cancel", role: .cancel) {}
            } message: { c in Text(c.message) }
            .alert("New List", isPresented: Binding(get: { newListIn != nil }, set: { if !$0 { newListIn = nil } })) {
                TextField("Name", text: $newListName)
                Button("Create") {
                    guard let folder = newListIn else { return }
                    let title = newListName.trimmingCharacters(in: .whitespaces).isEmpty ? "New List" : newListName
                    newListName = ""
                    // The folder opens, so the new list shows.
                    if !openFolders.contains(folder.item) { toggleFolder(folder.item) }
                    session.perform { engine in
                        _ = try await engine.createList(title: title,
                                                        inPrivateFolder: folder.kind == "private" ? folder.id : nil,
                                                        inSharedFolder: folder.kind == "shared" ? folder.id : nil)
                    }
                }
                Button("Cancel", role: .cancel) { newListName = "" }
            }
            .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $newName)
                Button("Rename") {
                    guard let r = renaming else { return }
                    let title = newName
                    session.perform { engine in
                        switch r.kind {
                        case "private": try await engine.renamePrivateFolder(r.id, title: title)
                        case "shared": try await engine.renameSharedFolder(r.id, title: title)
                        default: try await engine.renameList(r.id, title: title)
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .environment(\.openURL, OpenURLAction { url in
                // #tag links in titles search for the tag.
                if url.scheme == "wxnderlist", url.host == "tag" {
                    session.search("#" + url.lastPathComponent)
                    return .handled
                }
                return .systemAction
            })
    }

    @ViewBuilder var sidebarRows: some View {
        if !session.searchQuery.isEmpty {
            SearchResultsView(query: session.searchQuery)
        } else {
            Section {
                let smart = (try? session.store.visibleSmartLists()) ?? [], saved = (try? session.store.countedSearches()) ?? []
                if let inbox = session.inbox {
                    NavigationLink(value: Destination.list(inbox.id)) { Row(symbol: "tray", title: "Inbox", count: session.openCount(inbox.id)) }
                        .modifier(HomeRowBack(pane: pane, open: session.path.first == .list(inbox.id), lifts: false, first: true, last: smart.isEmpty && saved.isEmpty))
                }
                ForEach(Array(smart.enumerated()), id: \.element.0) { i, entry in
                    let (kind, count) = entry
                    NavigationLink(value: Destination.smart(kind)) { Row(symbol: kind.symbol, title: kind.title, count: kind == .completed ? 0 : count) }
                        .modifier(HomeRowBack(pane: pane, open: session.path.first == .smart(kind), lifts: false, first: i == 0 && session.inbox == nil, last: i == smart.count - 1 && saved.isEmpty))
                        .contextMenu { Button("Edit What It Shows…", icon: "magnifyingglass") { session.editQuery(.smart(kind)) } }
                }
                // The searches you kept, as on the Mac: an emoji first in the name is its icon.
                ForEach(Array(saved.enumerated()), id: \.element.search.id) { i, entry in
                    let search = entry.search
                    NavigationLink(value: Destination.saved(search.id)) { Row(symbol: "magnifyingglass", title: search.name, count: entry.count, emoji: search.emoji) }
                        .modifier(HomeRowBack(pane: pane, open: session.path.first == .saved(search.id), lifts: false, first: i == 0 && smart.isEmpty && session.inbox == nil, last: i == saved.count - 1))
                        .contextMenu { SavedSearchMenu(search: search) }
                }
            } header: {
                // Your name, as this group's header: a header isn't clipped to a row's rounded
                // corners, which would cut into the letters. Close under the bar's controls, its letters on
                // the avatar's left edge, 12 above the group.
                // (An iPad's is in its header, PaneTop.)
                if !pane { ScreenTitle(text: homeTitle, color: session.swatch.fgPrimary)
                    .textCase(nil)
                    .padding(.top, 12)
                    .padding(.bottom, 12)
                    // 4 in from the avatar's edge.
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 16))
                }
            }
            Section {
                // Invitations you haven't answered: lists with a dot. Opening one asks Accept or Decline.
                let invites = ((try? session.store.myMemberships()) ?? []).filter { !$0.isAccepted }
                let folderInvites = ((try? session.store.myFolderMemberships()) ?? []).filter { !$0.isAccepted }
                let items = topLevelItems
                let rows = sidebarRows(items)
                let total = invites.count + folderInvites.count + rows.count
                ForEach(Array(invites.enumerated()), id: \.element.id) { i, m in
                    NavigationLink(value: Destination.list(m.listID)) {
                        Row(symbol: "list.bullet", title: session.list(m.listID)?.title ?? "A shared list", count: 0, isNew: true)
                    }
                    .modifier(HomeRowBack(pane: pane, open: session.path.first == .list(m.listID), first: i == 0, last: i == total - 1))
                    .contextMenu {
                        if let prompt = session.invitationPrompt(listMembership: m) {
                            Button(prompt.menuTitle, icon: "exclamationmark.bubble") { session.report(prompt) }
                        }
                    }
                }
                // Shared folders too: opening one shows who asked, with Accept and Decline.
                ForEach(Array(folderInvites.enumerated()), id: \.element.id) { i, m in
                    NavigationLink(value: Destination.folderInvitation(m.id)) {
                        Row(symbol: "folder", title: ((try? session.store.fetch(SharedFolderRecord.self, id: m.sharedFolderID)) ?? nil)?.title ?? "A shared folder", count: 0, isNew: true)
                    }
                    .modifier(HomeRowBack(pane: pane, open: session.path.first == .folderInvitation(m.id), first: invites.count + i == 0, last: invites.count + i == total - 1))
                    .contextMenu {
                        if let prompt = session.invitationPrompt(folderMembership: m) {
                            Button(prompt.menuTitle, icon: "exclamationmark.bubble") { session.report(prompt) }
                        }
                    }
                }
                // A folder is a row of its own, and its lists are rows after it while it's open
                // (the design: a chevron in the icon column, no folder icon, nothing on the right).
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                    let at = invites.count + folderInvites.count + i
                    let (first, last) = (at == 0, at == total - 1)
                    SwiftUI.Group {
                        switch row {
                        case .item(let item): sidebarItem(item, first: first, last: last)
                        case .child(let l, let folder, _):
                            NavigationLink(value: Destination.list(l.id)) { Row(symbol: l.symbol, title: l.sidebarName, count: session.openCount(l.id), shared: session.shareMark(l.id), emoji: l.emoji, share: { session.sharing = .list(l.id) }).padding(.leading, pane ? PadPanes.rowIcon + PadPanes.rowIconGap : FolderRow.childIndent) }
                                .modifier(HomeRowBack(pane: pane, open: session.path.first == .list(l.id), first: first, last: last))
                                .contextMenu { LazyMenu { listMenu(l, inFolder: folder) } }
                        }
                    }
                }
                // Drag a list or folder to put it where you want (the same order as the Mac's sidebar).
                // A list dropped among an open folder's lists goes into that folder.
                .onMove { from, to in moveInSidebar(items, rows: rows, from: from, to: to) }
            } header: {
                // The section itself is 16 in from the screen's edge.
                // Higher than a section puts it: 22 from the card above, as a list's name, and 16 to the one below.
                // An iPad's pane has its own places: over the icons.
                Heading("Lists").padding(.bottom, pane ? 0 : 2.5).padding(.top, pane ? 0 : -9.5)
                    .listRowInsets(.leading, pane ? nil : Heading.leading - 16)
                    .modifier(PaneHeading(pane: pane))
            }
        }
    }

    /// The lists and folders under "Lists" (the Inbox has its own row above).
    var topLevelItems: [Store.SidebarItem] { Self.topLevelItems(session) }
    static func topLevelItems(_ session: Session) -> [Store.SidebarItem] {
        ((try? session.store.sidebar()) ?? []).filter { if case .list(let l, _) = $0 { !l.isInbox } else { true } }
    }

    enum SidebarRow: Identifiable {
        case item(Store.SidebarItem)
        /// A list in an open folder: the private folder's id (nil in a shared folder).
        case child(ListRecord, folder: String?, parent: String)
        var id: String {
            switch self {
            case .item(let item): item.id
            case .child(let l, _, let parent): parent + "/" + l.id
            }
        }
    }


    func toggleFolder(_ id: String) {
        var open = session.openFolders
        if open.contains(id) { open.remove(id) } else { open.insert(id) }
        withAnimation(.snappy) { session.openFolders = open }
    }

    func sidebarRows(_ items: [Store.SidebarItem]) -> [SidebarRow] { Self.sidebarRows(items, open: openFolders) }
    static func sidebarRows(_ items: [Store.SidebarItem], open: Set<String>) -> [SidebarRow] {
        var rows: [SidebarRow] = []
        for item in items {
            rows.append(.item(item))
            switch item {
            case .privateFolder(let f, let lists) where open.contains(item.id):
                rows += lists.map { .child($0, folder: f.id, parent: item.id) }
            case .sharedFolder(_, _, let lists) where open.contains(item.id):
                rows += lists.map { .child($0, folder: nil, parent: item.id) }
            default: break
            }
        }
        return rows
    }

    /// A row dragged to `destination`. Folders move among the top-level items. A list
    /// lands where it's dropped: right under an open folder or among its lists is in that
    /// folder (private or shared), anywhere else is the top level. Into, out of or between
    /// shared folders asks first, as Move to Shared Folder does.
    func moveInSidebar(_ items: [Store.SidebarItem], rows: [SidebarRow], from source: IndexSet, to destination: Int) {
        guard let from = source.first else { return }
        let list: ListRecord
        switch rows[from] {
        case .child(let l, _, _): list = l
        case .item(.list(let l, _)): list = l
        case .item:
            func topLevel(before index: Int) -> Int { rows[..<index].filter { if case .item = $0 { true } else { false } }.count }
            moveInSidebar(items, from: IndexSet(integer: topLevel(before: from)), to: topLevel(before: destination))
            return
        }
        let before = rows[..<destination].filter { $0.id != rows[from].id }
        let after = rows[destination...].filter { $0.id != rows[from].id }
        let home: SyncEngine.SidebarHome
        let placement: SyncEngine.Placement
        switch before.last {
        case .item(.privateFolder(let f, _)) where openFolders.contains("folder:" + f.id):
            (home, placement) = (.privateFolder(f.id), .top)
        case .item(.sharedFolder(let f, _, _)) where openFolders.contains("shared:" + f.id):
            (home, placement) = (.sharedFolder(f.id), .top)
        case .child(let prev, _, let parent):
            let folder = items.first { $0.id == parent }
            switch folder {
            case .privateFolder(let f, _): (home, placement) = (.privateFolder(f.id), .after(prev.id))
            case .sharedFolder(let f, _, _): (home, placement) = (.sharedFolder(f.id), .after(prev.id))
            default: return
            }
        default:
            // The top level: before the next top-level item, else after the last one.
            let next = after.first { if case .item = $0 { true } else { false } }
            if case .item(let n) = next { (home, placement) = (.top, .before(Self.ref(n).id)) }
            else if case .item(let p)? = before.last(where: { if case .item = $0 { true } else { false } }) { (home, placement) = (.top, .after(Self.ref(p).id)) }
            else { (home, placement) = (.top, .bottom) }
        }
        guard canDrop(list, in: home) else {
            session.showToast(.problem("Only its owner can move this list.", message: "Only the list's owner can move it into or out of a shared folder."))
            return
        }
        let id = list.id
        if list.sharedFolderID != home.sharedFolderID {
            SharedFolderMove.ask(session, listID: id, folderID: home.sharedFolderID, drop: (home, placement)) { sharedMove = $0 }
        } else {
            session.perform { try await $0.dropList(id, in: home, placement) }
        }
    }

    /// The Mac's rule: anywhere in your sidebar, but into, out of or between shared folders only
    /// as the list's owner (or its shared folder's), and into one only where you can add lists.
    func canDrop(_ list: ListRecord, in home: SyncEngine.SidebarHome) -> Bool {
        if list.isInbox { return false }
        if list.sharedFolderID == home.sharedFolderID { return true }
        let me = session.me
        let ownsList = ((try? session.store.memberships(ofList: list.id)) ?? []).contains { $0.userID == me && $0.role == "owner" }
        let ownsFolder = list.sharedFolderID.map { id in ((try? session.store.memberships(ofFolder: id)) ?? []).contains { $0.userID == me && $0.role == "owner" } } ?? false
        guard ownsList || ownsFolder else { return false }
        guard let target = home.sharedFolderID else { return true }
        let mine = ((try? session.store.memberships(ofFolder: target)) ?? []).first { $0.userID == me }
        return Roles.can(mine?.role ?? "", accepted: mine?.isAccepted == true, "write_tasks")
    }

    static func ref(_ item: Store.SidebarItem) -> SyncEngine.SidebarItemRef {
        switch item {
        case .list(let l, _): .list(l.id)
        case .privateFolder(let f, _): .privateFolder(f.id)
        case .sharedFolder(let f, _, _): .sharedFolder(f.id)
        }
    }

    func moveInSidebar(_ items: [Store.SidebarItem], from source: IndexSet, to destination: Int) {
        guard let from = source.first else { return }
        func ref(_ item: Store.SidebarItem) -> SyncEngine.SidebarItemRef {
            switch item {
            case .list(let l, _): .list(l.id)
            case .privateFolder(let f, _): .privateFolder(f.id)
            case .sharedFolder(let f, _, _): .sharedFolder(f.id)
            }
        }
        let moving = items[from]
        let rest = items.filter { $0.id != moving.id }
        guard !rest.isEmpty else { return }
        let target = destination > from ? destination - 1 : destination
        let placement: SyncEngine.Placement = target < rest.count ? .before(ref(rest[target]).id) : .after(ref(rest[rest.count - 1]).id)
        let movingRef = ref(moving)
        session.perform { try await $0.moveInSidebar(movingRef, placement) }
    }

    /// A list or folder under "Lists": `first` and `last` in that group (its card's rounded corners).
    @ViewBuilder func sidebarItem(_ item: Store.SidebarItem, first: Bool, last: Bool) -> some View {
        switch item {
        case .list(let l, let m) where !l.isInbox:
            NavigationLink(value: Destination.list(l.id)) { Row(symbol: l.symbol, title: l.sidebarName, count: session.openCount(l.id), shared: session.shareMark(l.id), emoji: l.emoji, share: { session.sharing = .list(l.id) }) }
                .modifier(HomeRowBack(pane: pane, open: session.path.first == .list(l.id), first: first, last: last))
                .contextMenu { LazyMenu { listMenu(l, inFolder: m.privateFolderID) } }
        case .privateFolder(let f, let lists):
            FolderRow(title: f.title, count: lists.count, open: openFolders.contains(item.id), shared: nil, toggle: { toggleFolder(item.id) },
                      add: { newListIn = ("private", f.id, item.id) })
                    .modifier(HomeRowBack(pane: pane, open: false, first: first, last: last))
                    .contextMenu {
                        Button("New List in Folder", icon: "plus") { newListIn = ("private", f.id, item.id) }
                        Divider()
                        Button("Rename") { newName = f.title; renaming = ("private", f.id, f.title) }
                        Button("Share Folder") { Task { _ = try? await session.engine.sharePrivateFolder(f.id); await session.coordinator.nudge() } }
                        Button("Delete Folder", role: .destructive) {
                            confirming = .init(title: "Delete the folder “\(f.title)”?", message: "Its lists stay; they move back to the top of your sidebar.", button: "Delete") {
                                session.perform { try await $0.deletePrivateFolder(f.id) }
                            }
                        }
                    }
        case .sharedFolder(let f, let fm, let lists):
            // Adding a list to a shared folder takes write access to it (the server's rule).
            let canAdd = Roles.can(fm.role, accepted: fm.isAccepted, "write_tasks")
            FolderRow(title: f.title, count: lists.count, open: openFolders.contains(item.id), shared: session.shareMark(f.id), toggle: { toggleFolder(item.id) },
                      share: { session.sharing = .folder(f.id) },
                      add: canAdd ? { newListIn = ("shared", f.id, item.id) } : nil)
                    .modifier(HomeRowBack(pane: pane, open: false, first: first, last: last))
                    .contextMenu {
                        if canAdd {
                            Button("New List in Folder", icon: "plus") { newListIn = ("shared", f.id, item.id) }
                            Divider()
                        }
                        Button("Share…") { session.sharing = .folder(f.id) }
                        if fm.role == "owner" {
                            Button("Rename") { newName = f.title; renaming = ("shared", f.id, f.title) }
                            Button("Delete Folder and Its Lists", role: .destructive) {
                                confirming = .init(title: "Delete “\(f.title)” and every list in it?", message: "This deletes the lists for everyone in the folder.", button: "Delete") {
                                    session.perform { try await $0.deleteSharedFolder(f.id) }
                                }
                            }
                        } else {
                            Button("Leave Folder", role: .destructive) {
                                confirming = .init(title: "Leave “\(f.title)”?", message: "You lose access to every list in it.", button: "Leave") {
                                    session.perform { try await $0.removeFolderMembership(fm.id) }
                                }
                            }
                        }
                    }
        default:
            EmptyView()
        }
    }

    @ViewBuilder func listMenu(_ l: ListRecord, inFolder: String?) -> some View {
        Button("Rename") { newName = l.title; renaming = ("list", l.id, l.title) }
        Button("Duplicate") { session.perform { try await $0.duplicateList(l.id) } }
        let folders = ((try? session.store.sidebar()) ?? []).compactMap { if case .privateFolder(let f, _) = $0 { f } else { nil } }
        // A list in a shared folder stays there (it moves out with "Move to Shared Folder").
        if l.sharedFolderID == nil, !folders.isEmpty {
            Menu("Move to Folder") {
                ForEach(folders, id: \.id) { f in Button(f.title) { session.perform { try await $0.placeList(l.id, inPrivateFolder: f.id) } } }
                if inFolder != nil { Button("Out of the Folder") { session.perform { try await $0.placeList(l.id, inPrivateFolder: nil) } } }
            }
        }
        MoveToSharedFolderMenu(list: l) { folderID in SharedFolderMove.ask(session, listID: l.id, folderID: folderID) { sharedMove = $0 } }
        Button("Copy Link", icon: "link") { session.copyLink(l) }
        ListTextButtons(list: l)
        Divider()
        let leaving = ListLeaving.choice(me: session.me, list: l, listMemberships: (try? session.store.memberships(ofList: l.id)) ?? [],
                                         folderMemberships: l.sharedFolderID.flatMap { try? session.store.memberships(ofFolder: $0) } ?? [])
        switch leaving {
        case .delete?:
            Button("Delete List", icon: "trash", role: .destructive) {
                confirming = .init(title: "Delete “\(l.displayName)”?", message: "Its to-dos are deleted for everyone on the list.", button: "Delete") {
                    leaveIfOpen(l.id)
                    session.perform { try await $0.deleteList(l.id) }
                }
            }
        case .leaveList(let id)?:
            Button("Leave List", icon: "rectangle.portrait.and.arrow.right", role: .destructive) {
                confirming = .init(title: "Leave “\(l.displayName)”?", message: "You can only come back if someone invites you again.", button: "Leave") {
                    leaveIfOpen(l.id)
                    session.perform { try await $0.removeMembership(id) }
                }
            }
        case .leaveFolder(let id, _)?:
            // In someone's shared folder: the list comes through the folder, so leaving it leaves the folder.
            Button("Leave Folder", icon: "rectangle.portrait.and.arrow.right", role: .destructive) {
                confirming = .init(title: "Leave the folder?", message: "“\(l.displayName)” is yours through the shared folder, so you leave the folder and lose access to every list in it.", button: "Leave") {
                    leaveIfOpen(l.id)
                    session.perform { try await $0.removeFolderMembership(id) }
                }
            }
        case nil:
            EmptyView()
        }
    }

    /// A list that's going away stops being the one on screen.
    func leaveIfOpen(_ listID: String) {
        if session.path.contains(.list(listID)) { session.path = [] }
    }
}

/// One of our own sidebar icons (apple/Icons.xcassets), in the text colour around it. They're drawn
/// 20 by 20 for the Mac's 14 point rows and the iPad's 15; beside the iPhone's 17 point words they're 24.
/// The shared mark has a small drawing of its own, 16.
struct HomeIcon: View {
    @Environment(\.homePane) private var pane
    let symbol: String
    var body: some View { WxImage(symbol, size: pane ? CGFloat(PadPanes.rowIcon) : CGFloat.icon, smartList: true) }
}

struct Row: View {
    @CurrentSession var session
    @Environment(\.homeRowOpen) private var open
    let symbol: String
    let title: String
    let count: Int
    /// An invitation you haven't answered: a dot instead of a count.
    var isNew = false
    /// The other people in it: a mark before the count, as on the Mac (nil: only you and agents).
    var shared: ShareMark?
    /// A list titled with an emoji first: that emoji instead of the symbol (`ListRecord.emoji`).
    var emoji: String? = nil
    /// Tapping the people icon opens the Share sheet (nil: it's only a mark).
    var share: (() -> Void)? = nil
    /// Its name and icon quieter (a list that isn't at hand, in All lists).
    var dimmed = false

    var body: some View {
        #if DEBUG
        let _ = Draws.count("home-row")
        #endif
        let swatch = session.swatch
        HStack {
            Label {
                Text(title).foregroundStyle(open ? swatch.navText : dimmed ? swatch.fgSecondary : swatch.fgPrimary).fontWeight(.medium)
                    .lineLimit(1)
                    .lineStartsHere()
            } icon: {
                if let emoji { Text(emoji).opacity(dimmed ? 0.5 : 1) } else { HomeIcon(symbol: symbol).foregroundStyle(open ? swatch.navText : dimmed ? swatch.fgSecondary : swatch.navIcon) }
            }
            Spacer()
            if let shared { SharedMark(mark: shared, share: share) }
            if isNew {
                Circle().fill(open ? swatch.navText : swatch.link).frame(width: 8, height: 8)
                    .accessibilityLabel("New invitation")
            } else if count > 0 {
                Text("\(count)")
                    .foregroundStyle(open ? swatch.navCount : swatch.fgSecondary)
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(count)))
                    .animation(.snappy, value: count)
            }
        }
        .compactHomeRow()
    }
}

/// A menu made only when it opens. A context menu's items are made with its row (as the
/// row scrolls into view), and a list's read the store (its folders, its people) every time;
/// a page's blocks' read the page.
struct LazyMenu<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

extension View {
    /// A Home screen row a little shorter than the system's (about 40 instead of 50). The row's own
    /// insets stay, so the words keep their place.
    func compactHomeRow() -> some View { padding(.vertical, -5) }

    /// The line under a Home screen row starts where this view does: on the row's name. Left to
    /// the system, some rows' lines started at the icon and others at the name.
    func lineStartsHere() -> some View { alignmentGuide(.listRowSeparatorLeading) { $0[.leading] } }
}

extension View {
    /// A group's first row a little taller at its top and its last at its bottom, so the room
    /// above and below a group's rows matches the room at its sides.
    ///
    /// The words first get the height that makes a 52 row (the list's minimum, less the cell's
    /// own 15 above and below), so the edge adds to the row instead of being taken from that
    /// minimum. A row shorter than the minimum is centred in it, so a 6 taken from it moved the
    /// words 3, and back when the row stopped being last (opening the last folder, Dec 19 2026).
    /// 3 added keeps the words where that 6 put them, as far from the card's edges.
    func cardEdges(first: Bool, last: Bool) -> some View {
        frame(minHeight: 52 - 2 * 15).padding(.top, first ? 3 : 0).padding(.bottom, last ? 3 : 0)
    }
}

/// A folder in the sidebar: the chevron sits in the icon column, in the list
/// icons' colour, and turns down while the folder is open. No folder icon.
struct FolderRow: View {
    @CurrentSession var session
    @Environment(\.homePane) private var pane
    let title: String
    /// How many lists it holds: shown while it's closed, as on the Mac (none while open).
    var count = 0
    let open: Bool
    var shared: ShareMark?
    let toggle: () -> Void
    /// Tapping the people icon opens the folder's Share sheet.
    var share: (() -> Void)? = nil
    /// The + for a new list in the folder, shown while it is open (nil: you can't add one).
    var add: (() -> Void)?
    /// How far a folder's lists are in: their icons start where the folder's name starts, so
    /// they read as inside it.
    static let childIndent: CGFloat = 39
    /// The room a list row's disclosure chevron takes after its count, so a folder's count
    /// stands in one column with theirs.
    static let chevronRoom: CGFloat = 22

    var body: some View {
        let swatch = session.swatch
        Button(action: toggle) {
            HStack {
                Label {
                    Text(title).foregroundStyle(swatch.fgPrimary).fontWeight(.medium)
                        .lineLimit(1)
                        .lineStartsHere()
                } icon: {
                    HomeIcon(symbol: "chevron.right")
                        .foregroundStyle(swatch.navIcon)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                Spacer()
                if let shared { SharedMark(mark: shared, share: share) }
                if open, let add {
                    Button(action: add) {
                        HomeIcon(symbol: "plus").foregroundStyle(swatch.fgSecondary)
                            .frame(width: 32, height: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    // An iPad's, over the counts' last digit.
                    .padding(.trailing, pane ? -12 : 0)
                    .accessibilityLabel("New List in \(title)")
                } else if !open, count > 0 {
                    // Closed: its count in the list counts' column, which ends where a list row's
                    // disclosure chevron begins (22 points in, measured). Where it can open to a +,
                    // the +'s 32 wide room stays, so the people icon doesn't move as it opens and
                    // closes. (Every row is the list's minimum height, open or closed.)
                    Text("\(count)")
                        .foregroundStyle(swatch.fgSecondary)
                        .monospacedDigit()
                        // (An iPad's rows have no chevron.)
                        .padding(.trailing, pane ? 0 : Self.chevronRoom)
                        .frame(minWidth: add != nil ? 32 : nil, alignment: .trailing)
                        .accessibilityLabel(count == 1 ? Text("1 list") : Text("\(count) lists"))
                } else if add != nil {
                    // Closed: the +'s room stays, so the people icon doesn't move as it opens and closes.
                    Color.clear.frame(width: 32, height: 20).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .compactHomeRow()
        .accessibilityValue(open ? Text("Open") : Text("Closed"))
        .accessibilityHint(open ? Text("Hides its lists") : Text("Shows its lists"))
    }
}

// MARK: - A list

enum TaskSelection: Hashable {
    case list(String)
    case smart(Store.SmartList)
    /// A saved search, by its id.
    case saved(String)
    case search
}

struct TasksView: View {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @CurrentSession var session
    let selection: TaskSelection
    /// What's in the add field; a message's to-dos are in it by their titles.
    @State private var typed = LinkedText()
    /// Where its caret is, in characters.
    @State private var typedCaret = 0
    /// Whether it's a to-do or a message for the list's chat (ListChat.isMessage).
    @State private var addMode = ListChat.AddMode.auto
    /// The add field's words, as a to-do's.
    private var newTask: String {
        get { typed.text }
        nonmutating set {
            guard newValue != typed.text else { return }
            var text = LinkedText()
            text.edit(to: newValue, caret: newValue.count)
            typedCaret = newValue.count
            typed = text
        }
    }
    @State private var showCompleted = false
    /// Where the rows end, measured from the top of the list (for the ruled lines).
    /// The big title has scrolled away (the bar shows the name then; never both at once).
    // The add field's + menu (and "/" as the first thing typed): what it opened.
    @State private var importingFiles = false
    @State private var pickingPhoto = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var takingPhoto = false
    @State private var scanning = false
    /// What's been tapped in the add field's chips (typing "tomorrow" alone sets nothing).
    @State private var addChoices = AddChoices()
    @State private var dictation = Dictation()
    /// Typing in the add field (WritingField follows it).
    @State private var adding = false
    /// Typing in the search's field (QueryBar).
    @State private var querying = false
    /// On the iPad the list is the middle pane; on the iPhone it's always pushed
    /// from the sidebar (Back at the bottom goes there). Not `isPresented`: an edge swipe begun
    /// and cancelled turns that false and it never comes back.
    @Environment(\.splitNavigation) private var splitNavigation
    @Environment(\.showLists) private var showLists
    private var pushed: Bool { !splitNavigation }
    @Environment(\.hasStrip) private var hasStrip
    /// Back and ⋯ are in a folding iPhone's strip. (Open, the to-do's are.)
    private var inStrip: Bool { hasStrip && !splitNavigation }
    private var chatLayout: ChatLayout { splitNavigation ? .pad : .phone }
    @State private var chatMotion = ChatMotion()
    @State private var chatPlace = ChatPlace()
    /// The open chat that floats over this list.
    private var floatingChat: String? {
        guard let id = mixedList?.id, session.path.contains(.chat(id)) else { return nil }
        return id
    }
    @Environment(\.inDeck) private var inDeck
    @Environment(\.dismiss) private var dismiss
    /// The list's name as typed in its big title, while editing it (nil: not editing).
    @State private var titleDraft: String?
    @FocusState private var editingTitle: Bool
    /// Where the name is on the screen. Only the tap that closes the keyboard reads it: nothing is
    /// drawn from it, so scrolling doesn't redraw the list.
    @State private var titleFrame = TitleFrame()
    private final class TitleFrame { var frame = CGRect.zero }

    /// The keyboard is up (adding, or renaming): a tap in the list only closes it.
    var typing: Bool { adding || editingTitle || querying }

    /// What a tap below the rows does.
    var belowRows: (() -> Void)? {
        if typing || invitation != nil { return nil }
        return {
            let sides = SideBySide.split(session.screens, isBeside: \.isBeside)
            if sides.right.isEmpty { if edit == nil { adding = true } } else { session.screens = sides.left }
        }
    }

    /// A list you can rename from its big title (smart lists and the Inbox have fixed names).
    var renamable: ListRecord? {
        guard let l = mixedList, !l.isInbox, invitation == nil else { return nil }
        return l
    }

    /// Ends editing the title: a changed, non-empty name renames the list.
    func commitTitle() {
        guard let draft = titleDraft else { return }
        titleDraft = nil
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let list = renamable, !name.isEmpty, name != list.title else { return }
        let id = list.id
        session.perform { try await $0.renameList(id, title: name) }
    }

    /// The window's close and resize buttons over an iPad's title row.
    @State private var windowButtons = PadPanes.WindowButtons()

    /// What it looks for, when it's a search or a smart list being changed.
    var edit: QueryEdit? { session.openQuery(selection) }

    /// What it shows is completed: those are its rows, and not folded under Completed.
    var showsDone: Bool {
        selection == .smart(.completed) || selection.isSearch && edit?.query.pills.contains(.completed) == true
    }

    var title: String {
        switch selection {
        case .list(let id): session.list(id).map { $0.displayName } ?? ""
        case .smart(let kind): kind.title
        case .saved(let id): session.name(of: .saved(id))
        case .search: String(localized: "Search")
        }
    }

    /// The line an empty Inbox or smart list shows (EmptyState); nil for an ordinary list.
    var emptyText: String? {
        switch selection {
        case .list: EmptyState.text(isInbox: mixedList?.isInbox == true)
        case .smart(let kind): edit?.changed == true ? EmptyState.nothingFound : EmptyState.text(for: kind)
        case .saved, .search: edit?.query.isEmpty == false ? EmptyState.nothingFound : EmptyState.search
        }
    }

    /// This list (smart lists aren't lists). Every list holds pages, links and files.
    var mixedList: ListRecord? {
        if case .list(let id) = selection, let l = session.list(id) { l } else { nil }
    }

    /// The invitation to this list, if you haven't answered it.
    var invitation: MembershipRecord? {
        guard case .list(let id) = selection else { return nil }
        return ((try? session.store.myMemberships()) ?? []).first { $0.listID == id && !$0.isAccepted }
    }

    var tasks: (open: [TaskRecord], done: [TaskRecord]) {
        if invitation != nil { return ([], []) }
        var all: [TaskRecord]
        switch selection {
        case .list(let id): all = (try? session.store.sortedTasks(inList: id)) ?? []
        case .smart(.agents): all = (try? session.store.agentsList(session.agentsScope, query: edit?.query)) ?? []
        case .smart(let kind): all = (try? session.store.smartList(kind, query: edit?.query)) ?? []
        case .saved, .search: all = edit.flatMap { try? session.store.items($0.query) } ?? []
        }
        if ItemFilter.filters(smart: smartKind), let chosen = session.itemFilters[selection.filterKey] {
            let filter = ItemFilter.applied(chosen, for: all, smart: smartKind, store: session.store)
            if filter != .all { all = all.filter { filter.matches($0, store: session.store) } }
        }
        return (all.filter { !$0.completed }, Store.newestCompletedFirst(all.filter(\.completed)))
    }

    func takeFocusQuery() {
        guard session.focusQuery, edit != nil, !inDeck || session.deck.place?.selection == selection else { return }
        session.focusQuery = false
        querying = true
    }

    func takeFocusAdd() {
        guard session.focusAdd, edit == nil, !inDeck || session.deck.place?.selection == selection else { return }
        session.focusAdd = false
        adding = true
    }

    var body: some View {
        let _ = session.version
        // Once more when it's the screen again after the overview: VoiceOver's place for Back can be off until the list is drawn anew.
        let _ = inDeck ? session.deck.rests : 0
        let (open, done) = tasks
        let swatch = session.swatch
        // Read once: it reads every item's tags, and Completed can hold thousands.
        let bar = PillRow.bar(session, selection: selection), pillRow = PillRow.shows(selection, bar: bar)
        List {
            // The iPad's is above the list, with the add field (header).
            if !splitNavigation {
            titleRow
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if !session.deck.built { chatPlace.title = $0 } }
            // 12 under the title before the first row, so the room above it doesn't look larger.
            // A heading there has room of its own above it, which puts its capitals 32 under the title.
            .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: ListEdges.title, bottom: headingFirst(open: open, done: done) && !pillRow ? 0 : ListEdges.underTitle, trailing: ListEdges.row))
            .listRowSeparator(.hidden)
            }
            if let m = invitation {
                VStack(spacing: 10) {
                    Text("\(session.userName(m.invitedByID)) invited you to this list.")
                        .font(.title3.weight(.semibold)).foregroundStyle(swatch.fgPrimary).multilineTextAlignment(.center)
                    Text("You'd join as \(m.role).").foregroundStyle(swatch.fgSecondary)
                    HStack(spacing: 12) {
                        Button("Decline") { session.perform { try await $0.removeMembership(m.id) } }
                            .buttonStyle(.bordered)
                        Button("Accept") { session.perform { try await $0.acceptInvite(membershipID: m.id) } }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 8)
                    if let prompt = session.invitationPrompt(listMembership: m) {
                        Button(prompt.menuTitle) { session.report(prompt) }
                            .font(.footnote.weight(.medium)).foregroundStyle(swatch.fgSecondary)
                            .buttonStyle(.plain).padding(.top, 4)
                            .accessibilityIdentifier("report-invitation")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                .accessibilityIdentifier("invitationNotice")
            }
            pills(bar, shown: pillRow, headingNext: headingFirst(open: open, done: done), swatch: swatch)
            // While typing, rows take no taps: a tap anywhere in the list closes the keyboard (below).
            // Completed's are its completed ones, grouped as the others group their open ones.
            openRows(showsDone ? done : open).allowsHitTesting(!typing)
            // An empty Inbox or smart list says what shows up there (EmptyState, the same words on every client).
            if open.isEmpty, done.isEmpty, invitation == nil, let text = emptyText {
                Text(text)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(swatch.fgSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    .accessibilityIdentifier("empty-state")
            }
            if !done.isEmpty, !showsDone {
                // Plain, across the whole row: a list's own button is the cell's selection,
                // which the list's tap below the rows (RuledLinesBehind) cancels, so it never toggled.
                // A heading with a chevron after it: right while they're hidden, down while they show.
                Button { showCompleted.toggle() } label: {
                    HStack(spacing: 0) {
                        // One symbol that turns, not two swapped (a swap only cross-fades
                        // between right and down), with the list's animation as the rows come and go.
                        Text("Completed")
                        HeadingArrow(open: showCompleted)
                    }
                        .headingRoom(underFolded: endsFolded(open))
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .headingStyle(swatch)
                    // On the button itself (a wrapping element would hide it from VoiceOver and the touch tests as a button).
                    .accessibilityLabel("Completed")
                    .accessibilityValue(showCompleted ? "Shown" : "Hidden")
                    .accessibilityIdentifier("completed-toggle")
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: Heading.leading, bottom: 0, trailing: 16))
                    .listRowSeparator(.hidden)
            }
            if showCompleted, !showsDone {
                ForEach(done, id: \.id) { TaskRow(content: session.rowContent($0, showList: !isList)) }
                    .allowsHitTesting(!typing)
            }
        }
        .scrollContentBackground(.hidden)
        // The ruled lines: placeholders for rows that aren't there, drawn behind
        // the list from the end of its rows down to the bottom of the screen.
        // A screen full of rows shows none. (The Mac draws them the same way.)
        // They follow the scroll in a modifier of their own, so scrolling
        // redraws only them, never this view (and every row in it).
        // A tap on them, or the space below the rows, closes the to-do open beside the list,
        // or with none open adds one (as the add field does); while typing, a tap there only closes the keyboard (below).
        .modifier(RuledLinesBehind(shown: true, swatch: swatch, onTapBelowRows: belowRows))
        // Plain: an inset-grouped list clips each spaced row to the system's round
        // shape; the rows draw the design's 8-point cards themselves.
        .listStyle(.plain)
        // Flat cards two points apart, as the Mac's are.
        .listRowSpacing(PhoneRow.gap)
        // The Mac's rows: 44-point cards, 2 apart (not the system's taller default). The cards are 44
        // themselves; the title and the pills over a heading are less.
        .environment(\.defaultMinListRowHeight, 30)
        .listSectionSpacing(.compact)
        // While typing, a tap in the list only closes the keyboard (it doesn't open
        // or tick the row under it), and scrolling scrolls (and closes it too).
        .scrollDismissesKeyboard(.immediately)
        // A tap in the name being edited moves its cursor instead (a double tap's second one too).
        .simultaneousGesture(SpatialTapGesture(coordinateSpace: .global).onEnded { tap in
            if editingTitle, titleFrame.frame.contains(tap.location) { return }
            adding = false
            editingTitle = false
            querying = false
        }, including: typing ? .all : .subviews)
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: (showsDone ? done : open).map(\.id) + [String(done.count), String(showCompleted)])
        .background(ListBackground(ground: session.swatch.colors.bgBase))
        .barTitleWhenScrolled(title, pushed: pushed)
        .modifier(DeckBarTitle(title: title))
        #if os(iOS)
        .toolbarColorScheme(swatch.dark ? .dark : .light, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .modifier(AgentAskAlert(inRow: true))
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 44 } action: { _, gone in chatPlace.gone = gone }
        // The list's chat, over the list and under the bar.
        .overlay { if !splitNavigation { chatLayer } }
        // Your agents, for a row's long-press Assign To.
        .task { if let agents = try? await session.engine.agents(), agents != session.fetchedAgents { session.ownAgents = agents } }
        // Back is at the bottom, beside the add field (as on a to-do's page).
        .navigationBarBackButtonHidden(true)
        .safeAreaInset(edge: .bottom) {
            if invitation == nil {
            if !splitNavigation {
                bottomBar
                    .modifier(HiddenInOverview())
                    #if DEBUG
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { AddBarPlace.shared.moved(to: $0) }
                    #endif
            }
            }
        }
        // A to-do's page over this list has its own keyboard: it doesn't lift the bar here, which a
        // swipe back would show sliding down into place.
        .modifier(IgnoresKeyboardOver(on: !splitNavigation || floatingChat != nil, over: floatingChat != nil && !adding, takes: adding))
        .safeAreaInset(edge: .top, spacing: 0) {
            if splitNavigation { header }
        }
        // (An iPad's is over the header too, where its button is.)
        .overlay { if splitNavigation { chatLayer } }
        .modifier(RefreshedByPulling())
        .fileImporter(isPresented: $importingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, let list = mixedList else { return }
            for url in urls { addFileItem(url, to: list.id) }
        }
        .photosPicker(isPresented: $pickingPhoto, selection: $photoItems, maxSelectionCount: PickedMedia.most,
                      selectionBehavior: .ordered, matching: PickedMedia.kinds)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty, let list = mixedList else { return }
            Task {
                // In the order they were picked, each an item of its own.
                for item in items {
                    if let picked = try? await item.loadTransferable(type: PickedMedia.self) {
                        let id = list.id, path = picked.url.path
                        session.perform { _ = try await $0.addFileItem(toList: id, path: path, contentType: picked.type) }
                    }
                }
                photoItems = []
            }
        }
        .fullScreenCover(isPresented: $takingPhoto) {
            CameraPicker { image in
                guard let list = mixedList, let data = image.jpegData(compressionQuality: 0.85) else { return }
                AddedFile.add(session, data: data, name: AddedFile.name("Photo", ext: "jpg"), type: "image/jpeg", to: list.id)
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $scanning) {
            DocumentScanner { pdf in
                guard let list = mixedList else { return }
                AddedFile.add(session, data: pdf, name: AddedFile.name("Scan", ext: "pdf"), type: "application/pdf", to: list.id)
            }
            .ignoresSafeArea()
        }
        .alert("Type by voice", isPresented: Binding(get: { dictation.problem != nil }, set: { if !$0 { dictation.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(dictation.problem ?? "") }
        .onDisappear { dictation.stop() }
        .onAppear(perform: takeFocusAdd)
        .onAppear(perform: takeFocusQuery)
        .onChange(of: session.focusQuery) { _, _ in takeFocusQuery() }
        .onChange(of: edit == nil) { _, gone in if gone { querying = false } }
        // Link items still titled by their address's host take their pages' titles.
        .task(id: mixedList?.id) {
            guard let id = mixedList?.id else { return }
            await session.engine.titleLinkItemsFromPages(inList: id)
        }
        // The Add widget asks for the field even when this list is already open.
        .onChange(of: session.focusAdd) { _, _ in takeFocusAdd() }
        // Hardware keyboard (iPad): ⌘N new to-do, ⌘R sync.
        .background {
            SwiftUI.Group {
                Button("New To-Do") { if edit == nil { adding = true } }.keyboardShortcut("n")
                Button("Sync") { Task { await session.syncNow() } }.keyboardShortcut("r")
                // The iPad's is for the whole window (HomeView).
                if !splitNavigation { Button("Commands") { session.showCommandBar = true }.keyboardShortcut("k") }
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
        // No bar at the top: the title row has the list's controls, Back is at the bottom (on an iPhone).
        // (A folding iPhone's strip has both; open, the to-do's beside the list, whose own are on its title row.)
        .modifier(KeepsUnsent(text: $typed, place: selection.destination))
        .stripBar(hasStrip && !inDeck, empty: splitNavigation, back: ("Back", { dismiss() })) { if hasListMenu { ListOptionsMenu(selection: selection, swatch: session.swatch, bare: true) } }
        // ⋯ ▸ Show History: the list's history, in a sheet of its own.
        .sheet(isPresented: Binding(get: { if case .list(let id) = selection { session.showListHistory == id } else { false } },
                                    set: { if !$0 { session.showListHistory = nil } })) {
            if case .list(let id) = selection {
                NavigationStack {
                    HistoryView(subject: .list(id))
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { session.showListHistory = nil } } }
                }
            }
        }
        // ⋯ ▸ Delete List… / Leave List… / Leave Folder…: always asked first, in the Mac's words.
        .modifier(LeaveListPrompt(selection: selection))
    }

    @ViewBuilder private var chatLayer: some View {
        if let id = mixedList?.id, invitation == nil, session.hasChat(id) {
            FloatingChatLayer(listID: id, layout: chatLayout, motion: chatMotion, place: chatPlace, adding: adding) { adding = false }
                .modifier(HiddenInOverview())
        }
    }

    /// The list's name, its people, and on an iPad its options.
    @ViewBuilder var titleRow: some View {
            // The title, and beside it on the right (as on the Mac) the list's people and its …;
            // a title too long for one line beside them goes under them instead.
            let swatch = session.swatch
            let everyone = mixedList.flatMap { ListPeople.of($0, session) }
            let people = everyone.flatMap { $0.count > 1 ? $0 : nil }
            let ink = swatch.title
            TitleRowLayout(titleWidth: TitleRowLayout.width(of: titleDraft ?? title), rowHeight: splitNavigation ? PadPanes.titleRow : 0,
                           windowButtons: windowButtons, corner: inDeck ? DeckCard.closeRoom : 0) {
            SwiftUI.Group {
                if renamable != nil {
                    // Tap the name to edit it in place; Return or tapping away saves it.
                    TextField("List name", text: Binding(get: { titleDraft ?? title }, set: { titleDraft = $0 }), axis: .vertical)
                        .lineLimit(1...3)
                        .focused($editingTitle)
                        .submitLabel(.done)
                        .onChange(of: titleDraft) { _, text in
                            if text?.contains("\n") == true {
                                titleDraft = text?.replacingOccurrences(of: "\n", with: "")
                                editingTitle = false
                            }
                        }
                        .onChange(of: editingTitle) { _, editing in if !editing { commitTitle() } }
                        .accessibilityIdentifier("listTitleField")
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { titleFrame.frame = $0 }
                } else {
                    Text(title).accessibilityIdentifier("list-title")
                }
            }
            .modifier(DeckAction(on: inDeck))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if !session.deck.built { chatPlace.name = $0 } }
            .font(.largeTitle.bold())
                .foregroundStyle(ink)
                .offset(y: splitNavigation ? -PadPanes.titleLift : 0)
            // The list's options are in the bottom bar, at its right (on an iPad here, as on the Mac).
            HStack(spacing: 10) {
                if let people {
                    if let list = mixedList?.id, session.hasChat(list) {
                        ChatButton(listID: list, motion: chatMotion, place: chatPlace) { adding = false }
                            .modifier(HiddenInOverview())
                    } else {
                        PeopleButton(list: mixedList?.id, people: people, swatch: swatch)
                            .modifier(HiddenInOverview())
                    }
                }
                if splitNavigation, people == nil, let everyone, let list = mixedList,
                   FloatingChat.offersShare(inbox: list.isInbox, others: everyone.filter { $0.userID != session.me }.count, invited: invitation != nil) {
                    ShareListButton(listID: list.id, motion: chatMotion)
                        .modifier(HiddenInOverview())
                }
                if splitNavigation, hasListMenu {
                    ListOptionsMenu(selection: selection, swatch: swatch)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { chatPlace.options = $0 }
                }
            }
            if let showLists {
                Button { showLists.run() } label: { Image(icon: "sidebar.left").modifier(PaneButton()) }
                    .buttonStyle(.plain)
                    .foregroundStyle(session.swatch.buttons)
                    .accessibilityLabel("Show Lists")
            }
            }
    }

    /// The iPad's, as the Mac's: the title and under it the add field, staying put over the rows.
    var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            titleRow
            .padding(.leading, 4)
            // In a window of its own: Show Lists beside its close and resize buttons, the name under them.
            .onGeometryChange(for: PadPanes.WindowButtons.self) { .init(corner: $0.containerCornerInsets.topLeading) } action: { windowButtons = $0 }
            // Level with the open to-do's title and the lists' buttons.
            .padding(.top, PadPanes.titleTop)
            if invitation == nil { bottomBar }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .background(session.swatch.bgBase)
    }

    /// The add field, or the search's.
    @ViewBuilder var bottomBar: some View {
        if let edit {
            AnyView(QueryBar(selection: selection, edit: edit, typing: $querying) { dismiss() })
        } else {
            AnyView(addBar)
        }
    }

    /// Adding: the field, what's typed offers (chips, "/" choices, a link's card), and what's beside it.
    @ViewBuilder var addBar: some View {
        let swatch = session.swatch
            // Writing (the add field or the list's name): Back steps aside, an × puts the keyboard away.
            let writing = adding || editingTitle
            VStack(alignment: .leading, spacing: 8) {
            // Chips to tap, as Reminders' quick bar (AddChoices): only what applies (a date typed;
            // the date, star and who it's for once chosen), then a … menu with every choice (Today,
            // Tomorrow, Star, Assign To). Tapped, each is set (filled) until the to-do is added.
            let chips = addChips
            let more = addMenu
            // Each part type-erased: their full types nest so deep that a Debug build on a phone ran
            // out of main-thread stack working out this VStack's type (a list opened, then crashed).
            // The Debug simulator build has a phone's stack, so testTappingAListOpensIt catches it.
            let field = AnyView(addFieldRow(writing: writing, swatch: swatch))
            let extras = AnyView(addExtras(chips, more, writing: writing))
            if splitNavigation {
                field
                extras
            } else {
                extras
                field
            }
            }
            // As on a to-do: 16 from the screen's sides (at least as wide as the rows), 28 from its
            // bottom (the system search field's); on the keyboard while writing, 9 from the sides.
            .padding(.horizontal, splitNavigation ? 0 : D.navSide(writing: writing))
            .padding(.bottom, splitNavigation ? 0 : writing ? D.navAboveKeyboard : D.navBottom(homeIndicator: HomeIndicator.height))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: writing)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: addChips)
            #if DEBUG
            .onChange(of: session.chat.typing) { _, typing in typeInAdd(typing) }
            #endif
    }

    @ViewBuilder func addExtras(_ chips: [AddChoices.Chip], _ more: [AddChoices.Chip], writing: Bool) -> some View {
            // "@…": who it could be. A name first makes it a message for the list's chat.
            let naming = messageList.flatMap { nameOffers($0) }
            if let list = messageList, let offers = naming {
                MentionChips(offers: offers, listID: list, swatch: session.swatch,
                             pickName: { name in typedCaret = typed.write(name, at: offers.typing) },
                             pickTask: { task in typedCaret = typed.put(task.id, title: task.title, at: offers.typing) })
            }
            // "/" typed first: the choices, narrowing as you type (AddSlash); a tap or Return picks one.
            if let choices = slashChoices {
                slashList(choices)
                    .padding(.leading, pushed && !inStrip && !writing ? D.navControl + D.navGap : 0)
                    .transition(.opacity)
            }
            // A link typed or pasted: its page as a card, before it's added.
            if !writesMessage, let address = MixedAdd.previewAddress(newTask) {
                AddLinkCard(address: address, swatch: session.swatch)
                    .padding(.leading, pushed && !inStrip && !writing ? D.navControl + D.navGap : 0)
                    .transition(.opacity)
            }
            if naming == nil, !chips.isEmpty || !more.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(chips, id: \.id) { chip in chipView(chip) }
                        if !more.isEmpty { moreMenu(more) }
                    }
                    .padding(.vertical, 2)
                }
                .scrollClipDisabled()
                .padding(.leading, pushed && !inStrip && !writing ? D.navControl + D.navGap : 0)
                .transition(.opacity)
            }
    }

    func addFieldRow(writing: Bool, swatch: Swatch) -> some View {
            let message = writesMessage
            let empty = newTask.allSatisfy(\.isWhitespace)
            // One glass group, as on a to-do: glass on its own draws a softer, thicker rim.
            return GlassEffectContainer(spacing: D.navGap) { HStack(alignment: .bottom, spacing: D.navGap) {
            if pushed, !writing, !inStrip {
                Button { dismiss() } label: { DetailControl(symbol: "chevron.backward", swatch: swatch) }
                    .buttonStyle(PressScale())
                    .accessibilityLabel("Back")
                    .transition(.scale(scale: 0.01, anchor: .center).combined(with: .opacity))
            }
            HStack(alignment: message ? .bottom : .center, spacing: 10) {
                // Listening: no + (the field is the words being heard).
                if dictation.listening {
                } else if message {
                    // A message for the list's chat; tapped, it's a to-do after all.
                    Button { writeToDo() } label: { Image(icon: "bubble.left").foregroundStyle(swatch.link) }
                        .accessibilityLabel("Write a to-do instead")
                        .accessibilityIdentifier("add-is-message")
                } else if mixedList != nil {
                    Menu { addMenuItems } label: { Image(icon: "plus").foregroundStyle(swatch.fgSecondary) }
                        .accessibilityLabel("Add a photo, scan or file")
                } else {
                    Image(icon: "plus").foregroundStyle(swatch.fgSecondary)
                }
                // Grows to a few lines, so Return types a line break instead of closing the keyboard
                // (a one-line field closes it, and opening it again is slow when adding several).
                // A line break at the end adds what's there; pasted lines stay, to add as one page item.
                // A pasted image (a screenshot) is added as a photo item in a list.
                WritingField(text: $typed, caret: $typedCaret, focused: $adding,
                             placeholder: dictation.listening ? "Listening…" : message ? "Message \(title)…" : mixedList != nil ? "Add a to-do, page, link, or file" : "Add a to-do…", swatch: swatch,
                             message: message ? messageList.map { .init(names: chatNames($0), linkTitle: session.store.linkTitle) } : nil,
                             pasteImages: message ? nil : mixedList.map { list in { images in
                                 for data in images {
                                     AddedFile.add(session, data: data, name: AddedFile.name("Photo", ext: "jpg"), type: "image/jpeg", to: list.id)
                                 }
                             } },
                             onReturn: { returnInAdd() })
                    .overlay {
                        #if DEBUG
                        Color.clear.frame(width: 1, height: 1)
                            .accessibilityElement().accessibilityIdentifier("add-jumps")
                            .accessibilityValue("\(AddFieldJumps.shared.count)")
                        #endif
                    }
                    .onChange(of: newTask) { old, text in
                        addMode = ListChat.mode(addMode, typed: text)
                        // Emptied: a tapped date goes with it.
                        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { addChoices = AddChoices() }
                        guard text.hasSuffix("\n") else { return }
                        newTask = String(text.dropLast())
                        returnInAdd()
                    }
                if message {
                    ChatSend(empty: empty, swatch: swatch) { sendMessage() }
                        .frame(height: 24)
                } else if Dictation.available {
                    Button { toggleDictation() } label: {
                        // Listening: a waveform in the accent colour, pulsing; tap it to stop.
                        if dictation.listening {
                            WxImage("waveform", size: .icon)
                                .foregroundStyle(swatch.buttons)
                                .phaseAnimator([1, 0.4]) { $0.opacity($1) } animation: { _ in .easeInOut(duration: 0.7) }
                        } else {
                            WxImage("mic", size: .icon).foregroundStyle(swatch.fgSecondary)
                        }
                    }
                    .accessibilityLabel(dictation.listening ? "Stop listening" : "Type by voice")
                }
                // Said, or typed with the keyboard down: nothing to press Return on, so an add button.
                if !message, !newTask.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, dictation.listening || !adding {
                    Button { add() } label: {
                        // 30 points: larger than .title2.
                        WxImage("arrow.up.circle.fill", size: 42).foregroundStyle(swatch.buttons)
                    }
                    .accessibilityLabel("Add")
                    .accessibilityIdentifier("add-submit")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: D.navControl)
            // Glass as on a to-do, never `.interactive()`: that takes taps through the ⋯ menu where it lies over the field.
            // On an iPad a well, as the Mac's.
            .modifier(AddFieldGround(well: splitNavigation, writing: adding, swatch: swatch))
            // The capsule, for touch tests that measure it: an element its glass's size behind it (a
            // container's frame is its children's, the field's 22, not the capsule's 48).
            .background { Color.clear.accessibilityElement().accessibilityIdentifier("addCapsule").accessibilityHidden(false) }
            if writing || dictation.listening {
                // Listening: X stops and drops what was heard; writing: X puts the keyboard away.
                Button {
                    if dictation.listening {
                        dictation.cancel()
                        newTask = ""
                    }
                    adding = false
                    editingTitle = false
                } label: { DetailControl(symbol: "xmark", swatch: swatch) }
                    .buttonStyle(PressScale())
                    .accessibilityLabel(dictation.listening ? "Stop listening" : "Stop writing")
                    .accessibilityIdentifier("add-x")
                    .transition(.scale(scale: 0.01, anchor: .center).combined(with: .opacity))
            }
            if hasListMenu, !splitNavigation, !inStrip, !writing, !dictation.listening {
                // The list's options, as a to-do's ⋯ is: a 48 glass circle at the bar's right, its menu
                // the Mac's (WxCore ListMenu). Every list, and every smart list with something to group by.
                ListOptionsMenu(selection: selection, swatch: swatch)
                    .transition(.scale(scale: 0.01, anchor: .center).combined(with: .opacity))
            }
            } }
    }

    /// Whether the last group is folded, so what follows is right under its heading.
    func endsFolded(_ open: [TaskRecord]) -> Bool {
        guard let last = groups(open)?.last else { return false }
        return session.sectionFolds.folded(selection.groupedView, grouping, section: last.id)
    }

    /// Starred, All and Assigned group by list; lists can be reordered.
    @ViewBuilder func openRows(_ open: [TaskRecord]) -> some View {
        if let groups = groups(open) {
            // Headings are rows that stay put (as on the Mac): a to-do dragged under another one changes so it belongs there.
            // A folded group shows only its heading (SectionFolds, as Completed folds).
            let view = selection.groupedView, folds = session.sectionFolds, grouping = grouping
            // By tag a to-do can be in two groups: its rows after the first have the group in their id too.
            var seen = Set<String>()
            let lines = groups.flatMap { g in
                [GroupedLine.heading(g)] + (folds.folded(view, grouping, section: g.id) ? [] : g.tasks.map { t in
                    .row(t, g, id: seen.insert(t.id).inserted ? t.id : g.id + "/" + t.id, drawn: session.movedDrops[t.id] ?? 0)
                })
            }
            // Only a folded group's heading has another right under it.
            let underFolded = Set(zip(lines, lines.dropFirst()).compactMap { above, line in
                above.isHeading && line.isHeading ? line.id : nil
            })
            if !selection.isSearch, GroupReorder.between(smart: smartKind?.rawValue) {
                ForEach(lines) { line in
                    switch line {
                    case .heading(let group): heading(group, underFolded: underFolded.contains(line.id))
                    // Each row as Session.groupedRows makes it (and the checks read).
                    case .row(let task, let group, _, _): TaskRow(content: group.row(task))
                    }
                }
                .onMove { from, to in
                    guard let from = from.first, case .row(let task, let group, _, _) = lines[from] else { return }
                    let section = group.id
                    guard let drop = GroupReorder.drop(above: to, in: lines.map { ($0.section, $0.isHeading) }) else { return }
                    let ids = groups.first { $0.id == drop.section }?.tasks.map(\.id) ?? []
                    // Where the order is by position it goes next to its neighbours there (GroupReorder).
                    let ordered = GroupReorder.allowed(smart: smartKind?.rawValue, sort: listSort, grouping: grouping)
                    let privately = isList && listSort == "manual"
                    if ordered, drop.section == section {
                        session.reorder(task.id, within: ids, above: drop.above, smart: smartKind, privately: privately)
                        return
                    }
                    let order: SyncEngine.PlaceOrder = if let smartKind, smartKind == .today || smartKind == .tomorrow { .smart(smartKind) } else { privately ? .mine : .shared }
                    let placed = ordered ? GroupReorder.placement(section: ids, dragged: [task.id], above: drop.above).map { ($0, order) } : nil
                    let taken = session.move(task.id, from: section, to: drop.section, by: grouping, placed: placed)
                    // Not staying where it was dropped (nothing took it, or the sorting places it), its row is drawn
                    // anew: the list would keep it there, or cover the one that belongs there until the drop is over.
                    if !taken || placed == nil { session.drawAnew(task.id) }
                }
            } else {
                // Completed and searches: nothing is dragged in them, so its groups needn't be one ForEach. A row that may
                // be a heading or a to-do makes the List build every one before it shows (14 seconds for
                // 5,000); rows that are all to-dos are built as they scroll in.
                let rows = Dictionary(grouping: lines.compactMap(GroupRow.init), by: \.section)
                ForEach(lines.filter(\.isHeading)) { line in
                    if case .heading(let group) = line {
                        heading(group, underFolded: underFolded.contains(line.id))
                        ForEach(rows[group.id] ?? []) { row in TaskRow(content: group.row(row.task)) }
                    }
                }
            }
        } else if canReorder {
            // Today and Tomorrow say each to-do's list, not their own day (WxCore's listDay).
            ForEach(open, id: \.id) { task in TaskRow(content: session.rowContent(task, showList: !isList, smart: smartKind)) }
                .onMove { from, to in move(from: from, to: to) }
        } else {
            ForEach(open, id: \.id) { task in TaskRow(content: session.rowContent(task, showList: !isList, smart: smartKind)) }
        }
    }

    /// A section's heading. As Completed's: plain, across the whole row, with the chevron after the words.
    func heading(_ group: Session.RowGroup, underFolded: Bool) -> some View {
        let view = selection.groupedView, grouping = grouping
        let shown = !session.sectionFolds.folded(view, grouping, section: group.id)
        return Button { withAnimation { session.foldSection(view, grouping, section: group.id) } } label: {
            HStack(spacing: 0) {
                header(group.title, owner: group.owner)
                HeadingArrow(open: shown)
            }
            .headingRoom(underFolded: underFolded)
            .contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .headingStyle(session.swatch)
            .accessibilityLabel(group.owner.map { "\(group.title), \($0)'s agent" } ?? group.title)
            .accessibilityValue(shown ? "Shown" : "Hidden")
            .accessibilityIdentifier("section-toggle")
            .accessibilityAddTraits(.isHeader)
            .listRowInsets(EdgeInsets(top: 0, leading: Heading.leading, bottom: 0, trailing: 16))
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
            .moveDisabled(true)
    }

    /// A to-do in a group, in Completed.
    struct GroupRow: Identifiable {
        let id: String, section: String, task: TaskRecord
        init?(_ line: GroupedLine) {
            guard case .row(let task, let group, _, _) = line else { return nil }
            (id, section, self.task) = (line.id, group.id, task)
        }
    }

    /// A line of a grouped list: a section's heading, or a to-do in it.
    enum GroupedLine: Identifiable {
        case heading(Session.RowGroup)
        /// `drawn`: how many drops didn't leave it where it was dropped (each makes it a new row: SwiftUI draws it again).
        case row(TaskRecord, Session.RowGroup, id: String, drawn: Int)

        var id: String {
            switch self {
            case .heading(let group): "heading " + group.id
            case .row(_, _, let id, let drawn): drawn == 0 ? id : "\(id) \(drawn)"
            }
        }

        var isHeading: Bool { if case .heading = self { true } else { false } }

        var section: String {
            switch self {
            case .heading(let group): group.id
            case .row(_, let group, _, _): group.id
            }
        }
    }

    /// The sections Group by makes (WxCore Grouping; Starred, All and Assigned by list until
    /// something else is picked), or nil for none. By list, rows don't repeat the list's name.
    func groups(_ open: [TaskRecord]) -> [Session.RowGroup]? {
        session.groupedRows(open, by: grouping, isList: isList, smart: smartKind)
    }

    /// Whether a heading is the first thing under the title (or the pills): a section's, or Completed when nothing is open.
    func headingFirst(open: [TaskRecord], done: [TaskRecord]) -> Bool {
        guard invitation == nil else { return false }
        if showsDone { return !done.isEmpty && grouping != .ungrouped }
        return open.isEmpty ? !done.isEmpty : grouping != .ungrouped
    }

    /// What this view is grouped by.
    var grouping: Grouping { session.grouping(selection.groupedView) }

    func header(_ text: String, owner: String? = nil) -> some View {
        // An agent's: whose it is after its name, dimmer.
        Text("\(Text(text))\(owner.map { Text(" " + $0).foregroundStyle(session.swatch.buttons.opacity(0.7)).fontWeight(.regular) } ?? Text(""))")
            .headingStyle(session.swatch)
            .accessibilityLabel(owner.map { "\(text), \($0)'s agent" } ?? text)
    }

    var isList: Bool { if case .list = selection { true } else { false } }
    /// A ⋯ menu here: not while an invitation is unanswered, and only where it has something in it.
    var hasListMenu: Bool { invitation == nil && !ListOptionsMenu.sections(selection, session).isEmpty }
    var smartKind: Store.SmartList? { if case .smart(let kind) = selection { kind } else { nil } }

    /// How I sort the open list ("shared" elsewhere).
    var listSort: String {
        guard case .list(let id) = selection else { return "shared" }
        return ((try? session.store.preference(forList: id)) ?? nil)?.sort ?? "shared"
    }

    /// Drag to reorder in the shared order, or in my own order when the list is sorted by hand.
    var canReorder: Bool {
        // Today and Tomorrow are ordered by position: a drag there moves it in its list too.
        if case .smart(let kind) = selection { return kind == .today || kind == .tomorrow }
        guard case .list(let id) = selection else { return false }
        let sort = ((try? session.store.preference(forList: id)) ?? nil)?.sort ?? "shared"
        return sort == "shared" || sort == "manual"
    }

    func move(from source: IndexSet, to destination: Int) {
        guard let from = source.first else { return }
        let open = tasks.open
        let moving = open[from]
        let rest = open.filter { $0.id != moving.id }
        let target = destination > from ? destination - 1 : destination
        let placement: SyncEngine.Placement = target < rest.count ? .before(rest[target].id) : .bottom
        if case .smart(let kind) = selection {
            session.perform { try await $0.reorderInSmartList(moving.id, kind, placement) }
            return
        }
        guard case .list(let id) = selection else { return }
        let manual = ((try? session.store.preference(forList: id)) ?? nil)?.sort == "manual"
        session.perform { engine in
            if manual { try await engine.reorderTaskPrivately(moving.id, placement) } else { try await engine.reorderTask(moving.id, placement) }
        }
    }

    /// The filter pills above a list (ItemFilter.bar): its tags, then its kinds (To-dos, Pages,
    /// Links, PDF…); a picked one alone after a ×. The row is there only when there's something to
    /// filter (PillRow), and in Agents for its switcher. With it, pinned at its end, the round
    /// Group by button (WxCore GroupPill); Group By is in the ⋯ too, always.
    @ViewBuilder
    func pills(_ bar: ItemFilter.Bar?, shown: Bool, headingNext: Bool, swatch: Swatch) -> some View {
        if shown {
            HStack(spacing: 8) {
                if smartKind == .agents { agentsScope(swatch: swatch) }
                else if let bar {
                    let key = selection.filterKey
                    FilterPills(bar: bar, swatch: swatch) { pick($0, key: key) }.id(key)
                }
                if invitation == nil, let pill = GroupPill.make(pillRow: true, smart: smartKind, chosen: session.chosenGrouping(selection.groupedView), overdue: session.groupingOverdue(smartKind)) {
                    groupPill(pill, swatch: swatch).id(selection.filterKey)
                }
            }
            // 4 above, and 10 under before a card; a heading has its own room.
            .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: headingNext ? 0 : 10, trailing: 16))
            .listRowSeparator(.hidden)
        }
    }

    /// The Agents smart list's switcher, where the filter pills are: My agents, Everyone's.
    func agentsScope(swatch: Swatch) -> some View {
        HStack(spacing: 6) {
            ForEach(AgentsList.Scope.allCases, id: \.self) { scope in
                let on = scope == session.agentsScope
                Button { session.agentsScope = scope; session.version += 1 } label: { pillLabel(scope.label, on: on, swatch: swatch) }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("agents-" + scope.rawValue)
            }
            Spacer(minLength: 0)
        }
    }

    /// Group by: a round button, 30 like the filter pills, on a light tint of their colour while it
    /// groups. Its menu is the ⋯'s Group By: the same choices, the same pick.
    func groupPill(_ pill: GroupPill, swatch: Swatch) -> some View {
        let view = selection.groupedView
        return Menu {
            Section(ListMenu.Item.groupBy.title) {
                Picker(ListMenu.Item.groupBy.title, selection: Binding(get: { pill.applied }, set: { session.pickGrouping(view, $0) })) {
                    ForEach(pill.choices, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
            }
        } label: {
            RoundPill(symbol: GroupPill.symbol, ink: pill.on ? swatch.groupText : swatch.fgSecondary, fill: pill.on ? swatch.groupFill : swatch.bgSunken)
                .animation(Automation.noAnimations ? nil : FilterPills.motion, value: pill.on)
        }
        .fixedSize()
        .accessibilityLabel(pill.accessibilityLabel)
        .accessibilityAddTraits(pill.on ? .isSelected : [])
        .accessibilityIdentifier("group-by")
    }

    func pick(_ filter: ItemFilter, key: String) {
        session.itemFilters[key] = filter
        session.version += 1
    }

    func pillLabel(_ text: String, on: Bool, swatch: Swatch) -> some View {
        Text(text).font(.footnote.weight(.semibold))
            .padding(.horizontal, 12).frame(height: 30)
            .foregroundStyle(on ? swatch.onFilterOn : swatch.fgSecondary)
            .background(on ? swatch.filterOn : swatch.bgSunken, in: Capsule())
    }

    func addFileItem(_ url: URL, to listID: String) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? FileManager.default.copyItem(at: url, to: copy)) != nil else { return }
        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let path = copy.path
        session.perform { _ = try await $0.addFileItem(toList: listID, path: path, contentType: type) }
    }

    /// The + menu's choices (also shown when "/" is typed first). Page starts
    /// the field with "/page ": what's added then is a page item (MixedAdd; a ";"
    /// splits its title from its page's text).
    /// "/" typed first in a list that takes pages, links and files: the choices that match (AddSlash),
    /// of those this phone has (a camera, the scanner); nil when no list shows.
    var slashChoices: [AddSlash]? {
        guard mixedList != nil, !writesMessage else { return nil }
        let offered = AddSlash.allCases.filter {
            switch $0 {
            case .camera: UIImagePickerController.isSourceTypeAvailable(.camera)
            case .scan: DocumentScanner.available
            default: true
            }
        }
        return AddSlash.matching(newTask, among: offered)
    }

    func slashList(_ choices: [AddSlash]) -> some View {
        let swatch = session.swatch
        return VStack(alignment: .leading, spacing: 0) {
            if choices.isEmpty {
                Text("No matches").foregroundStyle(swatch.fgSecondary).padding(10)
            }
            ForEach(choices, id: \.self) { choice in
                Button { chooseSlash(choice) } label: {
                    Label(choice.title, icon: slashSymbol(choice))
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(swatch.fgPrimary)
                .accessibilityIdentifier("add-slash:" + choice.rawValue)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(swatch.bgBase))
    }

    func slashSymbol(_ choice: AddSlash) -> String {
        switch choice {
        case .todo: "checkmark.circle"
        case .page: "doc.text"
        case .photo: "photo.on.rectangle"
        case .camera: "camera"
        case .scan: "doc.viewfinder"
        case .file: "folder"
        }
    }

    /// A choice: a command left in the field to type after, or a picker (the field emptied).
    func chooseSlash(_ choice: AddSlash) {
        newTask = choice.typed
        switch choice {
        case .todo, .page: adding = true
        case .photo: pickingPhoto = true
        case .camera: takingPhoto = true
        case .scan: scanning = true
        case .file: importingFiles = true
        }
    }

    /// Return in the add field: the first "/" choice while they show, else add what's typed.
    func returnInAdd() {
        if writesMessage { sendMessage() } else if let first = slashChoices?.first { chooseSlash(first) } else if slashChoices == nil { add() }
    }

    // MARK: Writing to the list's chat

    /// The list whose chat a message from here would go to; nil where you can't write one.
    var messageList: String? {
        guard let id = mixedList?.id, (try? session.store.canWriteChat(list: id)) == true else { return nil }
        return id
    }

    func chatNames(_ list: String) -> [String] { (try? session.store.mentionNames(inList: list, me: session.me)) ?? [] }

    #if DEBUG
    /// Automation: typed in the add field.
    func typeInAdd(_ typing: ChatSession.Typing?) {
        guard let typing, !typing.inChat else { return }
        session.chat.typing = nil
        newTask = typing.words
        adding = true
    }
    #endif

    /// What's in the add field is a message, not a to-do.
    var writesMessage: Bool {
        guard addMode != .auto || newTask.contains("@"), let list = messageList else { return false }
        return ListChat.isMessage(newTask, mode: addMode, names: chatNames(list))
    }

    /// At the field's start (that's what makes it a message), or anywhere in one; to-dos only in one.
    func nameOffers(_ list: String) -> MentionChips.Offers? {
        guard adding, addMode != .toDo, let typing = Mention.typing(newTask, caret: typedCaret), typing.start == 0 || writesMessage else { return nil }
        return MentionChips.offers(newTask, caret: typedCaret, listID: list, agents: false, tasks: writesMessage, session)
    }

    /// + ▸ Chat: what's typed next is a message. With nobody else on the list, the chat itself: there you can add someone.
    func writeToChat() {
        guard let list = messageList else { return }
        guard (try? session.store.people(inList: list))?.contains(where: { $0 != session.me }) == true else { return session.openChat(list) }
        addMode = .message
        adding = true
    }

    /// The bubble in place of the +: a to-do after all.
    func writeToDo() {
        addMode = addMode == .message ? .auto : .toDo
        // (Its text still starts with someone's name.)
        if writesMessage { addMode = .toDo }
        adding = true
    }

    /// Sends what's typed to the list's chat. You stay in the list, and see it on its way there.
    func sendMessage() {
        guard let list = messageList, let text = CommentDraft.toSend(typed.markdown) else { return }
        newTask = ""
        addMode = .auto
        addChoices = AddChoices()
        adding = false
        session.chat.sent = ChatGlance.Line(userID: session.me, words: session.store.chatLine(text), at: Date())
        session.sendMessage(text, to: list)
    }

    @ViewBuilder var addMenuItems: some View {
        if messageList != nil {
            Button { writeToChat() } label: { Label("Chat", icon: "bubble.left") }
            Divider()
        }
        Button {
            newTask = "/page " + newTask.replacingOccurrences(of: #"^/page\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
            adding = true
        } label: { Label("Page", icon: "doc.text") }
        Button { pickingPhoto = true } label: { Label("Photo Library", icon: "photo.on.rectangle") }
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            Button { takingPhoto = true } label: { Label("Take Photo", icon: "camera") }
        }
        if DocumentScanner.available {
            Button { scanning = true } label: { Label("Scan Document", icon: "doc.viewfinder") }
        }
        Button { importingFiles = true } label: { Label("Choose File", icon: "folder") }
    }

    /// The mic: what's heard goes after what's already typed. Tap again to stop.
    func toggleDictation() {
        if dictation.listening { dictation.stop(); return }
        let before = newTask.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            await dictation.start { heard in
                newTask = before.isEmpty ? heard : before + " " + heard
            }
        }
    }

    func add() {
        // The keyboard stays as it was: up while typing (to add the next), down after dictating
        // with it down.
        let keepTyping = adding
        // Added: the recognizer's last words, coming after this, mustn't refill the field.
        dictation.cancel()
        let text = newTask.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        let choices = addChoices
        // The date tapped, or the one in the words unless it was turned off (AddChoices.submit).
        let submit = choices.submit(text, smartDates: (try? session.store.setting("smart_dates")) != "false", languages: session.store.dateLanguages())
        let dates = QuickAdd.Dates.tapped(submit.dates)
        addChoices = AddChoices()
        newTask = ""
        // A tag pill picked: the new item gets the tag, so it stays in view.
        let shown = tasks
        let filter = ItemFilter.filters(smart: smartKind)
            ? ItemFilter.applied(session.itemFilters[selection.filterKey] ?? .all, for: shown.open + shown.done, smart: smartKind, store: session.store) : nil
        switch selection {
        case .list(let id): session.addTask(submit.text, to: id, dates: dates, starred: choices.starred, assigneeID: choices.assigneeID, filter: filter)
        case .smart(let kind): session.addTask(submit.text, to: nil, smart: kind, dates: dates, starred: choices.starred, filter: filter)
        // Nothing is added in a search.
        case .saved, .search: break
        }
        adding = keepTyping
        // The chat makes way for the list it was added to.
        if let chat = floatingChat { session.closeChat(chat) }
    }

    /// The list a new to-do's Assign chooses from (a list, not a smart list).
    var assignListID: String? { if case .list(let id) = selection { id } else { nil } }

    /// The add field's chips for what's typed: none for a page or link, none with nothing typed.
    var addChips: [AddChoices.Chip] {
        if writesMessage { return [] }
        if MixedAdd.parse(newTask, dates: .tapped(nil)).kind != .todo { return [] }
        return addChoices.chips(for: newTask, smartDates: (try? session.store.setting("smart_dates")) != "false", canAssign: assignListID != nil, languages: session.store.dateLanguages())
    }

    /// Who Assign offers: you, then the list's people.
    var assignPeople: [String] {
        guard let listID = assignListID else { return [] }
        let choices = (try? session.store.people(inList: listID)) ?? []
        return [session.me] + choices.filter { $0 != session.me }
    }

    /// The … menu's choices: all of them (dates, star, who it's for).
    var addMenu: [AddChoices.Chip] {
        if writesMessage { return [] }
        if MixedAdd.parse(newTask, dates: .tapped(nil)).kind != .todo { return [] }
        return addChoices.menu(for: newTask, smartDates: (try? session.store.setting("smart_dates")) != "false", canAssign: assignListID != nil, languages: session.store.dateLanguages())
    }

    /// The … beside the chips: every choice, Assign To a submenu of people.
    @ViewBuilder func moreMenu(_ choices: [AddChoices.Chip]) -> some View {
        Menu {
            ForEach(choices, id: \.id) { chip in
                switch chip {
                case .date(let s, let set):
                    Button { tapChoice(chip) } label: {
                        Label(set ? String(localized: "Remove Date (\(s.label))") : s.label, icon: set ? "xmark.circle" : "calendar")
                    }
                case .star(let on):
                    Divider()
                    Button { tapChoice(chip) } label: {
                        Label(on ? String(localized: "Unstar") : String(localized: "Star"), icon: on ? "star.slash" : "star")
                    }
                case .assign(let who):
                    Menu { assignItems(who) } label: { Label("Assign To", icon: "person.crop.circle") }
                }
            }
        } label: {
            WxImage("ellipsis", size: .iconSmall)
                .foregroundStyle(session.swatch.fgPrimary)
                .frame(width: 32, height: 32)
                .navGlass(Circle(), swatch: session.swatch)
        }
        .accessibilityLabel("More choices")
        .accessibilityIdentifier("chip:more")
    }

    /// The people a new to-do can be for (No One once someone's chosen).
    @ViewBuilder func assignItems(_ who: String?) -> some View {
        ForEach(assignPeople, id: \.self) { id in
            Button { addChoices.assigneeID = id } label: {
                if who == id { Label(personName(id), icon: "checkmark") } else { Text(personName(id)) }
            }
        }
        if who != nil { Button("No One", role: .destructive) { addChoices.assigneeID = nil } }
    }

    /// A chip or menu choice tapped: a date or the star toggles (a typed date's words leave the field).
    func tapChoice(_ chip: AddChoices.Chip) {
        let text = addChoices.tap(chip, text: newTask)
        if text != newTask { newTask = text }
    }

    func personName(_ id: String) -> String { id == session.me ? String(localized: "Me") : session.userName(id) }

    /// One chip: a date or the star toggles (a typed date's words leave the field); Assign is a menu of people.
    @ViewBuilder func chipView(_ chip: AddChoices.Chip) -> some View {
        let swatch = session.swatch
        let look: (title: String, symbol: String, set: Bool, label: String) = switch chip {
        case .date(let s, let set): (s.label, set ? "checkmark" : "plus", set, set ? (addChoices.date == nil ? "Don't use the date \(s.label)" : "Remove the date \(s.label)") : "Set the date \(s.label)")
        case .star(let on): (on ? String(localized: "Starred") : String(localized: "Star"), on ? "star.fill" : "plus", on, on ? "Don't star it" : "Star it")
        case .assign(let who): (who.map(personName) ?? String(localized: "Assign"), who != nil ? "person.crop.circle.fill" : "plus", who != nil, who.map { "Assigned to \(personName($0))" } ?? "Assign it")
        }
        let label = Label { Text(look.title) } icon: { WxImage(look.symbol, size: .iconSmall) }
            .font(.subheadline.weight(.medium))
            // Chosen (it will happen): filled, in the color's own ink, ✓. Offered (it won't unless
            // tapped): a dashed outline, dimmer, +.
            .foregroundStyle(look.set ? swatch.onButtons : swatch.fgSecondary)
            .padding(.horizontal, 16)
            .frame(height: 32)
            .background(look.set ? AnyShapeStyle(swatch.buttons) : AnyShapeStyle(.clear), in: Capsule())
            .overlay { if !look.set { Capsule().strokeBorder(swatch.fgTertiary, style: StrokeStyle(lineWidth: 1, dash: [3, 2])) } }
        if case .assign(let who) = chip {
            Menu { assignItems(who) } label: { label }
            .accessibilityLabel(look.label)
            .accessibilityIdentifier("chip:assign")
        } else {
            Button { tapChoice(chip) } label: { label }
            .buttonStyle(PressScale())
            .accessibilityLabel(look.label)
            .accessibilityIdentifier("chip:" + chip.id)
        }
    }
}

/// A list's title row: the title, then its controls (people, …) at the right on the same line;
/// when the title won't fit on one line beside them, the controls go above at the right and
/// the title takes the whole width under them (wrapping). One layout, so the title keeps its
/// identity (and focus, while renaming) whichever way it's laid out.
/// A row's title and its meta (two subviews): the title keeps its share of the row
/// (RowMeta.titleMinimum, from the row's real width and the title's own), the meta is
/// offered the rest (its ViewThatFits takes the fullest of RowMeta's steps that fits),
/// and the title gets whatever the meta leaves. Only layout: nothing is kept.
struct TitleMetaLayout: Layout {
    var gap: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let title = subviews[0].sizeThatFits(.unspecified), meta = subviews[1].sizeThatFits(.unspecified)
        let width = proposal.width ?? (title.width + gap + meta.width)
        let parts = split(width, subviews)
        let height = max(subviews[0].sizeThatFits(ProposedViewSize(width: parts.title, height: proposal.height)).height,
                         subviews[1].sizeThatFits(ProposedViewSize(width: parts.meta, height: proposal.height)).height)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let parts = split(bounds.width, subviews)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: parts.title, height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                          proposal: ProposedViewSize(width: parts.meta, height: bounds.height))
    }

    /// The meta's width (what it takes when offered all but the title's minimum) and the title's (the rest).
    private func split(_ width: CGFloat, _ subviews: Subviews) -> (title: CGFloat, meta: CGFloat) {
        let titleIdeal = subviews[0].sizeThatFits(.unspecified).width
        let titleMin = CGFloat(RowMeta.titleMinimum(rowWidth: Double(width), titleWidth: Double(titleIdeal)))
        let offered = max(0, width - titleMin - gap)
        let meta = min(offered, subviews[1].sizeThatFits(ProposedViewSize(width: offered, height: nil)).width)
        return (max(0, width - meta - (meta > 0 ? gap : 0)), meta)
    }
}

/// A list's name, what's at its right (its people, its ⋯) and, third, what may be at its left (an iPad's
/// Show Lists). A name too long for one line beside them goes under them, from the left edge.
/// Under a window's own buttons, the third is beside those and the name's line is below them; a name too long
/// for that line has it to itself, and what's at its right is up beside the window's buttons too.
struct TitleRowLayout: Layout {
    /// The title's width on one line, in the large bold title font.
    let titleWidth: CGFloat
    /// The least height of the row the controls are in.
    var rowHeight: CGFloat = 0
    var windowButtons = PadPanes.WindowButtons()
    /// Room the title leaves at the row's right end, whether or not there are controls.
    var corner: CGFloat = 0
    private var gap: CGFloat { windowButtons.width > 0 ? 8 : 12 }

    /// How tall the name's first line is.
    static var line: CGFloat { UIFont.preferredFont(forTextStyle: .largeTitle).lineHeight }

    static func width(of title: String) -> CGFloat {
        let base = UIFont.preferredFont(forTextStyle: .largeTitle)
        let font = base.fontDescriptor.withSymbolicTraits(.traitBold).map { UIFont(descriptor: $0, size: 0) } ?? base
        return ceil((title as NSString).size(withAttributes: [.font: font]).width) + 4
    }

    private struct Measured {
        let oneRow: Bool, controls: CGSize, leading: CGSize, title: CGSize, titleX: CGFloat, titleWidth: CGFloat, row: CGFloat, top: CGFloat
        var height: CGFloat { top + (oneRow ? row : row + title.height) }
    }

    private func measure(_ width: CGFloat, _ subviews: Subviews) -> Measured {
        let c = subviews.count > 1 ? subviews[1].sizeThatFits(.unspecified) : .zero
        let l = subviews.count > 2 ? subviews[2].sizeThatFits(.unspecified) : .zero
        let under = windowButtons.width > 0
        let before = l.width > 0 && !under ? l.width + gap : 0
        let after = subviews.count > 1 ? c.width + gap : 0
        let oneRow = subviews.count < 2 || before + titleWidth + after <= width
        let titleX = oneRow ? before : 0
        let titleWidth = max(0, oneRow ? width - before - max(after, corner) : width - corner)
        let t = subviews[0].sizeThatFits(ProposedViewSize(width: titleWidth, height: nil))
        let row = under && !oneRow ? 0 : max(rowHeight, c.height, under ? 0 : l.height, oneRow ? t.height : 0)
        return Measured(oneRow: oneRow, controls: c, leading: l, title: t, titleX: titleX, titleWidth: titleWidth, row: row, top: windowButtons.below)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 390
        guard !subviews.isEmpty else { return .zero }
        return CGSize(width: width, height: measure(width, subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let m = measure(bounds.width, subviews), top = bounds.minY + m.top
        let beside = windowButtons.width > 0 ? bounds.minY + windowButtons.centre : top + m.row / 2
        subviews[0].place(at: CGPoint(x: bounds.minX + m.titleX, y: m.oneRow ? top + (m.row - m.title.height) / 2 : top + m.row),
                          proposal: ProposedViewSize(width: m.titleWidth, height: nil))
        if subviews.count > 1 {
            subviews[1].place(at: CGPoint(x: bounds.maxX - m.controls.width, y: (m.oneRow ? top + m.row / 2 : beside) - m.controls.height / 2), proposal: ProposedViewSize(m.controls))
        }
        if subviews.count > 2 {
            subviews[2].place(at: CGPoint(x: bounds.minX + windowButtons.width, y: beside - m.leading.height / 2), proposal: ProposedViewSize(m.leading))
        }
    }
}

extension EnvironmentValues {
    /// True in an iPad's panes, and an open folding iPhone's: rows open the to-do in the detail column.
    @Entry var splitNavigation = false
    /// Shows an iPad's lists; nil while they're beside the list.
    @Entry var showLists: ShowLists?
    /// What Back does on a to-do beside its list; nil: it goes back.
    @Entry var closeDetail: CloseDetail?
    /// The to-do is a card beside its list (an iPad, an open folding iPhone).
    @Entry var inCard = false
}

/// The open to-do beside its list, as on the Mac: a card on the list's ground, with no border and no shadow. `top` and `trailing`
/// are the ground above it and to its right.
struct TodoCard: ViewModifier {
    @CurrentSession var session
    @Binding var writing: Bool
    let top: CGFloat
    let trailing: CGFloat

    func body(content: Content) -> some View {
        content
            // At the bottom its corners follow the screen's (or its window's), less the
            // ground between them, both alike. While you write it goes down to the keyboard, square there.
            .clipShape(ConcentricRectangle(uniformTopCorners: .fixed(PadPanes.cardTopRadius),
                                           uniformBottomCorners: writing ? .fixed(0) : .concentric(minimum: .fixed(PadPanes.cardBottomRadius))))
            .padding(.top, top)
            .padding(.trailing, trailing)
            .padding(.bottom, writing ? 0 : PadPanes.cardMargin.side)
            .ignoresSafeArea(.container, edges: .bottom)
            // Written in the chat, the to-do stays where it is.
            .modifier(IgnoresKeyboardOver(on: !writing, over: session.path.contains(where: \.isChat), takes: writing))
            .environment(\.inCard, true)
            .environment(\.cardWriting, $writing)
    }
}

/// A folding iPhone's panes start at the screen's edge, its clock in the strip: their first line level with the to-do card's.
struct BelowScreenEdge: ViewModifier {
    let on: Bool
    let room: CGFloat
    func body(content: Content) -> some View {
        content.safeAreaPadding(.top, on ? room : 0).ignoresSafeArea(.container, edges: on ? .top : [])
    }
}

struct ShowLists {
    let run: @MainActor () -> Void
    init(_ run: @escaping @MainActor () -> Void) { self.run = run }
}

struct CloseDetail {
    /// There's a Back button for it.
    let goesBack: Bool
    let run: @MainActor () -> Void
    init(goesBack: Bool = true, _ run: @escaping @MainActor () -> Void) { (self.goesBack, self.run) = (goesBack, run) }
}

/// A list row's size on iPhone and iPad: the Mac's (a 44-point card, 2 between cards).
enum PhoneRow {
    static let card: CGFloat = 44
    static let gap: CGFloat = 2
    /// Added to the row's 12 between the box's 28 column and the title: the 20 box sits 12 in
    /// from the card (8 + 4) and 14 from the title (4 + 12 - 2).
    static let markToTitle: CGFloat = -2
}

struct TaskRow: View {
    @CurrentSession var session
    @Environment(\.splitNavigation) var splitNavigation
    /// The open to-do is on screen with the list.
    var beside: Bool { splitNavigation }
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    /// Everything the row shows, computed by the list from state (the to-do, its
    /// comments and notes, its list, pending ticks, the day). A new value is a
    /// new view, so the row redraws exactly when what it shows changes.
    let content: TaskRowContent
    var task: TaskRecord { content.task }
    /// How the checkbox and title look (part of `content`).
    var state: TaskRowState { content.state }

    func toggleComplete() {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
            _ = session.tapComplete(task, pause: reduceMotion ? 0.15 : 0.5)
        }
    }

    func open() {
        if beside, session.path.last == .task(task.id) {
            // The open to-do, tapped again: its card closes.
            session.screens = SideBySide.split(session.screens, isBeside: \.isBeside).left
        } else if beside {
            session.show(session.path.first ?? .list(task.listID), task: task.id)
        } else {
            session.path.append(.task(task.id))
        }
    }

    func toggleStar() { session.toggleStar(task) }

    /// Open beside the list (an iPad).
    /// The one that's open: not the one it was opened from, which Back goes to.
    private var selected: Bool {
        guard beside, case .task(let open)? = session.path.last(where: { if case .task = $0 { true } else { false } }) else { return false }
        return open == task.id
    }

    var body: some View {
        // The design's card: 44 points as on the Mac, radius 12, drawn here (the system clips a
        // list cell to its own, much rounder shape), no disclosure chevron.
        let fill = selected ? session.swatch.bgSelected
            : (task.completed ? session.swatch.rowDone : session.swatch.bgRaised)
        // A tap opens the to-do. Not a Button: a Button would take taps meant for
        // the #tag links in the title (a tag searches for its to-dos).
        rowContent
            .padding(.leading, 8).padding(.trailing, 12)
            .frame(minHeight: PhoneRow.card)
            .overlay(alignment: .topTrailing) { star }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(fill))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            // Lifted to reorder, the row is only its card (no box around it).
            .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
            // Long-pressed, the preview is the card too (not the cell around it).
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contextMenu { menuItems }
            .onTapGesture(perform: open)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, open)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "wxnderlist", url.host == "tag" else { return .systemAction }
                session.search("#" + url.lastPathComponent)
                return .handled
            })
        .listRowInsets(EdgeInsets(top: 0, leading: ListEdges.row, bottom: 0, trailing: ListEdges.row))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    /// The long-press menu's items (on the card, so the preview is only the card).
    @ViewBuilder var menuItems: some View {
        // Pages, links and files can't be completed or be due: only to-dos get those.
        if task.kind == .todo {
            Button(state.actionTitle, icon: state.tap == .reopen ? "arrow.uturn.backward" : "checkmark.square", action: toggleComplete)
        } else {
            // A page, link or file can become a to-do (the detail's ⋯ has the same).
            Button("Turn Into To-Do", icon: "checkmark.square") {
                let id = task.id
                session.perform { try await $0.setKind(id, .todo) }
            }
        }
        Button(task.starred ? "Unstar" : "Star", icon: task.starred ? "star.slash" : "star", action: toggleStar)
        if state.canTurnIntoPage {
            Button("Turn Into Page", icon: "doc.text") {
                let id = task.id
                session.perform { try await $0.setKind(id, .page) }
            }
        }
        if task.kind == .todo {
            Menu("Assign To", icon: "person.crop.circle") { AssignMenuItems(task: task, inRow: true) }
            Button("Due Today", icon: "calendar") {
                let id = task.id, today = Store.localDate()
                session.perform { try await $0.updateTask(id) { $0.dueDate = today } }
            }
            // Any date (and a reminder or repeat): the to-do's When, over the list.
            Button("Due Date…", icon: "calendar.badge.clock") { session.duePlanFor = task.id }
        }
        MoveToListMenu(taskID: task.id, listID: task.listID)
        Button("Copy Link", icon: "link") { session.copyLink(task) }
        // A web link item: read its page again (its title, picture and description).
        if task.isWebLink {
            Button("Refresh Link Details", icon: "arrow.clockwise") {
                let id = task.id, session = session
                Task { @MainActor in
                    if await session.engine.refreshLinkItem(id) == false { session.showToast(String(localized: "Couldn't read that page")) }
                }
            }
        }
        Divider()
        Button("Delete", icon: "trash", role: .destructive) { session.deleteWithUndo(task) }
    }

    @ViewBuilder var rowContent: some View {
        Group {
            HStack(spacing: 12) {
                let state = state
                let swatch = session.swatch
                if task.isWebLink {
                    // A web link's preview: 8 in from the 44 card's edges,
                    // so 28, corners nested in the card's 12 (4). The card's own padding is 8;
                    // 28 wide, the box's width in the row, so the title stays where a to-do's is.
                    KindTileView(task: task, fileType: nil, side: PhoneRow.card - 2 * 8, radius: 12 - 8, preview: true)
                        .padding(.trailing, PhoneRow.markToTitle)
                } else if task.kind != .todo {
                    KindTileView(task: task, fileType: ItemFilter.fileType(task, store: session.store), pageMark: content.pageMark)
                        .frame(width: 28, height: 32)
                        .padding(.trailing, PhoneRow.markToTitle)
                } else {
                Button(action: toggleComplete) {
                    ThemeCheckbox(checked: state.checked, swatch: swatch, onSelected: selected, start: session.actionStart(.check(task.id)))
                        .frame(width: 28, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.actionTitle)
                .accessibilityValue(state.checked ? "checked" : "unchecked")
                .padding(.trailing, PhoneRow.markToTitle)
                }
                // One line, as the Mac's row: the title, then the second text (the list in
                // smart lists, a link's host, a page's words…) after it on the same baseline,
                // which gives way first when there isn't room.
                // The title and the meta: the title keeps its share of the row (RowMeta.titleMinimum),
                // the meta takes the first of its steps that fits in the rest (TitleMetaLayout).
                TitleMetaLayout {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(state.struck ? AttributedString(task.title) : taggedTitle(task.title, color: swatch.link))
                        // 15 points medium (subheadline at the default size, so it still follows Dynamic Type).
                        .font(.subheadline.weight(.medium))
                        .overlay {
                            if state.struck {
                                ActionFrames(start: session.actionStart(.check(task.id))) { frame in
                                    Rectangle().fill(swatch.fgTertiary).frame(height: 1)
                                        .scaleEffect(x: frame.strike, anchor: .leading)
                                }
                                .allowsHitTesting(false)
                            }
                        }
                        .foregroundStyle(state.struck ? swatch.fgTertiary : (state.completing ? swatch.fgSecondary : swatch.fgPrimary))
                        .lineLimit(content.titleLineLimit)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    let details = details
                    if !details.isEmpty {
                        Text(details).font(.footnote).foregroundStyle(swatch.fgSecondary).opacity(state.completing ? 0.5 : 1)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.vertical, 6)
                // The right side in WxCore's order: the rest, then the date, the assignee next to the star,
                // 8 apart; the first of RowMeta's steps that fits (numbers go, then icons; new comments stay).
                // Someone else has it open (or has just left): the presence capsule, its avatars giving way first.
                let capsule = session.rowPresence[task.id]
                let staying = capsule?.viewers.filter { $0.left == nil || $0.left == capsule?.vanished } ?? []
                let shown = RowIndicator.shown(content, here: capsule != nil)
                ViewThatFits(in: .horizontal) {
                    ForEach(Array(PresenceCapsule.steps(RowMeta.steps(content, here: capsule != nil), viewers: staying.count).enumerated()), id: \.offset) { _, step in
                        HStack(spacing: RowMeta.gap) {
                            ForEach(shown.filter { step.forms[$0] != .hidden }, id: \.self) {
                                indicator($0, here: capsule, avatars: step.forms[$0] == .icon ? 0 : step.avatars, form: step.forms[$0] ?? .full)
                            }
                        }
                    }
                }
                }
                .layoutPriority(1)
                // The star's column (drawn over the card's top-right, so the ribbon hangs from its
                // top edge however tall the row is): 24 wide, 4 of it in the card's 12 of padding.
                Color.clear.frame(width: RibbonPath.rowWidth - (12 - RibbonPath.rowInset), height: 1)
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { session.deleteWithUndo(task) } label: { Label("Delete", icon: "trash") }
        }
        .swipeActions(edge: .leading) {
            Button { toggleStar() } label: { Label("Star", icon: "star") }
                .tint(.red)
        }
    }

    /// One of the row's right-side indicators (RowIndicator.shown picks which, in order).
    @ViewBuilder func indicator(_ indicator: RowIndicator, here: PresenceTimeline.Capsule?, avatars: Int, form: RowMeta.Form = .full) -> some View {
        let swatch = session.swatch
        switch indicator {
        case .assignee:
            if let assignee = task.assigneeID {
                // A person round; an agent its hexagon, the eyes showing its status (said once when it changes).
                AvatarView(userID: assignee, size: 20, agentStatus: content.agent?.status, agentTask: task.id, agentLiveUntil: content.agent?.liveUntil)
                    .accessibilityElement()
                    .accessibilityLabel(content.agent?.label ?? "Assigned to \(session.userName(assignee))")
                    .help(content.agent?.label ?? "")
                    .onChange(of: content.agent?.status) { _, now in
                        if now != nil, let words = content.agent?.label { UIAccessibility.post(notification: .announcement, argument: words) }
                    }
            }
        case .date:
            if content.showsDate {
                // The due label, then a bell (my reminder) and a repeat icon, in the date's colour.
                // Never broken across lines ("Satur-day"): the title gives way first.
                HStack(spacing: RowMeta.markGap) {
                    if let text = content.dueText { Text(text).font(.footnote) }
                    HStack(spacing: RowMeta.markIconGap) {
                        ForEach(content.dateMarks, id: \.self) { mark in
                            WxImage(mark.symbol, size: .iconMeta)
                        }
                    }
                }
                .foregroundStyle(state.completing ? swatch.fgSecondary : (content.due?.tone == .overdue ? swatch.fgDanger : swatch.due))
                .lineLimit(1)
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(content.dateDescription ?? "")
            }
        case .here:
            if let here {
                let label = PresenceCapsule.label(names: here.viewers.filter { $0.left == nil || $0.left == here.vanished }.map { session.userName($0.user) })
                PresenceCapsuleView(capsule: here, maxAvatars: avatars, taskID: task.id)
                    .accessibilityElement()
                    .accessibilityLabel(label)
                    .help(label)
            }
        case .subtasks:
            CountChipView(symbol: "checklist", text: form == .full ? "\(content.subtasksDone)/\(content.subtasksTotal)" : "", color: swatch.fgSecondary)
                .fixedSize()  // whole: the title wraps first
                .accessibilityLabel("\(content.subtasksDone) of \(content.subtasksTotal) subtasks done")
        case .links:
            CountChipView(symbol: "link", text: form == .full ? "\(content.links)" : "", color: swatch.fgSecondary)
                .fixedSize()  // whole: the title wraps first
                .accessibilityLabel(content.links == 1 ? "1 link" : "\(content.links) links")
        case .comments:
            // New comments: a filled bubble in the link colour (it stays, as an icon, when there's no room).
            CountChipView(symbol: content.unreadComments > 0 ? "bubble.left.fill" : "bubble.left", text: form == .full ? "\(content.comments)" : "",
                          color: content.unreadComments > 0 ? swatch.link : swatch.fgSecondary,
                          textColor: content.unreadComments > 0 ? swatch.unreadCount : nil, bold: content.unreadComments > 0)
                .fixedSize()  // whole: the title wraps first
                .accessibilityLabel(content.unreadComments > 0 ? "\(content.comments) comments, \(content.unreadComments) new" : "\(content.comments) comments")
        }
    }

    /// The star's column is 24 wide, its right edge 8 from the card's; a
    /// starred one is the ribbon hanging from the card's top edge (the plain star is
    /// centred in the first 44). The tap reaches 10 past either side.
    var star: some View {
        Button(action: toggleStar) {
            ThemeStar(starred: task.starred, swatch: session.swatch, onSelected: selected, height: PhoneRow.card, start: session.actionStart(.star(task.id)))
                .padding(.horizontal, 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -10)
        .padding(.trailing, RibbonPath.rowInset)
        .accessibilityLabel(task.starred ? "Unstar" : "Star")
    }

    var overdue: Bool { content.due?.tone == .overdue }

    static func kindSymbol(_ kind: TaskRecord.Kind) -> String {
        switch kind {
        case .todo: "square"
        case .page: "doc.text.fill"
        case .link: "link"
        case .file: "doc.fill"
        }
    }

    /// The second text: the list (in smart lists and search), then a link's
    /// host, a file's type and size, or a page item's text (WxCore's `detail`).
    var details: String {
        [content.listName, content.detail].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Due labels relative to today (DueLabel in WxCore: the same on every client).
enum Due {
    static func long(_ due: String) -> String { DueLabel.long(due, today: Store.localDate()) }
    static func short(_ due: String) -> String { DueLabel.short(due, today: Store.localDate()) }
}

/// The design's mark for an item that isn't a to-do: a small tinted tile with
/// a type badge (PDF), the image's thumbnail, the note glyph or ↗.
struct KindTileView: View {
    @CurrentSession var session
    let task: TaskRecord
    let fileType: String?
    /// Its side and corner radius (a row's 22 and 5; the detail's title draws it at the checkbox's 20 and 5.83).
    var side: CGFloat = 22
    var radius: CGFloat = 5
    /// A picture gets a faint inner edge (the detail's).
    var edge = false
    /// A web link shows its preview (list rows only; the detail keeps ↗).
    var preview = false
    /// A page's mark as its row worked it out (`TaskRowContent.pageMark`); elsewhere read from the store.
    var pageMark: [PagePreview.Bar?]? = nil
    /// Only to redraw once a fetched thumbnail is in the cache (the cache is what's drawn).
    @State private var fetched = 0

    var body: some View {
        let _ = fetched
        let swatch = session.swatch
        let file = task.kind == .file ? (try? session.store.files(forTask: task.id))?.first : nil
        let local = file.flatMap { $0.contentType.hasPrefix("image/") ? FileCache.shared.cachedFile($0) : nil }
        // A web link: its page's image, else its site's icon (LinkMarks, from memory; loaded below).
        let address = preview && task.isWebLink ? task.url : nil
        let mark: LinkMarks.Mark? = address.flatMap { if case .mark(let m) = LinkMarks.shared.known($0) { m } else { nil } }
        ZStack {
            // A page has no tile: its lines stand where a to-do's checkbox would.
            if task.kind != .page { RoundedRectangle(cornerRadius: radius).fill(swatch.bgSelected) }
            if let mark {
                // The page's picture or the site's icon fills the tile; no edge (unlike a picture file's).
                Image(decorative: mark.image, scale: 1).resizable().interpolation(.high).scaledToFill()
                    .frame(width: side, height: side).clipShape(RoundedRectangle(cornerRadius: radius))
            } else if let local, let image = Thumbnail.image(at: local, maxPixelSize: 66) {
                // Filled into the square, then cut to it: a wide picture would draw wider than the tile.
                Image(uiImage: UIImage(cgImage: image)).resizable().scaledToFill()
                    .frame(width: side, height: side).clipShape(RoundedRectangle(cornerRadius: radius))
                    .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Color.black.opacity(edge ? 0.14 : 0), lineWidth: 0.5))
            } else {
                switch task.kind {
                case .page: PageLines(swatch: swatch, preview: pageMark ?? PagePreview.lines(task, store: session.store))
                case .link: WxImage("arrow.up.right", size: .iconSmall)
                default: Text((fileType ?? "FILE").prefix(4).uppercased()).font(.system(size: 7, weight: .heavy))
                }
            }
        }
        .foregroundStyle(swatch.buttons)
        .frame(width: side, height: side)
        .accessibilityLabel(task.kind == .file ? "\(fileType ?? "File") file" : task.kind.rawValue)
        .task(id: file?.id) {
            // An image not here yet: fetch it (trying again if that fails), then draw from the cache.
            if let file, local == nil, file.contentType.hasPrefix("image/"), await FileCache.shared.fileWhenItCan(file, engine: session.engine) != nil { fetched += 1 }
        }
        .task(id: address) {
            // Not known yet: load it once, off the main thread (cancelled if the row scrolls away first).
            if let address, case .unknown = LinkMarks.shared.known(address), case .mark = await LinkMarks.shared.load(address) { fetched += 1 }
        }
    }
}

extension View {
    /// A Home screen row under "Lists" on its group's card (`background`), its group's `first`
    /// and/or `last` row. Lifted (dragged, or held for its menu), it's exactly that card: the
    /// cell's frame, rounded where the group is (`HomeRowCard`), not the square cell around it
    /// (which shows as a box) nor a guess from the row's content.
    func homeRowCard(_ background: Color, first: Bool, last: Bool) -> some View {
        modifier(HomeRowCardLift(background: background, first: first, last: last))
    }
}

/// Behind the add field: glass, or on an iPad the Mac's well (sunken; raised with a ring while typing).
struct AddFieldGround: ViewModifier {
    let well: Bool
    let writing: Bool
    let swatch: Swatch
    func body(content: Content) -> some View {
        if well {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            content.background(shape.fill(writing ? swatch.bgRaised : swatch.bgSunken))
                .overlay { if writing { shape.strokeBorder(swatch.borderSelected, lineWidth: 1) } }
        } else {
            content.navGlass(RoundedRectangle(cornerRadius: D.navControl / 2, style: .continuous), swatch: swatch)
        }
    }
}

/// Where a list's name and rows are on the iPhone, from the screen's edges (All lists in the overview has the same).
enum ListEdges {
    static let title: CGFloat = 20
    static let row: CGFloat = 16
    /// From the name to the first row.
    static let underTitle: CGFloat = 12
}

/// The lists' style: cards on an iPhone, a plain pane on an iPad.
struct HomeListStyle: ViewModifier {
    let pane: Bool
    func body(content: Content) -> some View {
        // With a keyboard, the open row's tint says where you are, not a box around it.
        if pane { content.listStyle(.sidebar).contentMargins(.horizontal, 0, for: .scrollContent).focusEffectDisabled() } else { content.listStyle(.insetGrouped) }
    }
}

extension EnvironmentValues {
    /// Whether this Home screen row is the open one in an iPad's pane (its words and icon are on a tint).
    @Entry var homeRowOpen = false
    /// Whether this Home screen row is in an iPad's pane (smaller, as the to-dos beside it).
    @Entry var homePane = false
}

private extension EnvironmentValues {
    /// A folding iPhone's lists, over the open one: its row puts them away too.
    @Entry var putListsAway: (() -> Void)?
}

/// What's behind a Home screen row: its group's card, or in an iPad's pane nothing, and a rounded tint
/// behind the open one (the Mac's: radius 8, 10 in from the pane's edges, 2 between rows).
struct HomeRowBack: ViewModifier {
    @CurrentSession var session
    let pane: Bool
    let open: Bool
    var lifts = true
    let first: Bool
    let last: Bool
    @Environment(\.putListsAway) private var putListsAway
    func body(content: Content) -> some View {
        if pane {
            content
                // (Picking the one that's open changes no selection, and that's what puts them away.)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { putListsAway?() }, including: open && putListsAway != nil ? .all : .subviews)
                .listRowBackground(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(open ? session.swatch.navFill : .clear).padding(.horizontal, PadPanes.rowTint).padding(.vertical, 1))
                .listRowInsets(EdgeInsets(top: 0, leading: PadPanes.rowInset, bottom: 0, trailing: PadPanes.rowInset))
                .listRowSeparator(.hidden)
                // The to-dos' size.
                .font(.subheadline)
                .labelStyle(PaneRowLabel())
                .environment(\.homePane, true)
                // One line each, as the Mac's.
                .lineLimit(1)
                .environment(\.homeRowOpen, open)
                .accessibilityAddTraits(open ? .isSelected : [])
        } else if lifts {
            content.homeRowCard(session.swatch.bgRaised, first: first, last: last).cardEdges(first: first, last: last)
        } else {
            content.listRowBackground(session.swatch.bgRaised).cardEdges(first: first, last: last)
        }
    }
}

/// Measures the cell (its row background fills it, the group's 6 at its edges included) and the
/// row's content, both on screen, and shapes the lift from them. Layout read back, not data:
/// each measure is replaced whenever the row moves or changes size.
struct HomeRowCardLift: ViewModifier {
    let background: Color
    let first: Bool
    let last: Bool
    @State private var cell: CGRect?
    @State private var row: CGRect?

    func body(content: Content) -> some View {
        let card = cell.flatMap { cell in row.map { row in
            HomeRowCard.card(cell: .init(cell), content: .init(row), first: first, last: last)
        } }
        content
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { row = $0 }
            .listRowBackground(background.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { cell = $0 })
            .contentShape(.dragPreview, LiftedCard(card: card))
            .contentShape(.contextMenuPreview, LiftedCard(card: card))
    }
}

/// The lifted card's outline, in the row content's coordinates (it reaches out to the cell's edges).
nonisolated struct LiftedCard: Shape {
    let card: HomeRowCard.Card?

    func path(in rect: CGRect) -> Path {
        // Not measured yet (never by the time a finger can hold it): the content, rounded.
        guard let card else { return Path(roundedRect: rect, cornerRadius: HomeRowCard.innerRadius) }
        let frame = CGRect(x: rect.minX + card.frame.x, y: rect.minY + card.frame.y, width: card.frame.width, height: card.frame.height)
        return UnevenRoundedRectangle(cornerRadii: .init(topLeading: card.topRadius, bottomLeading: card.bottomRadius,
                                                         bottomTrailing: card.bottomRadius, topTrailing: card.topRadius),
                                      style: .circular).path(in: frame)
    }
}

extension HomeRowCard.Box {
    init(_ r: CGRect) { self.init(x: r.minX, y: r.minY, width: r.width, height: r.height) }
}

/// Whether a keyboard is on the screen, whichever screen opened it.
@MainActor final class KeyboardUp {
    static let shared = KeyboardUp()
    private(set) var now = false
    /// Where it is (or will be), on the screen.
    private(set) var frame = CGRect.zero
    private init() {
        for (name, up) in [(UIResponder.keyboardWillShowNotification, true), (UIResponder.keyboardDidHideNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { KeyboardUp.shared.now = up }
            }
        }
        NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { note in
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            MainActor.assumeIsolated { KeyboardUp.shared.frame = end }
        }
    }
}

/// A screen under another one makes no room for that one's keyboard. It's still up while a
/// swipe goes back, and would lift this screen's bottom bar for the length of the swipe.
/// (Its own keyboard is never ignored, so the bar rides up and down with that.)
struct IgnoresKeyboardOver: ViewModifier {
    var on = true
    /// Something over this one takes the keyboard (the list's chat).
    var over = false
    /// This one's own field has the keyboard.
    var takes = false
    /// In the iPad's card, which ends above the home indicator: always down to the window's bottom, so nothing in it moves
    /// for a keyboard beside it (`belowCard` is how much of that is under the card).
    var inCard = false
    static var belowCard: CGFloat { min(HomeIndicator.height, PadPanes.cardMargin.side) }
    /// Another screen is over this one, or was and its keyboard is still going away.
    @State private var covered = false

    func body(content: Content) -> some View {
        let _ = KeyboardUp.shared
        content
            .ignoresSafeArea(!on ? [] : inCard ? .all : covered || over ? .keyboard : [], edges: .bottom)
            .onDisappear { covered = true }
            .onAppear { if !KeyboardUp.shared.now { covered = false } }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in covered = false }
            // Gone with its keyboard still up: that goes too. (Or this one's own field takes it.)
            .onChange(of: over) { _, now in covered = !now && !takes && KeyboardUp.shared.now }
    }
}

#if DEBUG
/// The highest a list's add bar has been with a keyboard up: touch tests read it
/// ("add-bar-highest": its bottom, in points from the top; "bottom" when no keyboard has moved it)
/// to prove another screen's keyboard doesn't lift it, also during a swipe.
@MainActor @Observable final class AddBarPlace {
    static let shared = AddBarPlace()
    var highest: Int?
    func moved(to y: CGFloat) {
        guard KeyboardUp.shared.now, Int(y) < highest ?? .max else { return }
        highest = Int(y)
    }

    struct Reader: View {
        var body: some View {
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier("add-bar-highest")
                .accessibilityValue(AddBarPlace.shared.highest.map { String($0) } ?? "bottom")
                .allowsHitTesting(false)
        }
    }
}

/// How many times the keyboard has gone away since launch: touch tests read it
/// ("keyboard-hides") to prove the keyboard stayed up, even for a moment.
struct KeyboardHides: View {
    @State private var count = 0

    var body: some View {
        Color.clear.frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityIdentifier("keyboard-hides")
            .accessibilityValue("\(count)")
            .allowsHitTesting(false)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
                if Self.leavesTheScreen(note) { count += 1 }
            }
    }

    /// The keyboard going off the screen, bar and all. Keys typed on a hardware keyboard (as
    /// UI tests type) hide only the keys, the bar staying where it was: that's not going down.
    static func leavesTheScreen(_ note: Notification) -> Bool {
        guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first
        else { return true }
        return end.minY >= window.screen.bounds.height
    }
}

/// How many times views have drawn (their bodies run), by name: touch tests read it
/// ("draws", e.g. "detail=3 page=4") to prove scrolling doesn't redraw what didn't change.
/// Shown once the drawing is done (only this element observes it: showing it redraws nothing else).
@MainActor @Observable final class DrawCounts {
    static let shared = DrawCounts()
    @ObservationIgnored var counts: [String: Int] = [:]
    @ObservationIgnored var showing = false
    var shown = ""
}

struct Draws: View {
    @MainActor static func count(_ name: String) {
        let c = DrawCounts.shared
        c.counts[name, default: 0] += 1
        guard !c.showing else { return }
        c.showing = true
        Task { @MainActor in
            c.showing = false
            c.shown = c.counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            if QueryProfile.enabled {
                let sql = QueryProfile.totals
                c.shown += " sql=\(sql.count) sql-ms=\(Int(sql.milliseconds.rounded()))"
            }
        }
    }

    var body: some View {
        Color.clear.frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityIdentifier("draws")
            .accessibilityValue(DrawCounts.shared.shown)
            .allowsHitTesting(false)
    }
}
#endif

/// The home bar's sync indicator. It reads the sync itself, so a sync (each save starts one) draws this again
/// and not the whole home screen.
struct SyncToolbarItem: ToolbarContent {
    let session: Session

    var body: some ToolbarContent {
        if let sync = session.syncIndicator {
            // Just the icon: no glass behind it, as your picture beside it.
            ToolbarItem(placement: .topBarLeading) { SyncIndicatorView(indicator: sync, color: session.swatch.fgSecondary) }
                .sharedBackgroundVisibility(.hidden)
        }
    }
}

/// The home bar's sync status: arrows turning while it syncs; Offline (only when the server
/// can't be reached), Couldn't sync, or the server's limit, its reason on a tap.
struct SyncIndicatorView: View {
    let indicator: SyncIndicator
    let color: Color
    @State private var explaining = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button { explaining = indicator != .syncing } label: {
            // Our drawing isn't a symbol, so it's turned here: once in 1.2 seconds, by the clock.
            let turning = indicator == .syncing && !reduceMotion
            TimelineView(.animation(paused: !turning)) { time in
                let turn = time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2
                WxImage(indicator.symbol).foregroundStyle(color).rotationEffect(.degrees(turning ? turn * 360 : 0))
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("syncIndicator")
        .accessibilityLabel(label)
        .alert(label, isPresented: $explaining) { Button("OK", role: .cancel) {} } message: { Text(reason) }
    }

    var label: String {
        switch indicator {
        case .syncing: String(localized: "Syncing…")
        case .offline: String(localized: "Offline")
        case .couldntSync: String(localized: "Couldn't sync")
        case .limited: String(localized: "Waiting to sync")
        }
    }

    var reason: String {
        switch indicator {
        case .syncing: ""
        case .offline(let why), .couldntSync(let why), .limited(let why): why
        }
    }
}

/// The add field's link, before it's added: its page's picture, title and site (read on the
/// phone, kept by address as link items' previews are). Drawn for the address it's given:
/// a preview read for an earlier address isn't shown.
struct AddLinkCard: View {
    let address: String
    let swatch: Swatch
    @State private var loaded: (address: String, preview: LinkPreview, image: UIImage?)?

    var body: some View {
        let shown = loaded?.address == address ? loaded : nil
        HStack(spacing: 10) {
            Group {
                if let image = shown?.image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(icon: "link").foregroundStyle(swatch.fgSecondary)
                }
            }
            .frame(width: 44, height: 44)
            .background(swatch.bgBase)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(shown?.preview.title ?? (shown == nil ? String(localized: "Reading the page…") : LinkRecord.shortAddress(address)))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(swatch.fgPrimary).lineLimit(1)
                Text(URL(string: address)?.host() ?? address).font(.footnote).foregroundStyle(swatch.fgSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("add-link-card")
        .task(id: address) {
            // After a pause in typing (not a page read for every letter of an address).
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let found = await LinkPreviews.shared.preview(address)
            guard !Task.isCancelled else { return }
            loaded = (address, found.preview, found.image.flatMap { UIImage(contentsOfFile: $0.path) })
        }
    }
}

/// The two people on a shared list's or folder's row (WxCore ShareMark): tapping them opens the
/// Share sheet (their own button, so the row around it still opens the list).
struct SharedMark: View {
    @CurrentSession var session
    @Environment(\.homeRowOpen) private var open
    let mark: ShareMark
    let share: (() -> Void)?

    var body: some View {
        let icon = Image(WxIcon.asset(ShareMark.symbol) ?? "").resizable().frame(width: .iconMeta, height: .iconMeta).foregroundStyle(open ? session.swatch.navCount : session.swatch.fgSecondary)
        if let share {
            Button(action: share) { icon.frame(width: 32, height: 32).contentShape(Rectangle()) }
                .buttonStyle(.borderless)
                .padding(.vertical, -6)
                // They end 12 before the count: 8 of the button's room and 1 of the drawing's, 8 between, 5 back.
                .padding(.trailing, -5)
                .accessibilityLabel("Share")
                .accessibilityValue(mark.label)
        } else {
            icon.accessibilityLabel(mark.label)
        }
    }
}

/// An iPad's, beside the name of a list nobody else is on, as on the Mac: opens Share. (A phone has it in the list's ⋯.)
/// The list's chat, opened, goes over it.
struct ShareListButton: View {
    @CurrentSession var session
    let listID: String
    let motion: ChatMotion

    var body: some View {
        let swatch = session.swatch
        Button { session.sharing = .list(listID) } label: {
            HStack(spacing: 6) {
                WxImage("person.badge.plus", size: .icon)
                Text("Share").font(.system(size: 15))
            }
            .foregroundStyle(swatch.fgSecondary)
            .padding(.leading, 10).padding(.trailing, 15)
            .frame(height: FloatingChat.pad.button)
            .background(swatch.bgRaised, in: Capsule())
            .fixedSize()
            .contentShape(Capsule().inset(by: -4))
        }
        .buttonStyle(PressScale())
        .opacity(motion.active ? 0 : 1)
        .accessibilityLabel("Share")
        .accessibilityIdentifier("share-list")
    }
}

/// Who's on a list that has no chat, beside its name: a tap opens its sharing. (One with a chat has ChatButton.)
struct PeopleButton: View {
    @CurrentSession var session
    let list: String?
    let people: [ListPeople.Person]
    let swatch: Swatch

    var body: some View {
        Button { if let list { session.sharing = .list(list) } } label: {
            ListPeopleRow(people: people, swatch: swatch, most: 4).fixedSize()
                .frame(height: ListPeopleRow.size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows who it's shared with")
    }
}
