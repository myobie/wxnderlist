package wxnderlist.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.os.Bundle
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews

/// Add a To-Do: opens the Inbox ready to type one, as the iPhone's widget. Only its plus where it's
/// narrow, the words beside it or (where it's high) under it.
class AddWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        for (id in ids) manager.updateAppWidget(id, views(context, id))
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle?) {
        manager.updateAppWidget(id, views(context, id))
    }

    companion object {
        const val LINK = "wxnderlist://add"

        fun redraw(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            for (id in manager.getAppWidgetIds(ComponentName(context, AddWidget::class.java))) manager.updateAppWidget(id, views(context, id))
        }

        private fun views(context: Context, widget: Int): RemoteViews = TodayWidget.sized(context, widget) { size -> views(context, size) }

        private fun views(context: Context, size: SizeF): RemoteViews {
            // Room for the words, in the phone's text size.
            val narrow = size.width < 145 * maxOf(1f, context.resources.configuration.fontScale)
            val views = RemoteViews(context.packageName, if (size.height >= 110 && !narrow) R.layout.widget_add_tall else R.layout.widget_add)
            val paint = WidgetPaint(context, views)
            paint(R.id.widget_back, "setColorFilter", "background")
            paint(R.id.widget_add_icon, "setColorFilter", "accent")
            paint(R.id.widget_add_text, "setTextColor", "text")
            views.setTextViewText(R.id.widget_add_text, paint.font(context.getString(R.string.widget_add)))
            views.setViewVisibility(R.id.widget_add_text, if (narrow) View.GONE else View.VISIBLE)
            views.setOnClickPendingIntent(android.R.id.background, TodayWidget.open(context, LINK))
            return views
        }
    }
}

/// Add a To-Do in Quick Settings (the iPhone's Control Center button).
class AddTile : TileService() {
    override fun onStartListening() {
        qsTile?.apply { state = Tile.STATE_INACTIVE; updateTile() }
    }

    override fun onClick() {
        // Over the lock screen: once it's unlocked.
        if (isLocked) unlockAndRun { open() } else open()
    }

    private fun open() {
        val intent = TodayWidget.intent(this, AddWidget.LINK)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        } else {
            @Suppress("DEPRECATION", "StartActivityAndCollapseDeprecated") startActivityAndCollapse(intent)
        }
    }
}
