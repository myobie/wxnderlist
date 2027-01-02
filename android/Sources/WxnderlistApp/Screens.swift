import SkipKit
import SwiftUI
import WxCore

extension View {
    /// Text fields without Material's inner padding (Android only; the Apple build has none to take away).
    func tightTextFields() -> some View {
        #if os(Android)
        return textFieldContentPadding(top: 6, leading: 0, bottom: 6, trailing: 0)
        #else
        return self
        #endif
    }
}

/// Signed in: your lists. Signed out: the sign-in screen.
struct AppRoot: View {
    @State var model = AppModel.shared
    @Environment(\.colorScheme) var deviceScheme
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.openURL) var openURL

    var body: some View {
        // Read here, not inside Group's closure, so Skip redraws when it changes.
        let session = model.session
        let _ = (model.pendingLink, model.linkProblem, model.askName)
        // The account's theme (WxCore's Appearance), light or dark as its setting says.
        let look = session?.appearance ?? Appearance.default
        let colors = look.colors(systemDark: deviceScheme == .dark)
        Group {
            // Each its own identity: Compose keeps a navigation stack by its place, so without
            // these the sign-in screen would keep the screens pushed before signing out.
            if let session {
                ListsScreen(session: session, signOut: { model.signOut() }).id("account:" + session.account.userID)
            } else {
                SignInScreen(model: model, colors: colors).id("signed-out")
            }
        }
        .tint(Color(css: colors.buttons))
        // Text fields drawn plain, as on the iPhone: Material's outline only where a screen draws one.
        .textFieldStyle(.plain)
        // Without Material's inner padding too: a field's text starts where its row's text does.
        .tightTextFields()
        // The device's light or dark, for the views that draw from the session's colours.
        .onAppear { connect(session) }
        .onChange(of: deviceScheme) { _, new in session?.systemDark = new == .dark }
        .onChange(of: session?.account.userID) { _, _ in connect(session) }
        // In the background, others see this copy as idle on the list it has open.
        .onChange(of: scenePhase) { _, phase in session?.setIdle(phase != .active) }
        .preferredColorScheme(look.mode == .system ? nil : (colors.dark ? .dark : .light))
        .onOpenURL { model.open($0) }
        // A sign-in link: what WxCore's SignInLinkQuestion asks, always before signing in.
        .alert(model.pendingLink?.question.title ?? "", isPresented: Binding(get: { model.pendingLink != nil }, set: { if !$0 { model.pendingLink = nil } })) {
            if let pending = model.pendingLink {
                if let button = pending.question.button {
                    Button(button, role: pending.question.destructive ? .destructive : nil) { model.useLink(pending) }
                    Button("Cancel", role: .cancel) { model.pendingLink = nil }
                } else {
                    Button("OK", role: .cancel) { model.pendingLink = nil }
                }
            }
        } message: {
            Text(model.pendingLink?.question.message ?? "")
        }
        .alert("Couldn't Sign In", isPresented: Binding(get: { model.linkProblem != nil }, set: { if !$0 { model.linkProblem = nil } })) {
            Button("OK", role: .cancel) { model.linkProblem = nil }
        } message: {
            Text(model.linkProblem ?? "")
        }
        // A new account: its name, once.
        .sheet(isPresented: Binding(get: { model.askName != nil }, set: { if !$0 { model.askName = nil } })) {
            let guess = model.askName
            NameSheet(title: "What's Your Name?", initial: guess ?? "") { model.saveName(typed: $0, guess: guess) }
        }
    }
}

extension AppRoot {
    /// What the session needs from the screen: whether the device is dark, and how to open an address.
    func connect(_ session: Session?) {
        guard let session else { return }
        session.systemDark = deviceScheme == .dark
        let open = openURL
        session.opener = { open($0) }
        model.addWaiting(to: session)
    }
}

/// An email, then the code the server emails, laid out as the iPhone's: the name, what it is,
/// the email field and its button, then the Terms, and another server's address if wanted.
struct SignInScreen: View {
    let model: AppModel
    /// The default theme's colours, light or dark as the phone is (no account yet).
    let colors: ColorSet.Colors
    @State var server = ServerChoice.productionURL
    @State var otherServer = false
    @State var email = ""
    @State var code = ""
    @State var codeSent = false
    @State var working = false
    @State var problem: String?
    @State var options: SignInOptions?

    var body: some View {
        let ready = !working && !email.isEmpty && (!codeSent || !code.isEmpty)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Wxnderlist").font(.largeTitle.bold()).foregroundStyle(Color(css: colors.title))
                    .padding(.top, 48)
                Text(SignInText.tagline).foregroundStyle(Color(css: colors.fgSecondary)).padding(.horizontal, 4)
                field("Email", text: $email)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if codeSent {
                    field("Code from the email", text: $code).keyboardType(.numberPad)
                    note("A code from Add a Device on another phone or computer works too.")
                } else {
                    note(options?.newAccounts == false ? SignInText.askToBeAdded : SignInText.newHere)
                }
                if let problem { Text(problem).font(.footnote).foregroundStyle(Color(css: colors.fgDanger)).padding(.horizontal, 4) }
                Button { go() } label: {
                    Text(codeSent ? SignInText.codeButton : SignInText.emailButton)
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundStyle(Color(css: ready ? colors.onSolid : colors.fgTertiary))
                        .background(Color(css: ready ? colors.solidBase : colors.fillBase))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!ready)
                if options?.tryIt == true {
                    Button {
                        working = true
                        problem = nil
                        Task {
                            do { try await model.tryWithoutAccount(server: server) } catch { problem = UserFacingError.words(for: error) }
                            working = false
                        }
                    } label: {
                        Text("Try It Without an Account").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .disabled(working)
                    note("Keep your lists later by adding your email in Settings.")
                }
                if server == ServerChoice.productionURL {
                    HStack(spacing: 0) {
                        Text("By continuing, you agree to our ")
                        Link(SignInText.terms, destination: URL(string: SignInText.termsURL)!).foregroundStyle(Color(css: colors.link))
                        Text(".")
                    }
                    .font(.footnote).foregroundStyle(Color(css: colors.fgSecondary)).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 24).padding(.horizontal, 4)
                    HStack(spacing: 0) {
                        Text("Our ")
                        Link(SignInText.privacy, destination: URL(string: SignInText.privacyURL)!).foregroundStyle(Color(css: colors.link))
                        Text(" says what we do with your data.")
                    }
                    .font(.footnote).foregroundStyle(Color(css: colors.fgSecondary)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                }
                if otherServer {
                    field(SignInText.serverExample, text: $server)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.top, 24)
                    Button(SignInText.useOurs) { server = ServerChoice.productionURL; otherServer = false }
                        .frame(maxWidth: .infinity)
                } else {
                    Button(SignInText.otherServer) { otherServer = true; server = "" }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 24)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
        }
        .background(Color(css: colors.bgBase).ignoresSafeArea())
        .onAppear {
            guard model.anotherServer else { return }
            model.anotherServer = false
            otherServer = true
            server = ""
        }
        .task(id: server) { options = await model.options(server: server) }
    }

    /// A field as the iPhone draws it: a white capsule.
    func field(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .padding(.horizontal, 20)
            .frame(minHeight: 52)
            .background(Color(css: colors.bgRaised))
            .clipShape(Capsule())
    }

    func note(_ words: String) -> some View {
        Text(words).font(.footnote).foregroundStyle(Color(css: colors.fgSecondary)).padding(.horizontal, 4)
    }

    func go() {
        working = true
        problem = nil
        Task {
            do {
                if codeSent {
                    try await model.signIn(server: server, email: email, code: code)
                } else {
                    if let devCode = try await model.sendCode(server: server, email: email) { code = devCode }
                    codeSent = true
                }
            } catch {
                problem = UserFacingError.words(for: error)
            }
            working = false
        }
    }
}

/// Home: the Inbox and the smart lists the settings show, then your lists and folders
/// in the sidebar's order, with open counts (as on the iPhone).
struct ListsScreen: View {
    let session: Session
    let signOut: () -> Void
    @State var naming: Naming?
    @State var joinProblem: String?
    @State var query = ""
    /// Folders closed on this screen (open unless closed).
    @State var closed: Set<String> = []
    /// A list held and dragged among the top-level lists and folders (their ids), and how far it's gone.
    @State var dragging: (id: String, items: [String], drag: RowDrag)?
    /// Each Home row's drawn height, for where a dragged list lands.
    @State var heights = RowHeights()
    @State var width = 0.0
    @Environment(\.verticalSizeClass) var tall

    var body: some View {
        // Every view that draws from the session reads `version` in its body, so Skip
        // redraws it on every store change: a read inside a method of the session isn't seen.
        let _ = session.version
        // A tablet, or a phone that folds, open: the lists (or a list) on the left, the open to-do on the
        // right (WxCore SideBySide). The left's stack is always the first view here, so opening and
        // folding the phone keep it.
        HStack(spacing: 0) {
            home.frame(width: session.beside ? leftWidth : nil)
            if session.beside {
                Rectangle().fill(Color(css: session.colors.borderBase)).frame(width: 1).ignoresSafeArea()
                RightHalf(session: session)
            }
        }
        .background(Color(css: session.colors.bgBase))
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { width = $0; fit() }
        .onChange(of: tall) { _, _ in fit() }
        // Out here, not on Home inside its stack: there they don't show while a list is over it.
        .sheet(item: Binding(get: { session.asking }, set: { session.asking = $0 })) { ask in
            RowAskSheet(session: session, ask: ask)
        }
        .sheet(item: Binding(get: { session.reporting }, set: { session.reporting = $0 })) { item in
            ReportSheet(session: session, prompt: item.prompt)
        }
        // A list's ⋯ asks for these. Hung on the button itself, they left it in the middle of the bar.
        .sheet(isPresented: Binding(get: { session.renamingList != nil }, set: { if !$0 { session.renamingList = nil } })) {
            if let list = session.renamingList.flatMap({ session.list($0) }) {
                NameSheet(title: "Rename List", initial: list.title) { session.renameList(list.id, $0) }
            }
        }
        .fullScreenCover(isPresented: Binding(get: { session.sharingList != nil }, set: { if !$0 { session.sharingList = nil } })) {
            if let id = session.sharingList { ShareSheet(session: session, target: .list(id)) }
        }
        .modifier(SearchPrompts(session: session))
        .chatAsks(session)
        .alert("Move the list?", isPresented: Binding(get: { session.sharedMove != nil }, set: { if !$0 { session.sharedMove = nil } })) {
            // Taken before the tap: Skip closes the alert (which clears it) before it runs the button.
            let move = session.sharedMove
            Button("Move") { if let move { session.moveToSharedFolder(move) } }
            Button("Cancel", role: .cancel) { session.sharedMove = nil }
        } message: {
            Text(session.sharedMove?.message ?? "")
        }
    }

    /// Halves meet at the fold; a tablet's list takes less, and the to-do the rest.
    var leftWidth: Double { halves ? width / 2 : max(SideBySide.narrowest, width * 0.38) }
    var halves: Bool { width < 1000 }

    /// Room for both? (The height class, not the height: the keyboard must not fold it.)
    func fit() {
        let beside = SideBySide.shows(width: width, tall: tall != .compact)
        session.setBeside(beside, roomy: beside && !halves)
    }

    @ViewBuilder var home: some View {
        let _ = session.version
        let counts = session.openCounts()
        NavigationStack(path: Binding(get: { session.path }, set: { session.path = $0 })) {
            let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
            Group {
            if searching {
                SearchResults(session: session, query: $query)
            } else {
            List {
                // Invitations lead the first section: an empty section of their own still takes room in Skip's List.
                let invitations = session.invitations()
                Section {
                    ForEach(invitations) { InvitationRow(session: session, invitation: $0).themedRow(session) }
                    if let inbox = session.inbox {
                        NavigationLink(value: Place.list(inbox.id)) {
                            HomeRow(symbol: "tray", title: "Inbox", count: counts[inbox.id] ?? 0, tint: Color(css: session.colors.navIcon))
                        }
                        .themedRow(session)
                    }
                    ForEach(session.smartLists(), id: \.0.rawValue) { kind, count in
                        NavigationLink(value: Place.smart(kind.rawValue)) {
                            HomeRow(symbol: kind.symbol, title: kind.title, count: kind == .completed ? 0 : count, tint: Color(css: session.colors.navIcon))
                        }
                        .contextMenu { Button("Edit What It Shows…") { session.editQuery(.smart(kind.rawValue), open: true) } }
                        .themedRow(session)
                    }
                    // The searches you kept, as on the Mac: an emoji first in the name is its icon.
                    ForEach(session.savedSearches(), id: \.search.id) { search, count in
                        NavigationLink(value: Place.saved(search.id)) {
                            HomeRow(symbol: "magnifyingglass", title: search.name, count: count, emoji: search.emoji, tint: Color(css: session.colors.navIcon))
                        }
                        .contextMenu {
                            Button("Edit What It Shows…") { session.editQuery(.saved(search.id), open: true) }
                            Button("Rename…") { session.namingSearch = .rename(search.id) }
                            Button("Delete Saved Search…", role: .destructive) { session.deletingSearch = search }
                        }
                        .themedRow(session)
                    }
                }
                Section {
                    let marks = session.shareMarks()
                    let items = session.sidebar()
                    ForEach(homeRows(shown(items)), id: \.id) { row in
                        switch row {
                        case .list(let l):
                            draggable(HomeListLink(session: session, list: l, count: counts[l.id] ?? 0, shared: marks[l.id], tint: Color(css: session.colors.navIcon)),
                                      id: "list:" + l.id, items: items).themedRow(session)
                        case .child(let l):
                            HomeListLink(session: session, list: l, count: counts[l.id] ?? 0, shared: marks[l.id], tint: Color(css: session.colors.navIcon), inFolder: true).padding(.leading, 20)
                                .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { heights.of["child:" + l.id] = $0 }
                                .themedRow(session)
                        case .folder(let item, let title):
                            FolderRow(session: session, item: item, title: title, closed: $closed)
                                .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { heights.of[item.id] = $0 }
                                .themedRow(session)
                        }
                    }
                } header: {
                    Text("Lists").font(.subheadline).fontWeight(.semibold).textCase(nil)
                        .foregroundStyle(Color(css: session.colors.fgSecondary))
                }
                if let words = session.syncWords {
                    Section { Text(words).font(.footnote).foregroundStyle(.secondary).themedRow(session) }
                }
            }
            }
            }
            .themed(session)
            .navigationTitle(session.myName)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    ToastBar(session: session)
                    VStack(spacing: 0) { HomeOffers(session: session, query: $query) }
                    SearchField(session: session, query: $query)
                }
            }
            .navigationDestination(for: Place.self) { place in
                ListScreen(session: session, place: place)
            }
            .navigationDestination(for: TaskRoute.self) { route in
                TaskScreen(session: session, taskID: route.id, from: route.from)
            }
            .navigationDestination(for: TagRoute.self) { route in
                TagScreen(session: session, tag: route.tag)
            }
            .navigationDestination(for: Session.HistorySubject.self) { subject in
                HistoryScreen(session: session, subject: subject)
            }
            .navigationDestination(for: ActivityRoute.self) { _ in
                ActivityScreen(session: session)
            }
            .navigationDestination(for: SettingsRoute.self) { _ in
                SettingsScreen(session: session, signOut: signOut)
            }
            .toolbar {
                // As on the iPhone: your picture on the left (Settings), Activity and + together on the right.
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink(value: SettingsRoute()) { PersonDot(session: session, userID: session.me, size: 40) }
                        .accessibilityLabel(Text("Settings"))
                }
                ToolbarItem(placement: .primaryAction) {
                    HStack(spacing: 4) {
                        NavigationLink(value: ActivityRoute()) {
                            WxImage(session.unreadActivity > 0 ? "bell.badge.fill" : "bell", size: 24)
                                .foregroundStyle(Color(css: session.unreadActivity > 0 ? session.colors.solidBase : session.colors.buttons))
                                .frame(width: 44, height: 40)
                        }
                        .accessibilityLabel(Text(session.unreadActivity > 0 ? "Activity, \(session.unreadActivity) new" : "Activity"))
                        Menu {
                            Button("New List") { naming = .newList }
                            Button("New Folder") { naming = .newFolder }
                            Button("New Shared Folder") { naming = .newSharedFolder }
                            Divider()
                            Button("Sort Lists A–Z") { session.sortListsAlphabetically() }
                            Button("Join with Invite Link…") { naming = .join }
                        } label: {
                            WxImage("plus", size: 24).foregroundStyle(Color(css: session.colors.buttons)).frame(width: 44, height: 40)
                        }
                    }
                    .padding(.horizontal, 4)
                    .background(Capsule().fill(Color(css: session.colors.bgRaised)))
                    .overlay(Capsule().stroke(Color(css: session.colors.borderSubtle), lineWidth: 0.5))
                }
            }
            .sheet(item: $naming) { what in
                NameSheet(title: what.title, initial: "", placeholder: what == .join ? "Paste the link someone sent you" : "Name") { name in
                    switch what {
                    case .newList: session.newList(name)
                    case .newFolder: session.newFolder(name)
                    case .newSharedFolder: session.newSharedFolder(name)
                    case .join: Task { joinProblem = await session.join(inviteLink: name) }
                    }
                }
            }
            .alert("Couldn't Join", isPresented: Binding(get: { joinProblem != nil }, set: { if !$0 { joinProblem = nil } })) {
                Button("OK", role: .cancel) { joinProblem = nil }
            } message: {
                Text(joinProblem ?? "")
            }
        }
        .slidingScreens()
    }
}

