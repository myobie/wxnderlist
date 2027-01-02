// Hand-written Kotlin, linked into the module by Skip. Its name must differ from every Swift file's.
package wxnderlist.app

import android.provider.Settings
import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imeAnimationTarget
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.Image
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.FocusManager
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.PointerEvent
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.node.PointerInputModifierNode
import androidx.compose.ui.node.requireDensity
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.isTraversalGroup
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.traversalIndex
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.coroutines.cancellation.CancellationException
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/// The lists' chats that are on screen. A list's bar has the chat's button (WxChatButton), which says what the chat shows;
/// WxChatLayers draws the chat over everything the app draws, and under its sheets.
internal object ChatStage {
    private val hosts = HashMap<String, ChatHost>()
    val shown = mutableStateListOf<ChatHost>()
    fun host(list: String): ChatHost = hosts.getOrPut(list) { ChatHost(list) }
    fun leave(host: ChatHost) {
        shown.remove(host)
        if (host !in shown) hosts.remove(host.list)
    }
}

/// One list's chat: what it shows (strings ListChatSpec.swift writes), where its list is, and how far it has grown.
internal class ChatHost(val list: String) {
    var card by mutableStateOf<ChatCard?>(null)
    var messages by mutableStateOf("")
    var box by mutableStateOf("")
    var look by mutableStateOf<ChatLook?>(null)
    /// Asks Swift something, or says what was done (ListChatSpec.ask).
    var ask: (String) -> String = { "" }

    /// On the screen, in pixels: the button, the list's page, and the top of the bar at its bottom.
    var button by mutableStateOf<Rect?>(null)
    var pane by mutableStateOf<Rect?>(null)
    var bar by mutableStateOf<Float?>(null)

    /// The box has the focus; a finger came down on the button: the chat is made now, unseen, so it moves at once.
    var writing by mutableStateOf(false)
    var prepared by mutableStateOf(false)
    /// It's more than the button.
    var active by mutableStateOf(false)
    /// It moved. Whatever draws from `frame` reads it.
    var tick by mutableIntStateOf(0)
    /// Goes up when something is to move.
    var wake by mutableIntStateOf(0)
    var moving = false
    /// What it's on its way to, as last said to Swift.
    private var target = ""
    private var room = ""
    private var last: Triple<Int, String, ChatFrame>? = null

    fun go(open: Boolean, preview: Boolean, adding: Boolean, tall: Boolean, still: Boolean) {
        fun f(on: Boolean) = if (on) 1 else 0
        val now = "go ${f(open)} ${f(preview)} ${f(adding)} ${f(tall)} ${f(still)}"
        if (now == target) return
        target = now
        ask(now)
        moved()
        wake++
    }

    fun open(focus: FocusManager, still: Boolean) {
        focus.clearFocus()
        prepared = true
        go(true, false, false, card?.tall == true, still)
        ask("open")
    }

    fun close(focus: FocusManager, still: Boolean) {
        focus.clearFocus()
        go(false, false, false, card?.tall == true, still)
        ask("close")
    }

    /// What a finger let go of asks for.
    fun let(what: String, focus: FocusManager, still: Boolean) {
        when {
            what == "open" -> if (card?.open != true) open(focus, still) else wake++
            what == "close" -> if (card?.open == true) close(focus, still) else { moved(); wake++ }
            what.isNotEmpty() -> { ask(what); wake++ }
        }
    }

    fun sizes(messages: Float, box: Float) {
        ask("sizes $messages $box")
        moved()
        wake++
    }

    /// (Also from where it's laid out: it's told, not drawn, then.)
    fun moved() {
        tick++
        last = null
        val now = ask("at 0 -1 0 ${room.ifEmpty { "400 800 100 300 40 80 0 0 0" }}").startsWith("1")
        if (now != active) active = now
        if (!now && card?.open != true) prepared = false
    }

    /// Where everything is. `at`: its room, in dp: width, height, top, the button's left, top and width, the keyboard now and once it's up, and how wide
    /// a wide list's new message is (ListChatSpec.move).
    fun frame(at: String): ChatFrame {
        val now = tick
        val c = card
        room = at
        val asked = "at ${c?.faces?.count { !it.extra } ?: 0} ${c?.writer ?: -1} ${if (c?.extra == true) 1 else 0} $at"
        last?.let { if (it.first == now && it.second == asked) return it.third }
        return ChatFrame(ask(asked)).also { last = Triple(now, asked, it) }
    }

    fun room() = room

    /// Steps the springs with the screen, as long as anything moves.
    suspend fun run() {
        snapshotFlow { wake }.collect {
            var before = 0L
            moving = true
            while (moving) androidx.compose.runtime.withFrameNanos { now ->
                val seconds = if (before == 0L) 1.0 / 120 else (now - before) / 1e9
                before = now
                moving = ask("move $seconds") != "1"
                moved()
            }
        }
    }
}

