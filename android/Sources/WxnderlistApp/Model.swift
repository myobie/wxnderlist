import Foundation
import Observation
import SkipFuse
import SkipKeychain
import SkipKit
import SwiftUI
import WxCore

/// The signed-in account. The token is in Android's Keystore (SkipKeychain: encrypted shared
/// preferences, with the key in the Keystore); the server, email and user id are a file in the
/// app's own folder. Backups are off in the manifest.
struct Account {
    var server: String
    var email: String
    var token: String
    var userID: String

    /// What's in the file. `token` is only in files written before the Keystore held it.
    struct File: Codable {
        var server: String
        var email: String
        var userID: String
        var token: String?
    }

    static var directory: URL { URL.applicationSupportDirectory.appendingPathComponent("Wxnderlist") }
    static var storePath: String { directory.appendingPathComponent("store.sqlite").path }
    static var file: URL { directory.appendingPathComponent("account.json") }
    static let tokenKey = "account-token"

    static func load() -> Account? {
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        if let token = (try? Keychain.shared.string(forKey: tokenKey)) ?? nil {
            return Account(server: saved.server, email: saved.email, token: token, userID: saved.userID)
        }
        // A file from before: its token moves to the Keystore, and out of the file.
        guard let token = saved.token else { return nil }
        let account = Account(server: saved.server, email: saved.email, token: token, userID: saved.userID)
        try? account.save()
        return account
    }

    func save() throws {
        try Keychain.shared.set(token, forKey: Account.tokenKey)
        try FileManager.default.createDirectory(at: Account.directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(File(server: server, email: email, userID: userID)).write(to: Account.file, options: [.atomic])
    }

    static func forget() {
        try? Keychain.shared.removeValue(forKey: tokenKey)
        try? FileManager.default.removeItem(at: directory)
    }
}

/// A screen of to-dos: a list, or a smart list (by its raw name).
enum Place: Hashable {
    case list(String)
    case smart(String)
    /// A saved search, by its id.
    case saved(String)
    /// A search that isn't kept (Session.queryEdit has what it looks for).
    case search
}

/// Signed in or not.
@MainActor @Observable final class AppModel {
    var session: Session?
    /// A sign-in link waiting for a yes (SignInLinkQuestion says what to ask).
    var pendingLink: PendingLink?
    /// What went wrong with a link, in plain words.
    var linkProblem: String?
    /// A new account: asked its name once (SignInName).
    var askName: String?

    struct PendingLink: Identifiable {
        let link: SignInLink
        let email: String
        let question: SignInLinkQuestion
        var id: String { link.server + email }
    }

    /// What a sign-in calls this phone: its name, set as the app starts (Main.kt).
    nonisolated(unsafe) static var device = "Android"

    /// The app's one model. A view's `@State var model = AppModel()` would make a new one each
    /// time the view is made again (SwiftUI keeps only the first), and each, signed in, its own
    /// store, sync engine and socket: a change arriving on another's socket never reached the screen.
    static let shared = AppModel()

    private init() {
        if let account = Account.load() { session = try? Session(account: account) }
    }

    /// Step one: the server emails a code (a development server answers with it).
    func sendCode(server: String, email: String) async throws -> String? {
        guard let url = URL(string: server) else { throw URLError(.badURL) }
        return try await EmailAuth.start(baseURL: url, email: email).devCode
    }

    /// Step two: the code from the email (or one from Add a Device) signs in.
    func signIn(server: String, email: String, code: String) async throws {
        guard let url = URL(string: server) else { throw URLError(.badURL) }
        let signedIn = try await EmailAuth.verifyCode(baseURL: url, email: email, code: code, device: AppModel.device)
        try use(signedIn, server: server, email: email)
    }

    /// A development server's sign-in, without a code (DevAuth): launch-time automation's.
    func devSignIn(server: String, email: String, name: String?) async throws {
        guard let url = URL(string: server) else { throw URLError(.badURL) }
        let made = try await DevAuth.signIn(baseURL: url, email: email, name: name)
        let account = Account(server: server, email: email, token: made.token, userID: made.userID)
        try account.save()
        session = try Session(account: account)
    }

    /// What the server offers on the sign-in screen (trying it without an account, say).
    func options(server: String) async -> SignInOptions? {
        guard let url = URL(string: server) else { return nil }
        return await EmailAuth.signInOptions(baseURL: url)
    }

    /// An account with no email (docs/guests.md); Settings offers to keep it with one.
    func tryWithoutAccount(server: String) async throws {
        guard let url = URL(string: server) else { throw URLError(.badURL) }
        let made = try await EmailAuth.tryWithoutAccount(baseURL: url, device: AppModel.device)
        try use(SignedIn(session: made.session, email: made.email), server: server, email: made.email)
    }

    private func use(_ signedIn: SignedIn, server: String, email: String) throws {
        let account = Account(server: server, email: signedIn.email ?? email, token: signedIn.session.token, userID: signedIn.session.userID)
        try account.save()
        session = try Session(account: account)
        if signedIn.newAccount, !(signedIn.email ?? email).hasSuffix(".invalid") { askName = SignInName.guess(signedIn.name ?? email) ?? "" }
    }

    /// What Continue on the name question saves (nothing for a blank field or the guess as it was).
    func saveName(typed: String, guess: String?) {
        askName = nil
        guard let name = SignInName.toSave(typed: typed, guess: guess), let engine = session?.engine else { return }
        Task { try? await engine.renameNewAccount(to: name) }
    }

    /// A link opened: a sign-in link asks first; a to-do's link opens it.
    func open(_ url: URL) {
        if SignInLink.isSignIn(url) {
            guard let link = SignInLink(url.absoluteString) else { linkProblem = SignInLink.unreadable; return }
            Task {
                do {
                    let email = try await EmailAuth.email(of: link)
                    let current = session.map { SignInLinkAccount(server: $0.account.server, emails: [$0.account.email], isGuest: $0.account.email.hasSuffix(".invalid")) }
                    pendingLink = PendingLink(link: link, email: email, question: SignInLinkQuestion(link, email: email, current: current))
                } catch {
                    linkProblem = link.describe(error)
                }
            }
        } else if url.scheme == "wxnderlist", url.host == "share" {
            // Shared from another app (Main.kt's sharedAsLink): to the Inbox.
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let (text, subject) = (query.first { $0.name == "text" }?.value, query.first { $0.name == "subject" }?.value)
            if let session { session.addShared(text: text, subject: subject) } else { waiting.append { $0.addShared(text: text, subject: subject) } }
        } else if let id = TaskLink.id(from: url.absoluteString) {
            session?.openTodo(id)
        } else if let id = WxCore.ListLink.id(from: url.absoluteString) {
            session?.openList(id)
        } else if let screen = ScreenLink(url) {
            // A widget's, or Quick Settings'.
            session?.open(screen)
        }
    }

    /// What was shared to the app while nobody was signed in: added once someone is.
    @ObservationIgnored private var waiting: [(Session) -> Void] = []

    /// Files picked in the app, photographed, scanned, or shared from another app (FilePick.kt).
    func picked(_ files: [PickedFile], for target: String) {
        if let session { session.addPicked(files, for: target) } else { waiting.append { $0.addPicked(files, for: "inbox") } }
    }

    func addWaiting(to session: Session) {
        let all = waiting
        waiting = []
        for add in all { add(session) }
    }

    /// The yes: uses the link, after sending this account's changes; leaves it only once the link worked.
    func useLink(_ pending: PendingLink) {
        pendingLink = nil
        let old = session
        Task {
            do {
                if let old, !(await old.coordinator.sendEverything()) {
                    throw SignInLink.Problem.unsentChanges(server: URL(string: old.account.server)?.host() ?? old.account.server)
                }
                let signedIn = try await EmailAuth.signIn(with: pending.link, device: AppModel.device)
                if let old {
                    session = nil
                    await old.coordinator.stop()
                    try? await EmailAuth.signOut(baseURL: URL(string: old.account.server)!, token: old.account.token)
                    Account.forget()
                }
                try use(signedIn, server: pending.link.server, email: pending.email)
            } catch {
                linkProblem = pending.link.describe(error)
            }
        }
    }

