import Foundation
import Synchronization
import GRDB

/// Where an agent (your Claude, say) is with a to-do assigned to it, worked
/// out from synced data so every device shows the same thing:
///
///   * queued: assigned to an agent, and it hasn't done anything on the
///     to-do since (no comment, no link, no subtask from it); people read
///     "Waiting for Sam's Claude";
///   * working: it has (a claim with a session adds a "Claude session" link
///     as it starts, then Claude comments and makes subtasks).
///
/// Due on a later day, it's queued until that day, whatever the agent did on it (a comment
/// as the to-do was made, say), unless the agent is on it now.
///
/// Handing it back (assigning a person) or completing it ends the status.
/// The server's `Wx.AgentWork.state/7` follows the same rule (AgentWorkState).
public enum AgentWorkStatus: String, Sendable, Equatable {
    case queued, working

    /// The word (the wx CLI's rows); avatars say AgentAvatar.label's words.
    public var label: String {
        switch self {
        case .queued: return "Waiting"
        case .working: return "Working"
        }
    }
}

/// An agent's status on a to-do, and until when it's working on it *now*: its eyes move
/// only until `liveUntil`, `window` after its latest act on the to-do (a comment, link or
/// subtask, timed by its UUIDv7 id). Waiting, or working with nothing done for a while,
/// the eyes are still: nothing is happening, so nothing moves. A claim alone has no time
/// on the clients (only `agent_claimed`): working, still. fixtures/agent-work.json, shared
/// with the server's `Wx.AgentWork.state/7`.
public struct AgentWorkState: Equatable, Sendable {
    public let status: AgentWorkStatus
    public let liveUntil: Date?

    /// How long after its latest act an agent counts as at work on a to-do now.
    public static let window: TimeInterval = 600

    public init(status: AgentWorkStatus, liveUntil: Date?) {
        self.status = status
        self.liveUntil = liveUntil
    }

    /// The rule. `acts`: who made each comment, link and subtask on the to-do, and its id.
    /// `due` and `today` (the reader's) are days, "2026-12-18".
    public static func of(assignee: String, assignedAt: Date?, claimed: Bool, acts: [(by: String, id: String)],
                          due: String? = nil, today: String, now: Date) -> AgentWorkState {
        // To the millisecond, like the ids it is compared with. Rows synced before v16 have no
        // time: anything the agent did counts.
        let since = assignedAt.map { Date(timeIntervalSince1970: ($0.timeIntervalSince1970 * 1000).rounded(.down) / 1000) } ?? .distantPast
        let times = acts.lazy.filter { $0.by == assignee }.compactMap { UUIDv7.date(of: $0.id) }.filter { $0 >= since }
        let latest = times.max()
        guard claimed || latest != nil else { return AgentWorkState(status: .queued, liveUntil: nil) }
        let liveUntil = latest.map { $0.addingTimeInterval(window) }
        // For a later day: waiting for it, unless the agent is on it now.
        if let due, due > today, !isLive(liveUntil, at: now) { return AgentWorkState(status: .queued, liveUntil: nil) }
        return AgentWorkState(status: .working, liveUntil: liveUntil)
    }

    /// Whether the agent is at work on it at `now` (its eyes move).
    public func isLive(at now: Date) -> Bool { AgentWorkState.isLive(liveUntil, at: now) }

    public static func isLive(_ liveUntil: Date?, at now: Date) -> Bool { liveUntil.map { now < $0 } ?? false }
}

