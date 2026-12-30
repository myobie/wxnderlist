import Foundation
import Testing
@testable import WxCore

/// The header's stacked pictures and the comment field's rules.
struct AvatarStackAndCommentTests {
    /// The header's pictures: "RH" under "MO" read as "RI" (8 of 26 overlapped, a 2 gap).
    /// The next picture's cut now starts outside two letters' ink in the initials' size.
    @Test func stackedPicturesLeaveTheInitialsWhole() {
        let stack = AvatarStack.header
        #expect(stack.initialsSize == 10)
        // Two capitals of SF semibold at 10 are at most about 19.1 wide (WW, measured on the Mac).
        #expect(stack.widestWholeInitials >= 19.1)
        // Still a stack: each overlaps the one before it.
        #expect(stack.overlap > 0)
        #expect(stack.cut.x == stack.uncovered && stack.cut.side == stack.size + 2 * stack.gap)
    }

    /// While the list's chat is open: the same stack, smaller, with the same room all round in its capsule.
    @Test func theOpenChatsPicturesAreSmaller() {
        let open = AvatarStack.headerOpen, closed = AvatarStack.header
        #expect(open.size < closed.size && open.size + 2 * AvatarStack.openRoom == AvatarStack.openCapsule)
        #expect(abs(open.overlap / open.size - closed.overlap / closed.size) < 0.02 && abs(open.gap / open.size - closed.gap / closed.size) < 0.0001)
        #expect(closed.scaled(to: closed.size) == closed)
    }

    /// In front of an agent the cut follows its hexagon, with no round notch:
    /// the next picture's outline, in its own frame, flat where the disc would reach furthest.
    @Test func theCutFollowsTheNextPicturesShape() {
        let stack = AvatarStack.header
        #expect(stack.nextOutline(.circle).isEmpty)
        let hexagon = stack.nextOutline(.hexagon)
        #expect(hexagon.count == AgentAvatar.hexagon.count)
        let xs = hexagon.compactMap { s -> Double? in
            switch s {
            case let .move(x, _), let .line(x, _), let .quad(_, _, x, _): x
            case .close: nil
            }
        }
        // Its flat left side: the next picture's left edge plus the hexagon's inset.
        let left = stack.next.x + AgentAvatar.hexagonInset * stack.size / 20
        #expect(abs(xs.min()! - left) < 0.0001)
        #expect(abs(xs.max()! - (stack.next.x + stack.size - AgentAvatar.hexagonInset * stack.size / 20)) < 0.0001)
        // Grown by the same gap, it reaches less far in than a disc: initials stay whole.
        #expect(abs(stack.uncovered(.hexagon) - (left - stack.gap)) < 0.0001)
        #expect(stack.uncovered(.hexagon) > stack.uncovered(.circle))
        #expect(stack.uncovered(.circle) == stack.uncovered)
    }

    @Test func sendingClearsTheFieldAndAFailurePutsTheWordsBack() {
        #expect(CommentDraft.toSend("  Bring the receipt \n") == "Bring the receipt")
        #expect(CommentDraft.toSend(" \n ") == nil)
        // Nothing typed since: the words come back as they were sent.
        #expect(CommentDraft.afterFailure(sent: "Bring the receipt", field: "") == "Bring the receipt")
        // Typed since: those stay, after the words that didn't post.
        #expect(CommentDraft.afterFailure(sent: "Bring the receipt", field: "and the box") == "Bring the receipt\nand the box")
        #expect(CommentDraft.failure("you're offline") == "Couldn't post your comment: you're offline")
    }
}
