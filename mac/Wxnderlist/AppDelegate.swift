import AppKit
import UserNotifications
import WidgetKit
import WxCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    var services: ServicesProvider?
    var spotlightObserver: NSObjectProtocol?
    var indexQueued = false

    /// Spotlight follows the store, a second after changes settle.
    func indexSoon() {
        guard !indexQueued else { return }
        indexQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            indexQueued = false
            if let store = model?.store, let account = model?.account {
                SpotlightIndex.shared.update(store)
                // Off the main thread: on a big account it takes longer than a frame.
                Task.detached(priority: .utility) {
                    if ExtensionFiles.publish(store, userID: account.userID, auth: .init(server: account.server, token: account.token)) {
                        WidgetCenter.shared.reloadAllTimelines()
                    }
                }
            }
        }
    }

    /// wxnderlist://join/<token>: join with an invite link. wx://task/<id> (Copy Link; or
    /// wxnderlist://task/<id>): show that to-do. wxnderlist://sign-in?…: sign in (SignInLinks.swift).
    func application(_ application: NSApplication, open urls: [URL]) {
        Checks.opened(urls)
        // A link that launched the app comes before there's an account or a window.
        guard launched else { return waitingURLs += urls }
        for url in urls {
            if SignInLink.isSignIn(url) {
                open(signInLink: url.absoluteString)
            } else if url.scheme == "wxnderlist" && url.host == "join" {
                mainWindow?.join(inviteLink: "/join" + url.path)
                mainWindow?.showWindow(nil)
            } else if ListLink.isListLink(url), let mainWindow {
                // Copy Link's, and the List widget's.
                TaskLinks.open(list: url, in: mainWindow)
            } else if url.scheme == "wxnderlist", url.host == "smart", let kind = url.pathComponents.dropFirst().first.flatMap(Store.SmartList.init), let model {
                model.selection = .smart(kind)
                mainWindow?.showWindow(nil)
            } else if TaskLinks.isTaskLink(url), let mainWindow {
                TaskLinks.open(url, in: mainWindow)
            }
        }
    }

    @objc func changePicture(_ sender: Any?) { model?.chooseAvatar(in: mainWindow?.window) }

    @objc func showMainWindow(_ sender: Any?) {
        mainWindow?.showWindow(nil)
        mainWindow?.window?.makeKeyAndOrderFront(nil)
    }

    @objc func showKeyboardShortcuts(_ sender: Any?) { HelpPanel.show(.shortcuts) }
    @objc func showQuickAddTips(_ sender: Any?) { HelpPanel.show(.quickAdd) }
    /// Help ▸ Send Diagnostic Report… (signed out too: then it can only be copied).
    @objc func showPrivacyPolicy(_ sender: Any?) { if let url = URL(string: SignInText.privacyURL) { NSWorkspace.shared.open(url) } }
    @objc func showTerms(_ sender: Any?) { if let url = URL(string: SignInText.termsURL) { NSWorkspace.shared.open(url) } }
    @objc func sendDiagnosticReport(_ sender: Any?) { DiagnosticDialog.run(model: model, window: mainWindow?.window) }

    /// Adds what was shared (the Share menu) to the Inbox or the chosen list.
    func importShared() {
        if let model, !WidgetActions.queued().isEmpty { model.perform { _ = try await $0.applyWidgetActions() } }
        guard let model, !SharedInbox.pending(for: model.account.userID).isEmpty,
              let inbox = (try? model.store.lists())?.first(where: \.isInbox) else { return }
        model.perform { engine in
            let added = try await engine.importShared(into: inbox.id)
            await engine.describeLinks(of: added)
            if let first = added.first {
                await MainActor.run {
                    let message = added.count == 1 ? "Added “\(first.title)” from the Share menu" : "Added \(added.count) to-dos from the Share menu"
                    model.say(.done("Added", message: message))
                }
            }
        }
    }

    /// A Spotlight result opens its to-do.
    func application(_ application: NSApplication, continue userActivity: NSUserActivity, restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard let id = SpotlightIndex.taskID(from: userActivity), let model, let task = model.task(id) else { return false }
        model.open(task.id, in: task.listID)
        mainWindow?.showWindow(nil)
        NSApp.activate()
        return true
    }
    var mainWindow: MainWindowController?
    /// Windows after the first (File ▸ New Window, Open in New Window), each with its own model.
    var otherWindows: [NSWindowController] = []

    /// File ▸ New Window: another window on the same account, starting where this one is.
    @objc func newWindow(_ sender: Any?) {
        let current = (NSApp.keyWindow?.windowController as? MainWindowController)?.model.selection ?? model?.selection
        openWindow(showing: current)
    }

    /// Opens a window showing a list (or smart list).
    func openWindow(showing selection: Selection?) {
        guard let model else { return }
        let windowModel = AppModel(windowOf: model)
        let controller = MainWindowController(model: windowModel)
        otherWindows.append(controller)
        if let frame = (NSApp.keyWindow ?? mainWindow?.window)?.frame {
            controller.window?.setFrame(frame.offsetBy(dx: 28, dy: -28), display: false)
        }
        controller.showWindow(nil)
        windowModel.selection = selection
        watchClose(controller)
    }

    /// Double-clicking an item: its detail as a window of its own.
    func openDetailWindow(taskID: String) {
        guard let model, let task = model.task(taskID) else { return }
        if let open = otherWindows.first(where: { ($0 as? DetailWindowController)?.taskID == taskID }) {
            open.showWindow(nil)
            return
        }
        let windowModel = AppModel(windowOf: model)
        windowModel.selection = .list(task.listID)
        windowModel.selectedTaskIDs = [taskID]
        let controller = DetailWindowController(model: windowModel, taskID: taskID)
        otherWindows.append(controller)
        controller.showWindow(nil)
        watchClose(controller)
    }

    /// A list's chat as a window of its own (its menu, or a double-click on its people). One per list: an open one comes forward.
    func openChatWindow(listID: String) {
        closeFloatingChats(listID)
        guard !showChatWindow(listID: listID), let controller = makeChatWindow(listID) else { return }
        let lists = NSApp.keyWindow?.windowController as? MainWindowController ?? mainWindow
        controller.place(beside: lists?.window)
        controller.showWindow(nil)
    }

    /// The open chat, pulled out by its header: its window takes the place of the card, and goes on with the pointer.
    func pullOutChat(listID: String, from floating: FloatingChatView, card: NSRect, pointer: NSPoint) {
        readyChatWindow(listID: listID, from: floating)
        guard let controller = readyChat else { return }
        readyChat = nil
        otherWindows.append(controller)
        controller.take(floating, card: card)
        controller.showWindow(nil)
        controller.follow(from: pointer)
        // (The window is over the card by now: nothing is missing in between.)
        closeFloatingChats(listID)
        // (After that: a card that's open would be drawn again first.)
        controller.isListsWindow(true)
        controller.floating.settleIn()
    }

    /// The window an open card would become, made ahead: nobody sees it until the card is pulled out.
    var readyChat: ChatWindowController?

    func readyChatWindow(listID: String, from floating: FloatingChatView) {
        if let readyChat, readyChat.listID == listID, readyChat.card === floating { return readyChat.cardRests() }
        dropReadyChatWindow()
        guard model?.chatWindow(listID) == nil else { return }
        readyChat = makeChatWindow(listID, from: floating)
    }

    /// The card closed.
    func dropReadyChatWindow(of floating: FloatingChatView) { if readyChat?.card === floating { dropReadyChatWindow() } }

    private func dropReadyChatWindow() {
        let ready = readyChat
        readyChat = nil
        ready?.close()
    }

    private func makeChatWindow(_ listID: String, from card: FloatingChatView? = nil) -> ChatWindowController? {
        guard let model, (try? model.store.hasChat(list: listID)) == true else { return nil }
        let controller = ChatWindowController(model: AppModel(windowOf: model), listID: listID, from: card)
        controller.openTask = { [weak self] task in self?.show(list: task.listID, task: task.id, near: model) }
        if card == nil { otherWindows.append(controller) }
        watchClose(controller)
        return controller
    }

    /// The chat is in its window: it isn't open over its list too.
    private func closeFloatingChats(_ listID: String) {
        for controller in [mainWindow].compactMap({ $0 }) + otherWindows.compactMap({ $0 as? MainWindowController }) {
            for page in controller.model.pages where page.openChat == listID { page.chatOpen = false }
        }
    }

    /// The chat's own window, in front, if it's open.
    func showChatWindow(listID: String) -> Bool {
        guard let open = model?.chatWindow(listID) else { return false }
        open.comeForward()
        return true
    }

    /// Shows a list, or a to-do in it, or its chat, in the window `model` belongs to, in front (opened again if it
    /// was closed or in the Dock); when that window is gone, in the main one.
    func show(list: String, task: String?, chat: Bool = false, near model: AppModel) {
        let windows = [mainWindow].compactMap { $0 } + otherWindows.compactMap { $0 as? MainWindowController }
        guard let controller = windows.first(where: { $0.model === model }) ?? mainWindow else { return }
        if chat { controller.model.open(chat: list) } else if let task { controller.model.open(task, in: list) } else { controller.model.selection = .list(list) }
        if controller.window?.isMiniaturized == true { controller.window?.deminiaturize(nil) }
        controller.showWindow(nil)
    }

    func watchClose(_ controller: NSWindowController) {
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: controller.window, queue: .main) { [weak self, weak controller] _ in
            MainActor.assumeIsolated {
                guard let self, let controller else { return }
                self.otherWindows.removeAll { $0 === controller }
                if self.readyChat === controller { self.readyChat = nil }
                let model = (controller as? MainWindowController)?.model ?? (controller as? DetailWindowController)?.model ?? (controller as? ChatWindowController)?.model
                Task { await model?.stop() }
            }
        }
    }
    var signInWindow: SignInWindowController?
    /// applicationDidFinishLaunching is done; links that came before it wait here.
    private var launched = false
    private var waitingURLs: [URL] = []
    /// A sign-in link is being asked about, or signing in (SignInLinks.swift).
    var openingSignInLink = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        if !Checks.hostingUnitTests { Notifications.shared.listen() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hosting the unit tests (make mac-test): no account, no windows, no sync.
        if Checks.hostingUnitTests { return }
        Updates.start()
        NSApp.mainMenu = MainMenu.build()
        MouseNavigation.install()
        services = ServicesProvider(delegate: self)
        NSApp.servicesProvider = services
        // ⌃⌥W (or the keys picked in Settings) anywhere: capture what's selected (QuickCapture).
        GlobalHotKey.apply { [weak self] in self?.model }
        NSUpdateDynamicServices()
        if let account = Account.load() {
            open(account)
        } else if !Checks.signIn(self) {
            showSignIn()
        }
        NSApp.activate()
        Checks.launched(self)
        launched = true
        let waiting = waitingURLs
        waitingURLs = []
        application(NSApp, open: waiting)
    }

    func showSignIn() {
        // Signed out there's no appearance setting: the window follows the Mac.
        Checks.pickSignInAppearance()
        let controller = SignInWindowController()
        controller.onSignIn = { [weak self] account, newAccount, name in
            self?.signInWindow?.close()
            self?.signInWindow = nil
            self?.open(account, newAccount: newAccount)
            // The name step's change, as the usual rename (renameNewAccount syncs first if it must).
            if let name, let model = self?.model { model.perform { try await $0.renameNewAccount(to: name) } }
        }
        signInWindow = controller
        controller.showWindow(nil)
        Checks.drawSignIn(controller)
    }

    /// `newAccount`: just signed up, so it starts where its to-dos are (AppModel.startsNewAccount).
    func open(_ account: Account, newAccount: Bool = false) {
        do {
            let model = try AppModel(account: account)
            model.startsNewAccount = newAccount
            self.model = model
            AppIcon.draw(model.palette)
            ExtensionFiles.begin(userID: account.userID)
            let controller = MainWindowController(model: model)
            mainWindow = controller
            controller.showWindow(nil)
            model.start()
            Sounds.store = model.store
            Notifications.shared.start(model)
            // Push (docs/push.md): a device token only once the server says it sends pushes
            // (permission is asked at launch, Notifications.start), unless it's off on this Mac
            // (Settings ▸ General ▸ Push notifications).
            Task {
                await model.transport.onPushOn {
                    DispatchQueue.main.async {
                        if PushSetting.wanted { Notifications.registerForPush() }
                        NotificationCenter.default.post(name: .pushDidChange, object: nil)
                    }
                }
            }
            Agents.start(model)
            Checks.run(controller)
            spotlightObserver = NotificationCenter.default.addObserver(forName: .storeDidChange, object: model, queue: .main) { [weak self] _ in
                self?.indexSoon()
            }
            indexSoon()
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.importShared()
            }
            for name in [Notification.Name.pushDidChange, NSApplication.didBecomeActiveNotification] {
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in Task { await Notifications.follow(model.transport) } }
            }
            // Safari's button (and the share sheet) say when they've added something.
            SharedInbox.observeAdded { [weak self] in MainActor.assumeIsolated { self?.importShared() } }
            Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.importShared() }
            }
            importShared()
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc func signOut(_ sender: Any?) {
        let alert = NSAlert()
        // A guest can't get back in (docs/guests.md).
        let guest = model.flatMap { try? $0.store.me() }?.isGuest == true
        alert.messageText = guest ? String(localized: "Sign out and lose everything?") : String(localized: "Sign out?")
        alert.informativeText = guest ? String(localized: "This account has no email, so there's no way back into it. Add your email in Settings first to keep your lists.") : String(localized: "Changes that haven't synced yet are lost, and this Mac forgets your lists until you sign in again.")
        alert.addButton(withTitle: String(localized: "Sign Out"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        forgetAndSignIn()
    }

    /// Stops syncing, forgets this Mac's data, and shows the sign-in window.
    func forgetAndSignIn(toAnotherServer: Bool = false) {
        Task {
            await forgetAccount()
            showSignIn()
            if toAnotherServer { signInWindow?.askForServer() }
        }
    }

    /// All but the first lists' window, and the one made ahead for a chat.
    func closeOtherWindows() {
        dropReadyChatWindow()
        for w in otherWindows { w.close() }
        otherWindows = []
    }

    /// Signs out: stops syncing, closes the account's windows and forgets this Mac's data.
    func forgetAccount() async {
        SpotlightIndex.shared.clear()
        ExtensionFiles.clear()
        WidgetCenter.shared.reloadAllTimelines()
        let model = model
        // The server hears about it in the background: on a slow network,
        // waiting for it first made signing out look like it did nothing.
        if let account = model?.account, let url = URL(string: account.server) {
            Task { try? await EmailAuth.signOut(baseURL: url, token: account.token) }
        }
        await model?.stop()
        mainWindow?.close()
        mainWindow = nil
        closeOtherWindows()
        // Nothing of the old account stays on screen: its other windows, the badge, its reminders.
        for window in NSApp.windows where window.isVisible && window.title != "" { window.close() }
        SettingsWindowController.shared = nil
        HistoryWindowController.open = []
        SharingWindowController.open = []
        NSApp.dockTile.badgeLabel = nil
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        self.model = nil
        Account.forget()
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        guard let transport = model?.transport, PushSetting.wanted else { return }
        let device = PushDevice(
            token: deviceToken, platform: "macos", environment: PushDevice.environment(profile: PushDevice.embeddedProfile()),
            bundleID: Bundle.main.bundleIdentifier ?? "")
        Task {
            await transport.registerPush(device)
            await MainActor.run { NotificationCenter.default.post(name: .pushDidChange, object: nil) }
        }
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NSLog("push: no device token: \(error)")
        Notifications.pushFailure = PushSetting.Failure(error)
        NotificationCenter.default.post(name: .pushDidChange, object: nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Signed out, the sign-in window (it can be closed).
        if !flag { if let mainWindow { mainWindow.showWindow(nil) } else { signInWindow?.showWindow(nil) } }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        // What was typed or ticked just before is written, then one last sync sends it.
        Task {
            await model.finishEditing()
            await model.coordinator.syncNow()
            await model.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