/// One row under "Lists": a list, a folder, or a list in an open folder. One flat
/// array, drawn by one ForEach (Skip doesn't draw a ForEach inside another in a List).
enum SidebarRow: Identifiable {
    case list(ListRecord)
    case folder(Store.SidebarItem, String)
    case child(ListRecord)

    var id: String {
        switch self {
        case .list(let l): "list:" + l.id
        case .folder(let item, _): item.id
        case .child(let l): "child:" + l.id
        }
    }
}

extension ListsScreen {
    /// How tall a top-level item is drawn: a folder with the lists open under it.
    func height(_ item: Store.SidebarItem) -> Double {
        homeRows([item]).map { heights.of[$0.id] ?? 52 }.reduce(0, +)
    }

    /// The top-level items in the order a drag shows them: the held list where it would land.
    func shown(_ items: [Store.SidebarItem]) -> [Store.SidebarItem] {
        guard let dragging, dragging.items == items.map(\.id),
              let move = dragging.drag.move(heights: items.map(height)) else { return items }
        var moved = items
        moved.move(fromOffsets: move.from, toOffset: move.to)
        return moved
    }

    /// A top-level list on Home: hold, then drag it among the lists and folders (as the list rows do,
    /// WxCore RowDrag). Folders keep their long-press menu; lists in a folder stay where they are.
    func draggable(_ link: HomeListLink, id rowID: String, items: [Store.SidebarItem]) -> some View {
        let id = items.first { if case .list(let l, _) = $0 { "list:" + l.id == rowID } else { false } }?.id
        let held = id != nil && dragging?.id == id
        var link = link
        link.drag = RowDragHandlers(onStart: {
            guard let id, let index = items.firstIndex(where: { $0.id == id }) else { return }
            dragging = (id, items.map(\.id), RowDrag(index: index, distance: 0))
        }, onMove: { distance in
            guard let current = dragging, current.id == id else { return }
            dragging = (current.id, current.items, RowDrag(index: current.drag.index, distance: distance))
        }, onEnd: { ended in
            guard let current = dragging, current.id == id else { return }
            if ended, current.items == items.map(\.id), let move = current.drag.move(heights: items.map(height)),
               let from = move.from.first {
                session.moveInSidebar(items, from: from, to: move.to)
            }
            dragging = nil
        })
        return link
            .background(held ? Color(css: session.colors.solidBase).opacity(0.18) : Color.clear)
            .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { heights.of[rowID] = $0 }
    }

    func homeRows(_ items: [Store.SidebarItem]) -> [SidebarRow] {
        var rows: [SidebarRow] = []
        for item in items {
            switch item {
            case .list(let l, _):
                rows.append(.list(l))
            case .privateFolder(let f, let lists):
                rows.append(.folder(item, f.title))
                if !closed.contains(item.id) { rows += lists.map { .child($0) } }
            case .sharedFolder(let f, _, let lists):
                rows.append(.folder(item, f.title))
                if !closed.contains(item.id) { rows += lists.map { .child($0) } }
            }
        }
        return rows
    }
}

/// What the name sheet makes.
enum Naming: String, Identifiable {
    case newList, newFolder, newSharedFolder, join
    var id: String { rawValue }
    var title: String {
        switch self {
        case .newList: "New List"
        case .newFolder: "New Folder"
        case .newSharedFolder: "New Shared Folder"
        case .join: "Join with Invite Link"
        }
    }
}

/// Asks for a name: a list's or folder's, new or renamed.
struct NameSheet: View {
    let title: String
    let initial: String
    var placeholder = "Name"
    let done: (String) -> Void
    @State var name = ""
    @FocusState var focused: Bool
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField(placeholder, text: $name)
                    .focused($focused)
                    .submits { finish() }
                    .themedRowIfSignedIn()
            }
            .themedIfSignedIn()
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { finish() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { name = initial; focused = true }
        }
    }

    func finish() {
        done(name)
        dismiss()
    }
}

/// A folder's row: a chevron that opens or closes it, and its menu.
struct FolderRow: View {
    let session: Session
    let item: Store.SidebarItem
    let title: String
    @Binding var closed: Set<String>
    @State var renaming = false
    @State var addingList = false
    @State var sharing = false
    @State var confirming: String?

    /// A private folder is mine; a shared one only its owner renames.
    var canRename: Bool {
        if case .sharedFolder(_, let fm, _) = item { return fm.role == "owner" }
        return true
    }

    var body: some View {
        let _ = session.version
        let open = !closed.contains(item.id)
        Button {
            if open { closed.insert(item.id) } else { closed.remove(item.id) }
        } label: {
            HStack {
                Image(systemName: open ? "chevron.down" : "chevron.right").frame(width: 28)
                Text(title).fontWeight(.semibold).lineLimit(1)
                Spacer()
                // With other people in a shared folder (WxCore ShareMark).
                if case .sharedFolder(let f, _, _) = item, let mark = session.shareMarks()[f.id] { ShareMarkView(mark: mark) }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if canRename { Button("Rename…") { renaming = true } }
            if case .privateFolder(let f, _) = item {
                Button("New List in Folder") { addingList = true }
                Button("Share Folder") { session.shareFolder(f.id) }
                Button("Delete Folder", role: .destructive) { session.deleteFolder(f.id) }
            }
            if case .sharedFolder(_, let fm, _) = item {
                // Adding a list to a shared folder takes write access to it (the server's rule).
                if Roles.can(fm.role, accepted: fm.isAccepted, "write_tasks") {
                    Button("New List in Folder") { addingList = true }
                }
                Button("Share…") { sharing = true }
                if fm.role == "owner" {
                    Button("Delete Folder and Its Lists", role: .destructive) { confirming = "delete" }
                } else {
                    Button("Leave Folder", role: .destructive) { confirming = "leave" }
                }
            }
        }
        .fullScreenCover(isPresented: $sharing) {
            if case .sharedFolder(let f, _, _) = item { ShareSheet(session: session, target: .folder(f.id)) }
        }
        .alert(confirming == "delete" ? "Delete “\(title)” and every list in it?" : "Leave “\(title)”?",
               isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            Button(confirming == "delete" ? "Delete" : "Leave", role: .destructive) {
                if case .sharedFolder(let f, let fm, _) = item {
                    if confirming == "delete" { session.deleteSharedFolder(f.id) } else { session.leaveFolder(fm.id) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirming == "delete" ? "This deletes the lists for everyone in the folder." : "You lose access to every list in it.")
        }
        .sheet(isPresented: $renaming) {
            NameSheet(title: "Rename Folder", initial: title) { session.renameFolder(item, $0) }
        }
        .sheet(isPresented: $addingList) {
            NameSheet(title: "New List", initial: "") { name in
                switch item {
                case .privateFolder(let f, _): session.newList(name, inFolder: f.id)
                case .sharedFolder(let f, _, _): session.newList(name, inFolder: f.id, shared: true)
                case .list: break
                }
            }
        }
    }
}

/// A list's row on Home, and its menu when held (the iPhone's: Rename, Duplicate, Move to Folder,
/// Share, Copy Link, then Delete or Leave).
struct HomeListLink: View {
    let session: Session
    let list: ListRecord
    let count: Int
    var shared: ShareMark? = nil
    var tint: Color = .secondary
    /// In one of my folders (shown under it).
    var inFolder = false
    /// Hold and move to drag it (Home's order); hold and let go for its menu.
    var drag: RowDragHandlers? = nil
    @State var holding = false
    @State var movingToFolder = false
    @State var movingToShared = false
    @State var renaming = false
    @State var sharing = false
    @State var confirming: ListLeaving?

    var body: some View {
        NavigationLink(value: Place.list(list.id)) {
            HomeRow(symbol: "list.bullet", title: list.sidebarName, count: count, emoji: list.emoji, tint: tint, shared: shared)
        }
        .modifier(HoldOrMenu(drag: drag, holding: $holding) { menu(sheet: false) })
        // A held row that can be dragged: its menu from the bottom (Android has no menu to open from code).
        .confirmationDialog(list.sidebarName, isPresented: $holding, titleVisibility: .visible) { menu(sheet: true) }
        .confirmationDialog("Move to Folder", isPresented: $movingToFolder) {
            ForEach(session.privateFolders(), id: \.id) { f in Button(f.title) { session.moveList(list.id, toFolder: f.id) } }
            if inFolder { Button("Out of the Folder") { session.moveList(list.id, toFolder: nil) } }
        }
        .confirmationDialog("Move to Shared Folder", isPresented: $movingToShared) { SharedFolderChoices(session: session, list: list) }
        .sheet(isPresented: $renaming) {
            NameSheet(title: "Rename List", initial: list.title) { session.renameList(list.id, $0) }
        }
        .fullScreenCover(isPresented: $sharing) {
            ShareSheet(session: session, target: .list(list.id))
        }
        .confirmationDialog(confirming.map { ListMenu.Item.leave($0).title } ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            if let confirming {
                Button(ListMenu.Item.leave(confirming).title.replacingOccurrences(of: "…", with: ""), role: .destructive) {
                    session.leave(confirming, list: list.id)
                }
            }
        }
    }

    /// The iPhone's menu. In a sheet, Move to Folder opens a second one (a sheet has no submenus).
    @ViewBuilder func menu(sheet: Bool) -> some View {
        Button("Rename…") { renaming = true }
        Button("Duplicate") { session.duplicate(list.id) }
        // A list in a shared folder stays there.
        let folders = session.privateFolders()
        if list.sharedFolderID == nil, !folders.isEmpty {
            if sheet {
                Button("Move to Folder…") { movingToFolder = true }
            } else {
                Menu("Move to Folder") {
                    ForEach(folders, id: \.id) { f in Button(f.title) { session.moveList(list.id, toFolder: f.id) } }
                    if inFolder { Button("Out of the Folder") { session.moveList(list.id, toFolder: nil) } }
                }
            }
        }
        if session.canMoveToSharedFolder(list) {
            if sheet {
                Button("Move to Shared Folder…") { movingToShared = true }
            } else {
                Menu("Move to Shared Folder") { SharedFolderChoices(session: session, list: list) }
            }
        }
        Button("Share…") { sharing = true }
        Button("Copy Link") { session.copy(WxCore.ListLink.url(for: list.id).absoluteString) }
        if let leaving = session.leaving(list) {
            Button(ListMenu.Item.leave(leaving).title, role: .destructive) { confirming = leaving }
        }
    }
}

/// What a held row does: with drag handlers, hold and move drags it and hold and let go sets
/// `holding` (its menu); without, Android's own menu opens at the row.
struct RowDragHandlers {
    let onStart: () -> Void
    let onMove: (Double) -> Void
    let onEnd: (Bool) -> Void
}

struct HoldOrMenu<Items: View>: ViewModifier {
    let drag: RowDragHandlers?
    @Binding var holding: Bool
    @ViewBuilder let items: () -> Items

    func body(content: Content) -> some View {
        if let drag {
            content.longPressDrag(onStart: drag.onStart, onMove: drag.onMove, onEnd: drag.onEnd, onHold: { holding = true })
        } else {
            content.contextMenu { items() }
        }
    }
}

struct HomeRow: View {
    let symbol: String
    let title: String
    let count: Int
    var emoji: String? = nil
    /// The icon's colour: the theme's (`navIcon`, red in Classic), as on the iPhone.
    var tint: Color = .secondary
    /// The other people in it: a mark before the count (WxCore ShareMark; nil: only you and agents).
    var shared: ShareMark? = nil

    var body: some View {
        HStack {
            if let emoji { Text(emoji).frame(width: 28) } else { WxImage(symbol, size: 24, smartList: true).foregroundStyle(tint).frame(width: 28) }
            Text(title).fontWeight(.medium).lineLimit(1).padding(.leading, 8)
            Spacer()
            if let shared { ShareMarkView(mark: shared) }
            if count > 0 { Text("\(count)").foregroundStyle(.secondary) }
        }
    }
}

/// The mark of a list or folder other people are in. One person: Skip has no picture of two.
struct ShareMarkView: View {
    let mark: ShareMark

    var body: some View {
        Image(systemName: "person.fill")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text(mark.label))
    }
}

/// An SF Symbol Skip has an Android picture for: WxCore names Apple's, and the ones
/// Android lacks become the nearest it has.

/// A list's or smart list's to-dos: open ones, then completed ones. Tap the box to complete;
/// hold a row and drag to move it (where the order is by hand), swipe it for its menu.
struct ListScreen: View {
    let session: Session
    let place: Place
    /// The row held and being dragged: its id, the rows it moves among, and how far it's gone (WxCore RowDrag).
    @State var dragging: (id: String, rows: [String], drag: RowDrag)?
    /// The row held and let go where it was: its menu shows.
    @State var asked: String?
    /// Each row's drawn height, for where a dragged row lands.
    @State var heights = RowHeights()
    /// Completed to-dos show under their heading only when asked (as on the iPhone).
    @State var showCompleted = false

    /// Share beside the name, until the list's chat is open over it (from the add field's +).
    func offersShare(_ listID: String) -> Bool {
        guard session.roomy, session.chat.open != listID, let list = session.list(listID) else { return false }
        return FloatingChat.offersShare(inbox: list.isInbox, others: session.people(inList: listID).filter { $0 != session.me }.count,
                                        invited: session.isInvited(listID))
    }

    var body: some View {
        let _ = session.version
        let _ = session.queryEdit
        let (open, done) = session.tasks(place)
        let edit = session.openQuery(place)
        // What it shows is completed: those are its rows, and not folded under Completed.
        let isCompleted: Bool = place == .smart("completed") || place.isSearch && edit?.query.pills.contains(.completed) == true
        let isList: Bool = { if case .list = place { true } else { false } }()
        let listID: String? = { if case .list(let id) = place { id } else { nil } }()
        let people = listID.map { session.people(of: $0) } ?? []
        let colors = session.colors
        // As on the iPhone: the filter pills over the rows, each row a card of its own, Completed a
        // heading that shows or hides them, and the add field at the bottom.
        List {
            if place.isSearch, open.isEmpty, done.isEmpty {
                Text(edit?.query.isEmpty == false ? EmptyState.nothingFound : EmptyState.search)
                    .font(.subheadline).fontWeight(.regular).foregroundStyle(Color(css: colors.fgSecondary)).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if let bar = session.filterBar(place) {
                FilterPills(session: session, place: place, bar: bar)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
            }
            let view = WxnderlistApp.view(place)
            let grouping = session.grouping(view)
            // Completed groups its completed ones, as the others group their open ones; nothing is dragged there.
            if let sections = session.sections(isCompleted ? done : open, by: grouping) {
                // Within a group, where its order is by position: next to its neighbours there.
                let movable = session.canReorderInGroups(place, grouping)
                // One flat list of headings and rows, as on the iPhone: Skip reads how to lay out a ForEach
                // within a ForEach from the first one, so with the first group folded (empty) no group's rows showed.
                ForEach(groupedLines(sections, view, grouping), id: \.id) { line in
                    if let task = line.task {
                        draggable(TaskLine(session: session, task: task, showList: grouping != .list && !isList, from: listID,
                                           moving: movable ? (place, line.rows) : nil, asked: $asked), id: task.id, rows: movable ? line.rows : nil)
                    } else {
                        groupHeading(line) { withAnimation { session.foldSection(view, grouping, section: line.section) } }
                    }
                }
            } else {
                let movable = session.canReorder(place)
                let rows = open.map(\.id)
                ForEach(shown(open), id: \.id) { task in
                    draggable(TaskLine(session: session, task: task, showList: !isList, from: listID, moving: movable ? (place, rows) : nil, asked: $asked),
                              id: task.id, rows: movable ? rows : nil)
                }
            }
            if !done.isEmpty, !isCompleted {
                Button { withAnimation { showCompleted.toggle() } } label: {
                    HStack(spacing: 5) {
                        Text("Completed")
                        WxImage("chevron.right.bold.16", size: 15)
                            .rotationEffect(.degrees(showCompleted ? 90 : 0))
                    }
                    .frame(maxWidth: .infinity, minHeight: 39, alignment: .leading)
                    .padding(.top, 5)
                }
                .buttonStyle(.plain)
                .font(.subheadline).fontWeight(.semibold)
                .foregroundStyle(Color(css: colors.buttons))
                .accessibilityLabel(Text("Completed"))
                .accessibilityValue(Text(showCompleted ? "Shown" : "Hidden"))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 22, bottom: 0, trailing: 16))
            }
            if isCompleted ? grouping == .ungrouped : showCompleted {
                ForEach(done, id: \.id) { task in
                    TaskLine(session: session, task: task, showList: !isList, from: listID)
                }
            }
        }
        .listStyle(.plain)
        .themed(session)
        .navigationTitle(session.title(place))
        .toolbar {
            // A shared list's people (a green ring for those looking at it now, yellow if idle), beside
            // the title as on the iPhone.
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 8) {
                    // With a chat, they're its button.
                    if let listID, session.hasChat(listID) {
                        HStack(spacing: 0) {
                            if offersShare(listID) { ShareListButton(session: session, listID: listID) }
                            ListChatButton(session: session, listID: listID)
                        }
                    } else if !people.isEmpty {
                        PeopleRow(session: session, people: people, most: 4, size: 26)
                    } else if let listID, offersShare(listID) {
                        ShareListButton(session: session, listID: listID)
                    }
                    ListMenuButton(session: session, place: place)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                ToastBar(session: session)
                if edit != nil { QueryBar(session: session, place: place) } else if !isCompleted { AddTaskField(session: session, place: place) }
            }
            // While you write in the chat, the keyboard would bring it up behind that.
            .opacity(listID != nil && session.chat.open == listID && session.chat.isWriting ? 0 : 1)
            .chatPlace(listID, "bar")
        }
        .chatPlace(listID, "pane")
        .onAppear { session.chat.follow(listID); session.onScreen = place; session.showing(list: listID, task: nil) }
        .onDisappear { if session.onScreen == place { session.onScreen = nil }; session.closed(list: listID, task: nil) }
        // Deleted here or elsewhere while it's open: back to the lists.
        .onChange(of: session.version) { _, _ in
            if case .saved(let id) = place, session.savedSearch(id) == nil { session.path = NavigationPath() }
        }
    }
}

