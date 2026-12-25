// A one-line field that adds what's typed, keeping the keyboard up for the next one.

package wxnderlist.app

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.sp

/// The keyboard's ✓ (or Enter on a hardware keyboard) calls `add` with what's written and empties
/// the field; the field keeps the keyboard, so the next one can be typed straight away. SwiftUI's
/// TextField on Android drops focus on every submit, so the keyboard went down and came back.
/// `palette`: text, placeholder and caret colours, "|"-separated.
@Composable
fun WxAddField(placeholder: String, palette: String, add: (String) -> Unit, modifier: Modifier) {
    val colors = remember(palette) { palette.split("|").map(::cssColor) }
    fun color(i: Int) = colors.getOrElse(i) { Color.Gray }
    var text by remember { mutableStateOf("") }
    fun submit() {
        if (text.isBlank()) return
        add(text)
        text = ""
    }
    BasicTextField(
        value = text,
        onValueChange = { text = it },
        singleLine = true,
        textStyle = TextStyle(color = color(0), fontSize = 16.sp),
        cursorBrush = SolidColor(color(2)),
        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, imeAction = ImeAction.Done),
        keyboardActions = KeyboardActions(onDone = { submit() }),
        decorationBox = { inner ->
            Box(contentAlignment = Alignment.CenterStart) {
                if (text.isEmpty()) BasicText(placeholder, style = TextStyle(color = color(1), fontSize = 16.sp))
                inner()
            }
        },
        modifier = modifier.onPreviewKeyEvent { event ->
            if (event.key != Key.Enter && event.key != Key.NumPadEnter) return@onPreviewKeyEvent false
            if (event.type == KeyEventType.KeyDown) submit()
            true
        }
    )
}
