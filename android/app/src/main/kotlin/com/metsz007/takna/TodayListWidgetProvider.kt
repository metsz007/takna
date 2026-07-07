package com.metsz007.takna

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider

/// Home-screen widget: paints up to four of today's upcoming reminders as fixed
/// rows (title + time), plus a "+N more" footer, from the key/values the Dart
/// side saves at the tail of every reconcile. Tapping the widget opens the app.
class TodayListWidgetProvider : HomeWidgetProvider() {
    // Fixed rows — no ListView. Parallel arrays keep onUpdate a flat loop.
    private val rowIds = intArrayOf(R.id.row_0, R.id.row_1, R.id.row_2, R.id.row_3)
    private val titleIds =
        intArrayOf(R.id.today_title_0, R.id.today_title_1, R.id.today_title_2, R.id.today_title_3)
    private val timeIds =
        intArrayOf(R.id.today_time_0, R.id.today_time_1, R.id.today_time_2, R.id.today_time_3)

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val count = widgetData.getInt("today_count", 0)
        for (id in appWidgetIds) {
            val views = RemoteViews(context.packageName, R.layout.today_list_widget).apply {
                for (i in rowIds.indices) {
                    if (i < count) {
                        setViewVisibility(rowIds[i], View.VISIBLE)
                        setTextViewText(titleIds[i], widgetData.getString("today_title_$i", ""))
                        setTextViewText(timeIds[i], widgetData.getString("today_time_$i", ""))
                    } else {
                        setViewVisibility(rowIds[i], View.GONE)
                    }
                }
                val more = widgetData.getString("today_more", "") ?: ""
                setTextViewText(R.id.today_more, more)
                setViewVisibility(R.id.today_more, if (more.isEmpty()) View.GONE else View.VISIBLE)
                setOnClickPendingIntent(
                    R.id.widget_root,
                    HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java),
                )
            }
            appWidgetManager.updateAppWidget(id, views)
        }
    }
    // ponytail: no empty-state string here — an empty day means today_count == 0,
    // every row GONE, leaving just the TODAY eyebrow. Reads fine ("nothing left
    // today") without a dedicated field. Tap opens the app plainly — no per-row
    // deep-link (same call as ReminderWidgetProvider, same ceiling as plan 10).
}
