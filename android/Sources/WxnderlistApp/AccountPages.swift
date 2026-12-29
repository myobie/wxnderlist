import Foundation
import SwiftUI
import WxCore
#if SKIP
import androidx.compose.runtime.Composable
#endif

/// Settings ▸ Account ▸ Emails: every email on the account. Each signs in, and invitations to any find you.
struct EmailsScreen: View {
    let session: Session
    @State var emails: AccountEmails?
    @State var removing: String?
    @State var adding = false
    @State var message: String?

    var body: some View {
        let _ = session.version
        Form {
            Section {
                ForEach(emails?.emails ?? [AccountEmails.Email(email: session.account.email, main: true)]) { email in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(email.email).lineLimit(1)
                            if email.main { Text("Primary").font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if emails?.canRemove == true {
                            Button("Remove") { removing = email.email }.settingsButton(session)
                                .accessibilityLabel(Text("Remove \(email.email)"))
                        }
                    }
                }
                if emails?.canAdd == true { Button("Add Email") { adding = true }.settingsButton(session) }
            } footer: {
                Text(message ?? "Each one signs you in. Emails from Wxnderlist go to the primary one. Remove the primary one and the next becomes primary.")
            }
            .themedRow(session)
        }
        .settingsPage(session)
        .navigationTitle("Emails")
        .task(id: session.version) { await load() }
        .alert("Remove \(removing ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            // Taken before the tap: Skip closes the question (which clears it) before it runs the button.
            let email = removing
            Button("Remove", role: .destructive) { if let email { remove(email) } }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("It won't sign you in any more, and invitations sent to it won't find you.")
        }
        .sheet(isPresented: $adding) { AddEmailSheet(session: session) }
    }

    func load() async {
        if let fresh = try? await session.engine.accountEmails(), fresh != emails { emails = fresh }
    }

    func remove(_ email: String) {
        removing = nil
        Task {
            do {
                try await session.engine.removeAccountEmail(email)
                message = "\(email) is off your account."
                await load()
            } catch {
                message = UserFacingError.words(for: error)
            }
        }
    }
}

/// Add Email: the server emails it a link, which adds it.
struct AddEmailSheet: View {
    let session: Session
    @State var email = ""
    @State var message: String?
    /// A server that doesn't send email (development) says the link itself.
    @State var devLink: String?
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let ready = InviteTokens.looksLikeEmail(email.trimmingCharacters(in: .whitespaces))
        NavigationStack {
            Form {
                Section {
                    TextField("Email", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submits { if ready { send() } }
                    Button("Email Me a Link") { send() }
                        .disabled(!ready)
                        .foregroundStyle(ready ? Color.accentColor : Color(css: session.colors.fgTertiary))
                } footer: {
                    Text(message ?? "We'll email it a link. Open the link to add the email to your account (it works for a day). Then it signs you in too, and invitations sent to it find you.")
                }
                .themedRow(session)
                if let devLink, let url = URL(string: session.account.server + devLink) {
                    Section { Link("Open the link here", destination: url) }.themedRow(session)
                }
            }
            .settingsPage(session)
            .navigationTitle("Add Email")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.settingsButton(session) } }
        }
    }

    func send() {
        let address = email.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                devLink = try await session.engine.addAccountEmail(address)
                message = "We sent a link to \(address). Open it to add it to your account (it works for a day)."
                email = ""
            } catch {
                devLink = nil
                message = UserFacingError.words(for: error)
            }
        }
    }
}

/// Settings ▸ Devices: where this account is signed in (this one first), another one, and what's happened to the account.
struct DevicesScreen: View {
    let session: Session
    @State var devices: [Device]?
    @State var problem: String?

    var body: some View {
        let _ = session.version
        List {
            Section {
                if devices == nil && problem == nil { Text("Loading…").foregroundStyle(.secondary) }
                ForEach(devices ?? [], id: \.id) { d in
                    if d.current {
                        row(d.name, "This device")
                    } else {
                        NavigationLink { DeviceScreen(session: session, device: d) } label: { row(d.name, d.lastUsed()) }
                    }
                }
                if let problem { Text(problem).foregroundStyle(.secondary) }
            } header: {
                Text("Signed in on")
            }
            .themedRow(session)
            Section {
                NavigationLink("Add a Device") { AddDeviceScreen(session: session) }
                NavigationLink("Recent Sign-ins") { RecentSignInsScreen(session: session) }
            }
            .themedRow(session)
        }
        .settingsPage(session)
        .navigationTitle("Devices")
        .onAppear { Task { await load() } }
        .task(id: session.version) { await load() }
    }

    func row(_ name: String, _ line: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
            Text(line).font(.caption).foregroundStyle(.secondary)
        }
    }

    func load() async {
        do {
            devices = Device.listed(try await session.engine.devices())
            problem = nil
        } catch {
            if devices == nil, !Task.isCancelled { problem = "Needs a connection to the server." }
        }
    }
}

/// One of your other devices.
struct DeviceScreen: View {
    let session: Session
    let device: Device
    @State var asking = false
    @State var problem: String?
    @Environment(\.dismiss) var dismiss

