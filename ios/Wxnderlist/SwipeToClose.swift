import SwiftUI
import WxCore

/// An iPad's to-do card follows a finger to the right, the list beside it growing after it. Let go far or
/// fast enough (PadPanes.swipeCloses) it closes, else it slides back.
struct SwipeToClose: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let on: Bool
    let close: () -> Void
    @State private var dragged: CGFloat = 0
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .gesture(SwipeRight(on: on) { dragged = max(0, $0) } ended: { distance, speed in
                if PadPanes.swipeCloses(dragged: distance, speed: speed, width: width) {
                    close()
                } else {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { dragged = 0 }
                }
            })
            // It takes less room by as much as it's moved, so the list beside it has that.
            .padding(.trailing, -dragged)
    }
}

/// A one-finger pan that starts to the right. Any other (scrolling the to-do, a strip of its own that can
/// still scroll back) is left to what's under it.
private struct SwipeRight: UIGestureRecognizerRepresentable {
    let on: Bool
    let moved: (CGFloat) -> Void
    let ended: (CGFloat, CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { pan.isEnabled = on }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        // In the window: the card itself moves under the finger.
        let x = pan.translation(in: nil).x
        switch pan.state {
        case .changed: moved(x)
        case .ended: ended(x, pan.velocity(in: nil).x)
        case .cancelled, .failed: ended(0, 0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let v = pan.velocity(in: nil)
            guard v.x > 0, v.x > abs(v.y) * 1.5 else { return false }
            var under = view.hitTest(pan.location(in: view), with: nil)
            while let v = under, v !== view {
                if let strip = v as? UIScrollView, strip.contentSize.width > strip.bounds.width + 1,
                   strip.contentOffset.x > -strip.adjustedContentInset.left + 1 { return false }
                under = v.superview
            }
            return true
        }

        /// The to-do's scrolling waits until it's clear this isn't a swipe.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }
    }
}
