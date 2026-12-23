import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Android)
import Android
#endif

/// The diagnostic report people can send (docs/diagnostics.md): Help ▸ Send Diagnostic Report…
/// on the Mac, Settings ▸ Send Diagnostic Report on the iPhone. The apps fill in `Facts`;
/// `text(from:)` is the whole report, shown first and sent as it was shown.
///
/// What's in it is facts about the app, the device and sync, and counts. Never what anyone
/// wrote: no titles, notes, pages, comments, names, emails, list or file names, or tokens.
/// That's by construction: nothing here holds a string from the store, only numbers, ids,
/// built-in names (themes) and words written here (`DiagnosticLog.describe`).
public enum DiagnosticReport {
    // MARK: What the dialog says (the same on the Mac and the iPhone)

    public static let title = "Send Diagnostic Report"
    /// The menu item (Mac) and the Settings row (iPhone).
    public static let menuTitle = "Send Diagnostic Report…"
    /// True about the report and about what goes with it: the server's email adds the sender's
    /// name, email and account id (Wx.Diagnostics), so whoever runs it can write back.
    public static let intro = "This helps us find problems. It has no titles, notes or other people's names. It's sent with your name and email so we can write back."
    public static let sendButton = "Send"
    public static let copyButton = "Copy Report"
    public static let sentTitle = "Sent"
    public static let failedTitle = "Couldn't send it"
    /// After sending: the code the server gave it, and where to write (the server's own support
    /// address, never one built in: a self-hosted server's people write to whoever runs it).
    public static func sent(code: String, support: String?) -> String {
        if let support { "Sent. If you write to \(support), mention \(code)." } else { "Sent. If you write about it, mention \(code)." }
    }
    /// Under a failure's words: the report is still there to copy, and where to send it (the
    /// address the server's answer gave; without one, whoever runs the server).
    public static func copyInstead(support: String?) -> String {
        if let support { "You can copy the report and email it to \(support) instead." } else { "Copy the report and send it to whoever runs your server." }
    }
    /// The support address in a failed send's answer (`support_email`), when the server gave one.
    public static func support(in error: Error) -> String? { address((error as? ApiError)?.body["support_email"]?.stringValue) }

