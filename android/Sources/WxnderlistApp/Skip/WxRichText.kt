// Hand-written Kotlin, linked into the module by Skip. Its name must differ from every Swift file's.
package wxnderlist.app

import androidx.compose.foundation.text.BasicText
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow

/// Words with bold, italic, code and links in them (Skip's Text draws none of these from a string).
///
/// `spans`: parts split by \u001E, each its style letters (b, i, c), its address and its words, split by
/// \u001F. `look`: "comment", or "title" and "struck" for a row's one line. `palette`: the words, a link,
/// code's background (CSS). `open` gets a tapped link's address.
@Composable
fun WxRichText(spans: String, look: String, palette: String, open: (String) -> Unit, modifier: Modifier) {
    val colors = remember(palette) { palette.split("|").map(::cssColor) }
    val words = remember(spans, colors) {
        AnnotatedString.Builder().apply {
            for (part in spans.split('\u001E')) {
                val fields = part.split('\u001F', limit = 3)
                if (fields.size < 3) continue
                val start = length
                append(fields[2])
                val style = fields[0]
                addStyle(SpanStyle(
                    fontWeight = if ('b' in style) FontWeight.Bold else null, fontStyle = if ('i' in style) FontStyle.Italic else null,
                    fontFamily = if ('c' in style) FontFamily.Monospace else null, background = if ('c' in style) colors[2] else Color.Unspecified
                ), start, length)
                // A tag in a title is coloured only, as on the iPhone; an address is underlined too.
                if (fields[1].isNotEmpty()) addLink(tapped(fields[1], colors[1], underlined = look == "comment", open), start, length)
            }
        }.toAnnotatedString()
    }
    val type = MaterialTheme.typography
    if (look == "comment") {
        BasicText(words, modifier, style = type.bodyLarge.copy(color = colors[0]))
    } else {
        BasicText(words, modifier, maxLines = 1, overflow = TextOverflow.Ellipsis,
                  style = type.titleSmall.copy(color = colors[0], fontWeight = FontWeight.Medium,
                                               textDecoration = if (look == "struck") TextDecoration.LineThrough else null))
    }
}

internal fun tapped(address: String, color: Color, underlined: Boolean, open: (String) -> Unit) =
    LinkAnnotation.Clickable(address, TextLinkStyles(SpanStyle(color = color, textDecoration = if (underlined) TextDecoration.Underline else null))) { open(address) }
