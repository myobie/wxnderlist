import Testing
@testable import WxCore

/// The ⋯ menu's items (the list menu spec): the same on the Mac and the iPhone.
@Suite struct ListMenuTests {
    func titles(_ subject: ListMenu.Subject) -> [[String]] { ListMenu.sections(subject).map { $0.map(\.title) } }

    @Test func aListOfMyOwnHasEverySection() {
        #expect(titles(.list(inbox: false, leaving: .delete)) == [["Group By", "Sort By"], ["Show History", "Share…"], ["Copy Link", "Copy as Text", "Share as Text…"], ["Delete List…"]])
    }

    @Test func theInboxHasNoHistoryShareOrDelete() {
        #expect(titles(.list(inbox: true, leaving: nil)) == [["Group By", "Sort By"], ["Copy Link", "Copy as Text", "Share as Text…"]])
        // Its owner's ListLeaving is .delete, but the Inbox stays.
        #expect(titles(.list(inbox: true, leaving: .delete)) == [["Group By", "Sort By"], ["Copy Link", "Copy as Text", "Share as Text…"]])
    }

    @Test func leavingSaysWhatItLeaves() {
        #expect(titles(.list(inbox: false, leaving: .leaveList(membershipID: "m"))).last == ["Leave List…"])
        #expect(titles(.list(inbox: false, leaving: .leaveFolder(membershipID: "m", folderID: "f"))).last == ["Leave Folder…"])
        // Nothing to delete or leave: no last section, so no separator before it.
        #expect(titles(.list(inbox: false, leaving: nil)).count == 3)
        #expect(ListMenu.Item.leave(.delete).destructive && !ListMenu.Item.share.destructive)
        #expect(ListMenu.Item.leave(.delete).symbol == "trash" && ListMenu.Item.leave(.leaveList(membershipID: "m")).symbol == "rectangle.portrait.and.arrow.right")
    }

    @Test func theMacsHasWhatItsSidebarHas() {
        let mine = ListMenu.Subject.list(inbox: false, leaving: .delete)
        let all = ListMenu.macSections(mine, toFolder: true, toSharedFolder: true)
        #expect(all.map { $0.map(\.title) } == [["Group By", "Sort By"], ["Open in New Window"], ["Rename…", "Duplicate", "Show History", "Share…"],
                                               ["Copy Link", "Copy as Text", "Share as Text…"], ["Move to Folder", "Move to Shared Folder"], ["Delete List…"]])
        // A right-click on the list is the same, without the open view's Group By and Sort By.
        #expect(ListMenu.sidebarSections(mine, toFolder: true, toSharedFolder: true) == Array(all.dropFirst()))
        // With a chat, that opens in a window of its own too.
        #expect(ListMenu.macSections(mine, chat: true)[1].map(\.title) == ["Open in New Window", "Open Chat in New Window"])
        #expect(ListMenu.sidebarSections(mine, chat: true).first == [.openInNewWindow, .openChatInNewWindow])
        // No folders: nowhere to move to.
        #expect(!ListMenu.macSections(mine).joined().contains(.moveToFolder) && !ListMenu.macSections(mine).joined().contains(.moveToSharedFolder))
        // The Inbox and smart lists: as on the iPhone.
        for same in [ListMenu.Subject.list(inbox: true, leaving: nil), .smart(.starred), .smart(.completed)] {
            #expect(ListMenu.macSections(same, toFolder: true, toSharedFolder: true) == ListMenu.sections(same))
        }
    }

    @Test func smartListsOfferGroupByAlone() {
        #expect(titles(.smart(.starred)) == [["Group By"]])
        #expect(titles(.smart(.agents)) == [["Group By"]])
        #expect(titles(.smart(.completed)) == [["Group By"]])
    }

    @Test func sortChoices() {
        #expect(ListMenu.sortChoices(inbox: false).map(\.title) == ["Shared Order", "Alphabetically", "Newest First", "Due Date", "My Own Order"])
        #expect(ListMenu.sortChoices(inbox: true).map(\.title) == ["Manual Order", "Alphabetically", "Newest First", "Due Date"])
        #expect(ListMenu.checkedSort(nil, inbox: false) == "shared")
        #expect(ListMenu.checkedSort("manual", inbox: true) == "shared")
        #expect(ListMenu.checkedSort("manual", inbox: false) == "manual")
    }
}
