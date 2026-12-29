import CoreTransferable
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WxCore

// MARK: - Settings ▸ Import

/// Lists from another app, or a Wxnderlist backup (the Mac's File ▸ Import…
/// and the web's Settings ▸ Import): pick where it's from, then the file(s).
/// The server reads them; the lists arrive with the sync that follows.
struct ImportSection: View {
    @CurrentSession var session
    @State private var sourceID = "todoist"
    @State private var choosing = false
    @State private var importing = false
    /// What the last import brought in, or why it didn't work.
    @State private var result: String?
    /// Microsoft To Do's page on the web, when the server offers it.
    @State private var microsoft: URL?
    @Environment(\.openURL) private var openURL

    var source: ImportSource { ImportSource.all.first { $0.id == sourceID } ?? ImportSource.all[0] }

    var body: some View {
        SettingsCard {
            Picker("From", selection: $sourceID) {
                ForEach(ImportSource.all) { s in Text(s.title).tag(s.id) }
            }
            if importing {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(sourceID == "wxnderlist" ? "Restoring the backup…" : "Importing…").foregroundStyle(.secondary)
                }
            } else {
                Button(source.multiple ? "Choose Files…" : "Choose File…") { choosing = true }
            }
            if let result { Text(result) }
            if let microsoft { Button(MicrosoftImport.button) { openURL(microsoft) } }
        } footer: {
            Text(ImportSource.explanation)
        }
        .task { microsoft = await session.engine.microsoftImport(server: session.account.server) }
        .fileImporter(isPresented: $choosing,
                      allowedContentTypes: source.fileExtensions.compactMap { UTType(filenameExtension: $0) },
                      allowsMultipleSelection: source.multiple) { picked in
            switch picked {
            case .success(let urls) where !urls.isEmpty: Task { await run(source, urls) }
            case .success: break
            case .failure(let error): result = "That import didn't work: \(Session.describe(error))"
            }
        }
    }

    func run(_ source: ImportSource, _ urls: [URL]) async {
        guard let server = URL(string: session.account.server) else { return }
        importing = true
        result = nil
        defer { importing = false }
        // Files from the picker are outside the app: read them only while allowed.
        let opened = urls.map { $0.startAccessingSecurityScopedResource() }
        defer { for (url, ok) in zip(urls, opened) where ok { url.stopAccessingSecurityScopedResource() } }
        do {
            result = try await session.engine.importFiles(source, urls, server: server, token: session.account.token).summary
        } catch {
            result = "That import didn't work: \(Session.describe(error))"
        }
    }
}

// MARK: - Settings ▸ Account ▸ Download Backup

/// Everything you can see, files included, as a .wxbackup file (the Mac's and
/// the web's Backup). Restore it on any server with Import.
struct BackupRow: View {
    @CurrentSession var session
    @State private var file: BackupFile?
    @State private var downloading = false
    @State private var saving = false

    var body: some View {
        Button { Task { await download() } } label: { Label(downloading ? "Downloading…" : "Download Backup", icon: "arrow.down.circle") }
            .tint(.primary)
            .disabled(downloading)
        .fileExporter(isPresented: $saving, item: file, contentTypes: [BackupFile.contentType], defaultFilename: file?.url.lastPathComponent) { outcome in
            if case .failure(let error) = outcome { session.showToast("Couldn't save the backup: \(Session.describe(error))") }
            done()
        } onCancellation: {
            done()
        }
    }

    func download() async {
        guard let server = URL(string: session.account.server) else { return }
        downloading = true
        defer { downloading = false }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(Backup.fileName())
        do {
            let saved = try await Backup.download(server: server, token: session.account.token, to: url)
            if let toast = saved.toast { session.showToast(toast) }
            file = BackupFile(url: url)
            saving = true
        } catch {
            session.showToast("Couldn't download a backup: \(Session.describe(error))")
        }
    }

    /// The downloaded copy goes once it's saved (or not).
    func done() {
        if let url = file?.url { try? FileManager.default.removeItem(at: url) }
        file = nil
    }
}