extension ListScreen {
    /// The rows in the order a drag shows them: the held row where it would land (WxCore RowDrag).
    func shown(_ tasks: [TaskRecord]) -> [TaskRecord] {
        guard let dragging, dragging.rows == tasks.map(\.id),
              let move = dragging.drag.move(heights: dragging.rows.map { heights.of[$0] ?? 56 }) else { return tasks }
        var moved = tasks
        moved.move(fromOffsets: move.from, toOffset: move.to)
        return moved
    }

    /// A line of a grouped list: a group's heading (`task` nil), or a to-do in it among `rows`.
    struct GroupedLine: Identifiable {
        let id: String
        let section: String
        let title: String
        let folded: Bool
        let task: TaskRecord?
        let rows: [String]
    }

    /// Each group's heading and its rows; a folded group (SectionFolds) only as its heading.
    func groupedLines(_ sections: [(id: String, title: String, tasks: [TaskRecord])], _ view: GroupedView, _ grouping: Grouping) -> [GroupedLine] {
        var lines: [GroupedLine] = []
        for section in sections {
            let folded = session.folded(view, grouping, section: section.id)
            lines.append(GroupedLine(id: "heading " + section.id, section: section.id, title: section.title, folded: folded, task: nil, rows: []))
            if folded { continue }
            let rows = section.tasks.map(\.id)
            for task in shown(section.tasks) {
                lines.append(GroupedLine(id: section.id + " " + task.id, section: section.id, title: section.title, folded: false, task: task, rows: rows))
            }
        }
        return lines
    }

    /// A group's heading folds as Completed does: its chevron turns, and only the heading stays.
    func groupHeading(_ line: GroupedLine, fold: @escaping () -> Void) -> some View {
        Button(action: fold) {
            HStack(spacing: 5) {
                Text(line.title)
                WxImage("chevron.right.bold.16", size: 15)
                    .rotationEffect(.degrees(line.folded ? 0 : 90))
            }
            .frame(maxWidth: .infinity, minHeight: 39, alignment: .leading)
            .padding(.top, 5)
        }
        .buttonStyle(.plain)
        .font(.subheadline).fontWeight(.semibold)
        .foregroundStyle(Color(css: session.colors.buttons))
        .accessibilityLabel(Text(line.title))
        .accessibilityValue(Text(line.folded ? "Hidden" : "Shown"))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 22, bottom: 0, trailing: 16))
    }

    /// A row that a hold then a drag moves among `rows` (nil: it can't move). Held, it's raised and
    /// takes its place among the others as the finger passes them; letting go writes the move
    /// (as `onMove` would). Rows are drawn in cells that clip, so it changes places rather than
    /// sliding over the others.
    func draggable(_ line: TaskLine, id: String, rows: [String]?) -> some View {
        let held = dragging?.id == id
        return line
            .background(held ? Color(css: session.colors.solidBase).opacity(0.18) : Color.clear)
            .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { heights.of[id] = $0 }
            .longPressDrag(onStart: {
                guard let rows, let index = rows.firstIndex(of: id) else { return }
                session.holding = true
                dragging = (id, rows, RowDrag(index: index, distance: 0))
            }, onMove: { distance in
                guard let current = dragging, current.id == id else { return }
                dragging = (id, current.rows, RowDrag(index: current.drag.index, distance: distance))
            }, onEnd: { ended in
                session.holding = false
                guard let current = dragging, current.id == id else { return }
                // The move first, so the rows don't flick back to where they were for a frame.
                if ended, let move = current.drag.move(heights: current.rows.map { heights.of[$0] ?? 56 }) {
                    session.reorder(place, rows: current.rows, from: move.from, to: move.to)
                }
                dragging = nil
            }, onHold: {
                if rows != nil { asked = id }
            })
    }
}

func view(_ place: Place) -> GroupedView {
    switch place {
    case .list(let id): return .list(id)
    case .smart(let raw): return .smart(Store.SmartList(rawValue: raw) ?? .all)
    case .saved(let id): return .search(id)
    case .search: return .search("new")
    }
}

/// A person's picture, or their initials in a circle, with a ring when they're here (green) or
/// idle (yellow). The picture is downloaded once (WxCore FileCache, keyed by the picture).
struct PersonDot: View {
    let session: Session
    let userID: String
    var idle: Bool?
    var size: CGFloat = 30
    /// The local copy of the picture now shown, and which picture it is.
    @State var picture: URL?
    @State var pictureKey: String?

    var body: some View {
        let _ = session.version
        let colors = session.colors
        let key = session.user(userID)?.avatarKey
        ZStack {
            if let picture, pictureKey == key {
                AsyncImage(url: picture) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Circle().fill(Color(css: colors.fillBase))
                }
            } else {
                // As on the iPhone: white initials on a colour from the name.
                Text(session.initials(userID))
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: size, height: size)
                    .background(Circle().fill(Color(hue: StableHash.hue(session.name(userID)), saturation: 0.45, brightness: 0.75)))
            }
        }
            .frame(width: size, height: size)
            .clipShape(Circle())
            // While a picture isn't shown yet, each change tries again (one set here reaches the
            // server a moment later, as on the iPhone); once shown, only a new picture loads.
            .task(id: "\(userID)|\(key ?? "")|\(key != nil && pictureKey != key ? session.version : 0)") {
                guard let key, key != pictureKey, let user = session.user(userID) else { return }
                do {
                    if let url = try await FileCache.shared.avatar(user, engine: session.engine) {
                        picture = url
                        pictureKey = key
                    }
                } catch {
                    logger.error("couldn't load a picture: \(error)")
                }
            }
            .overlay(Circle().stroke(idle == nil ? Color.clear : (idle! ? Color.yellow : Color.green), lineWidth: 2.5))
            .accessibilityLabel(Text(session.name(userID) + (idle == nil ? "" : (idle! ? ", idle" : ", here"))))
    }
}

/// A tablet's, beside the name of a list nobody else is on, as on the iPad: opens Share. (A phone has it in the list's ⋯.)
struct ShareListButton: View {
    let session: Session
    let listID: String

    var body: some View {
        let _ = session.version
        Button { session.sharingList = listID } label: {
            HStack(spacing: 6) {
                WxImage("person.badge.plus", size: 20)
                Text("Share").font(.system(size: 15)).lineLimit(1)
            }
            .foregroundStyle(Color(css: session.colors.fgSecondary))
            .padding(.leading, 10).padding(.trailing, 15)
            .frame(height: FloatingChat.pad.button)
            .background(Color(css: session.colors.bgRaised), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Share"))
        .accessibilityIdentifier("share-list")
    }
}

/// The people of a shared list, those here first (ListPeople on the iPhone); "+N" past eight.
struct PeopleRow: View {
    let session: Session
    let people: [(userID: String, idle: Bool?)]
    var most = 8
    var size: CGFloat = 30

    var body: some View {
        let shown = Array(people.prefix(most))
        HStack(spacing: -4) {
            ForEach(shown, id: \.userID) { p in
                // An agent: its colour, as on its rows.
                if let agent = session.store.agentFace(for: p.userID) {
                    AgentDot(session: session, color: agent.color, size: size).accessibilityLabel(Text(agent.label))
                } else {
                    PersonDot(session: session, userID: p.userID, idle: p.idle, size: size)
                }
            }
            if people.count > shown.count { Text("+\(people.count - shown.count)").font(.caption).foregroundStyle(.secondary).padding(.leading, 8) }
        }
    }
}

/// The filter pills above a list (WxCore ItemFilter.Bar): tags, then kinds. A picked one stands
/// alone after a × that clears it, with what narrows it once more beside it.
struct FilterPills: View {
    let session: Session
    let place: Place
    let bar: ItemFilter.Bar

    var body: some View {
        let _ = session.version
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if bar.clears {
                    Button { session.pick(.all, in: place) } label: {
                        WxImage("xmark", size: 20).foregroundStyle(Color(css: colors.fgSecondary))
                            .frame(width: 32, height: 32)
                            .background(Color(css: colors.fillBase))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show everything")
                }
                ForEach(bar.pills, id: \.filter.id) { pill in
                    Button { session.pick(pill.pick, in: place) } label: { label(pill) }
                        .buttonStyle(.plain)
                }
            }
        }
    }

    var colors: ColorSet.Colors { session.colors }

    func label(_ pill: ItemFilter.Pill) -> some View {
        Text(pill.label)
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(pill.on ? Color(css: colors.onFilterOn) : Color(css: colors.fgPrimary))
            .background(pill.on ? Color(css: colors.filterOn) : Color(css: colors.fillBase))
            .clipShape(Capsule())
    }
}

/// Opens a to-do's detail.
struct TaskRoute: Hashable {
    let id: String
    /// The list whose screen it's opened from (nil: a smart list, a search or somewhere else).
    var from: String? = nil
}

/// Rows' drawn heights, for where a dragged one lands. Not observed: measuring a row draws nothing again.
@MainActor final class RowHeights {
    var of: [String: Double] = [:]
}

/// A to-do's row, from WxCore's TaskRowContent as on the iPhone: the circle, the title,
/// then the list's name (in smart lists), the due date, subtasks done, comments and the star.
/// Tap the circle to complete, the row to open it; hold it for its menu.
struct TaskLine: View {
    let session: Session
    let task: TaskRecord
    var showList = false
    /// The list whose screen it's on (TaskRoute).
    var from: String? = nil
    /// Where it can be dragged: the place and the ids it moves among, in their drawn order. A long
    /// press drags it there; let go without moving, or swiped, it shows its menu (which has Move Up and Move Down).
    var moving: (place: Place, rows: [String])? = nil
    /// The row whose menu a hold asked for.
    var asked: Binding<String?>? = nil
    @State var showingMenu = false
    @Environment(\.openURL) var openURL