/// Where everything is now, in dp from the list's top left (FloatingChat.Motion.Frame).
internal class ChatFrame(words: String) {
    private val n = words.split(" ").map { it.toFloatOrNull() ?: 0f }
    private fun at(i: Int) = n.getOrElse(i) { 0f }
    val x = at(1); val y = at(2); val width = at(3); val height = at(4); val top = at(5); val bottom = at(6)
    /// The chat in it, which is this size all along.
    val fullWidth = at(7); val fullHeight = at(8)
    val icon = at(9); val words = at(10); val chat = at(11); val controls = at(12); val lift = at(13); val chatY = at(14)
    val small = at(15); val handle = at(16); val open = at(17)
    class Face(val x: Float, val y: Float, val size: Float, val opacity: Float)
    val faces = faces(n, 18)

    companion object {
        fun faces(n: List<Float>, from: Int) = (from until n.size - 3 step 4).map { Face(n[it], n[it + 1], n[it + 2], n[it + 3]) }
    }
}

internal class ChatFace(private val fields: List<String>, val extra: Boolean = false) {
    val isAgent = fields.getOrElse(0) { "p" } == "a"
    private fun at(i: Int) = fields.getOrElse(i) { "" }
    val initials = at(1); val color = cssColor(at(if (isAgent) 1 else 2)); val picture = if (isAgent) "" else at(3)
    val ring = if (isAgent || at(4).isEmpty()) null else cssColor(at(4)); val name = at(5)
    val eyeColor = if (isAgent) cssColor(at(2)) else Color.White
    val eyes = if (isAgent) at(3).split(";").map { eye -> eye.split(",").map { it.toFloatOrNull() ?: 0f } }.filter { it.size == 5 } else emptyList()
}

/// What the button and the card show (ListChatSpec.card).
internal class ChatCard(spec: String) {
    private val parts = spec.split('\u001E').map { it.split('\u001F') }
    private fun at(part: Int, field: Int) = parts.getOrNull(part)?.getOrNull(field) ?: ""
    private fun on(part: Int, field: Int) = at(part, field) == "1"
    val open = on(0, 0); val says = on(0, 1); val adding = on(0, 2); val tall = on(0, 3); val wide = on(0, 4); val bare = on(0, 5); val height = at(0, 6); val front = on(0, 7)
    val count = at(1, 0); val saidCount = at(1, 1); val said = at(1, 2); val saidBy = at(1, 3); val dim = on(1, 4); val label = at(1, 5); val saidLabel = at(1, 6)
    val writer = at(2, 0).toIntOrNull() ?: -1; val extra = on(2, 1); val more = at(2, 2)
    val newestBy = at(3, 0); val newest = at(3, 1); val title = at(3, 2)
    val faces = parts.drop(4).let { all -> all.mapIndexed { i, face -> ChatFace(face, extra && i == all.size - 1) } }
}

/// The colours, the sizes by name and the shapes (ListChatSpec).
internal class ChatLook(palette: String, sizes: String, shapes: String) {
    private val c = palette.split("|").map(::cssColor)
    private fun at(i: Int) = c.getOrElse(i) { Color.Gray }
    // The rows' own, then the card's.
    val row = at(0); val rowSecondary = at(1); val rowButtons = at(2); val rowBase = at(3)
    val ground = at(4); val text = at(5); val secondary = at(6); val tertiary = at(7); val link = at(8); val bubble = at(9); val mine = at(10); val solid = at(11); val onSolid = at(12)
    val over = at(13); val overInk = at(14); val latest = at(15); val latestInk = at(16); val hint = at(17)
    val buttons = at(18); val onButtons = at(19); val pills = at(20); val shadow = at(21); val danger = at(22)
    private val n = sizes.split(";").associate { it.substringBefore("=") to (it.substringAfter("=").toFloatOrNull() ?: 0f) }
    operator fun get(name: String): Float = n[name] ?: 0f
    val veil = (0..5).map { this["veil$it"] }
    val hexagon: Path = svgPath(shapes.substringAfterLast("|"))
}

/// Text that stays this size however large the phone's text is: what's around it can't grow.
@Composable internal fun fixed(size: Float): TextUnit = with(LocalDensity.current) { size.dp.toSp() }

/// Nothing moves by itself: the phone's animations are off.
@Composable internal fun stands(): Boolean {
    val context = LocalContext.current
    return remember { Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }
}

@Composable internal fun Modifier.press(label: String, tag: String = "", act: () -> Unit): Modifier =
    clickable(remember { MutableInteractionSource() }, null, role = Role.Button, onClick = act).semantics { contentDescription = label }.testTag(tag)

/// Where a list's page is, or the top of the bar at its bottom.
fun Modifier.wxChatPlace(list: String, what: String): Modifier = if (list.isEmpty()) this else onGloballyPositioned { at ->
    if (!at.isAttached) return@onGloballyPositioned
    val host = ChatStage.host(list)
    val from = at.positionInWindow()
    if (what == "bar") {
        if (host.bar != from.y) host.bar = from.y
    } else {
        val now = Rect(from, Size(at.size.width.toFloat(), at.size.height.toFloat()))
        if (host.pane != now) host.pane = now
    }
}

// MARK: The button

