import AuthenticationServices
import SwiftUI
import WxCore

/// Settings, for someone trying it without an account (docs/guests.md): add an
/// email or Apple ID, and the account and everything in it stay.
struct KeepAccountSection: View {
    @CurrentSession var session
    /// What the last tap on Apple's button asked for.
    @State private var appleAsk: AppleAsk?

    var body: some View {
        @Bindable var session = session
        SettingsCard {
            TextField("Email", text: $session.keepEmail)
                .textContentType(.emailAddress).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Email Me a Code") { Task { await session.requestEmailCode() } }.disabled(session.keepEmail.isEmpty)
        } header: {
            Text("Keep your lists")
        } footer: {
            Text("You're trying it without an account, so your lists are only reachable from this iPhone. Add your email to keep them, share lists and use other devices.")
        }
        .task { await session.reloadSignInOptions() }
        if session.offersApple {
        SettingsCard {
            SignInWithAppleButton(.signIn) { request in
                let ask = AppleAsk(server: session.account.server)
                appleAsk = ask
                request.requestedScopes = [.fullName, .email]
                request.nonce = ask.nonce
            } onCompletion: { result in
                let auth: ASAuthorization
                switch result {
                case .success(let a): auth = a
                case .failure(let error): session.keepProblem = appleSignInProblem(error); return
                }
                guard let credential = auth.credential as? ASAuthorizationAppleIDCredential,
                      let token = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) }) else {
                    session.keepProblem = "Apple didn't send a sign-in token."
                    return
                }
                let code = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
                let name = [credential.fullName?.givenName, credential.fullName?.familyName].compactMap { $0 }.joined(separator: " ")
                let secret = appleAsk?.secret ?? ""
                Task { await session.keep { try await $0.addApple(identityToken: token, secret: secret, code: code, name: name.isEmpty ? nil : name) } }
            }
            .frame(height: 44).clipShape(Capsule()).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
        }
    }
}

/// On the whole Settings screen: a list doesn't build rows that are off screen.
struct KeepAccountPrompts: ViewModifier {
    @CurrentSession var session

    func body(content: Content) -> some View {
        @Bindable var session = session
        content
            .alert("Enter the code from your email", isPresented: Binding(get: { session.keepCodeSent }, set: { if !$0 { session.keepCodeSent = false } })) {
                TextField("123456", text: $session.keepCode).keyboardType(.numberPad).textContentType(.oneTimeCode)
                Button("Keep My Lists") { Task { await session.addEmail() } }
                Button("Cancel", role: .cancel) {}
            } message: { Text(session.keepMessage ?? "We sent a code to \(session.keepEmail).") }
            .alert("That didn't work", isPresented: Binding(get: { session.keepProblem != nil }, set: { if !$0 { session.keepProblem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(session.keepProblem ?? "") }
    }
}

extension Session {
    var user: UserRecord? { _ = version; return (try? store.me()) ?? nil }
    var isGuest: Bool { user?.isGuest ?? false }
    var email: String { user?.email ?? account.email }

    func requestEmailCode() async {
        do {
            let sent = try await engine.requestEmailCode(keepEmail)
            keepCode = sent.devCode ?? ""
            keepMessage = sent.message
            keepCodeSent = true
        } catch { keepProblem = Session.describe(error) }
    }

    func addEmail() async {
        keepCodeSent = false
        let (email, code) = (keepEmail, keepCode)
        await keep { try await $0.addEmail(email, code: code) }
    }

    func keep(_ work: @Sendable (SyncEngine) async throws -> Void) async {
        do {
            try await work(engine)
            var saved = account
            saved.email = email
            try? saved.save()
            keepEmail = ""
            showToast(.done("Your lists are kept.", message: "Your lists are kept. Sign in anywhere with \(email)."))
        } catch { keepProblem = Session.describe(error) }
    }
}

/// What to say when Apple's own sign-in sheet fails (before our server is asked):
/// nil when the person cancelled, else Apple's reason with its error number, so a
/// failure is never silent and can be looked up.
func appleSignInProblem(_ error: Error) -> String? {
    let ns = error as NSError
    if ns.domain == ASAuthorizationError.errorDomain, ns.code == ASAuthorizationError.canceled.rawValue { return nil }
    return "Sign in with Apple didn't work: \(ns.localizedDescription) (\(ns.domain) \(ns.code))"
}
