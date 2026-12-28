import Foundation

/// Bringing lists in from another app, or restoring a Wxnderlist backup: the
/// same choices, words and results on the Mac, the iPhone and the web
/// (Settings ▸ Import). The server reads the files (`/import/:source`,
/// `/backup`); the apps only pick them and send them.
public struct ImportSource: Sendable, Identifiable, Equatable {
    public let id: String
    public let title: String
    /// What the file picker allows.
    public let fileExtensions: [String]
    /// Todoist exports one CSV per project: pick them all at once.
    public let multiple: Bool

    public static let all: [ImportSource] = [
        ImportSource(id: "wxnderlist", title: "Wxnderlist backup (.wxbackup)", fileExtensions: [Backup.fileExtension, "zip"], multiple: false),
        ImportSource(id: "todoist", title: "Todoist (CSV, one per project)", fileExtensions: ["csv"], multiple: true),
        ImportSource(id: "ticktick", title: "TickTick backup (CSV)", fileExtensions: ["csv"], multiple: false),
        ImportSource(id: "things", title: "Things (JSON)", fileExtensions: ["json"], multiple: false),
        ImportSource(id: "wunderlist", title: "Wunderlist backup (JSON)", fileExtensions: ["json"], multiple: false),
    ]

    /// What every client says about importing.
    public static let explanation = "Notes (on the to-do's page), subtasks, dates, repeats and upcoming reminders come along where the app exports them. Importing twice makes two copies."
}

/// Importing from Microsoft To Do: on the web, where people sign in with Microsoft. The apps
/// open that page in the browser.
public enum MicrosoftImport {
    public static let title = "Microsoft To Do"
    public static let button = "Import from Microsoft To Do…"

    /// The page on the server this account is on.
    public static func page(server: String) -> URL? {
        guard let url = URL(string: server), url.host != nil else { return nil }
        return url.appendingPathComponent("import").appendingPathComponent("microsoft")
    }
}

extension SyncEngine {
    /// The page to open, or nil when this server doesn't offer it (or can't say: offline, or an older one).
    public func microsoftImport(server: String) async -> URL? {
        guard let reply = try? await transport.request("GET", "/import", [:]), reply["microsoft"]?.boolValue == true else { return nil }
        return MicrosoftImport.page(server: server)
    }
}

/// What an import brought in, in the same words on every client.
public enum ImportResult: Equatable, Sendable {
    case imported(lists: Int, tasks: Int)
    case restored(Backup.Restored)

    public var summary: String {
        switch self {
        case .imported(let lists, let tasks):
            "Imported \(lists) list\(lists == 1 ? "" : "s") and \(tasks) to-do\(tasks == 1 ? "" : "s")."
        case .restored(let counts):
            counts.summary
        }
    }

    /// The small message; what the server noted about a restored backup is drawn, its counts aren't.
    public var toast: Toast {
        switch self {
        case .imported: .done(summary)
        case .restored(let counts): .done(counts.note ?? "Backup restored", message: summary)
        }
    }
}

extension SyncEngine {
    /// Sends the picked files to the server as `source`, then syncs so what
    /// came in shows. A backup streams from disk (it can be gigabytes), so it
    /// goes over HTTP to `server` with the device's `token`; the others are
    /// read into memory and sent like any request.
    public func importFiles(_ source: ImportSource, _ files: [URL], server: URL, token: String) async throws -> ImportResult {
        guard !isOffline else { throw EngineError.offline }
        guard let first = files.first else { throw EngineError.invalid("Choose the exported file first.") }
        switch source.id {
        case "wxnderlist":
            let counts = try await Backup.restore(server: server, token: token, from: first)
            try await sync()
            return .restored(counts)
        case "wunderlist":
            let result = try await importWunderlist(try Data(contentsOf: first))
            return .imported(lists: result.lists, tasks: result.tasks)
        default:
            let contents = try files.map { (name: $0.lastPathComponent, content: try String(contentsOf: $0, encoding: .utf8)) }
            let result = try await importFrom(source.id, files: contents)
            return .imported(lists: result.lists, tasks: result.tasks)
        }
    }
}
