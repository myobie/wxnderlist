import SwiftUI
import WxCore

/// A page of Settings. `Session.settingsPath` has the ones open, so a fresh launch can draw any of them.
enum SettingsPage: Hashable {
    case general, lists, appearance, notifications, agents, account, support
    /// Under Agents: adding one, and a connected app's or an agent's page (by its id).
    case connectApp, addAgent, app(String), agent(String)

    /// Its name for automation and reports.
    var name: String {
        switch self {
        case .general: "general"
        case .lists: "lists"
        case .appearance: "appearance"
        case .notifications: "notifications"
        case .agents: "agents"
        case .account: "account"
        case .support: "support"
        case .connectApp: "connect-app"
        case .addAgent: "add-agent"
        case .app: "app"
        case .agent: "agent"
        }
    }

    static let named: [SettingsPage] = sections + [.support, .connectApp, .addAgent]

    /// The root's first six rows; Support Us has a card of its own under them.
    static let sections: [SettingsPage] = [.general, .lists, .appearance, .notifications, .agents, .account]

    var title: LocalizedStringKey {
        switch self {
        case .general: "General"
        case .lists: "Lists"
        case .appearance: "Appearance"
        case .notifications: "Notifications"
        case .agents: "Agents"
        case .account: "Account"
        case .support: "Support Us"
        case .connectApp: "Connect App"
        case .addAgent: "Add Agent"
        case .app: "App"
        case .agent: "Agent"
        }
    }

    var symbol: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .lists: "list.bullet"
        case .appearance: "swatchpalette"
        case .notifications: "bell"
        case .agents, .connectApp, .addAgent, .app, .agent: "hexagon"
        case .account: "person.crop.circle"
        case .support: "heart"
        }
    }
}

/// The app's Settings: a page for each part, like the Mac's panes, then Support.
struct SettingsView: View {
    var app: AppState { .instance }
    @CurrentSession var session
    @Environment(\.dismiss) var dismiss
    /// The tips to show, as long as Settings is open. Known once the server and the App Store answered.
    @State private var tips: TipJarStore?
    @State private var tipsKnown = false

