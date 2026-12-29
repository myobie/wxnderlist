import Foundation
import SwiftUI
import WxCore

/// Sharing a list or shared folder, as on the iPhone (WxCore SharingSheet): the people, each with a page
/// of their own; inviting; the invitations nobody has used yet; the invite link; and Stop Sharing or Leave.
struct ShareSheet: View {
    let session: Session
    let target: InviteTarget
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            ShareForm(session: session, target: target, done: { dismiss() })
        }
    }
}

struct ShareForm: View {
    let session: Session
    let target: InviteTarget
    let done: () -> Void
    /// The invite link, once the server has said (server data, not synced).
    @State var link: InviteLink?
    @State var linkKnown = false
    @State var linkBusy = false
    @State var problem: String?
    /// My agents, and invitations emailed to people with no account who haven't joined (server data).
    @State var agents: [Agent] = []
    @State var waiting: [EmailedInvitation] = []
    /// Who was just emailed an invitation.
    @State var emailed: String?
    @State var confirming: Confirming?
    /// New Agent… opened Add Agent, in this sheet.
    @State var makingAgent = false

    enum Confirming: Equatable { case remove(SharingSheet.Row), stop, leave(String), resetLink }

    /// Whose members show: the shared folder's for a list in one.
    var membersTarget: InviteTarget {
        if case .list(let id) = target, let folder = session.list(id)?.sharedFolderID { return .folder(folder) }
        return target
    }

