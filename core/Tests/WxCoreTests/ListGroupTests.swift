import Testing
@testable import WxCore

/// Choosing a list, in the sidebar's folders: fixtures/list_groups.json, shared with the server.
@Suite struct ListGroupTests {
    struct Fixture: Decodable {
        struct Case: Decodable { let name: String; let sidebar: [JSONValue]; let without: String?; let groups: [[JSONValue]] }
        let cases: [Case]
    }

    func list(_ id: String) -> ListRecord { ListRecord(id: id, revision: 1, title: id.uppercased(), isInbox: id == "l0") }

    @Test func groups() throws {
        for (n, c) in try Fixtures.load("list_groups.json", as: Fixture.self).cases.enumerated() {
            let items: [Store.SidebarItem] = c.sidebar.enumerated().map { i, item in
                if let id = item.stringValue {
                    return .list(list(id), MembershipRecord(id: "m-\(id)", revision: 1, userID: "u1", listID: id, role: "owner", canInvite: true, status: "accepted", sidebarPosition: "a\(i)"))
                }
                let id = item.arrayValue![0].stringValue!, lists = item.arrayValue![1].arrayValue!.map { list($0.stringValue!) }
                // Private and shared folders are drawn alike.
                if (i + n).isMultiple(of: 2) {
                    return .privateFolder(PrivateFolderRecord(id: id, revision: 1, userID: "u1", title: id.uppercased(), sidebarPosition: "a\(i)"), lists)
                }
                return .sharedFolder(SharedFolderRecord(id: id, revision: 1, title: id.uppercased()),
                                     FolderMembershipRecord(id: "fm-\(id)", revision: 1, userID: "u1", sharedFolderID: id, role: "owner", canInvite: true, status: "accepted", sidebarPosition: "a\(i)"), lists)
            }
            let shown = ListGroup.groups(items, without: c.without)
            #expect(shown.map { $0.folder?.id } == c.groups.map { $0[0].stringValue }, "\(c.name)")
            #expect(shown.map { $0.folder?.title } == c.groups.map { $0[0].stringValue?.uppercased() }, "\(c.name)")
            #expect(shown.map { $0.lists.map(\.id) } == c.groups.map { $0[1].arrayValue!.map { $0.stringValue! } }, "\(c.name)")
            #expect(Set(shown.map(\.id)).count == shown.count)
        }
    }
}
