import Foundation
import GRDB

/// A synced entity as stored locally and sent over the wire.
///
/// `revision` is the last revision confirmed by the server through the walk
/// or a write reply ("dry paint"). It is 0 for something created locally and
/// not synced yet, and -1 for a row first seen as a live update, which the
/// next walk will refetch.
public protocol SyncRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    static var entityType: EntityType { get }
    var id: String { get }
    var revision: Int { get set }
    /// Fields a client may change, by wire name. Used by the three-way merge.
    static var editableFields: [String] { get }
    /// True for entities with no children in the tree. Only a leaf's stored
    /// revision may move forward from a write reply; a parent's stored
    /// revision moves only when the walk has applied its subtree.
    static var isLeaf: Bool { get }
}

extension SyncRecord {
    public static var isLeaf: Bool { entityType.isLeaf }
}

public enum EntityType: String, Codable, Sendable, CaseIterable {
    case root
    case user
    case list
    case listMembership = "list_membership"
    case task
    case privateFolder = "private_folder"
    case sharedFolder = "shared_folder"
    case folderMembership = "folder_membership"
    case listPreference = "list_preference"
    case setting
    case note
    case comment
    case file
    case reminder
    case readMarker = "read_marker"
    case subtask
    case itemLink = "item_link"
    case link
    case page
    case message

    public var table: String {
        switch self {
        case .root: "roots"
        case .user: "users"
        case .list: "lists"
        case .listMembership: "list_memberships"
        case .task: "tasks"
        case .privateFolder: "private_folders"
        case .sharedFolder: "shared_folders"
        case .folderMembership: "folder_memberships"
        case .listPreference: "list_preferences"
        case .setting: "settings"
        case .note: "notes"
        case .comment: "comments"
        case .file: "files"
        case .reminder: "reminders"
        case .readMarker: "read_markers"
        case .subtask: "subtasks"
        case .itemLink: "item_links"
        case .link: "links"
        case .page: "pages"
        case .message: "messages"
        }
    }

    /// Children of a list (they carry `list_id` and sync per list).
    public var isListChild: Bool { [.task, .note, .comment, .file, .subtask, .itemLink, .link, .page, .message].contains(self) }

    /// Owned by the user and synced at the user level, fetched in full.
    public var isUserLevel: Bool { [.privateFolder, .listPreference, .setting, .reminder, .readMarker].contains(self) }

    /// The server path for this type.
    public var path: String { "/\(table)" }

    /// See `SyncRecord.isLeaf`.
    public var isLeaf: Bool { isListChild || isUserLevel }
}

public struct RootRecord: SyncRecord {
    public static let entityType = EntityType.root
    public static let databaseTableName = "roots"
    public static let editableFields: [String] = []
    public var id: String
    public var revision: Int
}

public struct UserRecord: SyncRecord {
    public static let entityType = EntityType.user
    public static let databaseTableName = "users"
    public static let editableFields = ["name", "avatar_key"]
    public var id: String
    public var revision: Int
    public var rootID: String?
    public var name: String
    public var email: String
    public var avatarKey: String?
    /// "person" or "agent" (an AI member someone owns and runs).
    public var kind: String?
    public var ownerID: String?
    /// An agent's colour key (AgentColor): its owner picks it; nil until then.
    public var agentColor: String? = nil
    /// Whose work an agent takes: "owner" or "anyone" in its lists.
    public var pickupFrom: String? = nil

    public var isAgent: Bool { kind == "agent" }

    enum CodingKeys: String, CodingKey {
        case id, revision, name, email, kind
        case rootID = "root_id"
        case avatarKey = "avatar_key"
        case ownerID = "owner_id"
        case agentColor = "agent_color"
        case pickupFrom = "pickup_from"
    }
}

public struct ListRecord: SyncRecord {
    public static let entityType = EntityType.list
    public static let databaseTableName = "lists"
    public static let editableFields = ["title", "position"]
    public var id: String
    public var revision: Int
    /// When the server made it and last changed it (its clock, ISO 8601; never edited here).
    /// Nil until the server has answered, and on rows saved before v20.
    public var createdAt: String? = nil
    public var updatedAt: String? = nil
    public var title: String
    public var position: String
    public var isInbox: Bool
    public var sharedFolderID: String?
    public var createdByID: String?

    public init(id: String, revision: Int = 0, title: String, position: String = "a0", isInbox: Bool = false,
                sharedFolderID: String? = nil, createdByID: String? = nil) {
        self.id = id
        self.revision = revision
        self.title = title
        self.position = position
        self.isInbox = isInbox
        self.sharedFolderID = sharedFolderID
        self.createdByID = createdByID
    }

    enum CodingKeys: String, CodingKey {
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case id, revision, title, position
        case isInbox = "is_inbox"
        case sharedFolderID = "shared_folder_id"
        case createdByID = "created_by_id"
    }
}

