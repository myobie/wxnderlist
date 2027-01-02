// Hand-written Kotlin, linked into the module by Skip. Its name must differ from every Swift file's.
package wxnderlist.app

import android.graphics.RenderEffect
import android.graphics.RuntimeShader
import android.graphics.Shader
import android.os.Build
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asComposeRenderEffect
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.layer.CompositingStrategy
import androidx.compose.ui.graphics.layer.GraphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.OffsetMapping
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.input.TransformedText
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.PI
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/// A message, or what an agent is doing (ListChatSpec.messages).
private class Bubble(fields: List<String>) {
    private val f = fields
    private fun at(i: Int) = f.getOrElse(i) { "" }
    val isMessage = at(0) == "m"
    val id = at(1); val author = at(2)
    val isMine = isMessage && at(3) == "1"
    val marks = if (isMessage) at(4) else ""; val spans = if (isMessage) at(5) else ""
    val until = if (isMessage) 0L else at(3).toLongOrNull() ?: 0L
    val words = at(4); val dim = at(5) == "1"; val more = at(6); val button = at(7); val name = at(8)
}

private class Messages(spec: String) {
    private val parts = spec.split('\u001E').map { it.split('\u001F') }
    private fun at(i: Int) = parts[0].getOrElse(i) { "" }
    val unread = at(0); val emptyTitle = at(1); val emptyWords = at(2); val invites = at(3) == "1"; val newest = at(4); val newestIsMine = at(5) == "1"
    val bubbles = parts.drop(1).filter { it[0] == "m" || it[0] == "s" }.map(::Bubble)
    val faces = parts.drop(1).filter { it[0] == "f" }.associate { it[1] to ChatFace(it.drop(2)) }
    fun isFirst(i: Int) = i == 0 || bubbles[i - 1].author != bubbles[i].author
    fun isLast(i: Int) = i == bubbles.size - 1 || bubbles[i + 1].author != bubbles[i].author
}

/// What's in the message box, and what's offered over it (ListChatSpec.box).
private class Writing(spec: String) {
    private val parts = spec.split('\u001E').map { it.split('\u001F') }
    private fun at(i: Int) = parts[0].getOrElse(i) { "" }
    val text = at(0); val caret = at(1).toIntOrNull() ?: 0; val puts = at(2); val calls = at(3).toIntOrNull() ?: 0; val hint = at(4); val can = at(5) == "1"
    val edits = at(6); val pointed = at(7); val marks = at(8); val rests = at(9)
    val offers = parts.drop(1)
}

private fun marks(words: String) = words.split(",").mapNotNull { one -> one.split("-").mapNotNull { it.toIntOrNull() }.takeIf { it.size == 2 } }

/// A list's chat: its messages in bubbles, what the agents are doing, and a box to write in. They go under the card's header and the box,
/// blurred more the further they are. `usable`: it's open, and not small.
@Composable
internal fun ListChat(host: ChatHost, card: ChatCard, look: ChatLook, usable: Boolean, still: Boolean) {
    val messages = remember(host.messages) { Messages(host.messages) }
    val writing = remember(host.box) { Writing(host.box) }
    val density = LocalDensity.current
    var box by remember { mutableFloatStateOf(look["box"] + 2 * look["inside"] - 6) }
    val sizes = remember(host) { ChatSizes(host) }
    val scroll = rememberChatScroll(messages)
    val layer = rememberGraphicsLayer()
    val above = List(3) { rememberGraphicsLayer() }
    val below = List(3) { rememberGraphicsLayer() }
    Box(Modifier.fillMaxSize()) {
        Box(Modifier.fillMaxSize().wxTapStopsWriting(host.writing).drawWithContent {
            layer.record { this@drawWithContent.drawContent() }
            val past = look["veilSoft"] - 24
            val (top, bottom) = scroll.under(density.density)
            drawLayer(layer)
            edge(look, layer, above, 0f, (look["header"] + past).dp.toPx(), true, top)
            val tall = (box + past).dp.toPx()
            edge(look, layer, below, size.height - tall, tall, false, bottom)
        }) {
            if (messages.bubbles.isEmpty()) Empty(host, messages, look, box, sizes) else Bubbles(host, messages, writing, look, box, sizes, scroll, usable, still)
        }
        if (messages.bubbles.isNotEmpty()) ToNewest(look, box, scroll, still)
        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().onSizeChanged {
            box = it.height / density.density
            sizes.box = box
            sizes.tell()
        }) { WriteBox(host, writing, look, usable) }
    }
    // TalkBack says a message that comes in while the chat is open, once.
    val view = LocalView.current
    val before = remember { arrayOf(messages.newest) }
    LaunchedEffect(messages.newest) {
        @Suppress("DEPRECATION")
        if (usable && !messages.newestIsMine && messages.newest > before[0]) view.announceForAccessibility(host.ask("say ${messages.newest}"))
        before[0] = messages.newest
    }
}

