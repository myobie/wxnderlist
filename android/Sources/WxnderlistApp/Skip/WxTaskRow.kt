// Hand-written Kotlin, linked into the module by Skip. Its name must differ from every Swift file's:
// Skip writes each Swift file as a .kt of the same name, and this one would replace it.
package wxnderlist.app

import android.content.Context
import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private const val PART = "\u001E"
private const val FIELD = "\u001F"

/// A to-do's row, drawn in one go. As SwiftUI views it was some thirty of them, each passing through
/// Skip's layers, and a screenful took most of the time it takes to open a list.
///
/// `spec` is what the row shows (`TaskRowSpec` in Rows.swift writes it): parts split by \u001E, their
/// fields by \u001F. The first part: checked, struck, starred (0 or 1), the title, the details after it,
/// the title's tags ("start-end-name", comma-separated).
/// Then the marks at its right, in order:
///   d  a date's words, its icons (comma-separated), its colour
///   c  an icon, a count, the icon's colour, the count's colour, bold (0 or 1), what it's called
///   a  an agent: its colour, its eyes' colour, the eyes ("x,y,width,height,radius;…" on a 20 grid), its name
///   p  people: for each, initials, colour, picture (a file) or "", ring colour or "", name
/// `palette`: the box ticked, the box, the X, the title, a struck title, details, the card, the ribbon,
/// its star, the plain star, a tag (CSS). `shapes`: the ribbon, the star, the agent's hexagon (SVG paths).
/// `act`: "box", "star", "open", or "tag:" and a tag's name.
@Composable
fun WxTaskRow(spec: String, palette: String, shapes: String, act: (String) -> Unit, modifier: Modifier) {
    val parts = remember(spec) { spec.split(PART).map { it.split(FIELD) } }
    val colors = remember(palette) { palette.split("|").map(::cssColor) }
    val paths = remember(shapes) { shapes.split("|").map(::svgPath) }
    val (checkedFlag, struckFlag, starredFlag, title, details) = parts[0]
    val checked = checkedFlag == "1"
    val struck = struckFlag == "1"
    val starred = starredFlag == "1"
    val titleStyle = rowText(MaterialTheme.typography.titleSmall)
    val smallStyle = rowText(MaterialTheme.typography.bodySmall)

    Box(modifier.fillMaxWidth().clip(CARD).background(colors[6])) {
        Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min).heightIn(min = 44.dp).padding(start = 8.dp, end = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.size(28.dp, 32.dp)
                    .tap { act("box") }
                    .semantics { contentDescription = if (checked) "Mark as Not Done" else "Complete" }
                    .drawBehind {
                        val side = 20.dp.toPx()
                        val at = Offset((size.width - side) / 2, (size.height - side) / 2)
                        drawRoundRect(if (checked) colors[0] else colors[1], at, Size(side, side), CornerRadius(side * 7 / 24))
                        if (checked) drawPath(xMark(at, side), colors[2])
                    }
            )
            Row(
                Modifier.weight(1f).fillMaxHeight().tap { act("open") }.padding(start = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically
            ) {
                Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    val tags = parts[0].getOrElse(5) { "" }
                    val words = remember(title, tags, colors) {
                        AnnotatedString.Builder(title).apply {
                            for (tag in tags.split(",")) {
                                val (from, to, name) = tag.split("-", limit = 3).takeIf { it.size == 3 } ?: continue
                                addLink(tapped("tag:$name", colors[10], underlined = false, act), from.toInt(), minOf(to.toInt(), title.length))
                            }
                        }.toAnnotatedString()
                    }
                    BasicText(
                        words, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        style = titleStyle.copy(color = if (struck) colors[4] else colors[3], fontWeight = FontWeight.Medium,
                                                textDecoration = if (struck) TextDecoration.LineThrough else null)
                    )
                    if (details.isNotEmpty()) BasicText(details, maxLines = 1, overflow = TextOverflow.Ellipsis, style = smallStyle.copy(color = colors[5]))
                }
                for (i in 1 until parts.size) Mark(parts[i], smallStyle, paths)
            }
            // Room for the star's column.
            Spacer(Modifier.width(32.dp))
        }
        Box(
            Modifier.align(Alignment.TopEnd).padding(end = 8.dp).size(24.dp, 44.dp)
                .tap { act("star") }
                .semantics { contentDescription = if (starred) "Unstar" else "Star" }
                .drawBehind {
                    if (starred) {
                        drawGrid(paths[0], colors[7], Offset.Zero, 1.dp.toPx())
                        // The star's box on the ribbon (WxCore RibbonPath.rowStarSide, rowStarOrigin).
                        val k = 11.9938f / 18.2f
                        drawGrid(paths[1], colors[8], Offset((11.998f - 12 * k).dp.toPx(), (14.1952f - 2.8f * k).dp.toPx()), k.dp.toPx())
                    } else {
                        val side = 19.dp.toPx()
                        drawGrid(paths[1], colors[9], Offset((size.width - side) / 2, (size.height - side) / 2), side / 24)
                    }
                }
        )
    }
}

