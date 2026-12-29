import Foundation
import GRDB

/// Someone you've blocked (docs/features.md, Report and block): their invitations to lists
/// and shared folders don't reach you, and they aren't told. The server keeps
/// them; this device holds a copy, fetched with the rest of your own rows on a
/// walk (GET /blocks, part of GET /root's `personal` fingerprint), so Settings
/// can list them with Unblock. Blocking, unblocking and reporting need the
/// server (like sharing by email): they're online-only, never queued.
public struct BlockRecord: Codable, Sendable, Equatable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "blocks"
    public var id: String
    public var revision: Int
    public var userID: String
    public var blockedUserID: String
    /// The blocked person's name and email as the server knows them now (they may share nothing with you any more).
    public var blockedName: String?
    public var blockedEmail: String?

    public init(id: String, revision: Int, userID: String, blockedUserID: String, blockedName: String?, blockedEmail: String?) {
        self.id = id
        self.revision = revision
        self.userID = userID
        self.blockedUserID = blockedUserID
        self.blockedName = blockedName
        self.blockedEmail = blockedEmail
    }

    /// What Settings shows for them: their name, else their email, else "Someone".
    public var displayName: String {
        if let name = blockedName, !name.isEmpty { return name }
        if let email = blockedEmail, !email.isEmpty { return email }
        return "Someone"
    }

    enum CodingKeys: String, CodingKey {
        case id, revision
        case userID = "user_id"
        case blockedUserID = "blocked_user_id"
        case blockedName = "blocked_name"
        case blockedEmail = "blocked_email"
    }

    static func registerMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v27 blocks") { db in
            try db.create(table: "blocks") { t in
                t.primaryKey("id", .text)
                t.column("revision", .integer).notNull()
                t.column("user_id", .text).notNull()
                t.column("blocked_user_id", .text).notNull().indexed()
                t.column("blocked_name", .text)
                t.column("blocked_email", .text)
            }
            // The fingerprint stored before this table existed may already include blocks: forget it,
            // so the next walk fetches them.
            try db.execute(sql: "DELETE FROM meta WHERE key = ?", arguments: [SyncEngine.personalKey])
        }
    }
}

/// What a report is about (POST /reports).
public enum ReportTarget: Sendable, Equatable {
    /// An invitation to a list (its membership's id).
    case listInvitation(String)
    /// An invitation to a shared folder (its folder membership's id).
    case folderInvitation(String)
    case comment(String)
    /// A message in a list's chat.
    case message(String)
    /// A person (their user id).
    case person(String)

    var params: [String: JSONValue] {
        switch self {
        case .listInvitation(let id): ["kind": "invitation", "list_membership_id": .string(id)]
        case .folderInvitation(let id): ["kind": "invitation", "folder_membership_id": .string(id)]
        case .comment(let id): ["kind": "comment", "comment_id": .string(id)]
        case .message(let id): ["kind": "message", "message_id": .string(id)]
        case .person(let id): ["kind": "person", "user_id": .string(id)]
        }
    }
}

/// The server's answer to a report.
public struct ReportResult: Sendable, Equatable {
    /// Whether it went by email (false on a server with no support address set: it's only logged there).
    public var sent: Bool
    /// The block made with it, when "also block" was asked for.
    public var block: BlockRecord?
}

extension Store {
    /// Everyone you've blocked, by name.
    public func blocks() throws -> [BlockRecord] {
        guard let me = try currentUserID() else { return [] }
        return try read { db in try BlockRecord.filter(Column("user_id") == me).fetchAll(db) }
            .sorted { ($0.displayName.lowercased(), $0.id) < ($1.displayName.lowercased(), $1.id) }
    }

    /// Whether you've blocked this person.
    public func isBlocked(_ userID: String) throws -> Bool {
        try blocks().contains { $0.blockedUserID == userID }
    }
}

extension SyncEngine {
    /// Whether the server answers GET /blocks. Older servers (self-hosted ones not updated yet) answer no_route.
    func fetchBlocks() async throws -> [BlockRecord]? {
        do {
            return try (try await transport.request("GET", "/blocks", [:])["objects"]?.arrayValue ?? []).map { try $0.decode(as: BlockRecord.self) }
        } catch let error as ApiError where error.status == 404 && error.code == "no_route" {
            return nil
        }
    }

    /// Makes the local blocks the server's. Nil (an older server): unknown, so what's here stays.
    static func replaceBlocks(_ db: Database, _ blocks: [BlockRecord]?) throws {
        guard let blocks else { return }
        try BlockRecord.deleteAll(db)
        for block in blocks { try block.insert(db) }
    }

    /// Blocks someone. Their invitations stop reaching you, and any waiting are declined
    /// (those declines arrive like any other change). Blocking someone already blocked
    /// answers with that block.
    @discardableResult
    public func block(userID other: String) async throws -> BlockRecord {
        guard !isOffline else { throw EngineError.offline }
        if other == userID { throw EngineError.invalid("You can't block yourself.") }
        if let already = try store.blocks().first(where: { $0.blockedUserID == other }) { return already }
        try Self.check(try store.blocks().count + 1, limits.blocksPerPerson, "You've blocked too many people")
        let reply = try await withNetworkLock {
            try await transport.request("POST", "/blocks", ["id": .string(UUIDv7.generate()), "blocked_user_id": .string(other)])
        }
        guard let object = reply["object"] else { throw EngineError.invalid("The server didn't send the block back.") }
        let block = try object.decode(as: BlockRecord.self)
        try store.write { db in try block.save(db) }
        return block
    }

    /// Unblocks: their invitations reach you again (ones declined when you blocked them don't come back).
    public func unblock(_ block: BlockRecord) async throws {
        guard !isOffline else { throw EngineError.offline }
        do {
            _ = try await withNetworkLock { try await transport.request("DELETE", "/blocks/\(block.id)", ["revision": .number(Double(block.revision))]) }
        } catch let error as ApiError where error.status == 404 {
            // Unblocked already (on another device): the same outcome.
        }
        try store.write { db in _ = try BlockRecord.deleteOne(db, key: block.id) }
    }

    /// Reports an invitation, a comment, a message or a person to the people who run the server, with an
    /// optional note. `alsoBlock` blocks the person reported (for an invitation, who sent it).
    @discardableResult
    public func report(_ target: ReportTarget, note: String = "", alsoBlock: Bool = false) async throws -> ReportResult {
        guard !isOffline else { throw EngineError.offline }
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.check(note.count, limits.reportNoteLength, "That note is too long")
        var params = target.params
        params["note"] = .string(note)
        params["block"] = .bool(alsoBlock)
        if alsoBlock { params["block_id"] = .string(UUIDv7.generate()) }
        let body = JSONValue.object(params)
        let reply = try await withNetworkLock { try await transport.request("POST", "/reports", body) }
        let block = try reply["block"].flatMap { $0 == .null ? nil : try $0.decode(as: BlockRecord.self) }
        if let block { try store.write { db in try block.save(db) } }
        return ReportResult(sent: reply["sent"]?.boolValue ?? false, block: block)
    }
}
