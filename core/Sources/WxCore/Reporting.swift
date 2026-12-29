import Foundation

/// The Report or Block dialog, the same on every client (docs/features.md, Report and block;
/// the web's `WxWeb.Reporting`): what's being reported, who it's about, and every sentence the
/// dialog says. The apps draw it; what it says and when it's offered is decided here.
public struct ReportPrompt: Sendable, Equatable {
    public enum What: String, Sendable { case invitation, comment, message, person }

    public let target: ReportTarget
    /// Who's reported (and blocked with "Also block"): the inviter, the comment's or message's author, or the person.
    public let personID: String
    public let name: String
    /// Blocked already: no "Also block" and no "Block without reporting".
    public let blocked: Bool

    /// Nil for yourself (never offered), or with no one to report (an invitation without an inviter).
    public init?(target: ReportTarget, personID: String?, name: String, me: String, blocked: Bool) {
        guard let personID, personID != me else { return nil }
        self.target = target
        self.personID = personID
        self.name = name.isEmpty ? "Someone" : name
        self.blocked = blocked
    }

    /// An unanswered invitation to a list, from whoever sent it.
    public static func listInvitation(_ m: MembershipRecord, store: Store, me: String) -> ReportPrompt? {
        guard !m.isAccepted else { return nil }
        return make(.listInvitation(m.id), m.invitedByID, store: store, me: me)
    }

    /// An unanswered invitation to a shared folder, from whoever sent it.
    public static func folderInvitation(_ m: FolderMembershipRecord, store: Store, me: String) -> ReportPrompt? {
        guard !m.isAccepted else { return nil }
        return make(.folderInvitation(m.id), m.invitedByID, store: store, me: me)
    }

    /// Someone else's comment (nil for your own).
    public static func comment(_ c: CommentRecord, store: Store, me: String) -> ReportPrompt? {
        make(.comment(c.id), c.authorID, store: store, me: me)
    }

    /// Someone else's message in a list's chat (nil for your own).
    public static func message(_ m: MessageRecord, store: Store, me: String) -> ReportPrompt? {
        make(.message(m.id), m.authorID, store: store, me: me)
    }

    /// A person (nil for yourself).
    public static func person(_ userID: String, store: Store, me: String) -> ReportPrompt? {
        make(.person(userID), userID, store: store, me: me)
    }

    static func make(_ target: ReportTarget, _ personID: String?, store: Store, me: String) -> ReportPrompt? {
        guard let personID else { return nil }
        let user = (try? store.fetch(UserRecord.self, id: personID)) ?? nil
        let block = ((try? store.blocks()) ?? []).first { $0.blockedUserID == personID }
        return ReportPrompt(target: target, personID: personID, name: user?.name ?? block?.blockedName ?? "", me: me, blocked: block != nil)
    }

    public var what: What {
        switch target {
        case .listInvitation, .folderInvitation: .invitation
        case .comment: .comment
        case .message: .message
        case .person: .person
        }
    }

    /// The menu item that opens it.
    public var menuTitle: String { title + "…" }
    public var title: String {
        switch what {
        case .comment: "Report Comment"
        case .message: "Report Message"
        case .invitation, .person: "Report or Block"
        }
    }

    public var intro: String {
        switch what {
        case .invitation: "Report this invitation from \(name) to the people who run Wxnderlist?"
        case .comment: "Report this comment by \(name) to the people who run Wxnderlist?"
        case .message: "Report this message by \(name) to the people who run Wxnderlist?"
        case .person: "Report \(name) to the people who run Wxnderlist?"
        }
    }

    public var privacy: String {
        let what = switch self.what {
        case .invitation: "the list or folder's name"
        case .comment: "the comment"
        case .message: "the message"
        case .person: "when you report"
        }
        return "We'll see who you are, who you're reporting, \(what) and your note. They won't know you reported them."
    }

    public static let notePlaceholder = "What happened? (optional)"
    /// The "Also block" checkbox (not shown when blocked already).
    public var alsoBlockTitle: String { "Also block \(name)" }
    /// On for an invitation (someone you may not know), off otherwise.
    public var alsoBlockByDefault: Bool { what == .invitation }
    /// Instead of the checkbox, when they're blocked already.
    public var blockedAlready: String { "You've blocked \(name)." }

    public static let reportButton = "Report"
    public static let blockButton = "Block without reporting"
    /// The question before Block without reporting.
    public var blockQuestion: String { "Block \(name)?" }
    public static let blockExplanation = "Their invitations won't reach you, and any waiting are declined. They aren't told. You can unblock them in Settings."
    public static let blockConfirm = "Block"

    /// After Report.
    public static let thanks = "Thanks for telling us. We'll look at it soon."
    /// Under the thanks when the report blocked them too (or they were blocked already).
    public func blockedNote(_ blocked: Bool) -> String? {
        blocked ? "\(name) is blocked: their invitations won't reach you. Settings lists who you've blocked." : nil
    }
    /// After Block without reporting.
    public var blockedDone: String { "\(name) is blocked. Their invitations won't reach you. Settings lists who you've blocked." }

    /// What the dialog says when sending fails: offline, a connection is needed (these are never queued).
    public static let needsConnection = "Reporting and blocking need a connection to the server. Try again when you're online."
    public static func failure(_ error: Error) -> String {
        if case SyncEngine.EngineError.offline = error { return needsConnection }
        // The server didn't answer (no network, or it's down): the same.
        if error is URLError { return needsConnection }
        if let api = error as? ApiError, let message = api.body["message"]?.stringValue { return message }
        return (error as? LocalizedError)?.errorDescription ?? needsConnection
    }

    /// Sends it: a report (with the note, and the block when asked for and not blocked already), or
    /// with `blockOnly` just the block. Returns whether they're blocked now.
    public func send(_ engine: SyncEngine, note: String, alsoBlock: Bool, blockOnly: Bool = false) async throws -> Bool {
        if blockOnly {
            if !blocked { try await engine.block(userID: personID) }
            return true
        }
        let block = alsoBlock && !blocked
        try await engine.report(target, note: note, alsoBlock: block)
        return blocked || block
    }
}

/// Settings ▸ Blocked People: who you've blocked, by name and email, with Unblock.
public enum BlockedPeople {
    public struct Row: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        /// Their email under the name, when it isn't what the name shows already.
        public let email: String?
    }

    public static func rows(_ store: Store) -> [Row] {
        ((try? store.blocks()) ?? []).map { b in
            Row(id: b.id, name: b.displayName, email: b.blockedEmail.flatMap { $0.isEmpty || $0 == b.displayName ? nil : $0 })
        }
    }

    public static let title = "Blocked People"
    public static let empty = "You haven't blocked anyone."
    public static let explanation = "People you block can't invite you to lists or shared folders. They aren't told."
    public static let unblock = "Unblock"
}

extension SharingSheet.Row {
    /// Report or Block… is on everyone in the sheet but you.
    public var reportable: Bool { !isMe }
}