/// The chat, closed, in its list's bar: the other people's faces, and a bubble or how many messages you haven't read. Tapped or pulled
/// down it opens. (ListChatSpec.swift says what the strings are.)
@Composable
fun WxChatButton(list: String, card: String, messages: String, box: String, palette: String, sizes: String, shapes: String, ask: (String) -> String, modifier: Modifier) {
    val host = remember(list) { ChatStage.host(list) }
    val shown = remember(card) { ChatCard(card) }
    val look = remember(palette, sizes, shapes) { ChatLook(palette, sizes, shapes) }
    host.ask = ask
    SideEffect {
        host.card = shown
        host.look = look
        host.messages = messages
        host.box = box
    }
    DisposableEffect(host) {
        if (host !in ChatStage.shown) ChatStage.shown.add(host)
        onDispose { ChatStage.leave(host) }
    }
    val focus = LocalFocusManager.current
    val still = stands()
    val people = shown.faces.filter { !it.extra }
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val countStyle = TextStyle(fontSize = fixed(look["countText"]), fontWeight = FontWeight.Bold)
    val moreStyle = TextStyle(fontSize = fixed(13f), fontWeight = FontWeight.SemiBold)
    val width = remember(people.size, shown.more, shown.count, density, look) {
        fun wide(words: String, style: TextStyle) = if (words.isEmpty()) 0f else measurer.measure(words, style).size.width / density.density
        ask("button ${people.size} ${wide(shown.more, moreStyle)} ${wide(shown.count, countStyle)}").toFloatOrNull() ?: 0f
    }
    val place = Modifier.onGloballyPositioned { at ->
        val now = Rect(at.positionInWindow(), Size(at.size.width.toFloat(), at.size.height.toFloat()))
        if (at.isAttached && host.button != now) host.button = now
    }
    // Nobody else: only where it would be.
    if (people.isEmpty()) return Box(modifier.then(place).size(0.dp, look["button"].dp))
    val tall = look["button"]
    Box(
        modifier.then(place).size(width.dp, tall.dp)
            .graphicsLayer { alpha = if (host.active) 0f else 1f }
            .chatDrag(host, { "hold 0" }, way = 1, pressed = { host.prepared = true }, tapped = { host.open(focus, still) }) { host.let(it, focus, still) }
            .clearAndSetSemantics {
                contentDescription = shown.label
                role = Role.Button
                onClick { host.open(focus, still); true }
            }
            .testTag("listPeople")
            .background(look.row, CircleShape)
    ) {
        val at = remember(people.size) { ChatFrame.faces(ask("faces ${people.size}").split(" ").map { it.toFloatOrNull() ?: 0f }, 0) }
        Faces(people, shown.more, look) { at }
        End(shown, look, countStyle, Modifier)
    }
}

/// The bubble, or the count in its place, at the button's end.
@Composable
private fun End(card: ChatCard, look: ChatLook, style: TextStyle, modifier: Modifier) {
    Box(modifier.fillMaxWidth().height(look["button"].dp), contentAlignment = Alignment.CenterEnd) {
        if (card.count.isEmpty()) {
            Box(Modifier.padding(end = look["afterIcon"].dp)) { RowIcon("bubble.left", look.rowSecondary, look["icon"]) }
        } else {
            Count(card.count, look, look["count"], look["countPad"], style, Modifier.padding(end = (look["afterIcon"] - (look["count"] - look["icon"]) / 2).dp))
        }
    }
}

@Composable
private fun Count(words: String, look: ChatLook, size: Float, pad: Float, style: TextStyle, modifier: Modifier) {
    Box(modifier.defaultMinSize(size.dp, size.dp).background(look.rowBase, CircleShape).padding(horizontal = pad.dp), contentAlignment = Alignment.Center) {
        BasicText(words, style = style.copy(color = look.rowButtons), maxLines = 1, softWrap = false)
    }
}

// MARK: Faces

/// A face with room for its ring, drawn at this size and scaled to where it is.
private const val FACE = 28f
private const val ROOM = 6f

/// The same faces in the button, the new message and the chat's header. `at`: where each is, read as it's drawn.
@Composable
private fun Faces(faces: List<ChatFace>, more: String, look: ChatLook, at: () -> List<ChatFrame.Face>) {
    Box {
        faces.forEachIndexed { i, face ->
            Box(
                Modifier.graphicsLayer {
                    val one = at().getOrNull(i) ?: return@graphicsLayer
                    val k = one.size / FACE
                    alpha = one.opacity
                    transformOrigin = TransformOrigin(0f, 0f)
                    scaleX = k
                    scaleY = k
                    translationX = (one.x - ROOM * k) * density
                    translationY = (one.y - ROOM * k) * density
                    compositingStrategy = CompositingStrategy.Offscreen
                }.size((FACE + 2 * ROOM).dp).drawWithContent {
                    // Someone who's here has a ring around them: green, or yellow while idle.
                    if (face.ring != null) drawCircle(face.ring, (FACE / 2 + RING_AT).dp.toPx(), style = Stroke(RING.dp.toPx()))
                    drawContent()
                    val all = at()
                    val one = all.getOrNull(i) ?: return@drawWithContent
                    val next = (i + 1 until faces.size).firstOrNull { (all.getOrNull(it)?.opacity ?: 0f) > 0 } ?: return@drawWithContent
                    cut(faces[next], one, all[next], look)
                },
                contentAlignment = Alignment.Center
            ) { FaceDisc(face, FACE, look) }
        }
        if (more.isNotEmpty()) BasicText(
            more, style = TextStyle(color = look.rowSecondary, fontSize = fixed(13f), fontWeight = FontWeight.SemiBold), maxLines = 1, softWrap = false,
            modifier = Modifier.graphicsLayer {
                val all = at()
                val last = all.getOrNull(faces.count { !it.extra } - 1) ?: return@graphicsLayer
                alpha = all.take(faces.count { !it.extra }).minOf { it.opacity }
                translationX = (last.x + last.size + 4) * density
                translationY = (last.y + last.size / 2) * density - size.height / 2
            }
        )
    }
}

