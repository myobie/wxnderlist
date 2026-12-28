import AppKit
import Testing
@testable import Wxnderlist

/// The filter pills' shapes: a whole one, and a tag and a kind as one pill cut in two.
@MainActor @Suite struct PillTests {
    func pill(_ cut: PillButton.Cut) -> PillButton {
        let pill = PillButton()
        pill.attributedTitle = NSAttributedString(string: "#food", attributes: [.font: NSFont.systemFont(ofSize: PillButton.fontSize, weight: .semibold)])
        pill.cut = cut
        return pill
    }

    @Test func aHalfIsTwoNarrowerThanAWholePill() {
        let whole = pill(.none).intrinsicContentSize
        #expect(whole.height == PillButton.height)
        #expect(pill(.left).intrinsicContentSize.width == whole.width - 2)
        #expect(pill(.right).intrinsicContentSize.width == whole.width - 2)
    }

    @Test func theCutSideHasTightCornersAndTheOtherIsRound() {
        let box = NSRect(x: 0, y: 0, width: 60, height: 26)
        // 3 in from a corner each way is inside a corner of 5, outside a round end of 13.
        let left = NSPoint(x: 3, y: 3), right = NSPoint(x: 57, y: 3)
        #expect(PillButton.outline(box, cut: .right).contains(right) && !PillButton.outline(box, cut: .right).contains(left))
        #expect(PillButton.outline(box, cut: .left).contains(left) && !PillButton.outline(box, cut: .left).contains(right))
        #expect(!PillButton.outline(box, cut: .none).contains(left) && !PillButton.outline(box, cut: .none).contains(right))
    }

    @Test func theRoundButtonsAreAsHighAsThePills() {
        #expect(RoundPillButton().intrinsicContentSize == NSSize(width: PillButton.height, height: PillButton.height))
    }
}
