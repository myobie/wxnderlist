package wxnderlist.app

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import android.widget.BaseAdapter
import android.widget.ImageView
import android.widget.ListView
import android.widget.PopupMenu
import android.widget.TextView
import org.json.JSONObject

/// Picks what a widget shows: a smart list or a list, the one it shows now ticked, and over them how
/// it's sorted (that saves at once, and the lists stay open). Android opens it
/// when a List widget is added, and from any widget's settings.
class WidgetSetup : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val widget = intent?.extras?.getInt(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
            ?: AppWidgetManager.INVALID_APPWIDGET_ID
        val answer = Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widget)
        setResult(RESULT_CANCELED, answer)
        if (widget == AppWidgetManager.INVALID_APPWIDGET_ID) {
            finish()
            return
        }
        setContentView(R.layout.widget_setup)
        val paint = WidgetPaint(this, null)
        paint.now("raised")?.let { window.setBackgroundDrawable(GradientDrawable().apply { setColor(it); cornerRadius = 28 * resources.displayMetrics.density }) }
        val title = findViewById<TextView>(R.id.widget_setup_title)
        paint.now("text")?.let(title::setTextColor)
        val choices = TodayWidget.choices(this, widget)
        // Signed out: nothing to pick yet, the widget says so itself.
        val none = findViewById<TextView>(R.id.widget_setup_none)
        none.visibility = if (choices.isEmpty()) View.VISIBLE else View.GONE
        paint.now("secondary")?.let(none::setTextColor)
        none.setOnClickListener {
            setResult(RESULT_OK, answer)
            startActivity(TodayWidget.intent(this, null))
            finish()
        }
        val sort = findViewById<View>(R.id.widget_setup_sort)
        sort.visibility = if (choices.isEmpty()) View.GONE else View.VISIBLE
        val sorted = findViewById<TextView>(R.id.widget_setup_sorted)
        paint.now("text")?.let(findViewById<TextView>(R.id.widget_setup_sort_title)::setTextColor)
        paint.now("accent")?.let(sorted::setTextColor)
        fun now() = TodayWidget.sorts(this, widget)
        fun show() { sorted.text = paint.font(now().first { it.optBoolean("picked") }.optString("title")) }
        show()
        sort.setOnClickListener {
            val menu = PopupMenu(this, sorted)
            now().forEachIndexed { i, choice -> menu.menu.add(1, i, i, choice.optString("title")).isChecked = choice.optBoolean("picked") }
            menu.menu.setGroupCheckable(1, true, true)
            menu.setOnMenuItemClickListener { item ->
                TodayWidget.sortBy(this, widget, now()[item.itemId].optString("id"))
                show()
                true
            }
            menu.show()
        }
        val list = findViewById<ListView>(R.id.widget_setup_list)
        list.adapter = Choices(choices, paint)
        list.setSelection(choices.indexOfFirst { it.optBoolean("picked") }.coerceAtLeast(3) - 3)
        list.setOnItemClickListener { _, _, position, _ ->
            TodayWidget.choose(this, widget, choices[position].optString("id"))
            setResult(RESULT_OK, answer)
            finish()
        }
    }

    private inner class Choices(val all: List<JSONObject>, val paint: WidgetPaint) : BaseAdapter() {
        override fun getCount() = all.size
        override fun getItem(position: Int) = all[position]
        override fun getItemId(position: Int) = position.toLong()
        override fun getView(position: Int, old: View?, parent: ViewGroup): View {
            val view = old ?: LayoutInflater.from(this@WidgetSetup).inflate(R.layout.widget_setup_row, parent, false)
            val choice = all[position]
            val title = view.findViewById<TextView>(R.id.widget_setup_row_title)
            val emoji = choice.optString("emoji")
            title.text = paint.font(if (emoji.isEmpty()) choice.optString("title") else "$emoji  " + choice.optString("title"))
            paint.now("text")?.let(title::setTextColor)
            val tick = view.findViewById<ImageView>(R.id.widget_setup_row_tick)
            tick.setColorFilter(paint.now("accent") ?: Color.GRAY)
            tick.visibility = if (choice.optBoolean("picked")) View.VISIBLE else View.INVISIBLE
            view.isActivated = choice.optBoolean("picked")
            return view
        }
    }
}
