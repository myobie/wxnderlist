package wxnderlist.app

import android.app.Activity
import android.appwidget.AppWidgetHost
import android.appwidget.AppWidgetHostView
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Intent
import android.content.res.Configuration
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.util.SizeF
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView

/// Debug builds only: the app's widgets as a home screen has them, for bin/android-check, which can
/// read and tap them here. WX_WIDGETS: "today 340x200; list 340x300 Trip; add 160x80", each a kind,
/// a size in dp and (else its own first choice) the title of the list it shows. Needs
/// `adb shell appwidget grantbind --package <app>`.
class WidgetHost : Activity() {
    private lateinit var host: AppWidgetHost
    private lateinit var column: LinearLayout

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        host = AppWidgetHost(applicationContext, 1)
        column = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val night = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        val wallpaper = if (night) intArrayOf(0xFF1D2B3A.toInt(), 0xFF3B2F4A.toInt()) else intArrayOf(0xFF9CC3DD.toInt(), 0xFFE3C7B0.toInt())
        setContentView(ScrollView(this).apply {
            background = GradientDrawable(GradientDrawable.Orientation.TL_BR, wallpaper)
            isFillViewport = true
            // Else it takes the keyboard's focus, and Android dims the whole screen to show it.
            isFocusable = false
            addView(column)
        })
        show(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        show(intent)
    }

    override fun onStart() {
        super.onStart()
        host.startListening()
    }

    override fun onStop() {
        super.onStop()
        host.stopListening()
    }

    private fun show(intent: Intent) {
        // The first widget's settings, as holding it on a home screen offers them.
        if (intent.hasExtra("WX_WIDGET_SETTINGS")) {
            host.startAppWidgetConfigureActivityForResult(this, host.appWidgetIds.first(), 0, 1, null)
            return
        }
        val widgets = intent.getStringExtra("WX_WIDGETS") ?: return
        for (id in host.appWidgetIds) host.deleteAppWidgetId(id)
        column.removeAllViews()
        val manager = AppWidgetManager.getInstance(this)
        val dp = resources.displayMetrics.density
        column.setPadding((16 * dp).toInt(), (56 * dp).toInt(), (16 * dp).toInt(), (24 * dp).toInt())
        for (spec in widgets.split(';').map { it.trim() }.filter { it.isNotEmpty() }) {
            val (kind, size) = spec.split(' ')
            val title = spec.split(' ', limit = 3).getOrNull(2)
            val (width, height) = size.split('x').map { it.toInt() }
            val provider = ComponentName(this, when (kind) { "list" -> ListWidget::class.java; "add" -> AddWidget::class.java; else -> TodayWidget::class.java })
            val id = host.allocateAppWidgetId()
            check(manager.bindAppWidgetIdIfAllowed(id, provider)) { "not allowed: appwidget grantbind" }
            val view = host.createView(applicationContext, id, manager.getAppWidgetInfo(id))
            view.setPadding(0, 0, 0, 0)
            // Android takes its usual padding off the size it's told; there's none here.
            val pad = AppWidgetHostView.getDefaultPaddingForWidget(this, provider, null)
            if (Build.VERSION.SDK_INT >= 31) view.updateAppWidgetSize(Bundle(), listOf(SizeF(width + (pad.left + pad.right) / dp, height + (pad.top + pad.bottom) / dp)))
            else @Suppress("DEPRECATION") view.updateAppWidgetSize(null, width, height, width, height)
            if (title != null) TodayWidget.choices(this, id).firstOrNull { it.optString("title") == title }?.let { TodayWidget.choose(this, id, it.optString("id")) }
            column.addView(FrameLayout(this).apply { addView(view, (width * dp).toInt(), (height * dp).toInt()) },
                LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { bottomMargin = (16 * dp).toInt() })
        }
    }
}
