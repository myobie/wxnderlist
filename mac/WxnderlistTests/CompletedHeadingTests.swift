import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// "Completed" and its arrow: toggled where it stands, it's what a new one would be, and the arrow only turns.
@MainActor struct CompletedHeadingTests {
    let palette = Palette(WxCore.Appearance(theme: Theme.named("Classic"), mode: .light, fontChoice: "", soundOn: false), systemDark: false)

    func heading(shown: Bool) -> CompletedHeading {
        let view = CompletedHeading(shown: shown, palette: palette, baseline: TaskListViewController.headingBaseline, target: nil, action: nil)
        view.frame = NSRect(x: 0, y: 0, width: 300, height: TaskListViewController.headingHeight)
        view.layoutSubtreeIfNeeded()
        return view
    }

    @Test(arguments: [true, false]) func toggledItIsWhatANewOneIs(shown: Bool) {
        let live = heading(shown: !shown), fresh = heading(shown: shown)
        live.show(shown, animated: false)
        #expect(live.arrow.turn == fresh.arrow.turn)
        #expect(live.word.accessibilityValue() as? String == fresh.word.accessibilityValue() as? String)
    }

    @Test func theArrowIsRightAfterTheWord() {
        let view = heading(shown: true)
        #expect(abs(view.arrow.frame.minX - view.word.frame.maxX) < 0.5)
        #expect(view.word.frame.minX < 15)
        #expect(view.arrow.frame.maxX < 150)
    }

    @Test func aLongNameLeavesRoomForItsArrow() {
        let title = String(repeating: "Everything for the kitchen ", count: 8)
        let view = CompletedHeading(title: NSAttributedString(string: title), label: title, identifier: "section-toggle", shown: true, palette: palette,
                                    baseline: TaskListViewController.headingBaseline, target: nil, action: nil)
        view.frame = NSRect(x: 0, y: 0, width: 300, height: TaskListViewController.headingHeight)
        view.layoutSubtreeIfNeeded()
        #expect(view.arrow.frame.maxX <= view.bounds.width)
    }

    @Test func aGroupsHeadingFoldsAsCompletedDoes() {
        let title = NSAttributedString(string: "Home")
        let open = CompletedHeading(title: title, label: "Home", identifier: "section-toggle", shown: true, palette: palette,
                                    baseline: TaskListViewController.headingBaseline, target: nil, action: nil)
        let folded = CompletedHeading(title: title, label: "Home", identifier: "section-toggle", shown: false, palette: palette,
                                      baseline: TaskListViewController.headingBaseline, target: nil, action: nil)
        open.show(false, animated: false)
        #expect(open.arrow.turn == folded.arrow.turn)
        #expect(open.word.accessibilityValue() as? String == "Hidden")
    }

    @Test func theArrowTurnsWithoutMoving() {
        let closed = heading(shown: false), open = heading(shown: true)
        #expect(closed.arrow.turn != open.arrow.turn)
        #expect(closed.arrow.frame == open.arrow.frame)
        #expect(closed.word.frame == open.word.frame)
    }
}