private val CARD = RoundedCornerShape(12.dp)

/// Skip's text: the line's height is trimmed to its letters, so rows are as tall as its own.
private fun rowText(style: TextStyle) =
    style.copy(lineHeightStyle = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.Both))

/// A tap with no ripple, as the app's plain buttons.
@Composable
private fun Modifier.tap(action: () -> Unit): Modifier =
    clickable(interactionSource = remember { MutableInteractionSource() }, indication = null, role = Role.Button, onClick = action)

@Composable
private fun Mark(part: List<String>, style: TextStyle, paths: List<Path>) {
    when (part[0]) {
        "d" -> {
            val color = remember(part[3]) { cssColor(part[3]) }
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                if (part[1].isNotEmpty()) BasicText(part[1], maxLines = 1, softWrap = false, style = style.copy(color = color))
                if (part[2].isNotEmpty()) Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) { for (name in part[2].split(",")) RowIcon(name, color) }
            }
        }
        "c" -> {
            val label = part[6]
            Row(
                if (label.isEmpty()) Modifier else Modifier.clearAndSetSemantics { contentDescription = label },
                horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically
            ) {
                RowIcon(part[1], cssColor(part[3]))
                BasicText(part[2], maxLines = 1, softWrap = false,
                          style = style.copy(color = cssColor(part[4]), fontWeight = if (part[5] == "1") FontWeight.SemiBold else FontWeight.Normal))
            }
        }
        "a" -> {
            val eyes = remember(part[3]) { part[3].split(";").map { eye -> eye.split(",").map { it.toFloat() } } }
            val (body, eye) = cssColor(part[1]) to cssColor(part[2])
            Box(Modifier.size(20.dp).semantics { contentDescription = part[4] }.drawBehind {
                val s = size.width / 20
                drawGrid(paths[2], body, Offset.Zero, s)
                for (e in eyes) drawRoundRect(eye, Offset(e[0] * s, e[1] * s), Size(e[2] * s, e[3] * s), CornerRadius(e[4] * s))
            })
        }
        "p" -> Row(horizontalArrangement = Arrangement.spacedBy((-6).dp)) {
            for (i in 1 until part.size step 5) Person(part[i], part[i + 1], part[i + 2], part[i + 3], part[i + 4], style)
        }
    }
}

