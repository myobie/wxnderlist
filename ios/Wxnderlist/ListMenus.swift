import CoreTransferable
import SwiftUI
import UIKit
import WxCore

/// A list as plain text (`Store.listAsText`: the title, then a line per open
/// to-do with its checklist), made only when it's copied or shared.
nonisolated struct ListText: Transferable, Sendable {
    let listID: String
    let store: Store

    var text: String { (try? store.listAsText(listID)) ?? "" }

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { (item: ListText) in item.text })
    }
}

/// A list's "Copy as Text" and "Share as Text…", for its menus.
struct ListTextButtons: View {
    @CurrentSession var session
    let list: ListRecord

    var body: some View {
        let item = ListText(listID: list.id, store: session.store)
        Button {
            UIPasteboard.general.string = item.text
            session.showToast(.done("Copied", message: "Copied “\(list.displayName)”"))
        } label: { Label("Copy as Text", icon: "doc.on.doc") }
        ShareLink(item: item, preview: SharePreview(list.displayName)) {
            Label("Share as Text…", icon: "square.and.arrow.up")
        }
    }
}

/// "Move to…" a to-do's other lists, here and in the detail's ⋯ menu. Its own view,
/// so the lists are read when the menu shows, not with every row.
struct MoveToListMenu: View {
    @CurrentSession var session
    let taskID: String
    let listID: String
    var title = "Move to…"

    var body: some View {
        Menu {
            // As the sidebar has them: each folder's lists under its name.
            ForEach((try? session.store.listGroups(without: listID)) ?? []) { group in
                if let folder = group.folder { Section(folder.title) { choices(group.lists) } } else { Section { choices(group.lists) } }
            }
        } label: { Label(title, icon: "arrow.right") }
    }

    func choices(_ lists: [ListRecord]) -> some View {
        ForEach(lists, id: \.id) { l in
            Button(l.displayName) {
                session.move(taskID, toList: l.id)
            }
        }
    }
}

/// Delete List…, Leave List… or Leave Folder… for a list (WxCore `ListLeaving`), asked first in
/// the Mac's words (its `deleteOrLeave`). Made from the store each time it's shown, so the alert
/// says what a fresh launch would (a rename from elsewhere shows in its title at once).
struct ListLeaveAsk {
    let title: String
    let message: String
    let button: String
    let write: @Sendable (SyncEngine) async throws -> Void

    static func make(_ session: Session, listID: String) -> ListLeaveAsk? {
        guard let l = session.list(listID) else { return nil }
        let members = (try? session.store.memberships(ofList: l.id)) ?? []
        let folderMembers = l.sharedFolderID.flatMap { try? session.store.memberships(ofFolder: $0) } ?? []
        switch ListLeaving.choice(me: session.me, list: l, listMemberships: members, folderMemberships: folderMembers) {
        case .delete?:
            let id = l.id
            return .init(title: "Delete “\(l.displayName)”?", message: "Its to-dos are deleted for everyone on the list.", button: "Delete") { try await $0.deleteList(id) }
        case .leaveList(let id)?:
            return .init(title: "Leave “\(l.displayName)”?", message: "You can only come back if someone invites you again.", button: "Leave") { try await $0.removeMembership(id) }
        case .leaveFolder(let id, let folderID)?:
            let folder = ((try? session.store.sidebar()) ?? []).compactMap { if case .sharedFolder(let f, _, _) = $0, f.id == folderID { f.title } else { nil } }.first ?? ""
            return .init(title: "Leave the folder “\(folder)”?",
                         message: "“\(l.displayName)” is yours through the shared folder, so you leave the folder and lose access to every list in it.",
                         button: "Leave") { try await $0.removeFolderMembership(id) }
        case nil:
            return nil
        }
    }
}

/// The open view, for its ⋯ menu (WxCore `ListMenu`): a list or a smart list.
extension TaskSelection {
    @MainActor func menuSubject(_ session: Session) -> ListMenu.Subject? {
        switch self {
        case .list(let id):
            guard let l = session.list(id) else { return nil }
            let leaving = ListLeaving.choice(me: session.me, list: l, listMemberships: (try? session.store.memberships(ofList: l.id)) ?? [],
                                             folderMemberships: l.sharedFolderID.flatMap { try? session.store.memberships(ofFolder: $0) } ?? [])
            return .list(inbox: l.isInbox, leaving: leaving)
        case .smart(let kind):
            return .smart(kind)
        case .saved(let id): return session.store.kept(.saved(id)) == nil ? nil : .saved
        case .search: return .search(empty: session.openQuery(self)?.query.isEmpty ?? true)
        }
    }

