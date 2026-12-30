package wxnderlist.app

import android.Manifest
import android.app.Activity
import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.NotificationCompat
import org.json.JSONArray
import org.json.JSONObject
import java.lang.ref.WeakReference

/// Reminders as notifications. The app's Swift (Reminders.swift) sends every future reminder
/// (`schedule`); each is an alarm, and when it goes off this shows the to-do's title and list, a
/// tap opening the to-do, its buttons putting it off (WxCore's Snooze). What's scheduled is kept, so a restart (or an update) sets the alarms
/// again. Exact alarms where Android allows them; otherwise Android picks a moment near it.
class ReminderAlarms : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            REMIND -> show(context, intent)
            SNOOZE -> {
                context.getSystemService(NotificationManager::class.java)?.cancel(intent.getIntExtra("notification", 0))
                WxnderlistAppAppDelegate.shared.snooze(intent.getStringExtra("reminder").orEmpty(), intent.getStringExtra("choice").orEmpty())
                // Kept running a moment, for it to be saved and sent.
                val pending = goAsync()
                Handler(Looper.getMainLooper()).postDelayed({ pending.finish() }, 8000)
            }
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED,
            AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED -> {
                for (item in items(prefs(context).getString("scheduled", null))) set(context, item)
            }
        }
    }

    companion object {
        private const val REMIND = "wxnderlist.app.REMIND"
        private const val SNOOZE = "wxnderlist.app.SNOOZE"
        private const val CHANNEL = "reminders"
        /// The open screen, to ask to show notifications.
        var activity: WeakReference<Activity>? = null

        private fun prefs(context: Context): SharedPreferences = context.getSharedPreferences("reminders", Context.MODE_PRIVATE)

        private fun items(json: String?): List<JSONObject> {
            val array = json?.let { runCatching { JSONArray(it) }.getOrNull() } ?: return emptyList()
            return (0 until array.length()).mapNotNull { array.optJSONObject(it) }
        }

        /// These are the reminders now: the alarms no longer among them go, new ones are set.
        @JvmStatic fun schedule(json: String) {
            val context = TodayWidget.context ?: return
            val wanted = items(json)
            val keys = wanted.map { it.optString("key") }.toSet()
            for (old in items(prefs(context).getString("scheduled", null))) {
                if (old.optString("key") !in keys) cancel(context, old)
            }
            for (item in wanted) set(context, item)
            prefs(context).edit().putString("scheduled", json).apply()
        }

        /// Android 13 and later show notifications only once allowed: asked when a reminder is set.
        @JvmStatic fun askToNotify() {
            if (Build.VERSION.SDK_INT < 33) return
            val activity = activity?.get() ?: return
            if (activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return
            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7)
        }

        private fun alarm(context: Context, item: JSONObject, flags: Int): PendingIntent? {
            val intent = Intent(context, ReminderAlarms::class.java).setAction(REMIND)
                // Each reminder its own alarm: Android tells intents apart by their data.
                .setData(Uri.parse("wxnderlist-reminder:" + Uri.encode(item.optString("key"))))
                .putExtra("task", item.optString("task")).putExtra("title", item.optString("title"))
                .putExtra("list", item.optString("list")).putExtra("key", item.optString("key"))
                .putExtra("reminder", item.optString("reminder"))
            return PendingIntent.getBroadcast(context, 0, intent, flags or PendingIntent.FLAG_IMMUTABLE)
        }

        private fun set(context: Context, item: JSONObject) {
            val at = item.optLong("at")
            if (at <= System.currentTimeMillis()) return
            val alarms = context.getSystemService(AlarmManager::class.java) ?: return
            val pending = alarm(context, item, PendingIntent.FLAG_UPDATE_CURRENT) ?: return
            if (Build.VERSION.SDK_INT < 31 || alarms.canScheduleExactAlarms()) {
                alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending)
            } else {
                alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending)
            }
        }

        private fun cancel(context: Context, item: JSONObject) {
            val pending = alarm(context, item, PendingIntent.FLAG_NO_CREATE) ?: return
            context.getSystemService(AlarmManager::class.java)?.cancel(pending)
            pending.cancel()
        }

        private fun show(context: Context, intent: Intent) {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            if (Build.VERSION.SDK_INT >= 26) {
                manager.createNotificationChannel(NotificationChannel(CHANNEL, context.getString(R.string.reminders_channel), NotificationManager.IMPORTANCE_HIGH))
            }
            val key = intent.getStringExtra("key").orEmpty()
            val open = Intent(Intent.ACTION_VIEW, Uri.parse("wxnderlist://task/" + intent.getStringExtra("task")))
                .setClass(context, MainActivity::class.java)
            val builder = NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(R.drawable.ic_launcher_monochrome)
                .setContentTitle(intent.getStringExtra("title"))
                .setContentText(intent.getStringExtra("list"))
                .setCategory(NotificationCompat.CATEGORY_REMINDER)
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setAutoCancel(true)
                .setContentIntent(PendingIntent.getActivity(context, key.hashCode(), open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
            for (snooze in items(WxnderlistAppAppDelegate.shared.snoozes())) {
                val id = snooze.optString("id")
                val tap = Intent(context, ReminderAlarms::class.java).setAction(SNOOZE)
                    // Each button its own: Android tells intents apart by their data.
                    .setData(Uri.parse("wxnderlist-snooze:" + Uri.encode("$id $key")))
                    .putExtra("reminder", intent.getStringExtra("reminder")).putExtra("choice", id).putExtra("notification", key.hashCode())
                builder.addAction(0, snooze.optString("title"), PendingIntent.getBroadcast(context, 0, tap, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
            }
            manager.notify(key.hashCode(), builder.build())
        }
    }
}
