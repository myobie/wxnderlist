import Foundation

/// The lists as the sidebar has them, for choosing one ("Move to List", ⌘K's Move to and Add to):
/// the Inbox first, then lists and folders in the sidebar's order. Lists outside folders that
/// follow each other are one group with no folder. A folder with nothing to choose isn't there.
/// fixtures/list_groups.json; the server's is `Wx.ListGroups`.
public struct ListGroup: Equatable, Sendable, Identifiable {
    public struct Folder: Equatable, Sendable {
        public let id: String
        public let title: String
        public init(id: String, title: String) { (self.id, self.title) = (id, title) }
    }

    /// The folder these lists are in; nil: none.
    public let folder: Folder?
    public private(set) var lists: [ListRecord]

    public init(folder: Folder? = nil, lists: [ListRecord]) { (self.folder, self.lists) = (folder, lists) }

    /// A folder's own id, or its first list's.
    public var id: String { folder.map { "folder:" + $0.id } ?? "lists:" + (lists.first?.id ?? "") }

    /// `without`: a list that isn't a choice (the one the to-do is in).
    public static func groups(_ items: [Store.SidebarItem], without: String? = nil) -> [ListGroup] {
        var out: [ListGroup] = []
        func add(_ folder: Folder?, _ lists: [ListRecord]) {
            let lists = lists.filter { $0.id != without }
            guard !lists.isEmpty else { return }
            if folder == nil, let last = out.indices.last, out[last].folder == nil {
                out[last].lists += lists
            } else {
                out.append(ListGroup(folder: folder, lists: lists))
            }
        }
        for case .list(let list, _) in items where list.isInbox { add(nil, [list]) }
        for item in items {
            switch item {
            case .list(let list, _): if !list.isInbox { add(nil, [list]) }
            case .privateFolder(let f, let lists): add(Folder(id: f.id, title: f.title), lists)
            case .sharedFolder(let f, _, let lists): add(Folder(id: f.id, title: f.title), lists)
            }
        }
        return out
    }
}

extension Store {
    public func listGroups(without: String? = nil) throws -> [ListGroup] { ListGroup.groups(try sidebar(), without: without) }
}