    /// Signing out to sign in to another server: its address is asked for first.
    var anotherServer = false

    func signOut(toAnotherServer: Bool = false) {
        anotherServer = toAnotherServer
        guard let old = session else { return }
        session = nil
        Task {
            await old.coordinator.stop()
            try? await EmailAuth.signOut(baseURL: URL(string: old.account.server)!, token: old.account.token)
        }
        Account.forget()
        // Nobody's to-dos on the Home Screen once signed out, and no reminders.
        TodayWidget.publish(.empty)
        Reminders.reconcile(nil)
    }
}

/// One signed-in account: WxCore's store, sync engine and coordinator. `version` ticks on every
/// change to the store, so views read again what they show.
@MainActor @Observable final class Session {
    private(set) var account: Account
    let store: Store
    let engine: SyncEngine
    let coordinator: SyncCoordinator
    var version = 0
    /// Goes up when the server says the account changed (`wx` signed in as an agent, an app connected).
    private(set) var accountVersion = 0
    /// Your agents, as last fetched (nil: not known yet), for Assign and typing @.
    private(set) var ownAgents: [Agent]?
    /// Groups folded shut on this phone (WxCore SectionFolds): per view and grouping, not synced.
    private(set) var sectionFolds = Session.storedFolds()
    var status: SyncCoordinator.Status?
    /// The Report or Block sheet, open over every screen (home presents it).
    var reporting: Reporting?
    /// What's open above the lists (home's NavigationStack). A link to a to-do (the widget's, a
    /// wx:// link) goes on top of whatever is showing.
    var path = NavigationPath() {
        // A search's changes are gone when you leave it.
        didSet {
            if path.isEmpty, queryEdit != nil { stopQuery() }
            // Back at the lists, no chat is open.
            if path.isEmpty { chat.follow(nil) }
        }
    }
    /// The open search as it's being changed (QueryField.swift); nil: as it's kept.
    var queryEdit: QueryEdit?
    /// Its field shows other words than were typed in it: goes up each time.
    var queryPuts = 0
    /// Its field is to take the keyboard, and has it.
    var focusQuery = false
    var typingQuery = false
    /// A search's name being asked for, and one's deletion.
    var namingSearch: NamingSearch?
    var deletingSearch: SavedSearch?
    /// The small message at the bottom (`ToastBar`).
    private(set) var toast: Toast?
    @ObservationIgnored private var toastHide: Task<Void, Never>?
    /// What a row's menu asks for in a sheet (home presents it).
    var asking: RowAsk?
    /// The lists' chats.
    let chat = ChatSession()
    /// The list a list's ⋯ asked to share, or rename (home presents these too).
    var sharingList: String?
    var renamingList: String?
    /// Activity events opened to show all their lines ("Show 3 more").
    var activityExpanded: Set<String> = []
    /// The signed-in session, for the widget's tick (WxnderlistAppAppDelegate.completeFromWidget).
    static weak var current: Session?
    /// The filter pill picked in each list (session state, as on the iPhone).
    var itemFilters: [Place: ItemFilter] = [:]
    /// Who else has the open list open, and which item (WxCore ListPresence; never stored).
    var present: [ListPresence.Person] = []
    @ObservationIgnored private var presence: ListPresence?
    /// The list and to-do this copy shows, as presence was last asked to say.
    @ObservationIgnored private var openList: String?
    @ObservationIgnored private var openTask: String?
    /// The app is in the background.
    private(set) var idle = false
    @ObservationIgnored private var observer: StoreObserver?
    @ObservationIgnored private var accountObserver: NSObjectProtocol?

    init(account: Account) throws {
        self.account = account
        try FileManager.default.createDirectory(at: Account.directory, withIntermediateDirectories: true)
        store = try Store(path: Account.storePath)
        let transport = SocketTransport(baseURL: URL(string: account.server)!, token: account.token, userID: account.userID)
        engine = try SyncEngine(store: store, transport: transport, userID: account.userID)
        coordinator = SyncCoordinator(engine: engine, transport: transport)
        let widgetStore = store
        observer = store.observeChanges { [weak self] _ in
            Task { @MainActor in
                self?.version += 1
                self?.followKeptQuery()
                self?.markOpenTaskRead()
                self?.followChat()
                TodayWidget.publishSoon(widgetStore)
                if let self { Reminders.reconcileSoon(self) }
            }
        }
        TodayWidget.publishSoon(store)
        Session.current = self
        accountObserver = NotificationCenter.default.addObserver(forName: .wxAccountChanged, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.accountVersion += 1 }
        }
        Reminders.reconcileSoon(self)
        // To-dos ticked in the widget while the app was closed.
        perform { _ = try await $0.applyWidgetActions(base: TodayWidget.base) }
        presence = ListPresence(transport: transport, me: account.userID) { [weak self] people in
            Task { @MainActor in self?.present = people }
        }
        let coordinator = coordinator, engine = engine
        Task {
            // The engine's notes (a file that didn't upload, a refused change) go to logcat.
            await engine.setLogger { line in logger.info("\(line)") }
            // A change the server refused is put back as the server has it: say why, instead of it just jumping back.
            await engine.setRefusalHandler { [weak self] refusal in Task { @MainActor in self?.follow(refusal) } }
            await coordinator.onStatus { [weak self] status in
                Task { @MainActor in self?.status = status }
            }
            await coordinator.start()
        }
    }

    /// What `read` answered since the store last changed. A screen slid over another draws both again,
    /// and each asks for most things several times: only the first reads the database. Every write goes
    /// to the store, which raises `version`, so nothing older than the screen is shown.
    func once<T>(_ key: String, _ read: () -> T) -> T {
        if answers.version != version { answers = (version, [:]) }
        if let known = answers.known[key] as? Answer<T> { return known.value }
        let value = read()
        answers.known[key] = Answer(value: value)
        return value
    }
    private struct Answer<T> { let value: T }
    @ObservationIgnored private var answers: (version: Int, known: [String: Any]) = (-1, [:])

    func lists() -> [ListRecord] {
        _ = version
        return once("lists") { (try? store.lists()) ?? [] }
    }

    func list(_ id: String) -> ListRecord? { lists().first { $0.id == id } }

    var inbox: ListRecord? { lists().first { $0.isInbox } }

    /// The smart lists the settings show, each with its count (WxCore's rule, as on the iPhone).
    func smartLists() -> [(Store.SmartList, Int)] {
        _ = version
        return once("smart lists " + Store.localDate()) { (try? store.visibleSmartLists()) ?? [] }
    }

    /// The searches you kept, under the smart lists, each with its count.
    func savedSearches() -> [(search: SavedSearch, count: Int)] {
        _ = version
        return once("saved searches " + Store.localDate()) { (try? store.countedSearches()) ?? [] }
    }

    /// The lists and folders under "Lists", in the sidebar's order (the Inbox has its own row).
    func sidebar() -> [Store.SidebarItem] {
        _ = version
        return once("sidebar") { ((try? store.sidebar()) ?? []).filter { if case .list(let l, _) = $0 { !l.isInbox } else { true } } }
    }

    /// The lists in their folders, for choosing one (WxCore's rule).
    func listGroups(without listID: String) -> [ListGroup] {
        _ = version
        return (try? store.listGroups(without: listID)) ?? []
    }

    func openCounts() -> [String: Int] {
        _ = version
        return once("open counts") { (try? store.openCounts()) ?? [:] }
    }

    /// What a screen of to-dos shows: open ones, then completed ones.
    func tasks(_ place: Place) -> (open: [TaskRecord], done: [TaskRecord]) {
        _ = version
        var all = unfiltered(place)
        if let filter = appliedFilter(place, all: all), filter != .all {
            all = all.filter { filter.matches($0, store: store) }
        }
        return (all.filter { !$0.completed }, all.filter { $0.completed })
    }

