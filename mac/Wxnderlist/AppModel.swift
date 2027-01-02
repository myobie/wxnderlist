import AppKit
import WxCore

extension Notification.Name {
    /// The store changed (local edit, live update, or walk). Views reload.
    static let storeDidChange = Notification.Name("WxStoreDidChange")
    /// Only the writing on to-dos' pages, or sync's own notes, changed (`StoreChange`): nothing but the open
    /// page, History and the checks' waiting listens. Any other change posts `storeDidChange` instead.
    static let pagesDidChange = Notification.Name("WxPagesDidChange")
    /// A to-do was ticked or unticked before its write (AppModel.pendingCompletions).
    static let pendingCompletionsDidChange = Notification.Name("WxPendingCompletionsDidChange")
    /// The sidebar selection changed.
    static let selectionDidChange = Notification.Name("WxSelectionDidChange")
    /// The lists open side by side changed, or which of them is in use.
    static let openListsDidChange = Notification.Name("WxOpenListsDidChange")
    /// The selected to-do(s) changed.
    static let taskSelectionDidChange = Notification.Name("WxTaskSelectionDidChange")
    static let syncStatusDidChange = Notification.Name("WxSyncStatusDidChange")
}

/// What the middle pane shows.
nonisolated enum Selection: Equatable, Sendable {
    case list(String)
    case smart(Store.SmartList)
    /// Search: what it looks for is the window's (`AppModel.searchQuery`).
    case search
    /// A saved search, by its id.
    case saved(String)
    /// What was deleted (TrashView.swift).
    case trash
    /// A shared folder you're invited to and haven't answered (its folder membership's id):
    /// the window asks Accept or Decline, as for a list.
    case folderInvitation(String)

    /// How it's kept for the next launch (nil: it isn't).
    var saved: String? {
        switch self {
        case .list(let id): LastPlace.list(id).saved
        case .smart(let kind): LastPlace.smart(kind).saved
        case .search, .saved, .trash, .folderInvitation: nil
        }
    }

    init?(saved: String) {
        switch LastPlace(saved: saved) {
        case .list(let id)?: self = .list(id)
        case .smart(let kind)?: self = .smart(kind)
        case .saved?, nil: return nil
        }
    }
}

/// The app's one model: the engine, the store, and what's selected. Edits go
/// through `perform`, which runs them on the engine and asks for a sync soon.
final class AppModel {
    let account: Account
    /// What the account's server says about signing in (nil until Settings ▸ Account asked).
    var signInOptions: SignInOptions?
    let store: Store
    let engine: SyncEngine
    let transport: SocketTransport
    let coordinator: SyncCoordinator
    private var observer: StoreObserver?
    /// What the next post says changed (nil: none is on its way).
    private var changeToPost: StoreChange?
    /// The palette drawn with until the store changes (see `palette`).
    var paletteCache: Palette?
    /// Agents' statuses said to VoiceOver, once per change on each to-do.
    var agentAnnouncements = AgentAnnouncements()
    var systemAppearanceObserver: NSKeyValueObservation?

    private(set) var syncStatus: SyncCoordinator.Status = .syncing

    /// The filter pill chosen above a list or Today (session state, reset when the view changes).
    var itemFilter: ItemFilter = .all {
        didSet { if itemFilter != oldValue { NotificationCenter.default.post(name: .storeDidChange, object: self) } }
    }

    /// The item open in the Trash, to read (session state, gone when you leave).
    var openInTrash: String? {
        didSet {
            guard openInTrash != oldValue else { return }
            // One item is open at a time, whichever list it's in.
            if openInTrash != nil {
                for page in pages where !page.selectedTaskIDs.isEmpty { page.selectedTaskIDs = [] }
                activate()
            }
            NotificationCenter.default.post(name: .storeDidChange, object: self)
            NotificationCenter.default.post(name: .taskSelectionDidChange, object: self)
        }
    }

    /// The deleted lists and folders that show what's in them (session state).
    var unfoldedInTrash: Set<String> = [] {
        didSet { if unfoldedInTrash != oldValue { NotificationCenter.default.post(name: .storeDidChange, object: self) } }
    }

    /// What Search looks for (session state).
    private(set) var searchQuery = ItemQuery()
    /// The open saved search or smart list looks for this instead, and it isn't saved (session state, gone when you leave).
    private(set) var changedQuery: ItemQuery?
    /// The open smart list shows what it looks for, to change it (session state, gone when you leave).
    private(set) var editingSmart = false

    /// What the open search looks for; nil when it isn't one.
    var query: ItemQuery? {
        switch selection {
        case .search?: searchQuery
        case .saved?, .smart? where editingSmart: changedQuery ?? keptQuery ?? ItemQuery()
        default: nil
        }
    }

    /// What the open saved search or smart list looks for, as it's kept.
    var keptQuery: ItemQuery? {
        switch selection {
        case .saved(let id)?: ((try? store.savedSearch(id)) ?? nil)?.query
        case .smart(let kind)?: try? store.query(kind)
        default: nil
        }
    }

    /// Search or a saved search is open.
    var isSearch: Bool { selection == .search || { if case .saved? = selection { true } else { false } }() }

    /// Opens a smart list or a saved search to change what it looks for, seeing what that finds (the pencils in
    /// Settings ▸ Lists, a right-click in the sidebar). `.search` starts a new one.
    func editQuery(of place: Selection) {
        if place == .search { searchQuery = ItemQuery() }
        openOnly(place)
        if case .smart = place { editingSmart = true }
        NotificationCenter.default.post(name: .storeDidChange, object: self)
        NotificationCenter.default.post(name: .typeSearch, object: self)
    }

    /// A smart list's query goes away again, with what wasn't saved.
    func endEditingQuery() {
        changedQuery = nil
        editingSmart = false
        NotificationCenter.default.post(name: .storeDidChange, object: self)
    }

    /// The open search looks for something else now.
    func look(for query: ItemQuery) {
        switch selection {
        case .search?: searchQuery = query
        case .saved?: changedQuery = keptQuery == query ? nil : query
        case .smart(let kind)? where editingSmart:
            let query = query.kept(in: kind)
            changedQuery = keptQuery == query ? nil : query
        default: return
        }
        NotificationCenter.default.post(name: .storeDidChange, object: self)
        // The sidebar is the window's.
        if host != nil { NotificationCenter.default.post(name: .storeDidChange, object: windowModel) }
    }

