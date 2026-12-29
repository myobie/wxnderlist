// Hand-written Kotlin, linked into the module by Skip. Its name must differ from every Swift file's:
// Skip writes each Swift file as a .kt of the same name, and this one would replace it.
package wxnderlist.app

import android.graphics.BitmapFactory
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.ParagraphStyle
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.OffsetMapping
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.input.TransformedText
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextIndent
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/// What separates the parts of `labels` and `photos`, one part per line.
private const val SEP = '\u001F'
/// How much further in each level of a list is.
private const val NEST = 24f

/// The page as one text field (`PageOne.swift` keeps its lines and writes them).
///
/// `text`: the page's lines joined by newlines (a divider, link or file is one object character).
/// `kinds`: a letter per line: t writing, h heading, H subheading, b bullet, n number, q quote,
/// s subtask, S subtask done, d divider, l link, f file, p photo. `labels`: per line, a number's
/// "1.", a link's title and address (split by \u001E), a file's name and size. `photos`: per line,
/// a downloaded photo's path. `looks`: bold, italic, code, underline and addresses, by their places in the
/// text ("b:3-8,l:12-30"; WxCore PageFlat.looks). `drawn` counts the times Swift drew the page again (its text replaces
/// what's shown, the caret at `caret` (selecting to `caretEnd`), or where it was when that's -1). Each new `focusAsks` takes
/// the keyboard. `palette`: text, secondary, tertiary, accent, border, fill, on-accent, an address (CSS).
///
/// The field owns its text: each change goes to `edit` (start, end, the text put there, whether it
/// was Backspace), which applies the page's rules and answers "" (keep the field's own change) or
/// "caret\u0001text" (show this instead), then "\u0002looks" when there are or were any. `tap(line, 0)`
/// is a subtask's box or a link or file; `tap(line, 1)` its ⋯; `tap(line, 2 + place)` an address in the words. `place(start, end, 0)`: where the selection is now (-1: the keyboard went);
/// with 1 or -1, Tab or ⇧Tab on it (true: the page took it).
///
/// An item under another starts with a tab for each level (WxCore's PageIndent.swift). They're drawn
/// as nothing, the paragraph set in that much further, and the caret never goes among them.
@Composable
fun WxPageEditor(
    text: String, kinds: String, looks: String, labels: String, photos: String, drawn: Int, caret: Int, caretEnd: Int, focusAsks: Int, palette: String,
    edit: (Int, Int, String, Boolean) -> String, place: (Int, Int, Int) -> Boolean, tap: (Int, Int) -> Unit, modifier: Modifier
) {
    val density = LocalDensity.current
    val colors = remember(palette) { palette.split("|").map(::cssColor) }
    fun color(i: Int) = colors.getOrElse(i) { Color.Gray }
    var value by remember { mutableStateOf(TextFieldValue(text, TextRange(text.length))) }
    var shownDrawn by remember { mutableStateOf(drawn) }
    // The looks now: Swift's, or the last answer's (a key typed moves them without drawing the page again).
    var givenLooks by remember { mutableStateOf(looks) }
    var shownLooks by remember { mutableStateOf(looks) }
    if (looks != givenLooks || drawn != shownDrawn) {
        givenLooks = looks
        shownLooks = looks
    }
    if (drawn != shownDrawn) {
        shownDrawn = drawn
        if (caret >= 0) {
            value = TextFieldValue(text, TextRange(minOf(caret, text.length), minOf(maxOf(caret, caretEnd), text.length)))
        } else if (value.text != text) {
            val at = minOf(value.selection.start, text.length)
            value = TextFieldValue(text, TextRange(at))
        }
    }
    val focus = remember { FocusRequester() }
    LaunchedEffect(focusAsks) { if (focusAsks > 0) focus.requestFocus() }
    var focused by remember { mutableStateOf(false) }
    // (Only with the keyboard up: a real one has Tab.)
    @OptIn(ExperimentalLayoutApi::class)
    val typing = focused && WindowInsets.isImeVisible
    val writing by rememberUpdatedState(typing)
    LaunchedEffect(typing, value.selection, kinds) {
        if (typing) place(value.selection.min, value.selection.max, 0) else place(-1, -1, 0)
    }
    val labelList = remember(labels) { labels.split(SEP) }
    val photoList = remember(photos) { photos.split(SEP) }
    val bitmaps = remember { mutableStateMapOf<String, ImageBitmap>() }
    LaunchedEffect(photos) {
        for (path in photoList) {
            if (path.isEmpty() || bitmaps.containsKey(path)) continue
            val image = withContext(Dispatchers.IO) { decodePhoto(path) }
            if (image != null) bitmaps[path] = image
        }
    }
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    // The line last touched: a tap past a line's end lands after its zero-width space (see `styled`),
    // which is the next line's start, and the caret goes back to the line touched.
    var tappedLine by remember { mutableStateOf(-1) }
    val measurer = rememberTextMeasurer()
    val fg = color(0)
    val gutter = 30f
    val transform = remember(kinds, labels, colors, shownLooks) {
        val places = lookPlaces(shownLooks)
        VisualTransformation { t -> TransformedText(styled(t, kinds, colors, places), OffsetMapping.Identity) }
    }

    BasicTextField(
        value = value,
        onValueChange = { new ->
            val old = value
            if (new.text == old.text) {
                val at = new.selection.start
                val t = new.text
                value = if (new.selection.collapsed && at > 0 && t[at - 1] == '\n' && lineAt(t, at) == tappedLine + 1) {
                    new.copy(selection = TextRange(at - 1))
                } else if (new.selection.collapsed && kinds.getOrElse(lineAt(t, at)) { 't' }.let { it == 'b' || it == 'n' }) {
                    new.copy(selection = TextRange(pastTabs(t, at, if (old.selection.collapsed) old.selection.start else -1)))
                } else new
                tappedLine = -1
            } else {
                val (p, ea, put) = change(old, new.text)
                val back = put.isEmpty() && ea - p == 1 && old.selection.collapsed && old.selection.start == ea
                val reply = edit(p, ea, put, back)
                val looksAt = reply.lastIndexOf('\u0002')
                val answer = if (looksAt < 0) reply else reply.substring(0, looksAt)
                shownLooks = if (looksAt < 0) "" else reply.substring(looksAt + 1)
                if (answer.isEmpty()) {
                    value = new
                } else {
                    val cut = answer.indexOf('\u0001')
                    val shown = answer.substring(cut + 1)
                    val caret = answer.substring(0, cut).toIntOrNull() ?: shown.length
                    value = TextFieldValue(shown, TextRange(caret.coerceIn(0, shown.length)))
                }
            }
        },
        textStyle = TextStyle(color = fg, fontSize = 16.sp, lineHeight = 24.sp),
        cursorBrush = SolidColor(color(3)),
        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
        visualTransformation = transform,
        onTextLayout = { layout = it },
        decorationBox = { inner ->
            androidx.compose.foundation.layout.Box {
                if (value.text.isEmpty()) {
                    androidx.compose.foundation.text.BasicText("Write on the page", style = TextStyle(color = color(2), fontSize = 16.sp, lineHeight = 26.sp))
                }
                inner()
            }
        },
        modifier = modifier
            .focusRequester(focus)
            .onFocusChanged { focused = it.isFocused }
            .onPreviewKeyEvent { e ->
                // Tab in a list; elsewhere it's the system's.
                val inItem = kinds.getOrElse(lineAt(value.text, value.selection.min)) { 't' }.let { it == 'b' || it == 'n' }
                if (e.key != Key.Tab || !inItem) false
                else {
                    if (e.type == KeyEventType.KeyDown) place(value.selection.min, value.selection.max, if (e.isShiftPressed) -1 else 1)
                    true
                }
            }
            .testTag("page-text")
            .pointerInput(kinds) {
                awaitEachGesture {
                    val down = awaitFirstDown(pass = PointerEventPass.Initial)
                    val l = layout ?: return@awaitEachGesture
                    val line = lineAt(value.text, l.getLineStart(l.getLineForVerticalPosition(down.position.y)))
                    tappedLine = line
                    val kind = kinds.getOrElse(line) { 't' }
                    val box = (kind == 's' || kind == 'S') && down.position.x < gutter * density.density
                    val thing = kind == 'l' || kind == 'f' || kind == 'p'
                    if (!box && !thing) {
                        // An address in the words: a tap opens it, unless the keyboard's up (then it puts the caret
                        // there, to write); a hold still selects.
                        if (writing) return@awaitEachGesture
                        val at = l.getOffsetForPosition(down.position)
                        val address = lookPlaces(shownLooks).firstOrNull { it.kind == 'l' && at >= it.start && at < it.end } ?: return@awaitEachGesture
                        val spot = l.getBoundingBox(at.coerceAtMost(l.layoutInput.text.length - 1))
                        if (down.position.x > spot.right + 8 * density.density) return@awaitEachGesture
                        // Watched here: with the caret in it, the field takes a finger's small moves, and
                        // waitForUpOrCancellation would call that cancelled.
                        val up = withTimeoutOrNull(viewConfiguration.longPressTimeoutMillis) {
                            var change = down
                            while (change.pressed) {
                                change = awaitPointerEvent(PointerEventPass.Initial).changes.firstOrNull { it.id == down.id } ?: return@withTimeoutOrNull null
                                if ((change.position - down.position).getDistance() > viewConfiguration.touchSlop) return@withTimeoutOrNull null
                            }
                            change
                        } ?: return@awaitEachGesture
                        up.consume()
                        tap(line, 2 + address.start)
                        return@awaitEachGesture
                    }
                    down.consume()
                    val up = waitForUpOrCancellation(pass = PointerEventPass.Initial) ?: return@awaitEachGesture
                    up.consume()
                    val more = thing && down.position.x > size.width - 44 * density.density
                    tap(line, if (more) 1 else 0)
                }
            }
            .drawBehind {
                val l = layout ?: return@drawBehind
                val t = value.text
                val d = density.density
                var start = 0
                val counts = ArrayList<Int>()
                for ((i, piece) in t.split('\n').withIndex()) {
                    val end = start + piece.length
                    val kind = kinds.getOrElse(i) { 't' }
                    if (start > l.layoutInput.text.length) break
                    val first = l.getLineForOffset(start)
                    val last = l.getLineForOffset(end)
                    val top = l.getLineTop(first)
                    val firstBottom = l.getLineBottom(first)
                    val bottom = l.getLineBottom(last)
                    val mid = (top + firstBottom) / 2
                    val label = labelList.getOrElse(i) { "" }
                    val level = if (kind == 'b' || kind == 'n') piece.length - piece.trimStart('\t').length else 0
                    val nest = level * NEST * d
                    if (kind == 'n') {
                        // Each level counts by itself, from 1 again under each item above it.
                        while (counts.size > level + 1) counts.removeAt(counts.size - 1)
                        while (counts.size <= level) counts.add(0)
                        counts[level]++
                    } else counts.clear()
                    when (kind) {
                        // •, ◦ and ▪ by level, as on the other clients.
                        'b' -> when (level % 3) {
                            0 -> drawCircle(color(1), radius = 3f * d, center = Offset(12f * d + nest, mid))
                            1 -> drawCircle(color(1), radius = 2.5f * d, center = Offset(12f * d + nest, mid), style = Stroke(1.2f * d))
                            else -> drawRect(color(1), topLeft = Offset(9.5f * d + nest, mid - 2.5f * d), size = Size(5f * d, 5f * d))
                        }
                        'n' -> {
                            val m = measurer.measure(AnnotatedString(label.ifEmpty { "${counts[level]}." }), TextStyle(color = color(1), fontSize = 16.sp))
                            drawText(m, topLeft = Offset(24f * d + nest - m.size.width, mid - m.size.height / 2))
                        }
                        'q' -> drawRect(color(4), topLeft = Offset(2f * d, top + 2f * d), size = Size(3f * d, bottom - top - 4f * d))
                        's', 'S' -> {
                            // The iPhone's ThemeCheckbox: a soft square in the fill, the accent with the icon's X when ticked.
                            val side = 20f * d
                            val corner = CornerRadius(side * 7f / 24f)
                            val at = Offset(0f, mid - side / 2)
                            if (kind == 'S') {
                                drawRoundRect(color(3), topLeft = at, size = Size(side, side), cornerRadius = corner)
                                drawPath(xMark(at, side), color(6))
                            } else {
                                drawRoundRect(color(5), topLeft = at, size = Size(side, side), cornerRadius = corner)
                            }
                        }
                        'd' -> drawLine(color(4), Offset(0f, mid), Offset(size.width, mid), strokeWidth = 1f * d)
                        'l', 'f', 'p' -> {
                            val inset = 4f * d
                            val box = RoundRect(0f, top + inset, size.width, bottom - inset, CornerRadius(10f * d))
                            val parts = label.split('\u001E')
                            if (kind == 'p') {
                                val image = bitmaps[photoList.getOrElse(i) { "" }]
                                val clip = Path().apply { addRoundRect(RoundRect(0f, top + inset, size.width, bottom - 26f * d, CornerRadius(10f * d))) }
                                clipPath(clip) {
                                    drawRect(color(5), topLeft = Offset(0f, top + inset), size = Size(size.width, bottom - 26f * d - top - inset))
                                    if (image != null) drawCropped(image, Offset(0f, top + inset), Size(size.width, bottom - 26f * d - top - inset))
                                }
                                val m = measurer.measure(AnnotatedString(parts[0]), TextStyle(color = color(1), fontSize = 12.sp),
                                    overflow = TextOverflow.Ellipsis, maxLines = 1, constraints = Constraints(maxWidth = (size.width - 48f * d).toInt().coerceAtLeast(1)))
                                drawText(m, topLeft = Offset(2f * d, bottom - 22f * d))
                            } else {
                                val path = Path().apply { addRoundRect(box) }
                                drawPath(path, color(5))
                                val maxWidth = (size.width - 60f * d).toInt().coerceAtLeast(1)
                                val title = measurer.measure(AnnotatedString((if (kind == 'f') "📄  " else "") + parts[0]),
                                    TextStyle(color = fg, fontSize = 15.sp, fontWeight = FontWeight.SemiBold),
                                    overflow = TextOverflow.Ellipsis, maxLines = 1, constraints = Constraints(maxWidth = maxWidth))
                                val sub = parts.getOrNull(1)
                                if (sub != null && sub.isNotEmpty()) {
                                    val s = measurer.measure(AnnotatedString(sub), TextStyle(color = color(1), fontSize = 12.sp),
                                        overflow = TextOverflow.Ellipsis, maxLines = 1, constraints = Constraints(maxWidth = maxWidth))
                                    val h = title.size.height + 2f * d + s.size.height
                                    val y = (top + bottom) / 2 - h / 2
                                    drawText(title, topLeft = Offset(12f * d, y))
                                    drawText(s, topLeft = Offset(12f * d, y + title.size.height + 2f * d))
                                } else {
                                    drawText(title, topLeft = Offset(12f * d, (top + bottom) / 2 - title.size.height / 2))
                                }
                            }
                            // Its menu.
                            val dots = measurer.measure(AnnotatedString("⋯"), TextStyle(color = color(1), fontSize = 18.sp))
                            val dotsY = if (kind == 'p') bottom - 24f * d else (top + bottom) / 2 - dots.size.height / 2
                            drawText(dots, topLeft = Offset(size.width - 12f * d - dots.size.width, dotsY))
                        }
                    }
                    start = end + 1
                }
            }
    )
}

