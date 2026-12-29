import Foundation
import SwiftUI
import WxCore

/// Settings ▸ Agents, as on the iPhone (WxCore AgentsDirectory): your agents, and the apps acting as
/// you. Server data, read again after every change while shown.
struct AgentsScreen: View {
    let session: Session
    @State var agents: [Agent]?
    @State var connections: MCPConnections?
    @State var problem: String?

    var body: some View {
        let _ = session.version
        let d = AgentsDirectory(agents: agents, connections: connections)
        List {
            Section {
                if agents == nil && problem == nil { Text("Loading…").foregroundStyle(.secondary) }
                ForEach(d.agents) { a in
                    NavigationLink {
                        AgentScreen(session: session, agentID: a.id)
                    } label: {
                        AgentLabel(session: session, name: a.name, line: d.used(a), color: a.color)
                    }
                }
                NavigationLink(AgentsDirectory.add) { AddAgentScreen(session: session) }
            } header: {
                Text(AgentsDirectory.agentsTitle)
            } footer: {
                Text(AgentsDirectory.agentsNote)
            }
            .themedRow(session)
            if !d.apps.isEmpty {
                Section {
                    ForEach(d.apps) { app in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name)
                            Text(AgentsDirectory.line(app)).font(.caption).foregroundStyle(.secondary)
                        }
                        .contextMenu {
                            Button("Disconnect App", role: .destructive) { act { try await session.engine.disconnectMCP(app.id) } }
                        }
                    }
                } header: {
                    Text(AgentsDirectory.connectedApps)
                } footer: {
                    Text(AgentsDirectory.connectedAppsNote)
                }
                .themedRow(session)
            }
            if let problem {
                Section { Text(problem).foregroundStyle(Color(css: session.colors.fgDanger)) }.themedRow(session)
            }
        }
        .settingsPage(session)
        .navigationTitle("Agents")
        .task(id: session.version) { await load() }
    }

    func load() async {
        do {
            agents = try await session.engine.agents(server: session.account.server)
            connections = try? await session.engine.mcpConnections()
            problem = nil
        } catch {
            problem = "Needs a connection to the server."
        }
    }

    func act(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work(); await load() } catch { problem = UserFacingError.words(for: error) }
        }
    }
}

/// An agent's or app's row: its colour, name and a line under it.
struct AgentLabel: View {
    let session: Session
    let name: String
    let line: String
    var color: AgentColor = .violet

