// A search's field: its pills, then what's typed, on as many lines as they need.

package wxnderlist.app

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/// `pills`: a line each, "-" first when a tap takes it out ("=": it stays). `changed` hears what's typed and answers
/// what the field shows after (a word that became a pill is gone from it). The keyboard's search key calls `enter`,
/// which answers false when there's nothing to take: the keyboard goes. Backspace with nothing before it is `back`.
/// Each new `puts` shows `put`. `focus` takes the keyboard; `focused` hears when it has it.
/// `palette`: text, placeholder, caret and pill colours, "|"-separated.
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun WxQueryField(
    pills: String, placeholder: String, palette: String, put: String, puts: Int, focus: Boolean,
    changed: (String) -> String, enter: () -> Boolean, back: () -> Unit, remove: (Int) -> Unit, focused: (Boolean) -> Unit, modifier: Modifier
) {
    val colors = remember(palette) { palette.split("|").map(::cssColor) }
    fun color(i: Int) = colors.getOrElse(i) { Color.Gray }
    val shown = remember(pills) { pills.split("\n").filter { it.isNotEmpty() } }
    var value by remember { mutableStateOf(TextFieldValue(put, TextRange(put.length))) }
    var shownPuts by remember { mutableStateOf(puts) }
    val requester = remember { FocusRequester() }
    val manager = LocalFocusManager.current
    fun show(text: String) { value = TextFieldValue(text, TextRange(text.length)) }
    if (puts != shownPuts) {
        shownPuts = puts
        show(put)
    }
    LaunchedEffect(focus) { if (focus) requester.requestFocus() }
    fun submit() { if (!enter()) manager.clearFocus() }

    FlowRow(
        modifier = modifier,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        shown.forEachIndexed { i, line ->
            val label = line.drop(1)
            val stays = line.startsWith("=")
            val tap = if (stays) Modifier else Modifier.clickable { remove(i) }
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier.height(32.dp).clip(CircleShape).background(color(3)).then(tap)
                    .semantics(mergeDescendants = true) { contentDescription = if (stays) label else "Remove $label" }
                    .padding(horizontal = 11.dp)
            ) {
                BasicText(
                    buildAnnotatedString {
                        append(label)
                        if (!stays) withStyle(SpanStyle(color = color(1), fontSize = 17.sp, fontWeight = FontWeight.Normal)) { append("  ×") }
                    },
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                    style = TextStyle(color = color(0), fontSize = 15.sp, fontWeight = FontWeight.Medium)
                )
            }
        }
        BasicTextField(
            value = value,
            onValueChange = {
                val typed = it.text != value.text
                value = it
                if (typed) {
                    val after = changed(it.text)
                    if (after != it.text) show(after)
                }
            },
            singleLine = true,
            textStyle = TextStyle(color = color(0), fontSize = 16.sp),
            cursorBrush = SolidColor(color(2)),
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false, imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { submit() }),
            decorationBox = { inner ->
                Box(contentAlignment = Alignment.CenterStart, modifier = Modifier.height(32.dp)) {
                    if (value.text.isEmpty() && shown.isEmpty()) BasicText(placeholder, maxLines = 1, style = TextStyle(color = color(1), fontSize = 16.sp))
                    inner()
                }
            },
            modifier = Modifier.weight(1f).widthIn(min = 72.dp).focusRequester(requester).onFocusChanged { focused(it.isFocused) }
                .onPreviewKeyEvent { event ->
                    val down = event.type == KeyEventType.KeyDown
                    when (event.key) {
                        Key.Enter, Key.NumPadEnter -> { if (down) submit(); true }
                        Key.Backspace ->
                            if (value.selection.start == 0 && value.selection.end == 0) { if (down) back(); true } else false
                        else -> false
                    }
                }
        )
    }
}