    static func address(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    /// What a sent report got back: its code, and the server's support address (nil from a server
    /// that doesn't say).
    public struct Receipt: Sendable, Equatable {
        public var code: String
        public var support: String?
        public init(code: String, support: String?) { self.code = code; self.support = support }
        public init?(reply: JSONValue) {
            guard let code = reply["code"]?.stringValue else { return nil }
            self.init(code: code, support: DiagnosticReport.address(reply["support_email"]?.stringValue))
        }
    }

    // MARK: The facts

    public struct Size: Codable, Sendable, Equatable {
        public var width: Int
        public var height: Int
        public init(width: Int, height: Int) { self.width = width; self.height = height }
        public init(_ width: Double, _ height: Double) { self.init(width: Int(width.rounded()), height: Int(height.rounded())) }
    }

    /// What the store holds on this device (counts only).
    public struct Counts: Codable, Sendable, Equatable {
        public var lists: Int
        public var folders: Int
        public var openTodos: Int
        public var completedTodos: Int
        public var subtasks: Int
        public var comments: Int
        public var files: Int

        enum CodingKeys: String, CodingKey {
            case lists, folders, subtasks, comments, files
            case openTodos = "open_todos"
            case completedTodos = "completed_todos"
        }

        public init(lists: Int = 0, folders: Int = 0, openTodos: Int = 0, completedTodos: Int = 0, subtasks: Int = 0, comments: Int = 0, files: Int = 0) {
            self.lists = lists
            self.folders = folders
            self.openTodos = openTodos
            self.completedTodos = completedTodos
            self.subtasks = subtasks
            self.comments = comments
            self.files = files
        }
    }

    /// One of the app's own recent problems (`DiagnosticLog`).
    public struct Problem: Codable, Sendable, Equatable {
        public var at: Date
        /// Where: "sync", "edit", "diagnostic"…
        public var kind: String
        /// What, in words written here (`DiagnosticLog.describe`), never content.
        public var message: String
        public init(at: Date, kind: String, message: String) {
            self.at = at
            self.kind = kind
            self.message = message
        }
    }

    /// Everything the report says. Nil is unknown (said as "unknown"), never empty.
    public struct Facts: Codable, Sendable, Equatable {
        public var generatedAt: Date
        public var appName: String
        public var version: String?
        public var build: String?
        /// "macOS", "iOS".
        public var platform: String
        public var osVersion: String?
        /// "Mac16,8", "iPhone18,1".
        public var deviceModel: String?
        public var locale: String?
        public var timeZone: String?
        /// The server's host only (no path, no token).
        public var serverHost: String?
        public var signedIn: Bool
        /// "person", "agent" or "guest" (nil before the first sync says).
        public var accountKind: String?
        public var accountID: String?
        /// "idle", "syncing", "failed", "offline", "limited".
        public var syncStatus: String?
        public var connected: Bool?
        public var lastSynced: Date?
        public var writesWaiting: Int?
        public var lastSyncError: String?
        public var counts: Counts?
        public var theme: String?
        public var appearance: String?
        public var window: Size?
        public var screen: Size?
        public var problems: [Problem]

        /// As in fixtures/diagnostic_report.json.
        enum CodingKeys: String, CodingKey {
            case version, build, platform, locale, signedIn = "signed_in", counts, theme, appearance, window, screen, problems
            case generatedAt = "generated_at", appName = "app_name", osVersion = "os_version", deviceModel = "device_model"
            case timeZone = "time_zone", serverHost = "server_host", accountKind = "account_kind", accountID = "account_id"
            case syncStatus = "sync_status", connected, lastSynced = "last_synced", writesWaiting = "writes_waiting"
            case lastSyncError = "last_sync_error"
        }

        public init(generatedAt: Date, appName: String = "Wxnderlist", version: String? = nil, build: String? = nil, platform: String,
                    osVersion: String? = nil, deviceModel: String? = nil, locale: String? = nil, timeZone: String? = nil,
                    serverHost: String? = nil, signedIn: Bool = false, accountKind: String? = nil, accountID: String? = nil,
                    syncStatus: String? = nil, connected: Bool? = nil, lastSynced: Date? = nil, writesWaiting: Int? = nil,
                    lastSyncError: String? = nil, counts: Counts? = nil, theme: String? = nil, appearance: String? = nil,
                    window: Size? = nil, screen: Size? = nil, problems: [Problem] = []) {
            self.generatedAt = generatedAt
            self.appName = appName
            self.version = version
            self.build = build
            self.platform = platform
            self.osVersion = osVersion
            self.deviceModel = deviceModel
            self.locale = locale
            self.timeZone = timeZone
            self.serverHost = serverHost
            self.signedIn = signedIn
            self.accountKind = accountKind
            self.accountID = accountID
            self.syncStatus = syncStatus
            self.connected = connected
            self.lastSynced = lastSynced
            self.writesWaiting = writesWaiting
            self.lastSyncError = lastSyncError
            self.counts = counts
            self.theme = theme
            self.appearance = appearance
            self.window = window
            self.screen = screen
            self.problems = problems
        }
    }

    // MARK: The text

    /// The report, as shown and as sent (fixtures/diagnostic_report.json).
    public static func text(from f: Facts) -> String {
        func or(_ value: String?) -> String { value.flatMap { $0.isEmpty ? nil : $0 } ?? "unknown" }
        func yes(_ value: Bool?) -> String { value.map { $0 ? "yes" : "no" } ?? "unknown" }
        func number(_ value: Int?) -> String { value.map(String.init) ?? "unknown" }
        func size(_ value: Size?) -> String { value.map { "\($0.width)x\($0.height)" } ?? "unknown" }

        var app = f.appName
        if let version = f.version { app += " " + version }
        if let build = f.build { app += " (\(build))" }

        var lines = [
            "Wxnderlist diagnostic report",
            "Generated: \(time(f.generatedAt))",
            "",
            "App: \(app)",
            "Platform: \(f.platform)\(f.osVersion.map { " " + $0 } ?? "")",
            "Device: \(or(f.deviceModel))",
            "Locale: \(or(f.locale))",
            "Time zone: \(or(f.timeZone))",
            "",
            "Server: \(or(f.serverHost))",
            "Signed in: \(f.signedIn ? "yes" : "no")",
        ]
        if f.signedIn {
            lines.append("Account: \(or(f.accountKind)), id \(or(f.accountID))")
        }
        lines += [
            "",
            "Sync: \(or(f.syncStatus))",
            "Connected: \(yes(f.connected))",
            "Last synced: \(f.lastSynced.map(time) ?? "not yet")",
            "Writes waiting to send: \(number(f.writesWaiting))",
            "Last sync error: \(f.lastSyncError ?? "none")",
            "",
        ]
        if let c = f.counts {
            lines += [
                "Lists: \(c.lists)",
                "Folders: \(c.folders)",
                "To-dos: \(c.openTodos) open, \(c.completedTodos) completed",
                "Subtasks: \(c.subtasks)",
                "Comments: \(c.comments)",
                "Files: \(c.files)",
            ]
        } else {
            lines.append("Counts: unknown")
        }
        lines += [
            "",
            "Theme: \(or(f.theme))",
            "Appearance: \(or(f.appearance))",
            "Window: \(size(f.window))",
            "Screen: \(size(f.screen))",
            "",
        ]
        let problems = f.problems.suffix(DiagnosticLog.capacity)
        if problems.isEmpty {
            lines.append("Recent problems: none")
        } else {
            lines.append("Recent problems (\(problems.count), oldest first):")
            lines += problems.map { "\(time($0.at)) \($0.kind): \($0.message)" }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// "2026-12-14T09:30:00Z": UTC, to the second.
    public static func time(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date)
    }

    // MARK: Gathering (the apps call this)

    /// The counts in the store (no strings read).
    public static func counts(_ store: Store) -> Counts? {
        try? store.read { db in
            func count(_ sql: String) throws -> Int { try Int.fetchOne(db, sql: sql) ?? 0 }
            return Counts(
                lists: try count("SELECT COUNT(*) FROM lists"),
                folders: try count("SELECT COUNT(*) FROM private_folders") + (try count("SELECT COUNT(*) FROM shared_folders")),
                openTodos: try count("SELECT COUNT(*) FROM tasks WHERE completed = 0"),
                completedTodos: try count("SELECT COUNT(*) FROM tasks WHERE completed = 1"),
                subtasks: try count("SELECT COUNT(*) FROM subtasks"),
                comments: try count("SELECT COUNT(*) FROM comments"),
                files: try count("SELECT COUNT(*) FROM files"))
        }
    }

    /// The account's kind: "guest", "agent" or "person" (nil before the first sync brings it).
    public static func accountKind(_ store: Store) -> String? {
        guard let me = (try? store.me()) ?? nil else { return nil }
        if me.isGuest { return "guest" }
        return me.isAgent ? "agent" : "person"
    }

    /// The status's kind, without its words.
    public static func statusName(_ status: SyncCoordinator.Status?) -> String? {
        switch status {
        case .idle?: "idle"
        case .syncing?: "syncing"
        case .failed?: "failed"
        case .offline?: "offline"
        case .limited?: "limited"
        case nil: nil
        }
    }

    /// The host of a server address ("https://wxnderlist.app/x" → "wxnderlist.app").
    public static func host(_ server: String?) -> String? {
        guard let server, let host = URL(string: server)?.host, !host.isEmpty else { return nil }
        return host
    }

    /// The facts about this copy of the app and the device, signed out (nothing about an
    /// account): the app's name, version and build, the OS, the device, the locale, the problems.
    public static func appFacts(platform: String, window: Size?, screen: Size?, now: Date = Date(),
                                log: DiagnosticLog = .shared, bundle: Bundle = .main) -> Facts {
        let info = bundle.infoDictionary ?? [:]
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return Facts(
            generatedAt: now,
            appName: (info["CFBundleName"] as? String) ?? "Wxnderlist",
            version: info["CFBundleShortVersionString"] as? String,
            build: info["CFBundleVersion"] as? String,
            platform: platform,
            osVersion: "\(os.majorVersion).\(os.minorVersion)\(os.patchVersion > 0 ? ".\(os.patchVersion)" : "")",
            deviceModel: deviceModel(),
            locale: Locale.current.identifier,
            timeZone: TimeZone.current.identifier,
            window: window,
            screen: screen,
            problems: log.entries)
    }

    /// The facts about this copy of the app, signed in: everything but the window and screen,
    /// which the app measures (`window`, `screen`).
    public static func gather(platform: String, server: String?, store: Store, coordinator: SyncCoordinator,
                              status: SyncCoordinator.Status?, window: Size?, screen: Size?,
                              now: Date = Date(), log: DiagnosticLog = .shared, bundle: Bundle = .main) async -> Facts {
        var f = appFacts(platform: platform, window: window, screen: screen, now: now, log: log, bundle: bundle)
        let look = store.appearance()
        let sync = await coordinator.diagnostics()
        f.serverHost = host(server)
        f.signedIn = true
        f.accountKind = accountKind(store)
        f.accountID = try? store.currentUserID()
        f.syncStatus = statusName(status)
        f.connected = await coordinator.transport.isConnected
        f.lastSynced = sync.lastSynced
        f.writesWaiting = try? store.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pending") ?? 0 }
        f.lastSyncError = sync.lastError
        f.counts = counts(store)
        f.theme = look.theme.name
        f.appearance = look.mode.rawValue
        return f
    }

    /// The hardware's model ("Mac16,8", "iPhone18,1"; in the simulator, the device it pretends to be).
    public static func deviceModel() -> String? {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        #if os(macOS)
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #else
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return machine.isEmpty ? nil : machine
        #endif
    }
}

/// The app's own recent problems, for the diagnostic report: the last 50, in memory only (a
/// relaunch starts over). Each is where, when and what, in words written here, never content.
public final class DiagnosticLog: @unchecked Sendable {
    public static let capacity = 50
    public static let shared = DiagnosticLog()

    private let lock = NSLock()
    private var ring: [DiagnosticReport.Problem] = []

    public init() {}

    /// Oldest first.
    public var entries: [DiagnosticReport.Problem] {
        lock.lock()
        defer { lock.unlock() }
        return ring
    }

    public func record(_ kind: String, _ message: String, at: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        ring.append(.init(at: at, kind: kind, message: message))
        if ring.count > Self.capacity { ring.removeFirst(ring.count - Self.capacity) }
    }

    public func record(_ kind: String, error: Error, at: Date = Date()) {
        record(kind, Self.describe(error), at: at)
    }

    public func clear() {
        lock.lock()
        ring = []
        lock.unlock()
    }

    /// What went wrong, in words written here: a status code, an error's kind, a type's name.
    /// Never the error's own text (a server's message or a refusal's reason may quote a title).
    public static func describe(_ error: Error) -> String {
        switch error {
        case let api as ApiError:
            let code = api.code.flatMap { $0.range(of: "^[a-z_]{1,40}$", options: .regularExpression) != nil ? $0 : nil }
            return "the server answered \(api.status)" + (code.map { " (\($0))" } ?? "")
        case SyncEngine.EngineError.offline: return "offline"
        case SyncEngine.EngineError.notFound: return "not found"
        case SyncEngine.EngineError.invalid: return "refused before sending"
        case PhoenixClient.ClientError.notConnected: return "socket not connected"
        case PhoenixClient.ClientError.timeout: return "socket timed out"
        case PhoenixClient.ClientError.closed: return "socket closed"
        case PhoenixClient.ClientError.joinFailed: return "the server refused the socket's join"
        default: break
        }
        if let url = error as? URLError { return "network error \(url.code.rawValue)" }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { return "network error \(ns.code)" }
        if ns.domain == NSPOSIXErrorDomain { return "system error \(ns.code)" }
        return "\(type(of: error))"
    }
}

extension SyncEngine {
    /// Sends a diagnostic report's text to the people who run the server (`POST /diagnostics`);
    /// returns its code ("D-7KQ3"), to mention when writing to support, and their address.
    public func sendDiagnosticReport(_ text: String) async throws -> DiagnosticReport.Receipt {
        guard !isOffline else { throw EngineError.offline }
        try Self.check(text.utf8.count, limits.diagnosticReportBytes, "That report is too long")
        let reply = try await withNetworkLock { try await transport.request("POST", "/diagnostics", ["text": .string(text)]) }
        guard let receipt = DiagnosticReport.Receipt(reply: reply) else { throw ApiError(status: 500, body: [:]) }
        return receipt
    }
}