/// How tall the messages and the box came out: the card is as tall as they need.
private class ChatSizes(val host: ChatHost) {
    var box = 0f
    var messages = 0f
    /// Each bubble's row, as it was last drawn. One that wasn't yet counts as one line.
    val rows = HashMap<String, Float>()
    private var told = Pair(0f, 0f)
    fun tell() {
        val now = Pair(messages, box)
        if (messages <= 0 || box <= 0 || now == told) return
        told = now
        host.sizes(messages, box)
    }
}

// MARK: Scrolling

/// Where the messages are scrolled to: they follow their end until you scroll up, and again once you're back there (WxCore ChatScroll). The list is
/// drawn from its end, so more messages, a taller box and the keyboard leave that in place.
private class Scrolling(val list: LazyListState, val near: Float) {
    var follows by mutableStateOf(true)
    var missed by mutableStateOf(false)
    fun isAtEnd() = list.firstVisibleItemIndex == 0 && list.firstVisibleItemScrollOffset < near

    /// How much is scrolled under the header and under the box, 0 to 1: at rest the first and the last message are clear.
    fun under(density: Float): Pair<Float, Float> {
        fun part(px: Float): Float { val t = (px / density / 48).coerceIn(0f, 1f); return t * t * (3 - 2 * t) }
        val info = list.layoutInfo
        val last = info.visibleItemsInfo.lastOrNull() ?: return Pair(0f, 0f)
        val bottom = if (list.firstVisibleItemIndex > 0) 1f else part(list.firstVisibleItemScrollOffset.toFloat())
        val top = if (last.index < info.totalItemsCount - 1) 1f else part((last.offset + last.size - (info.viewportEndOffset - info.afterContentPadding)).toFloat())
        return Pair(top, bottom)
    }
}

/// It opens at the first message you haven't seen, if there's more than fits.
@Composable
private fun rememberChatScroll(messages: Messages): Scrolling {
    val first = remember { messages.bubbles.indexOfFirst { it.id == messages.unread }.let { if (it < 0) 0 else messages.bubbles.size - 1 - it } }
    val list = rememberLazyListState(first)
    val near = 24 * LocalDensity.current.density
    val scroll = remember(list) { Scrolling(list, near).apply { follows = first == 0 } }
    LaunchedEffect(list) {
        if (first > 0) {
            // Its top under the header, once it's known how tall it is.
            val info = snapshotFlow { list.layoutInfo }.firstWith { it.visibleItemsInfo.isNotEmpty() }
            val item = info.visibleItemsInfo.firstOrNull { it.index == first }
            if (item != null) list.scrollToItem(first, -(info.viewportEndOffset - info.afterContentPadding - item.size).coerceAtLeast(0))
            scroll.follows = scroll.isAtEnd()
        }
        snapshotFlow { list.isScrollInProgress }.collect { if (!it) { scroll.follows = scroll.isAtEnd(); if (scroll.follows) scroll.missed = false } }
    }
    return scroll
}

private suspend fun <T> kotlinx.coroutines.flow.Flow<T>.firstWith(test: suspend (T) -> Boolean): T {
    var found: T? = null
    try { collect { if (test(it)) { found = it; throw Found() } } } catch (_: Found) {}
    return found!!
}
private class Found : kotlin.coroutines.cancellation.CancellationException("found")