    var body: some View {
        let _ = session.version
        let on = Set(((try? session.store.sharingMembers(membersTarget)) ?? []).map(\.userID))
        let toAdd = agents.filter { !on.contains($0.id) }
        let sheet = session.sharingSheet(target, hasLink: link != nil)
        let title = session.sharingTitle(target)
        Form {
            Section {
                ForEach(sheet.rows) { row in
                    if row.hasMenu || row.reportable {
                        NavigationLink { PersonSharingScreen(session: session, target: membersTarget, membershipID: row.id) } label: { person(row) }
                    } else {
                        person(row)
                    }
                }
                if sheet.adding == .people {
                    NavigationLink { InvitePeopleScreen(session: session, target: target, agents: agents, emailed: { emailed = $0 }) } label: { adding("Invite People") }
                }
                // Your agents that aren't on it, and a new one.
                if sheet.addsAgents {
                    if toAdd.isEmpty {
                        NavigationLink { AddAgentScreen(session: session, addingTo: AgentPlace(target: target, title: title ?? "")) } label: { adding("Add an Agent") }
                    } else {
                        Menu {
                            ForEach(toAdd) { agent in Button(agent.name) { add(agent.id) } }
                            Button("New Agent…") { makingAgent = true }
                        } label: { adding("Add an Agent") }
                    }
                }
            } header: {
                Text(sheet.heading)
            } footer: {
                if sheet.throughFolder, let folder = session.sharingTitle(membersTarget) {
                    Text("Shared through the folder “\(folder)”. Its people change there.")
                } else if let words = emailed ?? sheet.note {
                    Text(words)
                }
            }
            .themedRow(session)
            if !waiting.isEmpty {
                Section("Waiting to join") {
                    ForEach(waiting) { invitation in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(invitation.email).lineLimit(1)
                            if invitation.canCancel {
                                Button("Cancel Invitation") { cancel(invitation) }.font(.subheadline).settingsButton(session)
                            }
                        }
                    }
                }
                .themedRow(session)
            }
            if sheet.managesLink { linkSection.themedRow(session) }
            if sheet.ending == .stopSharing {
                Section { Button("Stop Sharing", role: .destructive) { confirming = .stop } }.themedRow(session)
            }
            if case .leave(let id)? = sheet.ending {
                Section { Button(sheet.subject == .folder ? "Leave Folder" : "Leave List", role: .destructive) { confirming = .leave(id) } }.themedRow(session)
            }
        }
        .settingsPage(session)
        .navigationDestination(isPresented: $makingAgent) { AddAgentScreen(session: session, addingTo: AgentPlace(target: target, title: title ?? "")) }
        .navigationTitle(title ?? sheet.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { done() }.settingsButton(session).fontWeight(.semibold) } }
        // Deleted, or you were removed.
        .onChange(of: title == nil) { _, gone in if gone { done() } }
        .alert(question(title ?? ""), isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            // Taken before the tap: Skip closes the question (which clears it) before it runs the button.
            let asked = confirming
            Button(answer, role: .destructive) { act(asked) }
            Button("Cancel", role: .cancel) { confirming = nil }
        } message: {
            Text(explanation(sheet))
        }
        .task(id: session.version) { await load(sheet) }
        .task(id: emailed ?? "") { await load(sheet) }
    }

    func person(_ row: SharingSheet.Row) -> some View {
        HStack(spacing: 12) {
            if let agent = session.store.agentFace(for: row.userID) {
                AgentDot(session: session, color: agent.color, size: 36)
            } else {
                PersonDot(session: session, userID: row.userID, idle: nil, size: 36)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).lineLimit(1)
                Text(row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if row.isMe { Text("You").foregroundStyle(.secondary) }
        }
    }

    func adding(_ title: String) -> some View {
        HStack(spacing: 12) {
            WxImage("plus", size: 20).foregroundStyle(Color.accentColor).frame(width: 36, height: 36)
                .background(Circle().fill(Color(css: session.colors.fillBase)))
            Text(title).foregroundStyle(Color(css: session.colors.fgPrimary))
        }
    }

    @ViewBuilder var linkSection: some View {
        Section {
            if let current = link {
                Picker("People Who Join Can", selection: Binding(get: { current.role }, set: { role in change { try await $0.setInviteLinkRole(current.id, role: role) } })) {
                    ForEach(SharingSheet.linkRoles + (SharingSheet.linkRoles.contains(current.role) ? [] : [current.role]), id: \.self) { Text(SharingSheet.verb($0)).tag($0) }
                }
                .tint(Color(css: session.colors.fgSecondary))
                .disabled(linkBusy)
                ShareLink(item: current.url) { Text("Share Invite Link…") }.settingsButton(session)
                Button("Copy Link") { UIPasteboard.general.string = current.url }.settingsButton(session)
                Button("Reset Link…") { confirming = .resetLink }.settingsButton(session).disabled(linkBusy)
                Button("Turn Off Link") { change { try await $0.turnOffInviteLink(current.id); return nil } }.settingsButton(session).disabled(linkBusy)
            } else if linkKnown {
                Button("Make Invite Link") { let target = target; change { try await $0.makeInviteLink(target, role: "viewer") } }
                    .settingsButton(session).disabled(linkBusy)
            } else if problem == nil {
                Text("Loading…").foregroundStyle(.secondary)
            }
        } header: {
            Text("Link")
        } footer: {
            if let problem {
                Text(problem).foregroundStyle(Color(css: session.colors.fgDanger))
            } else if linkKnown {
                Text(link != nil ? "Anyone with the link can join. Send it in a message or an email." : "Only people you invite can join.")
            }
        }
    }

    // MARK: Server data

    func load(_ sheet: SharingSheet) async {
        if let fetched = try? await session.engine.agents(server: session.account.server), fetched != agents { agents = fetched }
        if sheet.adding == .people, let fetched = try? await session.engine.emailedInvitations(membersTarget), fetched != waiting { waiting = fetched }
        guard sheet.managesLink, !linkBusy else { return }
        do {
            link = try await session.engine.inviteLink(target)
            linkKnown = true
            problem = nil
        } catch {
            if !Task.isCancelled { problem = words(error) }
        }
    }

    func words(_ error: Error) -> String {
        if case SyncEngine.EngineError.offline = error { return "The link needs a connection to the server." }
        return UserFacingError.words(for: error)
    }

    func change(_ work: @escaping @Sendable (SyncEngine) async throws -> InviteLink?) {
        linkBusy = true
        Task {
            do {
                link = try await work(session.engine)
                problem = nil
            } catch {
                problem = words(error)
            }
            linkBusy = false
        }
    }

    func cancel(_ invitation: EmailedInvitation) {
        Task {
            do {
                try await session.engine.cancelEmailedInvitation(invitation.id)
                waiting.removeAll { $0.id == invitation.id }
            } catch {
                problem = words(error)
            }
        }
    }

    func add(_ agent: String) {
        let target = target
        session.perform { try await Inviting.addAgent(agent, to: target, role: "editor", engine: $0) }
    }

    // MARK: Asking first

    func question(_ title: String) -> String {
        switch confirming {
        case .remove(let row)?: row.isPending ? "Cancel the invitation to \(row.name)?" : "Remove \(row.name) from “\(title)”?"
        case .stop?: "Stop sharing “\(title)”?"
        case .leave?: "Leave “\(title)”?"
        case .resetLink?: "Reset the invite link?"
        case nil: ""
        }
    }

    var answer: String {
        switch confirming {
        case .remove(let row)?: row.isPending ? "Cancel Invitation" : "Remove"
        case .stop?: "Stop Sharing"
        case .leave?: "Leave"
        case .resetLink?: "Reset Link"
        case nil: ""
        }
    }

    func explanation(_ sheet: SharingSheet) -> String {
        switch confirming {
        case .remove(let row)?: Inviting.removeMessage(row, folder: sheet.subject == .folder)
        case .stop?: sheet.stopSharingMessage(hasLink: link != nil)
        case .leave?: sheet.subject == .folder ? "You lose access to every list in it." : "You can only come back if someone invites you again."
        case .resetLink?: "The current link stops working and a new one takes its place. People who already joined stay."
        case nil: ""
        }
    }

    func act(_ asked: Confirming?) {
        confirming = nil
        let target = target
        switch asked {
        case .remove(let row)?:
            session.removeMember(row.id, folder: membersTarget.isFolder)
        case .stop?:
            link = nil
            session.perform { try await $0.stopSharing(target) }
        case .leave(let id)?:
            session.removeMember(id, folder: membersTarget.isFolder)
            done()
        case .resetLink?:
            guard let role = link?.role else { return }
            change { try await $0.makeInviteLink(target, role: role) }
        case nil:
            break
        }
    }
}