/// What changed from `old` to `b`: the range of the old text replaced, and what was put there.
/// A change at the caret (or over the selection) is read as one: typing a newline after a line that
/// ends in one is at the caret, not after the newline that was there (the same text either way).
/// Backspace is the character before the caret. Anything else (a word the keyboard replaced) is the
/// part between what's the same at the start and at the end.
internal fun change(old: TextFieldValue, b: String): Triple<Int, Int, String> {
    val a = old.text
    val s = old.selection.min.coerceIn(0, a.length)
    val e = old.selection.max.coerceIn(0, a.length)
    val tail = a.length - e
    if (b.length >= s + tail && b.regionMatches(0, a, 0, s) && b.regionMatches(b.length - tail, a, e, tail)) {
        val put = b.substring(s, b.length - tail)
        if (put.isNotEmpty() || e > s) return Triple(s, e, put)
    }
    if (s == e && s > 0 && b.length == a.length - 1 && b.regionMatches(0, a, 0, s - 1) && b.regionMatches(s - 1, a, s, a.length - s)) {
        return Triple(s - 1, s, "")
    }
    var p = 0
    while (p < a.length && p < b.length && a[p] == b[p]) p++
    var ea = a.length
    var eb = b.length
    while (ea > p && eb > p && a[ea - 1] == b[eb - 1]) { ea--; eb-- }
    return Triple(p, ea, b.substring(p, eb))
}

