import Foundation
import SkipFuse
import SwiftUI
import WxCore

/// Settings, as on the iPhone: a page for each part (General, Lists, Appearance, Notifications,
/// Agents, Account), then Support. Each choice is a WxCore setting, shared with your other devices,
/// with the iPhone's words (WxCore SettingOptions).
struct SettingsScreen: View {
    let session: Session
    let signOut: () -> Void

    var body: some View {
        let _ = session.version
        let colors = session.colors
        Form {
            Section {
                page("General", "gearshape") { GeneralSettings(session: session) }
                page("Lists", "list.bullet") { ListSettings(session: session) }
                page("Appearance", "face.smiling") { AppearanceSettings(session: session) }
                page("Notifications", "bell") { NotificationSettings(session: session) }
                if !session.isGuest { page("Agents", "person") { AgentsScreen(session: session) } }
                page("Account", "person.crop.circle") { AccountSettings(session: session, signOut: signOut) }
            }
            .themedRow(session)
            Section("Support") {
                NavigationLink(DiagnosticReport.title) { DiagnosticScreen(session: session) }
                Link(SignInText.privacy, destination: URL(string: SignInText.privacyURL)!)
                Link(SignInText.terms, destination: URL(string: SignInText.termsURL)!)
            }
            .themedRow(session)
            .foregroundStyle(Color(css: colors.fgPrimary))
        }
        .settingsPage(session)
        .navigationTitle("Settings")
    }

    func page<Destination: View>(_ title: String, _ icon: String, @ViewBuilder _ destination: @escaping () -> Destination) -> some View {
        NavigationLink {
            destination()
        } label: {
            HStack(spacing: 16) {
                Image(systemName: icon).foregroundStyle(Color(css: session.colors.solidBase)).frame(width: 24)
                Text(title)
            }
        }
    }
}

/// A choice from WxCore's SettingOptions, read from the store and written as it changes.
struct SettingPicker: View {
    let session: Session
    let title: String
    let key: String
    let options: [SettingOptions.Option]

    var body: some View {
        let _ = session.version
        Picker(title, selection: Binding(get: { session.setting(key) }, set: { session.setSetting(key, $0) })) {
            ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
        }
        // The choice in grey, as on the iPhone; switches keep the accent.
        .tint(Color(css: session.colors.fgSecondary))
    }
}

struct SettingToggle: View {
    let session: Session
    let title: String
    let key: String

    var body: some View {
        let _ = session.version
        Toggle(title, isOn: Binding(get: { session.setting(key) != "false" }, set: { session.setSetting(key, $0 ? "true" : "false") }))
    }
}

struct GeneralSettings: View {
    let session: Session

    var body: some View {
        Form {
            Section {
                SettingPicker(session: session, title: "Add to", key: "new_todo_position", options: SettingOptions.newTodos)
                SettingToggle(session: session, title: "Suggest dates as I type", key: "smart_dates")
            } header: { Text("New to-dos") } footer: { Text("Try “Call Sam tomorrow at 5pm”.") }
            .themedRow(session)
            Section("Calendar") {
                SettingPicker(session: session, title: "Week starts on", key: "start_week", options: SettingOptions.weekStart)
            }
            .themedRow(session)
        }
        .settingsPage(session)
        .navigationTitle("General")
    }
}

struct ListSettings: View {
    let session: Session

    var body: some View {
        Form {
            Section {
                ForEach(Store.SmartList.allCases, id: \.rawValue) { kind in
                    SettingPicker(session: session, title: kind.title, key: "smart_list." + kind.rawValue, options: SettingOptions.smartList)
                }
                SettingPicker(session: session, title: TrashWords.title, key: TrashWords.setting, options: SettingOptions.smartList)
            } header: { Text("Show in sidebar") } footer: { Text("Automatic shows a list only when there's something in it.") }
            .themedRow(session)
        }
        .settingsPage(session)
        .navigationTitle("Lists")
    }
}

/// Mode, then the themes as small cards drawn in their own colours, then the completion sound.
/// The font is the phone's own (docs/android.md), so there's no font choice.
struct AppearanceSettings: View {
    let session: Session