/// Back to the newest message, filled when one came in meanwhile.
@Composable
private fun BoxScope.ToNewest(look: ChatLook, box: Float, scroll: Scrolling, still: Boolean) {
    val scope = rememberCoroutineScope()
    val away by remember { derivedStateOf { !scroll.follows && !scroll.isAtEnd() } }
    val shown by animateFloatAsState(if (away) 1f else 0f, tween(180), label = "to newest")
    if (shown == 0f && !away) return
    val missed = scroll.missed
    Box(
        Modifier.align(Alignment.BottomCenter).padding(bottom = (box + 6).dp).graphicsLayer { alpha = shown; scaleX = 0.7f + 0.3f * shown; scaleY = scaleX }
            .size(32.dp).background(if (missed) look.solid else look.latest, CircleShape)
            .press("Newest message", "chat-latest") { scroll.follows = true; scope.launch { if (still) scroll.list.scrollToItem(0) else scroll.list.animateScrollToItem(0) } },
        contentAlignment = Alignment.Center
    ) { RowIcon("arrow.down", if (missed) look.onSolid else look.latestInk, 20f) }
}

// MARK: The edges

/// Blur that grows towards the edge, along `way`: sideways, then down. `edge`: 0 is strongest at the top, 1 at the bottom.
private const val PROGRESSIVE = """
uniform shader content; uniform float2 way; uniform float tall; uniform float most; uniform float edge;
half4 main(float2 p) {
  float t = clamp(p.y / tall, 0.0, 1.0); if (edge < 0.5) t = 1.0 - t;
  float r = most * t * t; if (r < 0.5) return content.eval(p);
  half4 sum = half4(0); float all = 0.0;
  for (int i = -8; i <= 8; i++) { float x = float(i) / 8.0; float w = exp(-3.0 * x * x); sum += content.eval(p + way * x * r) * w; all += w; }
  return sum / all;
}"""

/// What's scrolled under the header or the box: the card's colour fades in over it (WxCore's veil), and it's blurred more towards the edge. In one pass from
/// Android 13, in three layers on 12; before that there's no blur, and it only fades. `under`: how much is scrolled there.
private fun DrawScope.edge(look: ChatLook, layer: GraphicsLayer, copies: List<GraphicsLayer>, from: Float, tall: Float, atTop: Boolean, under: Float) {
    if (under <= 0 || tall <= 0) return
    val area = IntSize(size.width.roundToInt(), tall.roundToInt())
    fun strip(copy: GraphicsLayer, effect: androidx.compose.ui.graphics.RenderEffect, mask: Brush?) {
        copy.renderEffect = effect
        copy.compositingStrategy = CompositingStrategy.Offscreen
        copy.record(size = area) {
            drawRect(look.ground)
            translate(top = -from) { drawLayer(layer) }
            if (mask != null) drawRect(mask, blendMode = BlendMode.DstIn)
        }
        translate(top = from) { drawLayer(copy) }
    }
    if (Build.VERSION.SDK_INT >= 33) {
        fun pass(x: Float, y: Float) = RenderEffect.createRuntimeShaderEffect(RuntimeShader(PROGRESSIVE).apply {
            setFloatUniform("way", x, y); setFloatUniform("tall", tall); setFloatUniform("most", 14.dp.toPx() * under); setFloatUniform("edge", if (atTop) 0f else 1f)
        }, "content")
        strip(copies[0], RenderEffect.createChainEffect(pass(0f, 1f), pass(1f, 0f)).asComposeRenderEffect(), null)
    } else if (Build.VERSION.SDK_INT >= 31) {
        listOf(2f, 5f, 10f).forEachIndexed { i, r ->
            val a = i * 0.3f
            val stops = arrayOf(0f to Color.Transparent, a to Color.Transparent, a + 0.35f to Color.Black, 1f to Color.Black)
            val mask = Brush.verticalGradient(*(if (atTop) stops.map { (1 - it.first) to it.second }.reversed().toTypedArray() else stops), startY = 0f, endY = tall)
            strip(copies[i], RenderEffect.createBlurEffect(r.dp.toPx() * under, r.dp.toPx() * under, Shader.TileMode.CLAMP).asComposeRenderEffect(), mask)
        }
    }
    // (Without a blur the words have to fade further to leave the header calm.)
    val more = if (Build.VERSION.SDK_INT >= 31) 1f else 1.5f
    val soft = look["veilSoft"].dp.toPx() / tall
    val stops = look.veil.mapIndexed { i, alpha -> (if (i == look.veil.size - 1) 1f else minOf(0.999f, soft * i / (look.veil.size - 2))) to look.ground.copy(alpha = minOf(1f, alpha * more) * under) }
    val veil = if (atTop) stops.map { (1 - it.first) to it.second }.reversed() else stops
    drawRect(Brush.verticalGradient(*veil.toTypedArray(), startY = from, endY = from + tall), Offset(0f, from), Size(size.width, tall))
}

