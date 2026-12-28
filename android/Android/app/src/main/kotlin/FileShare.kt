package wxnderlist.app

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.widget.Toast
import androidx.core.content.FileProvider
import org.json.JSONArray
import java.io.File
import java.io.FileOutputStream
import kotlin.concurrent.thread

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

        /// Copies files to the phone's Downloads folder, and says so. `files` is a JSON array of
        /// {path, type, name}; `wanted` is how many there should be (some may not have downloaded).
        /// Android gives a name that's taken a number. Before Android 10 that folder needs a
        /// permission, so there it's the share sheet.
        @JvmStatic fun save(files: String, wanted: Int) {
            val context = TodayWidget.context ?: return
            val all = JSONArray(files).let { list -> (0 until list.length()).map { list.getJSONObject(it) } }
            if (Build.VERSION.SDK_INT < 29) {
                if (all.isEmpty()) say(context, "Couldn’t download") else shareAll(context, all.map { Triple(it.getString("path"), it.getString("type"), it.getString("name")) })
                return
            }
            thread {
                val saved = all.count { runCatching { toDownloads(context, it.getString("path"), it.getString("type"), it.getString("name")) }
                    .onFailure { e -> logger.error("couldn't save a file: ${e.javaClass.simpleName}") }.isSuccess }
                say(context, when {
                    saved == 0 -> "Couldn’t download"
                    saved < wanted -> "Saved $saved of $wanted files to Downloads"
                    saved == 1 -> "Saved to Downloads"
                    else -> "Saved $saved files to Downloads"
                })
            }
        }

        private fun say(context: Context, words: String) =
            Handler(Looper.getMainLooper()).post { Toast.makeText(context, words, Toast.LENGTH_LONG).show() }

        @androidx.annotation.RequiresApi(29)
        private fun toDownloads(context: Context, path: String, type: String, name: String) {
            val about = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, name)
                put(MediaStore.Downloads.MIME_TYPE, type.ifBlank { "application/octet-stream" })
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val place = context.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, about) ?: error("no place for it")
            try {
                context.contentResolver.openOutputStream(place)!!.use { to -> File(path).inputStream().use { it.copyTo(to) } }
                context.contentResolver.update(place, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
            } catch (e: Exception) {
                context.contentResolver.delete(place, null, null)
                throw e
            }
        }

        private fun shareAll(context: Context, files: List<Triple<String, String, String>>) {
            val folder = File(context.cacheDir, "shared").apply { mkdirs() }
            folder.listFiles()?.forEach { it.deleteRecursively() }
            val uris = ArrayList<Uri>()
            files.forEachIndexed { i, (path, _, name) ->
                // A folder each: two files can have the same name.
                val copy = File(File(folder, "$i").apply { mkdirs() }, name)
                File(path).copyTo(copy, overwrite = true)
                uris.add(FileProvider.getUriForFile(context, context.packageName + ".files", copy))
            }
            val send = Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                type = "*/*"
                putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startActivity(Intent.createChooser(send, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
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