/// Where the caret goes when it's put at `at`, among the tabs before an item's words: to the words, or
/// (left from the words) to the end of the line above (WxCore's PageFlat.pastTabs).
internal fun pastTabs(text: String, at: Int, old: Int): Int {
    if (at !in text.indices || text[at] != '\t') return at
    var start = at
    while (start > 0 && text[start - 1] == '\t') start--
    if (start > 0 && text[start - 1] != '\n') return at
    var words = at
    while (words < text.length && text[words] == '\t') words++
    return if (at == old - 1 && words == old && start > 0) start - 1 else words
}

/// The line (paragraph) a place in the text is on.
private fun lineAt(text: String, offset: Int): Int {
    var n = 0
    for (i in 0 until minOf(offset, text.length)) if (text[i] == '\n') n++
    return n
}

/// The text as drawn: headings, lists' room for their marks, ticked subtasks, and room for what's
/// drawn on a divider's, link's or file's line (its object character is hidden).
/// Each line is a paragraph of its own (its height, its indent). Compose lays out each paragraph by
/// itself, and one with a newline in it gets an empty line after the newline, so the newlines are
/// drawn as zero-width spaces, each at the end of its line's paragraph: the same length, so places
/// in the text (the caret, a selection) are the same in both.
private fun styled(t: AnnotatedString, kinds: String, colors: List<Color>, looks: List<Look>): AnnotatedString {
    val text = t.text
    val b = AnnotatedString.Builder(text.split('\n').withIndex().joinToString("\u200B") { (i, line) ->
        val words = if (kinds.getOrElse(i) { 't' }.let { it == 'b' || it == 'n' }) line.trimStart('\t') else line
        "\u200B".repeat(line.length - words.length) + words
    })
    var start = 0
    for ((i, piece) in text.split('\n').withIndex()) {
        val end = start + piece.length
        val kind = kinds.getOrElse(i) { 't' }
        val whole = if (end < text.length) end + 1 else end
        fun para(style: ParagraphStyle) { b.addStyle(style, start, whole) }
        fun span(style: SpanStyle) { if (end > start) b.addStyle(style, start, end) }
        // Every line's height, untrimmed and centered: a line's marks (a box, a bullet) are drawn at its
        // middle, and the room between paragraphs comes from it.
        fun height(h: Float) = ParagraphStyle(lineHeight = h.sp,
            lineHeightStyle = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None))
        fun indented(h: Float, by: Float) = ParagraphStyle(lineHeight = h.sp, textIndent = TextIndent(by.sp, by.sp),
            lineHeightStyle = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None))
        when (kind) {
            'h' -> { span(SpanStyle(fontSize = 22.sp, fontWeight = FontWeight.Bold)); para(height(38f)) }
            'H' -> { span(SpanStyle(fontSize = 18.sp, fontWeight = FontWeight.SemiBold)); para(height(32f)) }
            'b', 'n' -> (piece.length - piece.trimStart('\t').length).let { para(indented(30f, 30f + it * NEST)) }
            's' -> para(indented(38f, 30f))
            'S' -> {
                para(indented(38f, 30f))
                span(SpanStyle(color = colors.getOrElse(2) { Color.Gray }, textDecoration = TextDecoration.LineThrough))
            }
            'q' -> { para(indented(26f, 14f)); span(SpanStyle(color = colors.getOrElse(1) { Color.Gray })) }
            'd', 'l', 'f', 'p' -> {
                para(height(when (kind) { 'd' -> 24f; 'l' -> 68f; 'f' -> 56f; else -> 236f }))
                span(SpanStyle(color = Color.Transparent))
            }
            else -> para(height(26f))
        }
        start = end + 1
    }
    for (look in looks) {
        val from = look.start.coerceAtMost(text.length)
        val to = look.end.coerceAtMost(text.length)
        if (to <= from) continue
        b.addStyle(when (look.kind) {
            'b' -> SpanStyle(fontWeight = FontWeight.Bold)
            'i' -> SpanStyle(fontStyle = FontStyle.Italic)
            'c' -> SpanStyle(fontFamily = FontFamily.Monospace, fontSize = 14.sp, background = colors.getOrElse(5) { Color.LightGray })
            'l' -> SpanStyle(color = colors.getOrElse(7) { Color.Blue }, textDecoration = TextDecoration.Underline)
            else -> SpanStyle(textDecoration = TextDecoration.Underline)
        }, from, to)
    }
    return b.toAnnotatedString()
}

