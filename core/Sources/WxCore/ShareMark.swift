import Foundation
import GRDB

/// The faces on a shared list's or folder's row in the sidebar: the other people in it, in the
/// order they joined. Agents show no face. `fixtures/share_mark.json` holds the cases, shared
/// with `Wx.ShareMark`.
public struct ShareMark: Sendable, Equatable {
    public struct Person: Sendable, Equatable {
        public let id: String
        public let name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public let people: [Person]

    /// Nil with no one else in it: no mark.
    public init?(people: [Person]) {
        guard !people.isEmpty else { return nil }
        self.people = people
    }

    /// Whose faces show: up to two people, else the first, with a count of the rest after it.
    /// So it is never wider than two.
    public var faces: [Person] { people.count <= 2 ? people : Array(people.prefix(1)) }

    /// How many people the count stands for (0: no count).
    public var more: Int { people.count - faces.count }

    /// The count's words: only the number (at most two digits: a list has at most 100 members).
    public var moreText: String? { more == 0 ? nil : "\(more)" }

    /// Up to three names, then how many others.
    public var label: String {
        let names = people.prefix(3).map(\.name), others = people.count - names.count
        let all = others == 0 ? names : names + [others == 1 ? "1 other" : "\(others) others"]
        guard let last = all.last, all.count > 1 else { return "Shared with \(names[0])" }
        return "Shared with \(all.dropLast().joined(separator: ", ")) and \(last)"
    }

    /// The circles' size and overlap on the Mac (and the web), beside 14 point names.
    public static let stack = AvatarStack(size: 16, overlap: 3, gap: 1, initialsScale: 0.5)
    /// On the phones, beside 17 point names.
    public static let phoneStack = AvatarStack(size: 20, overlap: 4, gap: 1.25, initialsScale: 0.5)

    /// How wide the mark is: one circle, or two overlapping.
    public func width(_ stack: AvatarStack) -> Double { people.count == 1 ? stack.size : 2 * stack.size - stack.overlap }
}

extension Store {
    /// Every shared list's and shared folder's mark by its id, in two queries. A membership's id
    /// is a UUIDv7, so its order is when it was made.
    public func shareMarks() throws -> [String: ShareMark] {
        let me = try currentUserID() ?? ""
        return try read { db in
            var people: [String: [ShareMark.Person]] = [:]
            for (table, column) in [("list_memberships", "list_id"), ("folder_memberships", "shared_folder_id")] {
                let rows = try Row.fetchAll(db, sql: """
                    SELECT m.\(column) AS id, u.id AS user_id, u.name FROM \(table) m JOIN users u ON u.id = m.user_id
                    WHERE m.status = 'accepted' AND u.id <> ? AND COALESCE(u.kind, '') <> 'agent' ORDER BY m.id
                    """, arguments: [me])
                for row in rows { people[row["id"], default: []].append(.init(id: row["user_id"], name: row["name"])) }
            }
            return people.compactMapValues(ShareMark.init(people:))
        }
    }
}