    /// Everything a place shows, before a pill filters it.
    private func unfiltered(_ place: Place) -> [TaskRecord] {
        switch place {
        case .list(let id): return once("to-dos " + id) { (try? store.sortedTasks(inList: id)) ?? [] }
        case .smart(let raw):
            guard let kind = Store.SmartList(rawValue: raw) else { return [] }
            let query = openQuery(place)?.query
            return once("smart list \(raw) \(query?.text ?? "kept") \(Store.localDate())") { (try? store.smartList(kind, query: query)) ?? [] }
        case .saved, .search:
            guard let query = openQuery(place)?.query else { return [] }
            return once("search \(query.text) \(Store.localDate())") { (try? store.items(query)) ?? [] }
        }
    }

    private func smartKind(_ place: Place) -> Store.SmartList? {
        if case .smart(let raw) = place { Store.SmartList(rawValue: raw) } else { nil }
    }

    /// The filter that applies in a place (WxCore ItemFilter.applied), nil where there are no pills.
    private func appliedFilter(_ place: Place, all: [TaskRecord]) -> ItemFilter? {
        // A search has its own pills.
        guard !place.isSearch, ItemFilter.filters(smart: smartKind(place)) else { return nil }
        return ItemFilter.applied(itemFilters[place] ?? .all, for: all, smart: smartKind(place), store: store)
    }

    /// The pills above a list, nil when there's nothing to filter.
    func filterBar(_ place: Place) -> ItemFilter.Bar? {
        _ = version
        // A search has its own pills.
        guard !place.isSearch, ItemFilter.filters(smart: smartKind(place)) else { return nil }
        let all = unfiltered(place), chosen = itemFilters[place] ?? .all
        return once("pills \(place) \(openQuery(place)?.query.text ?? "") \(chosen.id) \(Store.localDate())") {
            let bar = ItemFilter.bar(for: all, chosen: chosen, smart: smartKind(place), store: store)
            return bar.pills.isEmpty ? nil : bar
        }
    }

    func pick(_ filter: ItemFilter, in place: Place) {
        itemFilters[place] = filter
        version += 1
    }

    func title(_ place: Place) -> String {
        switch place {
        case .list(let id): list(id)?.sidebarName ?? ""
        case .smart(let raw): Store.SmartList(rawValue: raw)?.title ?? ""
        case .saved(let id): savedSearch(id)?.title ?? ""
        case .search: "Search"
        }
    }

    func setCompleted(_ id: String, _ completed: Bool) {
        if completed {
            playCompletionSound()
            showToast(.completed([Toast.Item(id: id, title: task(id)?.title ?? "")]))
        } else {
            toast = toast?.without(id)
        }
        perform { try await $0.completeTask(id, completed) }
    }

    /// The theme's sound, when Sounds is on (as the iPhone plays it).
    func playCompletionSound() {
        let look = store.appearance()
        if look.soundOn { CompletionSound.shared.play(look.sound) }
    }

    /// A new item, as the iPhone adds one (WxCore's addItem): with the date, star and person chosen
    /// over the add field (AddChoices); #tags are read from the words, a bare address becomes a link; in a smart list it
    /// goes to the Inbox with what puts it there (today in Today, a star in Starred).
    func add(_ text: String, to place: Place, dates: QuickAdd.Dates = .read, starred: Bool = false, assigneeID: String? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let inbox = inbox?.id else { return }
        var listID = inbox
        var smart: Store.SmartList? = nil
        switch place {
        case .list(let id): listID = id
        case .smart(let raw): smart = Store.SmartList(rawValue: raw)
        case .saved, .search: return
        }
        let (kind, target) = (smart, listID)
        // A tag pill picked: the new item gets the tag, so it stays in view.
        let filter = appliedFilter(place, all: unfiltered(place))
        perform { engine in
            let item = try await engine.addItem(text, toList: target, dates: dates, starred: starred, assigneeID: assigneeID, smart: kind, filter: filter)
            Task { await engine.titleLinkItemFromPage(item.id) }
        }
    }

    /// The account's look (theme, light or dark, font), from its settings.
    var appearance: Appearance {
        _ = version
        if let cached = appearanceCache, cached.version == version { return cached.appearance }
        let appearance = store.appearance()
        appearanceCache = (version, appearance)
        return appearance
    }
    /// The look as last read, and the store's version then: every row asks for the colours several
    /// times, and reading them from the store each time made scrolling a long list stutter.
    @ObservationIgnored private var appearanceCache: (version: Int, appearance: Appearance)?

    /// The colours to draw with: the theme's light or dark set.
    var systemDark = false
    var colors: ColorSet.Colors { appearance.colors(systemDark: systemDark) }

    /// Attach a picked file to a to-do. The picker's copy has a made-up name: it's copied again
    /// under the file's own, and WxCore keeps its own copy beside the store and uploads it on the next push.
    /// Settings ▸ Send Diagnostic Report: made now, from the store and sync, shown before anything is sent.
    func diagnosticReport() async -> String {
        let device = DeviceInfo.current
        let screen = DiagnosticReport.Size(device.screenWidth, device.screenHeight)
        var facts = await DiagnosticReport.gather(platform: "Android", server: account.server, store: store, coordinator: coordinator,
                                                  status: status, window: nil, screen: screen)
        // Android has no Info.plist, and its kernel's version isn't Android's: the app and the phone say.
        let app = AppInfo.current
        facts.version = app.version
        facts.build = app.buildNumber
        facts.osVersion = app.osVersion
        facts.deviceModel = "\(device.manufacturer) \(device.modelName)"
        return DiagnosticReport.text(from: facts)
    }

    func user(_ id: String) -> UserRecord? {
        _ = version
        return once("user " + id) { (try? store.fetch(UserRecord.self, id: id)) ?? nil }
    }