    /// Opens Search with this in it ("#home", words, "due:today").
    func search(_ text: String) {
        let query = ItemQuery(text)
        if selection == .search { return look(for: query) }
        searchQuery = query
        selection = .search
    }

    /// Saves the open search: a new one in the sidebar, open there and ready to be named, or the changes to a saved one.
    func saveSearch() {
        guard let query else { return }
        if case .smart(let kind)? = selection {
            return perform({ try await $0.setQuery(kind, query) }) { [weak self] in
                guard let self, selection == .smart(kind), self.query == query else { return }
                endEditingQuery()
            }
        }
        guard !query.isEmpty else { return }
        if case .saved(let id)? = selection {
            return perform({ try await $0.updateSavedSearch(id, query: query) }) { [weak self] in
                guard let self, selection == .saved(id), changedQuery == query else { return }
                changedQuery = nil
                NotificationCenter.default.post(name: .storeDidChange, object: self)
            }
        }
        let title = QueryWords(store).title(for: query)
        perform { [weak self] engine in
            let saved = try await engine.addSavedSearch(title, query)
            await MainActor.run {
                guard let self else { return }
                self.searchQuery = ItemQuery()
                _ = self.go(to: .saved(saved.id))
                NotificationCenter.default.post(name: .nameSavedSearch, object: self.windowModel, userInfo: ["id": saved.id])
            }
        }
    }

    /// The open view, where it keeps what it's grouped by; nil in a search.
    var groupedView: GroupedView? {
        switch selection {
        case .list(let id)?: .list(id)
        case .smart(let kind)?: .smart(kind)
        default: nil
        }
    }

    /// Group by, as picked for the open view (saved for you, on every device and in every window);
    /// nil is the view's standard (Grouping.standard).
    var chosenGrouping: Grouping? { groupedView.flatMap { (try? store.chosenGrouping($0)) ?? nil } }

    /// The smart list open, for Grouping's choices (nil in a list).
    var groupingSmart: Store.SmartList? { groupedView?.smart }

    /// What the open view offers to group by (none in a search).
    var groupingChoices: [Grouping] { groupedView == nil ? [] : Grouping.choices(smart: groupingSmart) }

    /// What the open view is grouped by.
    var grouping: Grouping {
        guard groupedView != nil else { return .ungrouped }
        return Grouping.applied(chosenGrouping, smart: groupingSmart, overdue: groupingOverdue)
    }

    /// Today groups by date while something in it is overdue (Grouping.standard).
    var groupingOverdue: Bool { groupingSmart == .today && Grouping.overdue((try? store.smartList(.today)) ?? []) }

    /// The Agents smart list's switcher: my agents' to-dos or everyone's (session state).
    var agentsScope: AgentsList.Scope = .mine {
        didSet { if agentsScope != oldValue { NotificationCenter.default.post(name: .storeDidChange, object: self) } }
    }

    /// Where you've been in this window (session state): back and forward.
    struct Place: Equatable {
        let selection: Selection
        let taskIDs: [String]
        /// The lists open beside it, and which of them all the to-dos are selected in (0: the first).
        var beside: [Selection] = []
        var page = 0
        /// The list whose chat is open over it, counted the same way.
        var chat: Int?
    }
    private(set) var backStack: [Place] = []
    private(set) var forwardStack: [Place] = []
    private var navigating = false
    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    /// Back: the place before this one (its list and selected item).
    func goBack() { travel(back: true) }
    func goForward() { travel(back: false) }

    private func travel(back: Bool) {
        // Places whose list is gone are skipped.
        while let place = back ? backStack.popLast() : forwardStack.popLast() {
            guard exists(place.selection) else { continue }
            if let current = selection.map(here(at:)) {
                if back { forwardStack.append(current) } else { backStack.append(current) }
            }
            navigating = true
            if selection == nil { selection = place.selection }
            arrange(OpenLists(place.selection, beside: place.beside.filter(exists)))
            for page in pages { page.selectedTaskIDs = []; page.chatOpen = false }
            let wanted = ([place.selection] + place.beside).dropFirst(place.page).first
            let page = pages.first { $0.selection == wanted } ?? self
            page.selectedTaskIDs = place.taskIDs.filter { task($0) != nil }
            if let chat = place.chat {
                let wanted = ([place.selection] + place.beside).dropFirst(chat).first
                let page = pages.first { $0.selection == wanted } ?? self
                if page.chatList.flatMap(chatWindow) == nil { page.chatOpen = true }
            }
            navigating = false
            NotificationCenter.default.post(name: .selectionDidChange, object: self)
            return
        }
    }

    /// This window as it is, for the way back, its first list being `first`.
    private func here(at first: Selection) -> Place {
        let page = pages.firstIndex { !$0.selectedTaskIDs.isEmpty } ?? 0
        return Place(selection: first, taskIDs: pages[page].selectedTaskIDs, beside: beside.compactMap(\.selection), page: page, chat: pages.firstIndex(where: \.chatOpen))
    }

    private func remember(_ place: Place) {
        backStack.append(place)
        if backStack.count > 100 { backStack.removeFirst() }
        forwardStack = []
    }

    // MARK: Lists side by side

    /// The lists open beside this window's first (`selection`), left to right, each with a model of its own.
    private(set) var beside: [AppModel] = []
    /// For a list open beside another: the window's model, which holds them all.
    private(set) weak var host: AppModel?
    var windowModel: AppModel { host ?? self }
    /// Every list open in the window.
    var pages: [AppModel] { [windowModel] + windowModel.beside }
    /// The one in use: where a to-do was last selected or something typed. Commands act on it.
    var activePage: AppModel { pages.first { $0 === windowModel.lastActive } ?? windowModel }
    private weak var lastActive: AppModel?
    /// The first list closed and this one, open beside it, is becoming the first (`arrange`).
    private(set) weak var takingOver: AppModel?
    private var arranging = false
    /// Told before the open lists change (the window: what's on screen is where they move from).
    var willArrange: ((OpenLists<Selection>) -> Void)?

    var openLists: OpenLists<Selection>? {
        windowModel.selection.map { OpenLists($0, beside: windowModel.beside.compactMap(\.selection)) }
    }