    var body: some View {
        let _ = session.version
        let appearance = session.appearance
        let dark = session.colors.dark
        let rows = stride(from: 0, to: Theme.all.count, by: 2).map { Array(Theme.all[$0..<min($0 + 2, Theme.all.count)]) }
        Form {
            Section("Appearance") {
                SettingPicker(session: session, title: "Mode", key: "appearance", options: SettingOptions.appearance)
            }
            .themedRow(session)
            Section("Theme") {
                VStack(spacing: 12) {
                    ForEach(rows, id: \.first!.name) { pair in
                        HStack(spacing: 12) {
                            ForEach(pair, id: \.name) { theme in
                                ThemeCard(theme: theme, dark: dark, selected: theme.name == appearance.theme.name)
                                    .onTapGesture { session.chooseTheme(theme.name) }
                            }
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .themedRow(session)
            Section("Sound") {
                SettingToggle(session: session, title: "Completion sound", key: "sounds")
                Button("Preview sound") { session.playCompletionSound() }.settingsButton(session)
            }
            .themedRow(session)
        }
        .settingsPage(session)
        .navigationTitle("Appearance")
    }
}

/// A theme in its own colours: its background, a raised row with a box and a line, its accent.
struct ThemeCard: View {
    let theme: Theme
    let dark: Bool
    let selected: Bool

    var body: some View {
        let c = theme.set(dark: dark).colors
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 4).fill(Color(css: c.solidBase)).frame(width: 16, height: 16)
                RoundedRectangle(cornerRadius: 3).fill(Color(css: c.fgSecondary)).frame(height: 6)
            }
            .padding(10)
            .background(Color(css: c.bgRaised))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(theme.name).font(.subheadline).fontWeight(.semibold).foregroundStyle(Color(css: c.fgPrimary))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(css: c.bgBase))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(css: selected ? c.solidBase : c.borderBase), lineWidth: selected ? 3 : 1))
    }
}

/// Email, what it's about, and the calendar feed. Push notifications aren't on Android yet.
struct NotificationSettings: View {
    let session: Session
    @State var feed: String?
    @State var problem: String?

    var body: some View {
        Form {
            Section {
                SettingToggle(session: session, title: "Email me when I’m away", key: "email_notifications")
            } header: { Text("Delivery") } footer: { Text("Email arrives only when Wxnderlist is closed on all devices.") }
            .themedRow(session)
            Section {
                SettingToggle(session: session, title: "Reminders", key: "notify_reminders")
                SettingToggle(session: session, title: "Comments and mentions", key: "notify_comments")
                SettingToggle(session: session, title: "Shared list activity", key: "notify_activity")
            } header: { Text("Notify me about") }
            .themedRow(session)
            Section {
                if let feed {
                    Text(feed).font(.footnote).foregroundStyle(.secondary)
                    ShareLink(item: feed) { Text("Share Calendar Feed…") }.settingsButton(session)
                } else {
                    Button("Calendar Feed") {
                        problem = nil
                        Task {
                            do { feed = try await session.calendarFeed() } catch { problem = UserFacingError.words(for: error) }
                        }
                    }
                    .settingsButton(session)
                }
            } header: { Text("Calendar") } footer: {
                Text(problem ?? "Dated to-dos appear as all-day events. Making the feed again replaces the previous link.")
            }
            .themedRow(session)
        }
        .settingsPage(session)
        .navigationTitle("Notifications")
    }
}

/// Your picture, name and email; devices; your data; signing out and deleting the account.
struct AccountSettings: View {
    let session: Session
    let signOut: () -> Void
    @State var name = ""
    /// The name when editing began: only a change from it is written.
    @State var nameBefore = ""
    @State var exported: String?
    @State var problem: String?
    @State var deleting = false
    @State var keeping = false
    @State var signingOut = false
    @State var choosingPicture = false
    @State var pickedPicture: URL?
    @State var pickedPictureName: String?
    @State var pickedPictureType: String?