private const val GAP = 1.4f
private const val RING = 1.2f * GAP
private const val RING_AT = 1.6f * GAP

/// The face over it is cut out of it, with a gap: what's behind them shows there.
private fun DrawScope.cut(over: ChatFace, one: ChatFrame.Face, next: ChatFrame.Face, look: ChatLook) {
    val k = FACE / one.size
    val side = next.size * k
    val gap = GAP * next.size / FACE * k
    val from = Offset(((next.x - one.x) * k + ROOM).dp.toPx(), ((next.y - one.y) * k + ROOM).dp.toPx())
    val ink = Color.Black.copy(alpha = next.opacity)
    if (over.isAgent) {
        val scale = (side / 20).dp.toPx()
        withTransform({ translate(from.x, from.y); scale(scale, scale, Offset.Zero) }) {
            drawPath(look.hexagon, ink, blendMode = BlendMode.DstOut)
            drawPath(look.hexagon, ink, style = Stroke(2 * gap * 20 / side), blendMode = BlendMode.DstOut)
        }
    } else {
        val radius = side / 2 + if (over.ring == null) gap else 3.2f * gap
        drawCircle(ink, radius.dp.toPx(), from + Offset((side / 2).dp.toPx(), (side / 2).dp.toPx()), blendMode = BlendMode.DstOut)
    }
}

/// A person's picture or initials, or an agent, `size` across.
@Composable
internal fun FaceDisc(face: ChatFace, size: Float, look: ChatLook) {
    if (face.isAgent) {
        Box(Modifier.size(size.dp).drawBehind {
            val s = this.size.width / 20
            drawGrid(look.hexagon, face.color, Offset.Zero, s)
            for (e in face.eyes) drawRoundRect(face.eyeColor, Offset(e[0] * s, e[1] * s), Size(e[2] * s, e[3] * s), CornerRadius(e[4] * s))
        })
        return
    }
    val shown by produceState(pictures[face.picture], face.picture) {
        value = pictures[face.picture]
        if (value == null && face.picture.isNotEmpty()) value = withContext(Dispatchers.IO) { smallPicture(face.picture) }
    }
    val image = shown
    if (image != null) Image(image, null, Modifier.size(size.dp).clip(CircleShape), contentScale = ContentScale.Crop)
    else Box(Modifier.size(size.dp).background(face.color, CircleShape), contentAlignment = Alignment.Center) {
        BasicText(face.initials, maxLines = 1, softWrap = false, style = TextStyle(color = Color.White, fontSize = fixed(size * 0.38f), fontWeight = FontWeight.SemiBold))
    }
}

// MARK: Over the list