    /// The list open here goes: beside others its page closes; alone, the Inbox opens.
    func leaveOpenList() {
        if pages.count > 1, let selection { return closePage(selection) }
        if let inbox = (try? store.lists())?.first(where: \.isInbox) { selection = .list(inbox.id) }
    }

    func exists(_ selection: Selection) -> Bool {
        switch selection {
        case .list(let id): list(id) != nil
        case .saved(let id): ((try? store.savedSearch(id)) ?? nil) != nil
        default: true
        }
    }

    /// Opens a list on its own, as a click in the sidebar does. One that's open already stays as it is.
    func openOnly(_ selection: Selection) { change(selection) { $0.only(selection) } }

    /// A folder's lists, side by side (an Option click on it).
    func openAll(_ selections: [Selection]) {
        guard let first = selections.first else { return }
        guard var lists = openLists else {
            windowModel.selection = first
            return windowModel.arrange(OpenLists(first, beside: Array(selections.dropFirst())), usingFirst: true)
        }
        lists.all(selections)
        windowModel.arrange(lists, usingFirst: true)
    }

    /// Opens a list beside the others, or closes it (a Shift or Command click).
    func toggleBeside(_ selection: Selection) { change(selection) { $0.toggle(selection) } }

    /// Opens a list beside the others, or goes to it when it's open, with an item of it open (Option-Return in the command bar).
    func openBeside(_ selection: Selection, item: String? = nil) {
        change(selection) { $0.beside(selection) }
        guard let page = windowModel.pages.first(where: { $0.selection == selection }) else { return }
        page.activate()
        guard let item else { return }
        if case .list(let list) = selection { page.open(item, in: list) } else { page.selectedTaskIDs = [item] }
    }

    func closePage(_ selection: Selection) { change(selection) { $0.close(selection) } }

    /// Esc with nothing selected. False when there's only one.
    func closeLastPage() -> Bool {
        guard var lists = openLists, lists.open.count > 1 else { return false }
        lists.closeLast()
        windowModel.arrange(lists)
        return true
    }

    /// Goes to a list from a page: to it if it's open, else in that page's place.
    func go(to selection: Selection) -> AppModel {
        if let open = pages.first(where: { $0.selection == selection }) { return open }
        guard let host, var open = openLists?.open, let at = open.firstIndex(where: { $0 == self.selection }) else {
            if !beside.isEmpty { arrange(OpenLists(selection, beside: beside.compactMap(\.selection))) } else { self.selection = selection }
            return self
        }
        open[at] = selection
        host.arrange(OpenLists(open[0], beside: Array(open.dropFirst())))
        return pages.first { $0.selection == selection } ?? host
    }

    private func change(_ selection: Selection, _ how: (inout OpenLists<Selection>) -> Void) {
        let window = windowModel
        guard var lists = openLists else { return window.selection = selection }
        how(&lists)
        window.arrange(lists)
    }

    /// Shows these lists. Those that stay open keep their model, and so what's selected, filtered and scrolled.
    /// The one in use then is what was just added, on the right, or the first.
    func arrange(_ lists: OpenLists<Selection>, remembered: Bool = true, usingFirst: Bool = false) {
        guard let selection, let now = openLists, now != lists else { return }
        // One list for another: as ever.
        if beside.isEmpty, lists.beside.isEmpty { return self.selection = lists.first }
        willArrange?(lists)
        if remembered, !navigating { remember(here(at: selection)) }
        let had = beside
        beside = lists.beside.map { place in had.first { $0.selection == place } ?? AppModel(beside: self, showing: place) }
        let added = beside.last { page in !had.contains { $0 === page } }
        if lists.first != selection {
            let next = had.first { $0.selection == lists.first }
            takingOver = next
            arranging = true
            self.selection = lists.first
            if let next {
                let ids = next.selectedTaskIDs, chat = next.chatOpen, wasActive = lastActive === next
                itemFilter = next.itemFilter
                agentsScope = next.agentsScope
                searchQuery = next.searchQuery
                changedQuery = next.changedQuery
                editingSmart = next.editingSmart
                pendingCompletions = next.pendingCompletions
                next.selectedTaskIDs = []
                next.chatOpen = false
                selectedTaskIDs = ids
                if chat { chatOpen = true }
                if wasActive { lastActive = self }
            }
            arranging = false
            takingOver = nil
        }
        for page in had where !beside.contains(where: { $0 === page }) { page.leave() }
        if usingFirst { lastActive = self } else if let added { lastActive = added }
        openListsChanged()
    }

    private func openListsChanged() {
        keepBeside()
        NotificationCenter.default.post(name: .openListsDidChange, object: self)
    }

    /// What's open beside it next time (`selection` keeps the first).
    private func keepBeside() {
        guard selection?.saved != nil else { return }
        UserDefaults.standard.set(beside.compactMap { $0.selection?.saved }, forKey: "lastBeside")
    }

    /// A to-do was selected in this page, or something is being typed in it.
    func activate() {
        let window = windowModel
        guard window.activePage !== self else { return }
        window.lastActive = self
        NotificationCenter.default.post(name: .openListsDidChange, object: window)
    }

    /// As the window opens again: the lists that were open and are still there, the first the one in use.
    func openAgain(_ saved: [String]) {
        let open = saved.compactMap(Selection.init(saved:)).filter(exists)
        guard let first = open.first else { return }
        selection = first
        arrange(OpenLists(first, beside: Array(open.dropFirst())), remembered: false, usingFirst: true)
    }

    /// Closes the open lists that are gone. True when the window still has one.
    private func closeGonePages() -> Bool {
        guard var lists = openLists, lists.open.contains(where: exists) else { return false }
        lists.keep(exists)
        arrange(lists, remembered: false)
        return true
    }

    /// A list open beside this window's: the same account and store, with its own selection and presence.
    private convenience init(beside host: AppModel, showing place: Selection) {
        self.init(windowOf: host.primary ?? host, beside: host)
        searchQuery = host.searchQuery
        selection = place
    }

    /// It closed: nobody sees you in it any more.
    private func leave() {
        let presence = presence
        Task {
            await presence?.open(listID: nil, taskID: nil)
            await stop()
        }
    }

    /// A new account, just signed up: the first selection is where its to-dos are (the Welcome
    /// list; StartingPlace, as the web does), once its lists arrive. Session state: picking
    /// anything yourself ends it, and so does the first place it settles on.
    var startsNewAccount = false
    /// The selection is being set by repairSelection (not by the person).
    private var repairing = false

