package wxnderlist.app

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.res.Configuration
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.InsetDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AlertDialog
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import kotlin.concurrent.thread
import org.json.JSONObject

/// Updates for the app from the website: Android itself only updates apps that came from a store.
/// When the app comes to the front, at most every six hours, it reads a small file that says which build
/// is the newest (BuildConfig.UPDATES, published by bin/android-release; empty in any other build, which
/// never looks), and offers it. Android takes an update only if it's signed with the installed app's key;
/// the hash catches a download that broke.
object Updates {
    private const val EVERY = 6 * 60 * 60 * 1000L
    private const val LATER = 24 * 60 * 60 * 1000L
    /// More than the app will ever be: a download that doesn't end stops here.
    private const val MOST = 500_000_000L

    private data class Newer(val build: Long, val url: String, val sha256: String, val size: Long)

    private val main = Handler(Looper.getMainLooper())
    @Volatile private var busy = false

    private fun kept(context: Context) = context.getSharedPreferences("updates", Context.MODE_PRIVATE)

    fun check(activity: Activity) {
        if (BuildConfig.UPDATES.isEmpty() || busy) return
        val kept = kept(activity)
        val now = System.currentTimeMillis()
        // `in`: a clock that was set back doesn't stop it.
        if (now - kept.getLong("asked", 0) in 0 until EVERY) return
        busy = true
        thread {
            val newer = try { newest() } catch (e: Exception) { logger.info("no answer about updates: ${e.javaClass.simpleName}"); null }
            main.post {
                busy = false
                if (newer == null) return@post
                kept.edit().putLong("asked", now).apply()
                if (newer.build <= BuildConfig.VERSION_CODE) return@post
                if (kept.getLong("later", 0) == newer.build && now - kept.getLong("laterAt", 0) in 0 until LATER) return@post
                if (!activity.isFinishing && !activity.isDestroyed) offer(activity, newer)
            }
        }
    }

    private fun newest(): Newer {
        // Each build asks with its own number: Cloudflare can remember "not found" for hours, and a build that's
        // tried before anything is published would make it so for everyone.
        val connection = open("${BuildConfig.UPDATES}?build=${BuildConfig.VERSION_CODE}")
        try {
            val json = JSONObject(connection.inputStream.bufferedReader().use { it.readText() })
            val url = URL(URL(BuildConfig.UPDATES), json.getString("url")).toString()
            return Newer(json.getLong("build"), url, json.getString("sha256"), json.getLong("size"))
        } finally { connection.disconnect() }
    }

    private fun open(address: String): HttpURLConnection {
        val connection = URL(address).openConnection() as HttpURLConnection
        connection.connectTimeout = 15_000
        connection.readTimeout = 30_000
        if (connection.responseCode != 200) throw Exception("HTTP ${connection.responseCode}")
        return connection
    }

    private fun offer(activity: Activity, newer: Newer) {
        AlertDialog.Builder(activity)
            .setTitle("There’s a new version of Wxnderlist")
            .setMessage("It’s ${newer.size / 1_000_000} MB. Wxnderlist closes to install it. Open it again after.")
            .setPositiveButton("Update") { _, _ -> download(activity, newer) }
            .setNegativeButton("Later") { _, _ ->
                kept(activity).edit().putLong("later", newer.build).putLong("laterAt", System.currentTimeMillis()).apply()
            }
            .setCancelable(false)
            .show().also { dress(it) }
    }

