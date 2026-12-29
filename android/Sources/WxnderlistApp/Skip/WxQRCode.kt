// A QR code, drawn from ZXing's modules.

package wxnderlist.app

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import com.google.zxing.qrcode.encoder.Encoder

@Composable
fun WxQRCode(text: String, modifier: Modifier) {
    val code = remember(text) { Encoder.encode(text, ErrorCorrectionLevel.M).matrix }
    Canvas(modifier.fillMaxSize()) {
        // Whole pixels, so no light lines show between the squares.
        val side = kotlin.math.floor(minOf(size.width, size.height) / code.width)
        val inset = (minOf(size.width, size.height) - side * code.width) / 2
        for (y in 0 until code.height) for (x in 0 until code.width) {
            if (code.get(x, y).toInt() == 1) drawRect(Color.Black, Offset(inset + x * side, inset + y * side), Size(side, side))
        }
    }
}