    var selection: Selection? {
        didSet {
            guard selection != oldValue else { return }
            changedQuery = nil
            editingSmart = false
            openInTrash = nil
            revealed = nil
            // A list open beside the window's: the window remembers where you've been.
            if host != nil {
                if case .list(let id)? = selection { CommandBarPanel.opened(list: id) }
                return tellPresence()
            }
            if !repairing { startsNewAccount = false }
            if !arranging, !navigating, let old = oldValue { remember(here(at: old)) }
            // Going somewhere shows that alone.
            let closed = arranging ? [] : beside
            if !closed.isEmpty {
                willArrange?(OpenLists(selection ?? oldValue!))
                beside = []
            }
            // Reopen where you were next time.
            switch selection {
            case .list(let id)?:
                UserDefaults.standard.set("list:" + id, forKey: "lastSelection")
                if takingOver == nil { CommandBarPanel.opened(list: id) }
            case .smart(let kind)?: UserDefaults.standard.set("smart:" + kind.rawValue, forKey: "lastSelection")
            default: break
            }
            keepBeside()
            selectedTaskIDs = []
            chatOpen = false
            itemFilter = .all
            tellPresence()
            NotificationCenter.default.post(name: .selectionDidChange, object: self)
            closed.forEach { $0.leave() }
            if !closed.isEmpty { openListsChanged() }
        }
    }

    /// The item gone to from somewhere else (`open(_:in:)`): its row shows even where Completed or
    /// its group is folded, until another list is opened or that's folded again. Session state.
    var revealed: String?

    /// Opens an item from outside its list: the activity, the command bar, a link, a notification.
    /// Its row has to show: an item that isn't on screen isn't selected, and has no detail.
    func open(_ item: String, in list: String) {
        selection = .list(list)
        revealed = item
        // The pill hides it.
        let shown = visibleTasks()
        if itemFilter != .all, !(shown.open + shown.completed).contains(where: { $0.id == item }) { itemFilter = .all }
        closeChats()
        selectedTaskIDs = [item]
    }

    var selectedTaskIDs: [String] = [] {
        didSet {
            guard selectedTaskIDs != oldValue else { return }
            // To-dos are selected in one list at a time.
            if !selectedTaskIDs.isEmpty {
                for page in pages {
                    if page !== self, !page.selectedTaskIDs.isEmpty { page.selectedTaskIDs = [] }
                    page.openInTrash = nil
                }
                activate()
            }
            NotificationCenter.default.post(name: .taskSelectionDidChange, object: self)
            tellPresence()
        }
    }

    // MARK: The list's chat

    /// The open list's chat is open, over the list (session state): one at a time in a window. What's selected stays.
    var chatOpen = false {
        didSet {
            guard chatOpen != oldValue else { return }
            if chatOpen {
                for page in pages where page !== self { page.chatOpen = false }
                activate()
            }
            NotificationCenter.default.post(name: .taskSelectionDidChange, object: self)
        }
    }

    /// How tall you dragged the floating chat; nil: as tall as its messages. One height for every list and window, kept on
    /// this Mac. (An app with a data folder of its own, as in the checks, forgets it.)
    var chatHeight: Double? {
        get {
            if keeps, !Self.knowsChatHeight {
                Self.knowsChatHeight = true
                Self.keptChatHeight = UserDefaults.standard.object(forKey: Self.chatHeightKey) as? Double
            }
            return Self.keptChatHeight
        }
        set {
            guard newValue != chatHeight else { return }
            Self.keptChatHeight = newValue
            if keeps { UserDefaults.standard.set(newValue, forKey: Self.chatHeightKey) }
            NotificationCenter.default.post(name: Self.chatHeightDidChange, object: nil)
        }
    }
    static let chatHeightDidChange = Notification.Name("WxChatHeightDidChange"), chatHeightKey = "chatHeight"
    private static var keptChatHeight: Double?, knowsChatHeight = false
    private let keeps = Account.customDirectory == nil

    /// Whichever of the window's lists has its chat open: closed.
    func closeChats() { for page in pages where page.chatOpen { page.chatOpen = false } }

    /// Opens a list with its chat, from a notification.
    func open(chat listID: String) {
        if selection != .list(listID) { selection = .list(listID) }
        openItsChat()
    }

    /// Opens the list's chat: over the list, or the window it has of its own comes forward.
    func openItsChat() {
        if let window = chatList.flatMap(chatWindow) { window.comeForward() } else { chatOpen = true }
    }

    // MARK: Chats in windows of their own

    private final class ChatWindow { weak var controller: ChatWindowController?; init(_ controller: ChatWindowController) { self.controller = controller } }
    /// By list. The first window's model has them, for every window.
    private var chatWindows: [String: ChatWindow] = [:]

    func chatWindow(_ listID: String) -> ChatWindowController? { (primary ?? self).chatWindows[listID]?.controller }
    var openChatWindows: [ChatWindowController] { (primary ?? self).chatWindows.values.compactMap(\.controller) }
    /// One per list; nil: it's closed.
    func setChatWindow(_ controller: ChatWindowController?, for listID: String) {
        (primary ?? self).chatWindows[listID] = controller.map(ChatWindow.init)
        NotificationCenter.default.post(name: Self.chatWindowsDidChange, object: nil)
    }
    /// One opened or closed, or can be seen now, or not any more: what's new shows beside its list's name, or doesn't.
    static let chatWindowsDidChange = Notification.Name("WxChatWindowsDidChange")

    /// Where you left the last one, kept on this Mac as the height is.
    var chatWindowFrame: NSRect? {
        get {
            if keeps, Self.keptChatWindowFrame == nil { Self.keptChatWindowFrame = UserDefaults.standard.string(forKey: Self.chatWindowKey).map(NSRectFromString) }
            return Self.keptChatWindowFrame
        }
        set {
            Self.keptChatWindowFrame = newValue
            if keeps { UserDefaults.standard.set(newValue.map(NSStringFromRect), forKey: Self.chatWindowKey) }
        }
    }
    static let chatWindowKey = "chatWindowFrame"
    private static var keptChatWindowFrame: NSRect?