    var body: some View {
        let _ = session.version
        if moving == nil {
            line.contextMenu { items }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) { swipeButtons }
                .confirmationDialog(task.title, isPresented: $showingMenu) { items }
        } else {
            line.swipeActions(edge: .trailing, allowsFullSwipe: false) { swipeButtons }
                .confirmationDialog(task.title, isPresented: Binding(get: { showingMenu || asked?.wrappedValue == task.id },
                                                                     set: { if !$0 { showingMenu = false; asked?.wrappedValue = nil } })) { items }
        }
    }

    @ViewBuilder var swipeButtons: some View {
        Button("Delete", role: .destructive) { session.delete(task.id) }.tint(Color(css: session.colors.fgDanger))
        Button("More") { showingMenu = true }.tint(Color(css: session.colors.fgTertiary))
    }

    /// The iPhone's row (TaskRow): a 44 card of its own, radius 12, 2 from the next; the box, the title
    /// on one line with the list's name after it, then icons and counts (WxCore RowIndicator), the
    /// star or ribbon at the right.
    /// A to-do's is drawn in Kotlin in one go; a page's, link's or file's, with its own tile, here.
    @ViewBuilder var line: some View {
        if task.kind == .todo {
            let row = session.row(task, showList: showList)
            TaskRowView(spec: TaskRowSpec.make(session, task, row), palette: TaskRowSpec.palette(session.colors, done: task.completed)) { what in
                // The finger that held the row let go: that's its menu, or its new place.
                if session.holding { return }
                switch what {
                case "box": session.setCompleted(task.id, !task.completed)
                case "star": session.setStarred(task.id, !task.starred)
                case "open": session.open(TaskRoute(id: task.id, from: from))
                default: session.openAddress(what)
                }
            }
            .cardRow()
        } else {
            itemLine
        }
    }

    var itemLine: some View {
        let row = session.row(task, showList: showList)
        let colors = session.colors
        let struck = row.state.struck
        let fill = task.completed ? colors.rowDone : colors.bgRaised
        let lookers = session.lookers(task.id)
        let shown = RowIndicator.shown(row, here: !lookers.isEmpty)
        return HStack(spacing: 12) {
            if task.kind == .link, let address = task.url {
                LinkThumb(address: address).padding(.trailing, -2)
            } else {
                // A page or file has no box: a small tile says what it is (the iPhone's KindTileView).
                KindTile(kind: task.kind, fileType: ItemFilter.fileType(task, store: session.store))
                    .frame(width: 28, height: 32)
                    .padding(.trailing, -2)
            }
            NavigationLink(value: TaskRoute(id: task.id, from: from)) {
                HStack(spacing: 10) {
                    // The title and details take what the indicators leave (Skip: a weighted frame).
                    HStack(spacing: 10) {
                        RichText(session: session, title: row.title, struck: struck)
                        let details = [row.listName, row.detail].compactMap { $0 }.joined(separator: " · ")
                        if !details.isEmpty {
                            Text(details).font(.footnote).foregroundStyle(Color(css: colors.fgSecondary)).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: RowMeta.gap) {
                        ForEach(shown, id: \.self) { indicator($0, row: row, lookers: lookers) }
                    }
                    .fixedSize()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            // Room for the star's column (24, its right edge 8 from the card's).
            Color.clear.frame(width: RibbonPath.rowWidth - (12 - RibbonPath.rowInset), height: 1)
        }
        .padding(.leading, 8).padding(.trailing, 12)
        .frame(minHeight: 44)
        .overlay(alignment: .topTrailing) {
            Button { session.setStarred(task.id, !task.starred) } label: {
                RowStar(session: session, starred: task.starred)
            }
            .buttonStyle(.plain)
            .padding(.trailing, RibbonPath.rowInset)
            .accessibilityLabel(Text(task.starred ? "Unstar" : "Star"))
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(css: fill)))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .cardRow()
    }

    /// One of the row's indicators, as the iPhone draws it.
    @ViewBuilder func indicator(_ indicator: RowIndicator, row: TaskRowContent, lookers: [String]) -> some View {
        let colors = session.colors
        switch indicator {
        case .assignee:
            if let agent = row.agent {
                AgentDot(session: session, color: agent.color, size: 20, status: agent.status).accessibilityLabel(Text(agent.label))
            } else if let assignee = task.assigneeID {
                PersonDot(session: session, userID: assignee, idle: nil, size: 20)
            }
        case .date:
            HStack(spacing: RowMeta.markGap) {
                if let text = row.dueText { Text(text).font(.footnote) }
                HStack(spacing: RowMeta.markIconGap) {
                    ForEach(row.dateMarks, id: \.self) { WxImage($0.symbol, size: 16) }
                }
            }
            .foregroundStyle(Color(css: row.due?.tone == .overdue ? colors.fgDanger : colors.due))
            .lineLimit(1)
        case .here:
            HStack(spacing: -6) {
                ForEach(lookers.prefix(3), id: \.self) { PersonDot(session: session, userID: $0, idle: false, size: 20) }
            }
        case .subtasks:
            CountChip(symbol: "checklist", text: "\(row.subtasksDone)/\(row.subtasksTotal)", color: Color(css: colors.fgSecondary))
                .accessibilityLabel(Text("\(row.subtasksDone) of \(row.subtasksTotal) subtasks done"))
        case .links:
            CountChip(symbol: "link", text: "\(row.links)", color: Color(css: colors.fgSecondary))
        case .comments:
            let unread = row.unreadComments > 0
            CountChip(symbol: unread ? "bubble.left.fill" : "bubble.left", text: "\(row.comments)",
                      color: Color(css: unread ? colors.link : colors.fgSecondary),
                      textColor: unread ? Color(css: colors.unreadCount) : nil, bold: unread)
                .accessibilityLabel(Text("\(row.comments) comment" + (row.comments == 1 ? "" : "s") + (unread ? ", \(row.unreadComments) new" : "")))
        }
    }

    @ViewBuilder var items: some View {
            if task.isWebLink, let url = task.url.flatMap({ URL(string: $0) }) {
                Button("Open Link") { openURL(url) }
                Button("Refresh Link Details") { session.refreshLink(task.id) }
            }
            Button(task.starred ? "Unstar" : "Star") { session.setStarred(task.id, !task.starred) }
            if task.kind == .todo {
                Button(task.completed ? "Mark as Not Done" : "Complete") { session.setCompleted(task.id, !task.completed) }
                if !task.completed { Button("Turn Into Page") { session.setKind(task.id, .page) } }
            } else {
                Button("Turn Into To-Do") { session.setKind(task.id, .todo) }
            }
            // Only a to-do can be due or be someone's, as on the iPhone.
            if task.kind == .todo {
                Button("Assign To…") { session.asking = .assign(task.id) }
                Button("Due Today") { session.setDue(task.id, Store.localDate()) }
                Button("Due Tomorrow") { session.setDue(task.id, When.shortcuts(today: Store.localDate()).tomorrow) }
                Button("Due Date…") { session.asking = .when(task.id) }
                if task.dueDate != nil { Button("Remove Due Date") { session.setDue(task.id, nil) } }
            }
            Button("Move to List…") { session.asking = .move(task.id) }
            Button("Copy Link") { session.copy(TaskLink.url(for: task.id).absoluteString) }
            if let moving, let index = moving.rows.firstIndex(of: task.id) {
                if index > 0 { Button("Move Up") { session.reorder(moving.place, rows: moving.rows, from: IndexSet(integer: index), to: index - 1) } }
                if index < moving.rows.count - 1 { Button("Move Down") { session.reorder(moving.place, rows: moving.rows, from: IndexSet(integer: index), to: index + 2) } }
            }
            Button("Delete", role: .destructive) { session.delete(task.id) }
    }
}

/// What an item that isn't a to-do is: ↗ for a link, lines for a page, a file's type.
struct KindTile: View {
    let kind: TaskRecord.Kind
    let fileType: String?

    var body: some View {
        let mark: String = {
            switch kind {
            case .link: "↗"
            case .page: "≡"
            default: String((fileType ?? "FILE").prefix(4)).uppercased()
            }
        }()
        Text(mark)
            .font(kind == .file ? .system(size: 8, weight: .heavy) : .system(size: 15, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .frame(width: 24, height: 24)
            .background(Color.accentColor.opacity(0.15))
            .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}

func dueColor(_ tone: DueTone, _ colors: ColorSet.Colors) -> Color {
    switch tone {
    case .overdue: Color(css: colors.fgDanger)
    case .today: Color(css: colors.dueToday)
    case .later: Color(css: colors.fgSecondary)
    }
}

/// A to-do's box, as on the iPhone: a rounded square in the theme's fill, ticked in its
/// buttons colour when done.
struct CompleteBox: View {
    let session: Session
    let done: Bool
    var size: CGFloat = 24

    var body: some View {
        let colors = session.colors
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.25)
                .fill(Color(css: done ? colors.buttons : colors.fillBase))
            if done {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.6, weight: .bold))
                    .foregroundStyle(Color(css: colors.onButtons))
            }
        }
        .frame(width: size, height: size)
    }
}

/// How tall a to-do's list is, and each row above its comments.
@MainActor @Observable final class FoldHeights {
    var list = 0.0
    var above: [String: Double] = [:]
}

/// The space that puts a to-do's comments below the fold (WxCore CommentsFold), under the rows `keys`.
struct FoldSpace: View {
    let fold: FoldHeights
    let keys: Set<String>
    /// A page row's insets, above and below (`pageRow()`).
    static let rowInsets = 4.0

    var body: some View {
        let above = fold.above.filter { keys.contains($0.key) }.values.reduce(0, +) + Double(keys.count) * Self.rowInsets
        Color.clear.frame(height: CommentsFold.spacer(visible: fold.list, above: above + Self.rowInsets))
    }
}

/// A to-do: its title, star, when it's due and repeats, its list, its page (writing,
/// subtasks, links and files where the page places them) and its comments.
struct TaskScreen: View {
    let session: Session
    let taskID: String
    /// The list whose screen it was opened from (TaskRoute).
    var from: String? = nil
    /// In the right half (SideBySide), not over the lists.
    var beside = false
    // The text fields keep their own text, in views of their own: a key typed redraws only its field,
    // not this whole screen (redrawing it on every key fell behind fast typing and lost keys).
    @State var linking = false
    /// A comment being edited.
    @State var editing: Editing?
    /// When's sheet: the date, a reminder and a repeat (the iPhone's DuePlanView).
    @State var planningWhen = false
    @State var addingLink = false
    /// Each new value: the page adds an untitled subtask at its end.
    @State var subtaskRequest = 0
    /// The page while its caret is in a list: Outdent and Indent show above the comment field.
    @State var listPage: PageOne?
    /// The comment field has the keyboard: a tap above it puts it away.
    @State var writingComment = false
    /// How many of the comments' rows are drawn now: none, and the newest shows at the bottom.
    @State var commentsInView = 0
    /// Measured, so the comments start below the fold (WxCore CommentsFold, as on the iPhone): the
    /// list (to the screen's bottom, under the comment field: nothing of them shows behind it) and
    /// each row above the comments.
    /// Read only by the space above the comments (`FoldSpace`), so measuring doesn't draw the screen again.
    @State var fold = FoldHeights()

    func measured(_ key: String, _ height: Double) {
        if CommentsFold.moved(fold.above[key] ?? .infinity, height) { fold.above[key] = height }
    }
    @Environment(\.dismiss) var dismiss