/// A downloaded backup on disk (it can be gigabytes, so never in memory).
nonisolated struct BackupFile: Transferable, Sendable {
    let url: URL
    static let contentType = UTType(filenameExtension: Backup.fileExtension, conformingTo: .zip) ?? .zip

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: contentType) { (file: BackupFile) in SentTransferredFile(file.url) }
            .suggestedFileName { $0.url.lastPathComponent }  // without one, saving it crashes the app
    }
}

// MARK: - Settings ▸ Agents

/// Settings ▸ Agents while the Settings sheet is open (`AgentsPaneSession`): a token shown once, the
/// confirmations in place, the disclosures and the errors. `Session` holds it while Settings is up and
/// starts a new one when the sheet closes. No alerts or dialogs. The views and the launch automation
/// (ios-check) act through the same methods.
@Observable @MainActor
final class AgentsPaneModel {
    var session = AgentsPaneSession()
    /// The agent acted on last (automation acts on it).
    var lastAgentID: String?

    /// Add Agent: one with this name.
    @discardableResult
    func make(_ name: String, _ app: Session) async -> Agent? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { session.failed(.add, "Give the agent a name."); return nil }
        do {
            let agent = try await app.engine.createAgent(name: name, assistant: nil).agent
            await app.coordinator.nudge()
            session.made(agent.id)
            lastAgentID = agent.id
            return agent
        } catch {
            session.failed(.add, "Couldn't make it: \(Session.describe(error))")
            return nil
        }
    }

    /// The answer to what `session` asks about a list or folder: Add, or Remove.
    func changePlace(_ agent: Agent, _ app: Session) async {
        do {
            switch session.confirming(agent.id) {
            case .addTo(let place)?: try await app.engine.addAgent(agent.id, to: place.target)
            case .takeOff(let place)?: try await app.engine.removeAgent(from: place)
            default: return
            }
            await app.coordinator.nudge()
            session.succeeded(.folder, agent.id)
        } catch { session.failed(.folder, "Couldn't change that: \(Session.describe(error))", agent.id) }
        session.cancel(agent.id)
    }

    func newToken(_ agent: Agent, _ app: Session) async {
        lastAgentID = agent.id
        do {
            session.madeToken(try await app.engine.agentToken(agent.id).token, agent.id)
        } catch { session.failed(.token, "Couldn't make a token: \(Session.describe(error))", agent.id) }
    }

    func signOut(_ agent: Agent, _ signInID: String, _ app: Session) async {
        do {
            try await app.engine.signOutAgent(agent.id, signIn: signInID)
            session.succeeded(.signIn, agent.id)
        } catch { session.failed(.signIn, "Couldn't revoke it: \(Session.describe(error))", agent.id) }
        session.cancel(agent.id)
    }

    /// An app acting as you (or as an agent: `owner` is then the agent's id), disconnected.
    func disconnect(_ connectionID: String, owner: String, _ app: Session) async -> Bool {
        do {
            try await app.engine.disconnectMCP(connectionID)
            session.cancel(owner)
            return true
        } catch {
            session.failed(owner == connectionID ? .app : .signIn, "Couldn't disconnect it: \(Session.describe(error))", owner)
            return false
        }
    }

    func readOnly(_ appID: String, _ app: Session) async {
        do { try await app.engine.removeMCPPermission(.write, from: appID); session.succeeded(.app, appID) }
        catch { session.failed(.app, "Couldn't change it: \(Session.describe(error))", appID) }
    }

    func copyPrompt(_ text: String, _ said: String, _ agentID: String) {
        UIPasteboard.general.string = text
        session.copied(said, agentID)
        // The checks read what was copied, however long they take.
        if Automation.Script.launch != nil { return }
        Task {
            try? await Task.sleep(for: .seconds(2))
            session.forgetCopied(agentID)
        }
    }

    /// True when it's gone.
    func delete(_ agent: Agent, _ app: Session) async -> Bool {
        do {
            try await app.engine.deleteAgent(agent.id)
            session.removed(agent.id)
            return true
        } catch {
            session.failed(.delete, "Couldn't delete it: \(Session.describe(error))", agent.id)
            return false
        }
    }
}