enum Inviting {
    static func removeMessage(_ row: SharingSheet.Row, folder: Bool) -> String {
        if row.isPending { return "Their invitation goes away. You can invite them again." }
        return "They lose access to \(folder ? "every list in the folder" : "the list"). What they added stays."
    }

    static func addAgent(_ id: String, to target: InviteTarget, role: String, engine: SyncEngine) async throws {
        switch target {
        case .list(let list): try await engine.inviteAgent(id, toList: list, role: InviteTokens.agentRole(role))
        case .folder(let folder): try await engine.inviteAgent(id, toFolder: folder, role: InviteTokens.agentRole(role))
        }
    }

    /// Invites everyone, one by one: who failed and why, and the addresses with no account that were emailed a link.
    static func invite(_ all: [InviteTokens.Token], to target: InviteTarget, role: String, engine: SyncEngine) async
        -> (failed: [(token: InviteTokens.Token, message: String)], emailed: [String]) {
        var failed: [(token: InviteTokens.Token, message: String)] = []
        var emailed: [String] = []
        for token in all {
            do {
                switch token {
                case .agent(let id, _):
                    try await addAgent(id, to: target, role: role, engine: engine)
                case .email(let email), .person(let email, _):
                    guard InviteTokens.looksLikeEmail(email) else { failed.append((token, "“\(email)” isn't an email address.")); continue }
                    switch target {
                    case .list(let list): if case .emailed(let to) = try await engine.invite(email: email, toList: list, role: role) { emailed.append(to) }
                    case .folder(let folder): if case .emailed(let to) = try await engine.inviteToFolder(email: email, folderID: folder, role: role) { emailed.append(to) }
                    }
                }
            } catch {
                failed.append((token, InviteTokens.message(for: token, error: error)))
            }
        }
        return (failed, emailed)
    }
}