    func indentButton(_ title: String, _ symbol: String, _ page: PageOne, _ step: Int) -> some View {
        Button { _ = page.indent(step) } label: {
            WxImage(symbol, size: 24).foregroundStyle(Color(css: session.colors.fgPrimary)).frame(width: 52, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
    }

    var body: some View {
        let _ = session.version
        if let task = session.task(taskID) {
            let colors = session.colors
            let comments = session.comments(task.id)
            // As on the iPhone: one page on the card's colour. The title with its box and star, When
            // and Who, the page, then the comments; at the bottom the newest comment (while the
            // comments are out of view) over the comment field, whose + adds to the to-do.
            ScrollViewReader { proxy in
            List {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        // A page, link or file has no box, as on the iPhone.
                        if task.kind == .todo {
                            Button { session.setCompleted(task.id, !task.completed) } label: {
                                ThemeCheckbox(session: session, checked: task.completed, side: 24)
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 5)
                            .accessibilityLabel(Text(task.completed ? "Mark as Not Done" : "Complete"))
                        }
                        TitleField(session: session, task: task)
                        Button { session.setStarred(task.id, !task.starred) } label: {
                            StarShape().fill(Color(css: task.starred ? colors.ribbon : colors.fillBase)).frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 5)
                        .accessibilityLabel(Text(task.starred ? "Unstar" : "Star"))
                    }
                    // When it's due and who it's for, as chips under the title, then the list it's in when it was opened from elsewhere.
                    WhenWhoRow(session: session, list: session.listElsewhere(task, from: from), open: { session.openItsList(task) }) {
                        // The iPhone's pills: set ones in setFill and setText, an overdue date in lateFill and lateText.
                        let today = Store.localDate()
                        let overdue = task.dueDate.map { $0 < today && !task.completed } ?? false
                        let repeats = task.recurrenceType != nil
                        let when = DueLabel.summary(due: task.dueDate, reminder: nil, repeats: false, today: today)
                        let set = when != nil || repeats
                        let whenText = !set ? colors.pills : overdue ? colors.lateText : colors.setText
                        Button { planningWhen = true } label: {
                            DetailChip(session: session, label: when ?? "When", text: whenText,
                                       fill: !set ? colors.fillArea : overdue ? colors.lateFill : colors.setFill) {
                                WxImage(set ? "calendar.fill" : "calendar", size: 20).foregroundStyle(Color(css: whenText))
                            }
                        }
                        .buttonStyle(.plain)
                        let people = session.people(inList: task.listID)
                        Menu {
                            Button("Nobody") { session.assign(task.id, to: nil) }
                            ForEach(people, id: \.self) { id in
                                Button(id == session.me ? "Me" : session.name(id)) { session.assign(task.id, to: id) }
                            }
                        } label: {
                            if let who = task.assigneeID {
                                DetailChip(session: session, label: who == session.me ? "Me" : session.name(who), text: colors.setText, fill: colors.setFill) {
                                    if let agent = session.store.agentFace(for: who) {
                                        AgentDot(session: session, color: agent.color, size: 22)
                                    } else {
                                        PersonDot(session: session, userID: who, size: 22)
                                    }
                                }
                            } else {
                                DetailChip(session: session, label: "Who", text: colors.pills, fill: colors.fillArea) {
                                    WxImage("person", size: 20).foregroundStyle(Color(css: colors.pills))
                                }
                            }
                        }
                    }
                    .padding(.leading, task.kind == .todo ? 36 : 0)
                    ItemPreview(session: session, task: task)
                }
                .padding(.top, 8)
                .pageRow()
                .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { measured("title", $0) }
                // The whole page: one text field (PageOne), its "/" menu under it.
                PageOneView(session: session, taskID: task.id, subtaskRequest: subtaskRequest, inList: { listPage = $0 }) { item in
                    switch item {
                    case .link: addingLink = true
                    case .photo: FilePick.open(.photos, for: "task:" + task.id)
                    case .file: FilePick.open(.files, for: "task:" + task.id)
                    default: break
                    }
                }
                .pageRow()
                .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { measured("page", $0) }
                // Items linked to this one (WxCore relatedItems), under the page as on the iPhone.
                let related = session.related(task.id)
                ForEach(related, id: \.link.id) { entry in
                    RelatedRow(session: session, entry: entry, from: from).pageRow()
                        .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { measured("related:" + entry.link.id, $0) }
                }
                if !comments.isEmpty {
                    // The comments start just below what shows, however short the page: until they're
                    // scrolled to, only the newest shows, over the comment field.
                    let keys = Set(["title", "page"] + related.map { "related:" + $0.link.id })
                    FoldSpace(fold: fold, keys: keys).pageRow()
                    Text("Comments")
                        .font(.subheadline).fontWeight(.semibold)
                        .foregroundStyle(Color(css: colors.fgSecondary))
                        .padding(.top, 16)
                        .pageRow()
                        .id("comments")
                        .onAppear { commentsInView += 1 }
                        .onDisappear { commentsInView -= 1 }
                }
                ForEach(comments, id: \.id) { c in
                    // As on the iPhone: their picture, the words, then who and when.
                    HStack(alignment: .top, spacing: 10) {
                        PersonDot(session: session, userID: c.authorID, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            RichText(session: session, comment: c.text)
                            Text(DetailDesign.commentMeta(author: session.name(c.authorID), time: commentTime(c.createdAt) ?? "", edited: c.editedAt != nil))
                                .font(.caption)
                                .foregroundStyle(Color(css: colors.fgSecondary))
                        }
                    }
                    .padding(.vertical, 4)
                    .contextMenu {
                        Button("Copy Text") { UIPasteboard.general.string = c.text }
                        if c.authorID == session.me {
                            Button("Edit…") { editing = Editing(id: c.id, title: "Edit Comment", text: c.text, what: .comment) }
                            Button("Delete Comment", role: .destructive) { session.deleteComment(c.id) }
                        }
                        if let prompt = session.reportPrompt(c) {
                            Button(prompt.menuTitle) { session.report(prompt) }
                        }
                    }
                    .pageRow()
                    .onAppear { commentsInView += 1 }
                    .onDisappear { commentsInView -= 1 }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(css: colors.bgRaised))
            .tapStopsWriting(writingComment)
            .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { if CommentsFold.moved(fold.list, $0) { fold.list = $0 } }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                ToastBar(session: session)
                VStack(spacing: 8) {
                    if let page = listPage {
                        // Keyboards on a phone have no Tab.
                        HStack(spacing: 0) {
                            indentButton("Outdent", "decrease.indent", page, -1)
                            indentButton("Indent", "increase.indent", page, 1)
                        }
                        .background(Capsule().fill(Color(css: colors.bgBase)))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // The newest comment while none is in view (the iPhone's LatestCommentBubble): a tap shows them.
                    if commentsInView <= 0, let latest = comments.last {
                        LatestComment(session: session, latest: latest, count: comments.count, time: commentTime(latest.createdAt)) {
                            withAnimation { proxy.scrollTo("comments", anchor: .top) }
                        }
                    }
                    CommentField(session: session, task: task, writing: $writingComment, plus: { plusMenu(task) })
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 8)
                }
            }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color(css: colors.bgRaised), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                // What the iPhone's ⋯ has.
                Menu {
                    if task.createdByID != nil || (task.completed && task.completedByID != nil) {
                        Section {
                            if let creator = task.createdByID { Text("Created by \(session.name(creator))") }
                            if task.completed, let finisher = task.completedByID { Text("Completed by \(session.name(finisher))") }
                        }
                    }
                    Button(task.starred ? "Remove Star" : "Star") { session.setStarred(task.id, !task.starred) }
                    if task.kind != .todo {
                        Button("Turn Into To-Do") { session.setKind(task.id, .todo) }
                    } else if !task.completed {
                        Button("Turn Into Page") { session.setKind(task.id, .page) }
                    }
                    Menu("Move to List…") {
                        // As the sidebar has them: a folder's name (not a choice), its lists set in under it.
                        // (Not a Section: Skip draws a line after each, also the last.)
                        ForEach(session.listGroups(without: task.listID), id: \.id) { group in
                            if let folder = group.folder { Button(folder.title) {}.disabled(true) } // faint; a Text looks like a choice
                            ForEach(group.lists, id: \.id) { l in
                                Button { session.move(task.id, to: l.id) } label: {
                                    Text(l.sidebarName).padding(.leading, group.folder == nil ? 0 : 16)
                                }
                            }
                        }
                    }
                    Button("Copy Link") { session.copy(TaskLink.url(for: task.id).absoluteString) }
                    let markdown = session.pageMarkdown(task.id)
                    if !markdown.isEmpty { Button("Copy Page as Markdown") { UIPasteboard.general.string = markdown } }
                    let files = (try? session.store.files(forTask: task.id)) ?? []
                    if let title = FileDownloads.menuTitle(files) {
                        Button(title) { session.download(FileDownloads.ready(files)) }
                    }
                    Button("History…") { session.push(Session.HistorySubject.task(task.id), beside: beside) }
                    Divider()
                    Button(task.kind == .todo ? "Delete To-Do" : "Delete", role: .destructive) {
                        session.delete(task.id)
                        close()
                    }
                } label: {
                    WxImage("ellipsis", size: 24).accessibilityLabel(Text("More"))
                }
            }
            .sheet(isPresented: $planningWhen) {
                WhenSheet(session: session, task: task)
            }
            .sheet(item: $editing) { e in
                NameSheet(title: e.title, initial: e.text) { session.editComment(e.id, $0) }
            }
            .sheet(isPresented: $linking) { LinkItemSheet(session: session, taskID: task.id) }
            .sheet(isPresented: $addingLink) {
                NameSheet(title: "Add Link", initial: "", placeholder: "A web page, an email or any address") { session.addLink(task.id, $0) }
            }
            .onAppear {
                session.showing(list: task.listID, task: task.id)
                session.markRead(task.id)
                moveBeside()
            }
            // The phone unfolded with this to-do open over its list.
            .onChange(of: session.beside) { _, _ in moveBeside() }
            .onDisappear {
                session.closed(list: task.listID, task: task.id)
            }
        } else {
            Text("This to-do was deleted.").foregroundStyle(.secondary)
        }
    }

    /// Over the lists while there's room beside them: goes to the right half.
    func moveBeside() {
        guard session.beside, !beside, !session.path.isEmpty else { return }
        session.path.removeLast()
        session.openBeside(taskID, from: from)
    }

    func close() {
        if beside, session.rightPath.isEmpty { session.openBeside(nil) } else { dismiss() }
    }

    /// The comment field's +, as on the iPhone: what can be added to the to-do.
    @ViewBuilder func plusMenu(_ task: TaskRecord) -> some View {
        Button("Subtask") { subtaskRequest += 1 }
        FilePickButtons(target: "task:" + task.id)
        Button("Add Link") { addingLink = true }
        if session.canLink(task.id) {
            Button("Link an Item") { linking = true }
        }
    }

    /// "5 minutes ago" for a server time (ISO 8601, with or without fractions of a second).
    func commentTime(_ stamp: String?) -> String? {
        guard let stamp else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = f.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp) else { return nil }
        return RelativeTime.text(date)
    }

}

/// A to-do's title. Only a change from where editing began is written, on Return or on leaving.
struct TitleField: View {
    let session: Session
    let task: TaskRecord
    @State var title = ""
    /// The title when editing began.
    @State var titleBefore: String?

    var body: some View {
        TextField("Title", text: $title, axis: .vertical)
            .font(.title2.bold())
            .submits { save() }
            .onAppear { if titleBefore == nil { title = task.title; titleBefore = task.title } }
            .onDisappear { save() }
            // Someone else's new title shows, unless you've changed the field.
            .onChange(of: task.title) { _, new in
                if title == titleBefore { title = new; titleBefore = new }
            }
    }

    func save() {
        guard let titleBefore, title != titleBefore else { return }
        session.rename(task.id, title)
        self.titleBefore = title
    }
}

/// The comment being written, sent with the paper plane, with the people an "@…" could be.
struct CommentField<Plus: View>: View {
    let session: Session
    let task: TaskRecord
    /// Whether the field has the keyboard, for what's above it.
    @Binding var writing: Bool
    /// The + menu's choices (shown while there's nothing written).
    @ViewBuilder let plus: () -> Plus
    @State var newComment = ""
    /// Where the caret is, in characters: an "@" typed anywhere offers people, not only at the end.
    @State var caret = 0
    /// Goes up when the field is to show `newComment`: a name was picked, or it was sent.
    @State var puts = 0
    /// An agent offered, in a list with none: asked about before it's added.
    @State var asking: AgentOfferAsk?
    /// Add an Agent… picked: where it would go.
    @State var making: AgentPlace?

    /// "@Name " where the "@…" was typed, the caret after it.
    func mention(_ name: String, _ typing: Mention.Typing) {
        let done = Mention.write(name, in: newComment, at: typing)
        newComment = done.text
        caret = min(done.caret, newComment.count)
        puts += 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // An "@…" before the caret: the people it could be, to tap (WxCore Mention). Above the
            // field, as on the iPhone: below it, the keyboard covers them. In a stack of their own that's
            // always here: Skip knows a stack's views by their place, so if the names came and went
            // beside the field, the field would be made again and lose the keyboard.
            VStack(spacing: 0) {
                if let typing = Mention.typing(newComment, caret: caret) {
                    let names = (try? session.store.mentionNames(inList: task.listID, me: session.me)) ?? []
                    let offers = Mention.offers(typing.query, names: names).map { names[$0] }
                    // In a list with no agents: one of yours, or making one.
                    let offered = session.agentOffers(inList: task.listID)
                    let agents = offered?.typed(typing.query) ?? []
                    if !offers.isEmpty || !agents.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                ForEach(offers, id: \.self) { name in
                                    Button { mention(name, typing) } label: {
                                        Text("@" + name)
                                            .font(.subheadline).fontWeight(.medium)
                                            .foregroundStyle(Color(css: session.colors.onButtons))
                                            .padding(.horizontal, 16)
                                            .frame(height: 32)
                                            .background(Capsule().fill(Color(css: session.colors.buttons)))
                                    }
                                    .buttonStyle(.plain)
                                }
                                ForEach(agents) { offer in
                                    Button {
                                        guard let place = offered?.place else { return }
                                        switch offer {
                                        case .add(let id, let name): asking = AgentOfferAsk(agentID: id, name: name, place: place, then: .mention(typing))
                                        case .new: making = place
                                        }
                                    } label: {
                                        Text(offer.title)
                                            .font(.subheadline).fontWeight(.medium)
                                            .foregroundStyle(Color(css: session.colors.fgPrimary))
                                            .padding(.horizontal, 16)
                                            .frame(height: 32)
                                            .background(Capsule().fill(Color(css: session.colors.fillArea)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.bottom, 8)
                    }
                }
            }
            // As on the iPhone: a capsule; + adds to the to-do until something's written, then ↑ sends it.
            let colors = session.colors
            HStack(alignment: .bottom, spacing: 8) {
                CommentTextField(placeholder: "Add a comment…", colors: [colors.fgPrimary, colors.fgTertiary, colors.solidBase],
                                 put: newComment, at: String(newComment.prefix(caret)).utf16.count, puts: puts) { text, at in
                    newComment = text
                    caret = String(decoding: Array(text.utf16.prefix(at)), as: UTF16.self).count
                }
                    .onKeyboardFocus { writing = $0 }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                let empty = newComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if empty {
                    Menu { plus() } label: {
                        WxImage("plus", size: 24)
                            .foregroundStyle(Color(css: colors.buttons))
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color(css: colors.fillArea)))
                    }
                    .padding(.bottom, 8)
                    .accessibilityLabel(Text("Add to this to-do"))
                } else {
                    Button { session.comment(task.id, newComment); newComment = ""; caret = 0; puts += 1 } label: {
                        WxImage("arrow.up", size: 24)
                            .foregroundStyle(Color(css: colors.onSolid))
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color(css: colors.solidBase)))
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 8)
                    .accessibilityLabel(Text("Send"))
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .frame(minHeight: 50)
            .background(RoundedRectangle(cornerRadius: 25).fill(Color(css: colors.bgRaised)))
            .overlay(RoundedRectangle(cornerRadius: 25).stroke(Color(css: colors.borderSubtle), lineWidth: 0.5))
            .shadow(color: Color.black.opacity(colors.dark ? 0.4 : 0.08), radius: 8, y: 2)
        }
        .task { await session.loadOwnAgents() }
        .asksToAddAgent($asking) { ask in
            Task {
                do {
                    try await session.engine.addAgent(ask)
                    if case .mention(let typing) = ask.then { mention(ask.name, typing) }
                } catch { session.showToast(.problem(UserFacingError.words(for: error))) }
                await session.coordinator.nudge()
            }
        }
        .sheet(isPresented: Binding(get: { making != nil }, set: { if !$0 { making = nil; Task { await session.loadOwnAgents() } } })) {
            if let making { NavigationStack { AddAgentScreen(session: session, addingTo: making) } }
        }
    }
}

/// A chip under a to-do's title (the iPhone's DetailChip): an icon and words, tinted when set.
/// When and Who, then the list's pill: beside them, cut short when it has to be, or under them when there's hardly
/// room (WxCore ListPill). When and Who stay where they are.
struct WhenWhoRow<Pills: View>: View {
    let session: Session
    let list: ListRecord?
    let open: () -> Void
    @ViewBuilder let pills: () -> Pills
    /// As drawn: the row, When and Who, and the list's pill.
    @State var width = 0.0
    @State var taken = 0.0
    @State var drawn = Double.infinity

