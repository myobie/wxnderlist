package wxnderlist.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.os.Build
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import org.json.JSONObject
import java.io.File

/// The Today widget: to-dos due today and overdue, or what it's set to show (WidgetSetup: Tomorrow,
/// a smart list or a list, as the iPhone's), from WxCore's WidgetSnapshot (widget.json),
/// which the app writes a second after its data changes and then calls `refresh`. A row opens
/// its to-do (a wxnderlist://task link), its circle completes it (the app's Swift, as the iPhone's
/// widget: WxCore's WidgetActions), the rest of the widget opens the app.
class TodayWidget : AppWidgetProvider() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == COMPLETE) {
            val id = intent.getStringExtra("id") ?: return
            // Gone from the widget at once; the app's next snapshot won't have it either.
            val prefs = context.getSharedPreferences("widget", Context.MODE_PRIVATE)
            prefs.edit().putStringSet("ticked", (prefs.getStringSet("ticked", emptySet()) ?: emptySet()) + id).apply()
            redraw(context)
            WxnderlistAppAppDelegate.shared.completeFromWidget(id)
            return
        }
        super.onReceive(context, intent)
    }

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        for (id in ids) manager.updateAppWidget(id, views(context, id))
    }

    override fun onDeleted(context: Context, ids: IntArray) {
        val edit = context.getSharedPreferences("widget", Context.MODE_PRIVATE).edit()
        for (id in ids) edit.remove("show_$id")
        edit.apply()
    }

    companion object {
        /// The application's context, set when the app starts, for `refresh`.
        var context: Context? = null
        private const val COMPLETE = "wxnderlist.app.COMPLETE"

        /// The app wrote a snapshot at `path`, and the theme's `colors` (TodayWidget.colors in the
        /// app's Swift): draw every Today widget again.
        @JvmStatic fun refresh(path: String, colors: String) {
            val context = context ?: return
            context.getSharedPreferences("widget", Context.MODE_PRIVATE).edit()
                .putString("path", path).putString("colors", colors).remove("ticked").apply()
            redraw(context)
        }

        private fun redraw(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            for (id in manager.getAppWidgetIds(ComponentName(context, TodayWidget::class.java))) {
                manager.updateAppWidget(id, views(context, id))
            }
        }

        private fun snapshot(context: Context): JSONObject? {
            val path = context.getSharedPreferences("widget", Context.MODE_PRIVATE).getString("path", null)
            return path?.let { runCatching { JSONObject(File(it).readText()) }.getOrNull() }
        }

        private fun objects(array: org.json.JSONArray?): List<JSONObject> =
            (0 until (array?.length() ?: 0)).mapNotNull { array?.optJSONObject(it) }

        /// What a widget can show: Today, Tomorrow, the smart lists, then the lists (Inbox first),
        /// as ids ("" is Today) and titles.
        fun choices(context: Context): List<Pair<String, String>> {
            val snapshot = snapshot(context)
            return listOf("" to context.getString(R.string.widget_today), "tomorrow" to context.getString(R.string.widget_tomorrow)) +
                (objects(snapshot?.optJSONArray("smart")) + objects(snapshot?.optJSONArray("lists"))).map { it.optString("id") to it.optString("title") }
        }

        /// A widget set to show `choice` (WidgetSetup).
        fun choose(context: Context, widget: Int, choice: String) {
            context.getSharedPreferences("widget", Context.MODE_PRIVATE).edit().putString("show_$widget", choice).apply()
            AppWidgetManager.getInstance(context).updateAppWidget(widget, views(context, widget))
        }

        private fun views(context: Context, widget: Int): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_today)
            val prefs = context.getSharedPreferences("widget", Context.MODE_PRIVATE)
            val ticked = prefs.getStringSet("ticked", emptySet()) ?: emptySet()
            val show = prefs.getString("show_$widget", "") ?: ""
            val snapshot = snapshot(context)
            // The snapshot also holds what's coming up: only what's due by today, overdue worked
            // out from today's date, as WxCore's WidgetSnapshot.on(day) (no date: the snapshot's day).
            val today = java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.US).format(java.util.Date())
            val written = snapshot?.optString("date").orEmpty().ifEmpty { today }
            val tomorrow = java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.US).format(java.util.Date(System.currentTimeMillis() + 86_400_000))
            val list = (objects(snapshot?.optJSONArray("smart")) + objects(snapshot?.optJSONArray("lists"))).firstOrNull { it.optString("id") == show }
            val (title, shown, empty) = when {
                show == "tomorrow" -> Triple(context.getString(R.string.widget_tomorrow),
                    objects(snapshot?.optJSONArray("items")).filter { it.optString("due") == tomorrow }, R.string.widget_nothing_tomorrow)
                list != null -> Triple(list.optString("title"), objects(list.optJSONArray("items")), R.string.widget_nothing_open)
                else -> Triple(context.getString(R.string.widget_today),
                    objects(snapshot?.optJSONArray("items")).filter { it.optString("due").ifEmpty { written } <= today }, R.string.widget_nothing)
            }
            val items = shown.filter { it.optString("id") !in ticked }
            // A list's count is all its open to-dos (the snapshot keeps its first few).
            val count = if (list != null) maxOf(0, list.optInt("count") - (shown.size - items.size)) else items.size
            // The account's theme, as the iPhone's widget: its background, the title and rows in its
            // text colour, the count and the circles in its secondary one, overdue in its danger one.
            val paint = Paint(context, views)
            paint.background(R.id.widget_root)
            paint(R.id.widget_title, "setTextColor", "text")
            paint(R.id.widget_count, "setTextColor", "secondary")
            paint(R.id.widget_empty, "setTextColor", "secondary")
            views.setTextViewText(R.id.widget_title, title)
            views.setTextViewText(R.id.widget_empty, context.getString(empty))
            views.setTextViewText(R.id.widget_count, if (count > 0) count.toString() else "")
            val lines = intArrayOf(R.id.widget_line0, R.id.widget_line1, R.id.widget_line2, R.id.widget_line3, R.id.widget_line4)
            val rows = intArrayOf(R.id.widget_row0, R.id.widget_row1, R.id.widget_row2, R.id.widget_row3, R.id.widget_row4)
            val ticks = intArrayOf(R.id.widget_tick0, R.id.widget_tick1, R.id.widget_tick2, R.id.widget_tick3, R.id.widget_tick4)
            for (i in lines.indices) {
                val item = items.getOrNull(i)
                if (item == null) {
                    views.setViewVisibility(lines[i], View.GONE)
                    continue
                }
                val id = item.optString("id")
                views.setViewVisibility(lines[i], View.VISIBLE)
                views.setTextViewText(rows[i], item.optString("title"))
                paint(rows[i], "setTextColor", if (item.optString("due").ifEmpty { written } < today) "overdue" else "text")
                paint(ticks[i], "setColorFilter", "secondary")
                views.setOnClickPendingIntent(rows[i], open(context, "wxnderlist://task/$id", i + 1))
                views.setOnClickPendingIntent(ticks[i], tick(context, id, i + 1))
            }
            views.setViewVisibility(R.id.widget_empty, if (items.isEmpty()) View.VISIBLE else View.GONE)
            views.setOnClickPendingIntent(R.id.widget_root, open(context, null, 0))
            return views
        }

        /// The theme's colours, as the app last sent them (`refresh`), light and dark: from Android
        /// 12 the widget switches between them with the phone's dark mode by itself; before, it
        /// takes the mode's now. Until the app has sent them, the layout's own (Classic's).
        private class Paint(context: Context, val views: RemoteViews) {
            private val all = context.getSharedPreferences("widget", Context.MODE_PRIVATE).getString("colors", null)
                ?.let { runCatching { JSONObject(it) }.getOrNull() }
            private val night = (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES

            private fun color(mode: String, role: String): Int? =
                all?.optJSONObject(mode)?.takeIf { it.has(role) }?.optLong(role)?.toInt()

            /// `method` (one taking a colour) on view `id`, with the theme's `role`.
            operator fun invoke(id: Int, method: String, role: String) {
                val light = color("light", role) ?: return
                val dark = color("dark", role) ?: light
                if (Build.VERSION.SDK_INT >= 31) views.setColorInt(id, method, light, dark)
                else views.setInt(id, method, if (night) dark else light)
            }

            /// The rounded background, in the theme's.
            fun background(id: Int) {
                val light = color("light", "background") ?: return
                val dark = color("dark", "background") ?: light
                if (Build.VERSION.SDK_INT >= 31) {
                    views.setColorStateList(id, "setBackgroundTintList", ColorStateList.valueOf(light), ColorStateList.valueOf(dark))
                } else {
                    views.setInt(id, "setBackgroundColor", if (night) dark else light)
                }
            }
        }

        private fun tick(context: Context, id: String, code: Int): PendingIntent {
            val intent = Intent(context, TodayWidget::class.java).setAction(COMPLETE).putExtra("id", id)
            return PendingIntent.getBroadcast(context, code, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }

        private fun open(context: Context, link: String?, code: Int): PendingIntent {
            val intent = if (link != null) Intent(Intent.ACTION_VIEW, Uri.parse(link)) else Intent(Intent.ACTION_MAIN)
            intent.setClass(context, MainActivity::class.java)
            return PendingIntent.getActivity(context, code, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }
    }
}