/// One of `looks`: b bold, i italic, c code, u underline, l an address.
private class Look(val kind: Char, val start: Int, val end: Int)

private fun lookPlaces(looks: String): List<Look> = if (looks.isEmpty()) emptyList() else looks.split(',').mapNotNull { look ->
    val (start, end) = look.drop(2).split('-').mapNotNull { it.toIntOrNull() }.takeIf { it.size == 2 } ?: return@mapNotNull null
    Look(look[0], start, end)
}

/// `image` filling `size` at `at`, cut to fit (as scaledToFill).
private fun androidx.compose.ui.graphics.drawscope.DrawScope.drawCropped(image: ImageBitmap, at: Offset, size: Size) {
    if (size.width <= 0f || size.height <= 0f) return
    val scale = maxOf(size.width / image.width, size.height / image.height)
    val w = (size.width / scale).toInt().coerceIn(1, image.width)
    val h = (size.height / scale).toInt().coerceIn(1, image.height)
    val x = (image.width - w) / 2
    val y = (image.height - h) / 2
    drawImage(image, srcOffset = androidx.compose.ui.unit.IntOffset(x, y), srcSize = androidx.compose.ui.unit.IntSize(w, h),
        dstOffset = androidx.compose.ui.unit.IntOffset(at.x.toInt(), at.y.toInt()),
        dstSize = androidx.compose.ui.unit.IntSize(size.width.toInt(), size.height.toInt()))
}