    var body: some View {
        HStack(spacing: 10) {
            AgentDot(session: session, color: color, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// An agent's colour (its hexagon on the iPhone), as a dot.
/// An agent's face, as on the other apps (WxCore AgentAvatar): a rounded hexagon in its colour with
/// two eyes, on a 20 grid. `status`: its work on the to-do this is for (the eyes' shape). The eyes
/// stay still here.
struct AgentDot: View {
    let session: Session
    let color: AgentColor
    var size: CGFloat = 24
    var chosen = false
    var status: AgentWorkStatus? = nil

    var body: some View {
        let dark = session.colors.dark
        let s = size / 20
        ZStack(alignment: .topLeading) {
            AgentHexagon().fill(Color(css: color.hex(dark: dark)))
                .frame(width: size, height: size)
            ForEach(Array(AgentAvatar.stillEyes(status).enumerated()), id: \.offset) { _, eye in
                let r = eye.rect
                RoundedRectangle(cornerRadius: eye.radius * s)
                    .fill(Color(css: AgentColor.eyesHex(dark: dark)))
                    .frame(width: r.width * s, height: r.height * s)
                    .offset(x: r.x * s, y: r.y * s)
            }
        }
        .frame(width: size, height: size)
        .overlay(AgentHexagon().stroke(chosen ? Color(css: session.colors.fgPrimary) : Color.clear, lineWidth: 2.5).padding(-3))
    }
}

/// Add Agent: its name. Its page then has the prompt that sets it up, and the lists it works on.
struct AddAgentScreen: View {
    let session: Session
    /// From a list's Share sheet: once made, its page asks to add it there.
    var addingTo: AgentPlace? = nil
    @State var name = ""
    @State var problem: String?
    /// The agent just made: this screen becomes its page, so back goes to Agents, as on the iPhone.
    @State var made: String?

    var body: some View {
        if let made {
            AgentScreen(session: session, agentID: made, changing: addingTo)
        } else {
            form
        }
    }

    var form: some View {
        Form {
            Section {
                TextField("Name (like Claude)", text: $name)
            } footer: {
                if let problem { Text(problem).foregroundStyle(Color(css: session.colors.fgDanger)) } else { Text(AgentSetup.next) }
            }
            .themedRow(session)
            Section {
                Button(AgentsDirectory.add) { add() }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .themedRow(session)
        }
        .settingsPage(session)
        .navigationTitle(AgentsDirectory.add)
    }

    func add() {
        problem = nil
        let name = name.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                let agent = try await session.engine.createAgent(name: name, assistant: nil).agent
                await session.coordinator.nudge()
                made = agent.id
            } catch {
                problem = UserFacingError.words(for: error)
            }
        }
    }
}

/// One agent: its name, whose work it takes, its colour, where it works, how it signs in,
/// its setup prompt (and a token, shown once), and Delete Agent.
struct AgentScreen: View {
    let session: Session
    let agentID: String
    @State var agent: Agent?
    @State var connections: MCPConnections?
    @State var name = ""
    /// The name when editing began: only a change from it is written.
    @State var nameBefore = ""
    /// A token just made: shown only on this visit.
    @State var token: String?
    @State var problem: String?
    @State var deleting = false
    /// The prompt was copied on this visit.
    @State var copied = false
    /// The list or folder asked about: adding it there, or taking it off.
    @State var changing: AgentPlace?
    @State var revoking: Agent.SignIn?
    @Environment(\.dismiss) var dismiss

    /// Its lists and folders, each with an ×, then + and a menu of where it could be. Both ask first.
    @ViewBuilder func places(_ agent: Agent) -> some View {
        let on = (try? session.store.places(ofAgent: agent.id, me: session.me)) ?? []
        let free = (try? session.store.placesToAdd(agent: agent.id, me: session.me)) ?? []
        Section {
            if on.isEmpty { Text(AgentSetup.nowhere) }
            ForEach(on) { place in
                HStack(spacing: 12) {
                    Text(place.title).lineLimit(1)
                    Spacer()
                    Button { changing = place } label: { Image(systemName: "xmark").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Remove \(agent.name) from \(place.title)"))
                }
            }
            if free.isEmpty {
                Text(AgentSetup.nothingToAdd).foregroundStyle(.secondary)
            } else {
                Menu {
                    ForEach(free) { place in Button(place.title) { changing = place } }
                } label: { Text(AgentSetup.addPlace + "…") }
            }
        } header: {
            Text(AgentSetup.places)
        } footer: {
            Text(AgentSetup.placesNote)
        }
        .themedRow(session)
    }

    var body: some View {
        let _ = session.version
        Form {
            if let agent {
                let d = AgentsDirectory(agents: nil, connections: connections)
                Section {
                    HStack(spacing: 12) {
                        AgentDot(session: session, color: agent.color, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            TextField("Name", text: $name).font(.headline).submits { rename(agent) }
                            Text("Agent · \(d.used(agent))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .themedRow(session)
                Section {
                    Text(AgentSetup.note)
                    if let prompt = agent.codePrompt {
                        Button { UIPasteboard.general.string = prompt; copied = true } label: {
                            Text(copied ? "Copied" : AgentSetup.copy).fontWeight(.semibold).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        Text(prompt).font(.caption).monospaced().lineLimit(8)
                        // It changes here the moment `wx` signs in as it.
                        let connected = d.isConnected(agent)
                        Text(connected ? AgentSetup.connected : AgentSetup.waiting(agent.name))
                            .font(.footnote).foregroundStyle(connected ? Color.green : Color.secondary)
                    }
                    if let token {
                        Text(token).font(.footnote).monospaced()
                        Button("Copy the Token") { UIPasteboard.general.string = token }
                        Text("Shown only now: it goes when you leave this page. Anyone with it can act as \(agent.name).").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Button("It can't sign in? Make a token instead") {
                            act { token = try await session.engine.agentToken(agent.id).token }
                        }
                    }
                } header: {
                    Text(AgentSetup.title(agent.name))
                }
                .themedRow(session)
                places(agent)
                Section("Assignments") {
                    Picker("Accept tasks from", selection: Binding(get: { agent.pickupFrom }, set: { from in
                        act { try await session.engine.setAgentPickup(agent.id, from: from) }
                    })) {
                        Text("You").tag(Agent.PickupFrom.owner)
                        Text("Anyone in its lists").tag(Agent.PickupFrom.anyone)
                    }
                    HStack(spacing: 6) {
                        Text("Agent color")
                        Spacer()
                        ForEach(AgentColor.allCases, id: \.self) { color in
                            Button {
                                act { try await session.engine.setAgentColor(agent.id, color) }
                            } label: {
                                AgentDot(session: session, color: color, chosen: color == agent.color)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(color.name))
                        }
                    }
                }
                .themedRow(session)
                Section("Sign-in methods") {
                    let apps = d.connections(signedInAs: agent.id)
                    if agent.signIns.isEmpty && apps.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
                    ForEach(agent.signIns) { s in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.name)
                            Text(AgentsDirectory.used(s.lastUsedAt)).font(.caption).foregroundStyle(.secondary)
                        }
                        .contextMenu { Button("Revoke", role: .destructive) { revoking = s } }
                    }
                    ForEach(apps) { c in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.name)
                            Text(AgentsDirectory.used(c.lastUsedAt)).font(.caption).foregroundStyle(.secondary)
                        }
                        .contextMenu { Button("Disconnect", role: .destructive) { act { try await session.engine.disconnectMCP(c.id) } } }
                    }
                }
                .themedRow(session)
                Section {
                    Button("Delete Agent…", role: .destructive) { deleting = true }
                }
                .themedRow(session)
            } else if problem == nil {
                Text("Loading…").foregroundStyle(.secondary).themedRow(session)
            }
            if let problem {
                Section { Text(problem).foregroundStyle(Color(css: session.colors.fgDanger)) }.themedRow(session)
            }
        }
        .settingsPage(session)
        .navigationTitle(agent?.name ?? "Agent")
        .task(id: "\(session.version) \(session.accountVersion)") { await load() }
        .onDisappear { if let agent { rename(agent) } }
        .alert("Delete \(agent?.name ?? "")?", isPresented: $deleting) {
            Button("Delete Agent", role: .destructive) {
                guard let agent else { return }
                Task {
                    do { try await session.engine.deleteAgent(agent.id); dismiss() } catch { problem = UserFacingError.words(for: error) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It leaves every list it's on, and everything signed in as it stops working. Its comments stay.")
        }
        .alert(changing?.membershipID == nil ? "Add \(agent?.name ?? "")?" : "Remove \(agent?.name ?? "")?", isPresented: Binding(get: { changing != nil }, set: { if !$0 { changing = nil } })) {
            // Taken before the tap, as below.
            let place = changing
            Button(place?.membershipID == nil ? "Add" : "Remove", role: place?.membershipID == nil ? nil : .destructive) {
                guard let place else { return }
                act { if place.membershipID == nil { try await session.engine.addAgent(agentID, to: place.target) } else { try await session.engine.removeAgent(from: place) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let place = changing {
                Text(place.membershipID == nil ? AgentsDirectory.question(add: agent?.name ?? "", to: place) : AgentsDirectory.question(takeOff: agent?.name ?? "", place))
            }
        }
        .alert("Revoke “\(revoking?.name ?? "")”?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } })) {
            // Taken before the tap: Skip closes the question (which clears it) before it runs the button.
            let signIn = revoking
            Button("Revoke", role: .destructive) {
                guard let agent, let s = signIn else { return }
                act { try await session.engine.signOutAgent(agent.id, signIn: s.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It's signed out right away.")
        }
    }

    func load() async {
        do {
            let all = try await session.engine.agents(server: session.account.server)
            connections = try? await session.engine.mcpConnections()
            let found = all.first { $0.id == agentID }
            // Someone else's new name shows, unless the field has been changed.
            if let found, name == nameBefore { name = found.name; nameBefore = found.name }
            agent = found
            problem = found == nil ? "This agent is gone." : nil
        } catch {
            problem = "Needs a connection to the server."
        }
    }

    func rename(_ agent: Agent) {
        let new = name.trimmingCharacters(in: .whitespaces)
        guard !new.isEmpty, new != nameBefore else { return }
        nameBefore = new
        act { try await session.engine.renameAgent(agent, to: new) }
    }

    func act(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work(); await load() } catch { problem = UserFacingError.words(for: error) }
        }
    }
}