/// The open chats, over the whole app. (Main.kt: beside what Skip draws, so a tap beside a chat is seen here, and the list under it still scrolls.)
@Composable
fun BoxScope.WxChatLayers() {
    for (host in ChatStage.shown.toList()) key(host.list) { ChatLayer(host) }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun BoxScope.ChatLayer(host: ChatHost) {
    val card = host.card ?: return
    val look = host.look ?: return
    val density = LocalDensity.current
    val focus = LocalFocusManager.current
    val still = stands()
    val keys = WindowInsets.ime
    val keysThen = WindowInsets.imeAnimationTarget
    val bars = WindowInsets.navigationBars
    val window = androidx.compose.ui.platform.LocalWindowInfo.current.containerSize
    val keyboard by remember(density) { derivedStateOf { keys.getBottom(density) > bars.getBottom(density) } }
    val small = card.open && !card.wide && card.adding && !host.writing && keyboard
    val said = saidWidth(host, card, look)
    val ours = remember { Keyboard() }

    /// Its room, as ChatHost.frame has it. Read where it's laid out and drawn: the keyboard moves it without drawing it again.
    val room = remember(host, density, window, said) {
        {
            val d = density.density
            val pane = host.pane ?: Rect(0f, 0f, window.width.toFloat(), window.height.toFloat())
            val button = host.button ?: Rect(pane.right - 60 * d, pane.top + 40 * d, pane.right - 60 * d, pane.top + 76 * d)
            // (The bar at the bottom is over the phone's own, which a gesture's line makes as tall as the room under an iPhone's.)
            val under = max(0f, bars.getBottom(density) / d - 26)
            val up = ours.read(host.writing, keys.getBottom(density) / d, keysThen.getBottom(density) / d)
            val (now, full) = if (up) Pair(max(0f, ours.now - under), max(0f, ours.full - under)) else Pair(0f, 0f)
            // (A wide list's is under the button. A phone's is under the list's name, and under the bar once the name is in that.)
            val top = if (host.card?.wide == true) button.bottom / d + 16 else pane.top / d
            "${pane.width / d} ${window.height / d - under} $top ${(button.left - pane.left) / d} ${button.top / d} ${button.width / d} $now $full $said"
        }
    }
    val frame = remember(room) { { host.frame(room()) } }

    LaunchedEffect(host) { host.run() }
    LaunchedEffect(card.wide, card.bare, card.height) {
        host.ask("wide ${if (card.wide) 1 else 0} ${if (card.bare) 1 else 0} ${card.height}".trim())
        host.wake++
    }
    // Open as it comes on screen: it's just there.
    val fresh = remember { booleanArrayOf(true) }
    LaunchedEffect(card.open, card.says, small, card.tall, said, still) {
        host.go(card.open, card.says && (!card.wide || said > 0), small, card.tall, still || fresh[0] && card.open)
        if (!card.open && !host.active) host.prepared = false
        fresh[0] = false
    }
    if (card.open && card.front) PredictiveBackHandler { events ->
        host.ask("hold 1 ${frame().fullHeight}")
        try {
            events.collect { host.ask("back ${it.progress}"); host.moved() }
            host.ask("let 0 0 ${room()}")
            host.close(focus, still)
        } catch (e: CancellationException) {
            host.ask("let 0 0 ${room()}")
            host.wake++
            throw e
        }
    }
    if (!host.active && !card.open && !host.prepared) return

    val left = { (host.pane?.left ?: 0f) }
    if (card.open) Box(Modifier.fillMaxSize().then(Beside(card.wide, { at ->
        val f = frame()
        val d = density.density
        if (card.wide) {
            val x = (at.x - left()) / d
            x < 0 || x > (host.pane?.width ?: 0f) / d || at.y / d < f.y || at.y / d > f.y + f.height + 16 || x < f.x || x > f.x + f.width
        } else at.y > (host.button?.bottom ?: 0f) + 8 * d && at.y < (host.bar ?: Float.MAX_VALUE)
    }) {
        // Writing, a tap beside it only puts the keyboard away.
        if (!card.wide && keyboard) focus.clearFocus() else host.close(focus, still)
    }))
    Card(host, card, look, small, frame, room, left, still)
    if (card.open) Handle(host, card, look, frame, room, left, still)
}

/// The keyboard of the chat's own box: where it is, and where it is once it's up. It stays the chat's until it's gone.
private class Keyboard {
    var now = 0f
    var full = 0f
    private var ours = false
    fun read(writing: Boolean, now: Float, then: Float): Boolean {
        if (writing && (now > 0 || then > 0)) ours = true else if (now <= 0) ours = false
        this.now = now
        if (then > 0) full = then
        if (now > full) full = now
        return ours
    }
}

/// How wide a new message is beside a wide list's name; 0: no room for its words.
@Composable
private fun saidWidth(host: ChatHost, card: ChatCard, look: ChatLook): Float {
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val title = MaterialTheme.typography.titleLarge
    if (!card.wide || card.said.isEmpty()) return 0f
    val room = ((host.button?.right ?: 0f) - (host.pane?.left ?: 0f)) / density.density
    val count = TextStyle(fontSize = fixed(look["countText"]), fontWeight = FontWeight.Bold)
    val words = TextStyle(fontSize = fixed(look["bubbleText"]))
    return remember(card.said, card.saidCount, card.title, room, density) {
        fun wide(text: String, style: TextStyle) = if (text.isEmpty()) 0f else measurer.measure(text, style, maxLines = 1).size.width / density.density
        // (72: where the name starts, after Back.)
        host.ask("said ${wide(card.said, words) + 2} ${wide(card.saidCount, count)} ${room - 72 - wide(card.title, title) - 16}").toFloatOrNull() ?: 0f
    }
}

private class FrameShape(val f: ChatFrame) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density): Outline {
        val top = CornerRadius(f.top * density.density)
        val bottom = CornerRadius(f.bottom * density.density)
        return Outline.Rounded(RoundRect(0f, 0f, size.width, size.height, top, top, bottom, bottom))
    }
}

