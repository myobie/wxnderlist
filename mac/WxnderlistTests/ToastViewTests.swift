import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// The small message is as wide as its words, and wraps where the list is narrower.
@MainActor @Suite struct ToastViewTests {
    let palette = Palette(WxCore.Appearance(theme: Theme.named("Classic"), mode: .light, fontChoice: "", soundOn: false), systemDark: false)
    let refused = Toast.problem("The server doesn't know the theme “No Such Theme”, so it wasn't saved. The server may need updating.")

    /// Laid out over a list `width` wide, as MainWindowController does.
    func shown(_ toast: Toast, listWidth width: CGFloat = 800) -> ToastView {
        let list = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 600))
        list.translatesAutoresizingMaskIntoConstraints = false
        let view = ToastView()
        view.translatesAutoresizingMaskIntoConstraints = false
        list.addSubview(view)
        NSLayoutConstraint.activate([
            list.widthAnchor.constraint(equalToConstant: width), list.heightAnchor.constraint(equalToConstant: 600),
            view.centerXAnchor.constraint(equalTo: list.centerXAnchor),
            view.bottomAnchor.constraint(equalTo: list.bottomAnchor, constant: -14),
            view.leadingAnchor.constraint(greaterThanOrEqualTo: list.leadingAnchor, constant: 16),
        ])
        view.show(toast, palette: palette)
        list.layoutSubtreeIfNeeded()
        return view
    }

    @Test func shortWordsAreDrawnWholeInASmallPill() {
        let one = Toast.Item(id: "a", title: "A to-do with a title that is much longer than the list is wide, which must not matter here")
        for toast in [Toast.deleted([one]), .deleted([one, .init(id: "b", title: "B"), .init(id: "c", title: "C")]), .done("Copied"), .working("Restoring the backup…")] {
            let view = shown(toast)
            #expect(view.label.frame.width >= ceil(view.label.cell!.cellSize.width), "\(toast.words) is cut off")
            #expect(view.frame.height == ToastView.height)
            #expect(view.frame.width <= view.label.frame.width + 9 + 16 + 5 + 12 + 1)
        }
    }

    @Test func aLongMessageHasRoomAroundItsLinesAndIsNeverCut() {
        // Over a wide list two even lines; over a narrow one a third.
        for (width, lines) in [(800, 2), (300, 3)] as [(CGFloat, CGFloat)] {
            let view = shown(refused, listWidth: width), label = view.label
            let words = label.convert(label.bounds, to: view)
            #expect(view.frame.minX >= 16 && view.frame.maxX <= width - 16, "\(view.frame)")
            #expect(words.minY >= 7 && view.bounds.maxY - words.maxY >= 7, "words \(words) in \(view.bounds)")
            let needed = label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: words.width, height: 1000)).height
            #expect(words.height >= needed - 0.5, "\(words.height) of \(needed)")
            #expect((needed / 15.5).rounded() == lines, "\(needed)")
        }
    }

    @Test func aShortOneAfterALongOneIsSmallAgain() {
        let view = shown(refused)
        view.show(.done("Copied"), palette: palette)
        view.superview?.layoutSubtreeIfNeeded()
        #expect(view.frame.height == ToastView.height && view.frame.width < 110, "\(view.frame)")
    }
}