    var body: some View {
        let _ = session.version
        Form {
            Section {
                VStack(spacing: 8) {
                    if session.isGuest {
                        PersonDot(session: session, userID: session.me, idle: nil, size: 72)
                    } else {
                        Button { choosingPicture = true } label: {
                            PersonDot(session: session, userID: session.me, idle: nil, size: 72)
                                .overlay(alignment: .bottomTrailing) {
                                    Image(systemName: "pencil").font(.caption)
                                        .foregroundStyle(Color(css: session.colors.fgPrimary))
                                        .frame(width: 24, height: 24)
                                        .background(Color(css: session.colors.bgRaised))
                                        .clipShape(Circle())
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Change Picture"))
                        .withDocumentPicker(isPresented: $choosingPicture, allowedContentTypes: [.image], selectedDocumentURL: $pickedPicture,
                                            selectedFilename: $pickedPictureName, selectedFileMimeType: $pickedPictureType)
                        .onChange(of: pickedPicture) { _, url in
                            guard let url else { return }
                            session.setPicture(url, type: pickedPictureType)
                            pickedPicture = nil
                        }
                    }
                    TextField("Name", text: $name)
                        .multilineTextAlignment(.center)
                        .font(.title3)
                        .fontWeight(.semibold)
                        .submits { saveName() }
                    if !session.isGuest {
                        Text(session.account.email).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .listRowBackground(Color.clear)
            if session.isGuest {
                Section {
                    Button("Keep Your Lists…") { keeping = true }.settingsButton(session)
                } footer: {
                    Text("Add your email to keep your lists and sign in on other devices.")
                }
                .themedRow(session)
            }
            Section {
                if !session.isGuest { NavigationLink("Emails") { EmailsScreen(session: session) } }
                NavigationLink("Devices") { DevicesScreen(session: session) }
                NavigationLink("Server") { ServerScreen(session: session) }
                if !BlockedPeople.rows(session.store).isEmpty {
                    NavigationLink(BlockedPeople.title) { BlockedPeopleScreen(session: session) }
                }
            }
            .themedRow(session)
            Section {
                if let exported {
                    ShareLink(item: exported) { Text("Share Export…") }.settingsButton(session)
                } else {
                    Button("Export Everything") {
                        problem = nil
                        Task {
                            do { exported = try await session.exportText() } catch { problem = UserFacingError.words(for: error) }
                        }
                    }
                    .settingsButton(session)
                }
                NavigationLink("Import") { ImportScreen(session: session) }
                BackupRow(session: session).settingsButton(session)
            } header: {
                Text("Your Data")
            } footer: {
                if let problem { Text(problem).foregroundStyle(Color(css: session.colors.fgDanger)) }
            }
            .themedRow(session)
            Section {
                Button("Sign Out") { signingOut = true }.settingsButton(session)
                Button("Delete Account…", role: .destructive) { deleting = true }.foregroundStyle(Color(css: session.colors.fgDanger))
            }
            .themedRow(session)
        }
        .settingsPage(session)
        .navigationTitle("Account")
        .onAppear { name = session.myName; nameBefore = name }
        .onDisappear { saveName() }
        // A new name from elsewhere shows, unless you've changed the field.
        .onChange(of: session.myName) { _, new in
            if name == nameBefore { name = new; nameBefore = new }
        }
        .confirmationDialog(session.isGuest ? "Sign out and lose everything?" : "Sign out?", isPresented: $signingOut, titleVisibility: .visible) {
            Button(session.isGuest ? "Sign Out and Lose It" : "Sign Out", role: .destructive) { signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(session.isGuest
                 ? "This account has no email, so there's no way back into it. Add your email first to keep your lists."
                 : "Changes that haven't synced yet are lost, and this device forgets your lists until you sign in again.")
        }
        .sheet(isPresented: $deleting) { DeleteAccountSheet(session: session, signOut: signOut) }
        .sheet(isPresented: $keeping) { KeepAccountSheet(session: session) }
    }

    func saveName() {
        guard name != nameBefore else { return }
        session.renameMe(name)
        nameBefore = name
    }
}

extension View {
    /// A Settings page: the theme's background, with the system's own colours whatever the theme,
    /// as the iPhone's Settings (there blue buttons and green switches; here Android's accent).
    func settingsPage(_ session: Session) -> some View {
        themed(session).tint(Color.accentColor)
    }

    /// A button on a Settings page, in the system's accent (the app's tint is the theme's).
    func settingsButton(_ session: Session) -> some View {
        foregroundStyle(Color.accentColor)
    }
}
