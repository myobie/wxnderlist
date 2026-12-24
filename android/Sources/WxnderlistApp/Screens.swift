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
        .background(Color(css: colors.bgBase))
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
    @State var heights: [String: Double] = [:]

    var body: some View {
        // Every view that draws from the session reads `version` in its body, so Skip
        // redraws it on every store change: a read inside a method of the session isn't seen.
        let _ = session.version
        let counts = session.openCounts()
        NavigationStack(path: Binding(get: { session.path }, set: { session.path = $0 })) {
            List {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Color(css: session.colors.fgSecondary))
                        TextField("Search", text: $query)
                    }
                    .themedRow(session)
                }
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section("Results") {
                        ForEach(session.search(query), id: \.task.id) { hit in
                            NavigationLink(value: TaskRoute(id: hit.task.id)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(hit.task.title).strikethrough(hit.task.completed)
                                    if hit.kind != "task" { Text(hit.snippet.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                                }
                            }
                            .themedRow(session)
                        }
                    }
                } else {
                // Invitations lead the first section: an empty section of their own still takes room in Skip's List.
                let invitations = session.invitations()
                Section {
                    ForEach(invitations) { InvitationRow(session: session, invitation: $0).themedRow(session) }
                    if let inbox = session.inbox {
                        NavigationLink(value: Place.list(inbox.id)) {
                            HomeRow(symbol: "envelope", title: "Inbox", count: counts[inbox.id] ?? 0, tint: Color(css: session.colors.navIcon))
                        }
                        .themedRow(session)
                    }
                    ForEach(session.smartLists(), id: \.0.rawValue) { kind, count in
                        NavigationLink(value: Place.smart(kind.rawValue)) {
                            HomeRow(symbol: androidSymbol(kind.symbol), title: kind.title, count: kind == .completed ? 0 : count, tint: Color(css: session.colors.navIcon))
                        }
                        .themedRow(session)
                    }
                }
                Section("Lists") {
                    let marks = session.shareMarks()
                    let items = session.sidebar()
                    ForEach(homeRows(shown(items)), id: \.id) { row in
                        switch row {
                        case .list(let l):
                            draggable(ListLink(list: l, count: counts[l.id] ?? 0, shared: marks[l.id], tint: Color(css: session.colors.navIcon)),
                                      id: "list:" + l.id, items: items).themedRow(session)
                        case .child(let l):
                            ListLink(list: l, count: counts[l.id] ?? 0, shared: marks[l.id], tint: Color(css: session.colors.navIcon)).padding(.leading, 20)
                                .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { heights["child:" + l.id] = $0 }
                                .themedRow(session)
                        case .folder(let item, let title):
                            FolderRow(session: session, item: item, title: title, closed: $closed)
                                .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { heights[item.id] = $0 }
                                .themedRow(session)
                        }
                    }
                }
                let tags = session.tags()
                if !tags.isEmpty {
                    Section("Tags") {
                        ForEach(tags, id: \.self) { tag in
                            NavigationLink(value: TagRoute(tag: tag)) { HomeRow(symbol: "list.bullet", title: "#" + tag, count: 0, tint: Color(css: session.colors.navIcon)) }.themedRow(session)
                        }
                    }
                }
                }
                if let words = session.syncWords {
                    Section { Text(words).font(.footnote).foregroundStyle(.secondary).themedRow(session) }
                }
            }
            .themed(session)
            .navigationTitle(session.myName)
            .sheet(item: Binding(get: { session.reporting }, set: { session.reporting = $0 })) { item in
                ReportSheet(session: session, prompt: item.prompt)
            }
            .navigationDestination(for: Place.self) { place in
                ListScreen(session: session, place: place)
            }
            .navigationDestination(for: TaskRoute.self) { route in
                TaskScreen(session: session, taskID: route.id)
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
                NavigationLink(value: ActivityRoute()) {
                    Image(systemName: session.unreadActivity > 0 ? "bell.fill" : "bell")
                }
                NavigationLink(value: SettingsRoute()) { PersonDot(session: session, userID: session.me, size: 30) }
                    .accessibilityLabel(Text("Settings"))
                Menu {
                    Button("New List") { naming = .newList }
                    Button("New Folder") { naming = .newFolder }
                    Button("New Shared Folder") { naming = .newSharedFolder }
                    Divider()
                    Button("Sort Lists A–Z") { session.sortListsAlphabetically() }
                    Button("Join with Invite Link…") { naming = .join }
                } label: {
                    Image(systemName: "plus")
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
        homeRows([item]).map { heights[$0.id] ?? 52 }.reduce(0, +)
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
    func draggable(_ link: ListLink, id rowID: String, items: [Store.SidebarItem]) -> some View {
        let id = items.first { if case .list(let l, _) = $0 { "list:" + l.id == rowID } else { false } }?.id
        let held = id != nil && dragging?.id == id
        return link
            .background(held ? Color(css: session.colors.solidBase).opacity(0.18) : Color.clear)
            .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { heights[rowID] = $0 }
            .longPressDrag(onStart: {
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
                    .onSubmit { finish() }
            }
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
                Text(title).fontWeight(.semibold)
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
        .sheet(isPresented: $sharing) {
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

struct ListLink: View {
    let list: ListRecord
    let count: Int
    var shared: ShareMark? = nil
    var tint: Color = .secondary

    var body: some View {
        NavigationLink(value: Place.list(list.id)) {
            HomeRow(symbol: "list.bullet", title: list.sidebarName, count: count, emoji: list.emoji, tint: tint, shared: shared)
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
            if let emoji { Text(emoji).frame(width: 28) } else { Image(systemName: symbol).foregroundStyle(tint).frame(width: 28) }
            Text(title).padding(.leading, 8)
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
func androidSymbol(_ name: String) -> String {
    switch name {
    case "tray", "tray.full": "list.bullet"
    case "calendar.day.timeline.right": "calendar"
    case "star": "star.fill"
    case "hexagon": "person.crop.circle"
    default: name
    }
}

/// A list's or smart list's to-dos: open ones, then completed ones. Tap the box to complete;
/// hold a row and drag to move it (where the order is by hand), swipe it for its menu.
struct ListScreen: View {
    let session: Session
    let place: Place
    /// The row held and being dragged: its id, the rows it moves among, and how far it's gone (WxCore RowDrag).
    @State var dragging: (id: String, rows: [String], drag: RowDrag)?
    /// Each row's drawn height, for where a dragged row lands.
    @State var heights: [String: Double] = [:]

    var body: some View {
        let _ = session.version
        let (open, done) = session.tasks(place)
        let isCompleted: Bool = { if case .smart("completed") = place { true } else { false } }()
        let isList: Bool = { if case .list = place { true } else { false } }()
        let listID: String? = { if case .list(let id) = place { id } else { nil } }()
        let people = listID.map { session.people(of: $0) } ?? []
        List {
            // A shared list's people (a green ring for those looking at it now, yellow if idle), the
            // filter pills and the add field, in one section: a section that's empty, even one behind
            // an `if`, still takes room in Skip's List.
            let bar = session.filterBar(place)
            Section {
                if !people.isEmpty { PeopleRow(session: session, people: people).themedRow(session) }
                if let bar { FilterPills(session: session, place: place, bar: bar).themedRow(session) }
                if !isCompleted {
                    AddTaskField(session: session, place: place).themedRow(session)
                }
            }
            let view: GroupedView = { switch place { case .list(let id): .list(id); case .smart(let raw): .smart(Store.SmartList(rawValue: raw) ?? .all) } }()
            let grouping = session.grouping(view)
            if let sections = session.sections(open, by: grouping) {
                // Within a group, where its order is by position: next to its neighbours there.
                let movable = session.canReorderInGroups(place, grouping)
                ForEach(sections, id: \.id) { section in
                    Section(section.title) {
                        let rows = section.tasks.map(\.id)
                        ForEach(shown(section.tasks), id: \.id) { task in
                            draggable(TaskLine(session: session, task: task, showList: grouping != .list && !isList,
                                               moving: movable ? (place, rows) : nil), id: task.id, rows: movable ? rows : nil)
                        }
                    }
                }
            } else {
                Section {
                    let movable = session.canReorder(place)
                    let rows = open.map(\.id)
                    ForEach(shown(open), id: \.id) { task in
                        draggable(TaskLine(session: session, task: task, showList: !isList, moving: movable ? (place, rows) : nil),
                                  id: task.id, rows: movable ? rows : nil)
                    }
                }
            }
            if !done.isEmpty {
                Section(isCompleted ? "" : "Completed") {
                    ForEach(done, id: \.id) { task in
                        TaskLine(session: session, task: task, showList: !isList)
                    }
                }
            }
        }
        .themed(session)
        .navigationTitle(session.title(place))
        .toolbar {
            if session.canUndo {
                Button("Undo") { session.undoDelete() }
            }
            ListMenuButton(session: session, place: place)
        }
        .onAppear { session.showing(list: listID, task: nil) }
        .onDisappear { session.closed(list: listID, task: nil) }
    }
}

extension ListScreen {
    /// The rows in the order a drag shows them: the held row where it would land (WxCore RowDrag).
    func shown(_ tasks: [TaskRecord]) -> [TaskRecord] {
        guard let dragging, dragging.rows == tasks.map(\.id),
              let move = dragging.drag.move(heights: dragging.rows.map { heights[$0] ?? 56 }) else { return tasks }
        var moved = tasks
        moved.move(fromOffsets: move.from, toOffset: move.to)
        return moved
    }

    /// A row that a hold then a drag moves among `rows` (nil: it can't move). Held, it's raised and
    /// takes its place among the others as the finger passes them; letting go writes the move
    /// (as `onMove` would). Rows are drawn in cells that clip, so it changes places rather than
    /// sliding over the others.
    func draggable(_ line: TaskLine, id: String, rows: [String]?) -> some View {
        let held = dragging?.id == id
        return line
            .background(held ? Color(css: session.colors.solidBase).opacity(0.18) : Color.clear)
            .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { heights[id] = $0 }
            .longPressDrag(onStart: {
                guard let rows, let index = rows.firstIndex(of: id) else { return }
                dragging = (id, rows, RowDrag(index: index, distance: 0))
            }, onMove: { distance in
                guard let current = dragging, current.id == id else { return }
                dragging = (id, current.rows, RowDrag(index: current.drag.index, distance: distance))
            }, onEnd: { ended in
                guard let current = dragging, current.id == id else { return }
                // The move first, so the rows don't flick back to where they were for a frame.
                if ended, let move = current.drag.move(heights: current.rows.map { heights[$0] ?? 56 }) {
                    session.reorder(place, rows: current.rows, from: move.from, to: move.to)
                }
                dragging = nil
            })
    }
}

func view(_ place: Place) -> GroupedView {
    switch place {
    case .list(let id): return .list(id)
    case .smart(let raw): return .smart(Store.SmartList(rawValue: raw) ?? .all)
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
                Text(session.initials(userID))
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundStyle(Color(css: colors.fgPrimary))
                    .frame(width: size, height: size)
                    .background(Circle().fill(Color(css: colors.fillBase)))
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

/// The people of a shared list, those here first (ListPeople on the iPhone); "+N" past eight.
struct PeopleRow: View {
    let session: Session
    let people: [(userID: String, idle: Bool?)]

    var body: some View {
        let shown = Array(people.prefix(8))
        HStack(spacing: 6) {
            ForEach(shown, id: \.userID) { p in
                // An agent: its colour, as on its rows.
                if let agent = session.store.agentFace(for: p.userID) {
                    AgentDot(session: session, color: agent.color, size: 30).accessibilityLabel(Text(agent.label))
                } else {
                    PersonDot(session: session, userID: p.userID, idle: p.idle)
                }
            }
            if people.count > shown.count { Text("+\(people.count - shown.count)").font(.caption).foregroundStyle(.secondary) }
            Spacer()
        }
    }
}

/// The filter pills above a list (WxCore ItemFilter.Bar): All, then tags or kinds, with counts.
/// In a list with both, the All pill is a menu that switches between them.
struct FilterPills: View {
    let session: Session
    let place: Place
    let bar: ItemFilter.Bar

    var body: some View {
        let _ = session.version
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(bar.pills, id: \.filter.id) { pill in
                    let on = pill.filter == bar.selected
                    if bar.switchable && (pill.filter == .all || pill.filter == .allTypes) {
                        Menu {
                            Button("All tags") { session.pick(.all, in: place) }
                            Button("All types") { session.pick(.allTypes, in: place) }
                        } label: { label(pill, on: on, menu: true) }
                    } else {
                        Button { session.pick(pill.filter, in: place) } label: { label(pill, on: on, menu: false) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    var colors: ColorSet.Colors { session.colors }

    func label(_ pill: ItemFilter.Pill, on: Bool, menu: Bool) -> some View {
        HStack(spacing: 4) {
            Text(pill.label)
            Text("\(pill.count)").foregroundStyle(on ? Color(css: colors.onFilterOn).opacity(0.8) : Color(css: colors.fgSecondary))
            if menu { Image(systemName: "chevron.down").font(.caption) }
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .foregroundStyle(on ? Color(css: colors.onFilterOn) : Color(css: colors.fgPrimary))
        .background(on ? Color(css: colors.filterOn) : Color(css: colors.fillBase))
        .clipShape(Capsule())
    }
}

/// Opens a to-do's detail.
struct TaskRoute: Hashable {
    let id: String
}

/// A to-do's row, from WxCore's TaskRowContent as on the iPhone: the circle, the title,
/// then the list's name (in smart lists), the due date, subtasks done, comments and the star.
/// Tap the circle to complete, the row to open it; hold it for its menu.
struct TaskLine: View {
    let session: Session
    let task: TaskRecord
    var showList = false
    /// Where it can be dragged: the place and the ids it moves among, in their drawn order. A long
    /// press drags it there, so its menu comes from a swipe instead (and has Move Up and Move Down).
    var moving: (place: Place, rows: [String])? = nil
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
                .confirmationDialog(task.title, isPresented: $showingMenu) { items }
        }
    }

    @ViewBuilder var swipeButtons: some View {
        Button("Delete", role: .destructive) { session.delete(task.id) }.tint(Color(css: session.colors.fgDanger))
        Button("More") { showingMenu = true }.tint(Color(css: session.colors.fgTertiary))
    }

    var line: some View {
        let row = session.row(task, showList: showList)
        return HStack(spacing: 12) {
            if task.kind == .todo {
                Button {
                    session.setCompleted(task.id, !task.completed)
                } label: {
                    CompleteBox(session: session, done: task.completed)
                }
                .buttonStyle(.plain)
            } else {
                // A page, link or file has no box: a small tile says what it is (the iPhone's KindTileView).
                if task.kind == .link, let address = task.url {
                    LinkThumb(address: address)
                } else {
                    KindTile(kind: task.kind, fileType: ItemFilter.fileType(task, store: session.store))
                }
            }
            NavigationLink(value: TaskRoute(id: task.id)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .strikethrough(row.completed)
                        .foregroundStyle(row.completed ? .secondary : .primary)
                    let meta = RowSecondLine(row: row)
                    if !meta.isEmpty {
                        HStack(spacing: 8) {
                            if let list = row.listName { Text(list) }
                            if let detail = row.detail { Text(detail).lineLimit(1) }
                            if row.repeats { Text("Repeats") }
                            if row.subtasksTotal > 0 { Text("\(row.subtasksDone)/\(row.subtasksTotal)") }
                            if row.comments > 0 {
                                // New comments (unread here): bold, in the theme's link colour, as on the iPhone.
                                if row.unreadComments > 0 {
                                    Text("\(row.comments) comment\(row.comments == 1 ? "" : "s"), \(row.unreadComments) new")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(Color(css: session.colors.link))
                                } else {
                                    Text("\(row.comments) comment\(row.comments == 1 ? "" : "s")")
                                }
                            }
                            // An agent's work on it: Waiting, then Working (WxCore AgentWorkStatus), in its colour.
                            if let agent = row.agent, let status = agent.status {
                                Text(status.label).foregroundStyle(Color(css: agent.color.hex(dark: session.colors.dark)))
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Who else has this to-do open now.
            let lookers = session.lookers(task.id)
            if !lookers.isEmpty {
                HStack(spacing: 2) {
                    ForEach(lookers.prefix(3), id: \.self) { PersonDot(session: session, userID: $0, idle: false, size: 22) }
                }
            }
            // Who it's assigned to: an agent's colour, or a person's initials.
            if let agent = row.agent {
                AgentDot(session: session, color: agent.color, size: 22)
                    .accessibilityLabel(Text(agent.label))
            } else if let assignee = task.assigneeID {
                PersonDot(session: session, userID: assignee, idle: nil, size: 22)
            }
            if let due = row.due {
                Text(due.label).font(.footnote).foregroundStyle(dueColor(due.tone, session.colors))
            }
            Button { session.setStarred(task.id, !task.starred) } label: {
                Image(systemName: "star.fill")
                    .foregroundStyle(Color(css: task.starred ? session.colors.ribbon : session.colors.fillBase))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(task.starred ? "Unstar" : "Star"))
        }
        .themedRow(session)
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
            Button("Due Today") { session.setDue(task.id, Store.localDate()) }
            Button("Due Tomorrow") { session.setDue(task.id, When.shortcuts(today: Store.localDate()).tomorrow) }
            if task.dueDate != nil { Button("Remove Due Date") { session.setDue(task.id, nil) } }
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

/// Whether a row has a second line.
struct RowSecondLine {
    let row: TaskRowContent
    var isEmpty: Bool { row.listName == nil && row.detail == nil && !row.repeats && row.subtasksTotal == 0 && row.comments == 0 && row.agent?.status == nil }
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

/// "Add a to-do…" at the top of a list. Its text is its own, so a key redraws only it, not the list.
struct AddTaskField: View {
    let session: Session
    let place: Place
    @State var text = ""
    @FocusState var adding: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "plus").foregroundStyle(Color(css: session.colors.fgSecondary)).frame(width: 24)
            TextField("Add a to-do…", text: $text)
                .focused($adding)
        }
        .onSubmit {
            session.add(text, to: place)
            text = ""
            // Android drops focus on Return: take it back, to keep adding.
            Task {
                try? await Task.sleep(nanoseconds: 150_000_000)
                adding = true
            }
        }
    }
}

/// A to-do: its title, star, when it's due and repeats, its list, its page (writing,
/// subtasks, links and files where the page places them) and its comments.
struct TaskScreen: View {
    let session: Session
    let taskID: String
    // The text fields keep their own text, in views of their own: a key typed redraws only its field,
    // not this whole screen (redrawing it on every key fell behind fast typing and lost keys).
    @State var pickingDate = false
    @State var attaching = false
    @State var linking = false
    @State var picked: URL?
    @State var pickedName: String?
    @State var pickedType: String?
    @State var day = Date()
    /// A comment being edited.
    @State var editing: Editing?
    /// Repeat ▸ Custom… picked: its editor shows (it shows anyway for a repeat the menu can't).
    @State var customRepeat = false
    @State var pickingReminder = false
    @State var reminderAt = Date()
    @State var reminderProblem: String?
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let _ = session.version
        if let task = session.task(taskID) {
            List {
                Section {
                    // The title and its chips in one row: no divider between them.
                    VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        Button { session.setCompleted(task.id, !task.completed) } label: { CompleteBox(session: session, done: task.completed, size: 28) }
                            .buttonStyle(.plain)
                            .padding(.top, 2)
                        TitleField(session: session, task: task)
                        Button { session.setStarred(task.id, !task.starred) } label: {
                            Image(systemName: "star.fill").foregroundStyle(Color(css: task.starred ? session.colors.ribbon : session.colors.fillBase))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                        .accessibilityLabel(Text(task.starred ? "Unstar" : "Star"))
                    }
                    // When it's due and who it's for, as chips under the title (as on the iPhone).
                    HStack(spacing: 8) {
                        Menu {
                            let s = When.shortcuts(today: Store.localDate())
                            Button("Today") { session.setDue(task.id, s.today) }
                            Button("Tomorrow") { session.setDue(task.id, s.tomorrow) }
                            Button("Next Week") { session.setDue(task.id, s.nextWeek) }
                            Button("Pick a Date…") { pickingDate = true }
                            if task.dueDate != nil { Button("Remove Due Date") { session.setDue(task.id, nil) } }
                        } label: {
                            let due = task.dueDate.map { DueLabel.short($0, today: Store.localDate()) }
                            let tone = session.row(task, showList: false).due?.tone
                            DetailChip(session: session, symbol: "calendar", label: due ?? "Due", tint: tone.map { dueColor($0, session.colors) })
                        }
                        let people = session.people(inList: task.listID)
                        if people.contains(where: { $0 != session.me }) {
                            Menu {
                                Button("Nobody") { session.assign(task.id, to: nil) }
                                ForEach(people, id: \.self) { id in
                                    Button(id == session.me ? "Me" : session.name(id)) { session.assign(task.id, to: id) }
                                }
                            } label: {
                                DetailChip(session: session, symbol: "person", label: task.assigneeID.map { $0 == session.me ? "Me" : session.name($0) } ?? "Who",
                                           tint: task.assigneeID == nil ? nil : Color(css: session.colors.fgPrimary))
                            }
                        }
                        Spacer()
                    }
                    .padding(.leading, 40)
                    }
                    if pickingDate {
                        DatePicker("Date", selection: $day, displayedComponents: .date)
                        Button("Set Due Date") {
                            session.setDue(task.id, Store.localDate(day))
                            pickingDate = false
                        }
                    }
                }
                .themedRow(session)
                // Reminders and repeats belong to a due date: shown once it has one.
                if task.dueDate != nil {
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
                    }
                    .themedRow(session)
                }
                Section("Page") {
                    ForEach(Array(session.page(task.id).enumerated()), id: \.offset) { _, drawn in
                        PagePart(session: session, taskID: task.id, drawn: drawn)
                    }
                    // Items linked to this one (WxCore relatedItems), under the page as on the iPhone: open
                    // one, or Unlink. Here, not a section of their own: an empty one still takes room.
                    ForEach(session.related(task.id), id: \.link.id) { entry in
                        RelatedRow(session: session, entry: entry)
                    }
                    // An empty box in front, lined up with the subtasks above.
                    HStack(spacing: 12) {
                        CompleteBox(session: session, done: false, size: 24).opacity(0.5)
                        AddSubtaskField(session: session, taskID: task.id)
                    }
                    WritingField(session: session, taskID: task.id)
                    Button("Link an Item…") { linking = true }
                        .sheet(isPresented: $linking) { LinkItemSheet(session: session, taskID: task.id) }
                    Button("Attach a File…") { attaching = true }
                        // Skip's document picker: Android's own, which hands back a copy with its name and
                        // type. On the button itself: on the section it stopped opening once the page's rows
                        // had sheets of their own.
                        .withDocumentPicker(isPresented: $attaching, allowedContentTypes: [.item], selectedDocumentURL: $picked,
                                            selectedFilename: $pickedName, selectedFileMimeType: $pickedType)
                        .onChange(of: picked) { _, url in
                            guard let url else { return }
                            session.attach(url, name: pickedName, type: pickedType, to: task.id)
                            picked = nil
                        }
                }
                .themedRow(session)
                Section("Comments") {
                    ForEach(session.comments(task.id), id: \.id) { c in
                        // As on the iPhone: their picture, the words, then who and when.
                        HStack(alignment: .top, spacing: 10) {
                            PersonDot(session: session, userID: c.authorID, size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.text)
                                Text(session.name(c.authorID) + (commentTime(c.createdAt).map { " · " + $0 } ?? ""))
                                    .font(.caption)
                                    .foregroundStyle(Color(css: session.colors.fgSecondary))
                            }
                        }
                        .contextMenu {
                            if c.authorID == session.me { Button("Edit…") { editing = Editing(id: c.id, title: "Edit Comment", text: c.text, what: .comment) } }
                            if let prompt = session.reportPrompt(c) {
                                Button(prompt.menuTitle) { session.report(prompt) }
                            }
                        }
                    }
                    CommentField(session: session, task: task)
                }
                .themedRow(session)
                // Who made it, and who ticked it (as the iPhone's ⋯ and the web say).
                if task.createdByID != nil || (task.completed && task.completedByID != nil) {
                    Section {
                        VStack(alignment: .leading, spacing: 2) {
                            if let creator = task.createdByID { Text("Created by \(session.name(creator))") }
                            if task.completed, let finisher = task.completedByID { Text("Completed by \(session.name(finisher))") }
                        }
                        .font(.footnote)
                        .foregroundStyle(Color(css: session.colors.fgSecondary))
                        .listRowBackground(Color(css: session.colors.bgBase))
                    }
                }
            }
            .themed(session)
            .navigationTitle(session.list(task.listID)?.sidebarName ?? "")
            .toolbar {
                // What the iPhone's ⋯ has.
                Menu {
                    Menu("Move to List") {
                        ForEach(session.lists(), id: \.id) { l in
                            Button(l.sidebarName) { session.move(task.id, to: l.id) }
                        }
                    }
                    Button("History") { session.path.append(Session.HistorySubject.task(task.id)) }
                    Button("Copy Link") { UIPasteboard.general.string = TaskLink.url(for: task.id).absoluteString }
                    let markdown = session.pageMarkdown(task.id)
                    if !markdown.isEmpty { Button("Copy Page as Markdown") { UIPasteboard.general.string = markdown } }
                    if task.kind != .todo {
                        Button("Turn Into To-Do") { session.setKind(task.id, .todo) }
                    } else if !task.completed {
                        Button("Turn Into Page") { session.setKind(task.id, .page) }
                    }
                    Divider()
                    Button("Delete To-Do", role: .destructive) {
                        session.delete(task.id)
                        dismiss()
                    }
                } label: {
                    Image(systemName: "ellipsis").accessibilityLabel(Text("More"))
                }
            }
            .sheet(item: $editing) { e in
                NameSheet(title: e.title, initial: e.text) { session.editComment(e.id, $0) }
            }
            .onAppear {
                session.showing(list: task.listID, task: task.id)
                session.markRead(task.id)
            }
            .onDisappear {
                session.closed(list: task.listID, task: task.id)
            }
        } else {
            Text("This to-do was deleted.").foregroundStyle(.secondary)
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
            .onSubmit { save() }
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

/// "Add a subtask": Return adds it.
struct AddSubtaskField: View {
    let session: Session
    let taskID: String
    @State var text = ""

    var body: some View {
        TextField("Add a subtask", text: $text)
            .onSubmit { session.addSubtask(taskID, text); text = "" }
    }
}

/// "Write on the page": Add puts it at the page's end.
struct WritingField: View {
    let session: Session
    let taskID: String
    @State var text = ""

    var body: some View {
        HStack {
            TextField("Write on the page", text: $text, axis: .vertical)
            Button("Add") { session.write(taskID, text); text = "" }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}

/// The comment being written, sent with the paper plane, with the people an "@…" could be.
struct CommentField: View {
    let session: Session
    let task: TaskRecord
    @State var newComment = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TextField("Add a comment…", text: $newComment, axis: .vertical)
                let empty = newComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button { session.comment(task.id, newComment); newComment = "" } label: {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color(css: empty ? session.colors.fgTertiary : session.colors.onSolid))
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color(css: empty ? session.colors.fillBase : session.colors.solidBase)))
                }
                .buttonStyle(.plain)
                .disabled(empty)
                .accessibilityLabel(Text("Send"))
            }
            // An "@…" at the comment's end: the people it could be, to tap (WxCore Mention, as on the iPhone).
            if let typing = Mention.typing(newComment, caret: newComment.count) {
                let names = (try? session.store.mentionNames(inList: task.listID, me: session.me)) ?? []
                let offers = Mention.offers(typing.query, names: names).map { names[$0] }
                if !offers.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(offers, id: \.self) { name in
                                Button("@" + name) { newComment = Mention.complete(newComment, typing, name: name).text }
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// A chip under a to-do's title (the iPhone's DetailChip): an icon and words, tinted when set.
struct DetailChip: View {
    let session: Session
    let symbol: String
    let label: String
    /// Set (a date, someone): drawn in this colour on a wash of it; nil, in the secondary colour.
    var tint: Color?

    var body: some View {
        let colors = session.colors
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.footnote)
            Text(label)
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .foregroundStyle(tint ?? Color(css: colors.fgSecondary))
        .background(tint.map { $0.opacity(0.14) } ?? Color(css: colors.fillBase))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

/// One part of a page: writing (edited in place), a divider, or a subtask, link or file.
struct PagePart: View {
    let session: Session
    let taskID: String
    let drawn: PageDrawn
    /// A link's address or title being edited.
    @State var editing: Editing?
    @Environment(\.openURL) var openURL

    var body: some View {
        let _ = session.version
        switch drawn {
        case .text(let block):
            PageTextField(session: session, taskID: taskID, block: block)
        case .divider:
            Divider()
        case .child(.subtask(let sub), let block):
            HStack(spacing: 12) {
                Button { session.setSubtask(sub.id, !sub.completed) } label: { CompleteBox(session: session, done: sub.completed, size: 24) }
                    .buttonStyle(.plain)
                Text(sub.title)
                    .strikethrough(sub.completed)
                    .foregroundStyle(sub.completed ? .secondary : .primary)
            }
            .contextMenu {
                moveButtons(block)
                Button("Delete Subtask", role: .destructive) { session.deleteSubtask(sub.id) }
            }
        case .child(.link(let link), let block):
            if let url = URL(string: link.url) {
                Link(destination: url) {
                    LinkTile(session: session, address: link.url, name: link.title)
                }
                // As on the iPhone: Open, Copy Address, Edit Address…, Rename… (WxCore editLinkAddress, renameLink).
                .contextMenu {
                    moveButtons(block)
                    Button("Open") { openURL(url) }
                    Button("Copy Address") { UIPasteboard.general.string = link.url }
                    Button("Edit Address…") { editing = Editing(id: link.id, title: "Edit Address", text: link.url, what: .linkAddress) }
                    Button("Rename…") { editing = Editing(id: link.id, title: "Rename Link", text: link.title ?? "", what: .linkTitle) }
                }
                .sheet(item: $editing) { e in
                    NameSheet(title: e.title, initial: e.text) { new in
                        if e.what == .linkAddress { session.editLinkAddress(e.id, new) } else { session.renameLink(e.id, new) }
                    }
                }
            }
        case .child(.file(let file), let block):
            FileTile(session: session, file: file, moves: block.map { b in
                (up: session.pageStep(taskID, block: b, up: true) != nil, down: session.pageStep(taskID, block: b, up: false) != nil,
                 move: { up in session.movePageBlock(taskID, block: b, up: up) })
            })
        case .end:
            EmptyView()
        }
    }

    /// Move Up and Move Down, where a step is possible (as the iPhone's menu).
    @ViewBuilder func moveButtons(_ block: String?) -> some View {
        if let block {
            if session.pageStep(taskID, block: block, up: true) != nil {
                Button("Move Up") { session.movePageBlock(taskID, block: block, up: true) }
            }
            if session.pageStep(taskID, block: block, up: false) != nil {
                Button("Move Down") { session.movePageBlock(taskID, block: block, up: false) }
            }
        }
    }
}

/// One item linked to a to-do: its title (or "Linked from …" for a link made in another list,
/// that list's to undo), its list when it's another; one you can't see says only that.
struct RelatedRow: View {
    let session: Session
    let entry: RelatedItem

    var body: some View {
        if let item = entry.item {
            NavigationLink(value: TaskRoute(id: item.id)) {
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
                        .onSubmit { if let first = found.items.first { link(first.item.id) } }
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

/// A link on a page: its page's picture filling a tile when it has one (WxCore LinkPreviews: read
/// on this phone, kept by address, never synced), then its title and site, as the iPhone's LinkTile.
struct LinkTile: View {
    let session: Session
    let address: String
    let name: String?
    @State var loaded: (address: String, preview: LinkPreview, image: URL?)?

    var body: some View {
        let found = loaded?.address == address ? loaded : nil
        let host = URL(string: address)?.host ?? address
        VStack(alignment: .leading, spacing: 4) {
            if let image = found?.image {
                AsyncImage(url: image) { picture in
                    picture.resizable().scaledToFill()
                } placeholder: {
                    RoundedRectangle(cornerRadius: 12).fill(Color(css: session.colors.fillBase))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 160)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            Text(name ?? found?.preview.title ?? address).lineLimit(2)
            Text(host).font(.caption).foregroundStyle(.secondary)
        }
        .task(id: address) {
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
    /// A photo shown full screen, in the app (as the iPhone's Quick Look), instead of a browser download.
    @State var viewing = false

    var body: some View {
        let _ = session.version
        let size = file.state == "pending" ? "Uploading…" : ByteCountFormatter.string(fromByteCount: Int64(file.byteSize), countStyle: .file)
        let isPhoto = file.contentType.hasPrefix("image/")
        Button { if isPhoto && photo != nil { viewing = true } else { session.openFile(file) } } label: {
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
                LabeledContent(file.name, value: size)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let moves {
                if moves.up { Button("Move Up") { moves.move(true) } }
                if moves.down { Button("Move Down") { moves.move(false) } }
            }
            Button("Open") { if isPhoto && photo != nil { viewing = true } else { session.openFile(file) } }
            if file.state == "ready" { Button("Save to…") { Task { await save() } } }
        }
        .sheet(isPresented: $viewing) {
            PhotoViewer(url: photo, name: file.name, save: { viewing = false; Task { await save() } })
        }
        // Download, as the iPhone's: Android's own Save dialog, for this one file.
        .withDocumentExporter(isPresented: $showingSave, contentType: .data, documentURL: saving) { _ in
            if let saving { try? FileManager.default.removeItem(at: saving.deletingLastPathComponent()) }
            saving = nil
        }
        // Until it's downloaded, try again at each change (a fresh launch would retry too).
        .task(id: "\(file.id)|\(file.state)|\(photo == nil ? session.version : -1)") {
            guard isPhoto, file.state == "ready", photo == nil else { return }
            photo = try? await FileCache.shared.file(file, engine: session.engine)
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

/// A photo on a black ground, fitted to the screen, with its name, Save to… and Done.
struct PhotoViewer: View {
    let url: URL?
    let name: String
    let save: () -> Void
    @Environment(\.dismiss) var dismiss

    var body: some View {
        ZStack {
            Color.black
            if let url {
                AsyncImage(url: url) { image in image.resizable().scaledToFit() } placeholder: { ProgressView() }
            }
            VStack {
                HStack {
                    Text(name).font(.subheadline).foregroundStyle(.white).lineLimit(1)
                    Spacer()
                    Button("Save to…") { save() }.foregroundStyle(.white)
                    Button("Done") { dismiss() }.foregroundStyle(.white).padding(.leading, 12)
                }
                .padding(16)
                Spacer()
            }
        }
    }
}

/// A text block, edited in place: it writes when you press Return or leave it, only
/// if it changed from where editing began.
struct PageTextField: View {
    let session: Session
    let taskID: String
    let block: PageBlock
    @State var text = ""
    @State var began: String?

    var body: some View {
        let _ = session.version
        if block.style?.isList == true {
            PageListField(session: session, taskID: taskID, block: block)
        } else {
            TextField("", text: $text, axis: .vertical)
                .font(font)
                .onAppear { if began == nil { text = block.text ?? ""; began = text } }
                .onSubmit { save() }
                .onDisappear { save() }
        }
    }

    var font: Font {
        switch block.style {
        case .heading: .title2.bold()
        case .subheading: .headline
        default: .body
        }
    }

    func save() {
        guard let began, text != began else { return }
        session.setText(taskID, block: block.id, text)
        self.began = text
    }
}

/// A bulleted, numbered or quoted block: each line an item with its mark, a field of its own.
/// Return adds an item below; an emptied item goes when the block is written.
struct PageListField: View {
    let session: Session
    let taskID: String
    let block: PageBlock
    @State var lines: [String] = []
    @State var began: [String]?

    var body: some View {
        let _ = session.version
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.indices), id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    mark(i)
                    PageLineField(initial: lines[i], commit: { text, more in
                        if i < lines.count { lines[i] = text }
                        if more { lines.insert("", at: min(i + 1, lines.count)) }
                        save()
                    })
                }
            }
        }
        .onAppear { if began == nil { lines = (block.text ?? "").components(separatedBy: "\n"); began = lines } }
    }

    @ViewBuilder func mark(_ i: Int) -> some View {
        let color = Color(css: session.colors.fgSecondary)
        switch block.style {
        case .number: Text("\(i + 1).").foregroundStyle(color).frame(minWidth: 18, alignment: .trailing)
        case .quote: Rectangle().fill(Color(css: session.colors.borderBase)).frame(width: 3, height: 20)
        default: Text("•").foregroundStyle(color).frame(minWidth: 18)
        }
    }

    func save() {
        guard let began, lines != began else { return }
        let kept = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        // A new empty item stays on screen to type into, but isn't written.
        session.setText(taskID, block: block.id, (kept.isEmpty ? [""] : kept).joined(separator: "\n"))
        self.began = lines
    }
}

/// One item of a bulleted, numbered or quoted block. Its text is its own until Return (`more`: an item
/// below) or it goes away: handing each key to the block redrew the block per key, and that lost keys.
struct PageLineField: View {
    let initial: String
    let commit: (String, Bool) -> Void
    @State var text = ""
    @State var began = false

    var body: some View {
        TextField("", text: $text)
            .onAppear { if !began { text = initial; began = true } }
            .onSubmit { commit(text, true) }
            .onDisappear { if began && text != initial { commit(text, false) } }
    }
}

/// The list's ⋯ menu, from WxCore's ListMenu sections (as on the iPhone), plus Rename,
/// Duplicate and Move to Folder for lists.
struct ListMenuButton: View {
    let session: Session
    let place: Place
    @State var renaming = false
    @State var sharing = false
    @State var confirming: ListLeaving?
    @State var showingHistory = false

    var body: some View {
        let _ = session.version
        let list: ListRecord? = { if case .list(let id) = place { session.list(id) } else { nil } }()
        let view: GroupedView = { switch place { case .list(let id): .list(id); case .smart(let raw): .smart(Store.SmartList(rawValue: raw) ?? .all) } }()
        let subject: ListMenu.Subject = list.map { .list(inbox: $0.isInbox, leaving: session.leaving($0)) } ?? .smart(view.smart ?? .all)
        let sections = ListMenu.sections(subject)
        if !sections.isEmpty {
            Menu {
                ForEach(Array(sections.enumerated()), id: \.offset) { _, items in
                    Section {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            entry(item, list: list, view: view)
                        }
                        if items.contains(.share), let list, !list.isInbox {
                            Button("Rename…") { renaming = true }
                            Button("Duplicate") { session.duplicate(list.id) }
                            Menu("Move to Folder") {
                                Button("No Folder") { session.moveList(list.id, toFolder: nil) }
                                ForEach(session.privateFolders(), id: \.id) { f in
                                    Button(f.title) { session.moveList(list.id, toFolder: f.id) }
                                }
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .sheet(isPresented: $renaming) {
                if let list { NameSheet(title: "Rename List", initial: list.title) { session.renameList(list.id, $0) } }
            }
            .sheet(isPresented: $sharing) {
                if let list { ShareSheet(session: session, target: .list(list.id)) }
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
                let current = session.sort(list.id)
                Menu(item.title) {
                    ForEach(ListSort.values, id: \.self) { v in
                        Button(v == current ? "✓ " + sortLabel(v) : sortLabel(v)) { session.setSort(list.id, v) }
                    }
                }
            }
        case .share:
            Button(item.title) { sharing = true }
        case .showHistory:
            if list != nil { Button(item.title) { showingHistory = true } }
        case .copyLink:
            if let list { Button(item.title) { UIPasteboard.general.string = WxCore.ListLink.url(for: list.id).absoluteString } }
        case .shareAsText, .copyAsText:
            if let list, item == .shareAsText {
                ShareLink(item: session.listText(list.id)) { Text(item.title) }
            } else if let list {
                Button(item.title) { UIPasteboard.general.string = session.listText(list.id) }
            }
        case .leave(let leaving):
            Button(item.title, role: .destructive) { confirming = leaving }
        default:
            EmptyView()
        }
    }

    func sortLabel(_ v: String) -> String {
        switch v {
        case "shared": "Shared Order"
        case "alpha": "Title"
        case "recent": "Recently Added"
        case "due": "Due Date"
        case "manual": "My Own Order"
        default: v
        }
    }
}

/// Sharing a list: who's on it, inviting by email, and the invite link.
struct ShareSheet: View {
    let session: Session
    let target: InviteTarget
    @State var email = ""
    @State var role = "editor"
    @State var problem: String?
    @State var link: String?
    @State var stopping = false
    @State var leaving: String?
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let _ = session.version
        let sheet = session.sharingSheet(target, hasLink: link != nil)
        let folder = target.isFolder
        NavigationStack {
            Form {
                if sheet.throughFolder {
                    Section { Text("Shared through its folder: the folder's people are here, and the folder is where they change.").foregroundStyle(.secondary) }
                        .themedRow(session)
                }
                Section {
                    ForEach(sheet.rows) { row in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name)
                                if !row.detail.isEmpty { Text(row.detail).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            // The detail under the name says their role and whether they've joined;
                            // someone who can change it gets the menu here.
                            if !row.roles.isEmpty {
                                // Their role: one of the roles I may give (WxCore Roles), checked.
                                Menu {
                                    ForEach(row.roles, id: \.self) { r in
                                        Button((r == row.role ? "✓ " : "") + SharingSheet.menuTitle(r)) { session.setRole(row.id, r, folder: folder) }
                                    }
                                } label: {
                                    Text(Roles.title(row.role))
                                }
                            }
                        }
                        .contextMenu {
                            if row.removable { Button(row.isPending ? "Cancel Invitation" : "Remove", role: .destructive) { session.removeMember(row.id, folder: folder) } }
                        }
                    }
                } header: {
                    Text(sheet.heading)
                } footer: {
                    if let note = sheet.note { Text(note) }
                }
                .themedRow(session)
                if sheet.adding == .people {
                    Section {
                        TextField("Email", text: $email)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if sheet.grantable.count > 1 {
                            Picker("They Can", selection: $role) {
                                ForEach(sheet.grantable, id: \.self) { Text(SharingSheet.verb($0)).tag($0) }
                            }
                        }
                        Button("Invite") { invite(sheet) }.disabled(!email.contains("@"))
                    } header: {
                        Text("Invite People")
                    } footer: {
                        if let problem { Text(problem).foregroundStyle(.red) }
                    }
                    .themedRow(session)
                }
                if sheet.managesLink {
                    Section("Invite Link") {
                        if let link {
                            Text(link).font(.footnote)
                            ShareLink(item: link) { Text("Share Link…") }
                        } else {
                            Button("Make a Link") { makeLink() }
                        }
                    }
                    .themedRow(session)
                }
                if sheet.ending == .stopSharing {
                    Section { Button("Stop Sharing…", role: .destructive) { stopping = true } }
                        .themedRow(session)
                }
                if case .leave(let id)? = sheet.ending {
                    Section { Button(folder ? "Leave Folder…" : "Leave List…", role: .destructive) { leaving = id } }
                        .themedRow(session)
                }
            }
            .themed(session)
            .navigationTitle(session.sharingTitle(target) ?? sheet.title)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Stop Sharing?", isPresented: $stopping) {
                Button("Stop Sharing", role: .destructive) { stop() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(sheet.stopSharingMessage(hasLink: link != nil))
            }
            .alert("Leave “\(session.sharingTitle(target) ?? "")”?", isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } })) {
                Button("Leave", role: .destructive) {
                    if let leaving { session.removeMember(leaving, folder: folder) }
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(folder ? "You lose access to every list in it." : "You can only come back if someone invites you again.")
            }
            .task {
                // A link that's already there (server data, not synced).
                if sheet.managesLink, let current = try? await session.engine.inviteLink(target) { link = current.url }
            }
        }
    }

    func invite(_ sheet: SharingSheet) {
        problem = nil
        let chosen = sheet.grantable.contains(role) ? role : (sheet.grantable.first ?? "editor")
        Task {
            do {
                try await session.invite(email, to: target, role: chosen)
                email = ""
            } catch {
                problem = UserFacingError.words(for: error)
            }
        }
    }

    func makeLink() {
        Task {
            do { link = try await session.inviteLink(target)?.url } catch { problem = UserFacingError.words(for: error) }
        }
    }

    func stop() {
        Task {
            do {
                try await session.stopSharing(target)
                link = nil
            } catch {
                problem = UserFacingError.words(for: error)
            }
        }
    }
}

struct SettingsRoute: Hashable {}

/// Settings: your name, which smart lists show, how adding works, notifications by email,
/// your data, and signing out or deleting the account. Each one is a WxCore setting, shared
/// with your other devices.
struct SettingsScreen: View {
    let session: Session
    let signOut: () -> Void
    @State var name = ""
    @State var exported: String?
    @State var feed: String?
    @State var problem: String?
    @State var deleting = false
    @State var keeping = false
    @State var choosingPicture = false
    @State var pickedPicture: URL?
    @State var pickedPictureName: String?
    @State var pickedPictureType: String?
    /// The name when editing began: only a change from it is written.
    @State var nameBefore = ""

    var body: some View {
        let _ = session.version
        Form {
            Section("Profile") {
                if !session.isGuest {
                    // Your picture: Android's picker, then WxCore uploads it.
                    Button {
                        choosingPicture = true
                    } label: {
                        HStack(spacing: 12) {
                            PersonDot(session: session, userID: session.me, idle: nil, size: 56)
                            Text("Change Picture")
                        }
                    }
                    .withDocumentPicker(isPresented: $choosingPicture, allowedContentTypes: [.image], selectedDocumentURL: $pickedPicture,
                                        selectedFilename: $pickedPictureName, selectedFileMimeType: $pickedPictureType)
                    .onChange(of: pickedPicture) { _, url in
                        guard let url else { return }
                        session.setPicture(url, type: pickedPictureType)
                        pickedPicture = nil
                    }
                }
                TextField("Name", text: $name)
                    .onSubmit { saveName() }
                if session.isGuest {
                    Button("Keep Your Lists…") { keeping = true }
                } else {
                    LabeledContent("Email", value: session.account.email)
                }
                NavigationLink("Devices") { DevicesScreen(session: session) }
                if !session.isGuest { NavigationLink("Agents") { AgentsScreen(session: session) } }
            }
            .themedRow(session)
            Section("Smart Lists") {
                ForEach(Store.SmartList.allCases, id: \.rawValue) { kind in
                    Picker(kind.title, selection: binding("smart_list." + kind.rawValue)) {
                        Text("Show").tag("show")
                        Text("Hide").tag("hide")
                        Text("When Not Empty").tag("auto")
                    }
                }
            }
            .themedRow(session)
            Section("Adding") {
                Picker("New To-Dos Go", selection: binding("new_todo_position")) {
                    Text("At the Top").tag("top")
                    Text("At the Bottom").tag("bottom")
                }
                Toggle("Read Dates in What You Type", isOn: toggle("smart_dates"))
                Picker("Start Week On", selection: binding("start_week")) {
                    Text("Monday").tag("monday")
                    Text("Sunday").tag("sunday")
                    Text("Saturday").tag("saturday")
                }
            }
            .themedRow(session)
            Section("Look") {
                Picker("Theme", selection: Binding(get: { session.appearance.theme.name }, set: { session.chooseTheme($0) })) {
                    ForEach(Theme.all, id: \.name) { t in Text(t.name).tag(t.name) }
                }
                Picker("Appearance", selection: binding("appearance")) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                Toggle("Sounds", isOn: toggle("sounds"))
            }
            .themedRow(session)
            Section("Email") {
                Toggle("Email Me", isOn: toggle("email_notifications"))
                Toggle("Reminders", isOn: toggle("notify_reminders"))
                Toggle("Comments", isOn: toggle("notify_comments"))
                Toggle("Activity on Shared Lists", isOn: toggle("notify_activity"))
            }
            .themedRow(session)
            Section {
                if let exported {
                    ShareLink(item: exported) { Text("Share Export…") }
                } else {
                    Button("Export Everything") { run { exported = try await session.exportText() } }
                }
                if let feed {
                    Text(feed).font(.footnote)
                    ShareLink(item: feed) { Text("Share Calendar Feed…") }
                } else {
                    Button("Calendar Feed") { run { feed = try await session.calendarFeed() } }
                }
                NavigationLink("Import") { ImportScreen(session: session) }
                BackupRow(session: session)
            } header: {
                Text("Your Data")
            } footer: {
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .themedRow(session)
            Section("Help") {
                NavigationLink(DiagnosticReport.title) { DiagnosticScreen(session: session) }
            }
            .themedRow(session)
            Section {
                LabeledContent("Server", value: session.account.server)
                Button("Sign Out") { signOut() }
                Button("Delete Account…", role: .destructive) { deleting = true }
            }
            .themedRow(session)
        }
        .themed(session)
        .navigationTitle("Settings")
        .onAppear { name = session.myName; nameBefore = name }
        .onDisappear { saveName() }
        // A new name from elsewhere shows, unless you've changed the field.
        .onChange(of: session.myName) { _, new in
            if name == nameBefore { name = new; nameBefore = new }
        }
        .sheet(isPresented: $deleting) {
            DeleteAccountSheet(session: session, signOut: signOut)
        }
        .sheet(isPresented: $keeping) {
            KeepAccountSheet(session: session)
        }
    }

    func binding(_ key: String) -> Binding<String> {
        Binding(get: { session.setting(key) }, set: { session.setSetting(key, $0) })
    }

    func saveName() {
        guard name != nameBefore else { return }
        session.renameMe(name)
        nameBefore = name
    }

    func toggle(_ key: String) -> Binding<Bool> {
        Binding(get: { session.setting(key) != "false" }, set: { session.setSetting(key, $0 ? "true" : "false") })
    }

    func run(_ work: @escaping () async throws -> Void) {
        problem = nil
        Task {
            do { try await work() } catch { problem = UserFacingError.words(for: error) }
        }
    }
}

/// Deleting the account: the server emails a code, and the code deletes it.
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
                    Text("Deleting your account deletes your lists that nobody else is on. Shared lists go to the person who has been on them longest.")
                }
                if let sentTo {
                    Section {
                        TextField("Code", text: $code).keyboardType(.numberPad)
                        Button("Delete My Account", role: .destructive) { delete() }.disabled(code.isEmpty)
                    } footer: {
                        Text("We emailed a code to \(sentTo).")
                    }
                } else {
                    Button("Email Me a Code") { request() }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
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
            if !done.isEmpty {
                Section("Completed") {
                    ForEach(done, id: \.id) { TaskLine(session: session, task: $0, showList: true) }
                }
                .themedRow(session)
            }
        }
        .themed(session)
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
            Button("Restore") {
                if let e = confirmList { Task { message = await session.restoreList(subject, to: e); await load() } }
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

/// The feed's days, events and lines, one flat list (Skip doesn't draw nested ForEach rows).
struct FeedList: View {
    let session: Session
    let feed: ActivityFeed.Feed
    var entries: [HistoryEntry] = []
    var restore: ((HistoryEntry) -> Void)? = nil
    var restoreList: ((HistoryEntry) -> Void)? = nil

    var body: some View {
        let rows = ActivityRow.rows(feed)
        List {
            if rows.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary).themedRow(session) }
            ForEach(rows, id: \.id) { row in
                switch row {
                case .day(_, let title):
                    Text(title).font(.headline).padding(.top, 8)
                case .event(let e):
                    HStack(alignment: .firstTextBaseline) {
                        if e.unread { Circle().fill(Color.blue).frame(width: 8, height: 8) }
                        Text("\(actor(e)) \(e.verb) \(e.place)").fontWeight(.semibold)
                        Spacer()
                        if case .relative(let t) = e.time { Text(t).font(.caption).foregroundStyle(.secondary) }
                    }
                case .line(let line):
                    lineRow(line)
                        .contextMenu {
                            if let entry = entries.first(where: { $0.id == line.historyID }) {
                                if let restore { Button("Restore This Change") { restore(entry) } }
                                if let restoreList { Button("Restore the List to Here…") { restoreList(entry) } }
                            }
                        }
                }
            }
        }
        .themed(session)
    }

    /// Who did it: their name as you know them, else the name the history gives.
    func actor(_ e: ActivityFeed.Event) -> String {
        let known = session.name(e.actorID ?? "")
        if known != "Someone" { return known }
        return entries.first(where: { $0.id == e.items.first?.id })?.actor ?? known
    }

    @ViewBuilder func lineRow(_ line: ActivityFeed.Line) -> some View {
        if let taskID = line.taskID, entries.isEmpty {
            NavigationLink(value: TaskRoute(id: taskID)) { lineText(line) }
        } else {
            lineText(line)
        }
    }

    func lineText(_ line: ActivityFeed.Line) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(line.text).strikethrough(line.done).foregroundStyle(line.done ? .secondary : .primary)
            if let detail = line.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.leading, 16)
    }
}

/// The activity feed as one flat list of rows (Skip doesn't draw nested ForEach rows).
enum ActivityRow: Identifiable {
    case day(Date, String)
    case event(ActivityFeed.Event)
    case line(ActivityFeed.Line)

    var id: String {
        switch self {
        case .day(let d, _): "day:\(d.timeIntervalSince1970)"
        case .event(let e): "event:" + e.id
        case .line(let l): "line:" + l.id
        }
    }

    static func rows(_ feed: ActivityFeed.Feed) -> [ActivityRow] {
        var rows: [ActivityRow] = []
        for day in feed.days {
            let title: String
            switch day.label {
            case .today: title = "Today"
            case .yesterday: title = "Yesterday"
            case .date: title = day.start.formatted(date: .complete, time: .omitted)
            }
            rows.append(.day(day.start, title))
            for event in day.events {
                rows.append(.event(event))
                rows += event.lines.map { .line($0) }
                if event.more > 0 { rows += event.allLines.dropFirst(event.lines.count).map { .line($0) } }
            }
        }
        return rows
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

/// Settings ▸ Devices: where this account is signed in (this one first), signing one out,
/// and Add a Device (a code and a link, for 15 minutes).
struct DevicesScreen: View {
    let session: Session
    @State var devices: [Device]?
    @State var adding: NewDevice?
    @State var problem: String?

    var body: some View {
        List {
            Section {
                Button("Add a Device") {
                    problem = nil
                    Task {
                        do { adding = try await session.addDevice() } catch { problem = UserFacingError.words(for: error) }
                    }
                }
                if let adding {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("On the other device, sign in with your email, then this code:")
                        Text(adding.code).font(.largeTitle).monospaced()
                        Text("It and the link work once, for 15 minutes.").font(.footnote).foregroundStyle(.secondary)
                        if let link = adding.link { ShareLink(item: link) { Text("Share the Link…") } }
                    }
                }
            } footer: {
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .themedRow(session)
            Section("Signed In") {
                if devices == nil { Text("Loading…").foregroundStyle(.secondary) }
                ForEach(devices ?? [], id: \.id) { d in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(d.current ? d.name + " (this one)" : d.name)
                        Text(d.lastUsed()).font(.caption).foregroundStyle(.secondary)
                    }
                    .contextMenu {
                        if !d.current {
                            Button("Sign Out", role: .destructive) { Task { await session.revokeDevice(d.id); devices = await session.devices() } }
                        }
                    }
                }
            }
            .themedRow(session)
        }
        .themed(session)
        .navigationTitle("Devices")
        .task { devices = await session.devices() }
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
                    if let problem { Text(problem).foregroundStyle(.red) } else { Text("Your lists and everything in them stay.") }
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
            LabeledContent("Remind Me", value: When.summary(current, due: task.dueDate, recurrenceType: task.recurrenceType,
                                                             recurrenceInterval: task.recurrenceInterval, today: today))
        }
        if picking {
            DatePicker("Remind me at", selection: $at, displayedComponents: [.date, .hourAndMinute])
            Button("Set Reminder") {
                if set(.fixed(day: Store.localDate(at), time: Self.clock(at))) { picking = false }
            }
        }
        if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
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
