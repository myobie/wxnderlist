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

    @Test func theArrowTurnsWithoutMoving() {
        let closed = heading(shown: false), open = heading(shown: true)
        #expect(closed.arrow.turn != open.arrow.turn)
        #expect(closed.arrow.frame == open.arrow.frame)
        #expect(closed.word.frame == open.word.frame)
    }
}