// MARK: Messages

@Composable
private fun Bubbles(host: ChatHost, messages: Messages, writing: Writing, look: ChatLook, box: Float, sizes: ChatSizes, scroll: Scrolling, usable: Boolean, still: Boolean) {
    val density = LocalDensity.current
    val widths = remember { mutableStateMapOf<String, Float>() }
    // Who wrote one, and when, fits between two people's bubbles at any text size.
    val whoLine = 14 * density.fontScale
    val gap = maxOf(look["gap"], whoLine + 8)
    val count = messages.bubbles.size
    fun tell() {
        var tall = 9 + gap
        for (i in count - 1 downTo 0) {
            tall += sizes.rows[messages.bubbles[i].id] ?: (look["line"] + 2 * look["padY"])
            if (tall > 3000) break
        }
        sizes.messages = tall
        sizes.tell()
    }
    LaunchedEffect(messages) { tell() }
    // A message came in, or was sent. (Not for what was there as it opened.)
    val before = remember { arrayOf(messages.newest) }
    LaunchedEffect(messages.newest) {
        if (messages.newest == before[0]) return@LaunchedEffect
        before[0] = messages.newest
        if (scroll.isAtEnd()) return@LaunchedEffect
        if (scroll.follows || messages.newestIsMine) {
            scroll.follows = true
            if (still) scroll.list.scrollToItem(0) else scroll.list.animateScrollToItem(0)
        } else scroll.missed = true
    }
    val pointed = messages.bubbles.indexOfFirst { it.id == writing.pointed }
    val under = if (pointed < 0) -1 else (pointed until count).first { messages.isLast(it) }
    val rows = remember(messages) { messages.bubbles.reversed() }
    LazyColumn(
        Modifier.fillMaxSize().testTag("chat-messages"), scroll.list, reverseLayout = true, verticalArrangement = Arrangement.Top, userScrollEnabled = usable,
        contentPadding = PaddingValues(start = look["inside"].dp, end = look["inside"].dp, top = (look["header"] + 9).dp, bottom = (box + gap).dp)
    ) {
        itemsIndexed(rows, key = { _, it -> it.id }) { at, bubble ->
            val i = count - 1 - at
            Box(Modifier.fillMaxWidth().onSizeChanged {
                val tall = it.height / density.density
                if (sizes.rows[bubble.id] != tall) { sizes.rows[bubble.id] = tall; tell() }
            }.padding(top = (if (i == 0) 0f else if (messages.isFirst(i)) gap else look["joinedGap"]).dp)) {
                BubbleRow(host, messages, i, writing, look, widths)
                if (i == under) Who(host, messages.bubbles[pointed], look, whoLine, Modifier.align(if (bubble.isMine) Alignment.BottomEnd else Alignment.BottomStart))
            }
        }
    }
}

/// Who wrote a message, and when: in the gap under its run while it's pointed at, so nothing moves.
@Composable
private fun Who(host: ChatHost, bubble: Bubble, look: ChatLook, line: Float, modifier: Modifier) {
    var words by remember(bubble.id, bubble.spans) { mutableStateOf(host.ask("who ${bubble.id}")) }
    LaunchedEffect(bubble.id) { while (true) { delay(60_000); words = host.ask("who ${bubble.id}") } }
    val indent = if (bubble.isMine) 4f else look["indent"] + 4
    BasicText(words, modifier.padding(start = if (bubble.isMine) 0.dp else indent.dp, end = if (bubble.isMine) indent.dp else 0.dp).offset(y = (line + 3).dp).testTag("chat-who"),
              style = TextStyle(color = look.secondary, fontSize = 12.sp, lineHeight = 14.sp), maxLines = 1, overflow = TextOverflow.Ellipsis)
}