    var body: some View {
        // The pill comes once the others are measured, no wider than what they leave: a wider one would squeeze them.
        let measured = list != nil && width > 0 && taken > 0
        let below = measured && ListPill.below(pills: taken, drawn: drawn, width: width, gap: 8)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) { pills() }
                    .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { taken = $0 }
                if measured, !below { pill.frame(maxWidth: max(0, width - taken - 8), alignment: .leading) }
                Spacer(minLength: 0)
            }
            if below { pill }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { width = $0 }
    }

    @ViewBuilder var pill: some View {
        if let list {
            Button { open() } label: {
                DetailChip(session: session, label: list.displayName, text: session.colors.pills, fill: session.colors.fillArea) {
                    WxImage("list.bullet", size: 20).foregroundStyle(Color(css: session.colors.pills))
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Open the list \(list.displayName)"))
            .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { drawn = $0 }
        }
    }
}

struct DetailChip<Icon: View>: View {
    let session: Session
    let label: String
    let text: String
    let fill: String
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: 6) {
            icon()
            Text(label).font(.subheadline).fontWeight(.medium).foregroundStyle(Color(css: text)).lineLimit(1).truncationMode(.tail)
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(css: fill)))
    }
}

/// One item linked to a to-do: its title (or "Linked from …" for a link made in another list,
/// that list's to undo), its list when it's another; one you can't see says only that.
struct RelatedRow: View {
    let session: Session
    let entry: RelatedItem
    /// The list whose screen is under both (TaskRoute).
    var from: String? = nil

