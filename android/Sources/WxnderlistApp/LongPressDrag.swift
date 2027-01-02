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

    /// While a comment is being written (`on`), a tap here only puts the keyboard away, as on the iPhone.
    func tapStopsWriting(_ on: Bool) -> some View {
        #if os(Android)
        return composeModifier { TapStopsWritingModifier(on: on) }
        #else
        return self
        #endif
    }

    /// Says when a field gets and loses the keyboard's focus. Not `.focused`: with it, Skip gives the field the
    /// focus again after Back, and the keyboard never goes.
    func onKeyboardFocus(_ change: @escaping (Bool) -> Void) -> some View {
        #if os(Android)
        return composeModifier { KeyboardFocusModifier(change: change) }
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

struct KeyboardFocusModifier: ContentModifier {
    let change: (Bool) -> Void

    init(change: @escaping (Bool) -> Void) { self.change = change }

    func modify(view: any View) -> any View {
        view.composeModifier { m in m.wxOnFocus(change) }
    }
}

struct TapStopsWritingModifier: ContentModifier {
    let on: Bool

    func modify(view: any View) -> any View {
        view.composeModifier { m in m.wxTapStopsWriting(on: on) }
    }
}
#endif