    /// Change Picture: uploads the picked image as the profile picture (WxCore setAvatar).
    func setPicture(_ url: URL, type: String?) {
        let type = type?.hasPrefix("image/") == true ? type! : "image/jpeg"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let copy = folder.appendingPathComponent("picture")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: copy)
            try? FileManager.default.removeItem(at: url)
        } catch {
            logger.error("couldn't read the picked picture: \(error)")
            return
        }
        perform { engine in
            defer { try? FileManager.default.removeItem(at: folder) }
            try await engine.setAvatar(imageAt: copy.path, contentType: type)
        }
    }


    /// Download and Download All in an item's ⋯: its files, in the phone's Downloads folder (FileShare.kt).
    func download(_ files: [FileRecord]) {
        let engine = self.engine
        Task {
            var local: [[String: String]] = []
            for file in files {
                guard let url = try? await FileCache.shared.file(file, engine: engine) else { continue }
                local.append(["path": url.path, "type": file.contentType, "name": file.safeName])
            }
            #if os(Android)
            do {
                let json = String(decoding: try JSONSerialization.data(withJSONObject: local), as: UTF8.self)
                let share = try AnyDynamicObject(forStaticsOfClassName: "wxnderlist.app.FileShare")
                try share.save(json, files.count) as Void
            } catch {
                print("download: \(error)")
            }
            #endif
        }
    }

    /// Opens an address (set by the root view from its openURL).
    var opener: ((URL) -> Void)?

    /// A web link item: read its page again (title, picture, description).
    func refreshLink(_ id: String) {
        let engine = self.engine
        Task { _ = await engine.refreshLinkItem(id) }
    }

    /// What a row shows (WxCore's TaskRowContent, as on the iPhone).
    func row(_ task: TaskRecord, showList: Bool) -> TaskRowContent {
        _ = version
        let day = Store.localDate()
        if rowCache.version != version || rowCache.day != day { rowCache = (version, day, [:]) }
        let key = showList ? "list:" + task.id : task.id
        if let row = rowCache.rows[key] { return row }
        let row = TaskRowContent.make(task, store: store, pending: PendingCompletions(), showList: showList)
        rowCache.rows[key] = row
        return row
    }
    /// Rows made since the store last changed (and on the same day): a row takes about ten reads of
    /// the store, and a list's rows are made again as they scroll back into view.
    @ObservationIgnored private var rowCache: (version: Int, day: String, rows: [String: TaskRowContent]) = (-1, "", [:])

    // MARK: A to-do

    func task(_ id: String) -> TaskRecord? {
        _ = version
        return (try? store.fetch(TaskRecord.self, id: id)) ?? nil
    }

    func page(_ taskID: String) -> [PageDrawn] {
        _ = version
        return once("page " + taskID) { (try? store.drawPage(taskID: taskID)) ?? [] }
    }

    func comments(_ taskID: String) -> [CommentRecord] {
        _ = version
        return once("comments " + taskID) { (try? store.comments(forTask: taskID)) ?? [] }
    }

    func name(_ userID: String) -> String {
        if userID == me { return "You" }
        return user(userID)?.name ?? "Someone"
    }

    var me: String { account.userID }

    // MARK: Who's here

    /// A screen showing a list (and maybe one of its to-dos) appeared. Screens appear and
    /// disappear in either order when one is pushed, so the last word, a moment later, is told.
    /// The other people in each shared list and shared folder (WxCore shareMarks).
    func shareMarks() -> [String: ShareMark] {
        _ = version
        return once("share marks") { (try? store.shareMarks()) ?? [:] }
    }

    /// Items linked to a to-do (WxCore relatedItems).
    func related(_ taskID: String) -> [RelatedItem] {
        _ = version
        return once("related " + taskID) { (try? store.relatedItems(to: taskID)) ?? [] }
    }

    /// Whether there's anything to link a to-do to (the + menu's "Link an Item").
    func canLink(_ taskID: String) -> Bool {
        _ = version
        return once("can link " + taskID) { (try? store.hasLinkCandidates(for: taskID)) ?? false }
    }

    func linkCandidates(_ taskID: String, _ query: String, otherLists: Bool) -> LinkCandidates {
        _ = version
        return (try? store.linkCandidates(for: taskID, matching: query, otherLists: otherLists))
            ?? LinkCandidates(items: [], isPrivate: true, everywhere: true)
    }

    func linkItems(_ a: String, _ b: String) {
        perform { _ = try await $0.linkItems(a, b) }
    }

    func unlink(_ linkID: String) {
        perform { try await $0.unlink(linkID) }
    }

    /// Opening a to-do reads its comments (WxCore markRead), as on the iPhone.
    /// Once the to-do has slid in: what it changes draws the screens underneath again, which would
    /// hold up the slide.
    func markRead(_ taskID: String) {
        perform {
            try await Task.sleep(nanoseconds: 500_000_000)
            try? await $0.markRead(task: taskID)
        }
    }

    /// Opens a row's to-do. A second tap while the first slides in does nothing.
    func open(_ route: TaskRoute) {
        guard Date().timeIntervalSince(openedAt) > 0.5 else { return }
        openedAt = Date()
        openTodo(route.id, from: route.from)
    }

    /// A to-do on its own screen: over the lists, or in the right half where there is one.
    /// `from`: the list whose screen it's opened from (nil: a smart list, a search or somewhere else).
    func openTodo(_ id: String, from: String? = nil) {
        if beside { openBeside(id, from: from) } else { path.append(TaskRoute(id: id, from: from)) }
    }

    /// The list an open to-do is in, when it was opened from somewhere else (WxCore ListPill).
    func listElsewhere(_ task: TaskRecord, from: String?) -> ListRecord? {
        ListPill.shows(itemList: task.listID, under: from, open: true) ? list(task.listID) : nil
    }

    /// The list's pill tapped: that list, in place of what was open. In the right half the to-do stays open beside it.
    func openItsList(_ task: TaskRecord) {
        path = NavigationPath()
        path.append(Place.list(task.listID))
        if beside { openBeside(task.id, from: task.listID) }
    }

    // MARK: Side by side (WxCore SideBySide)

    /// The lists and the open to-do are beside each other.
    private(set) var beside = false
    /// Beside each other on a tablet, where a list is wider than a phone: its name has room for Share beside it.
    private(set) var roomy = false
    /// The to-do in the right half, and what's opened over it there.
    private(set) var rightTask: String?
    private(set) var rightFrom: String?
    var rightPath = NavigationPath()

    func openBeside(_ id: String?, from: String? = nil) {
        rightTask = id
        rightFrom = from
        rightPath = NavigationPath()
    }

    /// Opened or folded. Folded with a to-do open: it shows over its list, with Back to it.
    func setBeside(_ now: Bool, roomy: Bool) {
        if self.roomy != roomy { self.roomy = roomy }
        guard now != beside else { return }
        beside = now
        guard !now, let id = rightTask else { return }
        let from = rightFrom
        openBeside(nil)
        path.append(TaskRoute(id: id, from: from))
    }

    func push<Route: Hashable>(_ route: Route, beside: Bool) {
        if beside { rightPath.append(route) } else { path.append(route) }
    }

    // MARK: Shared folders

    /// A list on its way into or out of a shared folder, with who gains and loses access, waiting for a yes.
    struct SharedMove { let listID: String; let folderID: String?; let message: String }
    var sharedMove: SharedMove?

    func sharedFolders() -> [SharedFolderRecord] {
        sidebar().compactMap { if case .sharedFolder(let f, _, _) = $0 { f } else { nil } }
    }

    /// Owners of the list, or of the shared folder it's in, when there's somewhere to move it.
    func canMoveToSharedFolder(_ list: ListRecord) -> Bool {
        guard !list.isInbox, list.sharedFolderID != nil || !sharedFolders().isEmpty else { return false }
        if ((try? store.memberships(ofList: list.id)) ?? []).contains(where: { $0.userID == me && $0.role == "owner" }) { return true }
        return list.sharedFolderID.map { id in ((try? store.memberships(ofFolder: id)) ?? []).contains { $0.userID == me && $0.role == "owner" } } ?? false
    }

    /// Asks the server who'd gain and lose access, then asks you.
    func askSharedMove(_ listID: String, to folderID: String?) {
        Task {
            do {
                let change = try await engine.accessChange(list: listID, toSharedFolder: folderID)
                var lines: [String] = []
                if !change.gains.isEmpty { lines.append("Gains access: " + change.gains.map(\.name).joined(separator: ", ")) }
                if !change.loses.isEmpty { lines.append("Loses access: " + change.loses.map(\.name).joined(separator: ", ")) }
                sharedMove = SharedMove(listID: listID, folderID: folderID, message: lines.isEmpty ? "Nobody's access changes." : lines.joined(separator: "\n"))
            } catch {
                showToast(.problem(UserFacingError.words(for: error)))
            }
        }
    }

    func moveToSharedFolder(_ move: SharedMove) {
        sharedMove = nil
        perform { try await $0.moveList(move.listID, toSharedFolder: move.folderID) }
    }

    func unblock(_ id: String) {
        guard let block = ((try? store.blocks()) ?? []).first(where: { $0.id == id }) else { return }
        perform { try await $0.unblock(block) }
    }

    /// What the search field offers for a query: commands, lists, items, and adding it (WxCore CommandSearch).
    func commandResults(_ query: String) -> [CommandSearch.Result] {
        _ = version
        let context = CommandBar.Context(selected: nil, lists: lists(), groups: (try? store.listGroups()) ?? [], soundOn: appearance.soundOn, here: nil,
                                         appearance: appearance.mode.rawValue, font: appearance.fontChoice)
        // Not on a phone, as on the iPhone; and the font is the phone's own here.
        let not: Set<String> = ["quicklook", "sidebar", "help", "rename", "link", "indent", "due-pick", "new-todo", "add-link", "add-link-clipboard", "add-file", "new-list"]
        let commands = CommandBar.commands(context).filter { !not.contains($0.id) && !$0.id.hasPrefix("font:") }
        let hits = CommandSearch.searchWords(query) == nil ? [] : store.commandHits(query)
        return CommandSearch.results(query, commands: commands, defaults: [], lists: lists().map { (id: $0.id, title: $0.displayName) }, hits: hits)
    }

    func runCommand(_ id: String) {
        func rest(_ prefix: String) -> String? { id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : nil }
        if id == "go:inbox" {
            if let inbox { path.append(Place.list(inbox.id)) }
        } else if let kind = rest("go:list:") {
            openList(kind)
        } else if let kind = rest("go:"), Store.SmartList(rawValue: kind) != nil {
            path.append(Place.smart(kind))
        } else if id == "new-page" {
            guard let inbox else { return }
            add("/page Untitled page", to: .list(inbox.id))
        } else if id == "sound" {
            setSetting("sounds", appearance.soundOn ? "false" : "true")
        } else if let theme = rest("theme:") {
            chooseTheme(theme)
        } else if let mode = rest("appearance:") {
            setSetting("appearance", mode)
        }
    }
    @ObservationIgnored private var openedAt = Date.distantPast
    /// A row is held (to drag it, or for its menu): letting go isn't a tap on it.
    @ObservationIgnored var holding = false

    /// Where a person's picture is on this device. Not here yet, it's fetched, and the rows draw again.
    func picture(_ userID: String) -> String? {
        guard let user = user(userID), let key = user.avatarKey else { return nil }
        if let path = pictures[key] { return path }
        if picturesAsked[key] != version {
            picturesAsked[key] = version
            Task { @MainActor in
                do {
                    if let url = try await FileCache.shared.avatar(user, engine: engine) { pictures[key] = url.path }
                } catch {
                    logger.error("couldn't load a picture: \(error)")
                }
            }
        }
        return nil
    }
    private var pictures: [String: String] = [:]
    /// Pictures asked for, and at which version: each change tries again (one set here reaches the
    /// server a moment later).
    @ObservationIgnored private var picturesAsked: [String: Int] = [:]

    func showing(list: String?, task: String?) {
        openList = list
        openTask = task
        let presence = presence
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard self.openList == list, self.openTask == task else { return }
            await presence?.open(listID: list, taskID: task)
        }
    }

    /// A comment that comes in while its to-do is open, with the app in front, is seen (as on
    /// the iPhone); coming back to the app, so is what came while it was away. markRead writes
    /// only when someone else did something new.
    private func markOpenTaskRead() {
        guard !idle, let openTask else { return }
        markRead(openTask)
    }

    /// That screen went away: nothing is open, unless another screen has said otherwise since.
    func closed(list: String?, task: String?) {
        guard openList == list, openTask == task else { return }
        showing(list: nil, task: nil)
    }

    /// The app went to the background (idle) or came back.
    func setIdle(_ idle: Bool) {
        self.idle = idle
        markOpenTaskRead()
        let presence = presence
        Task { await presence?.setIdle(idle) }
    }

    /// The people of a shared list for its header, as on the iPhone (ListPeople): those here
    /// first (idle after), then the rest, by name. `idle` is nil for someone not here. Empty
    /// for a list only I am on.
    func people(of listID: String) -> [(userID: String, idle: Bool?)] {
        _ = version
        guard let list = list(listID) else { return [] }
        var ids = ((try? store.memberships(ofList: listID)) ?? []).filter(\.isAccepted).map(\.userID)
        if let folder = list.sharedFolderID {
            ids += ((try? store.memberships(ofFolder: folder)) ?? []).filter(\.isAccepted).map(\.userID)
        }
        var here: [String: Bool] = [:]
        for p in present where here[p.userID] == nil { here[p.userID] = p.idle }
        ids += here.keys.sorted()
        var seen = Set<String>()
        let people = ids.filter { seen.insert($0).inserted }.map { (userID: $0, idle: here[$0]) }
        guard people.count > 1 else { return [] }
        func rank(_ idle: Bool?) -> Int { idle == nil ? 2 : (idle! ? 1 : 0) }
        return people.sorted { a, b in
            if rank(a.idle) != rank(b.idle) { return rank(a.idle) < rank(b.idle) }
            return name(a.userID).localizedCaseInsensitiveCompare(name(b.userID)) == .orderedAscending
        }
    }

    /// Who else has this to-do open.
    func lookers(_ taskID: String) -> [String] {
        var seen = Set<String>()
        return present.filter { $0.open == taskID && seen.insert($0.userID).inserted }.map(\.userID)
    }

    /// Initials for a picture: a person's own name, not "You".
    func initials(_ userID: String) -> String {
        Initials.of(user(userID)?.name ?? "?")
    }

    func rename(_ id: String, _ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, task(id)?.title != title else { return }
        perform { try await $0.updateTask(id) { $0.title = title } }
    }

    func setDue(_ id: String, _ day: String?) {
        perform { try await $0.setDueDate(task: id, day) }
    }

    /// My reminder on a to-do, as Remind Me shows it.
    func reminder(_ taskID: String) -> When.Summary {
        When.summary(of: (try? store.reminder(forTask: taskID)) ?? nil)
    }

    /// Remind Me, set to `summary` (WxCore When, as on the iPhone). False, and nothing written, when it's in the past.
    @discardableResult
    func remind(_ taskID: String, _ summary: When.Summary, due: String?) -> Bool {
        if summary != .off { Reminders.askToNotify() }
        switch summary {
        case .off:
            perform { try await $0.clearReminder(task: taskID) }
        case let .relative(offset, time):
            guard let due, ReminderRule.resolve(due: due, dayOffset: offset, time: time, zone: .current) > Date() else { return false }
            perform { try await $0.setRelativeReminder(task: taskID, dayOffset: offset, time: time) }
        case let .fixed(day, time):
            let at = ReminderRule.at(day: day, time: time, zone: .current)
            guard at > Date() else { return false }
            let iso = ReminderRule.iso(at)
            perform { try await $0.setReminder(task: taskID, at: iso) }
        }
        return true
    }

    /// Turn Into Page or Turn Into To-Do.
    func setKind(_ id: String, _ kind: TaskRecord.Kind) {
        perform { try await $0.setKind(id, kind) }
    }

    /// Copy Page as Markdown's text; "" when the page has nothing to copy.
    func pageMarkdown(_ taskID: String) -> String {
        (try? store.pageMarkdown(taskID: taskID)) ?? ""
    }

    func editComment(_ id: String, _ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        perform { try await $0.editComment(id, text: text) }
    }

    func deleteComment(_ id: String) {
        perform { try await $0.deleteComment(id) }
    }

    func renameLink(_ id: String, _ title: String) {
        perform { try await $0.renameLink(id, title: title) }
    }

    func editLinkAddress(_ id: String, _ url: String) {
        let url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        perform { try await $0.editLinkAddress(id, url: url) }
    }

    func setRepeat(_ id: String, _ choice: When.RepeatChoice) {
        perform { try await $0.setRepeat(task: id, choice.type, choice.interval) }
    }

    /// What its repeat counts from: its due date, or the day it's completed.
    func setRepeatFrom(_ id: String, completed: Bool) {
        perform { try await $0.setRepeatFrom(task: id, completed: completed) }
    }

    /// Repeat ▸ Custom…'s repeat (WxCore When.Repeat); an undated to-do becomes due today.
    func setRepeat(_ id: String, _ r: When.Repeat) {
        perform { try await $0.setRepeat(task: id, r.type, r.interval, days: r.days) }
    }

    /// Moves a to-do to another list and says where it went.
    func move(_ id: String, to listID: String) {
        guard let task = task(id), task.listID != listID, let list = list(listID) else { return }
        showToast(.moved([Toast.Item(id: id, title: task.title)], to: listID, named: list.displayName))
        perform { try await $0.moveTask(id, toList: listID) }
    }

    /// What another app shared (Android's share sheet): a to-do at the top of the Inbox, an
    /// address its link, as the iPhone's share sheet does (WxCore SharedInbox and importShared).
    func addShared(text: String?, subject: String?) {
        let words = text?.split(whereSeparator: { $0.isWhitespace }).map(String.init) ?? []
        guard let inboxID = inbox?.id,
              let item = SharedInbox.Item.from(text: text, url: words.first { LinkRecord.isAddress($0) }, pageTitle: subject) else { return }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        perform { engine in
            try SharedInbox.add(item, base: base)
            let added = try await engine.importShared(into: inboxID, base: base)
            await engine.describeLinks(of: added)
        }
    }

    /// Move Up and Move Down on the page (WxCore PageText.step): one step past the next block
    /// that shows; nil at the top or the bottom.
    func pageStep(_ taskID: String, block: String, up: Bool) -> PageEdit? {
        _ = version
        let blocks = ((try? store.page(forTask: taskID)) ?? nil)?.blocks ?? []
        return PageText.step(block, up: up, in: blocks)
    }

    func movePageBlock(_ taskID: String, block: String, up: Bool) {
        guard let move = pageStep(taskID, block: block, up: up) else { return }
        perform { _ = try await $0.editPage(taskID: taskID, [move]) }
    }

    func setText(_ taskID: String, block: String, _ text: String) {
        perform { _ = try await $0.editPage(taskID: taskID, [.setText(block: block, text: text)]) }
    }

    func write(_ taskID: String, _ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        perform { _ = try await $0.writeAtEndOfPage(taskID: taskID, text: text) }
    }

    /// A link on a to-do (a bare "example.com" gets https://); its title and description are read from the page.
    func addLink(_ taskID: String, _ text: String) {
        var address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return }
        if !LinkRecord.isAddress(address), address.contains("."), !address.contains(" ") { address = "https://" + address }
        let url = address
        perform { engine in
            let link = try await engine.addLink(to: taskID, url: url)
            await engine.describeFromPage(link.id)
        }
    }

    func addSubtask(_ taskID: String, _ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        perform { _ = try await $0.addSubtaskOnPage(to: taskID, title: title) }
    }

    func setSubtask(_ id: String, _ completed: Bool) {
        if completed { playCompletionSound() }
        perform { try await $0.setSubtask(id, completed: completed) }
    }

    func deleteSubtask(_ id: String) {
        perform { try await $0.deleteSubtask(id) }
    }

    func comment(_ taskID: String, _ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        perform { _ = try await $0.addComment(to: taskID, text: text) }
    }

    // MARK: Lists and folders

    func newList(_ title: String, inFolder folder: String? = nil, shared: Bool = false) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        if shared {
            perform { _ = try await $0.createList(title: title, inSharedFolder: folder) }
        } else {
            perform { _ = try await $0.createList(title: title, inPrivateFolder: folder) }
        }
    }

    func newFolder(_ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        perform { _ = try await $0.createPrivateFolder(title: title) }
    }

    func newSharedFolder(_ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        perform { _ = try await $0.createSharedFolder(title: title) }
    }

    /// Sort Lists A–Z: the sidebar's order, once.
    func sortListsAlphabetically() {
        perform { try await $0.sortSidebarAlphabetically() }
    }

    /// Join with Invite Link…: nil when joined (the list arrives with the sync), else why not.
    func join(inviteLink text: String) async -> String? {
        do {
            _ = try await engine.join(inviteLink: text.trimmingCharacters(in: .whitespacesAndNewlines))
            await coordinator.nudge()
            return nil
        } catch {
            return UserFacingError.words(for: error)
        }
    }

    func renameList(_ id: String, _ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        perform { try await $0.renameList(id, title: title) }
    }

    func renameFolder(_ item: Store.SidebarItem, _ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        switch item {
        case .privateFolder(let f, _): perform { try await $0.renamePrivateFolder(f.id, title: title) }
        case .sharedFolder(let f, _, _): perform { try await $0.renameSharedFolder(f.id, title: title) }
        case .list: break
        }
    }

    func deleteFolder(_ id: String) {
        perform { try await $0.deletePrivateFolder(id) }
    }

    func shareFolder(_ id: String) {
        perform { _ = try await $0.sharePrivateFolder(id) }
    }

    /// Deletes a shared folder and every list in it, for everyone (its owner only).
    func deleteSharedFolder(_ id: String) {
        perform { try await $0.deleteSharedFolder(id) }
    }

    func leaveFolder(_ membershipID: String) {
        perform { try await $0.removeFolderMembership(membershipID) }
    }

    func duplicate(_ id: String) {
        perform { _ = try await $0.duplicateList(id) }
    }

    /// The private folders a list can move into.
    func privateFolders() -> [PrivateFolderRecord] {
        sidebar().compactMap { if case .privateFolder(let f, _) = $0 { f } else { nil } }
    }

    func moveList(_ id: String, toFolder folder: String?) {
        perform { try await $0.placeList(id, inPrivateFolder: folder) }
    }

    /// What Delete or Leave does for me on this list (WxCore's rule), nil for the Inbox.
    func leaving(_ list: ListRecord) -> ListLeaving? {
        guard !list.isInbox else { return nil }
        return ListLeaving.choice(me: me, list: list, listMemberships: (try? store.memberships(ofList: list.id)) ?? [],
                                  folderMemberships: list.sharedFolderID.flatMap { try? store.memberships(ofFolder: $0) } ?? [])
    }

    func leave(_ leaving: ListLeaving, list: String) {
        switch leaving {
        case .delete: perform { try await $0.deleteList(list) }
        case .leaveList(let m): perform { try await $0.removeMembership(m) }
        case .leaveFolder(let m, _): perform { try await $0.removeFolderMembership(m) }
        }
    }

    func sort(_ listID: String) -> String {
        _ = version
        return ((try? store.preference(forList: listID)) ?? nil)?.sort ?? "shared"
    }

    // MARK: Reordering (as on the iPhone)

    /// Dragging reorders a list in shared or my own order, and Today and Tomorrow (ordered by position).
    func canReorder(_ place: Place) -> Bool {
        switch place {
        case .smart(let raw): return raw == Store.SmartList.today.rawValue || raw == Store.SmartList.tomorrow.rawValue
        case .saved, .search: return false
        case .list(let id): return ["shared", "manual"].contains(sort(id))
        }
    }

    /// Within a group, only where the order in it is by position (WxCore GroupReorder).
    func canReorderInGroups(_ place: Place, _ grouping: Grouping) -> Bool {
        switch place {
        case .smart(let raw): return GroupReorder.allowed(smart: raw, sort: "shared", grouping: grouping)
        case .saved, .search: return false
        case .list(let id): return GroupReorder.allowed(smart: nil, sort: sort(id), grouping: grouping)
        }
    }

    /// A list dragged among Home's top-level lists and folders to above the item at `to` (onMove's
    /// terms), as the iPhone's sidebar does: placed before the item it lands above, else after the last.
    func moveInSidebar(_ items: [Store.SidebarItem], from: Int, to: Int) {
        func ref(_ item: Store.SidebarItem) -> SyncEngine.SidebarItemRef {
            switch item {
            case .list(let l, _): .list(l.id)
            case .privateFolder(let f, _): .privateFolder(f.id)
            case .sharedFolder(let f, _, _): .sharedFolder(f.id)
            }
        }
        guard from < items.count else { return }
        let moving = items[from]
        let rest = items.filter { $0.id != moving.id }
        guard !rest.isEmpty else { return }
        let target = to > from ? to - 1 : to
        let placement: SyncEngine.Placement = target < rest.count ? .before(ref(rest[target]).id) : .after(ref(rest[rest.count - 1]).id)
        let movingRef = ref(moving)
        perform { try await $0.moveInSidebar(movingRef, placement) }
    }

    /// A row dragged among `rows` (the ids in their drawn order) to above the row at `to`.
    func reorder(_ place: Place, rows: [String], from: IndexSet, to: Int) {
        guard let index = from.first, index < rows.count else { return }
        let id = rows[index]
        guard let placement = GroupReorder.placement(section: rows, dragged: [id], above: to) else { return }
        switch place {
        case .smart(let raw):
            guard let kind = Store.SmartList(rawValue: raw) else { return }
            perform { try await $0.reorderInSmartList(id, kind, placement) }
        case .saved, .search: return
        case .list(let listID):
            if sort(listID) == "manual" {
                perform { try await $0.reorderTaskPrivately(id, placement) }
            } else {
                perform { try await $0.reorderTask(id, placement) }
            }
        }
    }

    func setSort(_ listID: String, _ sort: String) {
        perform { try await $0.setSort(listID: listID, sort) }
    }

    /// What a view is grouped by (the one chosen, else the view's standard), as on the iPhone.
    func grouping(_ view: GroupedView) -> Grouping {
        _ = version
        if let fixed = view.fixed { return fixed }
        let overdue = view.smart == .today && Grouping.overdue((try? store.smartList(.today)) ?? [])
        return Grouping.applied((try? store.chosenGrouping(view)) ?? nil, smart: view.smart, overdue: overdue)
    }

    func setGrouping(_ view: GroupedView, _ grouping: Grouping) {
        perform { try await $0.setGrouping(view, grouping) }
    }

    /// Whether a group is folded shut on this phone (WxCore SectionFolds), as Completed folds.
    func folded(_ view: GroupedView, _ grouping: Grouping, section: String) -> Bool {
        sectionFolds.folded(view, grouping, section: section)
    }

    func foldSection(_ view: GroupedView, _ grouping: Grouping, section: String) {
        sectionFolds.toggle(view, grouping, section: section)
        try? JSONEncoder().encode(sectionFolds.keys.sorted()).write(to: Session.foldsFile, options: [.atomic])
    }

    static var foldsFile: URL { Account.directory.appendingPathComponent("folds.json") }
    static func storedFolds() -> SectionFolds {
        SectionFolds(keys: Set((try? JSONDecoder().decode([String].self, from: Data(contentsOf: foldsFile))) ?? []))
    }

    /// Open to-dos in sections, when grouped.
    func sections(_ open: [TaskRecord], by grouping: Grouping) -> [(id: String, title: String, tasks: [TaskRecord])]? {
        (try? store.sections(open, by: grouping)) ?? nil
    }

    func listText(_ id: String) -> String {
        (try? store.listAsText(id)) ?? ""
    }

    // MARK: Sharing

    func members(_ listID: String) -> [MembershipRecord] {
        _ = version
        return (try? store.memberships(ofList: listID)) ?? []
    }

    /// The list's or shared folder's title for the sheet; nil once it's gone.
    func sharingTitle(_ target: InviteTarget) -> String? {
        _ = version
        switch target {
        case .list(let id): return list(id)?.displayName
        case .folder(let id): return ((try? store.fetch(SharedFolderRecord.self, id: id)) ?? nil)?.title
        }
    }

    /// What the sharing sheet shows (WxCore SharingSheet, the same rule as every client).
    /// A list in a shared folder shows the folder's people, read-only.
    func sharingSheet(_ target: InviteTarget, hasLink: Bool) -> SharingSheet {
        _ = version
        var members = target
        var throughFolder = false
        if case .list(let id) = target, let folder = list(id)?.sharedFolderID {
            members = .folder(folder)
            throughFolder = true
        }
        return SharingSheet.make(me: me, subject: target.isFolder ? .folder : .list,
                                 members: (try? store.sharingMembers(members)) ?? [], hasLink: hasLink, throughFolder: throughFolder)
    }

    func setRole(_ membershipID: String, _ role: String, folder: Bool) {
        if folder {
            perform { try await $0.setRole(folderMembership: membershipID, role: role) }
        } else {
            perform { try await $0.setRole(listMembership: membershipID, role: role) }
        }
    }

    func stopSharing(_ target: InviteTarget) async throws {
        try await engine.stopSharing(target)
        await coordinator.nudge()
    }

    func removeMember(_ id: String, folder: Bool) {
        if folder {
            perform { try await $0.removeFolderMembership(id) }
        } else {
            perform { try await $0.removeMembership(id) }
        }
    }

    // MARK: Settings

    func setting(_ key: String) -> String {
        _ = version
        return (try? store.setting(key)) ?? ""
    }

    func setSetting(_ key: String, _ value: String) {
        perform { try await $0.setSetting(key, value) }
    }

    /// Choose a theme as every client does (WxCore Appearance.settingsToChoose): the font
    /// shown now is kept, so choosing a theme never changes the font.
    func chooseTheme(_ name: String) {
        let writes = appearance.settingsToChoose(theme: name)
        perform { engine in
            for write in writes { try await engine.setSetting(write.key, write.value) }
        }
    }

    var myName: String {
        _ = version
        return user(me)?.name ?? ""
    }

    func renameMe(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != myName else { return }
        perform { try await $0.rename(to: name) }
    }

    /// Everything you can see, from the server, as JSON text (Export).
    func exportText() async throws -> String {
        let json = try await engine.export()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(json)
        return String(decoding: data, as: UTF8.self)
    }

    func calendarFeed() async throws -> String {
        try await engine.calendarFeedURL().absoluteString
    }

    func requestDeletion() async throws -> (email: String, devCode: String?) {
        try await engine.requestAccountDeletion()
    }

    func deleteAccount(code: String) async throws {
        if isGuest { try await engine.deleteGuestAccount() } else { try await engine.deleteAccount(code: code) }
    }

    // MARK: Search, tags, activity

    func tags() -> [String] {
        _ = version
        return (try? store.tags()) ?? []
    }

    func tagged(_ tag: String) -> [TaskRecord] {
        _ = version
        return (try? store.tagged(tag)) ?? []
    }

    func activity() -> [Store.ActivityItem] {
        _ = version
        return (try? store.activity()) ?? []
    }

    var unreadActivity: Int {
        _ = version
        if unreadCache.version != version { unreadCache = (version, (try? store.unreadActivityCount()) ?? 0) }
        return unreadCache.count
    }

    /// The home screen asks each time it's drawn; the number changes only with the store.
    @ObservationIgnored private var unreadCache = (version: -1, count: 0)

    func markActivityRead() {
        setSetting("activity_read_at", ISO8601DateFormatter().string(from: Date()))
    }

    func delete(_ id: String) {
        showToast(.deleted([Toast.Item(id: id, title: task(id)?.title ?? "")]))
        perform { try await $0.deleteTask(id) }
    }

    func showToast(_ new: Toast) {
        // What's wrong shows at the bottom, where the keyboard is while you write in a chat.
        if new.kind == .problem, chat.isWriting { chat.rest() }
        let shown = toast?.followed(by: new) ?? new
        toast = shown
        toastHide?.cancel()
        guard let seconds = shown.seconds else { return }
        toastHide = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    /// The message tapped: Undo opens the completed to-dos again, or brings the deleted ones back;
    /// one that moved shows in the list it went to (Back goes to that list, then to the lists).
    func tapToast() {
        guard let tapped = toast else { return }
        toast = nil
        if tapped.kind == .moved, let id = tapped.items.first?.id, let task = task(id) {
            path = NavigationPath()
            path.append(Place.list(task.listID))
            return openTodo(id, from: task.listID)
        }
        guard tapped.undoes else { return }
        let ids = tapped.items.map(\.id)
        if tapped.kind == .completed {
            perform { for id in ids { try await $0.completeTask(id, false) } }
        } else {
            perform { for _ in ids { try await $0.undoDelete() } }
        }
    }

    func copy(_ text: String) {
        UIPasteboard.general.string = text
        showToast(.done("Copied"))
    }

    /// An address tapped in a comment, a title ("tag:…") or a page: the app's own opens here, others in the browser.
    func openAddress(_ address: String) {
        if address.hasPrefix("tag:") {
            path.append(TagRoute(tag: String(address.dropFirst(4))))
        } else if TaskLink.id(from: address) != nil || WxCore.ListLink.id(from: address) != nil, let url = URL(string: address) {
            AppModel.shared.open(url)
        } else if let url = URL(string: address) {
            opener?(url)
        }
    }

    func openList(_ id: String) {
        guard list(id) != nil else { return showToast(.problem("That list isn’t here")) }
        show(.list(id))
    }

    /// A widget's smart list, or Add a To-Do.
    func open(_ screen: ScreenLink) {
        switch screen {
        case .smart(let kind): show(.smart(kind.rawValue))
        case .add:
            guard let inbox else { return }
            wantsAdd = inbox.id
            show(.list(inbox.id))
        }
    }

    /// A list's screen over whatever's showing (as a to-do's link), unless it's the one showing.
    func show(_ place: Place) {
        if onScreen != place { path.append(place) }
    }

    /// The list on screen (`ListScreen` says).
    var onScreen: Place?

    /// The list whose add field takes the keyboard when it shows (Add a To-Do).
    var wantsAdd: String?

    /// Files for a to-do ("task:<id>"), a list ("list:<id>", each an item of its own) or the Inbox.
    func addPicked(_ files: [PickedFile], for target: String) {
        guard !files.isEmpty else { return }
        let id = String(target.drop { $0 != ":" }.dropFirst())
        let toTask = target.hasPrefix("task:")
        guard let listID = toTask ? id : (target.hasPrefix("list:") && list(id) != nil ? id : inbox?.id) else { return }
        if target == "inbox" { showToast(.done(files.count == 1 ? "Added to Inbox" : "Added \(files.count) to Inbox")) }
        perform { engine in
            defer { for file in files { try? FileManager.default.removeItem(at: URL(fileURLWithPath: file.path).deletingLastPathComponent()) } }
            for file in files {
                if toTask {
                    _ = try await engine.attachFile(to: listID, path: file.path, contentType: file.type)
                } else {
                    _ = try await engine.addFileItem(toList: listID, path: file.path, contentType: file.type)
                }
            }
        }
    }

    /// What the sync line says: nothing while all is well.
    var syncWords: String? {
        switch status {
        case .syncing: "Syncing…"
        case .offline(let why), .failed(let why), .limited(let why): why
        case .idle, nil: nil
        }
    }

    // MARK: Invitations you haven't answered

    /// A list or shared folder someone invited you to.
    struct Invitation: Identifiable {
        enum Kind { case list, folder }
        let id: String
        let kind: Kind
        let title: String
        let invitedBy: String?
        let role: String
    }

    func invitations() -> [Invitation] {
        _ = version
        return once("invitations") { readInvitations() }
    }

    /// Only invited to it, not on it yet.
    func isInvited(_ listID: String) -> Bool {
        _ = version
        return ((try? store.myMemberships()) ?? []).contains { !$0.isAccepted && $0.listID == listID }
    }

    private func readInvitations() -> [Invitation] {
        let lists = ((try? store.myMemberships()) ?? []).filter { !$0.isAccepted }.map {
            Invitation(id: $0.id, kind: .list, title: list($0.listID)?.title ?? "A shared list", invitedBy: $0.invitedByID, role: $0.role)
        }
        let folders = ((try? store.myFolderMemberships()) ?? []).filter { !$0.isAccepted }.map { m in
            Invitation(id: m.id, kind: .folder,
                       title: ((try? store.fetch(SharedFolderRecord.self, id: m.sharedFolderID)) ?? nil)?.title ?? "A shared folder",
                       invitedBy: m.invitedByID, role: m.role)
        }
        return lists + folders
    }

    func accept(_ invitation: Invitation) {
        let id = invitation.id
        switch invitation.kind {
        case .list: perform { try await $0.acceptInvite(membershipID: id) }
        case .folder: perform { try await $0.acceptFolderInvite(membershipID: id) }
        }
    }

    func decline(_ invitation: Invitation) {
        let id = invitation.id
        switch invitation.kind {
        case .list: perform { try await $0.removeMembership(id) }
        case .folder: perform { try await $0.removeFolderMembership(id) }
        }
    }

    // MARK: Report and block (WxCore's ReportPrompt decides what's offered and every sentence)

    struct Reporting: Identifiable {
        let prompt: ReportPrompt
        var id: String { prompt.personID + ":" + String(describing: prompt.target) }
    }

    func reportPrompt(_ invitation: Invitation) -> ReportPrompt? {
        switch invitation.kind {
        case .list:
            guard let m = ((try? store.myMemberships()) ?? []).first(where: { $0.id == invitation.id }) else { return nil }
            return ReportPrompt.listInvitation(m, store: store, me: me)
        case .folder:
            guard let m = ((try? store.myFolderMemberships()) ?? []).first(where: { $0.id == invitation.id }) else { return nil }
            return ReportPrompt.folderInvitation(m, store: store, me: me)
        }
    }

    func reportPrompt(_ comment: CommentRecord) -> ReportPrompt? { ReportPrompt.comment(comment, store: store, me: me) }

    func report(_ prompt: ReportPrompt?) {
        if let prompt { reporting = Reporting(prompt: prompt) }
    }

    /// Sends it (or with `blockOnly`, just the block); returns what the sheet ends with.
    func sendReport(_ prompt: ReportPrompt, note: String, alsoBlock: Bool, blockOnly: Bool) async -> (title: String, text: String?) {
        do {
            let blocked = try await prompt.send(engine, note: note, alsoBlock: alsoBlock, blockOnly: blockOnly)
            await coordinator.nudge()
            return blockOnly ? (prompt.blockedDone, nil) : (ReportPrompt.thanks, prompt.blockedNote(blocked))
        } catch {
            return (ReportPrompt.failure(error), nil)
        }
    }

    // MARK: History (from the server, as on the iPhone)

    enum HistorySubject: Hashable {
        case task(String), list(String)
        var isList: Bool { if case .list = self { true } else { false } }
    }

    func history(_ subject: HistorySubject) async -> [HistoryEntry]? {
        switch subject {
        case .task(let id): try? await engine.history(task: id)
        case .list(let id): try? await engine.history(list: id)
        }
    }

    /// Puts one change back; nil, or why it couldn't.
    func restore(_ entry: HistoryEntry) async -> String? {
        do { try await engine.restore(entry); await coordinator.nudge(); return nil }
        catch { return "Couldn't restore that (it may have changed meanwhile)." }
    }

    func restoreList(_ subject: HistorySubject, to entry: HistoryEntry) async -> String? {
        guard case .list(let id) = subject else { return nil }
        do { try await engine.restoreList(id, to: entry.at); await coordinator.nudge(); return nil }
        catch { return "Some things couldn't be restored; try again." }
    }

    // MARK: Assigning

    /// Who a to-do on this list can be given to (you first, as on the iPhone).
    func people(inList listID: String) -> [String] {
        _ = version
        return once("people " + listID) { (try? store.people(inList: listID)) ?? [] }
    }

    /// What Assign and typing @ offer in a list with no agents (WxCore AgentOffer).
    func agentOffers(inList listID: String) -> AgentOffers? {
        try? store.agentOffers(inList: listID, me: me, mine: ownAgents)
    }

    func loadOwnAgents() async {
        if let fetched = try? await engine.agents(server: account.server), fetched != ownAgents { ownAgents = fetched }
    }

    func assign(_ taskID: String, to userID: String?) {
        perform { try await $0.updateTask(taskID) { $0.assigneeID = userID } }
    }

    // MARK: Devices, and keeping an account made without an email

    var isGuest: Bool { account.email.hasSuffix(".invalid") }

    func requestEmailCode(_ email: String) async throws -> String? { try await engine.requestEmailCode(email).devCode }

    /// Keeps the account with this email: everything in it stays.
    func addEmail(_ email: String, code: String) async throws {
        try await engine.addEmail(email, code: code)
        account.email = email
        try? account.save()
    }

    func setStarred(_ id: String, _ starred: Bool) {
        perform { try await $0.updateTask(id) { $0.starred = starred } }
    }

    /// A change: written to the store, then synced. What didn't work is said at the bottom.
    func perform(_ edit: @escaping @Sendable (SyncEngine) async throws -> Void) {
        let engine = engine, coordinator = coordinator
        Task {
            do { try await edit(engine) } catch {
                DiagnosticLog.shared.record("edit", error: error)
                showToast(.problem(UserFacingError.words(for: error)))
                // Nothing changed in the store, but a control may show what was tapped.
                version += 1
            }
            await coordinator.nudge()
        }
    }
}