    var body: some View {
        if let item = entry.item {
            NavigationLink(value: TaskRoute(id: item.id, from: from)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text((entry.isFrom ? "Linked from " : "↔ ") + item.title).lineLimit(1)
                    if let list = entry.list?.displayName {
                        Text(entry.isFrom ? "in \(list)" : list).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .contextMenu {
                if !entry.isFrom { Button("Unlink", role: .destructive) { session.unlink(entry.link.id) } }
            }
        } else {
            Text(entry.title).foregroundStyle(.secondary)
                .contextMenu { Button("Unlink", role: .destructive) { session.unlink(entry.link.id) } }
        }
    }
}

/// Link an Item: a search over what this to-do can link to (WxCore linkCandidates, as on the
/// iPhone and Mac). In a shared list, "Other lists" takes in the rest, with what its people see.
struct LinkItemSheet: View {
    let session: Session
    let taskID: String
    @Environment(\.dismiss) var dismiss
    @State var query = ""
    @State var otherLists = false

    var body: some View {
        let _ = session.version
        let found = session.linkCandidates(taskID, query, otherLists: otherLists)
        NavigationStack {
            List {
                Section {
                    TextField(found.everywhere ? "Search your lists" : "Search this list", text: $query)
                        .submits { if let first = found.items.first { link(first.item.id) } }
                }
                .themedRow(session)
                Section {
                    ForEach(found.items, id: \.item.id) { pair in
                        Button { link(pair.item.id) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pair.item.title.isEmpty ? "Untitled" : pair.item.title).lineLimit(2)
                                Text(session.list(pair.item.listID)?.displayName ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if found.items.isEmpty {
                        Text(query.trimmingCharacters(in: .whitespaces).isEmpty
                             ? (found.everywhere ? "Nothing else to link" : "Nothing else in this list to link")
                             : "No matching items")
                            .foregroundStyle(.secondary)
                    }
                    if !found.isPrivate && !found.everywhere {
                        Button("Other lists") { otherLists = true }
                    }
                } footer: {
                    if !found.isPrivate { Text(LinkCandidates.otherListsNote) }
                }
                .themedRow(session)
            }
            .themed(session)
            .navigationTitle("Link an Item")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    func link(_ otherID: String) {
        session.linkItems(taskID, otherID)
        dismiss()
    }
}

/// Under When and Who, as on the iPhone: a link's web page (also when it was turned into a to-do or
/// a page), or a file item's file. Nothing for others.
struct ItemPreview: View {
    let session: Session
    let task: TaskRecord

    var body: some View {
        let _ = session.version
        if let address = task.previewAddress, let url = URL(string: address) {
            LinkTile(session: session, address: address, url: url)
        } else if let file = (try? session.store.ownFile(of: task)) ?? nil {
            FileTile(session: session, file: file)
        }
    }
}

/// A web page: its picture filling a tile (WxCore LinkPreviews: read on this phone, kept by address,
/// never synced), or a globe and its address when it has none; its site and description under it, as
/// the iPhone's LinkTile. A tap opens it.
struct LinkTile: View {
    let session: Session
    let address: String
    let url: URL
    @Environment(\.openURL) var openURL
    @State var loaded: (address: String, preview: LinkPreview, image: URL?)?

    var body: some View {
        let colors = session.colors
        let found = loaded?.address == address ? loaded : nil
        let host = url.host ?? LinkRecord.shortAddress(address)
        let about = found?.preview.description ?? ""
        Button { openURL(url) } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Color(css: colors.bgBase))
                    if let image = found?.image {
                        AsyncImage(url: image) { picture in
                            picture.resizable().scaledToFill()
                        } placeholder: {
                            EmptyView()
                        }
                    } else {
                        VStack(spacing: 6) {
                            WxImage("globe", size: 24)
                            Text(LinkRecord.shortAddress(address)).font(.caption).fontWeight(.medium).lineLimit(1)
                        }
                        .foregroundStyle(Color(css: colors.fgTertiary))
                        .padding(.horizontal, 12)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                Text(about.isEmpty ? host : "\(host) · \(about)").font(.caption).foregroundStyle(Color(css: colors.fgSecondary)).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Open \(host)"))
        .task(id: address) {
            guard ["http", "https"].contains(url.scheme ?? "") else { return }
            if let kept = await LinkPreviews.shared.cached(address) { loaded = (address, kept.preview, kept.image) }
            let read = await LinkPreviews.shared.preview(address)
            loaded = (address, read.preview, read.image)
        }
    }
}

/// A link item's row: its page's picture, small, else ↗ (the iPhone's row).
struct LinkThumb: View {
    let address: String
    @State var loaded: (address: String, image: URL?)?

    var body: some View {
        let image = loaded?.address == address ? loaded?.image : nil
        ZStack {
            if let image {
                AsyncImage(url: image) { picture in
                    picture.resizable().scaledToFill()
                } placeholder: {
                    EmptyView()
                }
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 5))
            } else {
                KindTile(kind: .link, fileType: nil)
            }
        }
        .task(id: address) {
            if let kept = await LinkPreviews.shared.cached(address) { loaded = (address, kept.image) }
            let read = await LinkPreviews.shared.preview(address)
            loaded = (address, read.image)
        }
    }
}

/// A file on a page: a photo fills a rounded tile (downloaded once, WxCore FileCache), its name
/// and size under it, as the iPhone's FileTile; another file is its name and size. A tap opens it
/// in the browser from a short-lived signed address (the server's, as the web does).
struct FileTile: View {
    let session: Session
    let file: FileRecord
    /// Move Up and Move Down on its page, where a step is possible.
    var moves: (up: Bool, down: Bool, move: (Bool) -> Void)? = nil
    /// The local copy of the photo, once downloaded.
    @State var photo: URL?
    /// Save to…: a copy under the file's own name, while Android's Save dialog shows.
    @State var saving: URL?
    @State var showingSave = false
    /// The file shown full screen, in the app (as the iPhone's Quick Look).
    @State var viewing = false

    var body: some View {
        let _ = session.version
        let size = file.state == "pending" ? "Uploading…" : ByteCountFormatter.string(fromByteCount: Int64(file.byteSize), countStyle: .file)
        let isPhoto = file.contentType.hasPrefix("image/")
        Button { viewing = true } label: {
            if isPhoto {
                VStack(alignment: .leading, spacing: 6) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(Color(css: session.colors.fillBase))
                        if let photo {
                            AsyncImage(url: photo) { image in
                                image.resizable().scaledToFill()
                            } placeholder: {
                                EmptyView()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    Text("\(file.name) · \(size)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            } else {
                // As a page draws a file: a grey box with its name, and its size under it.
                HStack(spacing: 12) {
                    WxImage("doc", size: 24).foregroundStyle(Color(css: session.colors.fgSecondary))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name).font(.subheadline).fontWeight(.semibold).lineLimit(1)
                            .foregroundStyle(Color(css: session.colors.fgPrimary))
                        Text(size).font(.caption).foregroundStyle(Color(css: session.colors.fgSecondary))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 60)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(css: session.colors.fillArea)))
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let moves {
                if moves.up { Button("Move Up") { moves.move(true) } }
                if moves.down { Button("Move Down") { moves.move(false) } }
            }
            Button("Open") { viewing = true }
            if file.state == "ready" { Button("Save to…") { Task { await save() } } }
        }
        .fullScreenCover(isPresented: $viewing) {
            FileViewer(session: session, file: file)
        }
        // Download, as the iPhone's: Android's own Save dialog, for this one file.
        .withDocumentExporter(isPresented: $showingSave, contentType: .data, documentURL: saving) { _ in
            if let saving { try? FileManager.default.removeItem(at: saving.deletingLastPathComponent()) }
            saving = nil
        }
        // Until it's downloaded, try again: at each change, and after a while (FileCache.fileWhenItCan).
        .task(id: "\(file.id)|\(file.state)|\(photo == nil ? session.version : -1)") {
            guard isPhoto, file.state == "ready", photo == nil else { return }
            photo = await FileCache.shared.fileWhenItCan(file, engine: session.engine)
        }
    }

    func save() async {
        guard let local = try? await FileCache.shared.file(file, engine: session.engine) else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let copy = folder.appendingPathComponent(file.name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: local, to: copy)
            saving = copy
            showingSave = true
        } catch {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

/// An attached file full screen, in the app (as the iPhone's Quick Look): a photo on black, a PDF's
/// pages, text as text, anything else by its name and size. ✕ closes it; Share hands it to another app.
struct FileViewer: View {
    let session: Session
    let file: FileRecord
    @State var local: URL?
    @State var pages: [String]?
    @State var text: String?
    @State var failed = false
    @Environment(\.dismiss) var dismiss

    var kind: FileViewKind { FileViewKind(type: file.contentType, name: file.name) }

    var body: some View {
        let colors = session.colors
        let dark = kind == .photo || colors.dark
        let fg = kind == .photo ? Color.white : Color(css: colors.fgPrimary)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { dismiss() } label: {
                    WxImage("xmark", size: 24).foregroundStyle(fg).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close"))
                Text(file.name).font(.headline).foregroundStyle(fg).lineLimit(1).frame(maxWidth: .infinity)
                Button { share() } label: {
                    WxImage("square.and.arrow.up", size: 24).foregroundStyle(fg).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .disabled(local == nil)
                .accessibilityLabel(Text("Share"))
            }
            .padding(.horizontal, 8)
            content(colors)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(kind == .photo ? Color.black : Color(css: colors.bgBase))
        .preferredColorScheme(dark ? .dark : .light)
        .task(id: file.id) { await load() }
    }

    @ViewBuilder func content(_ colors: ColorSet.Colors) -> some View {
        if failed {
            Text("This file couldn't be downloaded.").foregroundStyle(Color(css: colors.fgSecondary))
        } else if local == nil {
            ProgressView()
        } else if kind == .photo, let local {
            AsyncImage(url: local) { image in image.resizable().scaledToFit() } placeholder: { ProgressView() }
        } else if let pages {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(pages, id: \.self) { page in
                        AsyncImage(url: URL(fileURLWithPath: page)) { image in image.resizable().scaledToFit() } placeholder: {
                            Rectangle().fill(Color.white).aspectRatio(0.77, contentMode: .fit)
                        }
                        .shadow(color: Color.black.opacity(0.15), radius: 4, y: 1)
                    }
                }
                .padding(16)
            }
        } else if let text {
            ScrollView {
                Text(text).font(.system(size: 14, design: .monospaced)).foregroundStyle(Color(css: colors.fgPrimary))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        } else {
            VStack(spacing: 12) {
                WxImage("doc", size: 24).scaleEffect(2.5).foregroundStyle(Color(css: colors.fgSecondary)).frame(height: 72)
                Text(file.name).font(.headline).foregroundStyle(Color(css: colors.fgPrimary)).multilineTextAlignment(.center)
                Text(ByteCountFormatter.string(fromByteCount: Int64(file.byteSize), countStyle: .file))
                    .font(.subheadline).foregroundStyle(Color(css: colors.fgSecondary))
                Button("Open in Another App…") { share() }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(css: colors.buttons))
                    .padding(.top, 8)
            }
            .padding(32)
        }
    }

    func load() async {
        guard let url = try? await FileCache.shared.file(file, engine: session.engine) else { failed = true; return }
        switch kind {
        case .pdf:
            #if os(Android)
            if let pdf = try? AnyDynamicObject(forStaticsOfClassName: "wxnderlist.app.FileShare"),
               let json: String = try? pdf.pdfPages(url.path, 1440),
               let list = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String], !list.isEmpty {
                pages = list
            }
            #endif
        case .text:
            if let data = try? Data(contentsOf: url), data.count <= 1_000_000 { text = String(decoding: data, as: UTF8.self) }
        default: break
        }
        local = url
    }

    func share() {
        guard let local else { return }
        #if os(Android)
        do {
            let files = try AnyDynamicObject(forStaticsOfClassName: "wxnderlist.app.FileShare")
            try files.share(local.path, file.contentType, file.name) as Void
        } catch {
            print("share: \(error)")
        }
        #endif
    }
}

/// How the viewer shows a file, from its type (or, for a vague type, its name).
enum FileViewKind: Equatable {
    case photo, pdf, text, other

    init(type: String, name: String) {
        let type = type.lowercased(), ext = (name as NSString).pathExtension.lowercased()
        if type.hasPrefix("image/") { self = .photo }
        else if type == "application/pdf" || ext == "pdf" { self = .pdf }
        else if type.hasPrefix("text/") || type == "application/json" || ["txt", "md", "csv", "json", "log"].contains(ext) { self = .text }
        else { self = .other }
    }
}

/// The list's ⋯ menu, from WxCore's ListMenu sections (as on the iPhone), plus Rename,
/// Duplicate and Move to Folder for lists.
struct ListMenuButton: View {
    let session: Session
    let place: Place
    @State var confirming: ListLeaving?
    @State var showingHistory = false

    var body: some View {
        let _ = session.version
        let list: ListRecord? = { if case .list(let id) = place { session.list(id) } else { nil } }()
        let view = WxnderlistApp.view(place)
        let _ = session.queryEdit
        let subject: ListMenu.Subject = {
            switch place {
            case .saved: return .saved
            case .search: return .search(empty: session.openQuery(place)?.query.isEmpty ?? true)
            case .list, .smart: return list.map { .list(inbox: $0.isInbox, leaving: session.leaving($0)) } ?? .smart(view.smart ?? .all)
            }
        }()
        let sections = ListMenu.phoneSections(subject, standard: view.smart.map { session.store.kept(.smart($0)) == .standard($0) } ?? true)
        if !sections.isEmpty {
            Menu {
                ForEach(Array(sections.enumerated()), id: \.offset) { _, items in
                    Section {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            entry(item, list: list, view: view)
                        }
                        if items.contains(.share), let list, !list.isInbox {
                            Button("Rename…") { session.renamingList = list.id }
                            Button("Duplicate") { session.duplicate(list.id) }
                            // A list in a shared folder stays there, or moves with who gains and loses access said first.
                            if list.sharedFolderID == nil, !session.privateFolders().isEmpty {
                                Menu("Move to Folder") {
                                    Button("No Folder") { session.moveList(list.id, toFolder: nil) }
                                    ForEach(session.privateFolders(), id: \.id) { f in
                                        Button(f.title) { session.moveList(list.id, toFolder: f.id) }
                                    }
                                }
                            }
                            if session.canMoveToSharedFolder(list) {
                                Menu("Move to Shared Folder") { SharedFolderChoices(session: session, list: list) }
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .navigationDestination(isPresented: $showingHistory) {
                if let list { HistoryScreen(session: session, subject: .list(list.id)) }
            }
            .confirmationDialog(confirming.map { ListMenu.Item.leave($0).title } ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
                if let confirming, let list {
                    Button(ListMenu.Item.leave(confirming).title.replacingOccurrences(of: "…", with: ""), role: .destructive) {
                        session.leave(confirming, list: list.id)
                    }
                }
            }
        }
    }

    @ViewBuilder func entry(_ item: ListMenu.Item, list: ListRecord?, view: GroupedView) -> some View {
        switch item {
        case .groupBy:
            let current = session.grouping(view)
            Menu(item.title) {
                ForEach(Grouping.choices(smart: view.smart), id: \.rawValue) { g in
                    Button(g == current ? "✓ " + g.label : g.label) { session.setGrouping(view, g) }
                }
            }
        case .sortBy:
            if let list {
                let current = ListMenu.checkedSort(session.sort(list.id), inbox: list.isInbox)
                Menu(item.title) {
                    ForEach(ListMenu.sortChoices(inbox: list.isInbox), id: \.value) { v in
                        Button(v.value == current ? "✓ " + v.title : v.title) { session.setSort(list.id, v.value) }
                    }
                }
            }
        case .share:
            Button(item.title) { session.sharingList = list?.id }
        case .showHistory:
            if list != nil { Button(item.title) { showingHistory = true } }
        case .copyLink:
            if let list { Button(item.title) { session.copy(WxCore.ListLink.url(for: list.id).absoluteString) } }
        case .shareAsText, .copyAsText:
            if let list, item == .shareAsText {
                ShareLink(item: session.listText(list.id)) { Text(item.title) }
            } else if let list {
                Button(item.title) { UIPasteboard.general.string = session.listText(list.id) }
            }
        case .editQuery:
            Button(item.title) { session.editQuery(place, open: false) }
        case .useDefault:
            if let kind = view.smart { Button(item.title) { session.useDefaultQuery(kind) } }
        case .saveSearch:
            if let query = session.openQuery(place)?.query { Button(item.title) { session.namingSearch = .new(query) } }
        case .rename:
            if case .saved(let id) = place { Button(item.title) { session.namingSearch = .rename(id) } }
        case .deleteSearch:
            if case .saved(let id) = place { Button(item.title, role: .destructive) { session.deletingSearch = session.savedSearch(id) } }
        case .leave(let leaving):
            Button(item.title, role: .destructive) { confirming = leaving }
        default:
            EmptyView()
        }
    }
}

struct SettingsRoute: Hashable {}

/// Deleting the account: the server emails a code, and the code deletes it. An account without an email is only asked.
struct DeleteAccountSheet: View {
    let session: Session
    let signOut: () -> Void
    @State var sentTo: String?
    @State var code = ""
    @State var problem: String?
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let _ = session.version
        NavigationStack {
            Form {
                Section {
                    Text(DeleteAccountQuestion.message(isGuest: session.isGuest))
                }
                .themedRow(session)
                if let sentTo {
                    Section {
                        TextField("Code", text: $code).keyboardType(.numberPad)
                        Button("Delete My Account", role: .destructive) { delete() }.disabled(code.isEmpty)
                    } footer: {
                        Text("We emailed a code to \(sentTo).")
                    }
                    .themedRow(session)
                } else if session.isGuest {
                    // No email to send a code to: this sheet is the question.
                    Section { Button("Delete My Account", role: .destructive) { delete() } }.themedRow(session)
                } else {
                    Section { Button("Email Me a Code") { request() }.settingsButton(session) }.themedRow(session)
                }
                if let problem { Text(problem).foregroundStyle(Color(css: session.colors.fgDanger)) }
            }
            .settingsPage(session)
            .navigationTitle("Delete Account")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    func request() {
        Task {
            do {
                let reply = try await session.requestDeletion()
                sentTo = reply.email
                if let dev = reply.devCode { code = dev }
            } catch { problem = UserFacingError.words(for: error) }
        }
    }

    func delete() {
        Task {
            do {
                try await session.deleteAccount(code: code)
                dismiss()
                signOut()
            } catch { problem = UserFacingError.words(for: error) }
        }
    }
}

struct TagRoute: Hashable { let tag: String }
struct ActivityRoute: Hashable {}

/// Every to-do with a tag, across lists.
struct TagScreen: View {
    let session: Session
    let tag: String

    var body: some View {
        let _ = session.version
        let tasks = session.tagged(tag)
        List {
            ForEach(tasks.filter { !$0.completed }, id: \.id) { TaskLine(session: session, task: $0, showList: true) }
            let done = tasks.filter { $0.completed }
            if !done.isEmpty { Text("Completed").listHeading(session) }
            ForEach(done, id: \.id) { TaskLine(session: session, task: $0, showList: true) }
        }
        .listStyle(.plain)
        .themed(session)
        .safeAreaInset(edge: .bottom) { ToastBar(session: session) }
        .navigationTitle("#" + tag)
    }
}

/// What others did on your lists, newest first, from WxCore's ActivityFeed (as on the
/// iPhone): days, each with its events ("Bob Bell added 3 in Groceries") and their lines.
/// Opening it marks it read.
struct ActivityScreen: View {
    let session: Session

    var body: some View {
        let _ = session.version
        FeedList(session: session, feed: ActivityFeed.build(session.activity()))
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color(css: session.colors.bgBase), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .onDisappear { session.markActivityRead() }
    }
}

/// A to-do's or a list's history, drawn as the activity is (ActivityFeed, from the server's
/// history entries); press and hold a change to put it back.
struct HistoryScreen: View {
    let session: Session
    let subject: Session.HistorySubject
    @State var entries: [HistoryEntry] = []
    @State var loaded = false
    @State var message: String?
    @State var confirmList: HistoryEntry?

    var body: some View {
        let _ = session.version
        VStack(spacing: 0) {
            FeedList(session: session, feed: ActivityFeed.build(ActivityFeed.items(history: entries)), entries: entries,
                     restore: { entry in Task { message = await session.restore(entry); await load() } },
                     restoreList: subject.isList ? { confirmList = $0 } : nil)
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary).padding(8) }
        }
        .navigationTitle("History")
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog("Restore the list to this moment?", isPresented: Binding(get: { confirmList != nil }, set: { if !$0 { confirmList = nil } }), titleVisibility: .visible) {
            // Taken before the tap: Skip closes the question (which clears it) before it runs the button.
            let moment = confirmList
            Button("Restore") {
                if let e = moment { Task { message = await session.restoreList(subject, to: e); await load() } }
            }
        } message: {
            Text("To-dos added since then are deleted, deleted ones come back, and changes are undone.")
        }
    }

    func load() async {
        if let got = await session.history(subject) { entries = got; message = nil } else { message = "Couldn't load the history." }
        loaded = true
    }
}

/// The feed drawn as the iPhone's: a day's name, then each event: the person's picture, "Name verb
/// place" and the time; a card per to-do (or, for a comment, the to-do and the comment in a bubble
/// under it, an elbow between them, then "N comments ›"); a line joins an event to the next.
/// In a history, holding a card offers to put it back.
struct FeedList: View {
    let session: Session
    let feed: ActivityFeed.Feed
    var entries: [HistoryEntry] = []
    var restore: ((HistoryEntry) -> Void)? = nil
    var restoreList: ((HistoryEntry) -> Void)? = nil

    // The iPhone's sizes (Extras.swift's ActivityView.A).
    static let margin: CGFloat = 20, avatar: CGFloat = 24, textX: CGFloat = 56, cardHeight: CGFloat = 44, box: CGFloat = 18
    static let referenceX: CGFloat = 85, bubblePadding: CGFloat = 11

    var body: some View {
        let colors = session.colors
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if feed.days.isEmpty {
                    Text("Nothing yet.").foregroundStyle(Color(css: colors.fgSecondary))
                        .frame(maxWidth: .infinity).padding(.top, 60)
                }
                ForEach(Array(feed.days.enumerated()), id: \.element.id) { n, day in
                    Text(dayTitle(day))
                        .font(.subheadline).fontWeight(.semibold)
                        .foregroundStyle(Color(css: colors.fgSecondary))
                        .padding(.leading, Self.margin)
                        .padding(.top, n == 0 ? 15 : 3)
                        .padding(.bottom, 10)
                    ForEach(Array(day.events.enumerated()), id: \.element.id) { i, event in
                        eventView(event, joined: i < day.events.count - 1)
                    }
                }
            }
            .padding(.bottom, 20)
        }
        .background(Color(css: colors.bgBase))
    }

    func dayTitle(_ day: ActivityFeed.Day) -> String {
        switch day.label {
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .date: day.start.formatted(date: .complete, time: .omitted)
        }
    }

    func eventView(_ e: ActivityFeed.Event, joined: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            opener(task: e.taskID) { header(e) }
            switch e.kind {
            case .commented, .mentioned, .answered: comment(e)
            case .created, .completed, .assigned, .deleted, .changed: cards(e)
            case .joined, .invited: EmptyView()
            }
        }
        .padding(.bottom, 13)
        .background(alignment: .topLeading) {
            if joined {
                Rectangle().fill(Color(css: session.colors.borderSubtle)).frame(width: 1)
                    .padding(.top, Self.avatar + 8).padding(.bottom, 5)
                    .padding(.leading, Self.margin + Self.avatar / 2 - 0.5)
            }
        }
    }

    /// A to-do opens from its event or card (not in a history: the history is the to-do's own).
    @ViewBuilder func opener<Label: View>(task: String?, @ViewBuilder label: () -> Label) -> some View {
        if let task, entries.isEmpty {
            NavigationLink(value: TaskRoute(id: task)) { label() }.buttonStyle(.plain)
        } else {
            label()
        }
    }

    func header(_ e: ActivityFeed.Event) -> some View {
        let colors = session.colors
        let place = [.commented, .mentioned, .answered].contains(e.kind) ? "" : e.place
        return HStack(alignment: .top, spacing: 0) {
            if let actor = e.actorID { PersonDot(session: session, userID: actor, size: Self.avatar) }
            else { Circle().fill(Color(css: colors.fillBase)).frame(width: Self.avatar, height: Self.avatar) }
            HStack(spacing: 0) {
                Text(actor(e)).fontWeight(.semibold).foregroundStyle(Color(css: colors.fgPrimary)).lineLimit(1)
                Text(" " + e.verb).foregroundStyle(Color(css: colors.fgSecondary)).lineLimit(1)
                if !place.isEmpty { Text(" " + place).foregroundStyle(Color(css: colors.fgPrimary)).lineLimit(1) }
            }
            .font(.system(size: 14))
            .padding(.leading, Self.textX - Self.margin - Self.avatar)
            .padding(.top, 3)
            Spacer(minLength: 8)
            if case .relative(let t) = e.time {
                Text(t).font(.system(size: 14)).foregroundStyle(Color(css: colors.fgSecondary)).padding(.top, 3)
            }
        }
        .padding(.horizontal, Self.margin)
        .frame(height: Self.avatar, alignment: .top)
    }

    func cards(_ e: ActivityFeed.Event) -> some View {
        let open = session.activityExpanded.contains(e.id)
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(open ? e.allLines : e.lines, id: \.id) { line in
                opener(task: line.taskID) { card(line) }
                    .contextMenu { historyMenu(line) }
            }
            if e.more > 0 {
                Button {
                    if open { session.activityExpanded.remove(e.id) } else { session.activityExpanded.insert(e.id) }
                } label: {
                    note(open ? "Show less" : "Show \(e.more) more", lead: open ? "chevron.up" : "chevron.down", trailing: nil)
                }
                .buttonStyle(.plain)
                .padding(.leading, 11)
                .padding(.top, 4)
            }
        }
        .padding(.leading, Self.textX)
        .padding(.trailing, Self.margin)
        .padding(.top, 5)
    }

    /// A to-do: its box, the title on one line; done ones faded, checked and struck through.
    func card(_ line: ActivityFeed.Line) -> some View {
        let colors = session.colors
        return HStack(spacing: 8) {
            if line.taskID != nil || line.historyID == nil { box(line.done) }
            Text(line.text)
                .font(.system(size: 15))
                .foregroundStyle(Color(css: line.done ? colors.fgSecondary : colors.fgPrimary))
                .strikethrough(line.done)
                .lineLimit(1)
            if let detail = line.detail, !detail.isEmpty {
                Text(detail).font(.system(size: 14)).foregroundStyle(Color(css: colors.fgSecondary)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .frame(height: Self.cardHeight)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(css: colors.bgRaised)).opacity(line.done ? 0.6 : 1))
    }

    @ViewBuilder func box(_ checked: Bool) -> some View {
        if checked {
            ThemeCheckbox(session: session, checked: true, side: Self.box)
        } else {
            RoundedRectangle(cornerRadius: Self.box * 7 / 24).fill(Color(css: session.colors.fillBase))
                .frame(width: Self.box, height: Self.box)
        }
    }

    /// A comment: its to-do (box and title), the comment in a bubble under it with an elbow from the
    /// box, then "N comments ›".
    func comment(_ e: ActivityFeed.Event) -> some View {
        let colors = session.colors
        let line = e.lines.first
        return VStack(alignment: .leading, spacing: 0) {
            opener(task: e.taskID) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: Self.referenceX - Self.textX - Self.box - 1) {
                        box(line?.done ?? false).padding(.leading, 1).padding(.top, 1)
                        Text(e.place).font(.system(size: 14)).foregroundStyle(Color(css: colors.fgPrimary)).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(alignment: .top, spacing: 0) {
                        Elbow()
                            .stroke(Color(css: colors.borderSubtle), lineWidth: 1)
                            .frame(width: Self.referenceX - Self.textX, height: 32)
                            .offset(y: -6)
                        Text(line.map { CommentText.plain($0.text) } ?? "")
                            .font(.system(size: 15)).foregroundStyle(Color(css: colors.fgPrimary)).lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Self.bubblePadding)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color(css: colors.bgRaised)))
                    }
                }
            }
            .contextMenu { historyMenu(line) }
            if e.comments > 0 {
                opener(task: e.taskID) { note(e.comments == 1 ? "1 comment" : "\(e.comments) comments") }
                    .padding(.leading, Self.referenceX - Self.textX + Self.bubblePadding)
                    .padding(.top, 6)
            }
        }
        .padding(.leading, Self.textX)
        .padding(.trailing, Self.margin)
        .padding(.top, 5)
    }