public struct MembershipRecord: SyncRecord {
    public static let entityType = EntityType.listMembership
    public static let databaseTableName = "list_memberships"
    public static let editableFields = ["role", "can_invite", "status", "sidebar_position", "private_folder_id"]
    public var id: String
    public var revision: Int
    public var userID: String
    public var listID: String
    public var role: String
    public var canInvite: Bool
    public var status: String
    public var invitedByID: String?
    public var sidebarPosition: String
    public var privateFolderID: String?

    public var isAccepted: Bool { status == "accepted" }

    enum CodingKeys: String, CodingKey {
        case id, revision, role, status
        case userID = "user_id"
        case listID = "list_id"
        case canInvite = "can_invite"
        case invitedByID = "invited_by_id"
        case sidebarPosition = "sidebar_position"
        case privateFolderID = "private_folder_id"
    }
}

public struct TaskRecord: SyncRecord {
    public static let entityType = EntityType.task
    public static let databaseTableName = "tasks"
    public static let isLeaf = true
    public static let editableFields = [
        "list_id", "title", "position", "starred", "due_date", "recurrence_type", "recurrence_interval",
        "recurrence_days", "recurrence_from", "completed", "assignee_id", "kind", "url",
    ]
    public var id: String
    public var revision: Int
    /// When the server made it and last changed it (its clock, ISO 8601; never edited here).
    /// Nil until the server has answered, and on rows saved before v20.
    public var createdAt: String? = nil
    public var updatedAt: String? = nil
    public var listID: String
    public var title: String
    public var position: String
    public var starred: Bool
    public var dueDate: String?
    public var recurrenceType: String?
    public var recurrenceInterval: Int?
    /// A weekly repeat's weekdays (ISO: Monday 1 … Sunday 7), sorted; nil repeats on the due date's day.
    public var recurrenceDays: [Int]?
    /// What a repeat counts from: nil, its due date; "completed", the day it's completed.
    public var recurrenceFrom: String?
    public static let fromCompletion = "completed"
    public var repeatsFromCompletion: Bool { recurrenceType != nil && recurrenceFrom == Self.fromCompletion }
    public var completed: Bool
    public var completedAt: String?
    public var completedByID: String?
    public var createdVia: String?
    public var assignedVia: String?
    public var completedVia: String?
    public var agentClaimed: Bool?
    public var assigneeID: String?
    public var assignedByID: String?
    /// When it was last assigned (the server's clock; read-only). Nil on rows saved before v16.
    public var assignedAt: String?
    public var createdByID: String?
    /// Stored optional so rows saved before mixed lists still decode.
    var kindValue: String?
    /// What the item is: a to-do, a page, a link or a file (mixed lists). Only to-dos complete.
    public var kind: Kind {
        get { kindValue.flatMap(Kind.init(rawValue:)) ?? .todo }
        set { kindValue = newValue.rawValue }
    }
    /// A link item's address.
    public var url: String?

    public enum Kind: String, Sendable, CaseIterable, Codable {
        case todo, page, link, file

        /// "note" is what a page item was called before: rows and old apps
        /// still say it, and it reads as a page.
        public init?(rawValue: String) {
            switch rawValue {
            case "todo": self = .todo
            case "page", "note": self = .page
            case "link": self = .link
            case "file": self = .file
            default: return nil
            }
        }
    }

    public var isTodo: Bool { kind == .todo }

    /// The address whose preview the item's detail shows under its title: a link's, and also
    /// the address a link keeps after it's turned into a to-do or a page (turning it back makes
    /// it a link again). Not a file item's: its own file shows there.
    public var previewAddress: String? {
        guard kind != .file, let url = url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else { return nil }
        return url
    }

    /// The longest title a to-do takes: a row shows one line (the server's `Wx.Task.max_title`).
    public static let maxTitle = 255

    /// A title cut to fit `maxTitle` (`split`'s title).
    public static func fit(_ title: String) -> String { split(title).title }

