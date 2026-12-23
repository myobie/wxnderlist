import Foundation
import GRDB

/// The mark on a list's or shared folder's row in the sidebar: other people are in it. Agents
/// don't count. `fixtures/share_mark.json` holds the cases, shared with `Wx.ShareMark`.
public struct ShareMark: Sendable, Equatable {
    /// The other people in it, in the order they joined.
    public let names: [String]

    /// Nil with no one else in it: no mark.
    public init?(names: [String]) {
        guard !names.isEmpty else { return nil }
        self.names = names
    }

    /// Its drawing (`WxIcon`), 16 by 16.
    public static let symbol = "person.2.16"

    /// Up to three names, then how many others.
    public var label: String {
        let named = Array(names.prefix(3)), others = names.count - named.count
        let all = others == 0 ? named : named + [others == 1 ? "1 other" : "\(others) others"]
        guard let last = all.last, all.count > 1 else { return "Shared with \(names[0])" }
        return "Shared with \(all.dropLast().joined(separator: ", ")) and \(last)"
    }
}

extension Store {
    /// Every shared list's and shared folder's mark by its id, in two queries. A membership's id
    /// is a UUIDv7, so its order is when it was made.
    public func shareMarks() throws -> [String: ShareMark] {
        let me = try currentUserID() ?? ""
        return try read { db in
            var people: [String: [String]] = [:]
            for (table, column) in [("list_memberships", "list_id"), ("folder_memberships", "shared_folder_id")] {
                let rows = try Row.fetchAll(db, sql: """
                    SELECT m.\(column) AS id, u.name FROM \(table) m JOIN users u ON u.id = m.user_id
                    WHERE m.status = 'accepted' AND u.id <> ? AND COALESCE(u.kind, '') <> 'agent' ORDER BY m.id
                    """, arguments: [me])
                for row in rows { people[row["id"], default: []].append(row["name"]) }
            }
            return people.compactMapValues(ShareMark.init(names:))
        }
    }
}
