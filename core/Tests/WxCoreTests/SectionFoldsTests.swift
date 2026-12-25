import Testing
@testable import WxCore

/// Folding a section: per view and grouping, and a second toggle opens it again.
struct SectionFoldsTests {
    @Test func aFoldedSectionIsFoldedOnlyWhereItWasFolded() {
        var folds = SectionFolds()
        folds.toggle(.list("L1"), .tag, section: "tag:home")
        #expect(folds.folded(.list("L1"), .tag, section: "tag:home"))
        #expect(!folds.folded(.list("L2"), .tag, section: "tag:home"))
        #expect(!folds.folded(.list("L1"), .person, section: "tag:home"))
        #expect(!folds.folded(.smart(.today), .tag, section: "tag:home"))
        #expect(!folds.folded(.list("L1"), .tag, section: "tag:work"))
    }

    @Test func toggledTwiceItIsOpen() {
        var folds = SectionFolds()
        folds.toggle(.smart(.starred), .list, section: "list:L1")
        folds.toggle(.smart(.starred), .list, section: "list:L1")
        #expect(folds == SectionFolds())
    }

    @Test func keysAreWhatADeviceStores() {
        #expect(SectionFolds.key(.list("L1"), .date, section: "date:today") == "list:L1|date|date:today")
        #expect(SectionFolds.key(.smart(.today), .list, section: "list:L9") == "smart:today|list|list:L9")
        let stored = SectionFolds(keys: [SectionFolds.key(.list("L1"), .date, section: "date:today")])
        #expect(stored.folded(.list("L1"), .date, section: "date:today"))
    }
}