@Composable
private fun BubbleRow(host: ChatHost, messages: Messages, i: Int, writing: Writing, look: ChatLook, widths: MutableMap<String, Float>) {
    val bubble = messages.bubbles[i]
    val density = LocalDensity.current
    Row(Modifier.fillMaxWidth(), horizontalArrangement = if (bubble.isMine) Arrangement.End else Arrangement.Start, verticalAlignment = Alignment.Bottom) {
        if (!bubble.isMine) Box(Modifier.width(look["indent"].dp).clearAndSetSemantics {}) {
            val face = messages.faces[bubble.author]
            if (messages.isLast(i) && face != null) FaceDisc(face, look["faceSize"], look)
        }
        // A bubble's corners go by its own width and those it's joined to (WxCore ChatBubbles.corners). One not drawn yet counts as alike.
        val outline = { size: Size ->
            val width = size.width / density.density
            fun far(other: Int, none: Boolean): Float {
                val it = if (none) return look["corner"] else widths[messages.bubbles[other].id] ?: width
                return if (width <= it + 1) look["joinedCorner"] else look["corner"]
            }
            val nearTop = if (messages.isFirst(i)) look["corner"] else look["joinedCorner"]
            val farTop = far(i - 1, messages.isFirst(i))
            val farBottom = far(i + 1, messages.isLast(i))
            fun c(r: Float) = CornerRadius(r * density.density)
            val near = Pair(c(nearTop), c(look["joinedCorner"]))
            val far = Pair(c(farTop), c(farBottom))
            if (bubble.isMine) RoundRect(0f, 0f, size.width, size.height, far.first, near.first, near.second, far.second)
            else RoundRect(0f, 0f, size.width, size.height, near.first, far.first, far.second, near.second)
        }
        val ground = Modifier
            .then(Modifier.widthIn(max = bubbleWidth(look)))
            .onSizeChanged { val w = it.width / density.density; if (kotlin.math.abs((widths[bubble.id] ?: 0f) - w) > 0.5f) widths[bubble.id] = w }
            .drawBehind {
                val shape = outline(size)
                drawPath(Path().apply { addRoundRect(shape) }, if (bubble.isMine) look.mine else look.bubble)
                // Being changed.
                if (bubble.id == writing.edits) drawPath(Path().apply { addRoundRect(RoundRect(-1.dp.toPx(), -1.dp.toPx(), size.width + 1.dp.toPx(), size.height + 1.dp.toPx(), shape.topLeftCornerRadius, shape.topRightCornerRadius, shape.bottomRightCornerRadius, shape.bottomLeftCornerRadius)) }, look.solid, style = Stroke(2.dp.toPx()))
            }
        if (bubble.isMessage) Message(host, bubble, look, ground) else Status(host, bubble, look, ground)
    }
}

/// The widest a bubble gets: a long answer never takes the full width.
@Composable private fun bubbleWidth(look: ChatLook) = LocalChatWidth.current.dp - (look["margin"] + 2 * look["inside"]).dp
internal val LocalChatWidth = androidx.compose.runtime.compositionLocalOf { 360f }

private fun bubbleText(look: ChatLook, color: Color) =
    TextStyle(color = color, fontSize = look["text"].sp, lineHeight = look["line"].sp, lineHeightStyle = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None))