/// WxCore's FloatingShadow: a wide soft one under the card, and a close one.
private fun DrawScope.shadow(look: ChatLook, f: ChatFrame, ground: Color) {
    if (f.lift <= 0) return
    fun one(y: Float, blur: Float, spread: Float, alpha: Float) = drawIntoCanvas { canvas ->
        // (Its radius, from a blur as the design tools write it.)
        val radius = ((blur / 2 - 0.5f) / 0.577f).dp.toPx()
        val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            color = ground.toArgb()
            setShadowLayer(radius, 0f, y.dp.toPx(), look.shadow.copy(alpha = alpha * f.lift).toArgb())
        }
        val inset = -spread.dp.toPx()
        val corner = (f.bottom.dp.toPx() - inset).coerceAtLeast(0f)
        if (size.width > 2 * inset && size.height > 2 * inset) canvas.nativeCanvas.drawRoundRect(inset, inset, size.width - inset, size.height - inset, corner, corner, paint)
    }
    one(look["wideY"], look["wideBlur"], look["wideSpread"], look["wideAlpha"])
    one(look["closeY"], look["closeBlur"], 0f, look["closeAlpha"])
}

/// The button, the new message or the chat, or anything between them: one shape, with the same faces in it all along.
@Composable
private fun Card(host: ChatHost, card: ChatCard, look: ChatLook, small: Boolean, frame: () -> ChatFrame, room: () -> String, left: () -> Float, still: Boolean) {
    val focus = LocalFocusManager.current
    val alone = card.faces.isEmpty()
    val makes by remember(host, frame) { derivedStateOf { host.prepared || host.card?.open == true || frame().open > 0 } }
    Box(
        Modifier.fillMaxSize().layout { inside, room ->
            val f = frame()
            val p = inside.measure(Constraints.fixed((f.width.dp).roundToPx().coerceAtLeast(1), (f.height.dp).roundToPx().coerceAtLeast(1)))
            // (Made ahead, it's nowhere yet: the button under it still hears of touches.)
            layout(room.maxWidth, room.maxHeight) { if (host.active || host.card?.open == true) p.place((left() + f.x.dp.toPx()).roundToInt(), f.y.dp.roundToPx()) }
        }
            // (With nobody else on the list there's no button to come from: it fades in.)
            .graphicsLayer { alpha = if (!host.active && host.card?.open != true) 0f else if (alone) (frame().open * 4).coerceIn(0f, 1f) else 1f }
            .drawBehind { val f = frame(); shadow(look, f, lerp(look.row, look.ground, f.lift.coerceIn(0f, 1f))) }
            .graphicsLayer { shape = FrameShape(frame()); clip = true }
            .drawBehind { drawRect(lerp(look.row, look.ground, frame().lift.coerceIn(0f, 1f))) }
            // Nothing under it hears of touches on it.
            .pointerInput(Unit) { awaitEachGesture { awaitFirstDown(requireUnconsumed = false) } }
            // TalkBack reads it in one go: its buttons, the messages, the box. (The button it grew from says who the faces are.)
            .semantics { isTraversalGroup = true }
            .testTag("chat-card")
    ) {
        if (makes && host.messages.isNotEmpty()) Box(
            Modifier.layout { inside, room ->
                val f = frame()
                val p = inside.measure(Constraints.fixed(f.fullWidth.dp.roundToPx().coerceAtLeast(1), f.fullHeight.dp.roundToPx().coerceAtLeast(1)))
                layout(room.maxWidth, room.maxHeight) { p.place(room.maxWidth - p.width, 0) }
            }.graphicsLayer { val f = frame(); alpha = f.chat; translationY = f.chatY * density }
        ) {
            // (As wide as it is open, however small the shape is now.)
            val width by remember(frame) { derivedStateOf { frame().fullWidth } }
            androidx.compose.runtime.CompositionLocalProvider(LocalChatWidth provides width) { ListChat(host, card, look, card.open && !small, still) }
        }
        if (card.said.isNotEmpty()) Said(card, look, frame)
        Box(Modifier.clearAndSetSemantics {}) { Faces(card.faces, card.more, look) { frame().faces } }
        if (!alone) Box(Modifier.graphicsLayer { alpha = frame().icon }) {
            End(card, look, TextStyle(fontSize = fixed(look["countText"]), fontWeight = FontWeight.Bold), Modifier)
        }
        if (small || card.adding) Newest(card, look, frame)
        if (card.open && !small) Header(host, look, frame, room, still)
        if (!card.open || small) {
            val whole = Modifier.fillMaxSize().testTag(if (card.open) "chat-small" else "chat-glance").clearAndSetSemantics {
                contentDescription = if (card.open) "Open the chat" else card.saidLabel
                role = Role.Button
                onClick { if (small) focus.clearFocus() else host.open(focus, still); true }
            }
            // Small while a to-do is added, a tap makes it whole. A new message opens the chat, and pushed up it folds away.
            if (small) Box(whole.pointerInput(Unit) { detectTapGestures { focus.clearFocus() } })
            else if (card.says) Box(whole.chatDrag(host, { "hold 0" }, room, way = 0, pressed = { host.prepared = true }, tapped = { host.open(focus, still) }) { host.let(it, focus, still) })
        }
    }
}