    var body: some View {
        let _ = session.version
        NavigationStack(path: Bindable(session).settingsPath) {
            List {
                SettingsCard {
                    ForEach(SettingsPage.sections, id: \.self) { page in
                        NavigationLink(value: page) { Label { Text(page.title) } icon: { WxImage(page.symbol).foregroundStyle(session.swatch.navIcon) } }
                            .accessibilityIdentifier("settings-\(page.name)")
                    }
                }
                if tipsKnown {
                    SettingsCard {
                        NavigationLink(value: SettingsPage.support) {
                            Label { Text(TipJar.page(tips: tips != nil)) } icon: { WxImage(TipJar.symbol(tips: tips != nil)).foregroundStyle(session.swatch.navIcon) }
                        }
                        .accessibilityIdentifier("settings-support")
                    }
                }
                SettingsCard("Support") {
                    Button("Share Diagnostic Report") { Task { await session.openDiagnosticReport() } }
                        .accessibilityIdentifier("diagnostic-report")
                    Link(SignInText.privacy, destination: URL(string: SignInText.privacyURL)!).accessibilityIdentifier("privacy-policy")
                    Link(SignInText.terms, destination: URL(string: SignInText.termsURL)!).accessibilityIdentifier("terms")
                }
            }
            .task {
                // Once: a tip's thank-you stays when you go back and forth.
                guard !tipsKnown else { return }
                tips = await TipJarStore.open(session.engine)
                tipsKnown = true
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem { Button("Done") { dismiss() } } }
            .navigationDestination(for: SettingsPage.self) { page in
                Group {
                    switch page {
                    case .general: GeneralSettings()
                    case .lists: ListSettings()
                    case .appearance: AppearanceSettings()
                    case .notifications: NotificationSettings()
                    case .agents: AgentsView()
                    case .account: AccountSettings()
                    case .support: SupportPage(tips: tips)
                    case .connectApp: ConnectAppView()
                    case .addAgent: AddAgentView()
                    case .app(let id): AgentAppView(appID: id)
                    case .agent(let id): AgentView(agentID: id)
                    }
                }
                .navigationTitle(page == .support ? Text(TipJar.page(tips: tips != nil)) : Text(page.title))
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        // On the whole sheet, not a page or its row: a lazy Form's rows below the fold aren't built, nor their prompts.
        .modifier(DeleteAccountPrompts())
        .modifier(KeepAccountPrompts())
        .sheet(isPresented: Binding(get: { session.diagnosticText != nil }, set: { if !$0 { session.closeDiagnosticReport() } })) {
            DiagnosticReportSheet()
        }
        .confirmationDialog("Sign out and lose everything?", isPresented: Bindable(session).askToLeave, titleVisibility: .visible) {
            Button("Sign Out and Lose It", role: .destructive) { Task { await app.signOut() } }
        } message: {
            Text("This account has no email, so there's no way back into it. Add your email first to keep your lists.")
        }
        // The system's own colours, whatever the theme: blue buttons, grey choices, green switches.
        .tint(nil as Color?)
        // A sheet keeps the light or dark it opened in unless it's told.
        .preferredColorScheme(session.swatch.colorScheme)
    }
}

// MARK: - A setting's control: drawn from the store, written as it's changed

struct SettingPicker: View {
    @CurrentSession var session
    let title: LocalizedStringKey
    let key: String
    let options: [SettingOptions.Option]
    /// A line under the first choice (the theme's own font, then the others).
    var firstApart = false

    var body: some View {
        let _ = session.version
        Picker(title, selection: Binding(get: { (try? session.store.setting(key)) ?? "" }, set: { value in session.perform { try await $0.setSetting(key, value) } })) {
            if firstApart {
                Section { choices(options.prefix(1)) }
                Section { choices(options.dropFirst()) }
            } else {
                choices(options[...])
            }
        }
    }

    func choices(_ options: ArraySlice<SettingOptions.Option>) -> some View {
        ForEach(options, id: \.value) { Text(LocalizedStringKey($0.label)).tag($0.value) }
    }
}

struct SettingToggle: View {
    @CurrentSession var session
    let title: LocalizedStringKey
    let key: String

    var body: some View {
        let _ = session.version
        Toggle(title, isOn: Binding(get: { (try? session.store.setting(key)) == "true" }, set: { on in session.perform { try await $0.setSetting(key, on ? "true" : "false") } }))
    }
}

// MARK: - The pages

struct GeneralSettings: View {
    @CurrentSession var session

    var body: some View {
        let _ = session.version
        Form {
            SettingsCard {
                // The add field is at the top, so new to-dos go there unless you say otherwise.
                SettingPicker(title: "Add to", key: "new_todo_position", options: SettingOptions.newTodos)
                SettingToggle(title: "Suggest dates as I type", key: "smart_dates")
            } header: { Text("New to-dos") } footer: { Text("Try “Call Sam tomorrow at 5pm”.") }
            SettingsCard("Calendar") {
                SettingPicker(title: "Week starts on", key: "start_week", options: SettingOptions.weekStart)
            }
            SettingsCard {
                // This device: Safari's "Add to Wxnderlist" button keeps a snapshot of the page.
                Toggle("Save page snapshots", isOn: Binding(get: { SharedInbox.snapshotsOn }, set: { SharedInbox.snapshotsOn = $0; session.version += 1 }))
            } header: { Text("Safari") } footer: { Text("Keep a copy of each page you capture from Safari.") }
        }
    }
}

struct ListSettings: View {
    @CurrentSession var session

    var body: some View {
        let _ = session.version
        Form {
            SettingsCard {
                ForEach(Store.SmartList.allCases, id: \.self) { kind in
                    // As a Label's icon and words on the other pages (Account, Agents).
                    HStack(spacing: 16) {
                        WxImage(kind.symbol, smartList: true).foregroundStyle(session.swatch.navIcon).accessibilityHidden(true)
                        SettingPicker(title: LocalizedStringKey(kind.title), key: "smart_list.\(kind.rawValue)", options: SettingOptions.smartList)
                    }
                }
                HStack(spacing: 16) {
                    WxImage(TrashWords.symbol).foregroundStyle(session.swatch.navIcon).accessibilityHidden(true)
                    SettingPicker(title: LocalizedStringKey(TrashWords.title), key: TrashWords.setting, options: SettingOptions.smartList)
                }
            } header: { Text("Show in sidebar") } footer: { Text("Automatic shows a list only when there's something in it.") }
        }
    }
}

/// The theme cards in the middle of their settings card, as far from its top and bottom as from
/// its sides (`ThemePreview.phoneGridEdge`), whatever the phone's width.
private struct EvenEdges: ViewModifier {
    func body(content: Content) -> some View { Edges { content } }

    private struct Edges: Layout {
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let width = proposal.width ?? ThemePreview.phoneGridWidth
            return CGSize(width: width, height: subviews[0].sizeThatFits(grid).height + 2 * ThemePreview.phoneGridEdge(in: width))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: grid)
        }

        private var grid: ProposedViewSize { ProposedViewSize(width: ThemePreview.phoneGridWidth, height: nil) }
    }
}

