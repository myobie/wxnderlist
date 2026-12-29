import SwiftUI
import WxCore

// MARK: - Sharing (the same sheet as the Mac's)

/// A list's or shared folder's sharing sheet, on its own: Done in the top bar,
/// swipe down to close. What it shows is WxCore's `SharingSheet`, made from the
/// store; people push to their own page, the link goes through the share sheet.
struct ShareSheetView: View {
    @Environment(\.dismiss) var dismiss
    @CurrentSession var session
    let target: InviteTarget
    @State private var detent: PresentationDetent = .medium

    var body: some View {
        NavigationStack {
            ShareForm(target: target, grow: { detent = .large })
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .reportSheet(session, host: .sharing)
        // An agent made here: what its page showed once (a token) goes with the sheet, as it does with Settings.
        .onDisappear { if !session.showSettings { session.agentsPane = AgentsPaneModel() } }
        .presentationDetents([.medium, .large], selection: $detent)
        // Opaque: at half height the system's glass shows the list behind it as a
        // blurry smudge behind the title and the rows.
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }
}

/// The sheet's two groups: the people (and Invite People), then the link; Stop Sharing or Leave last.
struct ShareForm: View {
    @CurrentSession var session
    @Environment(\.dismiss) var dismiss
    let target: InviteTarget
    /// Full height, for a new agent's page.
    var grow: () -> Void = {}
    /// The invite link: nil while unknown, `.some(nil)` when there's none (server data, not synced).
    @State private var link: InviteLink??
    @State private var linkProblem: String?
    @State private var linkBusy = false
    /// New Agent… opened Add Agent, in this sheet.
    @State private var makingAgent = false
    /// Your agents (server data), for Add an Agent and Invite People's suggestions.
    @State private var agents: [Agent] = []
    @State private var confirming: ShareConfirmation?
    /// Who was just emailed an invitation (they had no account), said under the people (session state, like a toast).
    @State private var emailed: String?
    /// Invitations emailed to people with no account, not used yet (server data, for those who can invite).
    @State private var waiting: [EmailedInvitation] = []

