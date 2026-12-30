import AppKit
import SwiftUI
import WxCore

// The sharing sheet: a grouped Form on the list's window.
// What it shows is WxCore's `SharingSheet`, made from the store each time it
// changes; the views draw that and keep nothing of their own but what's being
// typed into Invite People.

/// Shows sharing sheets: one per list or folder, on the window showing it.
final class SharingWindowController: NSWindowController, NSWindowDelegate {
    static var open: [SharingWindowController] = []

    let model: AppModel
    let state: SharingState
    /// Hosts the SwiftUI sheet, sized to what it shows.
    let host: NSHostingController<SharingSheetView>

    /// Showing, as a sheet or a window of its own.
    var isShowing: Bool { window?.isVisible == true || window?.sheetParent != nil }
    var target: ShareTarget { state.target }

    static func show(model: AppModel, target: ShareTarget) {
        // One sheet per list or folder: an open one comes forward.
        if let existing = open.first(where: { $0.target.id == target.id }), existing.isShowing {
            (existing.window?.sheetParent ?? existing.window)?.makeKeyAndOrderFront(nil)
            return
        }
        open.removeAll { $0.target.id == target.id }
        let controller = SharingWindowController(model: model, target: target)
        open.append(controller)
        controller.present()
    }

    /// The window showing the list (or, for a folder, one of its lists): the sheet belongs to it.
    static func parent(for target: ShareTarget, model: AppModel) -> NSWindow? {
        // From a chat in a window of its own: there.
        if let chat = NSApp.windows.first(where: { ($0.windowController as? ChatWindowController)?.model === model && $0.isVisible }) { return chat }
        let mains = NSApp.windows.compactMap { $0.windowController as? MainWindowController }.filter { $0.model === model && $0.window?.isVisible == true }
        let showing = mains.first { main in
            main.model.pages.contains { page in
                guard case .list(let shown) = page.selection else { return false }
                switch target {
                case .list(let l): return shown == l.id
                case .folder(let f): return main.model.list(shown)?.sharedFolderID == f.id
                }
            }
        }
        let key = mains.first { $0.window?.isKeyWindow == true }
        return (showing ?? key ?? mains.first)?.window
    }

    init(model: AppModel, target: ShareTarget) {
        self.model = model
        state = SharingState(model: model, target: target)
        host = NSHostingController(rootView: SharingSheetView(state: state))
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable]
        window.title = target.windowTitle
        super.init(window: window)
        window.delegate = self
        state.close = { [weak self] in self?.close() }
        state.reopen = { [weak self] other in
            guard let self else { return }
            self.close()
            DispatchQueue.main.async { Self.show(model: model, target: other) }
        }
        state.titleChanged = { [weak window] title in window?.title = title }
    }

    required init?(coder: NSCoder) { fatalError() }

    func present() {
        guard let window else { return }
        if let parent = Self.parent(for: target, model: model), parent.attachedSheet == nil {
            parent.beginSheet(window) { [weak self] _ in self?.closed() }
        } else {
            window.center()
            showWindow(nil)
        }
    }

    override func close() {
        guard let window else { return }
        if let parent = window.sheetParent { parent.endSheet(window) } else { super.close() }
        closed()
    }

    func windowWillClose(_ notification: Notification) { closed() }

    func closed() {
        state.stop()
        Self.open.removeAll { $0 === self }
    }
}

extension ShareTarget {
    var windowTitle: String { "Share “\(title)”" }
    var inviteTarget: InviteTarget {
        switch self {
        case .list(let l): .list(l.id)
        case .folder(let f): .folder(f.id)
        }
    }
    var subject: SharingSheet.Subject { if case .folder = self { .folder } else { .list } }
}

/// The view dump (state oracles) reads the sheet's state, not SwiftUI's private views:
/// what's drawn is a function of it.
extension NSHostingView: DumpDescribed, DumpLeaf where Content == SharingSheetView {
    var dumpDescription: String { rootView.state.dump }
}

// MARK: - State

/// What the sheet draws: the store's members as `SharingSheet`, the invite link
/// (not synced: asked for when the sheet opens and after each sync), and your agents.
@Observable final class SharingState {
    let model: AppModel
    private(set) var target: ShareTarget
    private(set) var sheet: SharingSheet
    /// The invite link: nil while unknown, `.some(nil)` when there's none.
    private(set) var link: InviteLink??
    /// Why the link can't be shown or changed (offline, refused).
    private(set) var linkProblem: String?
    /// A link change on its way to the server.
    private(set) var linkBusy = false
    /// Your agents (from the server), for Add Agent and Invite People's suggestions.
    private(set) var agents: [Agent] = []
    /// The shared folder a list is in, when it's seen through it.
    private(set) var folder: SharedFolderRecord?
    /// The link was copied a moment ago (Copy Link says Copied).
    private(set) var copied = false
    /// Invite People is showing over the sheet (session state, like a selection).
    var inviting = false
    /// To:'s tokens when Invite People opens (then it keeps its own draft).
    var invitePrefill: [InviteTokens.Token] = []
    /// Who was just emailed an invitation (they had no account), said under the people (session state, like a toast).
    var emailed: String?
    /// Invitations emailed to people with no account, not used yet (from the server; for those who can invite).
    private(set) var waiting: [EmailedInvitation] = []
    /// The confirmation showing, if any.
    var confirming: Confirmation?

