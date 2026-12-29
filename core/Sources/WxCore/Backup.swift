import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Moving an account between servers: a .wxbackup file (a zip of
/// `account.json` and `files/`, made by the server's Wx.Backup) holds
/// everything you can see, files included. Download one from a server, and
/// restore it into an account on any server. Both stream through disk: a
/// backup can be gigabytes. The apps and `wx backup` use these.
public enum Backup {
    /// The file extension, and a name for a backup made today.
    public static let fileExtension = "wxbackup"
    public static func fileName(on date: Date = Date()) -> String {
        let day = ISO8601DateFormatter.string(from: date, timeZone: .current, formatOptions: [.withFullDate])
        return "wxnderlist-\(day).\(fileExtension)"
    }

    /// What a restore brought in.
    public struct Restored: Equatable, Sendable {
        public var lists = 0, tasks = 0, subtasks = 0, notes = 0, comments = 0, messages = 0, files = 0
        /// What was left out and why, in the server's words. Nil when everything came in.
        public var note: String?

        public init(lists: Int = 0, tasks: Int = 0, subtasks: Int = 0, notes: Int = 0, comments: Int = 0, messages: Int = 0, files: Int = 0) {
            (self.lists, self.tasks, self.subtasks, self.notes, self.comments, self.messages, self.files) = (lists, tasks, subtasks, notes, comments, messages, files)
        }

        init(_ reply: JSONValue) {
            let n = { (key: String) in reply["restored"]?[key]?.intValue ?? 0 }
            self.init(lists: n("lists"), tasks: n("tasks"), subtasks: n("subtasks"), notes: n("notes"), comments: n("comments"), messages: n("messages"), files: n("files"))
            note = reply["restored"]?["note"]?.stringValue
        }

        /// The same words on every client (the web's Settings ▸ Import says this too).
        public var summary: String {
            "Restored \(lists) lists, \(tasks) to-dos, \(notes) notes, \(comments) comments\(messages > 0 ? ", \(messages) chat messages" : "") and \(files) files." + (note.map { " " + $0 } ?? "")
        }
    }

    /// A backup that was saved.
    public struct Saved: Equatable, Sendable {
        public var bytes: Int
        /// Files the server no longer has, so they aren't in it (it names them in account.json).
        public var missingFiles: Int

        /// The small message for `warning`.
        public var toast: Toast? {
            warning.map { .problem(missingFiles == 1 ? "Backup saved. 1 file was missing." : "Backup saved. \(missingFiles) files were missing.", message: $0) }
        }

        /// Nil when everything is in it.
        public var warning: String? {
            switch missingFiles {
            case 0: nil
            case 1: "The backup is saved, but the server no longer has 1 of its files, so that one isn't in it."
            default: "The backup is saved, but the server no longer has \(missingFiles) of its files, so those aren't in it."
            }
        }
    }

    /// Downloads a backup of everything this account can see to `destination`
    /// (replacing what's there).
    @discardableResult
    public static func download(server: URL, token: String, to destination: URL) async throws -> Saved {
        let (temp, response) = try await URLSession.shared.download(for: request(server, token, "GET"))
        defer { try? FileManager.default.removeItem(at: temp) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw ApiError(status: status, body: (try? JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: temp))) ?? .null)
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temp, to: destination)
        let missing = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "x-wx-missing-files").flatMap(Int.init) ?? 0
        return Saved(bytes: (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0, missingFiles: missing)
    }

    /// Restores a backup file into this account. Lists others shared with you
    /// become yours; restoring twice makes two copies. Sync afterwards to fetch it.
    public static func restore(server: URL, token: String, from file: URL) async throws -> Restored {
        var request = request(server, token, "POST")
        request.setValue("application/zip", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: request, fromFile: file)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let reply = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        guard status == 200 else { throw ApiError(status: status, body: reply) }
        return Restored(reply)
    }

    static func request(_ server: URL, _ token: String, _ method: String) -> URLRequest {
        var request = URLRequest(url: server.appendingPathComponent("api/backup"), timeoutInterval: 600)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }
}
