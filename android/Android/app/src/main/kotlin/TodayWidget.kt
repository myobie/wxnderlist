package wxnderlist.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import org.json.JSONObject
import java.io.File

/// The Today widget: to-dos due today and overdue, from WxCore's WidgetSnapshot (widget.json),
/// which the app writes a second after its data changes and then calls `refresh`. A row opens
/// its to-do (a wxnderlist://task link), the rest of the widget the app.
class TodayWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        for (id in ids) manager.updateAppWidget(id, views(context))
    }

    companion object {
        /// The application's context, set when the app starts, for `refresh`.
        var context: Context? = null

        /// The app wrote a snapshot at `path`: draw every Today widget again.
        @JvmStatic fun refresh(path: String) {
            val context = context ?: return
            context.getSharedPreferences("widget", Context.MODE_PRIVATE).edit().putString("path", path).apply()
            val manager = AppWidgetManager.getInstance(context)
            for (id in manager.getAppWidgetIds(ComponentName(context, TodayWidget::class.java))) {
                manager.updateAppWidget(id, views(context))
            }
        }

        private fun views(context: Context): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_today)
            val path = context.getSharedPreferences("widget", Context.MODE_PRIVATE).getString("path", null)
            val snapshot = path?.let { runCatching { JSONObject(File(it).readText()) }.getOrNull() }
            // The snapshot also holds what's coming up: only what's due by today, overdue worked
            // out from today's date, as WxCore's WidgetSnapshot.on(day) (no date: the snapshot's day).
            val today = java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.US).format(java.util.Date())
            val written = snapshot?.optString("date").orEmpty().ifEmpty { today }
            val all = snapshot?.optJSONArray("items")
            val items = (0 until (all?.length() ?: 0)).mapNotNull { all?.optJSONObject(it) }
                .filter { it.optString("due").ifEmpty { written } <= today }
            views.setTextViewText(R.id.widget_count, if (items.isNotEmpty()) items.size.toString() else "")
            val rows = intArrayOf(R.id.widget_row0, R.id.widget_row1, R.id.widget_row2, R.id.widget_row3, R.id.widget_row4)
            for ((i, row) in rows.withIndex()) {
                val item = items.getOrNull(i)
                if (item == null) {
                    views.setViewVisibility(row, View.GONE)
                    continue
                }
                views.setViewVisibility(row, View.VISIBLE)
                views.setTextViewText(row, item.optString("title"))
                views.setTextColor(row, context.getColor(if (item.optString("due").ifEmpty { written } < today) R.color.widget_overdue else R.color.widget_text))
                views.setOnClickPendingIntent(row, open(context, "wxnderlist://task/" + item.optString("id"), i + 1))
            }
            views.setViewVisibility(R.id.widget_empty, if (items.isEmpty()) View.VISIBLE else View.GONE)
            views.setOnClickPendingIntent(R.id.widget_root, open(context, null, 0))
            return views
        }

        private fun open(context: Context, link: String?, code: Int): PendingIntent {
            val intent = if (link != null) Intent(Intent.ACTION_VIEW, Uri.parse(link)) else Intent(Intent.ACTION_MAIN)
            intent.setClass(context, MainActivity::class.java)
            return PendingIntent.getActivity(context, code, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }
    }
}
