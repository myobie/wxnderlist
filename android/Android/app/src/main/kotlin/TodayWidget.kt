package wxnderlist.app

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.text.SpannableString
import android.text.Spanned
import android.text.style.TypefaceSpan
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews
import org.json.JSONArray
import org.json.JSONObject

/// The widgets of to-dos: Today (due and overdue) and List (a list picked when it's added), each set
/// to show any list or smart list (WidgetSetup), as the iPhone's. What one shows is WxCore's
/// WidgetFace, worked out from the snapshot the app writes a second after its data changes
/// (`refresh`); this draws it. A row opens its to-do, its box completes it (WxCore's WidgetActions),
/// the rest of the widget opens the list. Nothing polls: they're drawn again when the app writes a
/// snapshot, when one is ticked or resized, at midnight, and when the phone's clock changes.
open class TodayWidget : AppWidgetProvider() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            COMPLETE -> {
                val id = intent.getStringExtra("id") ?: return
                // Gone from the widgets at once; the app's next snapshot won't have it either.
                val prefs = prefs(context)
                prefs.edit().putStringSet("ticked", (prefs.getStringSet("ticked", emptySet()) ?: emptySet()) + id).apply()
                redraw(context)
                WxnderlistAppAppDelegate.shared.completeFromWidget(id)
            }
            NEW_DAY, Intent.ACTION_TIME_CHANGED, Intent.ACTION_TIMEZONE_CHANGED -> redraw(context)
            else -> super.onReceive(context, intent)
        }
    }

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        for (id in ids) manager.updateAppWidget(id, views(context, id))
        atMidnight(context)
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle?) {
        manager.updateAppWidget(id, views(context, id))
    }

    override fun onDeleted(context: Context, ids: IntArray) {
        val edit = prefs(context).edit()
        for (id in ids) edit.remove("show_$id").remove("sort_$id")
        edit.apply()
    }

    companion object {
        /// The application's context, set when the app starts, for `refresh`.
        var context: Context? = null
        private const val COMPLETE = "wxnderlist.app.COMPLETE"
        private const val NEW_DAY = "wxnderlist.app.NEW_DAY"

        internal fun prefs(context: Context): SharedPreferences = context.getSharedPreferences("widget", Context.MODE_PRIVATE)

        /// The app wrote a snapshot, and the theme's `colors` (TodayWidget.colors in the app's
        /// Swift): draw every widget again.
        @JvmStatic fun refresh(colors: String) {
            val context = context ?: return
            prefs(context).edit().putString("colors", colors).remove("ticked").apply()
            redraw(context)
        }

        private fun redraw(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            for (kind in listOf(TodayWidget::class.java, ListWidget::class.java)) {
                for (id in manager.getAppWidgetIds(ComponentName(context, kind))) manager.updateAppWidget(id, views(context, id))
            }
            AddWidget.redraw(context)
            atMidnight(context)
        }

        /// Drawn again just after midnight, for the day's to-dos: one alarm that doesn't wake the
        /// phone (it comes when the phone is next awake).
        private fun atMidnight(context: Context) {
            val alarms = context.getSystemService(AlarmManager::class.java) ?: return
            val intent = Intent(context, TodayWidget::class.java).setAction(NEW_DAY)
            val pending = PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            val manager = AppWidgetManager.getInstance(context)
            val any = listOf(TodayWidget::class.java, ListWidget::class.java).any { manager.getAppWidgetIds(ComponentName(context, it)).isNotEmpty() }
            if (!any) return alarms.cancel(pending)
            val next = java.time.LocalDate.now().plusDays(1).atStartOfDay(java.time.ZoneId.systemDefault()).toInstant().toEpochMilli()
            alarms.set(AlarmManager.RTC, next + 1000, pending)
        }

        private fun day(): String = java.time.LocalDate.now().toString()

        /// The id of what a widget shows ("" is a List widget not set: the Inbox). A Today widget
        /// from before lists' ids has "" for Today and "tomorrow".
        private fun shown(context: Context, widget: Int): String {
            val show = prefs(context).getString("show_$widget", "") ?: ""
            return when {
                show == "tomorrow" -> "smart:tomorrow"
                show.isEmpty() && !isList(context, widget) -> "smart:today"
                else -> show
            }
        }

        internal fun isList(context: Context, widget: Int): Boolean =
            AppWidgetManager.getInstance(context).getAppWidgetInfo(widget)?.provider?.className == ListWidget::class.java.name

        /// What a widget can show (WxCore's WidgetFace.choices): {id, title, emoji, picked}.
        internal fun choices(context: Context, widget: Int): List<JSONObject> {
            val all = JSONArray(WxnderlistAppAppDelegate.shared.widgetChoices(shown(context, widget), day()))
            return (0 until all.length()).mapNotNull { all.optJSONObject(it) }
        }

        private fun sort(context: Context, widget: Int): String = prefs(context).getString("sort_$widget", "") ?: ""

        /// A widget's Sort By choices (WxCore's WidgetFace.sorts): {id, title, picked}.
        internal fun sorts(context: Context, widget: Int): List<JSONObject> {
            val all = JSONArray(WxnderlistAppAppDelegate.shared.widgetSorts(sort(context, widget)))
            return (0 until all.length()).mapNotNull { all.optJSONObject(it) }
        }

        /// A widget sorted by `choice` (WidgetSetup).
        internal fun sortBy(context: Context, widget: Int, choice: String) {
            prefs(context).edit().putString("sort_$widget", choice).apply()
            AppWidgetManager.getInstance(context).updateAppWidget(widget, views(context, widget))
        }

        /// A widget set to show `choice` (WidgetSetup).
        internal fun choose(context: Context, widget: Int, choice: String) {
            prefs(context).edit().putString("show_$widget", choice).apply()
            AppWidgetManager.getInstance(context).updateAppWidget(widget, views(context, widget))
            atMidnight(context)
        }

        /// The widget at each size Android may show it (upright and on its side), with the rows that fit.
        private fun views(context: Context, widget: Int): RemoteViews {
            val ticked = prefs(context).getStringSet("ticked", emptySet()) ?: emptySet()
            val face = JSONObject(WxnderlistAppAppDelegate.shared.widgetFace(shown(context, widget), day(), sort(context, widget), ticked.joinToString(",")))
            return sized(context, widget) { views(context, face, it) }
        }

        /// `draw` for each size a widget has.
        internal fun sized(context: Context, widget: Int, draw: (SizeF) -> RemoteViews): RemoteViews {
            val options = AppWidgetManager.getInstance(context).getAppWidgetOptions(widget)
            fun size(width: String, height: String) = SizeF(options.getInt(width).toFloat(), options.getInt(height).toFloat())
            if (Build.VERSION.SDK_INT >= 31) {
                @Suppress("DEPRECATION")
                val sizes = options.getParcelableArrayList<SizeF>(AppWidgetManager.OPTION_APPWIDGET_SIZES).orEmpty().distinct().take(16)
                if (sizes.isNotEmpty()) return RemoteViews(sizes.associateWith(draw))
            }
            val upright = size(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT)
            val onItsSide = size(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT)
            return RemoteViews(draw(onItsSide), draw(upright))
        }

        private fun views(context: Context, face: JSONObject, size: SizeF): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_todos)
            val paint = WidgetPaint(context, views)
            paint(R.id.widget_back, "setColorFilter", "background")
            paint(R.id.widget_title, "setTextColor", "text")
            paint(R.id.widget_count, "setTextColor", "secondary")
            paint(R.id.widget_empty, "setTextColor", "secondary")
            val emoji = face.optString("emoji")
            views.setTextViewText(R.id.widget_emoji, emoji)
            views.setViewVisibility(R.id.widget_emoji, if (emoji.isEmpty()) View.GONE else View.VISIBLE)
            views.setTextViewText(R.id.widget_title, paint.font(face.optString("title")))
            views.setTextViewText(R.id.widget_count, if (face.has("count")) paint.font(face.optInt("count").toString()) else "")
            views.setTextViewText(R.id.widget_empty, paint.font(face.optString("empty")))
            views.setViewVisibility(R.id.widget_empty, if (face.has("empty")) View.VISIBLE else View.GONE)
            val link = face.optString("link")
            views.setOnClickPendingIntent(android.R.id.background, open(context, link.ifEmpty { null }))
            views.removeAllViews(R.id.widget_rows)
            val rows = face.optJSONArray("rows") ?: JSONArray()
            val text = context.resources.configuration.fontScale.toDouble()
            val fit = WxnderlistAppAppDelegate.shared.widgetRows(size.height.toDouble(), text)
            val each = WxnderlistAppAppDelegate.shared.widgetRowHeight(size.height.toDouble(), text)
            for (i in 0 until minOf(rows.length(), fit)) views.addView(R.id.widget_rows, row(context, rows.getJSONObject(i), each))
            return views
        }

        private fun row(context: Context, item: JSONObject, height: Double): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_row)
            val paint = WidgetPaint(context, views)
            val id = item.optString("id")
            val title = item.optString("title")
            views.setTextViewText(R.id.widget_row_title, paint.font(title))
            paint(R.id.widget_row_title, "setTextColor", if (item.optBoolean("overdue")) "overdue" else "text")
            paint(R.id.widget_row_tick, "setColorFilter", "box")
            paint(R.id.widget_row_star, "setColorFilter", "star")
            views.setViewVisibility(R.id.widget_row_star, if (item.optBoolean("starred")) View.VISIBLE else View.GONE)
            // The box is as high to touch as the row: the room around it makes the row's height.
            val dp = context.resources.displayMetrics.density
            val above = ((height - 18) / 2 * dp).toInt()
            views.setViewPadding(R.id.widget_row_tick, (16 * dp).toInt(), above, (10 * dp).toInt(), above)
            views.setContentDescription(R.id.widget_row_tick, context.getString(R.string.widget_complete, title))
            views.setOnClickPendingIntent(R.id.widget_row, open(context, "wxnderlist://task/$id"))
            views.setOnClickPendingIntent(R.id.widget_row_tick, tick(context, id))
            return views
        }

        private fun tick(context: Context, id: String): PendingIntent {
            // Its own address: Android tells intents apart by it, not by their extras.
            val intent = Intent(context, TodayWidget::class.java).setAction(COMPLETE).setData(Uri.parse("wxnderlist-tick:$id")).putExtra("id", id)
            return PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }

        /// Opens `link` in the app, or only the app.
        internal fun open(context: Context, link: String?): PendingIntent =
            PendingIntent.getActivity(context, 0, intent(context, link), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

        internal fun intent(context: Context, link: String?): Intent =
            (if (link != null) Intent(Intent.ACTION_VIEW, Uri.parse(link)) else Intent(Intent.ACTION_MAIN))
                .setClass(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
}

/// A list's to-dos: the one picked when the widget is added.
class ListWidget : TodayWidget()

/// The account's theme for the widgets, as the app last sent it (TodayWidget.refresh), light and dark.
/// From Android 12 a widget switches between them with the phone's dark mode by itself; before, it
/// takes the mode's now. Until the app has sent them, the layouts' own (Classic's).
internal class WidgetPaint(context: Context, private val views: RemoteViews?) {
    private val all = TodayWidget.prefs(context).getString("colors", null)?.let { runCatching { JSONObject(it) }.getOrNull() }
    private val night = (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES

    private fun color(mode: String, role: String): Int? =
        all?.optJSONObject(mode)?.takeIf { it.has(role) }?.optLong(role)?.toInt()

    /// The theme's `role` now.
    fun now(role: String): Int? = color(if (night) "dark" else "light", role)

    /// `method` (one taking a colour) on view `id`, with the theme's `role`.
    operator fun invoke(id: Int, method: String, role: String) {
        val light = color("light", role) ?: return
        val dark = color("dark", role) ?: light
        if (Build.VERSION.SDK_INT >= 31) views?.setColorInt(id, method, light, dark)
        else views?.setInt(id, method, if (night) dark else light)
    }

    /// `text` in the font setting's kind (serif or mono; else the phone's).
    fun font(text: String): CharSequence {
        val family = all?.optString("font").orEmpty()
        if (family.isEmpty() || text.isEmpty()) return text
        return SpannableString(text).apply { setSpan(TypefaceSpan(family), 0, text.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE) }
    }
}