    /// "2 comments ›" and "Show 5 more": footnotes with small symbols, in grey.
    func note(_ text: String, lead: String = "bubble.left", trailing: String? = "chevron.right") -> some View {
        HStack(spacing: 4) {
            WxImage(lead, size: 16)
            Text(text).font(.system(size: 13))
            if let trailing { WxImage(trailing, size: 16) }
        }
        .foregroundStyle(Color(css: session.colors.fgSecondary))
    }

    /// In a history: put this change back, or the whole list to this moment.
    @ViewBuilder func historyMenu(_ line: ActivityFeed.Line?) -> some View {
        if let line, let entry = entries.first(where: { $0.id == line.historyID }) {
            if let restore { Button("Restore This Change") { restore(entry) } }
            if let restoreList { Button("Restore the List to Here…") { restoreList(entry) } }
        }
    }

    /// Who did it: their name as you know them, else the name the history gives.
    func actor(_ e: ActivityFeed.Event) -> String {
        let known = session.name(e.actorID ?? "")
        if known != "Someone" { return known }
        return entries.first(where: { $0.id == e.items.first?.id })?.actor ?? known
    }
}

/// From the to-do's box down, then right into the comment's bubble (the iPhone's elbow).
struct Elbow: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let x: CGFloat = 10
        p.move(to: CGPoint(x: x, y: 0))
        p.addLine(to: CGPoint(x: x, y: rect.height - 12))
        p.addQuadCurve(to: CGPoint(x: x + 8, y: rect.height - 4), control: CGPoint(x: x, y: rect.height - 4))
        p.addLine(to: CGPoint(x: rect.width - 4, y: rect.height - 4))
        return p
    }
}

/// A list or shared folder you're invited to: who asked, as what, Accept or Decline.
struct InvitationRow: View {
    let session: Session
    let invitation: Session.Invitation

    var body: some View {
        let _ = session.version
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(Color.blue).frame(width: 8, height: 8)
                Text(invitation.title).fontWeight(.semibold)
            }
            Text("\(session.name(invitation.invitedBy ?? "")) invited you to this \(invitation.kind == .list ? "list" : "folder"). You'd join as \(invitation.role).")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("Decline") { session.decline(invitation) }.buttonStyle(.bordered)
                Button("Accept") { session.accept(invitation) }.buttonStyle(.borderedProminent)
            }
            if let prompt = session.reportPrompt(invitation) {
                Button(prompt.menuTitle) { session.report(prompt) }
                    .font(.footnote).buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Report or Block: what it says is WxCore's (ReportPrompt), as on the iPhone and the web.
struct ReportSheet: View {
    let session: Session
    let prompt: ReportPrompt
    @Environment(\.dismiss) var dismiss
    @State var note = ""
    @State var alsoBlock = false
    @State var busy = false
    @State var confirmBlock = false
    @State var doneTitle: String?
    @State var doneText: String?

    var body: some View {
        NavigationStack {
            Form {
                if let doneTitle {
                    Section {
                        Text(doneTitle)
                        if let doneText { Text(doneText).foregroundStyle(.secondary) }
                    }
                } else {
                    Section {
                        Text(prompt.intro)
                        TextField(ReportPrompt.notePlaceholder, text: $note, axis: .vertical)
                        Text(prompt.privacy).font(.footnote).foregroundStyle(.secondary)
                    }
                    Section {
                        if prompt.blocked {
                            Text(prompt.blockedAlready).foregroundStyle(.secondary)
                        } else {
                            Toggle(prompt.alsoBlockTitle, isOn: $alsoBlock)
                        }
                    }
                    Section {
                        Button(ReportPrompt.reportButton) { send(blockOnly: false) }.disabled(busy)
                        if !prompt.blocked {
                            Button(ReportPrompt.blockButton, role: .destructive) { confirmBlock = true }.disabled(busy)
                        }
                    }
                }
            }
            .navigationTitle(prompt.title)
            .toolbar {
                Button(doneTitle == nil ? "Cancel" : "Done") { dismiss() }
            }
            .confirmationDialog(prompt.blockQuestion, isPresented: $confirmBlock, titleVisibility: .visible) {
                Button(ReportPrompt.blockConfirm, role: .destructive) { send(blockOnly: true) }
            } message: {
                Text(ReportPrompt.blockExplanation)
            }
        }
        .onAppear { alsoBlock = prompt.alsoBlockByDefault }
    }

    func send(blockOnly: Bool) {
        busy = true
        let prompt = prompt, note = note, alsoBlock = alsoBlock
        Task {
            let outcome = await session.sendReport(prompt, note: note, alsoBlock: alsoBlock, blockOnly: blockOnly)
            doneTitle = outcome.title
            doneText = outcome.text
            busy = false
        }
    }
}

/// An account made without an email: add one (a code by email), and everything in it stays.
struct KeepAccountSheet: View {
    let session: Session
    @Environment(\.dismiss) var dismiss
    @State var email = ""
    @State var code = ""
    @State var codeSent = false
    @State var working = false
    @State var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Email", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if codeSent { TextField("Code from the email", text: $code).keyboardType(.numberPad) }
                } footer: {
                    if let problem { Text(problem).foregroundStyle(Color(css: session.colors.fgDanger)) } else { Text("Your lists and everything in them stay.") }
                }
                Button(codeSent ? "Keep My Lists" : "Email Me a Code") {
                    working = true
                    problem = nil
                    Task {
                        do {
                            if codeSent {
                                try await session.addEmail(email, code: code)
                                dismiss()
                            } else {
                                if let dev = try await session.requestEmailCode(email) { code = dev }
                                codeSent = true
                            }
                        } catch {
                            problem = UserFacingError.words(for: error)
                        }
                        working = false
                    }
                }
                .disabled(working || email.isEmpty || (codeSent && code.isEmpty))
            }
            .navigationTitle("Keep Your Lists")
            .toolbar { Button("Cancel") { dismiss() } }
        }
    }
}

extension Color {
    /// A theme colour ("#rrggbb" or "rgba(r,g,b,a)", WxCore ColorSet) as a SwiftUI colour.
    init(css: String) {
        if css.hasPrefix("#") {
            let c = ColorSystem.M.rgb(css)
            self.init(red: c[0] / 255, green: c[1] / 255, blue: c[2] / 255)
            return
        }
        let inside = css.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
        let parts = inside.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        if parts.count == 4 {
            self.init(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, opacity: parts[3])
        } else {
            self = .primary
        }
    }
}

extension View {
    /// `themed` and `themedRow` for a small sheet that isn't given the session (it's also asked for a name while signing in).
    @ViewBuilder func themedIfSignedIn() -> some View {
        if let session = AppModel.shared.session { themed(session) } else { self }
    }
    @ViewBuilder func themedRowIfSignedIn() -> some View {
        if let session = AppModel.shared.session { themedRow(session) } else { self }
    }

    /// A row on the theme's raised surface.
    func themedRow(_ session: Session) -> some View {
        listRowBackground(Color(css: session.colors.bgRaised))
    }

    /// A list on the theme's background, its rows on the theme's raised surface.
    func themed(_ session: Session) -> some View {
        let colors = session.colors
        return self
            .scrollContentBackground(.hidden)
            .background(Color(css: colors.bgBase))
            .toolbarBackground(Color(css: colors.bgBase), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            // Skip reads the bar's colour once per screen: a new theme makes the screen anew.
            .id(colors.bgBase)
    }
}

/// Remind Me, as on the iPhone (WxCore When, fixtures/when.json): off or on (switching it on picks
/// the time `When.switchOn` says), days before a due date, a quick time, or a day and time picked.
struct RemindMe: View {
    let session: Session
    let task: TaskRecord
    @Binding var picking: Bool
    @Binding var at: Date
    @Binding var problem: String?

    var body: some View {
        let today = Store.localDate()
        let current = session.reminder(task.id)
        let time: String? = {
            switch current {
            case .off: return nil
            case let .relative(_, t): return t
            case let .fixed(_, t): return t
            }
        }()
        Menu {
            if current == .off {
                Button("Remind Me") { set(When.switchOn(due: task.dueDate, today: today, now: Self.clock(Date()))) }
            } else {
                Button("Off") { set(.off) }
                if let due = task.dueDate, let time {
                    ForEach(When.offsetChoices, id: \.dayOffset) { choice in
                        Button(choice.label + ", " + When.shortDate(When.shift(due, choice.dayOffset), today: today)) {
                            set(.relative(dayOffset: choice.dayOffset, time: time))
                        }
                        // Past ones can't be picked, as on the iPhone.
                        .disabled(ReminderRule.resolve(due: due, dayOffset: choice.dayOffset, time: time, zone: .current) <= Date())
                    }
                }
                ForEach(When.quickTimes, id: \.self) { t in
                    Button("At " + t) { set(Self.moved(current, to: t)) }
                }
            }
            Button("Pick a Day and Time…") { at = Date().addingTimeInterval(3600); picking = true }
        } label: {
            LabeledContent("Remind Me", value: When.summary(current, task: task, today: today))
        }
        if picking {
            DatePicker("Remind me at", selection: $at, displayedComponents: [.date, .hourAndMinute])
            Button("Set Reminder") {
                if set(.fixed(day: Store.localDate(at), time: Self.clock(at))) { picking = false }
            }
        }
        if let reminder = (try? session.store.reminder(forTask: task.id)) ?? nil, let note = When.snoozeNote(reminder, due: task.dueDate) {
            Text(note).font(.footnote).foregroundStyle(Color(css: session.colors.fgSecondary))
        }
        if let problem { Text(problem).font(.footnote).foregroundStyle(Color(css: session.colors.fgDanger)) }
    }

    @discardableResult
    func set(_ summary: When.Summary) -> Bool {
        let ok = session.remind(task.id, summary, due: task.dueDate)
        problem = ok ? nil : "That time has already passed. Pick a later one."
        return ok
    }

    /// A new time: a relative reminder keeps its offset, a fixed one its day.
    static func moved(_ s: When.Summary, to time: String) -> When.Summary {
        switch s {
        case .off: return .off
        case let .relative(offset, _): return .relative(dayOffset: offset, time: time)
        case let .fixed(day, _): return .fixed(day: day, time: time)
        }
    }

    /// "HH:mm" here.
    static func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}

/// Text being edited in a sheet: a comment, or a link's address or title.
struct Editing: Identifiable {
    enum What { case comment, linkAddress, linkTitle }
    let id: String
    let title: String
    let text: String
    let what: What
}

/// Repeat ▸ Custom…, as on the iPhone (WxCore When.Repeat, fixtures/when.json custom_repeat): every
/// how many, the unit, and a weekly repeat's weekdays (the last one stays on). Each change is written.
struct CustomRepeat: View {
    let session: Session
    let task: TaskRecord
    let repeating: When.Repeat

    var body: some View {
        let n = repeating.interval ?? 1
        let today = Store.localDate()
        HStack {
            Text("Every")
            Spacer()
            Button("−") { session.setRepeat(task.id, repeating.every(n - 1)) }
                .buttonStyle(.bordered).disabled(n <= 1)
            Text("\(n)").frame(minWidth: 28)
            Button("+") { session.setRepeat(task.id, repeating.every(n + 1)) }
                .buttonStyle(.bordered).disabled(n >= When.Repeat.maxInterval)
            Menu {
                ForEach(When.Repeat.units, id: \.self) { unit in
                    Button(When.Repeat.unitWord(unit, n)) { session.setRepeat(task.id, repeating.unit(unit, due: task.dueDate, today: today)) }
                }
            } label: {
                Text(When.Repeat.unitWord(repeating.type ?? "week", n))
            }
        }
        if repeating.type == "week" {
            HStack(spacing: 4) {
                ForEach(1...7, id: \.self) { day in
                    let on = repeating.days?.contains(day) ?? false
                    Button(String(When.weekdayShort[day - 1].prefix(2))) { session.setRepeat(task.id, repeating.toggling(day)) }
                        .buttonStyle(.plain)
                        .font(.footnote)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .background(Capsule().fill(on ? Color(css: session.colors.buttons) : Color.secondary.opacity(0.12)))
                        .accessibilityLabel(Text(When.weekdayShort[day - 1]))
                }
            }
        }
    }
}

/// When a to-do is due, with its reminder and repeat: the When chip's sheet (the iPhone's DuePlanView).
struct WhenSheet: View {
    let session: Session
    let task: TaskRecord
    @State var day = Date()
    @State var pickingDate = false
    /// Repeat ▸ Custom… picked: its editor shows (it shows anyway for a repeat the menu can't).
    @State var customRepeat = false
    @State var pickingReminder = false
    @State var reminderAt = Date()
    @State var reminderProblem: String?
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let _ = session.version
        let task = session.task(self.task.id) ?? self.task
        NavigationStack {
            Form {
                Section {
                    let s = When.shortcuts(today: Store.localDate())
                    Button("Today") { session.setDue(task.id, s.today) }
                    Button("Tomorrow") { session.setDue(task.id, s.tomorrow) }
                    Button("Next Week") { session.setDue(task.id, s.nextWeek) }
                    Button("Pick a Date…") { pickingDate.toggle() }
                    if pickingDate {
                        DatePicker("Date", selection: $day, displayedComponents: .date)
                        Button("Set Due Date") {
                            session.setDue(task.id, Store.localDate(day))
                            pickingDate = false
                        }
                    }
                    if task.dueDate != nil {
                        Button("Remove Due Date", role: .destructive) { session.setDue(task.id, nil) }
                    }
                } header: {
                    Text(task.dueDate.map { DueLabel.long($0, today: Store.localDate()) } ?? "No Due Date").textCase(nil)
                }
                .themedRow(session)
                // With no due date too, as on the iPhone: a reminder on its own, and a repeat makes it due today.
                Section {
                    RemindMe(session: session, task: task, picking: $pickingReminder, at: $reminderAt, problem: $reminderProblem)
                    let repeating = When.Repeat(task)
                    Menu {
                        ForEach(When.repeatChoices, id: \.label) { choice in
                            Button(choice.label) { customRepeat = false; session.setRepeat(task.id, choice) }
                        }
                        Button("Custom…") {
                            customRepeat = true
                            let started = repeating.started(due: task.dueDate, today: Store.localDate())
                            if started != repeating { session.setRepeat(task.id, started) }
                        }
                    } label: {
                        LabeledContent("Repeat", value: repeating.label)
                    }
                    if customRepeat || repeating.needsEditor {
                        CustomRepeat(session: session, task: task, repeating: repeating)
                    }
                    if task.recurrenceType != nil {
                        Menu {
                            Button(When.countsFromLabel(completed: false)) { session.setRepeatFrom(task.id, completed: false) }
                            Button(When.countsFromLabel(completed: true)) { session.setRepeatFrom(task.id, completed: true) }
                        } label: {
                            LabeledContent(When.countsFrom, value: When.countsFromLabel(completed: task.repeatsFromCompletion))
                        }
                    }
                }
                .themedRow(session)
            }
            .settingsPage(session)
            .navigationTitle("When")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.settingsButton(session) }
            }
        }
    }
}