/// One person: what they can do, Remove (asks first), Report or Block.
struct PersonSharingScreen: View {
    let session: Session
    let target: InviteTarget
    let membershipID: String
    @State var removing = false
    @State var reporting: Session.Reporting?
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let _ = session.version
        let row = session.sharingSheet(target, hasLink: false).rows.first { $0.id == membershipID }
        Form {
            if let row {
                let email = row.isAgent ? "" : session.user(row.userID)?.email ?? ""
                Section {
                    HStack(spacing: 12) {
                        if let agent = session.store.agentFace(for: row.userID) {
                            AgentDot(session: session, color: agent.color, size: 44)
                        } else {
                            PersonDot(session: session, userID: row.userID, idle: nil, size: 44)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name).font(.headline)
                            Text(email.isEmpty ? row.detail : email).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .themedRow(session)
                if !row.roles.isEmpty {
                    Section {
                        ForEach(row.roles, id: \.self) { role in
                            Button {
                                if role != row.role { session.setRole(row.id, role, folder: target.isFolder) }
                            } label: {
                                HStack {
                                    Text(SharingSheet.menuTitle(role)).foregroundStyle(Color(css: session.colors.fgPrimary))
                                    Spacer()
                                    if role == row.role { WxImage("checkmark", size: 20).foregroundStyle(Color.accentColor) }
                                }
                                .frame(maxWidth: .infinity, minHeight: 32)
                            }
                            .buttonStyle(.plain)
                        }
                    } footer: {
                        if row.isAgent { Text("Agents can edit at most.") }
                    }
                    .themedRow(session)
                }
                if row.removable {
                    Section {
                        Button(row.isPending ? "Cancel Invitation" : target.isFolder ? "Remove from Folder" : "Remove from List", role: .destructive) { removing = true }
                    }
                    .themedRow(session)
                }
                if let prompt = ReportPrompt.person(row.userID, store: session.store, me: session.me) {
                    Section { Button(prompt.menuTitle) { reporting = Session.Reporting(prompt: prompt) }.settingsButton(session) }
                        .themedRow(session)
                }
            }
        }
        .settingsPage(session)
        .navigationTitle(row?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        // Removed, here or elsewhere: back to the sheet.
        .onChange(of: row == nil) { _, gone in if gone { dismiss() } }
        .alert(row.map { $0.isPending ? "Cancel the invitation to \($0.name)?" : "Remove \($0.name)?" } ?? "", isPresented: $removing) {
            Button(row?.isPending == true ? "Cancel Invitation" : "Remove", role: .destructive) { session.removeMember(membershipID, folder: target.isFolder) }
            Button("Keep", role: .cancel) {}
        } message: {
            if let row { Text(Inviting.removeMessage(row, folder: target.isFolder)) }
        }
        .sheet(item: $reporting) { ReportSheet(session: session, prompt: $0.prompt) }
    }
}

/// Invite People: several at once, by email or picked from people you share with and your agents.
struct InvitePeopleScreen: View {
    let session: Session
    let target: InviteTarget
    let agents: [Agent]
    /// Tells the sheet who was emailed an invitation.
    let emailed: (String?) -> Void
    @State var tokens: [InviteTokens.Token] = []
    @State var typed = ""
    @State var role = "editor"
    @State var sending = false
    @State var problems: [String] = []
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let _ = session.version
        let roles = session.sharingSheet(target, hasLink: false).grantable
        let suggestions = (try? session.store.inviteSuggestions(for: target, agents: agents.map(\.user))) ?? []
        let query = typed.trimmingCharacters(in: .whitespaces)
        let matching = Set(InviteTokens.completions(for: query, suggestions: suggestions))
        let offered = query.isEmpty ? suggestions : suggestions.filter { matching.contains(InviteTokens.completion($0)) }
        let ready = !sending && !everyone(suggestions).isEmpty
        Form {
            Section {
                VStack(alignment: .leading, spacing: 0) {
                    // Always here, so the field under it isn't made again as people are added (it would lose the keyboard).
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(tokens, id: \.self) { token in
                            Button { tokens.removeAll { $0 == token } } label: {
                                HStack(spacing: 8) {
                                    Text(token.title).lineLimit(1).foregroundStyle(Color(css: session.colors.fgPrimary))
                                    WxImage("xmark", size: 14).foregroundStyle(Color(css: session.colors.fgSecondary))
                                }
                                .padding(.horizontal, 12).frame(height: 34)
                                .background(Capsule().fill(Color(css: session.colors.fillBase)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("Remove \(token.title)"))
                        }
                    }
                    TextField(tokens.isEmpty ? "Name or email address" : "Add another", text: $typed)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submits { commit(suggestions) }
                        .onChange(of: typed) { _, text in if text.contains(",") || text.contains(";") { commit(suggestions) } }
                        .frame(minHeight: 40)
                        .padding(.top, tokens.isEmpty ? 0 : 6)
                }
                if roles.count > 1 {
                    Picker("They Can", selection: $role) {
                        ForEach(roles, id: \.self) { Text(SharingSheet.verb($0)).tag($0) }
                    }
                    .tint(Color(css: session.colors.fgSecondary))
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(problems, id: \.self) { Text($0).foregroundStyle(Color(css: session.colors.fgDanger)) }
                    if role == "admin", tokens.contains(where: { if case .agent = $0 { true } else { false } }) { Text("Agents join as Can Edit.") }
                }
            }
            .themedRow(session)
            if !offered.isEmpty {
                Section("Suggested") {
                    ForEach(offered) { s in
                        let token = InviteTokens.token(for: s)
                        let added = tokens.contains(token)
                        Button {
                            if added { tokens.removeAll { $0 == token } } else { tokens.append(token); typed = "" }
                        } label: {
                            HStack(spacing: 12) {
                                if let agent = agents.first(where: { $0.id == s.userID }) {
                                    AgentDot(session: session, color: agent.color, size: 36)
                                } else {
                                    PersonDot(session: session, userID: s.userID, idle: nil, size: 36)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.name).foregroundStyle(Color(css: session.colors.fgPrimary)).lineLimit(1)
                                    Text(s.context).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                WxImage(added ? "checkmark" : "plus", size: 20).foregroundStyle(Color.accentColor)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(added ? "Remove \(s.name)" : "Add \(s.name)"))
                    }
                }
                .themedRow(session)
            }
        }
        .settingsPage(session)
        .navigationTitle("Invite People")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(sending ? "Inviting…" : "Invite") { send(suggestions) }
                    .disabled(!ready)
                    .foregroundStyle(ready ? Color.accentColor : Color(css: session.colors.fgTertiary))
                    .fontWeight(.semibold)
            }
        }
        .onAppear { if !roles.contains(role) { role = roles.contains("editor") ? "editor" : roles.first ?? "viewer" } }
    }

    func split(_ suggestions: [InviteSuggestion]) -> [InviteTokens.Token] {
        typed.split(whereSeparator: { $0 == "," || $0 == ";" }).compactMap { InviteTokens.token(for: String($0), suggestions: suggestions) }
    }

    func everyone(_ suggestions: [InviteSuggestion]) -> [InviteTokens.Token] { tokens + split(suggestions).filter { !tokens.contains($0) } }

    /// What's typed becomes one of those invited.
    func commit(_ suggestions: [InviteSuggestion]) {
        tokens = everyone(suggestions)
        typed = ""
    }

    func send(_ suggestions: [InviteSuggestion]) {
        let all = everyone(suggestions), target = target, role = role
        sending = true
        problems = []
        Task {
            let (failed, emailedTo) = await Inviting.invite(all, to: target, role: role, engine: session.engine)
            await session.coordinator.nudge()
            sending = false
            emailed(InviteTokens.emailedNote(emailedTo))
            if failed.isEmpty {
                dismiss()
            } else {
                // Who was invited goes; who wasn't stays, with why.
                tokens = failed.map(\.token)
                typed = ""
                problems = failed.map(\.message)
            }
        }
    }
}

/// Move to Shared Folder's choices: each shared folder the list isn't in, and out of the one it's in.
struct SharedFolderChoices: View {
    let session: Session
    let list: ListRecord

    var body: some View {
        ForEach(session.sharedFolders().filter { $0.id != list.sharedFolderID }, id: \.id) { folder in
            Button(folder.title) { session.askSharedMove(list.id, to: folder.id) }
        }
        if list.sharedFolderID != nil { Button("Out of the Shared Folder") { session.askSharedMove(list.id, to: nil) } }
    }
}