    /// Android's dialog, looking like the app's: round corners, and the account's theme (the colours the app
    /// sends the widget) with dark or light as it is now.
    private fun dress(dialog: AlertDialog) {
        val context = dialog.context
        val night = (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        val colors = context.getSharedPreferences("widget", Context.MODE_PRIVATE).getString("colors", null)
            ?.let { runCatching { JSONObject(it).getJSONObject(if (night) "dark" else "light") }.getOrNull() }
        fun color(role: String, classic: Long) = (colors?.takeIf { it.has(role) }?.optLong(role) ?: classic).toInt()
        val dp = context.resources.displayMetrics.density
        val back = GradientDrawable()
        back.cornerRadius = 28 * dp
        back.setColor(color("raised", if (night) 0xFF2A2A29 else 0xFFFFFFFF))
        dialog.window?.setBackgroundDrawable(InsetDrawable(back, (24 * dp).toInt()))
        dialog.findViewById<TextView>(androidx.appcompat.R.id.alertTitle)?.setTextColor(color("text", if (night) 0xFFECECEC else 0xFF1F1F1F))
        dialog.findViewById<TextView>(android.R.id.message)?.setTextColor(color("secondary", if (night) 0xFF9A9A9A else 0xFF7A7A7A))
        for (which in listOf(AlertDialog.BUTTON_POSITIVE, AlertDialog.BUTTON_NEGATIVE)) {
            val button = dialog.getButton(which) ?: continue
            button.isAllCaps = false
            button.textSize = 16f
            button.setTextColor(if (which == AlertDialog.BUTTON_POSITIVE) color("accent", 0xFFDB2D20) else color("secondary", if (night) 0xFF9A9A9A else 0xFF7A7A7A))
        }
    }

    private fun download(activity: Activity, newer: Newer) {
        busy = true
        val app = activity.applicationContext
        val progress = AlertDialog.Builder(activity).setTitle("Updating Wxnderlist").setMessage("Downloading…").setCancelable(false).show().also { dress(it) }
        thread {
            val file = File(app.cacheDir, "update.apk")
            try {
                val hash = MessageDigest.getInstance("SHA-256")
                var got = 0L
                var shown = -1
                val connection = open(newer.url)
                try {
                    connection.inputStream.use { from ->
                        file.outputStream().use { to ->
                            val part = ByteArray(64 * 1024)
                            while (true) {
                                val n = from.read(part)
                                if (n < 0) break
                                got += n
                                if (got > MOST) throw Exception("too big")
                                to.write(part, 0, n)
                                hash.update(part, 0, n)
                                val percent = (got * 100 / newer.size.coerceAtLeast(1)).toInt().coerceAtMost(100)
                                if (percent != shown) {
                                    shown = percent
                                    main.post { if (progress.isShowing) progress.setMessage("Downloading… $percent%") }
                                }
                            }
                        }
                    }
                } finally { connection.disconnect() }
                if (hash.digest().joinToString("") { "%02x".format(it) } != newer.sha256.lowercase()) throw Exception("the download is damaged")
                main.post { if (progress.isShowing) progress.setMessage("Installing…") }
                install(app, file)
            } catch (e: Exception) {
                logger.error("couldn't update: $e")
                failed(app)
            } finally {
                file.delete()
                busy = false
                main.post { if (!activity.isDestroyed) progress.dismiss() }
            }
        }
    }

    private fun install(app: Context, file: File) {
        val installer = app.packageManager.packageInstaller
        val how = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        how.setAppPackageName(app.packageName)
        // Android may still ask: it does the first time, and before Android 12.
        if (Build.VERSION.SDK_INT >= 31) how.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        val id = installer.createSession(how)
        installer.openSession(id).use { session ->
            session.openWrite("wxnderlist", 0, file.length()).use { to ->
                file.inputStream().use { it.copyTo(to) }
                session.fsync(to)
            }
            // Mutable: Android puts its answer in it.
            val told = PendingIntent.getBroadcast(app, id, Intent(app, UpdateReceiver::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0))
            session.commit(told.intentSender)
        }
    }

    fun failed(app: Context) {
        // It offers it again the next time the app is opened, not in six hours.
        kept(app).edit().putLong("asked", 0).apply()
        main.post { Toast.makeText(app, "Wxnderlist couldn’t update. It’ll offer again later.", Toast.LENGTH_LONG).show() }
    }
}

/// How the install went: Android wants to ask first, or it couldn't. (When it works, this process is gone.)
class UpdateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val ask = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT) ?: return
                context.startActivity(ask.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
            PackageInstaller.STATUS_SUCCESS, PackageInstaller.STATUS_FAILURE_ABORTED -> {}
            else -> {
                logger.error("the update wasn't installed: $status ${intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)}")
                Updates.failed(context.applicationContext)
            }
        }
    }
}
