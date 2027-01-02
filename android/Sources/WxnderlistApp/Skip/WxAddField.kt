// A one-line field that adds what's typed, keeping the keyboard up for the next one.

package wxnderlist.app

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.sp

/// The keyboard's ✓ (or Enter on a hardware keyboard) calls `add` with what's written; the field shows
/// what `add` answers (nothing, once it's added) and keeps the keyboard, so the next one can be typed
/// straight away. SwiftUI's TextField on Android drops focus on every submit, so the keyboard went down
/// and came back. `changed` hears each change. Each new `puts` shows `put` instead, the caret after it,
/// and takes the keyboard. `palette`: text, placeholder and caret colours, "|"-separated.
@Composable
fun WxAddField(placeholder: String, palette: String, put: String, puts: Int, changed: (String) -> Unit, add: (String) -> String, modifier: Modifier) {
    val colors = remember(palette) { palette.split("|").map(::cssColor) }
    fun color(i: Int) = colors.getOrElse(i) { Color.Gray }
    var value by remember { mutableStateOf(TextFieldValue("")) }
    var shownPuts by remember { mutableStateOf(puts) }
    val focus = remember { FocusRequester() }
    fun show(text: String) { value = TextFieldValue(text, TextRange(text.length)) }
    if (puts != shownPuts) {
        shownPuts = puts
        show(put)
    }
    LaunchedEffect(puts) { if (puts > 0) focus.requestFocus() }
    fun submit() {
        if (value.text.isBlank()) return
        show(add(value.text))
    }
    BasicTextField(
        value = value,
        onValueChange = {
            val typed = it.text != value.text
            value = it
            if (typed) changed(it.text)
        },
        singleLine = true,
        textStyle = TextStyle(color = color(0), fontSize = 16.sp),
        cursorBrush = SolidColor(color(2)),
        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, imeAction = ImeAction.Done),
        keyboardActions = KeyboardActions(onDone = { submit() }),
        decorationBox = { inner ->
            Box(contentAlignment = Alignment.CenterStart) {
                if (value.text.isEmpty()) BasicText(placeholder, maxLines = 1, style = TextStyle(color = color(1), fontSize = 16.sp))
                inner()
            }
        },
        modifier = modifier.focusRequester(focus).onPreviewKeyEvent { event ->
            if (event.key != Key.Enter && event.key != Key.NumPadEnter) return@onPreviewKeyEvent false
            if (event.type == KeyEventType.KeyDown) submit()
            true
        }
    )
}

/// A comment being written, in up to six lines; Enter starts a new one. What's typed stays here, and `changed` hears each change and where the
/// caret is (as Kotlin counts). Each new `puts` shows `put` instead, the caret at `at`: a name picked for an "@…", or nothing once it's sent.
/// (SwiftUI's TextField on Android writes the text and the caret back to the keyboard from Swift, a moment late: typing just then wrote the words
/// twice, and a sent comment could stay.)
@Composable
fun WxCommentField(placeholder: String, palette: String, put: String, at: Int, puts: Int, changed: (String, Int) -> Unit, modifier: Modifier) {
    val colors = remember(palette) { palette.split("|").map(::cssColor) }
    fun color(i: Int) = colors.getOrElse(i) { Color.Gray }
    var value by remember { mutableStateOf(TextFieldValue(put, TextRange(at))) }
    var shownPuts by remember { mutableStateOf(puts) }
    if (puts != shownPuts) {
        shownPuts = puts
        value = TextFieldValue(put, TextRange(at))
    }
    BasicTextField(
        value = value,
        onValueChange = {
            val differs = it.text != value.text || it.selection != value.selection
            value = it
            if (differs) changed(it.text, it.selection.end)
        },
        maxLines = 6,
        textStyle = TextStyle(color = color(0), fontSize = 16.sp, lineHeight = 24.sp),
        cursorBrush = SolidColor(color(2)),
        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
        decorationBox = { inner ->
            Box(contentAlignment = Alignment.CenterStart) {
                if (value.text.isEmpty()) BasicText(placeholder, maxLines = 1, style = TextStyle(color = color(1), fontSize = 16.sp, lineHeight = 24.sp))
                inner()
            }
        },
        modifier = modifier
    )
}
