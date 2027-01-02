import Foundation
import Observation
import UIKit
import UserNotifications
import WidgetKit
import WxCore

/// The signed-in account, saved in the app's Application Support folder. Readable once the phone
/// has been unlocked after a restart: a background refresh reads it with the screen locked.
struct Account: Codable {
    var server: String
    var email: String
    var token: String
    var userID: String

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Wxnderlist")
    }

    static var storePath: String { directory.appendingPathComponent("store.sqlite").path }
    static var file: URL { directory.appendingPathComponent("account.json") }

    static func load() -> Account? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Account.self, from: data)
    }

    func save() throws {
        try FileManager.default.createDirectory(at: Account.directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Account.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func forget() { try? FileManager.default.removeItem(at: directory) }
}

/// The app's state: signed in or not, the engine, and a `version` that ticks
/// on every store change so views re-read what they show.
@Observable
final class AppState {
    var session: Session? {
        didSet { if let session { Self.latestSession = session } }
    }
    /// The session signed in last, while anything still uses it: for a view drawn before SwiftUI
    /// gives it one (CurrentSession).
    private(set) static weak var latestSession: Session?
    var signInError: String?
    /// Which server the sign-in screen is for (WxCore's rule): session state, so Settings ▸ Sign In
    /// to Another Server… can open it with the address field showing.
    var signInServer = AppState.freshSignInServer()
    static func freshSignInServer() -> SignInServer {
        var preset = Bundle.main.object(forInfoDictionaryKey: "WXServerURL") as? String
        #if DEBUG
        preset = Automation.env["WX_THIS_MAC_URL"] ?? preset
        #endif
        return SignInServer(preset: preset, development: SignInView.isDevelopment,
                            thisMac: SignInView.thisMacReachable, lastUsed: LastServer.saved(in: .standard))
    }
    /// A sign-in link opened in the app (SignInLinks.swift): what's asked or said about it.
    var signInLink: SignInLinkStep? {
        didSet { if signInLink != oldValue { SignInLinkAlert.draw(signInLink, self) } }
    }
    /// For App Intents, which run in the app but outside the view tree.
    nonisolated(unsafe) static weak var shared: AppState?
    /// The one AppState: the app's scene and a background refresh (which can
    /// run with no scene at all, iOS having launched the app for it) share it.
    static let instance = AppState()

    private init() {
        #if DEBUG
        // Automation asking for another account (WX_SIGN_IN_EMAIL) starts from nothing: what the
        // last one left would be under it otherwise.
        if let email = Automation.env["WX_SIGN_IN_EMAIL"], email != "guest", let old = Account.load(), old.email != email {
            Account.forget()
            Session.forgetKept()
        }
        // The sign-in screen, whoever was signed in before.
        if Automation.env["WX_SIGNED_OUT"] != nil {
            Account.forget()
            Session.forgetKept()
            LastServer.forget(in: .standard)
            signInServer = Self.freshSignInServer()
        }
        #endif
        if let account = Account.load() {
            session = try? Session(account: account)
            ExtensionFiles.begin(userID: account.userID)
        }
        AppState.shared = self
    }

    /// `askName`: a new account's guessed name, so the name step asks once (`SignedIn.newAccount`).
    func signedIn(_ account: Account, askName: String? = nil) throws {
        try account.save()
        LastServer.save(account.server, in: .standard)
        session = try Session(account: account)
        session?.askName = askName
        ExtensionFiles.begin(userID: account.userID)
        BackgroundSync.schedule()
    }

    /// Signs out on this device at once, then tells the server and stops sync
    /// in the background: on a slow network, waiting for either first made
    /// Sign Out look like it did nothing. `toAnotherServer`: the sign-in screen asks for its address.
    func signOut(toAnotherServer: Bool = false) async {
        let old = session
        Account.forget()
        signInServer = Self.freshSignInServer()
        if toAnotherServer { signInServer.useAnother() }
        old?.askingToLeave = nil
        await Self.closeWhatsOpen()
        session = nil
        if let old {
            Task {
                await old.stop()
                try? await EmailAuth.signOut(baseURL: URL(string: old.account.server)!, token: old.account.token)
            }
        }
        BackgroundSync.cancel()
        // Nothing of this account stays on the device: its reminders, the folders it had open.
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        UserDefaults.standard.removeObject(forKey: "expandedFolders")
        UserDefaults.standard.removeObject(forKey: Session.lastPlaceKey)
        Session.forgetKept()
        SpotlightIndex.shared.clear()
        ExtensionFiles.clear()
        WidgetCenter.shared.reloadAllTimelines()
    }
}

extension AppState {
    /// Closes every sheet and question over the app. One whose view is taken away while it's up stays
    /// on the screen, over the sign-in screen and the next account. While one is still opening it can't
    /// be closed, so this asks again for up to a second.
    @MainActor static func closeWhatsOpen() async {
        let roots = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).compactMap(\.rootViewController)
        for _ in 0..<50 {
            let open = roots.filter { $0.presentedViewController != nil }
            if open.isEmpty { return }
            for root in open { root.dismiss(animated: false) }
            if roots.allSatisfy({ $0.presentedViewController == nil }) { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// One signed-in account: store, engine, sync coordinator, change ticks.
@Observable
final class Session {
    let account: Account
    let store: Store
    let engine: SyncEngine
    let coordinator: SyncCoordinator
    /// The socket (for push: how this copy is used, and its device).
    @ObservationIgnored let transport: SocketTransport
    var version = 0
    /// Counts the changes to only the writing on to-dos' pages (`StoreChange.pages`): the open page reads
    /// it beside `version`, so saving what's typed doesn't draw the screens behind it again.
    private(set) var pagesVersion = 0
    /// Counts every change to the store, sync's own notes too. For the checks' waiting: no screen reads it.
    private(set) var changeCount = 0
    /// Whether the iPhone is in Dark Mode: the System appearance draws the theme's dark set then.
    /// Read from the window scenes, which the app's own Light or Dark (set on their windows) doesn't change.
    var systemDark = false
    @ObservationIgnored private var sceneTraits: [any UITraitChangeRegistration] = []
    /// `appearance` as of a version (ThemeStyle.swift): read once per change to the store, not on every row's draw.
    @ObservationIgnored var appearanceRead: (version: Int, appearance: WxCore.Appearance)?
    @ObservationIgnored var swatchRead: (version: Int, systemDark: Bool, swatch: Swatch)?
    /// The navigation stack on the home screen (automation can set it).
    var path: [Destination] = [] {
        didSet {
            guard path != oldValue else { return }
            tellPresence()
            savePlace()
            followPath()
            chat.follow(path)
            // Asking to leave a list is about that list on screen: going elsewhere drops the question.
            if let id = askingToLeave, !path.contains(.list(id)) { askingToLeave = nil }
            // A search's changes are gone when you leave it, but with a to-do it found open over it.
            if let queryEdit, path.first?.selection?.queryPlace != queryEdit.place { self.queryEdit = nil }
            if focusQuery, path.first?.selection?.queryPlace == nil { focusQuery = false }
        }
    }
    static let lastPlaceKey = "lastSelection"

    /// The list an open item is in, when it was opened from somewhere else (ListPill).
    func listElsewhere(_ task: TaskRecord) -> ListRecord? {
        let under: String? = if case .list(let id)? = path.first { id } else { nil }
        return ListPill.shows(itemList: task.listID, under: under, open: !path.isEmpty) ? list(task.listID) : nil
    }

    /// The name of what's behind an open item, where Back goes ("" when it has none, as another item).
    func nameBehind(_ task: TaskRecord) -> String {
        guard let at = path.lastIndex(of: .task(task.id)), at > 0 else { return list(task.listID)?.displayName ?? "" }
        return switch path[at - 1] {
        case .list(let id): list(id)?.displayName ?? ""
        case .smart(let kind): kind.title
        case .saved(let id): name(of: .saved(id))
        case .search: String(localized: "Search")
        case .trash: TrashWords.title
        case .task, .trashed, .chat, .folderInvitation, .deck: ""
        }
    }

    /// The lists at hand on an iPhone, in the overview behind the open one (DeckModel.swift).
    var kept: KeptLists<LastPlace>? = Session.readKept()
    let deck = DeckModel()
    /// The path is changing to follow the overview, which stays.
    @ObservationIgnored var movingInDeck = false

    /// The list that's open, for the next launch.
    private func savePlace() {
        let place: LastPlace? = switch path.first {
        case .list(let id)?: .list(id)
        case .smart(let kind)?: .smart(kind)
        case .saved(let id)?: .saved(id)
        default: nil
        }
        if let place { UserDefaults.standard.set(place.saved, forKey: Self.lastPlaceKey) }
    }

    /// An iPad always has a list beside the lists: with none open, the one last open (`last`: at launch),
    /// or the Inbox (a list that was open is gone).
    func openSomething(last: Bool) {
        guard path.isEmpty else { return }
        let saved = last ? UserDefaults.standard.string(forKey: Self.lastPlaceKey) : nil
        switch LastPlace.opening(saved: saved, inbox: inbox?.id, exists: { list($0) != nil }, searchExists: { store.kept(.saved($0)) != nil }) {
        case .list(let id)?: path = [.list(id)]
        case .smart(let kind)?: path = [.smart(kind)]
        case .saved(let id)?: path = [.saved(id)]
        case nil: break
        }
    }

    /// A new account's name step (session state, not kept across launches): the guessed name
    /// to start the field with, until Continue or Skip. Nil for an existing account: never asked.
    var askName: String?
    /// The Report or Block sheet's subject (session state; nil when it's closed).
    var reporting: ReportPrompt?
    var reportingHost: ReportHost = .root
    /// What the last report or block ended with (its thanks, or why not), for the checks' report.
    var reportOutcome: String?
    /// Presence (ephemeral): who else has the open list open, and which item.
    var present: [ListPresence.Person] = [] {
        didSet {
            guard present != oldValue else { return }
            here = here.updated(people: present.map { ($0.userID, $0.open) }, listID: presenceListID, at: PresenceCapsuleView.now)
        }
    }
    /// Who has each to-do open, and since when (PresenceTimeline): the rows' capsules are drawn
    /// from it and the time, each row from its own. What has finished leaving is let go of when it has.
    let rowPresence = PresenceRows()
    private var here: PresenceTimeline {
        get { rowPresence.timeline }
        set {
            guard newValue != here else { return }
            rowPresence.set(newValue)
            schedulePrune()
        }
    }
    @ObservationIgnored private var pruning: Task<Void, Never>?
    /// The list presence was last told this copy has open.
    @ObservationIgnored private var presenceListID: String?

    private func schedulePrune() {
        pruning?.cancel()
        guard let at = here.nextPrune else { return }
        let wait = max(at - PresenceCapsuleView.now, 0) + 0.005
        pruning = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.here = self.here.pruned(at: PresenceCapsuleView.now)
        }
    }
    @ObservationIgnored var presence: ListPresence?

    /// Joins a list or shared folder with an invite link, then opens it.
    func join(inviteLink text: String) {
        let engine = engine
        Task { @MainActor in
            do {
                switch try await engine.join(inviteLink: text) {
                case .list(let id): path = [.list(id)]
                case .folder(let id):
                    if let first = try? store.lists().first(where: { $0.sharedFolderID == id }) { path = [.list(first.id)] }
                }
            } catch {
                showToast(.problem(Session.describe(error), message: "Couldn’t join: " + Session.describe(error)))
            }
        }
    }

    /// To-dos open beside the list here (an iPad's panes, a folding iPhone's halves), not over it.
    var besideList = false

    /// Tells the list's other copies what this one has open (from the path).
    func tellPresence() {
        var listID: String?
        var taskID: String?
        for d in path {
            switch d {
            case .list(let id): listID = id
            case .chat(let id): listID = id
            // (One of another list, opened from a message: there, only its list would know it.)
            case .task(let id): if let list = task(id)?.listID, list == listID ?? list { (listID, taskID) = (list, id) }
            case .smart, .saved, .search, .folderInvitation, .trash, .trashed, .deck: break
            }
        }
        presenceListID = listID
        here = here.opened(listID: listID, at: PresenceCapsuleView.now)
        let presence = presence
        Task { await presence?.open(listID: listID, taskID: taskID) }
    }
    /// What's typed in the lists' own search field.
    var searchQuery = ""
    /// An iPhone's lists are being searched: the system's field is open, with its ×.
    var searchingLists = false
    /// The open search as it's being changed (QueryField.swift); nil: as it's kept.
    var queryEdit: QueryEdit?
    /// The open search's field is to take the keyboard.
    var focusQuery = false
    /// A search's name being asked for, and what's typed.
    var namingSearch: NamingSearch?
    var searchName = ""
    /// A saved search's deletion being asked, by its id.
    var deletingSearch: String?
    /// The home screen's open folders, by sidebar item id ("folder:…", "shared:…"): session state,
    /// saved for the next launch (and forgotten at sign-out). Automation opens one with open-folder.
    var openFolders: Set<String> = Set((UserDefaults.standard.string(forKey: "expandedFolders") ?? "").split(separator: ",").map(String.init)) {
        didSet { UserDefaults.standard.set(openFolders.sorted().joined(separator: ","), forKey: "expandedFolders") }
    }
    /// The activity sheet, and the events opened with "Show N more" while it's up.
    var showActivity = false {
        didSet { if !showActivity { activityExpanded = [] } }
    }
    var activityExpanded: Set<String> = []
    /// A list's history showing (its ⋯ ▸ Show History), by the list's id.
    var showListHistory: String?
    /// What Delete Now or Empty Trash is asking.
    var trashAsk: TrashAsk?
    /// The deleted lists and folders that show what's in them.
    var unfoldedInTrash: Set<String> = []
    /// A list's Delete or Leave being asked (its ⋯ ▸ Delete List… / Leave List… / Leave Folder…), by the list's id.
    var askingToLeave: String?
    /// The sharing sheet showing (a list's or a shared folder's), from anywhere.
    var sharing: InviteTarget?
    /// The app's Settings sheet. Closing it ends what Settings ▸ Agents showed once.
    var showSettings = false {
        didSet { if !showSettings { agentsPane = AgentsPaneModel(); settingsPath = [] } }
    }
    /// The page open in Settings (empty: its root).
    var settingsPath: [SettingsPage] = []
    /// Settings ▸ Agents' shown-once secrets, confirmations in place and errors, while Settings is open.
    var agentsPane = AgentsPaneModel()
    /// Keeping a guest account (KeepAccount.swift): what's typed, and what's showing.
    var keepEmail = ""
    var keepCode = ""
    var keepCodeSent = false
    var keepMessage: String?
    var keepProblem: String?
    /// Settings ▸ Emails (AccountEmails.swift): the account's emails and Apple ID
    /// (nil until the server answers), and what the last remove or link said.
    var accountEmails: AccountEmails?
    /// What this account's server says about signing in (nil until it answers): whether Settings offers an Apple ID.
    var signInOptions: SignInOptions?
    var offersApple: Bool { SignInOffer(signInOptions, server: account.server, builtInApple: true).apple }
    var emailsMessage: String?
    /// Settings ▸ Add Another Email: what's typed, what the server said, and the
    /// link itself when a development server sends it back.
    /// Where the account is signed in, as the server last said, or why it isn't known (Settings ▸ Account).
    var devices: [Device]?
    var devicesProblem: String?
    var newEmail = ""
    var newEmailMessage: String?
    var newEmailDevLink: String?
    /// The server was put back from a backup (WxCore's RestoredServer), and the question about it is
    /// showing (RestoredServerPrompt), or its export is being saved.
    var restoredServer: String?
    var restoredExport: DatabaseFile?
    /// A guest's "Sign out and lose everything?" is showing.
    var askToLeave = false
    /// Deleting the account: the "Delete your account?" question is showing.
    var askToDeleteAccount = false
    /// Where the deletion code went, once emailed (the code prompt shows while set);
    /// a development server sends the code itself too.
    var deletionCodeSent: (email: String, devCode: String?)?
    /// What's typed in the code prompt.
    var deletionCode = ""
    /// Why the last step of deleting the account didn't work.
    var deletionProblem: String?
    /// The account is gone; the app signs out.
    var accountDeleted = false
    /// Settings ▸ Send Diagnostic Report (DiagnosticReportSheet): the report as shown, made once
    /// when it opens (nil: closed); sending it, the code it got, or why it couldn't go, and where to write.
    var diagnosticText: String?
    var diagnosticSending = false
    var diagnosticCode: String?
    var diagnosticProblem: String?
    /// The server's support address from its answer (nil: it gave none; "whoever runs your server").
    var diagnosticSupport: String?
    /// Automation: the sheet is on screen (its onAppear/onDisappear), so a check proves it's drawn.
    @ObservationIgnored var diagnosticSheetShown = false
    /// Launch-time automation (Automation.run) has done its steps and opened its route: touch
    /// tests wait for it, so the route doesn't move them off a screen they opened themselves.
    var automationDone = false
    /// The step it's on until then ("first sync", "add-to:Errands=stamps", "route"…), for a
    /// test that waited for it in vain: its failure shows where the automation stopped.
    var automationStep = "" {
        didSet {
            #if DEBUG
            Automation.Channel.note(step: automationStep)
            #endif
        }
    }
    /// The open to-do's due plan sheet is showing.
    var showDuePlan = false
    /// The to-do whose When shows over the list (its row's Due Date…).
    var duePlanFor: String?
    /// Your own agents, as last fetched: the Who menus offer them (AssignMenuItems).
    var ownAgents: [Agent] { get { fetchedAgents ?? [] } set { fetchedAgents = newValue } }
    /// nil: not known yet.
    private(set) var fetchedAgents: [Agent]?
    /// An agent offered in a list with none (Assign, or an @), asked about first; `inRow`: from a row's menu, over the list.
    var agentAsk: (ask: AgentOfferAsk, inRow: Bool)?

    func agentOffers(inList listID: String) -> AgentOffers? {
        try? store.agentOffers(inList: listID, me: me, mine: fetchedAgents)
    }

    /// An offer picked: making an agent opens Settings, ready for its name; one of yours asks first.
    func pick(_ offer: AgentOffer, at place: AgentPlace, then: AgentOfferAsk.Then, inRow: Bool = false) {
        switch offer {
        case .new:
            agentsPane.session.add(to: place)
            settingsPath = [.agents, .addAgent]
            showSettings = true
        case .add(let id, let name):
            agentAsk = (AgentOfferAsk(agentID: id, name: name, place: place, then: then), inRow)
        }
    }
    /// The files Download fetched, while the sheet asks where to put them.
    var downloaded: [URL]?
    /// The to-do whose history sheet is showing.
    var showHistoryFor: String?

    /// A day picked in the due plan's month: due then; the due day again clears it.
    func pickDueDay(_ taskID: String, _ day: String) {
        let due = task(taskID)?.dueDate
        perform { try await $0.updateTask(taskID) { $0.dueDate = due == day ? nil : day } }
    }
    /// The ⌘K command bar (hardware keyboard).
    var showCommandBar = false
    /// The filter pill chosen above each list, and Today (session state; by list id, or "smart:today").
    var itemFilters: [String: ItemFilter] = [:]
    /// The lists' chats: what's being written, what's pointed at, what came in (ListChatView).
    var chat = ChatSession()
    /// The Agents smart list's switcher: my agents' to-dos or everyone's (session state).
    var agentsScope: AgentsList.Scope = .mine
    /// A section of the to-do detail to scroll to ("files", "comments").
    var scrollTarget: String?
    /// Automation: words for the open to-do's comment field, sent as Send does (bin/ios-check).
    var sendCommentRequest: String?
    /// The small message at the bottom (ToastWindow).
    var toast: Toast?
    @ObservationIgnored private var toastHide: Task<Void, Never>?
    var status: SyncCoordinator.Status = .syncing
    /// When the latest sync began (a fresh session is syncing from the start: the first sign-in shows it).
    var syncStarted: Date? = Date()
    /// Bumped when a finished sync's indicator has been up long enough, so it's drawn again (and goes).
    var syncTick = 0
    /// What the home bar shows of syncing (WxCore's rule, as on the Mac).
    var syncIndicator: SyncIndicator? {
        _ = syncTick
        return SyncIndicator.look(status, lastStarted: syncStarted, minimumShown: Automation.noAnimations ? 0 : SyncIndicator.minimumShown)
    }
    @ObservationIgnored private var observer: StoreObserver?
    /// What the next tick says changed (nil: none is on its way).
    @ObservationIgnored private var changeToTick: StoreChange?

    init(account: Account, storePath: String? = Account.storePath) throws {
        self.account = account
        store = try Store(path: storePath)
        let transport = SocketTransport(baseURL: URL(string: account.server)!, token: account.token, userID: account.userID)
        self.transport = transport
        engine = try SyncEngine(store: store, transport: transport, userID: account.userID)
        coordinator = SyncCoordinator(engine: engine, transport: transport)
        presence = ListPresence(transport: transport, me: account.userID) { [weak self] people in
            DispatchQueue.main.async { self?.present = people }
        }
        observer = store.observeChanges { [weak self] change in
            DispatchQueue.main.async { self?.tick(change) }
        }
        // A change the server refused is put back as the server has it: say why, as the Mac
        // does, instead of it just jumping back.
        let engineForRefusals = engine
        Task { [weak self] in
            await engineForRefusals.setRefusalHandler { refusal in
                DispatchQueue.main.async {
                    self?.showToast(refusal.toast)
                    if let unsent = refusal.unsent { self?.putBack(unsent.text, in: unsent.listID) }
                    if let unsaved = refusal.unsaved { self?.putBack(unsaved) }
                }
            }
        }
        Task {
            await coordinator.onStatus { [weak self] status in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if status == .syncing, self.status != .syncing { self.syncStarted = Date() }
                    self.status = status
                    if case .idle = status {
                        self.adoptTimeZone()
                        DispatchQueue.main.asyncAfter(deadline: .now() + SyncIndicator.minimumShown) { [weak self] in self?.syncTick += 1 }
                    }
                }
            }
            await coordinator.onRestoredServer { restored in
                DispatchQueue.main.async { [weak self] in self?.askAboutRestore(restored) }
            }
            await coordinator.start()
        }
        Notifications.shared.start(self)
        // Push (docs/push.md): a device token only once the server says it sends pushes.
        Task {
            // Full permission then (asked once): the quiet provisional kind puts pushes
            // in Notification Center without a banner or sound.
            await transport.onPushOn {
                DispatchQueue.main.async {
                    Notifications.requestPermission()
                    // Unless it's off on this iPhone (Settings ▸ Push notifications).
                    if PushSetting.wanted { Notifications.registerForPush() }
                    NotificationCenter.default.post(name: .pushDidChange, object: nil)
                }
            }
        }
        startClock()
        watchDarkMode()
    }

    /// Keeps `systemDark` current from every window scene, those connected now and those to come.
    private func watchDarkMode() {
        watchNewScenes()
        NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchNewScenes() }
        }
    }

    @ObservationIgnored private var watchedScenes: Set<ObjectIdentifier> = []

    private func watchNewScenes() {
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) where watchedScenes.insert(ObjectIdentifier(scene)).inserted {
            systemDark = scene.traitCollection.userInterfaceStyle == .dark
            sceneTraits.append(scene.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak self] (scene: UIWindowScene, _: UITraitCollection) in
                self?.systemDark = scene.traitCollection.userInterfaceStyle == .dark
            })
        }
    }

    /// After a finished sync (so a zone another device wrote is in the store):
    /// the device's time zone becomes the synced `time_zone` setting when it
    /// differs, so the server reckons "today" (MCP, repeats) where you are.
    /// Its languages too, for reading dates.
    private func adoptTimeZone() {
        let engine = engine, coordinator = coordinator
        Task {
            let zone = try? await engine.adoptTimeZone(), languages = try? await engine.adoptLanguages()
            if zone == true || languages == true { await coordinator.nudge() }
        }
    }

    @ObservationIgnored private var clock: Timer?

    /// Due labels, Today, the badge and relative times depend on the time:
    /// a new minute or day is a change like any other (views compare their
    /// values, so only what differs redraws).
    private func startClock() {
        NotificationCenter.default.addObserver(forName: UIApplication.significantTimeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        let nextMinute = (Date().timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + 60
        let timer = Timer(fire: Date(timeIntervalSinceReferenceDate: nextMinute + 0.5), interval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    private func tick(_ change: StoreChange = .everything) {
        let queued = changeToTick != nil
        changeToTick = max(changeToTick ?? change, change)
        guard !queued else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let change = changeToTick else { return }
            changeToTick = nil
            changeCount += 1
            // Search looks in pages' text, so its results can change with it.
            if change == .everything || change == .pages && !searchQuery.isEmpty {
                version += 1
                followKeptQuery()
                followChat()
                Notifications.shared.reconcile()
                publishSoon()
            } else if change == .pages {
                pagesVersion += 1
            }
        }
    }

    @ObservationIgnored private var publishQueued = false

    /// Spotlight and the Today widget follow the store, a second after changes settle.
    private func publishSoon() {
        guard !publishQueued else { return }
        publishQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            publishQueued = false
            SpotlightIndex.shared.update(store)
            // Off the main thread: on a big account it takes longer than a frame.
            let store = store, account = account
            Task.detached(priority: .utility) {
                if Self.publishExtensions(store, account) { WidgetCenter.shared.reloadAllTimelines() }
            }
        }
    }

    nonisolated private static func publishExtensions(_ store: Store, _ account: Account) -> Bool {
        ExtensionFiles.publish(store, userID: account.userID, auth: .init(server: account.server, token: account.token))
    }

    func publishNow() {
        SpotlightIndex.shared.update(store)
        if Self.publishExtensions(store, account) { WidgetCenter.shared.reloadAllTimelines() }
    }

    func stop() async {
        clock?.invalidate()
        observer?.cancel()
        await coordinator.stop()
    }

    /// Runs an edit on the engine, then asks for a sync soon. `then` runs
    /// afterwards on the main actor, whether the edit worked or not.
    func perform(_ edit: @escaping @Sendable (SyncEngine) async throws -> Void, then: (() -> Void)? = nil) {
        let engine = engine, coordinator = coordinator
        Task {
            do {
                try await edit(engine)
                await coordinator.nudge()
            } catch {
                DiagnosticLog.shared.record("edit", error: error)
                self.showToast(Self.describe(error))
                // Nothing changed in the store, but a control may show what was tapped:
                // redraw everything from state.
                self.version += 1
            }
            then?()
        }
    }

    /// What a to-do row shows (see TaskRowContent). Reading it in a view's body
    /// observes everything it depends on: the store (via `version`, which also
    /// ticks each minute and at midnight) and the pending ticks.
    func rowContent(_ task: TaskRecord, showList: Bool, smart: Store.SmartList? = nil) -> TaskRowContent {
        _ = version
        return TaskRowContent.make(task, store: store, pending: pendingCompletions, showList: showList, smart: smart)
    }

    /// A Group by section: its heading and its rows.
    struct RowGroup: Identifiable {
        let id: String
        let title: String
        let tasks: [TaskRecord]
        /// What a to-do's row here shows. Read as the row is drawn: Completed can hold thousands.
        let row: (TaskRecord) -> TaskRowContent
        var rows: [TaskRowContent] { tasks.map(row) }
        /// By person or agent: whose agent it is, after the heading's name (dimmer).
        var owner: String? = nil
    }

    /// The sections Group by makes, each row drawn as it is ungrouped (Today and Tomorrow leave out
    /// their own day) and knowing its section (by tag one to-do can be in two). By list, rows don't
    /// repeat the list's name. Nil: not grouped. The list draws these; the checks read them.
    func groupedRows(_ open: [TaskRecord], by grouping: Grouping, isList: Bool, smart: Store.SmartList?) -> [RowGroup]? {
        guard let sections = (try? store.sections(open, by: grouping)) ?? nil else { return nil }
        let showList = grouping != .list && !isList
        return sections.map { s in RowGroup(id: s.id, title: s.title, tasks: s.tasks, row: { self.rowContent($0, showList: showList, smart: smart).inSection(s.id) },
                                            owner: Grouping.member(ofSection: s.id).flatMap(store.agentOwner)) }
    }

    /// A to-do dragged from one section to another changes so it belongs there (nothing happens
    /// where that section doesn't take it: false). `placed`: where in that section, in views ordered
    /// by position; elsewhere (nil) the order decides.
    @discardableResult
    func move(_ id: String, from: String, to section: String, by grouping: Grouping,
              placed: (placement: SyncEngine.Placement, order: SyncEngine.PlaceOrder)? = nil) -> Bool {
        guard let task = (try? store.fetch(TaskRecord.self, id: id)) ?? nil,
              let changes = try? store.groupDrop([(task: task, from: from)], on: section, by: grouping), !changes.isEmpty else { return false }
        if let placed, let change = changes.first {
            perform { try await $0.apply(change.change, to: change.id, at: placed.placement, in: placed.order) }
        } else {
            perform { try await $0.apply(changes) }
        }
        return true
    }

    /// Groups folded shut on this device (WxCore SectionFolds), as Completed folds: per view and grouping.
    private(set) var sectionFolds = SectionFolds(keys: Set(UserDefaults.standard.stringArray(forKey: "foldedSections") ?? []))

    func foldSection(_ view: GroupedView, _ grouping: Grouping, section: String) {
        sectionFolds.toggle(view, grouping, section: section)
        UserDefaults.standard.set(sectionFolds.keys.sorted(), forKey: "foldedSections")
    }

    /// Drops of a to-do that didn't leave it where it was dropped (nothing took it, or the sorting
    /// places it), by id: its grouped row is drawn anew each time (Views' GroupedLine).
    private(set) var movedDrops: [String: Int] = [:]
    func drawAnew(_ id: String) { movedDrops[id, default: 0] += 1 }

    /// A to-do dragged within its section (GroupReorder), dropped above index `above` there: next to
    /// its neighbours. Today and Tomorrow order by position across lists; another smart list
    /// (grouped by list) moves it in its list; a list sorted by me, in my own order.
    func reorder(_ id: String, within section: [String], above: Int, smart: Store.SmartList?, privately: Bool) {
        guard let placement = GroupReorder.placement(section: section, dragged: [id], above: above) else { return }
        perform { engine in
            if let smart, smart == .today || smart == .tomorrow { try await engine.reorderInSmartList(id, smart, placement) }
            else if privately { try await engine.reorderTaskPrivately(id, placement) } else { try await engine.reorderTask(id, placement) }
        }
    }

    @ObservationIgnored private var actionStarts = ActionMotion.Starts()

    /// Group by, as picked for a view (saved for you, on every device); nil is the view's standard (Grouping.standard).
    func chosenGrouping(_ view: GroupedView) -> Grouping? {
        _ = version
        return (try? store.chosenGrouping(view)) ?? nil
    }

    /// What a view is grouped by.
    func grouping(_ view: GroupedView) -> Grouping {
        view.fixed ?? Grouping.applied(chosenGrouping(view), smart: view.smart, overdue: groupingOverdue(view.smart))
    }

    func pickGrouping(_ view: GroupedView, _ grouping: Grouping) { perform { try await $0.setGrouping(view, grouping) } }

    /// Today groups by date while something in it is overdue (Grouping.standard); other views never ask.
    func groupingOverdue(_ smart: Store.SmartList?) -> Bool {
        smart == .today && Grouping.overdue((try? store.smartList(.today)) ?? [])
    }

    func actionStart(_ action: ActionMotion.Action) -> Date? { actionStarts.start(action) }

    private func feedback(_ action: ActionMotion.Action) {
        if !UIAccessibility.isReduceMotionEnabled { actionStarts.begin(action) }
        switch action {
        case .check: UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        case .star: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    func toggleStar(_ task: TaskRecord) {
        let (id, value) = (task.id, !task.starred)
        if value { feedback(.star(id)) }
        perform { try await $0.updateTask(id) { $0.starred = value } }
    }

    func toggleSubtask(_ id: String, completed: Bool) {
        if completed {
            feedback(.check(id))
            let look = store.appearance()
            if look.soundOn { ThemeSoundPlayer.shared.play(look.sound) }
        }
        perform { try await $0.setSubtask(id, completed: completed) }
    }

    /// To-dos ticked and about to be written. With the stored to-dos, the only
    /// input to how a row looks (`TaskRowState`); rows keep no state of their own.
    var pendingCompletions = PendingCompletions()

    /// A tap on a to-do's checkbox, from a row or automation: tick and write
    /// after `pause`, untick a tick not written yet, or reopen.
    @discardableResult
    func tapComplete(_ task: TaskRecord, pause: TimeInterval) -> CompletionTap {
        let id = task.id
        let tap = CompletionTap(task: task, pending: pendingCompletions)
        switch tap {
        case .notATodo:
            break
        case .reopen:
            pendingCompletions.end(id)
            perform { try await $0.completeTask(id, false) }
            toast = toast?.without(id)
        case .cancel:
            pendingCompletions.end(id)
            toast = toast?.without(id)
        case .complete:
            feedback(.check(id))
            let look = store.appearance()
            if look.soundOn { ThemeSoundPlayer.shared.play(look.sound) }
            let token = pendingCompletions.begin(id)
            // A tick that's never ended still stops showing once it expires.
            DispatchQueue.main.asyncAfter(deadline: .now() + PendingCompletions.lifetime + 0.05) { [weak self] in self?.version += 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + pause) { [weak self] in
                guard let self, pendingCompletions.isCurrent(id, token: token) else { return }
                perform({ try await $0.completeTask(id, true) }, then: { [weak self] in self?.pendingCompletions.end(id) })
            }
            // Undo: the to-do is open again, written or not.
            showToast(.completed([Toast.Item(id: id, title: task.title)]))
        }
        return tap
    }

    func syncNow() async { await coordinator.syncNow() }

    /// One background sync (a background refresh, or going to the background):
    /// the coordinator's own sync, then the socket closes; out of time, the
    /// socket closes at once so what's in flight stops (BackgroundSyncRun).
    func backgroundRun() -> BackgroundSyncRun {
        let coordinator = coordinator
        return BackgroundSyncRun(
            work: { try await coordinator.syncInBackground() },
            stop: { await coordinator.transport.disconnect() })
    }

    /// The sync on the way to the background (automation waits for it).
    @ObservationIgnored var leavingSync: Task<Void, Never>?

    /// The app went to the background: ask for the next background refresh,
    /// and sync once now (what was just done goes up, and what came in
    /// meanwhile is in the widget), in the time iOS gives to finish up.
    /// Automation: told first thing on the way to the background (Automation.backgroundRefresh).
    @ObservationIgnored var willLeave: (() -> Void)?

    func wentToBackground() {
        finishMove()
        willLeave?()
        BackgroundSync.schedule()
        let run = backgroundRun(), coordinator = coordinator, presence = presence
        final class Ending { var id = UIBackgroundTaskIdentifier.invalid }
        let ending = Ending()
        func end() {
            guard ending.id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(ending.id)
            ending.id = .invalid
        }
        ending.id = UIApplication.shared.beginBackgroundTask(withName: "Sync") {
            // iOS's time is up: stop the sync (it reports once it has stopped) and let the app be suspended.
            Task { await run.expire() }
            end()
        }
        BackgroundSync.log.notice("background: went")
        leavingSync = Task {
            await coordinator.enterBackground()
            // Idle first: telling the list after the socket closed would open it again.
            await presence?.setIdle(true)
            let outcome = await run.run()
            BackgroundSync.log.notice("background: sync \(String(describing: outcome), privacy: .public)")
            publishNow()
            BackgroundSync.log.notice("background: widget and Spotlight updated")
            end()
        }
    }

    /// Back in front (or opened after iOS launched it in the background): a fresh socket and a sync now.
    func cameToForeground() {
        let coordinator = coordinator
        Task { await coordinator.enterForeground() }
    }

    /// Set by wxnderlist://add (the Add widget, Control Center): the list's add field gets focus.
    var focusAdd = false

    /// Completions made in widgets, applied to the store (and synced).
    func applyWidgetActions() {
        perform { engine in _ = try await engine.applyWidgetActions() }
    }

    /// Shows a to-do (from Spotlight, the widget or a link).
    func open(taskID: String) {
        guard let t = task(taskID) else { return }
        show(.list(t.listID), task: t.id)
    }

    /// Adds what was shared from other apps (the share sheet) to the Inbox.
    func importShared() async {
        let pending = SharedInbox.pending(for: account.userID)
        guard !pending.isEmpty else { return }
        // An item for a list this device hasn't synced yet (made elsewhere): sync first,
        // or it would land in the Inbox.
        func unknown() -> Bool { pending.contains { item in item.listID.map { ((try? store.fetch(ListRecord.self, id: $0)) ?? nil) == nil } ?? false } }
        if inbox == nil || unknown() {
            // A sync already under way (the one at launch) makes syncNow return at once: wait for it, a few seconds at most.
            for _ in 0..<12 {
                await syncNow()
                if inbox != nil && !unknown() { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        guard let inboxID = inbox?.id else { return }
        do {
            let added = try await engine.importShared(into: inboxID)
            await engine.describeLinks(of: added)
            if !added.isEmpty {
                await coordinator.nudge()
                showToast(.done("Added", message: added.count == 1 ? "Added “\(added[0].title)” from the share sheet" : "Added \(added.count) to-dos from the share sheet"))
            }
        } catch {
            showToast(Self.describe(error))
        }
    }

    /// WxCore's one rule for what people are told (the Mac uses it too).
    static func describe(_ error: Error) -> String { UserFacingError.words(for: error) }

    /// Something that didn't work, or can't be done.
    func showToast(_ problem: String) { showToast(.problem(problem)) }

    func showToast(_ new: Toast) {
        let shown = toast?.followed(by: new) ?? new
        toast = shown
        UIAccessibility.post(notification: .announcement, argument: shown.message)
        toastHide?.cancel()
        guard let seconds = shown.seconds else { return }
        toastHide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    /// Download in a to-do's ⋯: fetches the files (kept ones aren't fetched again), then asks where to put them.
    func download(_ files: [FileRecord]) {
        let engine = engine
        Task { @MainActor in
            do {
                var urls: [URL] = []
                for file in files { urls.append(try await FileCache.shared.file(file, engine: engine)) }
                downloaded = urls
            } catch {
                showToast(Self.describe(error))
            }
        }
    }

    /// Deletes a to-do and offers Undo (the engine remembers deletes).
    func deleteWithUndo(_ task: TaskRecord) {
        let id = task.id
        perform { try await $0.deleteTask(id) }
        showToast(.deleted([Toast.Item(id: id, title: task.title)]))
    }

    /// Moves a to-do to another list and says where it went.
    func move(_ id: String, toList listID: String) {
        guard let task = task(id), task.listID != listID, let list = list(listID) else { return }
        perform { try await $0.moveTask(id, toList: listID) }
        showToast(.moved([Toast.Item(id: id, title: task.title)], to: listID, named: list.displayName))
    }

    /// The message tapped: its Undo, or the to-do in the list it moved to (the automation's "undo" step too).
    func tapToast() {
        guard let tapped = toast, tapped.isButton else { return }
        toast = nil
        if tapped.kind == .moved, let id = tapped.items.first?.id { return open(taskID: id) }
        let ids = tapped.items.map(\.id)
        if tapped.kind == .completed {
            // The ticks end (a write not started never starts); a write already on its way is followed by the reopen.
            for id in ids { pendingCompletions.end(id) }
            perform { for id in ids { try await $0.completeTask(id, false) } }
        } else {
            perform { for _ in ids { try await $0.undoDelete() } }
        }
    }

    // MARK: Reads (views call these in `body`, after touching `version`)

    var me: String { account.userID }

    func userName(_ id: String?) -> String {
        guard let id else { return "" }
        if id == me { return "Me" }
        return ((try? store.fetch(UserRecord.self, id: id)) ?? nil)?.name ?? "Someone"
    }

    /// A member's name as drawn (MemberName): an agent's with whose it is after it; "Someone" when unknown.
    func member(_ id: String) -> MemberName {
        store.memberName(id) ?? MemberName(name: userName(id), isAgent: false, ownerName: nil)
    }

    func list(_ id: String) -> ListRecord? { (try? store.fetch(ListRecord.self, id: id)) ?? nil }
    func task(_ id: String) -> TaskRecord? { (try? store.fetch(TaskRecord.self, id: id)) ?? nil }

    var inbox: ListRecord? { (try? store.lists())?.first(where: \.isInbox) }

    func openCount(_ listID: String) -> Int { sidebarCounts.open[listID] ?? 0 }

    /// Who a list or shared folder is shared with (nil: only you), as the Mac's sidebar marks it.
    func shareMark(_ id: String) -> ShareMark? { sidebarCounts.marks[id] }

    /// Every list's open to-dos and shared mark, in a few queries, read once per change to the
    /// store (as the Mac's sidebar does). Each row asked the store for its own (all its
    /// to-dos, and every list's members) as it scrolled into view: the home screen hitched.
    @ObservationIgnored private var sidebarCountsRead: (version: Int, open: [String: Int], marks: [String: ShareMark])?
    private var sidebarCounts: (open: [String: Int], marks: [String: ShareMark]) {
        let version = version
        if let read = sidebarCountsRead, read.version == version { return (read.open, read.marks) }
        let open = (try? store.openCounts()) ?? [:], marks = (try? store.shareMarks()) ?? [:]
        sidebarCountsRead = (version, open, marks)
        return (open, marks)
    }

    /// Adds what's typed (MixedAdd): a to-do, a page item or a link ("/todo" keeps it a to-do).
    /// In a smart list (`smart`), it gets what that list shows. `dates`: the add field's are only
    /// the date tapped (Siri's are read from the words); `starred` and `assigneeID`: its Star and Assign chips.
    func addTask(_ text: String, to listID: String?, smart: Store.SmartList? = nil, dates: QuickAdd.Dates,
                 starred: Bool = false, assigneeID: String? = nil, filter: ItemFilter? = nil) {
        guard let listID = listID ?? inbox?.id else { return }
        perform { engine in
            let item = try await engine.addItem(text, toList: listID, dates: dates, starred: starred, assigneeID: assigneeID, smart: smart, filter: filter)
            // A bare address takes its page's title once it's read.
            Task { await engine.titleLinkItemFromPage(item.id) }
        }
    }
}

