import Foundation
import GRDB

/// How much of everything there can be (fixtures/limits.json, docs/limits.md).
/// Checked before anything is saved, so what you typed is never dropped later
/// because the server said no.
public struct Limits: Sendable {
    public var tasksPerList = 10_000
    public var trashInside = 100
    public var listsPerPerson = 1_000
    public var commentsPerTask = 2_000
    public var subtasksPerTask = 500
    public var notesPerTask = 200
    public var linksPerTask = 200
    public var filesPerTask = 200
    public var itemLinksPerTask = 200
    public var messagesPerList = 5_000
    public var commentLength = 10_000
    public var messageLength = 10_000
    public var titleLength = 255
    public var documentBytes = 2_000_000
    public var fileBytes = 1_000_000_000
    public var blocksPerPerson = 1_000
    public var reportNoteLength = 2_000
    public var diagnosticReportBytes = 32_000

    public init() {}
}

extension SyncEngine {
    func setLimits(_ limits: Limits) { self.limits = limits }

    static func check(_ count: Int, _ max: Int, _ what: String) throws {
        if count > max { throw EngineError.invalid("\(what) (at most \(max.formatted())).") }
    }

    /// Room for one more to-do in a list.
    static func checkRoom(_ db: Database, list: String, _ limits: Limits) throws {
        try check(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tasks WHERE list_id = ?", arguments: [list]) ?? 0, limits.tasksPerList - 1, "This list is full")
    }

    /// Room for a new row, and that it isn't too big itself.
    static func checkRoom<R: SyncRecord>(_ db: Database, for record: R, _ limits: Limits) throws {
        func room(_ taskID: String, _ max: Int) throws {
            let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(R.entityType.table) WHERE task_id = ?", arguments: [taskID]) ?? 0
            try check(count, max - 1, "This to-do is full")
        }
        switch record {
        case let r as TaskRecord: try checkRoom(db, list: r.listID, limits)
        case let r as CommentRecord: try room(r.taskID, limits.commentsPerTask)
        case let r as MessageRecord:
            let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages WHERE list_id = ?", arguments: [r.listID]) ?? 0
            try check(count, limits.messagesPerList - 1, "This chat is full")
        case let r as SubtaskRecord: try room(r.taskID, limits.subtasksPerTask)
        case let r as NoteRecord: try room(r.taskID, limits.notesPerTask)
        case let r as LinkRecord: try room(r.taskID, limits.linksPerTask)
        case let r as ItemLinkRecord: try room(r.taskID, limits.itemLinksPerTask)
        case let r as FileRecord:
            try room(r.taskID, limits.filesPerTask)
            if r.byteSize > limits.fileBytes { throw EngineError.invalid("“\(r.name)” is too big. Files can be up to \(limits.fileBytes / 1_000_000) MB.") }
        default: break
        }
        try checkSize(record, limits)
    }

    static func checkSize<R: SyncRecord>(_ record: R, _ limits: Limits) throws {
        switch record {
        case let r as CommentRecord: try check(r.text.count, limits.commentLength, "That comment is too long")
        case let r as MessageRecord: try check(r.text.count, limits.messageLength, "That message is too long")
        case let r as NoteRecord: try check(r.body.count, limits.documentBytes, "That note is too long")
        case let r as PageRecord: try check(r.body.count, limits.documentBytes, "That page is too long")
        case let r as ListRecord: try check(r.title.count, limits.titleLength, "That name is too long")
        default: break
        }
    }
}
