package wxnderlist.app

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import androidx.core.content.FileProvider
import org.json.JSONArray
import java.io.File
import java.io.FileOutputStream

/// An attached file in other apps (Share), and a PDF's pages as pictures for the app's own viewer
/// (FileViewer in Screens.swift). Shared copies sit in the cache's "shared" folder, which the
/// FileProvider in the manifest hands out, read-only, to the app picked.
class FileShare {
    companion object {
        /// Android's share sheet for a copy of the file under its own name.
        @JvmStatic fun share(path: String, type: String, name: String) {
            val context = TodayWidget.context ?: return
            val folder = File(context.cacheDir, "shared").apply { mkdirs() }
            folder.listFiles()?.forEach { it.deleteRecursively() }
            val copy = File(folder, name.replace("/", "-").ifBlank { "file" })
            File(path).copyTo(copy, overwrite = true)
            val uri = FileProvider.getUriForFile(context, context.packageName + ".files", copy)
            val send = Intent(Intent.ACTION_SEND).apply {
                this.type = type.ifBlank { "application/octet-stream" }
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(send, name)
            val activity = ReminderAlarms.activity?.get()
            if (activity != null) activity.startActivity(chooser)
            else context.startActivity(chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }

        /// A PDF's pages drawn at `width` pixels into PNGs beside it (made once); their paths, as a JSON array.
        @JvmStatic fun pdfPages(path: String, width: Int): String {
            val out = JSONArray()
            val folder = File(path + ".pages-" + width).apply { mkdirs() }
            runCatching {
                ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
                    PdfRenderer(fd).use { pdf ->
                        for (i in 0 until minOf(pdf.pageCount, 200)) {
                            val png = File(folder, "$i.png")
                            if (!png.exists()) {
                                pdf.openPage(i).use { page ->
                                    val height = (width.toLong() * page.height / maxOf(page.width, 1)).toInt()
                                    val bitmap = Bitmap.createBitmap(width, maxOf(height, 1), Bitmap.Config.ARGB_8888)
                                    bitmap.eraseColor(Color.WHITE)
                                    page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                                    FileOutputStream(png).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
                                    bitmap.recycle()
                                }
                            }
                            out.put(png.path)
                        }
                    }
                }
            }
            return out.toString()
        }
    }
}