/// A new message: its words, who wrote it (not in a wide list's bar), and how many there are.
@Composable
private fun Said(card: ChatCard, look: ChatLook, frame: () -> ChatFrame) {
    val scale = LocalDensity.current.fontScale
    val space = if (card.wide) 8f else 10f
    // (One height whatever the text's size, so the words grow only as far as they fit.)
    fun size(text: Float, most: Float) = minOf(most, text * scale)
    Row(
        Modifier.fillMaxWidth().height(look["preview"].dp).graphicsLayer { alpha = frame().words }
            .padding(start = (look["previewInset"] + look["previewFace"] + space).dp,
                     end = (if (card.wide && card.saidCount.isEmpty()) look["afterWords"] else (look["preview"] - look["previewCount"]) / 2).dp),
        horizontalArrangement = Arrangement.spacedBy(space.dp), verticalAlignment = Alignment.CenterVertically
    ) {
        Column(Modifier.weight(1f)) {
            BasicText(card.said, style = TextStyle(color = if (card.dim) look.secondary else look.text, fontSize = fixed(size(look["bubbleText"], 18f))), maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (!card.wide) BasicText(card.saidBy, style = TextStyle(color = look.secondary, fontSize = fixed(size(look["bubbleMeta"], 15f))), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (card.saidCount.isNotEmpty()) Count(
            card.saidCount, look, look["previewCount"], if (card.wide) look["countPad"] else 12f,
            TextStyle(fontSize = fixed(if (card.wide) look["countText"] else look["bubbleText"]), fontWeight = FontWeight.Bold), Modifier
        )
    }
}

/// While a to-do is being added: who wrote last, and what.
@Composable
private fun Newest(card: ChatCard, look: ChatLook, frame: () -> ChatFrame) {
    val words = remember(card.newestBy, card.newest) {
        AnnotatedString.Builder().apply { pushStyle(SpanStyle(fontWeight = FontWeight.SemiBold)); append(card.newestBy); pop(); append(" " + card.newest) }.toAnnotatedString()
    }
    BasicText(words, Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 47.dp).graphicsLayer { alpha = frame().small }.clearAndSetSemantics {},
              style = TextStyle(color = look.text, fontSize = fixed(minOf(17f, 15f * LocalDensity.current.fontScale)), lineHeight = fixed(20f)), maxLines = 2, overflow = TextOverflow.Ellipsis)
}

/// The header: pushed up, it closes the chat. ⋯ is the list's sharing.
@Composable
private fun Header(host: ChatHost, look: ChatLook, frame: () -> ChatFrame, room: () -> String, still: Boolean) {
    val focus = LocalFocusManager.current
    Box(Modifier.fillMaxWidth().height(look["header"].dp).semantics { isTraversalGroup = true; traversalIndex = -1f }.chatDrag(host, { "hold 1 ${frame().fullHeight}" }, room, way = 0) { host.let(it, focus, still) }) {
        val gap = look["controlGap"]
        Row(Modifier.align(Alignment.TopEnd).padding(top = gap.dp, end = gap.dp).graphicsLayer { alpha = frame().controls }, horizontalArrangement = Arrangement.spacedBy(gap.dp)) {
            Round("ellipsis", "Share", "chat-share", look) { host.ask("share") }
            Round("xmark", "Close the chat", "chat-done", look) { host.close(focus, still) }
        }
    }
}

@Composable
private fun Round(icon: String, label: String, tag: String, look: ChatLook, act: () -> Unit) {
    Box(Modifier.size(look["control"].dp).background(look.over, CircleShape).press(label, tag, act), contentAlignment = Alignment.Center) { RowIcon(icon, look.overInk, 20f) }
}

/// Under the box: pulled down the card is tall, pushed up it's as before, and then it closes. Over a wide list it's as tall as you drag it, and
/// tapped twice as tall as its messages again. It can be held a little below the card too.
@Composable
private fun Handle(host: ChatHost, card: ChatCard, look: ChatLook, frame: () -> ChatFrame, room: () -> String, left: () -> Float, still: Boolean) {
    val focus = LocalFocusManager.current
    val shows by remember(frame) { derivedStateOf { frame().handle >= 0 } }
    if (!shows) return
    val inside = look["inside"]
    Box(
        Modifier.fillMaxSize().layout { strip, room ->
            val f = frame()
            val p = strip.measure(Constraints.fixed(f.fullWidth.dp.roundToPx(), (inside + 16).dp.roundToPx()))
            layout(room.maxWidth, room.maxHeight) { p.place((left() + f.x.dp.toPx()).roundToInt(), (f.handle - inside / 2).dp.roundToPx()) }
        }
            .graphicsLayer { alpha = frame().controls }
            .chatDrag(host, { "hold 2 ${room()}" }, room, way = 0, tapped = null, tappedTwice = if (card.wide) ({ host.ask("height ") }) else null) { host.let(it, focus, still) }
            .clearAndSetSemantics {
                contentDescription = "Chat height"
                stateDescription = if (card.wide) "${frame().height.roundToInt()} points" else if (card.tall) "Tall" else "Normal"
                if (card.wide) customActions = listOf(CustomAccessibilityAction("Taller") { host.ask("height ${frame().height + 80}"); true }, CustomAccessibilityAction("Shorter") { host.ask("height ${max(240f, frame().height - 80)}"); true })
                else onClick(if (card.tall) "Normal" else "Tall") { host.ask("tall ${if (card.tall) 0 else 1}"); true }
            }
            .testTag("chat-height"),
        contentAlignment = Alignment.TopCenter
    ) { Box(Modifier.height(inside.dp), contentAlignment = Alignment.Center) { Box(Modifier.size(36.dp, 4.dp).background(look.tertiary.copy(alpha = look.tertiary.alpha * 0.6f), CircleShape)) } }
}

// MARK: Touches

/// A finger that takes hold of the chat and moves it up or down. `hold`: what it takes hold of (ListChatSpec.move). `way`: 1 only down, 0 both. Caught on its
/// way, it stops at once. `done`: what letting go asks for. Measured on the screen: what's under the finger moves with it.
private fun Modifier.chatDrag(host: ChatHost, hold: () -> String, room: () -> String = { host.room() }, way: Int, pressed: () -> Unit = {}, tapped: (() -> Unit)? = null,
                              tappedTwice: (() -> Unit)? = null, done: (String) -> Unit): Modifier = composed {
    val now = rememberUpdatedState(DragActs(hold, room, pressed, tapped, tappedTwice, done))
    val where = remember { mutableStateOf<LayoutCoordinates?>(null) }
    val before = remember { longArrayOf(0) }
    onGloballyPositioned { where.value = it }.pointerInput(host, way) {
        fun y(at: Offset) = where.value?.takeIf { it.isAttached }?.localToWindow(at)?.y ?: at.y
        awaitEachGesture {
            val down = awaitFirstDown()
            val acts = now.value
            acts.pressed()
            val speed = VelocityTracker()
            var from = y(down.position)
            val start = from
            var held = false
            fun take() { acts.hold().let(host.ask); held = true }
            if (host.moving && host.card?.open == true) take()
            speed.addPosition(down.uptimeMillis, Offset(0f, from))
            while (true) {
                val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id }
                if (change == null || change.isConsumed) {
                    if (held) now.value.done(host.ask("let 0 0 ${acts.room()}"))
                    break
                }
                val at = y(change.position)
                if (!change.pressed) {
                    change.consume()
                    val still = abs(at - start) < viewConfiguration.touchSlop
                    if (held) {
                        speed.addPosition(change.uptimeMillis, Offset(0f, at))
                        val away = speed.calculateVelocity().y / density
                        now.value.done(host.ask("let ${(at - from) / density} $away ${acts.room()}"))
                    } else if (still) now.value.tapped?.invoke()
                    if (still && now.value.tappedTwice != null) {
                        if (change.uptimeMillis - before[0] < viewConfiguration.doubleTapTimeoutMillis) now.value.tappedTwice?.invoke()
                        before[0] = change.uptimeMillis
                    }
                    break
                }
                speed.addPosition(change.uptimeMillis, Offset(0f, at))
                if (!held) {
                    val moved = at - start
                    val across = abs(change.position.x - down.position.x)
                    if (across > viewConfiguration.touchSlop && across > abs(moved)) break
                    if (abs(moved) > viewConfiguration.touchSlop) {
                        if (way == 1 && moved < 0) break
                        from = at
                        take()
                    }
                }
                if (held) {
                    change.consume()
                    host.ask("drag ${(at - from) / density} ${acts.room()}")
                    host.moved()
                }
            }
        }
    }
}

private class DragActs(val hold: () -> String, val room: () -> String, val pressed: () -> Unit, val tapped: (() -> Unit)?, val tappedTwice: (() -> Unit)?, val done: (String) -> Unit)

/// Beside the open chat. A tap closes it: on a phone the rows under it don't hear of it, over a wide list it does what it does there too. A drag still
/// scrolls the list (this shares its touches with what's under it).
private data class Beside(val wide: Boolean, val covers: (Offset) -> Boolean, val tapped: () -> Unit) : ModifierNodeElement<BesideNode>() {
    override fun create() = BesideNode(wide, covers, tapped)
    override fun update(node: BesideNode) { node.wide = wide; node.covers = covers; node.tapped = tapped }
}

private class BesideNode(var wide: Boolean, var covers: (Offset) -> Boolean, var tapped: () -> Unit) : Modifier.Node(), PointerInputModifierNode {
    private var from: Offset? = null
    override fun sharePointerInputWithSiblings() = true
    override fun onCancelPointerInput() { from = null }

    override fun onPointerEvent(pointerEvent: PointerEvent, pass: PointerEventPass, bounds: IntSize) {
        if (pass != PointerEventPass.Initial) return
        val change = pointerEvent.changes.firstOrNull() ?: return
        if (change.pressed && !change.previousPressed) {
            from = change.position.takeIf(covers)
            if (from != null && !wide) change.consume()
            return
        }
        val began = from ?: return
        if ((change.position - began).getDistance() > 10 * requireDensity().density) from = null
        else if (!change.pressed) {
            from = null
            if (!wide) change.consume()
            tapped()
        }
    }
}
