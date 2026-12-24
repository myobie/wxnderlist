// Hand-written Kotlin, linked into the module by Skip. Its name must differ from every Swift file's:
// Skip writes each Swift file as a .kt of the same name, and this one would replace it.
package wxnderlist.app

import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned

/// Hold, then drag: reports the drag's start, its total vertical distance (in dp) as it moves, and
/// whether it ended (true) or was cancelled (false). Moving before the hold lets the list scroll.
/// The distance is measured on the screen, not in the row: the row changes places as it's dragged,
/// and a row that moves under the finger would otherwise count its own move as the finger's.
fun Modifier.wxLongPressDrag(onStart: () -> Unit, onMove: (Double) -> Unit, onEnd: (Boolean) -> Unit): Modifier = composed {
    val start = rememberUpdatedState(onStart)
    val move = rememberUpdatedState(onMove)
    val end = rememberUpdatedState(onEnd)
    val haptics = LocalHapticFeedback.current
    val where = remember { mutableStateOf<LayoutCoordinates?>(null) }
    this
        .onGloballyPositioned { where.value = it }
        .pointerInput(Unit) {
            var from = 0f
            fun screenY(local: androidx.compose.ui.geometry.Offset): Float =
                where.value?.takeIf { it.isAttached }?.localToRoot(local)?.y ?: local.y
            detectDragGesturesAfterLongPress(
                onDragStart = { at ->
                    haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                    from = screenY(at)
                    start.value()
                },
                onDragEnd = { end.value(true) },
                onDragCancel = { end.value(false) },
                onDrag = { pointer, _ ->
                    pointer.consume()
                    move.value(((screenY(pointer.position) - from) / density).toDouble())
                }
            )
        }
}
