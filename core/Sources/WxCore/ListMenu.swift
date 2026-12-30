import Foundation

/// The menu behind a list's ⋯. Each client draws it with its own stock menu (an `NSMenu`, a SwiftUI
/// `Menu`) from these sections; a separator goes between each two. The Mac's has more
/// (`macSections`), and a right-click on a list in its sidebar is the same menu without the first section.
///
///   1. Group By ▸ (where the view has choices: `Grouping.choices`), Sort By ▸ (lists only).
///   2. Show History, Share… (lists other than the Inbox).
///   3. Copy Link, Copy as Text, Share as Text… (lists).
///   4. Delete List…, Leave List… or Leave Folder… (`ListLeaving`; never the Inbox), asked first.
///
/// Sections with nothing in them aren't there (so no separator beside them). No subtitles or
/// values: the current choice shows only as the check inside its submenu.
public enum ListMenu {
    public enum Item: Equatable, Sendable {
        case groupBy, sortBy, showHistory, share, copyLink, copyAsText, shareAsText
        /// The Mac's alone.
        case openInNewWindow, openChatInNewWindow, rename, duplicate, moveToFolder, moveToSharedFolder
        case leave(ListLeaving)
        /// The phones', for what a smart list or a search looks for.
        case editQuery, useDefault, saveSearch, deleteSearch

        /// Its words (title case, as both platforms' menus write them).
        public var title: String {
            switch self {
            case .groupBy: "Group By"
            case .sortBy: "Sort By"
            case .showHistory: "Show History"
            case .share: "Share…"
            case .copyLink: "Copy Link"
            case .copyAsText: "Copy as Text"
            case .shareAsText: "Share as Text…"
            case .openInNewWindow: "Open in New Window"
            case .openChatInNewWindow: "Open Chat in New Window"
            case .rename: "Rename…"
            case .duplicate: "Duplicate"
            case .moveToFolder: "Move to Folder"
            case .moveToSharedFolder: "Move to Shared Folder"
            case .editQuery: "Edit What It Shows…"
            case .useDefault: "Use Default"
            case .saveSearch: "Save Search…"
            case .deleteSearch: "Delete Saved Search…"
            case .leave(.delete): "Delete List…"
            case .leave(.leaveList): "Leave List…"
            case .leave(.leaveFolder): "Leave Folder…"
            }
        }

        /// Its SF Symbol.
        public var symbol: String {
            switch self {
            case .groupBy: "rectangle.3.group"
            case .sortBy: "arrow.up.arrow.down"
            case .showHistory: "clock.arrow.circlepath"
            case .share: "person.badge.plus"
            case .copyLink: "link"
            case .copyAsText: "doc.on.doc"
            case .shareAsText: "square.and.arrow.up"
            case .openInNewWindow: "macwindow.badge.plus"
            case .openChatInNewWindow: "bubble.left"
            case .rename: "pencil"
            case .duplicate: "plus.square.on.square"
            case .moveToFolder: "folder"
            case .moveToSharedFolder: "folder.badge.person.crop"
            case .editQuery: "magnifyingglass"
            case .useDefault: "arrow.uturn.backward"
            case .saveSearch: "plus"
            case .deleteSearch: "trash"
            case .leave(.delete): "trash"
            case .leave: "rectangle.portrait.and.arrow.right"
            }
        }

        /// Deletes or leaves (drawn as destructive where the platform does).
        public var destructive: Bool { if case .leave = self { true } else { self == .deleteSearch } }
    }

    /// What the open view is, for its menu.
    public enum Subject: Equatable, Sendable {
        /// A list: the Inbox or not, and what Delete or Leave does for me (nil: nothing).
        case list(inbox: Bool, leaving: ListLeaving?)
        case smart(Store.SmartList)
        /// A search kept in the sidebar.
        case saved
        /// A new one; `empty`: it looks for nothing yet.
        case search(empty: Bool)
    }

    /// The menu's sections, in order, the empty ones left out. Empty: no ⋯ at all.
    public static func sections(_ subject: Subject) -> [[Item]] {
        let choices: [Grouping]
        var view: [Item] = [], people: [Item] = [], text: [Item] = [], leave: [Item] = []
        switch subject {
        case .list(let inbox, let leaving):
            choices = Grouping.choices(smart: nil)
            if !choices.isEmpty { view.append(.groupBy) }
            view.append(.sortBy)
            if !inbox { people = [.showHistory, .share] }
            text = [.copyLink, .copyAsText, .shareAsText]
            // The Inbox is never deleted or left (its owner's ListLeaving is .delete).
            if !inbox, let leaving { leave = [.leave(leaving)] }
        case .smart(let kind):
            choices = Grouping.choices(smart: kind)
            if !choices.isEmpty { view.append(.groupBy) }
        case .saved: return [[.editQuery, .rename], [.deleteSearch]]
        case .search(let empty): return empty ? [] : [[.saveSearch]]
        }
        return [view, people, text, leave].filter { !$0.isEmpty }
    }

    /// The phones' sections: a smart list's ⋯ also changes what it shows (`standard`: it's as it came).
    public static func phoneSections(_ subject: Subject, standard: Bool = true) -> [[Item]] {
        guard case .smart = subject else { return sections(subject) }
        return sections(subject) + [standard ? [.editQuery] : [.editQuery, .useDefault]]
    }

    /// The Mac's sections: the iPhone's, with Open in New Window (and its chat's, where it has one), Rename…,
    /// Duplicate and moving to a folder (where there's one to move to). The Inbox and smart lists have none of those.
    public static func macSections(_ subject: Subject, chat: Bool = false, toFolder: Bool = false, toSharedFolder: Bool = false) -> [[Item]] {
        var sections = sections(subject)
        guard case .list(inbox: false, _) = subject, let people = sections.firstIndex(of: [.showHistory, .share]) else { return sections }
        sections[people] = [.rename, .duplicate, .showHistory, .share]
        sections.insert(chat ? [.openInNewWindow, .openChatInNewWindow] : [.openInNewWindow], at: people)
        let moves: [Item] = (toFolder ? [.moveToFolder] : []) + (toSharedFolder ? [.moveToSharedFolder] : [])
        if !moves.isEmpty, let text = sections.firstIndex(of: [.copyLink, .copyAsText, .shareAsText]) { sections.insert(moves, at: text + 1) }
        return sections
    }

    /// A right-click on a list in the Mac's sidebar: its ⋯ menu without Group By and Sort By,
    /// which are about the open view.
    public static func sidebarSections(_ subject: Subject, chat: Bool = false, toFolder: Bool = false, toSharedFolder: Bool = false) -> [[Item]] {
        macSections(subject, chat: chat, toFolder: toFolder, toSharedFolder: toSharedFolder).filter { !$0.contains(.sortBy) && !$0.contains(.groupBy) }
    }

    /// Sort By's choices, as stored (`list_preferences.sort`), with their words. The Inbox is never
    /// shared: its "shared" order is "Manual order", and it has no "My own order".
    public static func sortChoices(inbox: Bool) -> [(value: String, title: String)] {
        inbox
            ? [("shared", "Manual Order"), ("alpha", "Alphabetically"), ("recent", "Newest First"), ("due", "Due Date")]
            : [("shared", "Shared Order"), ("alpha", "Alphabetically"), ("recent", "Newest First"), ("due", "Due Date"), ("manual", "My Own Order")]
    }

    /// The sort choice that's checked: the stored one (the Inbox's "manual" is its one manual order).
    public static func checkedSort(_ stored: String?, inbox: Bool) -> String {
        let sort = stored ?? "shared"
        return inbox && sort == "manual" ? "shared" : sort
    }
}
