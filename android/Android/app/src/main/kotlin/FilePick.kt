package wxnderlist.app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.FileProvider
import com.google.mlkit.vision.documentscanner.GmsDocumentScannerOptions
import com.google.mlkit.vision.documentscanner.GmsDocumentScanning
import com.google.mlkit.vision.documentscanner.GmsDocumentScanningResult
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import kotlin.concurrent.thread

/// Files for a to-do or a list: Android's photo picker (several at once), the camera app, Google's document
/// scanner (on the phone; from Play services, so a phone without them says it can't), and the file picker.
/// Each is copied into the cache under its own name, then handed to Swift (`FilePick.swift`) with where it goes.
class FilePick {
    companion object {
        private var photos: ActivityResultLauncher<PickVisualMediaRequest>? = null
        private var camera: ActivityResultLauncher<Uri>? = null
        private var files: ActivityResultLauncher<Array<String>>? = null
        private var scan: ActivityResultLauncher<IntentSenderRequest>? = null

        /// Where what's picked goes, and the camera's photo: kept if Android closes the app while another is in front.
        private var target = ""
        private var photo: String? = null

        fun register(activity: AppCompatActivity, saved: Bundle?) {
            saved?.getString("wx.pick.target")?.let { target = it }
            saved?.getString("wx.pick.photo")?.let { photo = it }
            photos = activity.registerForActivityResult(ActivityResultContracts.PickMultipleVisualMedia()) { take(activity, it, target, null) }
            files = activity.registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { take(activity, it, target, null) }
            camera = activity.registerForActivityResult(ActivityResultContracts.TakePicture()) { taken ->
                val file = photo?.let(::File)
                photo = null
                if (taken && file != null) take(activity, listOf(Uri.fromFile(file)), target, named("Photo", "jpg"))
            }
            scan = activity.registerForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
                if (result.resultCode == Activity.RESULT_OK) {
                    GmsDocumentScanningResult.fromActivityResultIntent(result.data)?.pdf?.uri?.let { take(activity, listOf(it), target, named("Scan", "pdf")) }
                }
            }
        }

        fun save(state: Bundle) {
            state.putString("wx.pick.target", target)
            photo?.let { state.putString("wx.pick.photo", it) }
        }

        @JvmStatic fun open(source: String, target: String) {
            val activity = ReminderAlarms.activity?.get() ?: return
            this.target = target
            try {
                when (source) {
                    "photos" -> photos?.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                    "files" -> files?.launch(arrayOf("*/*"))
                    "camera" -> {
                        val file = File(File(activity.cacheDir, "camera").apply { mkdirs() }, "${UUID.randomUUID()}.jpg")
                        photo = file.path
                        camera?.launch(FileProvider.getUriForFile(activity, activity.packageName + ".files", file))
                    }
                    "scan" -> {
                        val options = GmsDocumentScannerOptions.Builder().setGalleryImportAllowed(true)
                            .setResultFormats(GmsDocumentScannerOptions.RESULT_FORMAT_PDF)
                            .setScannerMode(GmsDocumentScannerOptions.SCANNER_MODE_FULL).build()
                        GmsDocumentScanning.getClient(options).getStartScanIntent(activity)
                            .addOnSuccessListener { scan?.launch(IntentSenderRequest.Builder(it).build()) }
                            .addOnFailureListener {
                                logger.error("couldn't open the scanner: ${it.javaClass.simpleName}")
                                problem("This phone can’t scan documents")
                            }
                    }
                }
            } catch (e: android.content.ActivityNotFoundException) {
                problem("No app on this phone can do that")
            }
        }

        /// The files another app shared.
        fun shared(intent: Intent): List<Uri> = if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java).takeIf { intent.action == Intent.ACTION_SEND_MULTIPLE }
                ?: listOfNotNull(intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java))
        } else {
            @Suppress("DEPRECATION")
            if (intent.action == Intent.ACTION_SEND_MULTIPLE) intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM) ?: listOf()
            else listOfNotNull(intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
        }

        /// Copies them, off the main thread, and hands them over. `name`: what a photo taken here is called.
        fun take(context: Context, uris: List<Uri>, target: String, name: String?) {
            if (uris.isEmpty()) return
            thread {
                val out = JSONArray()
                for (uri in uris) {
                    runCatching { copy(context, uri, name) }.onSuccess { out.put(it) }
                        .onFailure { logger.error("couldn't read a file: ${it.javaClass.simpleName}") }
                }
                if (out.length() < uris.size) problem(if (uris.size == 1) "Couldn’t read that file" else "Couldn’t read ${uris.size - out.length()} of the files")
                if (out.length() > 0) WxnderlistAppAppDelegate.shared.picked(out.toString(), target)
            }
        }

        private fun copy(context: Context, uri: Uri, given: String?): JSONObject {
            // Our own files are never another app's to share: "file:" is only the camera's photo and the scanner's PDF.
            // (An authority can start with a user: "0@…".)
            val ours = uri.scheme == "file"
            if (given == null && (ours || uri.authority?.substringAfterLast("@") == context.packageName + ".files")) error("not a shared file")
            val type = (if (ours) null else context.contentResolver.getType(uri))
                ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension((given ?: uri.lastPathSegment ?: "").substringAfterLast('.', "").lowercase())
                ?: "application/octet-stream"
            var name = given ?: context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0) else null
            } ?: uri.lastPathSegment ?: "File"
            name = name.replace("/", "-").trim().trimStart('.').ifEmpty { "File" }.takeLast(200)
            // The photo picker calls a photo by its number: say what it is and when it was added, as the camera's.
            if (type.startsWith("image/") && name.substringBeforeLast('.').all { it.isDigit() }) {
                name = named("Photo", MimeTypeMap.getSingleton().getExtensionFromMimeType(type) ?: "jpg")
            }
            val file = File(File(context.cacheDir, "picked/${UUID.randomUUID()}").apply { mkdirs() }, name)
            context.contentResolver.openInputStream(uri)!!.use { from -> file.outputStream().use { from.copyTo(it) } }
            if (ours) uri.path?.let { File(it).delete() }
            return JSONObject().put("path", file.path).put("name", name).put("type", type)
        }

        /// "Photo Dec 4 at 5.30 PM.jpg", as on the iPhone.
        private fun named(what: String, ext: String): String =
            "$what ${SimpleDateFormat("MMM d 'at' h.mm a", Locale.US).format(Date())}.$ext"

        private fun problem(words: String) = WxnderlistAppAppDelegate.shared.pickProblem(words)
    }
}