/// A person, 20 across: their picture, or white initials on their colour; a ring while they're here.
@Composable
private fun Person(initials: String, color: String, picture: String, ring: String, name: String, style: TextStyle) {
    val shown by produceState(pictures[picture], picture) {
        if (value == null && picture.isNotEmpty()) value = withContext(Dispatchers.IO) { smallPicture(picture) }
    }
    Box(
        Modifier.size(20.dp).clearAndSetSemantics { contentDescription = name }.drawBehind {
            if (ring.isNotEmpty()) drawCircle(cssColor(ring), style = Stroke(2.5.dp.toPx()))
        },
        contentAlignment = Alignment.Center
    ) {
        val image = shown
        if (image != null) Image(image, null, Modifier.size(20.dp).clip(CircleShape), contentScale = ContentScale.Crop)
        else Box(Modifier.size(20.dp).background(cssColor(color), CircleShape), contentAlignment = Alignment.Center) {
            BasicText(initials, maxLines = 1, softWrap = false, style = style.copy(color = Color.White, fontSize = 8.4.sp, lineHeight = 10.sp, fontWeight = FontWeight.SemiBold))
        }
    }
}

internal val pictures = java.util.concurrent.ConcurrentHashMap<String, ImageBitmap>()

internal fun smallPicture(path: String): ImageBitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(path, bounds)
    if (bounds.outWidth <= 0) return null
    var sample = 1
    while (minOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= 96) sample *= 2
    return BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })?.asImageBitmap()?.also { pictures[path] = it }
}

/// One of the app's own icons, `side` across, in `color`: its SVG from the asset catalog, read once.
@Composable
internal fun RowIcon(name: String, color: Color, side: Float = 16f) {
    val context = LocalContext.current
    val icon = remember(name) { icons.getOrPut(name) { readIcon(context, name) } }
    Box(Modifier.size(side.dp).drawBehind {
        val s = size.width / icon.side
        withTransform({ scale(s, s, Offset.Zero); translate(-icon.from.x, -icon.from.y) }) {
            for (line in icon.lines) {
                if (line.filled) drawPath(line.path, color)
                if (line.stroke > 0) drawPath(line.path, color, style = Stroke(line.stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }
        }
    })
}

private class IconLine(val path: Path, val stroke: Float, val filled: Boolean)
/// `from`: the drawing's top left corner.
private class Icon(val side: Float, val from: Offset, val lines: List<IconLine>)

private val icons = HashMap<String, Icon>()

private fun readIcon(context: Context, name: String): Icon = try {
    val file = "wxnderlist/app/Resources/Module.xcassets/Icons/$name.imageset/$name.svg"
    val svg = context.assets.open(file).bufferedReader().use { it.readText() }.substringBefore("<metadata")
    fun value(tag: String, key: String) = Regex("\\s$key=\"([^\"]*)\"").find(tag)?.groupValues?.get(1)
    val box = value(svg, "viewBox")?.split(" ")?.map { it.toFloatOrNull() ?: 0f }.orEmpty()
    fun number(tag: String, key: String) = value(tag, key)?.toFloatOrNull() ?: 0f
    Icon(
        box.getOrNull(2) ?: 16f, Offset(box.getOrElse(0) { 0f }, box.getOrElse(1) { 0f }),
        Regex("<(path|circle)\\s[^>]*>").findAll(svg).map { it.value }.mapNotNull { tag ->
            val path = if (tag.startsWith("<circle")) Path().apply { addOval(Rect(Offset(number(tag, "cx"), number(tag, "cy")), number(tag, "r"))) } else value(tag, "d")?.let(::svgPath)
            path?.let { IconLine(it, number(tag, "stroke-width"), (value(tag, "fill") ?: "none") != "none") }
        }.toList()
    )
} catch (e: java.io.IOException) {
    android.util.Log.e("wxnderlist", "no icon $name", e)
    Icon(16f, Offset.Zero, emptyList())
}

internal fun svgPath(d: String): Path = PathParser().parsePathString(d).toPath()

/// A path drawn on a grid, `scale` pixels a unit, its corner at `at`.
internal fun DrawScope.drawGrid(path: Path, color: Color, at: Offset, scale: Float) =
    withTransform({ translate(at.x, at.y); scale(scale, scale, Offset.Zero) }) { drawPath(path, color) }