    /// The other people on a list, here and active first (a green ring), then here but idle (yellow), then the rest.
    func chatFaces(_ listID: String) -> [FloatingChatView.Shown.Face] {
        // (Who's here is known of the list that's open.)
        let open = selection == .list(listID) && (primary == nil || host != nil || primary?.selection == .list(listID))
        let here = open ? Dictionary(present.map { ($0.userID, $0.idle) }, uniquingKeysWith: { a, b in a && b }) : [:]
        func rank(_ id: String) -> Int { here[id].map { $0 ? 1 : 0 } ?? 2 }
        return ((try? store.people(inList: listID)) ?? []).filter { $0 != me }.sorted { (rank($0), $0) < (rank($1), $1) }
            .map { .init(userID: $0, idle: here[$0], name: member($0).plain) }
    }

    /// The list whose chat could open here; nil for one without (the Inbox, a server without chats).
    var chatList: String? {
        guard case .list(let id)? = selection, (try? store.hasChat(list: id)) == true else { return nil }
        return id
    }

    /// The open chat's list.
    var openChat: String? { chatOpen ? chatList : nil }

    /// The details are open: one to-do's, or an item's in the Trash.
    var showsDetail: Bool { selectedTaskIDs.count == 1 || openInTrash != nil }

    /// What's in each list's message box, a new message or one being changed: kept while the app runs, for every window.
    private var chatWritings: [String: ChatWriting] = [:]

    func chatWriting(_ listID: String) -> ChatWriting { (primary ?? self).chatWritings[listID] ?? ChatWriting() }
    private func changeChatWriting(_ listID: String, _ change: (inout ChatWriting) -> Void) {
        var writing = chatWriting(listID)
        change(&writing)
        (primary ?? self).chatWritings[listID] = writing.isEmpty ? nil : writing
    }

    /// The box's words.
    func chatDraft(_ listID: String) -> String { chatWriting(listID).text.markdown }
    func setChatDraft(_ text: String, _ listID: String) { changeChatWriting(listID) { $0.text = LinkedText(markdown: text) } }

    /// Changes a message of yours in the box.
    func editMessage(_ message: ChatPane.Message, in listID: String) {
        changeChatWriting(listID) { $0.start(message) }
        chatWritingChanged()
    }

    /// The box is back to the new message.
    func stopEditingMessage(in listID: String) {
        changeChatWriting(listID) { $0.stop() }
        chatWritingChanged()
    }

    /// Saves the changed message. If that fails, the box keeps the words, and the reason is shown.
    func saveMessage(_ id: String, _ text: String, in listID: String) {
        var saved = false
        perform({ engine in try await engine.editMessage(id, text: text); await MainActor.run { saved = true } }, then: { [weak self] in
            guard saved, let self else { return }
            changeChatWriting(listID) { $0.saved(id, text) }
            chatWritingChanged()
        })
    }

    /// Every window draws from the first one's.
    private func chatWritingChanged() {
        (primary ?? self).storeChanged()
        if primary != nil { storeChanged() }
    }

    /// A message that's gone, or a list you may only view now: changing it ends.
    private func followChatWritings() {
        for id in (primary ?? self).chatWritings.keys { changeChatWriting(id) { $0.follow(store) } }
    }

    /// Sends a message. One that can't be sent goes back in the field, and the reason is shown.
    func sendMessage(_ text: String, to listID: String) {
        var sent = false
        perform({ engine in _ = try await engine.addMessage(toList: listID, text: text); await MainActor.run { sent = true } },
                then: { [weak self] in if !sent { self?.putBack(text, in: listID) } })
    }

    func putBack(_ text: String, in listID: String) {
        changeChatWriting(listID) { $0.draft = LinkedText(markdown: ListChat.putBack(text, in: $0.draft.markdown)) }
        chatWritingChanged()
        // Sent from the list: its words are in the chat's box now, so that opens.
        if chatList == listID { openItsChat() }
    }

    /// A changed message the server refused: its words go back in the box too.
    func putBack(_ unsaved: MessageRecord) {
        changeChatWriting(unsaved.listID) { $0.putBack(unsaved, in: store) }
        chatWritingChanged()
    }

    /// Opens a to-do a message links to; Back goes to the chat again. False when it isn't here.
    func openFromChat(_ taskID: String) -> Bool {
        guard let task = task(taskID) else { return false }
        let place = Selection.list(task.listID), window = windowModel
        guard selection != place else {
            if let first = window.selection { window.remember(window.here(at: first)) }
            closeChats()
            selectedTaskIDs = [taskID]
            NotificationCenter.default.post(name: .selectionDidChange, object: window)
            return true
        }
        go(to: place).selectedTaskIDs = [taskID]
        return true
    }

    /// Presence (ephemeral): who else has the open list open, and which item.
    var presence: ListPresence!
    var present: [ListPresence.Person] = [] {
        didSet {
            guard present != oldValue else { return }
            let listID: String? = { if case .list(let id) = selection { id } else { nil } }()
            here = here.updated(people: present.map { ($0.userID, $0.open) }, listID: listID, at: PresenceCapsuleView.now)
            NotificationCenter.default.post(name: .storeDidChange, object: self)
        }
    }

    /// Who has each to-do open, and since when (PresenceTimeline): the rows' capsules are drawn
    /// from it and the time. What has finished leaving is let go of when it has.
    private(set) var here = PresenceTimeline() {
        didSet { if here != oldValue { schedulePrune() } }
    }
    private var pruneTimer: Timer?

