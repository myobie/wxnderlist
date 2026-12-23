import Foundation
import Testing
@testable import WxCore

/// The sidebar's shared mark, read from the store: fixtures/share_mark.json, shared with the server.
struct ShareMarkTests {
    struct File: Decodable { var cases: [Case] }
    struct Case: Decodable { var name: String; var folder: Bool; var members: [Member]; var faces: [String]; var more: Int; var label: String? }
    struct Member: Decodable { var user: String; var name: String; var kind: String; var status: String? }

    @Test func marksMatchTheFixture() throws {
        for c in try Fixtures.load("share_mark.json", as: File.self).cases {
            let store = try Store()
            try store.write { db in
                try db.execute(sql: "INSERT INTO meta (key, value) VALUES ('user_id', 'me')")
                for (i, m) in c.members.enumerated() {
                    try UserRecord(id: m.user, revision: 1, rootID: nil, name: m.name, email: "", avatarKey: nil, kind: m.kind, ownerID: nil).insert(db)
                    let role = i == 0 ? "owner" : "editor", status = m.status ?? "accepted"
                    if c.folder {
                        try FolderMembershipRecord(id: "m\(i)", revision: 1, userID: m.user, sharedFolderID: "x", role: role, canInvite: false, status: status, invitedByID: nil, sidebarPosition: "a0").insert(db)
                    } else {
                        try MembershipRecord(id: "m\(i)", revision: 1, userID: m.user, listID: "x", role: role, canInvite: false, status: status, invitedByID: nil, sidebarPosition: "a0", privateFolderID: nil).insert(db)
                    }
                }
            }
            let mark = try store.shareMarks()["x"]
            #expect(mark?.faces.map(\.id) ?? [] == c.faces, "\(c.name)")
            #expect(mark?.more ?? 0 == c.more, "\(c.name)")
            #expect(mark?.label == c.label, "\(c.name)")
        }
    }

    @Test func itIsNeverWiderThanTwoCircles() throws {
        func mark(_ n: Int) throws -> ShareMark { try #require(ShareMark(people: (1...n).map { .init(id: "\($0)", name: "Person \($0)") })) }
        #expect(try mark(1).width(ShareMark.stack) == 16)
        for n in [2, 3, 12, 99] { #expect(try mark(n).width(ShareMark.stack) == 29) }
        #expect(try mark(3).moreText == "+2")
        #expect(try mark(10).moreText == "+9")
        #expect(try mark(11).moreText == "9+")
        #expect(try mark(2).moreText == nil)
    }
}