    enum Confirmation: Identifiable {
        case remove(SharingSheet.Row), stopSharing, leave(String), resetLink
        var id: String {
            switch self {
            case .remove(let r): "remove:" + r.id
            case .stopSharing: "stop"
            case .leave(let id): "leave:" + id
            case .resetLink: "reset"
            }
        }
    }

    var close: () -> Void = {}
    var reopen: (ShareTarget) -> Void = { _ in }
    var titleChanged: (String) -> Void = { _ in }
    private var observers: [NSObjectProtocol] = []

    init(model: AppModel, target: ShareTarget) {
        self.model = model
        self.target = target
        sheet = SharingSheet.make(me: model.me, subject: target.subject, members: [])
        reload()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .storeDidChange, object: model, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        })
        // Links aren't synced, but a change to one tells its managers' devices to sync
        // (InviteLinks.tell_managers): once that sync is done, ask for the link again.
        observers.append(center.addObserver(forName: .syncStatusDidChange, object: model, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, case .idle = self.model.syncStatus else { return }
                if self.sheet.adding == .people { self.loadWaiting() }
                guard self.sheet.managesLink, !self.linkBusy else { return }
                self.loadLink()
            }
        })
        // (reload asks for the link once the sheet shows it: owners and admins.)
        loadAgents()
        if sheet.adding == .people { loadWaiting() }
    }

    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    /// The members whose sheet this is: the folder's for a list in a shared folder.
    var membersTarget: InviteTarget {
        if case .list(let l) = target, let folderID = l.sharedFolderID { return .folder(folderID) }
        return target.inviteTarget
    }

    /// Your agents that aren't on it yet.
    var agentsToAdd: [Agent] {
        let on = Set(sheet.rows.map(\.userID))
        return agents.filter { !on.contains($0.id) }
    }

    func reload() {
        // The sheet names what it shares as it's stored now, and goes away with it.
        switch target {
        case .list(let l):
            guard let now = model.list(l.id) else { return close() }
            target = .list(now)
            folder = now.sharedFolderID.flatMap { (try? model.store.fetch(SharedFolderRecord.self, id: $0)) ?? nil }
        case .folder(let f):
            guard let now = (try? model.store.fetch(SharedFolderRecord.self, id: f.id)) ?? nil else { return close() }
            target = .folder(now)
        }
        titleChanged(target.windowTitle)
        let members = (try? model.store.sharingMembers(membersTarget)) ?? []
        let made = SharingSheet.make(me: model.me, subject: target.subject, members: members,
                                     hasLink: (link ?? nil) != nil, throughFolder: folder != nil && target.subject == .list)
        // Became an owner or admin while open: the link is theirs to see now.
        if made.managesLink && !sheet.managesLink && link == nil { DispatchQueue.main.async { self.loadLink() } }
        if made != sheet { sheet = made }
    }

    private func agentsToAdd(_ members: [SharingSheet.Member]) -> [Agent] {
        let on = Set(members.map(\.userID))
        return agents.filter { !on.contains($0.id) }
    }

    func loadAgents() {
        let engine = model.engine
        Task { [weak self] in
            let agents = (try? await engine.agents()) ?? []
            self?.agents = agents
            self?.reload()
        }
    }

    /// Who was emailed an invitation and hasn't used it yet (nothing when offline or not allowed).
    func loadWaiting() {
        let engine = model.engine, target = membersTarget
        Task { [weak self] in
            guard let waiting = try? await engine.emailedInvitations(target) else { return }
            if self?.waiting != waiting { self?.waiting = waiting }
        }
    }

    /// Cancels an emailed invitation: its link stops working.
    func cancelWaiting(_ invitation: EmailedInvitation) {
        let engine = model.engine
        Task { [weak self] in
            do {
                try await engine.cancelEmailedInvitation(invitation.id)
                self?.waiting.removeAll { $0.id == invitation.id }
            } catch {
                self?.linkProblem = Self.linkProblem(error)
            }
            self?.loadWaiting()
        }
    }

    func loadLink() {
        let engine = model.engine, target = target.inviteTarget
        Deferred.begin()
        Task { [weak self] in
            defer { Deferred.end() }
            do {
                let link = try await engine.inviteLink(target)
                self?.link = .some(link)
                self?.linkProblem = nil
            } catch {
                self?.linkProblem = Self.linkProblem(error)
            }
            self?.reload()
        }
    }

    static func linkProblem(_ error: Error) -> String {
        if case SyncEngine.EngineError.offline = error { return String(localized: "The link needs a connection to the server.") }
        return UserFacingError.words(for: error)
    }

    /// Runs a change to the link, then shows what the server says it is now.
    private func changeLink(_ work: @escaping @Sendable (SyncEngine) async throws -> InviteLink?) {
        let engine = model.engine
        linkBusy = true
        Task { [weak self] in
            do {
                let new = try await work(engine)
                self?.link = .some(new)
                self?.linkProblem = nil
            } catch {
                self?.linkProblem = Self.linkProblem(error)
            }
            self?.linkBusy = false
            self?.reload()
        }
    }

    // MARK: Actions (each one write)

    var anyoneCanJoin: Bool { (link ?? nil) != nil }

    func setAnyoneCanJoin(_ on: Bool) {
        let target = target.inviteTarget
        if on {
            changeLink { try await $0.makeInviteLink(target, role: "viewer") }
        } else if let id = (link ?? nil)?.id {
            changeLink { try await $0.turnOffInviteLink(id); return nil }
        }
    }

    func setLinkRole(_ role: String) {
        guard let current = link ?? nil, current.role != role else { return }
        changeLink { try await $0.setInviteLinkRole(current.id, role: role) }
    }

    func resetLink() {
        guard let current = link ?? nil else { return }
        let target = target.inviteTarget
        changeLink { try await $0.makeInviteLink(target, role: current.role) }
    }

    func copyLink() {
        guard let url = (link ?? nil)?.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.copied = false }
    }

    func setRole(_ row: SharingSheet.Row, _ role: String) {
        guard role != row.role else { return }
        let folder = membersTarget.isFolder
        model.perform { engine in
            if folder { try await engine.setRole(folderMembership: row.id, role: role) } else { try await engine.setRole(listMembership: row.id, role: role) }
        }
    }

    func remove(_ row: SharingSheet.Row) {
        let folder = membersTarget.isFolder
        model.perform { engine in
            if folder { try await engine.removeFolderMembership(row.id) } else { try await engine.removeMembership(row.id) }
        }
    }

    /// Report or Block… a person in the sheet (docs/features.md, Report and block).
    func report(_ row: SharingSheet.Row) {
        guard let prompt = ReportPrompt.person(row.userID, store: model.store, me: model.me) else { return }
        ReportDialog.run(prompt, model: model)
    }

    func leave(_ membershipID: String) {
        let folder = membersTarget.isFolder
        close()
        model.perform { engine in
            if folder { try await engine.removeFolderMembership(membershipID) } else { try await engine.removeMembership(membershipID) }
        }
    }

    func stopSharing() {
        let target = target.inviteTarget
        link = .some(nil)
        model.perform { engine in try await engine.stopSharing(target) }
    }

    /// Settings ▸ Agents, ready for a new one's name.
    func newAgent() {
        let place = AgentPlace(target: target.inviteTarget, title: target.title)
        close()
        SettingsWindowController.show(model: model)
        SettingsWindowController.shared?.addAgent(to: place)
    }

    func addAgent(_ id: String, role: String = "editor") {
        let target = target.inviteTarget
        model.perform { engine in
            switch target {
            case .list(let l): try await engine.inviteAgent(id, toList: l, role: InviteTokens.agentRole(role))
            case .folder(let f): try await engine.inviteAgent(id, toFolder: f, role: InviteTokens.agentRole(role))
            }
        }
    }

    func openFolder() {
        guard let folder else { return }
        reopen(.folder(folder))
    }

    /// Invite People's suggestions: your agents first, then people you share with most recently.
    var suggestions: [InviteSuggestion] {
        (try? model.store.inviteSuggestions(for: target.inviteTarget, agents: agents.map(\.user))) ?? []
    }

    /// Invites everyone in To:, one by one. What failed comes back, with what to say; who had no
    /// account and was emailed a link goes in `emailed`.
    func invite(_ tokens: [InviteTokens.Token], role: String) async -> [(token: InviteTokens.Token, message: String)] {
        let engine = model.engine, target = target.inviteTarget
        var failed: [(token: InviteTokens.Token, message: String)] = []
        var emailedTo: [String] = []
        for token in tokens {
            do {
                switch (token, target) {
                case (.agent(let id, _), .list(let l)): try await engine.inviteAgent(id, toList: l, role: InviteTokens.agentRole(role))
                case (.agent(let id, _), .folder(let f)): try await engine.inviteAgent(id, toFolder: f, role: InviteTokens.agentRole(role))
                case (.email(let email), _), (.person(let email, _), _):
                    guard InviteTokens.looksLikeEmail(email) else {
                        failed.append((token, String(localized: "“\(email)” isn't an email address.")))
                        continue
                    }
                    switch target {
                    case .list(let l): if case .emailed(let to) = try await engine.invite(email: email, toList: l, role: role) { emailedTo.append(to) }
                    case .folder(let f): if case .emailed(let to) = try await engine.inviteToFolder(email: email, folderID: f, role: role) { emailedTo.append(to) }
                    }
                }
            } catch {
                failed.append((token, InviteTokens.message(for: token, error: error)))
            }
        }
        await model.coordinator.nudge()
        emailed = InviteTokens.emailedNote(emailedTo)
        if !emailedTo.isEmpty { loadWaiting() }
        return failed
    }

    /// The sheet as text, for the state oracles (a fresh launch must draw the same).
    var dump: String {
        var lines = ["sharing \(sheet.title) \"\(target.title)\" \(sheet.heading)"]
        if sheet.throughFolder, let folder { lines.append("through folder \"\(folder.title)\"") }
        for row in sheet.rows {
            lines.append("person \"\(row.name)\" \"\(row.detail)\"\(row.isMe ? " you" : "")\(row.hasMenu ? " menu [\(row.roles.joined(separator: ","))]\(row.removable ? " remove" : "")" : "")")
        }
        switch sheet.adding {
        case .people: lines.append("row \"Invite People\"")
        case .none: break
        }
        if sheet.addsAgents { lines.append("row \"Add an Agent\"") }
        if let note = sheet.note { lines.append("note \"\(note)\"") }
        if sheet.managesLink {
            switch link {
            case nil: lines.append("link loading")
            case .some(nil): lines.append("link \"People You Invite\"")
            case .some(let l?): lines.append("link \"Anyone with the Link\" \"\(SharingSheet.verb(l.role))\" \"\(l.url)\"")
            }
        }
        switch sheet.ending {
        case .stopSharing?: lines.append("button \"Stop Sharing…\"")
        case .leave?: lines.append("button \"\(sheet.subject == .folder ? "Leave Folder…" : "Leave List…")\"")
        case nil: break
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Views

/// The sheet: a header, the people, the link, and a bottom bar.
struct SharingSheetView: View {
    @Bindable var state: SharingState
    typealias Confirmation = SharingState.Confirmation
    var confirming: Confirmation? {
        get { state.confirming }
        nonmutating set { state.confirming = newValue }
    }

    var sheet: SharingSheet { state.sheet }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: sheet.title, subject: state.target.title, folder: state.target.subject == .folder)
            Form {
                if sheet.throughFolder, let folder = state.folder {
                    Section {
                        LabeledContent(String(localized: "Shared through the folder “\(folder.title)”")) {
                            Button(String(localized: "Open Folder")) { state.openFolder() }
                                .buttonStyle(.link)
                        }
                    }
                }
                Section {
                    ForEach(sheet.rows) { row in PersonRow(model: state.model, row: row, setRole: { state.setRole(row, $0) }, remove: { confirming = .remove(row) },
                                                                 report: { state.report(row) }) }
                    addingRow
                } header: {
                    Text(sheet.heading)
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let emailed = state.emailed { Text(emailed).foregroundStyle(.secondary).accessibilityIdentifier("emailedNote") }
                        if let note = sheet.note { Text(note).foregroundStyle(.secondary) }
                    }
                }
                if !state.waiting.isEmpty {
                    Section(String(localized: "Waiting to join")) {
                        ForEach(state.waiting) { invitation in
                            LabeledContent(invitation.email) {
                                if invitation.canCancel {
                                    Button(String(localized: "Cancel Invitation")) { state.cancelWaiting(invitation) }
                                        .buttonStyle(.link)
                                        .accessibilityIdentifier("cancelInvitation")
                                }
                            }
                            .accessibilityIdentifier("waiting")
                        }
                    }
                }
                if sheet.managesLink { linkSection }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            HStack {
                switch sheet.ending {
                case .stopSharing?:
                    Button(String(localized: "Stop Sharing…"), role: .destructive) { confirming = .stopSharing }
                        .buttonStyle(.borderless).foregroundStyle(.red)
                case .leave(let id)?:
                    Button(sheet.subject == .folder ? String(localized: "Leave Folder…") : String(localized: "Leave List…"), role: .destructive) { confirming = .leave(id) }
                        .buttonStyle(.borderless).foregroundStyle(.red)
                case nil: EmptyView()
                }
                Spacer()
                Button(String(localized: "Done")) { state.close() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 440, height: height)
        // One opaque ground for the header, the rows and the bottom bar: a sheet is glass on
        // macOS 26 and would show the window's themed colour through where the Form doesn't paint.
        .background(Color(nsColor: .windowBackgroundColor))
        .onExitCommand { state.close() }
        .sheet(isPresented: $state.inviting) { InvitePeopleView(state: state) }
        .alert(alertTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { c in
            Button(alertButton(c), role: .destructive) { act(c) }
            Button(String(localized: "Cancel"), role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: { c in
            Text(alertMessage(c))
        }
    }

    /// Tall enough for what it shows, up to a screenful (the Form scrolls past that).
    var height: CGFloat {
        var h: CGFloat = 56 + 63 + 24  // header, bottom bar, the Form's margins
        if sheet.throughFolder { h += 48 + 16 }
        // A person is 51 points (a 26-point picture with the Form's row insets), a picker row 39.
        h += 32 + CGFloat(sheet.rows.count + (sheet.adding == .none ? 0 : 1) + (sheet.addsAgents ? 1 : 0)) * 51 + 16
        if sheet.note != nil { h += 22 }
        if state.emailed != nil { h += 36 }
        if !state.waiting.isEmpty { h += 32 + CGFloat(state.waiting.count) * 39 + 16 }
        if sheet.managesLink { h += 32 + (state.anyoneCanJoin ? 2 : 1) * 39 + 16 + (state.linkProblem == nil && !state.anyoneCanJoin ? 0 : 22) }
        return min(max(h, 240), 720)
    }

    @ViewBuilder var addingRow: some View {
        switch sheet.adding {
        case .people:
            Button { state.inviting = true } label: { AddRowLabel(title: String(localized: "Invite People")) }
                .buttonStyle(.plain)
        case .none: EmptyView()
        }
        // Your agents that aren't on it, and a new one (made in Settings ▸ Agents).
        if sheet.addsAgents, state.agentsToAdd.isEmpty {
            Button { state.newAgent() } label: { AddRowLabel(title: String(localized: "Add an Agent"), icon: "hexagon") }
                .buttonStyle(.plain)
        } else if sheet.addsAgents {
            Menu {
                ForEach(state.agentsToAdd) { a in Button(a.name) { state.addAgent(a.id) } }
                Divider()
                Button(String(localized: "New Agent…")) { state.newAgent() }
            } label: { AddRowLabel(title: String(localized: "Add an Agent"), icon: "hexagon") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        }
    }

    @ViewBuilder var linkSection: some View {
        Section {
            // No link: say who can join now, and one button that makes the link (then Copy Link is right there).
            if case .some(nil) = state.link {
                HStack(spacing: 8) {
                    Text(String(localized: "Only people you invite can join.")).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(String(localized: "Make Link")) { state.setAnyoneCanJoin(true) }
                        .disabled(state.linkBusy)
                        .accessibilityIdentifier("makeLink")
                }
            }
            if let link = state.link ?? nil {
                Picker(String(localized: "People Who Join Can"), selection: Binding(get: { link.role }, set: { state.setLinkRole($0) })) {
                    ForEach(SharingSheet.linkRoles + (SharingSheet.linkRoles.contains(link.role) ? [] : [link.role]), id: \.self) { role in
                        Text(SharingSheet.verb(role)).tag(role)
                    }
                }
                .disabled(state.linkBusy)
                HStack(spacing: 8) {
                    Text(link.url.replacingOccurrences(of: "https://", with: ""))
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button(state.copied ? String(localized: "Copied") : String(localized: "Copy Link")) { state.copyLink() }
                    Menu {
                        Button(String(localized: "Reset Link…")) { confirming = .resetLink }
                        Button(String(localized: "Turn Off Link")) { state.setAnyoneCanJoin(false) }
                    } label: { Image(icon: "ellipsis") }
                        .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel(String(localized: "More"))
                        .disabled(state.linkBusy)
                }
            }
        } header: {
            HStack(spacing: 6) {
                Text(String(localized: "Link"))
                if state.link == nil || state.linkBusy { ProgressView().controlSize(.mini) }
            }
        } footer: {
            if let problem = state.linkProblem { Text(problem).foregroundStyle(.red) }
            else if state.anyoneCanJoin { Text(String(localized: "Anyone with the link can join. Send it in a message or an email.")).foregroundStyle(.secondary) }
        }
    }

    // MARK: Confirmations (Cancel is the default: Return never does the destructive thing)

    var alertTitle: String {
        switch confirming {
        case .remove(let r)?: r.isPending ? String(localized: "Cancel the invitation to \(r.name)?") : String(localized: "Remove \(r.name) from “\(state.target.title)”?")
        case .stopSharing?: String(localized: "Stop sharing “\(state.target.title)”?")
        case .leave?: String(localized: "Leave “\(state.target.title)”?")
        case .resetLink?: String(localized: "Reset the invite link?")
        case nil: ""
        }
    }

    func alertButton(_ c: Confirmation) -> String {
        switch c {
        case .remove(let r): r.isPending ? String(localized: "Cancel Invitation") : String(localized: "Remove")
        case .stopSharing: String(localized: "Stop Sharing")
        case .leave: String(localized: "Leave")
        case .resetLink: String(localized: "Reset Link")
        }
    }

    func alertMessage(_ c: Confirmation) -> String {
        let noun = sheet.subject == .folder ? String(localized: "every list in the folder") : String(localized: "the list")
        switch c {
        case .remove(let r):
            return r.isPending ? String(localized: "Their invitation goes away. You can invite them again.")
                : String(localized: "They lose access to \(noun). What they added stays.")
        case .stopSharing: return sheet.stopSharingMessage(hasLink: state.anyoneCanJoin)
        case .leave: return String(localized: "You can only come back if someone invites you again.")
        case .resetLink: return String(localized: "The current link stops working and a new one takes its place. People who already joined stay.")
        }
    }

    func act(_ c: Confirmation) {
        switch c {
        case .remove(let r): state.remove(r)
        case .stopSharing: state.stopSharing()
        case .leave(let id): state.leave(id)
        case .resetLink: state.resetLink()
        }
    }
}

/// "Share" and what's shared, centred, as in a macOS sheet.
struct SheetHeader: View {
    let title: String
    let subject: String
    var folder = false

    var body: some View {
        VStack(spacing: 2) {
            Text(title).font(.headline)
            Label { Text(subject) } icon: { Image(icon: folder ? "folder" : "list.bullet") }
                .font(.subheadline).foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
        }
        .padding(.top, 16).padding(.bottom, 4)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
    }
}

/// One person: picture, name, what they can do, You or a ⋯ menu.
struct PersonRow: View {
    let model: AppModel
    let row: SharingSheet.Row
    let setRole: @MainActor (String) -> Void
    let remove: () -> Void
    /// Report or Block… this person (never yourself).
    var report: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 10) {
            Avatar(model: model, userID: row.userID, size: 26)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(row.name).lineLimit(1).layoutPriority(1)
                Text(row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if row.isMe { Text(String(localized: "You")).foregroundStyle(.secondary) }
            if row.hasMenu || (row.reportable && report != nil) {
                Menu {
                    if !row.roles.isEmpty {
                        Picker(String(localized: "Role"), selection: Binding(get: { row.role }, set: { role in setRole(role) })) {
                            ForEach(row.roles, id: \.self) { Text(SharingSheet.menuTitle($0)).tag($0) }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    }
                    if row.removable {
                        Divider()
                        Button(row.isPending ? String(localized: "Cancel Invitation…") : String(localized: "Remove \(row.firstName)…"), role: .destructive, action: remove)
                    }
                    if row.reportable, let report {
                        Divider()
                        Button(String(localized: "Report or Block…"), action: report)
                    }
                } label: { Image(icon: "ellipsis") }
                    .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(String(localized: "Options for \(row.name)"))
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }
}

extension SharingSheet.Row {
    var firstName: String { name.split(separator: " ").first.map(String.init) ?? name }
}

/// The + row after the people (Invite People, Add Agent): a + where the pictures are.
struct AddRowLabel: View {
    let title: String
    var icon = "plus"
    var body: some View {
        HStack(spacing: 10) {
            Image(icon: icon)
                .foregroundStyle(.tint)
                .frame(width: 26, height: 26)
                .background(Circle().fill(.quaternary))
            Text(title)
            Spacer()
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

/// The app's AvatarView (picture or initials, loaded once) in SwiftUI.
struct Avatar: NSViewRepresentable {
    let model: AppModel
    let userID: String
    let size: CGFloat
    /// For the initials of someone not in the store (a suggested agent).
    var name: String? = nil

    func makeNSView(context: Context) -> AvatarView { AvatarView(model: model, size: size) }
    func updateNSView(_ view: AvatarView, context: Context) {
        view.fallbackName = name
        view.userID = userID
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AvatarView, context: Context) -> CGSize? { CGSize(width: size, height: size) }
}

// MARK: - Invite People

/// A second sheet: To: (a token field that completes names and addresses), the
/// role, and suggestions (your agents, then people you share other lists with).
struct InvitePeopleView: View {
    let state: SharingState
    @Environment(\.dismiss) private var dismiss
    /// What's being typed: the tokens, the text not yet a token, the role (session state of this sheet).
    @State private var tokens: [InviteTokens.Token] = []
    @State private var typed = ""
    @State private var role = "editor"
    @State private var sending = false
    @State private var problems: [String] = []

    var body: some View {
        let suggestions = state.suggestions
        let added = Set(tokens)
        let roles = state.sheet.grantable
        VStack(spacing: 0) {
            SheetHeader(title: String(localized: "Invite People"), subject: state.target.title, folder: state.target.subject == .folder)
            Form {
                Section {
                    // To: on the same baseline as the field's first line, as Mail's. The baseline is
                    // measured on a field of its own, never the live one: asking a field being typed
                    // in makes AppKit validate the editing, which asks for a new layout, and again
                    // (the beach ball on typing).
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(String(localized: "To:")).foregroundStyle(.secondary)
                        TokenField(tokens: $tokens, typed: $typed, suggestions: suggestions)
                            .alignmentGuide(.firstTextBaseline) { _ in TokenField.firstBaseline }
                            .alignmentGuide(.lastTextBaseline) { _ in TokenField.firstBaseline }
                    }
                    Picker(String(localized: "They Can"), selection: $role) {
                        ForEach(roles, id: \.self) { Text(SharingSheet.verb($0)).tag($0) }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(problems, id: \.self) { Text($0).foregroundStyle(.red) }
                        if role == "admin", tokens.contains(where: { if case .agent = $0 { true } else { false } }) {
                            Text(String(localized: "Agents join as Can Edit.")).foregroundStyle(.secondary)
                        }
                    }
                }
                // Suggested stays put while you type and add: a suggestion in To: shows a check
                // (click it to take them out again) instead of leaving, so the sheet never resizes.
                if !suggestions.isEmpty {
                    Section(String(localized: "Suggested")) {
                        ForEach(suggestions) { s in
                            let token = InviteTokens.token(for: s)
                            HStack(spacing: 10) {
                                Avatar(model: state.model, userID: s.userID, size: 26, name: s.name)
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(s.name).lineLimit(1)
                                    Text(s.context).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Button {
                                    if added.contains(token) { tokens.removeAll { $0 == token } } else { tokens.append(token) }
                                } label: {
                                    Image(icon: added.contains(token) ? "checkmark" : "plus")
                                        .foregroundStyle(added.contains(token) ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                                        .frame(width: 22, height: 22)
                                        .background(Circle().fill(added.contains(token) ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary)))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(added.contains(token) ? String(localized: "Remove \(s.name)") : String(localized: "Add \(s.name)"))
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            HStack {
                if sending { ProgressView().controlSize(.small) }
                Spacer()
                Button(String(localized: "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "Invite")) { send() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(everyone(suggestions).isEmpty || sending)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 440, height: min(560, 56 + 63 + 24 + 2 * 39 + 16 + CGFloat(problems.count) * 20
                                         + (suggestions.isEmpty ? 0 : 32 + CGFloat(min(suggestions.count, 8)) * 51 + 16)))
        // One opaque ground for the header, the rows and the bottom bar: a sheet is glass on
        // macOS 26 and would show the window's themed colour through where the Form doesn't paint.
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            if !roles.contains(role) { role = roles.contains("editor") ? "editor" : roles.first ?? "viewer" }
            if !state.invitePrefill.isEmpty { tokens = state.invitePrefill; state.invitePrefill = [] }
        }
    }

    /// The tokens plus what's typed and not yet a token.
    func everyone(_ suggestions: [InviteSuggestion]) -> [InviteTokens.Token] {
        tokens + typed.split(whereSeparator: { $0 == "," || $0 == ";" }).compactMap { InviteTokens.token(for: String($0), suggestions: suggestions) }
    }

    func send() {
        let all = everyone(state.suggestions)
        guard !all.isEmpty else { return }
        sending = true
        problems = []
        Task {
            let failed = await state.invite(all, role: role)
            sending = false
            if failed.isEmpty {
                dismiss()
            } else {
                // What worked goes; what didn't stays in To:, with why.
                tokens = failed.map(\.token)
                typed = ""
                problems = failed.map(\.message)
            }
        }
    }
}

/// To:'s token field: AppKit's NSTokenField, completing your suggestions' names and addresses.
struct TokenField: NSViewRepresentable {
    @Binding var tokens: [InviteTokens.Token]
    @Binding var typed: String
    let suggestions: [InviteSuggestion]

    final class Box: NSObject {
        let token: InviteTokens.Token
        init(_ token: InviteTokens.Token) { self.token = token }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTokenField {
        let field = Self.configured(NSTokenField())
        field.delegate = context.coordinator
        DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        return field
    }

    /// The field as To: draws it (the live one and the one measured for the baseline alike).
    static func configured(_ field: NSTokenField) -> NSTokenField {
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        // Squared: tokens hug their text as Mail's do; .rounded pads each side by about a token's height on macOS 26.
        field.tokenStyle = Self.style
        field.placeholderString = String(localized: "Name or email address")
        field.completionDelay = 0
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    /// Where the first line's text sits, from the top: AppKit's own answer, asked of a field
    /// that nobody types in, laid out one line tall.
    static let firstBaseline: CGFloat = {
        let field = configured(NSTokenField())
        field.frame = NSRect(x: 0, y: 0, width: 300, height: lineHeight)
        field.layoutSubtreeIfNeeded()
        return field.firstBaselineOffsetFromTop
    }()

    /// Writes the tokens into the field only when they changed from outside it (a suggestion's +),
    /// never echoing back what the field itself just reported: setting `objectValue` while the
    /// person types restarts editing, reports a change, and round and round (the hang on typing).
    func updateNSView(_ field: NSTokenField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard tokens != coordinator.reported else { return }
        coordinator.applying = true
        field.objectValue = tokens.map(Box.init) + (typed.isEmpty ? [] : [typed])
        coordinator.reported = tokens
        coordinator.applying = false
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: NSTokenField, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        let titles = tokens.map(\.title) + (typed.isEmpty ? [] : [typed])
        return CGSize(width: width, height: Self.height(of: titles, width: width, font: field.font))
    }

    static let style: NSTokenField.TokenStyle = .squared

    /// One line of the field (a token's height and its insets), measured on a cell of its own.
    static let lineHeight: CGFloat = height(of: ["M"], width: 1000, font: nil)

    /// The height the field needs for `titles` at `width`, measured on a cell of its own.
    /// Never the live field's cell: measuring that while someone types makes AppKit validate
    /// the editing (it sets the field's objectValue), which invalidates the layout SwiftUI is
    /// in the middle of, so it measures again, and again (the beach ball on typing in To:).
    static func height(of titles: [String], width: CGFloat, font: NSFont?) -> CGFloat {
        let cell = NSTokenFieldCell(textCell: "")
        cell.font = font ?? .systemFont(ofSize: NSFont.systemFontSize)
        cell.tokenStyle = Self.style
        cell.wraps = true
        cell.isScrollable = false
        cell.objectValue = titles
        return max(22, cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)).height.rounded(.up))
    }

    final class Coordinator: NSObject, NSTokenFieldDelegate {
        var parent: TokenField
        /// The tokens the field last reported (or was given), so updates don't echo them back.
        var reported: [InviteTokens.Token] = []
        /// True while updateNSView writes the field: its change notifications are ours, not typing.
        var applying = false
        init(_ parent: TokenField) { self.parent = parent }

        /// A keystroke: what's typed comes from the field editor's text (each token is one
        /// attachment character in it). The field's objectValue is read only when the number
        /// of tokens changed: reading it validates the editing, which redraws the completion
        /// list and the field (the blink on every key).
        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTokenField, !applying else { return }
            guard let text = field.currentEditor()?.string else { return sync(field) }
            let count = text.reduce(0) { $1 == "\u{FFFC}" ? $0 + 1 : $0 }
            if count != reported.count { sync(field, tokens: count) }
            let typed = text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespaces)
            if typed != parent.typed { parent.typed = typed }
        }

        func controlTextDidEndEditing(_ note: Notification) { sync(note.object as? NSTokenField) }

        /// The field's tokens (the first `tokens` of them while someone is typing the next one,
        /// which the field also reports as a token) and leftover text into the bindings.
        func sync(_ field: NSTokenField?, tokens count: Int? = nil) {
            guard let field, !applying else { return }
            let values = field.objectValue as? [Any] ?? []
            var tokens = values.compactMap { ($0 as? Box)?.token }
            if let count { tokens = Array(tokens.prefix(count)) }
            reported = tokens
            if tokens != parent.tokens { parent.tokens = tokens }
            if count == nil {
                let typed = values.compactMap { $0 as? String }.joined(separator: ",")
                if typed != parent.typed { parent.typed = typed }
            }
        }

        func tokenField(_ field: NSTokenField, representedObjectForEditing editingString: String) -> Any? {
            InviteTokens.token(for: editingString, suggestions: parent.suggestions).map(Box.init)
        }

        func tokenField(_ field: NSTokenField, displayStringForRepresentedObject object: Any) -> String? {
            (object as? Box)?.token.title ?? object as? String
        }

        func tokenField(_ field: NSTokenField, editingStringForRepresentedObject object: Any) -> String? {
            switch (object as? Box)?.token {
            case .email(let e)?: e
            case .person(let e, let name)?: "\(name) <\(e)>"
            case .agent(_, let name)?: name
            case nil: object as? String
            }
        }

        /// Mail's completions: "Zora Quill <zora@example.com>", nothing preselected so typing on
        /// an address that isn't a suggestion never turns into someone else's.
        func tokenField(_ field: NSTokenField, completionsForSubstring substring: String, indexOfToken: Int,
                        indexOfSelectedItem: UnsafeMutablePointer<Int>?) -> [Any]? {
            let completions = InviteTokens.completions(for: substring, suggestions: parent.suggestions)
            indexOfSelectedItem?.pointee = completions.isEmpty ? -1 : 0
            return completions
        }

        func tokenField(_ field: NSTokenField, hasMenuForRepresentedObject object: Any) -> Bool { false }
    }
}