    /// A title that's too long ends at the last word that fits, and `rest` is what's left, for the
    /// top of the to-do's page: nothing typed is lost. Nil `rest` when it fits. Counted in characters
    /// as people see them. The server's `Wx.Task.split_title` is the same (fixtures/long_titles.json).
    public static func split(_ title: String, max: Int = maxTitle) -> (title: String, rest: String?) {
        guard title.count > max else { return (title, nil) }
        let chars = Array(title)
        let cut = chars[max].isWhitespace ? max : (chars[1..<max].lastIndex(where: \.isWhitespace) ?? max)
        var head = String(chars[..<cut])
        while head.last?.isWhitespace == true { head.removeLast() }
        let rest = String(chars[cut...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (head, rest.isEmpty ? nil : rest)
    }

    public init(id: String, revision: Int = 0, listID: String, title: String, position: String,
                starred: Bool = false, dueDate: String? = nil, recurrenceType: String? = nil,
                recurrenceInterval: Int? = nil, completed: Bool = false, completedAt: String? = nil,
                completedByID: String? = nil, assigneeID: String? = nil, assignedByID: String? = nil,
                createdByID: String? = nil) {
        self.id = id
        self.revision = revision
        self.listID = listID
        self.title = title
        self.position = position
        self.starred = starred
        self.dueDate = dueDate
        self.recurrenceType = recurrenceType
        self.recurrenceInterval = recurrenceInterval
        self.completed = completed
        self.completedAt = completedAt
        self.completedByID = completedByID
        self.assigneeID = assigneeID
        self.assignedByID = assignedByID
        self.createdByID = createdByID
        self.kindValue = "todo"
    }

    enum CodingKeys: String, CodingKey {
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case id, revision, title, position, starred, completed
        case listID = "list_id"
        case dueDate = "due_date"
        case recurrenceType = "recurrence_type"
        case recurrenceInterval = "recurrence_interval"
        case recurrenceDays = "recurrence_days"
        case recurrenceFrom = "recurrence_from"
        case completedAt = "completed_at"
        case completedByID = "completed_by_id"
        case createdVia = "created_via"
        case assignedVia = "assigned_via"
        case completedVia = "completed_via"
        case agentClaimed = "agent_claimed"
        case assigneeID = "assignee_id"
        case assignedByID = "assigned_by_id"
        case assignedAt = "assigned_at"
        case createdByID = "created_by_id"
        case kindValue = "kind"
        case url
    }
}

/// Per-person sidebar grouping. Grants nothing; lists are placed in it through
/// `MembershipRecord.privateFolderID`.
public struct PrivateFolderRecord: SyncRecord {
    public static let entityType = EntityType.privateFolder
    public static let databaseTableName = "private_folders"
    public static let editableFields = ["title", "sidebar_position"]
    public var id: String
    public var revision: Int
    public var userID: String
    public var title: String
    public var sidebarPosition: String

    enum CodingKeys: String, CodingKey {
        case id, revision, title
        case userID = "user_id"
        case sidebarPosition = "sidebar_position"
    }
}

/// A container that grants access to every list in it.
public struct SharedFolderRecord: SyncRecord {
    public static let entityType = EntityType.sharedFolder
    public static let databaseTableName = "shared_folders"
    public static let editableFields = ["title"]
    public var id: String
    public var revision: Int
    public var title: String
    public var createdByID: String?

    enum CodingKeys: String, CodingKey {
        case id, revision, title
        case createdByID = "created_by_id"
    }
}

public struct FolderMembershipRecord: SyncRecord {
    public static let entityType = EntityType.folderMembership
    public static let databaseTableName = "folder_memberships"
    public static let editableFields = ["role", "can_invite", "status", "sidebar_position"]
    public var id: String
    public var revision: Int
    public var userID: String
    public var sharedFolderID: String
    public var role: String
    public var canInvite: Bool
    public var status: String
    public var invitedByID: String?
    public var sidebarPosition: String

    public var isAccepted: Bool { status == "accepted" }

    enum CodingKeys: String, CodingKey {
        case id, revision, role, status
        case userID = "user_id"
        case sharedFolderID = "shared_folder_id"
        case canInvite = "can_invite"
        case invitedByID = "invited_by_id"
        case sidebarPosition = "sidebar_position"
    }
}

/// One person's view of one list: how they sort it, their private manual order, what they group it by,
/// and how far they've read its chat.
public struct ListPreferenceRecord: SyncRecord {
    public static let entityType = EntityType.listPreference
    public static let databaseTableName = "list_preferences"
    public static let editableFields = ["sort", "manual_order", "group_by", "chat_read_through_id"]
    public var id: String
    public var revision: Int
    public var userID: String
    public var listID: String
    /// `shared`, `alpha`, `recent`, `due` or `manual` (`ListSort`).
    public var sort: String
    public var manualOrder: [String]
    /// A `Grouping`'s raw value; nil when none was picked. Read it with `Store.chosenGrouping`.
    public var groupBy: String?
    /// The last message seen in the list's chat (`Store.unreadMessages`).
    public var chatReadThroughID: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, revision, sort
        case chatReadThroughID = "chat_read_through_id"
        case groupBy = "group_by"
        case userID = "user_id"
        case listID = "list_id"
        case manualOrder = "manual_order"
    }
}

extension SyncRecord {
    /// The record as a JSON object, keyed by wire names.
    /// The record as the server takes it. An editable field that's nil is sent
    /// as null (synthesized Codable leaves it out, and a write that leaves a
    /// field out keeps the server's value: clearing a due date never got there).
    public func json() throws -> [String: JSONValue] {
        var object = try JSONValue.from(self).objectValue ?? [:]
        for field in Self.editableFields where object[field] == nil { object[field] = Self.unsetDefaults[field] ?? .null }
        return object
    }

    /// Fields that are never null on the server, with what an unset one means
    /// (rows saved before the field existed have none locally): a to-do's kind
    /// is "todo". Sent instead of null.
    static var unsetDefaults: [String: JSONValue] { ["kind": "todo"] }

    public static func decode(_ value: JSONValue) throws -> Self {
        try value.decode(as: Self.self)
    }
}