    private func schedulePrune() {
        pruneTimer?.invalidate()
        guard let at = here.nextPrune else { return }
        pruneTimer = Timer.scheduledTimer(withTimeInterval: max(at - PresenceCapsuleView.now, 0) + 0.005, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.here = self.here.pruned(at: PresenceCapsuleView.now)
                NotificationCenter.default.post(name: .storeDidChange, object: self)
            }
        }
    }

    /// Tells the list's other copies what this one has open.
    func tellPresence() {
        let listID: String? = { if case .list(let id) = selection { id } else { nil } }()
        here = here.opened(listID: listID, at: PresenceCapsuleView.now)
        let taskID = selectedTaskIDs.count == 1 ? selectedTaskIDs[0] : nil
        let presence = presence
        Task { await presence?.open(listID: listID, taskID: taskID) }
    }

    init(account: Account) throws {
        self.account = account
        store = try Store(path: Account.storePath)
        transport = SocketTransport(baseURL: URL(string: account.server)!, token: account.token, userID: account.userID)
        engine = try SyncEngine(store: store, transport: transport, userID: account.userID)
        coordinator = SyncCoordinator(engine: engine, transport: transport)
        // A change the server refused is put back as the server has it: say why (a theme an older
        // server doesn't know, say), instead of it just jumping back.
        let engineForRefusals = engine, toastFor = WeakModel(self)
        Task {
            await engineForRefusals.setRefusalHandler { refusal in
                DispatchQueue.main.async {
                    guard let model = toastFor.model else { return }
                    model.say(refusal.toast)
                    if let unsent = refusal.unsent { model.putBack(unsent.text, in: unsent.listID) }
                    if let unsaved = refusal.unsaved { model.putBack(unsaved) }
                }
            }
        }
        #if DEBUG
        // WX_SYNC_LOG=1 logs every push, reply and live update (for debugging sync).
        if Checks.env["WX_SYNC_LOG"] != nil {
            let engine = engine
            Task { await engine.setLogger { NSLog("sync %@", $0) } }
        }
        #endif
        observer = store.observeChanges { [weak self] change in
            DispatchQueue.main.async { self?.storeChanged(change) }
        }
        presence = ListPresence(transport: transport, me: account.userID) { [weak self] people in
            DispatchQueue.main.async { self?.present = people }
        }
        watchIdle()
        watchSystemAppearance()
        startClock()
    }

    /// Presence: this Mac is idle when the app isn't in front or nobody has
    /// touched the keyboard or mouse for five minutes (others see a yellow ring).
    private var idleTimer: Timer?
    func watchIdle() {
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observe(name, of: nil) { $0.checkIdle() }
        }
        idleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIdle() }
        }
        checkIdle()
    }

    func checkIdle() {
        guard let presence else { return }
        let untouched = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let idle = !NSApp.isActive || untouched > 5 * 60
        Task { await presence.setIdle(idle) }
    }

    /// Another window's model: the same account, store, engine and sync (and the
    /// same presence), with its own selection, filter and completions in progress.
    /// `host`: a list open beside that window's, with a presence of its own.
    init(windowOf primary: AppModel, beside host: AppModel? = nil) {
        account = primary.account
        store = primary.store
        transport = primary.transport
        engine = primary.engine
        coordinator = primary.coordinator
        self.primary = primary
        self.host = host
        observer = store.observeChanges { [weak self] change in
            DispatchQueue.main.async { self?.storeChanged(change) }
        }
        if host != nil {
            presence = ListPresence(transport: transport, me: account.userID) { [weak self] people in
                DispatchQueue.main.async { self?.present = people }
            }
            watchIdle()
        } else {
            presence = primary.presence
            present = primary.present
            observe(.storeDidChange, of: primary) { $0.present = $0.primary?.present ?? $0.present }
        }
        // Only the first window's model hears the coordinator: a window's own follows it.
        watchSystemAppearance()
        syncStatus = primary.syncStatus
        observe(.syncStatusDidChange, of: primary) { model in
            guard let primary = model.primary else { return }
            model.syncStatus = primary.syncStatus
            NotificationCenter.default.post(name: .syncStatusDidChange, object: model)
        }
        startClock()
    }

    /// For a window's own model: the first window's (nil for the first itself).
    private(set) weak var primary: AppModel?

    /// Time is state too: due labels ("Today"), smart lists (Today, Week) and
    /// relative times ("5 minutes ago") depend on it. A new minute or a new
    /// day is posted like any other change, and views redraw what differs.
    private func startClock() {
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            observe(name, of: nil) { $0.storeChanged() }
        }
        let now = Date()
        let nextMinute = (now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + 60
        let timer = Timer(fire: Date(timeIntervalSinceReferenceDate: nextMinute + 0.5), interval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.storeChanged() }
        }
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    private var clock: Timer?

    /// What it listens to, until it stops: lists open and close beside each other all day.
    private var observations: [NSObjectProtocol] = []

    private func observe(_ name: Notification.Name, of object: AppModel?, _ then: @escaping @MainActor (AppModel) -> Void) {
        observations.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { then(self) } }
        })
    }

    func start() {
        Task {
            await coordinator.onStatus { [weak self] status in
                DispatchQueue.main.async {
                    self?.syncStatus = status
                    if case .idle = status { self?.adoptTimeZone() }
                    NotificationCenter.default.post(name: .syncStatusDidChange, object: self)
                }
            }
            let model = WeakModel(self)
            await coordinator.onRestoredServer { restored in
                RestoredServerQuestion.askSoon(model, restored: restored)
            }
            await coordinator.start()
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

    func stop() async {
        stopListening()
        // Sync belongs to the first window's model.
        if primary == nil { await coordinator.stop() }
    }

    private var stopped = false

    /// Nothing that happens redraws it any more, nor the lists beside it.
    func stopListening() {
        stopped = true
        clock?.invalidate()
        idleTimer?.invalidate()
        pruneTimer?.invalidate()
        observations.forEach(NotificationCenter.default.removeObserver)
        observations = []
        observer?.cancel()
        systemAppearanceObserver = nil
        for page in beside { page.stopListening() }
    }

    /// Coalesces bursts of commits (a walk writes many) into one reload per run loop turn.
    func storeChanged(_ change: StoreChange = .everything) {
        let queued = changeToPost != nil
        changeToPost = max(changeToPost ?? change, change)
        guard !queued else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !stopped, let change = changeToPost else { return }
            changeToPost = nil
            // Search looks in pages' text, so its results can change with it.
            if change < .everything, !(isSearch && change == .pages) {
                NotificationCenter.default.post(name: .pagesDidChange, object: self)
                return
            }
            applyAppAppearance()
            paletteCache = nil
            AppIcon.draw(palette)
            repairSelection()
            if chatOpen, openChat == nil { chatOpen = false }
            followChatWritings()
            Latency.start("redraw")
            NotificationCenter.default.post(name: .storeDidChange, object: self)
            Latency.end("redraw")
        }
    }

    /// The selection is UI state, but it must name something that exists: a
    /// list that was deleted, left or taken away falls back to the Inbox, the
    /// same as a fresh launch with that list remembered. No selection at all
    /// (the window opened before the Inbox was in the store, as on a first
    /// sync) becomes the Inbox as soon as it arrives.
    func repairSelection() {
        // With several lists open, one that's gone closes, and the others stay.
        if host != nil || !beside.isEmpty, windowModel.closeGonePages() { return }
        if host != nil { return }
        let places = startsNewAccount ? StartingPlace.lists(in: store) : []
        if let id = StartingPlace.forNewAccount(places) {
            if selection != .list(id) {
                repairing = true
                selection = .list(id)
                repairing = false
            }
            // Nothing to do anywhere so far (the first sync is still coming): keep looking.
            if StartingPlace.isFinal(places) { startsNewAccount = false }
            return
        }
        let missing: Bool = switch selection {
        case nil: true
        case let place?: !exists(place)
        }
        guard missing else { return }
        let inbox = (try? store.lists())?.first(where: \.isInbox).map { Selection.list($0.id) }
        if inbox != selection { selection = inbox }
    }

    /// Runs an edit on the engine, then nudges a sync. Errors are shown on the
    /// main window. `then` runs afterwards on the main actor, worked or not.
    /// Edits being written (perform). Not Deferred: the checks' steps don't wait for them, only their `wait` does.
    private(set) var writing = 0

    /// What's being typed is written now (every field ends editing; open pages save), and
    /// then this waits for what the app has put off for a moment (Deferred: page saves, a
    /// tick in its short pause) and for edits being written. At most 3 seconds. Quitting and opening a
    /// sign-in link use it before the last sync, so nothing typed or ticked just before is lost.
    func finishEditing() async {
        for window in NSApp.windows { window.makeFirstResponder(nil) }
        NotificationCenter.default.post(name: .finishEditing, object: nil)
        for _ in 0..<60 { guard Deferred.count > 0 || writing > 0 else { break }; try? await Task.sleep(for: .milliseconds(50)) }
    }

    func perform(_ edit: @escaping @Sendable (SyncEngine) async throws -> Void, then: (() -> Void)? = nil) {
        let engine = engine, coordinator = coordinator
        // Counted until it's written: quitting waits for it (finishEditing).
        let window = windowModel
        window.writing += 1
        Task {
            defer {
                window.writing -= 1
                if window.writing == 0 { NotificationCenter.default.post(name: .deferredDidFinish, object: nil) }
            }
            do {
                try await edit(engine)
                await coordinator.nudge()
            } catch {
                DiagnosticLog.shared.record("edit", error: error)
                present(error)
                // Nothing changed in the store, but a control may show what was
                // clicked (a popup, a checkbox): redraw everything from state.
                storeChanged()
            }
            then?()
        }
    }

    private(set) var actionStarts = ActionMotion.Starts()

    func feedback(_ actions: [ActionMotion.Action]) {
        guard let first = actions.first else { return }
        switch first {
        case .check: NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        case .star: NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        if !Motion.reduced { actionStarts.begin(actions) }
    }

    private(set) var singleStarID: String?
    private var awaitingStarDraw: Date?

    /// The haptic happens on click. Start the visual clock only when the store
    /// supplies the starred value, once across the row and detail controls.
    func starStart(_ id: String) -> Date? {
        if singleStarID == id, let requested = awaitingStarDraw {
            awaitingStarDraw = nil
            // A later sync or navigation shouldn't replay a stale click.
            if !Motion.reduced && Date().timeIntervalSince(requested) < 1 {
                actionStarts.begin(.star(id))
            }
        }
        return actionStarts.start(.star(id))
    }

    /// Stars or unstars, and with `undo` (the window's) Edit ▸ Undo takes it back, with Redo:
    /// the row's star, the detail's and the menus all the same.
    func changeStars(_ ids: [String], to value: Bool, undo: UndoManager?) {
        changeStars(ids, to: value)
        guard let undo else { return }
        undo.registerUndo(withTarget: self) { $0.changeStars(ids, to: !value, undo: undo) }
        undo.setActionName(value ? String(localized: "Star") : String(localized: "Unstar"))
    }

    func changeStars(_ ids: [String], to value: Bool) {
        let changed = value ? ids.filter { task($0)?.starred == false } : []
        singleStarID = ids.count == 1 ? changed.first : nil
        awaitingStarDraw = singleStarID != nil && !Motion.reduced ? Date() : nil
        feedback(changed.map(ActionMotion.Action.star))
        perform { engine in for id in ids { try await engine.updateTask(id) { $0.starred = value } } }
    }

    /// Moves to-dos to a place in a list, in one write; with `undo`, Edit ▸ Undo puts them back where they were.
    func move(_ ids: [String], toList listID: String, _ placement: SyncEngine.Placement, privately: Bool, undo: UndoManager?) {
        let before = ids.compactMap(task).map { (id: $0.id, listID: $0.listID, position: $0.position) }
        undo?.registerUndo(withTarget: self) { model in
            undo?.registerUndo(withTarget: model) { $0.move(ids, toList: listID, placement, privately: privately, undo: undo) }
            model.perform { try await $0.putBack(before) }
        }
        undo?.setActionName(String(localized: "Move"))
        perform { try await $0.moveTasks(ids, toList: listID, placement, privately: privately) }
    }

    /// To-dos ticked and about to be written. With the stored to-dos, the only
    /// input to how a row looks (`TaskRowState`); cells keep no state of their own.
    var pendingCompletions = PendingCompletions() {
        didSet { if pendingCompletions != oldValue { NotificationCenter.default.post(name: .pendingCompletionsDidChange, object: self) } }
    }

    /// Ticks these to-dos now and writes them after `pause`, unless a tick is
    /// cancelled (or re-ticked) first. The row checkbox, ⌘D and the menu use this.
    func beginCompleting(_ ids: [String], pause: TimeInterval) {
        // Only to-dos complete (a selection may include pages, links and files).
        let ids = ids.filter { task($0)?.kind ?? .todo == .todo }
        guard !ids.isEmpty else { return }
        feedback(ids.map(ActionMotion.Action.check))
        var tokens: [String: Int] = [:]
        for id in ids { tokens[id] = pendingCompletions.begin(id) }
        // Held until it's written: the list may close beside another in the meantime.
        Deferred.after(pause, DispatchWorkItem { [self] in
            let current = ids.filter { id in tokens[id].map { self.pendingCompletions.isCurrent(id, token: $0) } ?? false }
            guard !current.isEmpty else { return }
            perform({ engine in for id in current { try await engine.completeTask(id, true) } },
                    then: { [weak self] in current.forEach { self?.pendingCompletions.end($0) } })
        })
    }

    /// Reopens these to-dos now (and drops any tick not yet written).
    func reopen(_ ids: [String]) {
        ids.forEach { pendingCompletions.end($0) }
        perform { engine in for id in ids { try await engine.completeTask(id, false) } }
    }

    /// A tap on one to-do's checkbox: tick, untick a tick not written yet, or reopen. With
    /// `undo` (the window's), Edit ▸ Undo takes back a tick or a reopen, as for ⌘D.
    @discardableResult
    func tapComplete(_ task: TaskRecord, pause: TimeInterval, undo: UndoManager? = nil) -> CompletionTap {
        let tap = CompletionTap(task: task, pending: pendingCompletions)
        switch tap {
        case .complete:
            beginCompleting([task.id], pause: pause)
            registerCompletionUndo([task.id], done: true, with: undo)
        case .cancel: pendingCompletions.end(task.id)
        case .reopen:
            reopen([task.id])
            registerCompletionUndo([task.id], done: false, with: undo)
        case .notATodo: break
        }
        return tap
    }

    /// Undo for completing (`done`) or reopening these to-dos, and its redo, however it was
    /// done: the checkbox, ⌘D, a menu. Undone, a tick still in its pause is simply dropped.
    func registerCompletionUndo(_ ids: [String], done: Bool, with undo: UndoManager?) {
        guard let undo else { return }
        undo.registerUndo(withTarget: self) { model in
            if done { model.reopen(ids) } else { model.beginCompleting(ids, pause: 0) }
            model.registerCompletionUndo(ids, done: !done, with: undo)
        }
        undo.setActionName(done ? String(localized: "Complete") : String(localized: "Uncomplete"))
    }

    func present(_ error: Error) {
        // (A unit test opens no windows, and nobody would close this one.)
        if Checks.hostingUnitTests { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "That didn't work")
        alert.informativeText = describe(error)
        if let window = NSApp.mainWindow { alert.beginSheetModal(for: window) } else { Dialog.show { alert.runModal() } }
    }

    /// WxCore's one rule for what people are told (the iPhone uses it too).
    func describe(_ error: Error) -> String { UserFacingError.words(for: error) }

    // MARK: Reads used by several views

    var me: String { account.userID }

    /// Tells VoiceOver when an agent's status on a to-do changes (rows call this as they're drawn).
    func announceAgentStatus(task: String, face: AgentFace?) {
        guard let words = agentAnnouncements.update(task: task, face: face) else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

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

    var title: String {
        switch selection {
        case .list(let id): list(id).map { $0.isInbox ? "Inbox" : $0.title } ?? ""
        case .smart(let kind): kind.title
        case .search: String(localized: "Search")
        case .trash: String(localized: "Trash")
        case .saved(let id): ((try? store.savedSearch(id)) ?? nil)?.title ?? ""
        case .folderInvitation(let id):
            ((try? store.myFolderMemberships()) ?? []).first { $0.id == id }
                .flatMap { ((try? store.fetch(SharedFolderRecord.self, id: $0.sharedFolderID)) ?? nil)?.title } ?? String(localized: "A shared folder")
        case nil: ""
        }
    }

    /// The list a new to-do goes into: the selected list, or the Inbox from a smart list.
    var listForNewTasks: String? {
        if case .list(let id) = selection { return id }
        return (try? store.lists())?.first(where: \.isInbox)?.id
    }

    /// The to-dos the middle pane shows, open and completed.
    /// The selected list (every list holds pages, links and files beside to-dos).
    var currentMixedList: ListRecord? {
        if case .list(let id) = selection, let list = list(id) { list } else { nil }
    }

    /// The open view has filter pills (WxCore `ItemFilter.filters`): a list, or a smart list but Agents.
    var hasFilterPills: Bool {
        switch selection {
        case .list?: currentMixedList != nil
        case .smart(let kind)?: ItemFilter.filters(smart: kind)
        default: false
        }
    }

    /// The items the filter pills count: a list's, or a smart list's; nil where there are no pills.
    func filterItems() -> [TaskRecord]? {
        guard hasFilterPills else { return nil }
        switch selection {
        case .list(let id)?: return (try? store.tasks(inList: id)) ?? []
        case .smart(let kind)?: return (try? store.smartList(kind, query: changedQuery)) ?? []
        default: return nil
        }
    }

    func visibleTasks() -> (open: [TaskRecord], completed: [TaskRecord]) {
        let all: [TaskRecord]
        switch selection {
        case .list(let id): all = (try? store.sortedTasks(inList: id)) ?? []
        case .smart(.agents): all = (try? store.agentsList(editingSmart ? .mine : agentsScope, query: changedQuery)) ?? []
        case .smart(let kind): all = (try? store.smartList(kind, query: changedQuery)) ?? []
        case .search, .saved: all = query.flatMap { try? store.items($0) } ?? []
        case .trash, .folderInvitation, nil: all = []
        }
        // The filter pill (session state) where there are pills; All elsewhere.
        let filter = hasFilterPills ? ItemFilter.applied(itemFilter, for: all, smart: groupingSmart, store: store) : .all
        let filtered = filter == .all ? all : all.filter { filter.matches($0, store: store) }
        return (filtered.filter { !$0.completed }, Store.newestCompletedFirst(filtered.filter(\.completed)))
    }
}

/// The model, weakly, for a handler the engine calls from elsewhere.
final class WeakModel: @unchecked Sendable {
    weak var model: AppModel?
    init(_ model: AppModel) { self.model = model }
}

extension MemberName {
    /// The name in `color`, then (an agent's) whose it is in `ownerColor`, one space apart:
    /// "Claude for Wx" Ann. `ownerFont` defaults to the regular weight of `font`'s size.
    func attributed(font: NSFont, color: NSColor, ownerColor: NSColor, ownerFont: NSFont? = nil) -> NSAttributedString {
        let text = NSMutableAttributedString(string: name, attributes: [.font: font, .foregroundColor: color])
        if let owner {
            text.append(NSAttributedString(string: " " + owner, attributes: [
                .font: ownerFont ?? NSFontManager.shared.convert(font, toNotHaveTrait: .boldFontMask), .foregroundColor: ownerColor,
            ]))
        }
        return text
    }
}