struct AppearanceSettings: View {
    @CurrentSession var session

    var body: some View {
        let _ = session.version
        let appearance = session.appearance
        Form {
            SettingsCard("Appearance") {
                SettingPicker(title: "Mode", key: "appearance", options: SettingOptions.appearance)
                SettingPicker(title: "Font", key: "font", options: SettingOptions.font, firstApart: true)
            }
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(ThemePreview.phone.card.width), spacing: ThemePreview.gridGap), count: 2), spacing: ThemePreview.gridGap) {
                    ForEach(Theme.all) { theme in
                        Button {
                            session.perform { try await $0.chooseTheme(theme.name) }
                            AppIcon.shared.themePicked(theme)
                            if appearance.soundOn { ThemeSoundPlayer.shared.play(theme.sound) }
                        } label: {
                            ThemeCard(theme: theme, fontChoice: appearance.fontChoice, dark: session.swatch.dark, selected: theme.name == appearance.theme.name)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .modifier(EvenEdges())
                .listRowInsets(EdgeInsets())
            }
            AppIconSection(theme: appearance.theme, dark: session.swatch.dark)
            SettingsCard("Sound") {
                SettingToggle(title: "Completion sound", key: "sounds")
                Button("Preview sound") { ThemeSoundPlayer.shared.play(appearance.sound) }
            }
        }
    }
}

struct NotificationSettings: View {
    @CurrentSession var session
    @Environment(\.scenePhase) private var phase
    /// Push notifications on this iPhone (PushSetting): what it does now, and what's left to do.
    @State private var push: (status: PushSetting.Status, action: PushSetting.Action?) = (.connecting, nil)

    var body: some View {
        Form {
            SettingsCard {
                if let action = push.action {
                    Button { Notifications.perform(action, transport: session.transport) } label: {
                        HStack {
                            LabeledContent("Push notifications", value: Notifications.words(push.status))
                            WxImage("chevron.right").foregroundStyle(.tertiary)
                        }
                    }
                    .tint(.primary)
                    .accessibilityHint(Notifications.title(action))
                } else {
                    LabeledContent("Push notifications", value: Notifications.words(push.status))
                }
                SettingToggle(title: "Email me when I’m away", key: "email_notifications")
            } header: { Text("Delivery") } footer: { Text("Email arrives only when Wxnderlist is closed on all devices.") }
            .task { await refreshPush() }
            .onReceive(NotificationCenter.default.publisher(for: .pushDidChange)) { _ in Task { await refreshPush() } }
            .onChange(of: phase) { _, phase in if phase == .active { Task { await refreshPush() } } }
            SettingsCard {
                SettingToggle(title: "Reminders", key: "notify_reminders")
                SettingToggle(title: "Comments and mentions", key: "notify_comments")
                SettingToggle(title: "Shared list activity", key: "notify_activity")
            } header: { Text("Notify me about") } footer: { Text("These choices apply to both push and email.") }
            SettingsCard("Badge") {
                SettingPicker(title: "App badge", key: "badge", options: SettingOptions.badge)
            }
            SettingsCard {
                Button("Subscribe in Calendar", icon: "calendar") { Task { await subscribe() } }
            } header: { Text("Calendar") } footer: { Text("Dated to-dos appear as all-day events. Subscribing again replaces the previous link.") }
        }
    }

    func refreshPush() async {
        let transport = session.transport
        push = PushSetting.state(permission: await Notifications.permission(), serverOn: await transport.pushOn,
                                 wanted: PushSetting.wanted, registered: await transport.pushRegistered, failure: Notifications.pushFailure)
    }

    func subscribe() async {
        do {
            let url = try await session.engine.calendarFeedURL()
            guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
            parts.scheme = "webcal"
            if let webcal = parts.url { await UIApplication.shared.open(webcal) }
        } catch { session.showToast(Session.describe(error)) }
    }
}
