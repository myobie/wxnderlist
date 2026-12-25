import SwiftUI

extension View {
    /// Hold, then drag (Compose's drag after a long press; Skip has no sequenced gestures).
    /// `onMove` gets the total vertical distance since the drag began, in points.
    /// Held and let go without moving: `onHold` (the row's menu).
    func longPressDrag(onStart: @escaping () -> Void, onMove: @escaping (Double) -> Void, onEnd: @escaping (Bool) -> Void,
                       onHold: @escaping () -> Void = {}) -> some View {
        #if os(Android)
        return composeModifier { LongPressDragModifier(onStart: onStart, onMove: onMove, onEnd: onEnd, onHold: onHold) }
        #else
        return self
        #endif
    }
}

#if SKIP
struct LongPressDragModifier: ContentModifier {
    let onStart: () -> Void
    let onMove: (Double) -> Void
    let onEnd: (Bool) -> Void
    let onHold: () -> Void

    // Escaping, spelled out: Skip's generated bridge needs it.
    init(onStart: @escaping () -> Void, onMove: @escaping (Double) -> Void, onEnd: @escaping (Bool) -> Void, onHold: @escaping () -> Void) {
        self.onStart = onStart
        self.onMove = onMove
        self.onEnd = onEnd
        self.onHold = onHold
    }

    func modify(view: any View) -> any View {
        view.composeModifier { m in m.wxLongPressDrag(onStart: onStart, onMove: onMove, onEnd: onEnd, onHold: onHold) }
    }
}
#endif
