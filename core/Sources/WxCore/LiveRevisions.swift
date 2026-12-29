import Foundation

/// A row in the sync tree, as live updates name it: its wire type and id.
public struct LiveKey: Hashable, Sendable, CustomStringConvertible {
    public let type: String
    public let id: String
    public init(_ type: String, _ id: String) { self.type = type; self.id = id }
    public var description: String { "\(type) \(id)" }
}

/// What to do with one live update.
public enum LivePlan: Equatable, Sendable {
    /// It's the only change since what this device holds: store these objects
    /// (by index) and set these revisions, and don't walk.
    case apply(objects: [Int], revisions: [LiveKey: Int])
    /// Something else changed too, or it can't be told: apply it as wet paint
    /// and walk.
    case walk(String)
}

/// Deciding whether a live update can be applied without a walk.
///
/// The server sends, with each change, the new revision of every row the
/// write bumped in my tree (my root, my membership, the folder, the list, the
/// to-do), straight from the bump. Each bump is exactly +1 and every change in
/// my tree bumps my root, so:
///
/// - every row held at exactly one behind: this change is the only one since.
///   Apply it with those revisions; no walk.
/// - a row held at that revision or newer: already have it (my own write's
///   reply, a walk got there first, or a late message). Leave that row alone.
/// - anything else, a row further behind or one I don't hold: I missed
///   something. Walk. Store no revision from it: storing a jumped revision is
///   the one way to hide a missed change.
///
/// Only plain changes inside a list take this path (to-dos, their notes,
/// comments, files, subtasks, links, pages, chat messages, the list itself); anything about
/// memberships, folders, people or my own settings, anything gone or deleted,
/// and anything with local changes waiting walks as before.
/// docs/architecture.md, "Live updates".
public enum LiveRevisions {
    /// A push with no rows in it: something of yours that isn't synced changed (a device, an
    /// agent's sign-in, a connected app), so what shows those asks for them again.
    public static func isAboutTheAccount(_ payload: JSONValue) -> Bool {
        payload["objects"]?.arrayValue?.isEmpty == true && payload["revisions"] == nil
    }

    static let plainTypes: Set<String> = ["task", "note", "comment", "file", "subtask", "item_link", "link", "page", "message", "list"]

    /// - Parameters:
    ///   - rootID: my root's id, nil before the first walk.
    ///   - held: the revision this device holds for a row, nil if it has none.
    ///   - pending: whether a row has local changes not yet sent.
    public static func plan(
        objects: [JSONValue], revisions: JSONValue?, rootID: String?,
        held: (LiveKey) throws -> Int?, pending: (LiveKey) throws -> Bool
    ) rethrows -> LivePlan {
        guard let entries = revisions?.arrayValue, !entries.isEmpty else { return .walk("no revisions") }
        var bumped: [LiveKey: Int] = [:]
        for entry in entries {
            guard let type = entry["type"]?.stringValue, let id = entry["id"]?.stringValue, let revision = entry["revision"]?.intValue
            else { return .walk("unreadable revision") }
            bumped[LiveKey(type, id)] = revision
        }
        guard let rootID, bumped[LiveKey("root", rootID)] != nil else { return .walk("no root") }

        var keys: [LiveKey] = []
        for object in objects {
            guard let type = object["type"]?.stringValue, let id = object["id"]?.stringValue else { return .walk("unreadable object") }
            guard plainTypes.contains(type) else { return .walk("a \(type)") }
            if object["gone"]?.boolValue == true { return .walk("\(type) gone") }
            if let deleted = object["deleted_at"], deleted != .null { return .walk("\(type) deleted") }
            let key = LiveKey(type, id)
            if try pending(key) { return .walk("\(key) has local changes") }
            keys.append(key)
        }

        var set: [LiveKey: Int] = [:]
        for (key, revision) in bumped.sorted(by: { $0.key.description < $1.key.description }) {
            guard let mine = try held(key) else { return .walk("no \(key)") }
            if mine >= revision { continue }
            guard mine == revision - 1 else { return .walk("\(key) at \(mine), now \(revision)") }
            set[key] = revision
        }

        var store: [Int] = []
        for (index, key) in keys.enumerated() {
            if let revision = bumped[key] {
                guard set[key] != nil else { continue }  // already as new
                guard objects[index]["revision"]?.intValue == revision else { return .walk("\(key) object and revision differ") }
                store.append(index)
            } else if let mine = try held(key) {
                // Not bumped: a new row (inserted at its first revision). Held at that revision or
                // newer: my own new to-do coming back, already stored from the reply.
                guard let revision = objects[index]["revision"]?.intValue, mine < revision else { continue }
                return .walk("\(key) changed without a bump")
            } else {
                store.append(index)  // new to me
            }
        }
        return .apply(objects: store, revisions: set)
    }
}

extension Notification.Name {
    /// `LiveRevisions.isAboutTheAccount` arrived (on any thread).
    public static let wxAccountChanged = Notification.Name("WxAccountChanged")
}