    var body: some View {
        let _ = session.version
        let context = ShareContext(target: target, session: session, agents: agents, hasLink: (link ?? nil) != nil)
        let sheet = context.sheet
        Form {
            if sheet.throughFolder, let folder = context.folder {
                Section {
                    NavigationLink { ShareForm(target: .folder(folder.id), grow: grow) } label: {
                        LabeledContent("Shared through the folder", value: folder.title)
                    }
                }
            }
            Section {
                ForEach(sheet.rows) { row in
                    // A person's page (their role, Remove, Report or Block…): everyone but you.
                    if row.hasMenu || row.reportable {
                        NavigationLink { PersonSharingView(target: context.membersTarget, membershipID: row.id) } label: { SharePersonLabel(row: row) }
                            .swipeActions {
                                if row.removable {
                                    Button(row.isPending ? "Cancel" : "Remove", role: .destructive) { confirming = .remove(row) }
                                }
                            }
                    } else {
                        SharePersonLabel(row: row)
                    }
                }
                switch sheet.adding {
                case .people:
                    NavigationLink { InvitePeopleForm(target: target, agents: agents, emailed: { emailed = $0 }) } label: { ShareAddLabel(title: "Invite People") }
                        .accessibilityIdentifier("invitePeople")
                case .none:
                    EmptyView()
                }
                // Your agents that aren't on it, and a new one (made in Settings ▸ Agents).
                if sheet.addsAgents {
                    let new = {
                        session.agentsPane.session.add(to: AgentPlace(target: target, title: context.title))
                        makingAgent = true
                        grow()
                    }
                    if context.agentsToAdd.isEmpty {
                        Button(action: new) { ShareAddLabel(title: "Add an Agent", icon: "hexagon") }
                            .accessibilityIdentifier("addAgent")
                    } else {
                        Menu {
                            ForEach(context.agentsToAdd) { a in
                                Button(a.name) {
                                    let target = target
                                    session.perform { engine in try await ShareContext.addAgent(a.id, to: target, role: "editor", engine: engine) }
                                }
                            }
                            Divider()
                            Button("New Agent…", action: new)
                        } label: { ShareAddLabel(title: "Add an Agent", icon: "hexagon") }
                            .accessibilityIdentifier("addAgent")
                    }
                }
            } header: {
                Heading(sheet.heading)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let emailed { Text(emailed).accessibilityIdentifier("emailedNote") }
                    if let note = sheet.note { Text(note) }
                }
            }
            if !waiting.isEmpty {
                Section(heading: "Waiting to join") {
                    ForEach(waiting) { invitation in
                        LabeledContent(invitation.email) {
                            if invitation.canCancel {
                                Button("Cancel Invitation") { cancel(invitation, context.membersTarget) }
                                    .accessibilityIdentifier("cancelInvitation")
                            }
                        }
                        .accessibilityIdentifier("waiting")
                    }
                }
            }
            if sheet.managesLink { linkSection }
            switch sheet.ending {
            case .stopSharing?:
                Section { Button("Stop Sharing", role: .destructive) { confirming = .stopSharing } }
            case .leave(let id)?:
                Section { Button(sheet.subject == .folder ? "Leave Folder" : "Leave List", role: .destructive) { confirming = .leave(id) } }
            case nil:
                EmptyView()
            }
        }
        .navigationTitle(sheet.title)
        .navigationDestination(isPresented: $makingAgent) { AddAgentView(from: AgentPlace(target: target, title: context.title)).tint(Color(uiColor: .systemBlue)) }
        .navigationSubtitle(context.title)
        .navigationBarTitleDisplayMode(.inline)
        // The list or folder went away (deleted, or you were removed): nothing to show.
        .onChange(of: context.gone) { _, gone in if gone { dismiss() } }
        .confirmationDialog(confirmTitle(context), isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { c in
            Button(confirmButton(c), role: .destructive) { act(c, context) }
            Button("Cancel", role: .cancel) {}
        } message: { c in
            Text(confirmMessage(c, sheet))
        }
        // Server data: your agents, refetched on each change while open (one made elsewhere appears).
        .task(id: session.version) { if let fetched = try? await session.engine.agents() { agents = fetched } }
        // Who hasn't used their emailed invitation yet: asked again with each change and each invite sent.
        .task(id: "\(session.version) \(emailed ?? "")") {
            guard sheet.adding == .people, let fetched = try? await session.engine.emailedInvitations(context.membersTarget) else { return }
            if fetched != waiting { waiting = fetched }
        }
        // Links aren't synced: while the link shows, ask again every few seconds.
        .task(id: sheet.managesLink) {
            guard sheet.managesLink else { return }
            while !Task.isCancelled {
                if !linkBusy { await loadLink() }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    @ViewBuilder var linkSection: some View {
        Section {
            // No link: one button makes it (then Share and Copy are right there).
            if case .some(nil) = link {
                Button("Make Invite Link") { setAnyoneCanJoin(true) }
                    .disabled(linkBusy)
                    .accessibilityIdentifier("makeLink")
            }
            if let current = link ?? nil {
                Picker("People Who Join Can", selection: Binding(get: { current.role }, set: { role in
                    changeLink { try await $0.setInviteLinkRole(current.id, role: role) }
                })) {
                    ForEach(SharingSheet.linkRoles + (SharingSheet.linkRoles.contains(current.role) ? [] : [current.role]), id: \.self) { role in
                        Text(SharingSheet.verb(role)).tag(role)
                    }
                }
                .pickerStyle(.menu)
                .disabled(linkBusy)
                if let url = URL(string: current.url) {
                    ShareLink(item: url) { Text("Share Invite Link…") }
                }
                Button("Copy Link") { UIPasteboard.general.string = current.url }
                Button("Reset Link…") { confirming = .resetLink }
                    .disabled(linkBusy)
                Button("Turn Off Link") { setAnyoneCanJoin(false) }
                    .disabled(linkBusy)
            }
        } header: {
            HStack(spacing: 6) {
                Heading("Link")
                if link == nil || linkBusy { ProgressView().controlSize(.mini) }
            }
        } footer: {
            if let linkProblem { Text(linkProblem).foregroundStyle(.red) }
            else if (link ?? nil) != nil { Text("Anyone with the link can join. Send it in a message or an email.") }
            else if link != nil { Text("Only people you invite can join.") }
        }
    }

    // MARK: Link (online only)

    /// Cancels an emailed invitation: its link stops working.
    func cancel(_ invitation: EmailedInvitation, _ target: InviteTarget) {
        Task {
            do {
                try await session.engine.cancelEmailedInvitation(invitation.id)
                waiting.removeAll { $0.id == invitation.id }
            } catch {
                linkProblem = UserFacingError.words(for: error)
            }
            if let fetched = try? await session.engine.emailedInvitations(target) { waiting = fetched }
        }
    }

    func loadLink() async {
        do {
            link = .some(try await session.engine.inviteLink(target))
            linkProblem = nil
        } catch {
            linkProblem = ShareContext.linkProblem(error)
        }
    }

    func setAnyoneCanJoin(_ on: Bool) {
        let target = target
        if on {
            changeLink { try await $0.makeInviteLink(target, role: "viewer") }
        } else if let id = (link ?? nil)?.id {
            changeLink { try await $0.turnOffInviteLink(id); return nil }
        }
    }

    func changeLink(_ work: @escaping @Sendable (SyncEngine) async throws -> InviteLink?) {
        let engine = session.engine
        linkBusy = true
        Task {
            do {
                link = .some(try await work(engine))
                linkProblem = nil
            } catch {
                linkProblem = ShareContext.linkProblem(error)
            }
            linkBusy = false
        }
    }

    // MARK: Confirmations

    func confirmTitle(_ context: ShareContext) -> String {
        switch confirming {
        case .remove(let r)?: r.isPending ? "Cancel the invitation to \(r.name)?" : "Remove \(r.name) from “\(context.title)”?"
        case .stopSharing?: "Stop sharing “\(context.title)”?"
        case .leave?: "Leave “\(context.title)”?"
        case .resetLink?: "Reset the invite link?"
        case nil: ""
        }
    }

    func confirmButton(_ c: ShareConfirmation) -> String {
        switch c {
        case .remove(let r): r.isPending ? "Cancel Invitation" : "Remove"
        case .stopSharing: "Stop Sharing"
        case .leave: "Leave"
        case .resetLink: "Reset Link"
        }
    }

    func confirmMessage(_ c: ShareConfirmation, _ sheet: SharingSheet) -> String {
        switch c {
        case .remove(let r): ShareConfirmation.removeMessage(r, subject: sheet.subject)
        case .stopSharing: sheet.stopSharingMessage(hasLink: (link ?? nil) != nil)
        case .leave: "You can only come back if someone invites you again."
        case .resetLink: "The current link stops working and a new one takes its place. People who already joined stay."
        }
    }

    func act(_ c: ShareConfirmation, _ context: ShareContext) {
        let folder = context.membersTarget.isFolder
        switch c {
        case .remove(let r):
            session.perform { engine in if folder { try await engine.removeFolderMembership(r.id) } else { try await engine.removeMembership(r.id) } }
        case .stopSharing:
            let target = target
            link = .some(nil)
            session.perform { try await $0.stopSharing(target) }
        case .leave(let id):
            session.perform { engine in if folder { try await engine.removeFolderMembership(id) } else { try await engine.removeMembership(id) } }
            session.path = []
            dismiss()
        case .resetLink:
            guard let current = link ?? nil else { return }
            let target = target
            changeLink { try await $0.makeInviteLink(target, role: current.role) }
        }
    }
}

enum ShareConfirmation: Identifiable {
    case remove(SharingSheet.Row), stopSharing, leave(String), resetLink
    var id: String {
        switch self {
        case .remove(let r): "remove:" + r.id
        case .stopSharing: "stop"
        case .leave(let id): "leave:" + id
        case .resetLink: "reset"
        }
    }

    static func removeMessage(_ row: SharingSheet.Row, subject: SharingSheet.Subject) -> String {
        if row.isPending { return "Their invitation goes away. You can invite them again." }
        return "They lose access to \(subject == .folder ? "every list in the folder" : "the list"). What they added stays."
    }
}

/// The sheet's inputs, read from the store each time the view draws.
struct ShareContext {
    let target: InviteTarget
    let title: String
    let gone: Bool
    /// The shared folder a list is in (seen through it).
    let folder: SharedFolderRecord?
    let sheet: SharingSheet
    let agentsToAdd: [Agent]

    /// Whose members show: the folder's for a list in a shared folder.
    var membersTarget: InviteTarget { folder.map { .folder($0.id) } ?? target }

    @MainActor init(target: InviteTarget, session: Session, agents: [Agent], hasLink: Bool) {
        self.target = target
        let subject: SharingSheet.Subject
        switch target {
        case .list(let id):
            let list = session.list(id)
            title = list?.displayName ?? ""
            gone = list == nil
            folder = list?.sharedFolderID.flatMap { (try? session.store.fetch(SharedFolderRecord.self, id: $0)) ?? nil }
            subject = .list
        case .folder(let id):
            let f = (try? session.store.fetch(SharedFolderRecord.self, id: id)) ?? nil
            title = f?.title ?? ""
            gone = f == nil
            folder = nil
            subject = .folder
        }
        let members = (try? session.store.sharingMembers(folder.map { .folder($0.id) } ?? target)) ?? []
        let on = Set(members.map(\.userID))
        agentsToAdd = agents.filter { !on.contains($0.id) }
        sheet = SharingSheet.make(me: session.me, subject: subject, members: members,
                                  hasLink: hasLink, throughFolder: folder != nil)
    }

    static func linkProblem(_ error: Error) -> String {
        if case SyncEngine.EngineError.offline = error { return "The link needs a connection to the server." }
        return Session.describe(error)
    }

    static func addAgent(_ id: String, to target: InviteTarget, role: String, engine: SyncEngine) async throws {
        switch target {
        case .list(let l): try await engine.inviteAgent(id, toList: l, role: InviteTokens.agentRole(role))
        case .folder(let f): try await engine.inviteAgent(id, toFolder: f, role: InviteTokens.agentRole(role))
        }
    }
}

/// One person: picture, name, what they can do; You for yourself.
struct SharePersonLabel: View {
    let row: SharingSheet.Row

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(userID: row.userID, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name).lineLimit(1)
                Text(row.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if row.isMe { Text("You").foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The + row after the people: a + where the pictures are.
struct ShareAddLabel: View {
    let title: LocalizedStringKey
    var icon = "plus"

    var body: some View {
        HStack(spacing: 12) {
            WxImage(icon, size: .iconSmall)
                .foregroundStyle(.tint)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color(.tertiarySystemFill)))
            // Not .primary: in a menu or a button that's a shade of its tint.
            Text(title).foregroundStyle(Color.primary)
        }
        // The whole row takes the tap (a menu is only as wide as its label).
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

// MARK: - A person

/// A person's page: their role as an inline picker, Remove at the end. Drawn from the store.
struct PersonSharingView: View {
    @CurrentSession var session
    @Environment(\.dismiss) var dismiss
    let target: InviteTarget
    let membershipID: String
    @State private var removing = false

    var body: some View {
        let _ = session.version
        let members = (try? session.store.sharingMembers(target)) ?? []
        let sheet = SharingSheet.make(me: session.me, subject: target.isFolder ? .folder : .list, members: members)
        let row = sheet.rows.first { $0.id == membershipID }
        let email = row.flatMap { r in ((try? session.store.fetch(UserRecord.self, id: r.userID)) ?? nil)?.email } ?? ""
        Form {
            if let row {
                Section {
                    HStack(spacing: 12) {
                        AvatarView(userID: row.userID, size: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.name).font(.headline)
                            Text(row.isAgent || email.isEmpty ? row.detail : email).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                if !row.roles.isEmpty {
                    Section {
                        Picker("Role", selection: Binding(get: { row.role }, set: { role in
                            guard role != row.role else { return }
                            let folder = target.isFolder
                            session.perform { engine in
                                if folder { try await engine.setRole(folderMembership: row.id, role: role) } else { try await engine.setRole(listMembership: row.id, role: role) }
                            }
                        })) {
                            ForEach(row.roles, id: \.self) { Text(SharingSheet.menuTitle($0)).tag($0) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } footer: {
                        if row.isAgent { Text("Agents can edit at most.") }
                    }
                }
                if row.removable {
                    Section {
                        Button(row.isPending ? "Cancel Invitation" : (target.isFolder ? "Remove from Folder" : "Remove from List"), role: .destructive) { removing = true }
                    }
                }
                if row.reportable, let prompt = ReportPrompt.person(row.userID, store: session.store, me: session.me) {
                    Section {
                        Button(prompt.menuTitle) { session.report(prompt, from: .sharing) }
                            .accessibilityIdentifier("report-person")
                    }
                }
            }
        }
        .navigationTitle(row?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        // Removed (here or elsewhere): back to the sheet.
        .onChange(of: row == nil) { _, gone in if gone { dismiss() } }
        .confirmationDialog(row.map { $0.isPending ? "Cancel the invitation to \($0.name)?" : "Remove \($0.name)?" } ?? "",
                            isPresented: $removing, titleVisibility: .visible) {
            Button(row?.isPending == true ? "Cancel Invitation" : "Remove", role: .destructive) {
                let folder = target.isFolder, id = membershipID
                session.perform { engine in if folder { try await engine.removeFolderMembership(id) } else { try await engine.removeMembership(id) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let row { Text(ShareConfirmation.removeMessage(row, subject: target.isFolder ? .folder : .list)) }
        }
    }
}

// MARK: - Invite People

/// A pushed form: To: with tokens and suggestions, what they can do, Invite in the top bar.
struct InvitePeopleForm: View {
    @CurrentSession var session
    @Environment(\.dismiss) var dismiss
    let target: InviteTarget
    let agents: [Agent]
    /// Tells the share sheet who was emailed an invitation (InviteTokens.emailedNote).
    let emailed: (String?) -> Void
    /// What's being typed (this form's session state).
    @State private var tokens: [InviteTokens.Token] = []
    @State private var typed = ""
    @State private var role = "editor"
    @State private var sending = false
    @State private var problems: [String] = []
    @FocusState private var focused: Bool
    /// One line of To:, a token's height: the empty field and a line of tokens are the same
    /// height, so adding the first token doesn't make the row jump.
    @ScaledMetric(relativeTo: .body) private var line: CGFloat = 30

    var body: some View {
        let _ = session.version
        let members = (try? session.store.sharingMembers(target)) ?? []
        let roles = SharingSheet.make(me: session.me, subject: target.isFolder ? .folder : .list, members: members).grantable
        let suggestions = (try? session.store.inviteSuggestions(for: target, agents: agents.map(\.user))) ?? []
        let query = typed.trimmingCharacters(in: .whitespaces).lowercased()
        // Filtered by what's typed (the iPhone's completions); someone already in To: stays,
        // with a check, so adding them doesn't move the rows under your finger.
        let added = Set(tokens)
        let offered = suggestions.filter { s in
            guard !query.isEmpty else { return true }
            if s.name.lowercased().split(separator: " ").contains(where: { $0.hasPrefix(query) }) || s.name.lowercased().hasPrefix(query) { return true }
            if case .person(let email) = s.kind { return email.lowercased().hasPrefix(query) }
            return false
        }
        Form {
            Section {
                HStack(alignment: .top, spacing: 6) {
                    Text("To:").foregroundStyle(.secondary).frame(height: line)
                    TokenFlow(spacing: 6) {
                        ForEach(tokens, id: \.self) { token in
                            Button { tokens.removeAll { $0 == token } } label: {
                                HStack(spacing: 4) {
                                    Text(token.title).lineLimit(1)
                                    WxImage("xmark", size: .iconMeta).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: line)
                                .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(token.title)")
                        }
                        TextField(tokens.isEmpty ? "Name or email address" : "", text: $typed)
                            .textInputAutocapitalization(.never).keyboardType(.emailAddress).autocorrectionDisabled()
                            .textContentType(.emailAddress)
                            .submitLabel(.next)
                            .focused($focused)
                            .frame(minWidth: 44, minHeight: line)
                            .onSubmit { commit(suggestions); focused = true }
                            .onChange(of: typed) { _, text in if text.contains(",") || text.contains(";") { commit(suggestions) } }
                    }
                }
                Picker("They Can", selection: $role) {
                    ForEach(roles, id: \.self) { Text(SharingSheet.verb($0)).tag($0) }
                }
                .pickerStyle(.menu)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(problems, id: \.self) { Text($0).foregroundStyle(.red) }
                    if role == "admin", tokens.contains(where: { if case .agent = $0 { true } else { false } }) {
                        Text("Agents join as Can Edit.")
                    }
                }
            }
            if !offered.isEmpty {
                Section(heading: "Suggested") {
                    ForEach(offered) { s in
                        let token = InviteTokens.token(for: s)
                        Button {
                            if added.contains(token) { tokens.removeAll { $0 == token } } else { tokens.append(token); typed = "" }
                        } label: {
                            HStack(spacing: 12) {
                                AvatarView(userID: s.userID, size: 30, fallbackName: s.name)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(s.name).foregroundStyle(.primary).lineLimit(1)
                                    Text(s.context).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                WxImage(added.contains(token) ? "checkmark.circle.fill" : "plus.circle.fill").foregroundStyle(.tint)
                            }
                        }
                        .accessibilityLabel(added.contains(token) ? "Remove \(s.name)" : "Add \(s.name)")
                    }
                }
            }
        }
        .navigationTitle("Invite People")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if sending { ProgressView() } else {
                    Button("Invite") { send(suggestions) }
                        .disabled(everyone(suggestions).isEmpty)
                }
            }
        }
        .onAppear {
            focused = true
            if !roles.contains(role) { role = roles.contains("editor") ? "editor" : roles.first ?? "viewer" }
        }
    }

    /// What's typed becomes a token.
    func commit(_ suggestions: [InviteSuggestion]) {
        for part in typed.split(whereSeparator: { $0 == "," || $0 == ";" }) {
            if let token = InviteTokens.token(for: String(part), suggestions: suggestions), !tokens.contains(token) { tokens.append(token) }
        }
        typed = ""
    }

    /// Invites everyone in To:, one by one (Invite, and the checks' "invite"): what failed, with what
    /// to say, and the addresses with no account that were emailed a link instead.
    static func invite(_ all: [InviteTokens.Token], to target: InviteTarget, role: String, engine: SyncEngine) async
        -> (failed: [(token: InviteTokens.Token, message: String)], emailed: [String]) {
        var failed: [(token: InviteTokens.Token, message: String)] = []
        var emailed: [String] = []
        for token in all {
            do {
                switch token {
                case .agent(let id, _): try await ShareContext.addAgent(id, to: target, role: role, engine: engine)
                case .email(let email), .person(let email, _):
                    guard InviteTokens.looksLikeEmail(email) else { failed.append((token, "“\(email)” isn't an email address.")); continue }
                    switch target {
                    case .list(let l): if case .emailed(let to) = try await engine.invite(email: email, toList: l, role: role) { emailed.append(to) }
                    case .folder(let f): if case .emailed(let to) = try await engine.inviteToFolder(email: email, folderID: f, role: role) { emailed.append(to) }
                    }
                }
            } catch {
                failed.append((token, InviteTokens.message(for: token, error: error)))
            }
        }
        return (failed, emailed)
    }

    func everyone(_ suggestions: [InviteSuggestion]) -> [InviteTokens.Token] {
        tokens + typed.split(whereSeparator: { $0 == "," || $0 == ";" }).compactMap { InviteTokens.token(for: String($0), suggestions: suggestions) }
    }

    func send(_ suggestions: [InviteSuggestion]) {
        let all = everyone(suggestions)
        guard !all.isEmpty else { return }
        let engine = session.engine, target = target, role = role
        sending = true
        problems = []
        Task {
            let (failed, emailedTo) = await Self.invite(all, to: target, role: role, engine: engine)
            await session.coordinator.nudge()
            sending = false
            emailed(InviteTokens.emailedNote(emailedTo))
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

/// Lays its children out in lines, wrapping (To:'s tokens, then the text field).
struct TokenFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for (i, size) in zip(row.indices, row.sizes) {
                // The last one in a line (the text field) takes what's left of it.
                let width = i == row.indices.last && i == subviews.count - 1 ? bounds.maxX - x : size.width
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(width: width, height: size.height))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    struct Line { var indices: [Int] = []; var sizes: [CGSize] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    func arrange(width: CGFloat, _ subviews: Subviews) -> [Line] {
        var lines: [Line] = [Line()]
        for (i, view) in subviews.enumerated() {
            // The text field (last) counts at its least width (its minWidth), so it stays on the
            // line of the last token while that has room and takes the rest; its ideal width would
            // push it onto a line of its own and make To: a line taller for nothing.
            let size = i == subviews.count - 1 ? view.sizeThatFits(ProposedViewSize(width: 0, height: nil)) : view.sizeThatFits(.unspecified)
            let fitted = CGSize(width: min(size.width, width), height: size.height)
            if !lines[lines.count - 1].indices.isEmpty && lines[lines.count - 1].width + spacing + fitted.width > width { lines.append(Line()) }
            var line = lines.removeLast()
            line.width += (line.indices.isEmpty ? 0 : spacing) + fitted.width
            line.height = max(line.height, fitted.height)
            line.indices.append(i)
            line.sizes.append(fitted)
            lines.append(line)
        }
        return lines
    }
}
