// Hand-written Kotlin, linked into the module by Skip. Its name must differ from every Swift file's:
// Skip writes each Swift file as a .kt of the same name, and this one would replace it.
package wxnderlist.app

import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.ime
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned

/// Hold, then drag: reports the drag's start, its total vertical distance (in dp) as it moves, and
/// whether it ended (true) or was cancelled (false). Moving before the hold lets the list scroll.
/// The distance is measured on the screen, not in the row: the row changes places as it's dragged,
/// and a row that moves under the finger would otherwise count its own move as the finger's.
/// Held and let go without moving (less than 8 dp): the drag is cancelled and `onHold` is called
/// (the row's menu, as the iPhone's hold shows it).
fun Modifier.wxLongPressDrag(onStart: () -> Unit, onMove: (Double) -> Unit, onEnd: (Boolean) -> Unit, onHold: () -> Unit = {}): Modifier = composed {
    val start = rememberUpdatedState(onStart)
    val move = rememberUpdatedState(onMove)
    val end = rememberUpdatedState(onEnd)
    val hold = rememberUpdatedState(onHold)
    val haptics = LocalHapticFeedback.current
    val where = remember { mutableStateOf<LayoutCoordinates?>(null) }
    this
        .onGloballyPositioned { where.value = it }
        .pointerInput(Unit) {
            var from = 0f
            var farthest = 0f
            var held = false
            fun screenY(local: androidx.compose.ui.geometry.Offset): Float =
                where.value?.takeIf { it.isAttached }?.localToRoot(local)?.y ?: local.y
            detectDragGesturesAfterLongPress(
                onDragStart = { at ->
                    haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                    from = screenY(at)
                    farthest = 0f
                    held = true
                    start.value()
                },
                onDragEnd = {
                    held = false
                    if (farthest < 8f) { end.value(false); hold.value() } else end.value(true)
                },
                // The row's own tap takes the finger's release, and Compose calls that cancelled. It
                // says so too when the row goes away (a tap opened it), with nothing held.
                onDragCancel = {
                    end.value(false)
                    if (held && farthest < 8f) hold.value()
                    held = false
                },
                onDrag = { pointer, _ ->
                    pointer.consume()
                    val moved = (screenY(pointer.position) - from) / density
                    farthest = maxOf(farthest, kotlin.math.abs(moved))
                    move.value(moved.toDouble())
                }
            )
        }
}

/// While `on`, a tap here only puts the keyboard away: what's under it doesn't get the tap (it's taken before
/// it gets there). A finger that moves is a drag, left to the list to scroll. With the keyboard already put
/// away (Back leaves the field its focus), a tap is a tap.
fun Modifier.wxTapStopsWriting(on: Boolean): Modifier = composed {
    val manager = LocalFocusManager.current
    val writing = rememberUpdatedState(on)
    val keyboard = WindowInsets.ime
    pointerInput(Unit) {
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            if (!writing.value || keyboard.getBottom(this) <= 0) return@awaitEachGesture
            while (true) {
                val change = awaitPointerEvent(PointerEventPass.Initial).changes.firstOrNull { it.id == down.id } ?: break
                if ((change.position - down.position).getDistance() > viewConfiguration.touchSlop) break
                if (!change.pressed) {
                    change.consume()
                    manager.clearFocus()
                    break
                }
            }
        }
    }
}

/// Whether the field in here has the focus, each time that changes.
fun Modifier.wxOnFocus(change: (Boolean) -> Unit): Modifier = composed {
    val changed = rememberUpdatedState(change)
    val had = remember { mutableStateOf(false) }
    onFocusChanged {
        if (it.hasFocus != had.value) {
            had.value = it.hasFocus
            changed.value(it.hasFocus)
        }
    }
}