    /// The view its Group By pick is kept for.
    var groupedView: GroupedView {
        switch self {
        case .list(let id): .list(id)
        case .smart(let kind): .smart(kind)
        case .saved(let id): .search(id)
        case .search: .search("new")
        }
    }

    /// The key its filter pill's pick is kept under (`Session.itemFilters`): a list's id, "smart:today".
    var filterKey: String {
        switch self {
        case .list(let id): id
        case .smart(let kind): "smart:" + kind.rawValue
        case .saved(let id): "saved:" + id
        case .search: "search"
        }
    }

    var smartKind: Store.SmartList? { if case .smart(let kind) = self { kind } else { nil } }
}

/// The filter pills' row: in a list or a smart list (WxCore `ItemFilter.filters`), drawn only when
/// there's something to filter (ItemFilter.bar has pills: tags, or more than one kind of item),
/// and in Agents for its switcher.
enum PillRow {
    /// The items the pills count: a list's, or a smart list's; nil where there are no pills.
    @MainActor static func items(_ session: Session, selection: TaskSelection) -> [TaskRecord]? {
        guard ItemFilter.filters(smart: selection.smartKind) else { return nil }
        switch selection {
        case .list(let id): return session.list(id) == nil ? nil : (try? session.store.tasks(inList: id)) ?? []
        case .smart(let kind): return (try? session.store.smartList(kind, query: session.openQuery(selection)?.query)) ?? []
        // A search has its own pills.
        case .saved, .search: return nil
        }
    }

    @MainActor static func bar(_ session: Session, selection: TaskSelection) -> ItemFilter.Bar? {
        guard let items = items(session, selection: selection) else { return nil }
        let bar = ItemFilter.bar(for: items, chosen: session.itemFilters[selection.filterKey] ?? .all, smart: selection.smartKind, store: session.store)
        return bar.pills.isEmpty ? nil : bar
    }

    @MainActor static func shows(_ session: Session, selection: TaskSelection) -> Bool {
        shows(selection, bar: bar(session, selection: selection))
    }

    /// With the pills already read.
    static func shows(_ selection: TaskSelection, bar: ItemFilter.Bar?) -> Bool {
        selection.smartKind == .agents || bar != nil
    }
}

/// A list's ⋯: one menu (WxCore `ListMenu`): Group By and Sort By; Show History
/// and Share…; Copy as Text and Share as Text…; Delete or Leave (asked first). Its label is the
/// bar's 48 glass circle, as a to-do's ⋯ is.
struct ListOptionsMenu: View {
    @Environment(\.splitNavigation) private var splitNavigation
    @CurrentSession var session
    let selection: TaskSelection
    let swatch: Swatch
    /// Only what's in it: a folding iPhone's strip has the button.
    var bare = false

    var body: some View {
        let _ = session.version
        if bare { choices } else { menu }
    }