/// A downloaded photo, read at about the screen's width.
private fun decodePhoto(path: String): ImageBitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(path, bounds)
    if (bounds.outWidth <= 0) return null
    var sample = 1
    while (bounds.outWidth / (sample * 2) >= 1080) sample *= 2
    return BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })?.asImageBitmap()
}

/// A theme colour: "#rrggbb" or "rgba(r,g,b,a)".
internal fun cssColor(css: String): Color {
    val s = css.trim()
    if (s.startsWith("#") && s.length >= 7) {
        val v = s.substring(1, 7).toLong(16)
        return Color(((v shr 16) and 0xFF).toInt(), ((v shr 8) and 0xFF).toInt(), (v and 0xFF).toInt())
    }
    val inside = s.substringAfter('(', "").substringBefore(')')
    val parts = inside.split(',').mapNotNull { it.trim().toFloatOrNull() }
    if (parts.size >= 3) return Color(parts[0] / 255f, parts[1] / 255f, parts[2] / 255f, parts.getOrElse(3) { 1f })
    return Color.Gray
}

/// The icon's X on a 24 grid (the iPhone's ThemeCheckbox.XMark): a line to a point, or a curve through a control to it.
private val xSteps: List<FloatArray> = listOf(
    floatArrayOf(15.15f, 6.59f), floatArrayOf(15.47f, 6.27f, 15.79f, 6.59f), floatArrayOf(17.41f, 8.21f), floatArrayOf(17.73f, 8.53f, 17.41f, 8.85f), floatArrayOf(14.26f, 12f),
    floatArrayOf(17.41f, 15.15f), floatArrayOf(17.73f, 15.47f, 17.41f, 15.79f), floatArrayOf(15.79f, 17.41f), floatArrayOf(15.47f, 17.73f, 15.15f, 17.41f), floatArrayOf(12f, 14.26f),
    floatArrayOf(8.85f, 17.41f), floatArrayOf(8.53f, 17.73f, 8.21f, 17.41f), floatArrayOf(6.59f, 15.79f), floatArrayOf(6.27f, 15.47f, 6.59f, 15.15f), floatArrayOf(9.74f, 12f),
    floatArrayOf(6.59f, 8.85f), floatArrayOf(6.27f, 8.53f, 6.59f, 8.21f), floatArrayOf(8.21f, 6.59f), floatArrayOf(8.53f, 6.27f, 8.85f, 6.59f), floatArrayOf(12f, 9.74f),
)

internal fun xMark(at: Offset, side: Float): Path {
    val s = side / 24f
    return Path().apply {
        xSteps.forEachIndexed { i, p ->
            if (i == 0) moveTo(at.x + p[0] * s, at.y + p[1] * s)
            else if (p.size == 4) quadraticTo(at.x + p[0] * s, at.y + p[1] * s, at.x + p[2] * s, at.y + p[3] * s)
            else lineTo(at.x + p[0] * s, at.y + p[1] * s)
        }
        close()
    }
}