/// A message: its text as a comment's. A tap shows who wrote it and when; held, there's a menu.
@Composable
private fun Message(host: ChatHost, bubble: Bubble, look: ChatLook, ground: Modifier) {
    var menu by remember { mutableStateOf<List<String>?>(null) }
    val haptics = LocalHapticFeedback.current
    val words = remember(bubble.spans, bubble.marks, look) {
        AnnotatedString.Builder().apply {
            for (part in bubble.spans.split('\u001D')) {
                val fields = part.split('\u001C', limit = 3)
                if (fields.size < 3) continue
                val start = length
                append(fields[2])
                addStyle(SpanStyle(fontWeight = if ('b' in fields[0]) FontWeight.Bold else null, fontStyle = if ('i' in fields[0]) FontStyle.Italic else null,
                                   fontFamily = if ('c' in fields[0]) FontFamily.Monospace else null), start, length)
                if (fields[1].isNotEmpty()) addLink(tapped(fields[1], look.link, underlined = true) { host.ask("link $it") }, start, length)
            }
            // Names in the links' colour.
            for ((from, to) in marks(bubble.marks)) if (to <= length) addStyle(SpanStyle(color = look.link), from, to)
        }.toAnnotatedString()
    }
    fun hold() {
        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
        menu = host.ask("menu ${bubble.id}").split("\n").filter { it.isNotEmpty() }
    }
    Box(
        ground.pointerInput(bubble.id) { detectTapGestures(onLongPress = { hold() }) { host.ask("point ${bubble.id}") } }
            .semantics(mergeDescendants = true) {
                contentDescription = host.ask("say ${bubble.id}")
                onClick("Show when") { host.ask("point ${bubble.id}"); true }
                onLongClick("Options") { hold(); true }
            }
            .testTag("chat-message")
    ) {
        BasicText(words, Modifier.padding(horizontal = look["padX"].dp, vertical = look["padY"].dp), style = bubbleText(look, look.text))
        DropdownMenu(menu != null, { menu = null }, containerColor = look.ground) {
            for (name in menu.orEmpty()) DropdownMenuItem(
                text = { BasicText(name, style = TextStyle(color = if (name.startsWith("Delete")) look.danger else look.text, fontSize = 16.sp)) },
                onClick = {
                    menu = null
                    host.ask(when (name) { "Copy Text" -> "copy"; "Edit" -> "edit"; "Delete Message" -> "delete"; else -> "report" } + " " + bubble.id)
                }
            )
        }
    }
}

/// What an agent is doing with what it was asked, at the chat's end: three dots while it works, else a line; not picked up for a while, why that may be and
/// how to start it.
@Composable
private fun Status(host: ChatHost, bubble: Bubble, look: ChatLook, ground: Modifier) {
    Column(ground.padding(horizontal = look["padX"].dp, vertical = look["padY"].dp).testTag("chat-status")) {
        if (bubble.until > 0) {
            Box(Modifier.height(with(LocalDensity.current) { look["line"].sp.toDp() }).semantics { contentDescription = "${bubble.name}: ${bubble.words}" }, contentAlignment = Alignment.CenterStart) { Dots(bubble.until, look.secondary) }
        } else {
            BasicText(bubble.words, style = bubbleText(look, if (bubble.dim) look.secondary else look.text))
        }
        if (bubble.more.isNotEmpty()) BasicText(bubble.more, Modifier.padding(top = 2.dp), style = TextStyle(color = look.secondary, fontSize = 15.sp, lineHeight = 20.sp))
        if (bubble.button.isNotEmpty()) Box(
            Modifier.padding(top = 8.dp, bottom = 4.dp).fillMaxWidth().heightIn(min = 34.dp).background(look.ground, CircleShape).press(bubble.button, "chat-start-agent") { host.ask("start ${bubble.author}") }.padding(horizontal = 14.dp, vertical = 6.dp),
            contentAlignment = Alignment.Center
        ) { BasicText(bubble.button, style = TextStyle(color = look.text, fontSize = 15.sp, fontWeight = FontWeight.Medium)) }
    }
}

/// Three dots that rise one after the other until `until`, when nothing says it's still at work.
@Composable
private fun Dots(until: Long, color: Color) {
    val still = stands()
    var now by remember { mutableStateOf(0L) }
    LaunchedEffect(until, still) { while (!still && System.currentTimeMillis() < until) androidx.compose.runtime.withFrameMillis { now = System.currentTimeMillis() }; now = 0 }
    Box(Modifier.size(26.dp, 12.dp).drawBehind {
        for (i in 0..2) {
            val at = ((now / 1000.0 - i * 0.15) / 1.2).mod(1.0)
            val rise = if (now > 0 && at < 0.4) 3 * sin(at / 0.4 * PI) else 0.0
            drawCircle(color, 3.dp.toPx(), Offset((3 + 10 * i).dp.toPx(), size.height / 2 - rise.dp.toPx()))
        }
    })
}

