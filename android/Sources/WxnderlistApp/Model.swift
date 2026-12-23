import Foundation
import Observation
import SkipFuse
import WxCore

/// The signed-in account, in the app's own folder (Android keeps it private to the app, and
/// backups are off in the manifest).
struct Account: Codable {
    var server: String
    var email: String
    var token: String
    var userID: String

    static var directory: URL { URL.applicationSupportDirectory.appendingPathComponent("Wxnderlist") }
    static var storePath: String { directory.appendingPathComponent("store.sqlite").path }
    static var file: URL { directory.appendingPathComponent("account.json") }

    static func load() -> Account? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Account.self, from: data)
    }

    func save() throws {
        try FileManager.default.createDirectory(at: Account.directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Account.file, options: [.atomic])
    }

    static func forget() { try? FileManager.default.removeItem(at: directory) }
}

/// Signed in or not.
@MainActor @Observable final class AppModel {
    var session: Session?

    init() {
        if let account = Account.load() { session = try? Session(account: account) }
    }

    /// Step one: the server emails a code (a development server answers with it).
    func sendCode(server: String, email: String) async throws -> String? {
        guard let url = URL(string: server) else { throw URLError(.badURL) }
        return try await EmailAuth.start(baseURL: url, email: email).devCode
    }

    /// Step two: the code from the email signs in.
    func signIn(server: String, email: String, code: String) async throws {
        guard let url = URL(string: server) else { throw URLError(.badURL) }
        let signedIn = try await EmailAuth.verifyCode(baseURL: url, email: email, code: code, device: "Android")
        let account = Account(server: server, email: email, token: signedIn.session.token, userID: signedIn.session.userID)
        try account.save()
        session = try Session(account: account)
    }

    func signOut() {
        guard let old = session else { return }
        session = nil
        Task {
            await old.coordinator.stop()
            try? await EmailAuth.signOut(baseURL: URL(string: old.account.server)!, token: old.account.token)
        }
        Account.forget()
    }
}

/// One signed-in account: WxCore's store, sync engine and coordinator. `version` ticks on every
/// change to the store, so views read again what they show.
@MainActor @Observable final class Session {
    let account: Account
    let store: Store
    let engine: SyncEngine
    let coordinator: SyncCoordinator
    var version = 0
    var status: SyncCoordinator.Status?
    @ObservationIgnored private var observer: StoreObserver?

    init(account: Account) throws {
        self.account = account
        try FileManager.default.createDirectory(at: Account.directory, withIntermediateDirectories: true)
        store = try Store(path: Account.storePath)
        let transport = SocketTransport(baseURL: URL(string: account.server)!, token: account.token, userID: account.userID)
        engine = try SyncEngine(store: store, transport: transport, userID: account.userID)
        coordinator = SyncCoordinator(engine: engine, transport: transport)
        observer = store.observeChanges { [weak self] _ in
            Task { @MainActor in self?.version += 1 }
        }
        let coordinator = coordinator
        Task {
            await coordinator.onStatus { [weak self] status in
                Task { @MainActor in self?.status = status }
            }
            await coordinator.start()
        }
    }

    func lists() -> [ListRecord] {
        _ = version
        return (try? store.lists()) ?? []
    }

    func tasks(inList listID: String) -> [TaskRecord] {
        _ = version
        return (try? store.tasks(inList: listID)) ?? []
    }

    func setCompleted(_ id: String, _ completed: Bool) {
        perform { try await $0.completeTask(id, completed) }
    }

    func add(_ title: String, to listID: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        perform { _ = try await $0.createTask(listID: listID, title: title) }
    }

    /// A change: written to the store, then synced.
    private func perform(_ edit: @escaping @Sendable (SyncEngine) async throws -> Void) {
        let engine = engine, coordinator = coordinator
        Task {
            try? await edit(engine)
            await coordinator.nudge()
        }
    }
}
