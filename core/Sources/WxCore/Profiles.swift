import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import GRDB

/// Profile pictures, a local cache of downloaded files (thumbnails, opening
/// attachments), and the groupings smart lists show (Week by day, Starred and
/// All by list).
extension Store {
    static func registerProfileMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v7 avatars") { db in
            try db.alter(table: "users") { t in t.add(column: "avatar_key", .text) }
        }
        migrator.registerMigration("v8 agents") { db in
            try db.alter(table: "users") { t in
                t.add(column: "kind", .text)
                t.add(column: "owner_id", .text)
            }
        }
    }


    /// To-dos grouped by their list, lists in sidebar order (Starred, All).
    public func groupedByList(_ tasks: [TaskRecord]) throws -> [(list: ListRecord, tasks: [TaskRecord])] {
        let order = try lists()
        let byList = Dictionary(grouping: tasks, by: \.listID)
        return order.compactMap { list in byList[list.id].map { (list, $0) } }
    }
}

extension SyncEngine {
    /// Uploads a new profile picture and sets it on the profile (syncs to co-members).
    public func setAvatar(imageAt path: String, contentType: String) async throws {
        guard !isOffline else { throw EngineError.offline }
        let me = userID
        // The upload URL takes exactly this many bytes (the server signs the size into it).
        let size = try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int ?? 0
        let key: String = try await withNetworkLock {
            let reply = try await transport.request("POST", "/users/\(me)/avatar", ["content_type": .string(contentType), "byte_size": .number(Double(size))])
            guard let key = reply["key"]?.stringValue, let upload = reply["upload_url"]?.stringValue.flatMap(URL.init(string:)) else {
                throw EngineError.notFound("avatar upload")
            }
            var request = URLRequest(url: upload)
            request.httpMethod = "PUT"
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            let (_, response) = try await URLSession.shared.upload(for: request, fromFile: URL(fileURLWithPath: path))
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw ApiError(status: (response as? HTTPURLResponse)?.statusCode ?? 500, body: "upload failed")
            }
            return key
        }
        try edit(UserRecord.self, me) { $0.avatarKey = key }
    }

    /// A signed URL for someone's picture (nil when they have none).
    public func avatarURL(user id: String) async throws -> URL? {
        guard !isOffline, let user = try store.fetch(UserRecord.self, id: id), user.avatarKey != nil else { return nil }
        return try await withNetworkLock {
            let reply = try await transport.request("GET", "/users/\(id)/avatar", [:])
            return reply["url"]?.stringValue.flatMap(URL.init(string:))
        }
    }
}

/// Downloads attachments and profile pictures once and keeps them in Caches,
/// keyed by what they are (a file's id, a picture's storage key), so they
/// never go stale: a new picture has a new key.
public actor FileCache {
    public static let shared = FileCache()
    let directory: URL
    var inFlight: [String: Task<URL, Error>] = [:]

    public init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Wxnderlist")
        self.directory = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    /// A local copy of an attached file (downloads it the first time).
    public func file(_ file: FileRecord, engine: SyncEngine) async throws -> URL {
        let local = try await kept(key: Self.fileKey(file)) { try await engine.downloadFile(file, to: $0) }
        Self.markDownloaded(local)
        return local
    }

    /// A local copy of an attached file, for a picture being shown: when the download fails (the
    /// phone is still connecting, the network drops) it tries again, after 1 second, then 2, 4…
    /// up to 60, until it's here, the server refuses, or the task is cancelled (what shows it is
    /// gone). Nil then. `tries`: for a caller nothing cancels.
    public func fileWhenItCan(_ file: FileRecord, engine: SyncEngine, tries: Int = .max) async -> URL? {
        await Self.untilItWorks(tries: tries) { try await self.file(file, engine: engine) }
    }

    static func untilItWorks<T: Sendable>(tries: Int = .max, wait: @Sendable (Duration) async throws -> Void = { try await _Concurrency.Task.sleep(for: $0) }, _ attempt: @Sendable () async throws -> T) async -> T? {
        var failures = 0
        while !_Concurrency.Task.isCancelled {
            do { return try await attempt() } catch let error as ApiError where error.isRefusal { return nil } catch { failures += 1 }
            guard failures < tries else { return nil }
            do { try await wait(SyncCoordinator.backoff(.seconds(1), failures: failures)) } catch { return nil }
        }
        return nil
    }

    /// macOS's "downloaded from the internet" mark, so it checks a file someone else attached
    /// before it opens or runs it. (Also on copies kept before the app did this.)
    static func markDownloaded(_ file: URL) {
        #if os(macOS)
        var url = file
        guard (try? url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties) == nil else { return }
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherAttachment as String, kLSQuarantineAgentNameKey as String: "Wxnderlist"]
        try? url.setResourceValues(values)
        #endif
    }

    /// The attached file's local copy if it's already here (no download).
    public nonisolated func cachedFile(_ file: FileRecord) -> URL? {
        let local = directory.appendingPathComponent(Self.fileKey(file))
        return FileManager.default.fileExists(atPath: local.path) ? local : nil
    }

    /// Someone's picture if it's already here (no download), or nil.
    public nonisolated func cachedAvatar(_ user: UserRecord) -> URL? {
        guard let key = user.avatarKey else { return nil }
        let local = directory.appendingPathComponent(key)
        return FileManager.default.fileExists(atPath: local.path) ? local : nil
    }

    /// Where a file is kept.
    static func fileKey(_ file: FileRecord) -> String {
        "files/\(file.id)/\(file.safeName)"
    }

    /// Keeps what `fetch` writes (to the path it's given) under `key`. It's
    /// written beside the final path and moved in when complete, so a cut-off
    /// download is never mistaken for the file.
    func kept(key: String, fetch: @escaping @Sendable (URL) async throws -> Void) async throws -> URL {
        let local = directory.appendingPathComponent(key)
        if FileManager.default.fileExists(atPath: local.path) { return local }
        if let task = inFlight[key] { return try await task.value }
        let task = Task<URL, Error> {
            let folder = local.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let partial = folder.appendingPathComponent(".\(UUIDv7.generate()).partial")
            defer { try? FileManager.default.removeItem(at: partial) }
            try await fetch(partial)
            try? FileManager.default.removeItem(at: local)
            try FileManager.default.moveItem(at: partial, to: local)
            return local
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return try await task.value
    }

    /// A local copy of someone's picture, or nil.
    public func avatar(_ user: UserRecord, engine: SyncEngine) async throws -> URL? {
        guard let key = user.avatarKey else { return nil }
        return try await kept(key: key) { partial in
            guard let url = try await engine.avatarURL(user: user.id) else { throw SyncEngine.EngineError.notFound(user.id) }
            try await SyncEngine.download(url, to: partial)
        }
    }
}