    var body: some View {
        Form {
            Section {
                LabeledContent("Last used", value: device.lastUsed())
                if let since = device.createdAt { LabeledContent("Signed in", value: since.shortTimestamp) }
            }
            .themedRow(session)
            Section {
                Button("Sign Out", role: .destructive) { asking = true }
            } footer: {
                if let problem { Text(problem).foregroundStyle(Color(css: session.colors.fgDanger)) }
            }
            .themedRow(session)
        }
        .settingsPage(session)
        .navigationTitle(device.name)
        .navigationBarTitleDisplayMode(.inline)
        .alert("Sign out “\(device.name)”?", isPresented: $asking) {
            Button("Sign Out", role: .destructive) {
                Task {
                    do { try await session.engine.revokeDevice(device.id); dismiss() } catch { problem = UserFacingError.words(for: error) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("That device stops syncing right away and has to sign in again.")
        }
    }
}

/// What's happened to your account, newest first.
struct RecentSignInsScreen: View {
    let session: Session
    @State var events: [SecurityEvent]?
    @State var problem: String?

    var body: some View {
        let _ = session.version
        List {
            Section {
                if events == nil { Text(problem ?? "Loading…").foregroundStyle(.secondary) }
                ForEach(events ?? []) { event in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.text)
                        Text(event.createdAt.shortTimestamp).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Devices unused for 90 days are signed out automatically. If you don't recognize one, sign it out.")
            }
            .themedRow(session)
        }
        .settingsPage(session)
        .navigationTitle("Recent Sign-ins")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: session.version) {
            do { events = try await session.engine.securityEvents() } catch { if !Task.isCancelled { problem = "Needs a connection to the server." } }
        }
    }
}

/// Add a Device: a link to sign in there, as a QR code and to share, and a code. One use ends them all.
struct AddDeviceScreen: View {
    let session: Session
    @State var made: NewDevice?
    @State var problem: String?
    @State var asking = false

    var body: some View {
        Form {
            Section {
                if let link = made?.link {
                    HStack {
                        Spacer()
                        QRCode(text: link)
                        Spacer()
                    }
                    .padding(.vertical, 8)
                    ShareLink(item: link) { Text("Share the Link…") }.settingsButton(session)
                }
                if let made {
                    HStack {
                        Text("Code")
                        Spacer()
                        Text(made.code).font(.title3).fontWeight(.semibold).monospaced()
                    }
                }
                if let problem { Text(problem).foregroundStyle(Color(css: session.colors.fgDanger)) }
                Button(asking ? "Making a Link…" : "Make a New Link") { Task { await ask() } }.settingsButton(session).disabled(asking)
            } footer: {
                if made?.link != nil {
                    Text("Scan it with the other device's camera, or open the link there. Or sign in there with \(session.account.email) and the code. It signs in to your account. It can be used once and expires after 15 minutes.")
                } else if made != nil {
                    Text("On the other device, sign in with \(session.account.email) and enter the code. It can be used once and expires after 15 minutes.")
                } else {
                    Text("Sign in on another phone, tablet or computer with a QR code or a link.")
                }
            }
            .themedRow(session)
        }
        .settingsPage(session)
        .navigationTitle("Add a Device")
        .navigationBarTitleDisplayMode(.inline)
        .task { if made == nil { await ask() } }
    }

    func ask() async {
        asking = true
        defer { asking = false }
        do {
            made = try await session.engine.addDevice()
            problem = nil
        } catch {
            made = nil
            problem = UserFacingError.words(for: error)
        }
    }
}

/// A QR code drawn on this device (`Skip/WxQRCode.kt`), black on white whatever the theme: cameras need it.
struct QRCode: View {
    let text: String

    var body: some View {
        #if os(Android)
        ComposeView { QRCodeComposer(text: text) }
            .frame(width: 220, height: 220)
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
            .accessibilityLabel(Text("QR code of the sign-in link"))
        #else
        Text(text)
        #endif
    }
}

#if SKIP
struct QRCodeComposer: ContentComposer {
    let text: String

    @Composable func Compose(context: ComposeContext) {
        WxQRCode(text, context.modifier)
    }
}
#endif

/// The server you're signed in to, and changing to another.
struct ServerScreen: View {
    let session: Session
    @State var switching = false

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Address")
                    Text(session.account.server).font(.footnote).foregroundStyle(.secondary)
                }
                Button("Sign In to Another Server…") { switching = true }.settingsButton(session)
            } footer: {
                Text("Self-hosting? Sign in to your own server. This device forgets its lists (changes it hasn't synced yet are lost) and signs in fresh.")
            }
            .themedRow(session)
        }
        .settingsPage(session)
        .navigationTitle("Server")
        .alert("Sign in to another server?", isPresented: $switching) {
            Button("Sign Out and Switch", role: .destructive) { AppModel.shared.signOut(toAnotherServer: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(session.isGuest
                 ? "This account has no email, so there's no way back into it: its lists are lost. Add your email first to keep them."
                 : "This device forgets your lists here; anything not synced yet is lost.")
        }
    }
}

/// Who you've blocked, each with Unblock.
struct BlockedPeopleScreen: View {
    let session: Session

    var body: some View {
        let _ = session.version
        let rows = BlockedPeople.rows(session.store)
        Form {
            Section {
                if rows.isEmpty { Text(BlockedPeople.empty).foregroundStyle(.secondary) }
                ForEach(rows) { row in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name)
                            if let email = row.email { Text(email).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Button(BlockedPeople.unblock) { session.unblock(row.id) }.settingsButton(session)
                            .accessibilityLabel(Text("Unblock \(row.name)"))
                    }
                }
            } footer: {
                Text(BlockedPeople.explanation)
            }
            .themedRow(session)
        }
        .settingsPage(session)
        .navigationTitle(BlockedPeople.title)
    }
}