/// An app's logo on a tile, or an agent's face: its hexagon in its colour, eyes still (as on the Mac and the web).
struct AgentIcon: View {
    @CurrentSession var session
    let agent: Bool
    let name: String
    var size: CGFloat = 30
    var color: AgentColor = .violet

    var body: some View {
        if agent {
            AgentFaceView(color: color, status: nil, size: size, dark: session.swatch.dark)
        } else {
            Group {
                if let logo = AgentsDirectory.logo(app: name) {
                    LogoMark(logo: logo, size: size * 0.6)
                } else {
                    WxImage(AppLogo.other, size: size * 0.75)
                }
            }
            .foregroundStyle(.primary)
            .frame(width: size, height: size).background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: size / 4, style: .continuous))
        }
    }
}

/// An app's logo with its mark this large, in the colour of what it's on.
struct LogoMark: View {
    let logo: AppLogo
    var size: CGFloat

    var body: some View {
        Image(decorative: logo.asset).resizable().frame(width: logo.width(mark: size), height: logo.width(mark: size)).frame(width: size, height: size)
    }
}

extension ConnectAssistant {
    /// Its segment: the logo, then its name. A segment shows words or an image, so this is an image of both.
    @MainActor var segment: Image {
        let words = HStack(spacing: 5) {
            if let logo { LogoMark(logo: logo, size: 13) }
            Text(name).font(.system(size: 13, weight: .medium))
        }
        let renderer = ImageRenderer(content: words)
        renderer.scale = 3
        return Image(uiImage: (renderer.uiImage ?? UIImage()).withRenderingMode(.alwaysTemplate))
    }
}

/// Settings ▸ Agents, as on the Mac and the web: Apps acting as you (signed in as you) with Connect App,
/// then Agents (yours) with Add Agent.
struct AgentsView: View {
    @CurrentSession var session
    var pane: AgentsPaneModel { session.agentsPane }
    @State private var agents: [Agent]?
    @State private var connections: MCPConnections?
    @State private var error: String?

    var body: some View {
        let d = AgentsDirectory(agents: agents, connections: connections)
        List {
            SettingsCard {
                ForEach(d.apps) { app in
                    NavigationLink(value: SettingsPage.app(app.id)) { row(agent: false, app.name, AgentsDirectory.access(app)) }
                }
                NavigationLink(value: SettingsPage.connectApp) { Label(AgentsDirectory.connect, icon: "plus") }
                    .accessibilityIdentifier("connect-app")
            } header: { Text(AgentsDirectory.connectedApps) } footer: { Text(AgentsDirectory.connectedAppsNote) }
            SettingsCard {
                ForEach(d.agents) { a in
                    NavigationLink(value: SettingsPage.agent(a.id)) { row(agent: true, a.name, d.used(a), color: a.color) }
                }
                NavigationLink(value: SettingsPage.addAgent) { Label(AgentsDirectory.add, icon: "plus") }
                    .accessibilityIdentifier("add-agent")
            } header: { Text(AgentsDirectory.agentsTitle) } footer: { Text(AgentsDirectory.agentsNote) }
            if let error { SettingsCard { Text(error).foregroundStyle(.red) } }
        }
        // Server data: refetched on each change while shown.
        .task(id: session.version) { await load() }
        // `wx` signed in, an app connected: the server says so.
        .onReceive(NotificationCenter.default.publisher(for: .wxAccountChanged).receive(on: RunLoop.main)) { _ in Task { await load() } }
        .refreshable { await load() }
    }