extension Store {
    static func registerAgentStatusMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v16 assigned at") { db in
            try db.alter(table: "tasks") { t in t.add(column: "assigned_at", .text) }
        }
    }

    /// The agent status for a to-do, or nil if it isn't assigned to an agent (or is done).
    public func agentStatus(for task: TaskRecord, now: Date = Date()) throws -> AgentWorkStatus? {
        try agentWorkState(for: task, now: now)?.status
    }

    /// The agent status for a to-do and until when the agent is at work on it now
    /// (AgentWorkState), or nil if it isn't assigned to an agent (or is done).
    public func agentWorkState(for task: TaskRecord, now: Date = Date()) throws -> AgentWorkState? {
        guard !task.completed, let assignee = task.assigneeID,
              let agent = try fetch(UserRecord.self, id: assignee), agent.isAgent else { return nil }
        let acts: [(by: String, id: String)] = try comments(forTask: task.id).map { ($0.authorID, $0.id) }
            + links(forTask: task.id).compactMap { link in link.createdByID.map { ($0, link.id) } }
            + subtasks(forTask: task.id).compactMap { subtask in subtask.createdByID.map { ($0, subtask.id) } }
        return AgentWorkState.of(assignee: assignee, assignedAt: task.assignedAt.flatMap(Store.parseServerTime),
                                 claimed: task.agentClaimed == true, acts: acts,
                                 due: task.dueDate, today: Store.localDate(now), now: now)
    }

    static func parseServerTime(_ s: String) -> Date? {
        serverTimes.withLock { $0.fractional.date(from: s) ?? $0.whole.date(from: s) }
    }

    /// Made once: a list asks for each of its to-dos' days when it draws, and making a formatter costs far more than using it.
    private static let serverTimes: Mutex<(fractional: ISO8601DateFormatter, whole: ISO8601DateFormatter)> = {
        let fractional = ISO8601DateFormatter(), whole = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        whole.formatOptions = [.withInternetDateTime]
        return Mutex((fractional, whole))
    }()
}

/// One thing waiting for an agent (from its work queue on the server).
public struct AgentWorkItem: Equatable, Sendable {
    public let taskID: String
    public let title: String
    public let list: String?
    public let trigger: String
    public let reason: String
    public let comment: String?
    public let commentAuthor: String?
    public let commentID: String?
    /// The latest session anyone started for this to-do (to message it again).
    public let sessionURL: String?

    init(_ v: JSONValue) {
        taskID = v["task_id"]?.stringValue ?? ""
        title = v["title"]?.stringValue ?? ""
        list = v["list"]?.stringValue
        trigger = v["trigger"]?.stringValue ?? ""
        reason = v["reason"]?.stringValue ?? ""
        comment = v["comment"]?["text"]?.stringValue
        commentAuthor = v["comment"]?["author"]?.stringValue
        commentID = v["comment"]?["id"]?.stringValue
        sessionURL = v["session_url"]?.stringValue
    }
}

public enum ClaimResult: Equatable, Sendable {
    case claimed(id: String)
    /// Another runner started it first.
    case taken
}

extension SyncEngine {
    /// What's waiting for one of your agents (or for you, signed in as the agent: "me").
    /// To-dos, and messages in lists' chats (nil from a server without them).
    public func agentWorkQueue(_ agentID: String) async throws -> (tasks: [AgentWorkItem], chat: [ChatWorkItem]?) {
        guard !isOffline else { throw EngineError.offline }
        return try await withNetworkLock {
            // The work queue's older name, which every server answers to.
            let reply = try await transport.request("GET", "/agents/\(agentID)/inbox", [:])
            return ((reply["waiting"]?.arrayValue ?? []).map(AgentWorkItem.init), reply["chat"]?.arrayValue?.map(ChatWorkItem.init))
        }
    }

    /// Claims a work queue item for a runner, so no other runner starts it.
    public func claimAgentWork(_ agentID: String, item: AgentWorkItem, runner: String, sessionURL: String? = nil) async throws -> ClaimResult {
        guard !isOffline else { throw EngineError.offline }
        var params: [String: JSONValue] = ["task_id": .string(item.taskID), "trigger": .string(item.trigger), "runner": .string(runner)]
        if let sessionURL { params["session_url"] = .string(sessionURL) }
        do {
            return try await withNetworkLock {
                let reply = try await transport.request("POST", "/agents/\(agentID)/claims", .object(params))
                return .claimed(id: reply["claim"]?["id"]?.stringValue ?? "")
            }
        } catch let error as ApiError where error.status == 409 || error.status == 422 {
            return .taken
        }
    }

    /// Signed in as an agent: makes a list for someone it shares a list with. It becomes
    /// theirs (owner) and the agent stays on it to fill it in. The agent's own person has it
    /// in their sidebar at once; anyone else is invited to it (`invited`) and accepts.
    /// Returns its id, who it's for, and whether they were invited.
    public func makeListFor(person: String, title: String) async throws -> (listID: String, person: String, invited: Bool) {
        guard !isOffline else { throw EngineError.offline }
        let params: [String: JSONValue] = ["for": .string(person), "title": .string(title)]
        return try await withNetworkLock {
            let reply = try await transport.request("POST", "/agents/me/lists", .object(params))
            return (reply["object"]?["id"]?.stringValue ?? "", reply["for"]?.stringValue ?? person, reply["invited"]?.boolValue == true)
        }
    }
}