/// A chat with nothing in it: what it's for. With nobody else on the list, a way to invite someone.
@Composable
private fun Empty(host: ChatHost, messages: Messages, look: ChatLook, box: Float, sizes: ChatSizes) {
    val density = LocalDensity.current
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(top = look["header"].dp, bottom = box.dp)) {
        Column(
            Modifier.fillMaxWidth().onSizeChanged { sizes.messages = it.height / density.density; sizes.tell() }.padding(start = 20.dp, end = look["inside"].dp, top = 8.dp, bottom = 18.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Column(Modifier.semantics(mergeDescendants = true) {}.testTag("chat-empty"), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                BasicText(messages.emptyTitle, style = TextStyle(color = look.text, fontSize = 17.sp, fontWeight = FontWeight.SemiBold))
                BasicText(messages.emptyWords, style = TextStyle(color = look.secondary, fontSize = 15.sp, lineHeight = 20.sp))
            }
            if (messages.invites) Row(
                Modifier.defaultMinSize(minHeight = 38.dp).background(look.bubble, RoundedCornerShape(19.dp)).press("Invite People", "chat-invite") { host.ask("invite") }.padding(start = 11.dp, end = 16.dp, top = 8.dp, bottom = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically
            ) {
                RowIcon("person.2.16", look.text, 20f)
                BasicText("Invite People", style = TextStyle(color = look.text, fontSize = 15.sp))
            }
        }
    }
}

// MARK: Writing

/// The box, with what's offered for "@…" over it: up to six lines. Return is a new line; the button (or Ctrl-Return) sends, or saves the message being changed.
@Composable
private fun WriteBox(host: ChatHost, writing: Writing, look: ChatLook, usable: Boolean) {
    val inside = look["inside"]
    val control = look["box"]
    val focus = remember { FocusRequester() }
    val manager = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    // (Drawn again with what was there: the caret too.)
    var value by remember { mutableStateOf(TextFieldValue(writing.text, TextRange(writing.caret.coerceAtMost(writing.text.length)))) }
    var puts by remember { mutableStateOf(writing.puts) }
    if (writing.puts != puts) {
        puts = writing.puts
        value = TextFieldValue(writing.text, TextRange(writing.caret.coerceAtMost(writing.text.length)))
    }
    val focuses = LocalFocusManager.current
    val rests = remember { arrayOf(writing.rests) }
    LaunchedEffect(writing.rests) {
        if (writing.rests != rests[0]) focuses.clearFocus()
        rests[0] = writing.rests
    }
    val calls = remember { intArrayOf(writing.calls) }
    LaunchedEffect(writing.calls) {
        if (writing.calls != calls[0]) { focus.requestFocus(); keyboard?.show() }
        calls[0] = writing.calls
    }
    DisposableEffect(host) { onDispose { if (host.writing) { host.writing = false; host.ask("writing 0") } } }
    LaunchedEffect(usable) { if (!usable && host.writing) manager.clearFocus() }
    val empty = value.text.isBlank()
    val editing = writing.edits.isNotEmpty()
    Column(Modifier.fillMaxWidth().padding(start = inside.dp, end = inside.dp, top = 6.dp, bottom = inside.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (writing.offers.isNotEmpty()) Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(vertical = 2.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            writing.offers.forEachIndexed { i, offer -> Chip(offer, look) { host.ask("offer $i") } }
        }
        Column(Modifier.fillMaxWidth().defaultMinSize(minHeight = control.dp).background(look.over, RoundedCornerShape((control / 2).dp)).padding(start = 16.dp, end = ((control - look["send"]) / 2).dp).testTag("chat-box")) {
            if (editing) Row(Modifier.fillMaxWidth().padding(top = 12.dp).heightIn(min = 16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                RowIcon("pencil", look.secondary)
                BasicText("Editing your message", Modifier.weight(1f), style = TextStyle(color = look.secondary, fontSize = 14.sp), maxLines = 1)
                Box(Modifier.size(look["send"].dp, 24.dp).press("Stop editing", "chat-stop-editing") { host.ask("stop") }, contentAlignment = Alignment.Center) { RowIcon("xmark", look.secondary) }
            }
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                BasicTextField(
                    value = value,
                    onValueChange = { new ->
                        val typed = new.text != value.text
                        val moved = new.selection != value.selection
                        value = new
                        if (typed) {
                            val put = host.ask("type ${new.selection.end}\u001F${new.text}")
                            if (put.isNotEmpty()) value = put.split('\u001F', limit = 2).let { TextFieldValue(it[1], TextRange(it[0].toInt())) }
                        } else if (moved) host.ask("caret ${new.selection.end}")
                    },
                    enabled = writing.can && usable,
                    maxLines = 6,
                    textStyle = TextStyle(color = look.text, fontSize = look["text"].sp, lineHeight = look["line"].sp),
                    cursorBrush = SolidColor(look.solid),
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                    visualTransformation = remember(writing.marks, writing.text, look) { Marked(writing.text, writing.marks, look.link) },
                    decorationBox = { inner ->
                        Box(contentAlignment = Alignment.CenterStart) {
                            if (value.text.isEmpty()) BasicText(writing.hint, maxLines = 1, overflow = TextOverflow.Ellipsis, style = TextStyle(color = look.hint, fontSize = look["text"].sp, lineHeight = look["line"].sp))
                            inner()
                        }
                    },
                    modifier = Modifier.weight(1f).focusRequester(focus)
                        .onFocusChanged { if (it.isFocused != host.writing) { host.writing = it.isFocused; host.ask("writing ${if (it.isFocused) 1 else 0}"); host.moved() } }
                        .onPreviewKeyEvent { event ->
                            when {
                                event.key == Key.Enter && (event.isCtrlPressed || event.isMetaPressed) -> { if (event.type == KeyEventType.KeyDown && !empty) host.ask("send"); true }
                                event.key == Key.Escape && editing -> { if (event.type == KeyEventType.KeyDown) host.ask("stop"); true }
                                else -> false
                            }
                        }
                        .padding(top = if (editing) 10.dp else ((control - look["line"]) / 2).dp, bottom = ((control - look["line"]) / 2).dp)
                        .semantics { contentDescription = writing.hint }
                        .testTag("chat-text")
                )
                if ((host.writing || editing) && !empty) Box(
                    Modifier.padding(bottom = ((control - look["send"]) / 2).dp).size(look["send"].dp).background(look.solid, CircleShape).press(if (editing) "Save" else "Send", "chat-send") { host.ask("send") },
                    contentAlignment = Alignment.Center
                ) { RowIcon(if (editing) "checkmark" else "arrow.up", look.onSolid, 20f) }
            }
        }
    }
}

/// People's names and to-dos' titles in the links' colour as you write them.
private class Marked(private val words: String, private val marks: String, private val color: Color) : VisualTransformation {
    override fun filter(text: AnnotatedString): TransformedText {
        // (A key later than what Swift last read: its marks come a moment after.)
        if (marks.isEmpty() || text.text != words) return TransformedText(text, OffsetMapping.Identity)
        return TransformedText(AnnotatedString.Builder(text).apply { for ((from, to) in marks(marks)) if (to <= text.length) addStyle(SpanStyle(color = color), from, to) }.toAnnotatedString(), OffsetMapping.Identity)
    }
}

/// Something to put in for "@…": a person, an agent to add, or a to-do.
@Composable
private fun Chip(offer: List<String>, look: ChatLook, act: () -> Unit) {
    val person = offer[0] == "n"
    val ink = if (person) look.onButtons else look.pills
    Row(Modifier.height(32.dp).background(if (person) look.buttons else look.bubble, CircleShape).press(offer.getOrElse(3) { "" }, "mention") { act() }.padding(horizontal = 14.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
        if (offer[0] == "t") RowIcon("link.16", ink)
        BasicText(offer.getOrElse(1) { "" }, style = TextStyle(color = ink, fontSize = 15.sp, fontWeight = FontWeight.Medium), maxLines = 1, softWrap = false)
        val owner = offer.getOrElse(2) { "" }
        if (owner.isNotEmpty()) BasicText(owner, style = TextStyle(color = ink.copy(alpha = ink.alpha * 0.75f), fontSize = 15.sp), maxLines = 1, softWrap = false)
    }
}