    func row(agent: Bool, _ name: String, _ line: String, color: AgentColor = .violet) -> some View {
        HStack(spacing: 10) {
            AgentIcon(agent: agent, name: name, color: color)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(line).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    func load() async {
        do {
            agents = try await session.engine.agents(server: session.account.server)
            connections = try? await session.engine.mcpConnections()
            error = nil
        } catch { self.error = "Needs a connection to the server." }
    }
}

/// Connect App: which app, then its three steps.
struct ConnectAppView: View {
    @CurrentSession var session
    var pane: AgentsPaneModel { session.agentsPane }
    @State private var address: String?
    @State private var error: String?

    var body: some View {
        let app = pane.session.connecting
        Form {
            SettingsCard {
                Picker("App", selection: Binding(get: { app }, set: { pane.session.connect($0) })) {
                    ForEach(ConnectAssistant.allCases, id: \.self) { $0.segment.accessibilityLabel($0.name).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            } footer: { Text(ConnectAssistant.note) }
            ForEach(Array(app.steps.enumerated()), id: \.offset) { i, step in
                SettingsCard {
                    if i == 0 {
                        HStack {
                            Text(address ?? error ?? "…").font(.footnote.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                                .accessibilityIdentifier("connector-address")
                            Spacer()
                            Button { UIPasteboard.general.string = address; session.showToast(.done("Copied", message: "Copied the address")) } label: { Label("Copy", icon: "doc.on.doc") }
                                .buttonStyle(.borderless).disabled(address == nil)
                        }
                    }
                    if let text = step.text { Text(text).font(.subheadline).foregroundStyle(.secondary) }
                    if i == 1, let open = app.open, let url = URL(string: open.url) {
                        Link(destination: url) {
                            HStack {
                                if let logo = app.logo { LogoMark(logo: logo, size: 16) }
                                Text(open.title); Spacer(); Image(icon: "arrow.up.right")
                            }
                        }
                    }
                } header: {
                    HStack(spacing: 10) {
                        Text("\(i + 1)").foregroundStyle(Color.accentColor)
                        Text(step.title).foregroundStyle(Color.primary)
                    }
                    .font(.headline).textCase(nil)
                }
            }
        }
        .task(id: session.version) {
            do { address = try await session.engine.mcpConnections().url; error = nil } catch { self.error = "Needs a connection to the server." }
        }
    }
}

/// Add Agent: a name. Its page then has the prompt that sets it up, and the lists it works on.
struct AddAgentView: View {
    @CurrentSession var session
    var pane: AgentsPaneModel { session.agentsPane }
    /// From a list's Share sheet: this screen becomes the new agent's page (Settings goes to it by its path),
    /// which asks first whether to add it to that list.
    var from: AgentPlace?
    @State private var made: String?
    @State private var name = ""

    var body: some View {
        if let made { AgentView(agentID: made, from: from) } else { form }
    }

    var form: some View {
        Form {
            SettingsCard {
                TextField("Name (like Claude)", text: $name).accessibilityIdentifier("new-agent-name")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let failed = pane.session.error(.add) { Text(failed).foregroundStyle(.red).accessibilityIdentifier("agent-add-error") }
                    Text(AgentSetup.next)
                }
            }
            Button(AgentsDirectory.add) {
                Task {
                    if let agent = await pane.make(name, session) {
                        if from != nil { made = agent.id } else { session.settingsPath = [.agents, .agent(agent.id)] }
                    }
                }
            }
        }
    }
}

/// A connected app: when it was added, what it may do, and Disconnect App.
struct AgentAppView: View {
    @CurrentSession var session
    var pane: AgentsPaneModel { session.agentsPane }
    @Environment(\.dismiss) var dismiss
    let appID: String
    @State private var app: MCPConnections.App?

    var body: some View {
        Form {
            if let app {
                SettingsCard {
                    HStack(spacing: 12) {
                        AgentIcon(agent: false, name: app.name, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name).font(.headline)
                            Text(AgentsDirectory.line(app)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                SettingsCard {
                    // Writing comes back only by connecting again (the app asks for it).
                    Picker("Access", selection: Binding(get: { app.canWrite }, set: { write in if !write, app.canWrite { Task { await pane.readOnly(app.id, session); await load() } } })) {
                        if app.canWrite { Text("Read and write").tag(true) }
                        Text("Read only").tag(false)
                    }
                    if let failed = pane.session.error(.app, app.id) { Text(failed).font(.footnote).foregroundStyle(.red) }
                } header: { Text("Account access") } footer: { Text(AgentsDirectory.accessNote(app)) }
                SettingsCard {
                    if pane.session.confirming(app.id) == .disconnect {
                        Text("Disconnect \(app.name)? It stops working until you connect it again.").font(.footnote)
                        Button("Disconnect App", role: .destructive) { Task { if await pane.disconnect(app.id, owner: app.id, session) { dismiss() } } }
                        Button("Cancel") { pane.session.cancel(app.id) }
                    } else {
                        Button("Disconnect App…", role: .destructive) { pane.session.ask(.disconnect, app.id) }
                    }
                }
            }
        }
        .task(id: session.version) { await load() }
    }

    func load() async { app = AgentsDirectory(agents: nil, connections: try? await session.engine.mcpConnections()).app(appID) }
}

/// One agent: its name, the prompt that sets it up (a token if it can't sign in), its lists and folders,
/// whose work it takes, what's connected as it, and Delete…. All in the page; no alerts or dialogs.
struct AgentView: View {
    @CurrentSession var session
    var pane: AgentsPaneModel { session.agentsPane }
    @Environment(\.dismiss) var dismiss
    let agentID: String
    /// The list it was made for (New Agent… in Share): that question is at the top, where people see it.
    var from: AgentPlace?
    @State private var agent: Agent?
    @State private var connections: MCPConnections?
    @State private var name = ""
    @State private var loadError: String?

    var body: some View {
        let shown = pane.session.shown(agentID)
        let confirming = pane.session.confirming(agentID)
        Form {
            if let agent {
                let d = AgentsDirectory(agents: nil, connections: connections)
                SettingsCard {
                    HStack(spacing: 12) {
                        AgentIcon(agent: true, name: agent.name, size: 40, color: agent.color)
                        VStack(alignment: .leading, spacing: 2) {
                            TextField("Name", text: $name).font(.headline).onSubmit { rename(agent) }.submitLabel(.done)
                            Text("Agent · \(d.used(agent))").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    failure(.name)
                }
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                if asksFirst(confirming) { SettingsCard { placeQuestion(agent, confirming) } }
                SettingsCard {
                    WholeHeight { Text(AgentSetup.note) }
                    if let prompt = agent.codePrompt {
                        let copied = shown.copied != nil
                        Button { pane.copyPrompt(prompt, "Copied the prompt.", agentID) } label: {
                            HStack(spacing: 8) {
                                WxImage(copied ? "checkmark" : "doc.on.doc", size: .iconMeta).accessibilityHidden(true)
                                Text(copied ? "Copied" : AgentSetup.copy)
                            }
                            .font(.body.weight(.semibold)).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .accessibilityIdentifier("agent-copy-watch-prompt")
                        WholeHeight { Text(prompt).font(.caption.monospaced()).textSelection(.enabled).lineLimit(8).accessibilityIdentifier("agent-watch-prompt") }
                        // It changes here the moment `wx` signs in as it.
                        let connected = d.isConnected(agent)
                        WholeHeight {
                            Text(connected ? AgentSetup.connected : AgentSetup.waiting(agent.name))
                                .font(.footnote).foregroundStyle(connected ? .green : .secondary).accessibilityIdentifier("agent-status")
                        }
                    }
                    if let token = shown.token {
                        Text(token).font(.footnote.monospaced()).textSelection(.enabled).accessibilityIdentifier("agent-token")
                        Button { UIPasteboard.general.string = token; session.showToast(.done("Copied", message: "Copied the token")) } label: { Label("Copy", icon: "doc.on.doc") }
                        Text("Shown only now: it goes when you close Settings. Anyone with it can act as \(agent.name).").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Button("It can't sign in? Make a token instead") { Task { await pane.newToken(agent, session) } }
                            .font(.footnote).accessibilityIdentifier("agent-new-token")
                    }
                    failure(.token)
                } header: { Text(AgentSetup.title(agent.name)) }
                places(agent, confirming)
                SettingsCard("Assignments") {
                    Picker("Accept tasks from", selection: Binding(get: { agent.pickupFrom }, set: { setPickup(agent, $0) })) {
                        Text("You").tag(Agent.PickupFrom.owner)
                        Text("Anyone in its lists").tag(Agent.PickupFrom.anyone)
                    }
                    failure(.pickup)
                    // Its color: everyone sharing a list with it sees its hexagon in it. The chosen one has eyes.
                    HStack(spacing: 2) {
                        Text("Agent color").fixedSize()
                        Spacer(minLength: 8)
                        ForEach(AgentColor.allCases, id: \.self) { color in
                            let chosen = color == agent.color
                            Button { setColor(agent, color) } label: {
                                AgentFaceView(color: color, status: nil, size: 24, dark: session.swatch.dark, showsEyes: chosen)
                                    .padding(3)
                                    .background(chosen ? Color.secondary.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(color.name)
                            .accessibilityAddTraits(chosen ? [.isSelected] : [])
                            .accessibilityIdentifier("agent-color-\(color.rawValue)")
                        }
                    }
                    failure(.color)
                }
                SettingsCard("Sign-in methods") {
                    let apps = d.connections(signedInAs: agent.id)
                    if agent.signIns.isEmpty && apps.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
                    ForEach(agent.signIns) { s in
                        method("key", s.id, s.name, s.lastUsedAt, "Revoke", asks: "Revoke “\(s.name)”? It's signed out right away.") { await pane.signOut(agent, s.id, session) }
                    }
                    ForEach(apps) { c in
                        method("link", c.id, c.name, c.lastUsedAt, "Disconnect", asks: "Disconnect \(c.name)? It stops working until you connect it again.") { _ = await pane.disconnect(c.id, owner: agent.id, session) }
                    }
                    failure(.signIn)
                }
                SettingsCard {
                    if confirming == .delete {
                        Text("Delete \(agent.name)? It leaves every list it's on, and everything signed in as it stops working. Its comments stay.").font(.footnote)
                        Button("Delete Agent", role: .destructive) { Task { if await pane.delete(agent, session) { dismiss() } } }
                        Button("Cancel") { pane.session.cancel(agentID) }
                    } else {
                        Button("Delete Agent…", role: .destructive) { pane.session.ask(.delete, agentID) }
                    }
                    failure(.delete)
                }
            }
            if let loadError { Text(loadError).foregroundStyle(.red) }
        }
        .task(id: session.version) { await load() }
        // `wx` signed in, an app connected: the server says so.
        .onReceive(NotificationCenter.default.publisher(for: .wxAccountChanged).receive(on: RunLoop.main)) { _ in Task { await load() } }
    }

    /// A row under Sign-in methods: what it is, when it was used, and its button, which asks in place.
    @ViewBuilder func method(_ symbol: String, _ id: String, _ name: String, _ used: String?, _ title: String, asks: String, _ run: @escaping () async -> Void) -> some View {
        HStack(spacing: 12) {
            Image(icon: symbol).foregroundStyle(Color.accentColor).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1)
                Text(AgentsDirectory.used(used)).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if pane.session.confirming(agentID) != .signIn(id) {
                Button(title, role: .destructive) { pane.session.ask(.signIn(id), agentID) }.buttonStyle(.borderless).accessibilityLabel("\(title) \(name)")
            }
        }
        if pane.session.confirming(agentID) == .signIn(id) {
            Text(asks).font(.footnote)
            Button(title, role: .destructive) { Task { await run(); await load() } }
            Button("Cancel") { pane.session.cancel(agentID) }
        }
    }

    /// Its lists and folders, each with an ×, then + and a menu of where it could be. Both ask in place first.
    @ViewBuilder func places(_ agent: Agent, _ confirming: AgentsPaneSession.Confirm?) -> some View {
        let _ = session.version
        let on = (try? session.store.places(ofAgent: agent.id, me: session.me)) ?? []
        let free = (try? session.store.placesToAdd(agent: agent.id, me: session.me)) ?? []
        SettingsCard {
            if on.isEmpty { Text(AgentSetup.nowhere) }
            ForEach(on) { place in
                HStack(spacing: 12) {
                    if let emoji = place.emoji { Text(emoji) } else { Image(icon: place.isFolder ? "folder" : "list.bullet").foregroundStyle(.secondary) }
                    Text(place.name).lineLimit(1)
                    Spacer(minLength: 8)
                    Button { pane.session.ask(.takeOff(place), agent.id) } label: {
                        WxImage("xmark", size: .iconMeta).foregroundStyle(.secondary).frame(width: 44, height: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(agent.name) from \(place.title)")
                }
            }
            if free.isEmpty {
                Text(AgentSetup.nothingToAdd).foregroundStyle(.secondary)
            } else {
                Menu {
                    Section { ForEach(free.filter(\.isFolder)) { p in Button(p.title) { pane.session.ask(.addTo(p), agent.id) } } }
                    Section { ForEach(free.filter { !$0.isFolder }) { p in Button(p.title) { pane.session.ask(.addTo(p), agent.id) } } }
                } label: { Label(AgentSetup.addPlace, icon: "plus").frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
                    .accessibilityIdentifier("agent-add-place")
            }
            if !asksFirst(confirming) { placeQuestion(agent, confirming) }
            failure(.folder)
        } header: { Text(AgentSetup.places) } footer: { Text(AgentSetup.placesNote) }
    }

    func asksFirst(_ confirming: AgentsPaneSession.Confirm?) -> Bool { from.map { confirming == .addTo($0) } ?? false }

    @ViewBuilder func placeQuestion(_ agent: Agent, _ confirming: AgentsPaneSession.Confirm?) -> some View {
        switch confirming {
        case .addTo(let place)?:
            Text(AgentsDirectory.question(add: agent.name, to: place)).accessibilityIdentifier("agent-confirm-place")
            Button("Add") { Task { await pane.changePlace(agent, session); await load() } }.fontWeight(.semibold)
            Button("Cancel") { pane.session.cancel(agent.id) }
        case .takeOff(let place)?:
            Text(AgentsDirectory.question(takeOff: agent.name, place)).accessibilityIdentifier("agent-confirm-place")
            Button("Remove", role: .destructive) { Task { await pane.changePlace(agent, session); await load() } }
            Button("Cancel") { pane.session.cancel(agent.id) }
        default: EmptyView()
        }
    }

    /// The control's error, in words under it.
    @ViewBuilder func failure(_ control: AgentsPaneSession.Control) -> some View {
        if let message = pane.session.error(control, agentID) { Text(message).font(.footnote).foregroundStyle(.red) }
    }

    func load() async {
        do {
            let fetched = try await session.engine.agents(server: session.account.server).first { $0.id == agentID }
            if agent?.name != fetched?.name { name = fetched?.name ?? "" }
            agent = fetched
            connections = try? await session.engine.mcpConnections()
            loadError = nil
        } catch { loadError = "Needs a connection to the server." }
    }

    func rename(_ agent: Agent) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != agent.name else { name = agent.name; return }
        Task {
            do { try await session.engine.renameAgent(agent, to: n); await session.coordinator.nudge(); pane.session.succeeded(.name, agentID) }
            catch { pane.session.failed(.name, "Couldn't rename it: \(Session.describe(error))", agentID); name = agent.name }
            await load()
        }
    }

    func setColor(_ agent: Agent, _ color: AgentColor) {
        Task {
            do { try await session.engine.setAgentColor(agent.id, color); await session.coordinator.nudge(); pane.session.succeeded(.color, agentID) }
            catch { pane.session.failed(.color, "Couldn't change it: \(Session.describe(error))", agentID) }
            await load()
        }
    }

    func setPickup(_ agent: Agent, _ from: Agent.PickupFrom) {
        Task {
            do { try await session.engine.setAgentPickup(agent.id, from: from); pane.session.succeeded(.pickup, agentID) }
            catch { pane.session.failed(.pickup, "Couldn't change it: \(Session.describe(error))", agentID) }
            await load()
        }
    }
}