    @ViewBuilder private var choices: some View {
        let sections = Self.sections(selection, session)
        ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
            Section { ForEach(Array(section.enumerated()), id: \.offset) { _, item in self.item(item) } }
        }
    }

    private var menu: some View {
        Menu { choices } label: {
            // On an iPad beside the list's name, plain as the lists' buttons.
            if splitNavigation {
                Image(icon: "ellipsis").foregroundStyle(swatch.buttons).modifier(PaneButton())
            } else {
                DetailControl(symbol: "ellipsis", swatch: swatch)
            }
        }
        .buttonStyle(PressScale())
        .accessibilityLabel("List options")
        .accessibilityIdentifier("list-menu")
    }

    static func sections(_ selection: TaskSelection, _ session: Session) -> [[ListMenu.Item]] {
        guard let subject = selection.menuSubject(session) else { return [] }
        return ListMenu.phoneSections(subject, standard: selection.smartKind.map { session.store.kept(.smart($0)) == .standard($0) } ?? true)
    }

    @ViewBuilder func item(_ item: ListMenu.Item) -> some View {
        switch item {
        case .groupBy:
            let view = selection.groupedView
            Menu {
                Picker(item.title, selection: Binding(get: { session.grouping(view) }, set: { session.pickGrouping(view, $0) })) {
                    ForEach(Grouping.choices(smart: view.smart), id: \.self) { Text($0.label).tag($0) }
                }
            } label: { Label(item.title, icon: item.symbol) }
        case .sortBy:
            if case .list(let id) = selection {
                let inbox = session.list(id)?.isInbox == true
                Menu {
                    Picker(item.title, selection: Binding(
                        get: { ListMenu.checkedSort(((try? session.store.preference(forList: id)) ?? nil)?.sort, inbox: inbox) },
                        set: { sort in session.perform { try await $0.setSort(listID: id, sort) } })) {
                        // The iPhone's words in sentence case, as its Settings and pickers write them.
                        ForEach(ListMenu.sortChoices(inbox: inbox), id: \.value) { Text(Self.sentence($0.title)).tag($0.value) }
                    }
                } label: { Label(item.title, icon: item.symbol) }
            }
        case .showHistory:
            if case .list(let id) = selection { Button { session.showListHistory = id } label: { Label(item.title, icon: item.symbol) } }
        case .share:
            if case .list(let id) = selection { Button { session.sharing = .list(id) } label: { Label(item.title, icon: item.symbol) } }
        case .copyLink:
            if case .list(let id) = selection, let l = session.list(id) { Button { session.copyLink(l) } label: { Label(item.title, icon: item.symbol) } }
        case .copyAsText:
            // Copy as Text and Share as Text… are ListTextButtons, as the sidebar's menu has them.
            if case .list(let id) = selection, let l = session.list(id) { ListTextButtons(list: l) }
        case .editQuery:
            Button { session.editQuery(selection) } label: { Label(item.title, icon: item.symbol) }
        case .useDefault:
            if let kind = selection.smartKind { Button { session.useDefaultQuery(kind) } label: { Label(item.title, icon: item.symbol) } }
        case .saveSearch:
            if let query = session.openQuery(selection)?.query { Button { session.name(.new(query)) } label: { Label(item.title, icon: item.symbol) } }
        case .rename:
            if case .saved(let id) = selection { Button { session.name(.rename(id)) } label: { Label(item.title, icon: item.symbol) } }
        case .deleteSearch:
            if case .saved(let id) = selection { Button(role: .destructive) { session.deletingSearch = id } label: { Label(item.title, icon: item.symbol) } }
        case .shareAsText, .openInNewWindow, .openChatInNewWindow, .duplicate, .moveToFolder, .moveToSharedFolder:
            EmptyView()
        case .leave:
            if case .list(let id) = selection {
                Button(role: .destructive) { session.askingToLeave = id } label: { Label(item.title, icon: item.symbol) }
            }
        }
    }

    /// "Shared Order" → "Shared order".
    static func sentence(_ title: String) -> String {
        guard let space = title.firstIndex(of: " ") else { return title }
        return String(title[..<space]) + title[space...].lowercased()
    }
}

/// The ⋯ menu's Delete or Leave, asked: an alert with the Mac's title, message and buttons
/// (ListLeaveAsk), showing while `Session.askingToLeave` is the list on screen. Yes writes it and
/// goes back to the lists.
struct LeaveListPrompt: ViewModifier {
    @CurrentSession var session
    let selection: TaskSelection

    func body(content: Content) -> some View {
        let _ = session.version  // a rename from elsewhere redraws the ask
        // The words for the list on screen, asked or not: the alert's view is there before it's
        // asked (presenting from a view made at that moment fails while the ⋯ menu is closing).
        let onScreen: String? = { if case .list(let id) = selection { id } else { nil } }()
        let words = onScreen.flatMap { ListLeaveAsk.make(session, listID: $0) }
        let ask = session.askingToLeave != nil && session.askingToLeave == onScreen ? words : nil
        // A presented alert keeps the words it opened with, so the alert hangs off a view named by them:
        // when a rename changes them, it is presented again with the new ones, as a fresh launch draws it.
        content.background {
            Color.clear
                .alert(ask?.title ?? "", isPresented: Binding(get: { ask != nil }, set: { if !$0 { session.askingToLeave = nil } }), presenting: ask) { ask in
                    Button(ask.button, role: .destructive) {
                        session.askingToLeave = nil
                        session.perform(ask.write)
                        session.path = []
                    }
                    Button("Cancel", role: .cancel) { session.askingToLeave = nil }
                } message: { ask in Text(ask.message) }
                .id(words.map { $0.title + $0.message + $0.button })
        }
    }
}

/// The filter pills' sideways scroller: its trailing 28 points fade out while there are more
/// pills past the edge (where the Group by pill sits). Whether it fades comes from the scroll
/// view's own geometry, not from the list's data.
struct FadingPillScroller<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var more = false

    static var fadeWidth: CGFloat { 28 }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) { content }
            .onScrollGeometryChange(for: Bool.self) { g in
                g.contentSize.width - g.contentOffset.x - g.containerSize.width > 0.5
            } action: { _, now in more = now }
            .mask {
                HStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, more ? .clear : .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: Self.fadeWidth)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityValue(more ? "more" : "")
    }
}
