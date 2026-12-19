package com.igor.caldo

enum class WidgetTab(val key: String, val button: Int, val label: Int, val empty: Int) {
    TODAY("today", R.id.widget_tab_today, R.string.widget_today, R.string.widget_nothing_today),
    SCHEDULE("schedule", R.id.widget_tab_schedule, R.string.widget_schedule, R.string.widget_nothing),
    NO_DATE("no_date", R.id.widget_tab_no_date, R.string.widget_no_date, R.string.widget_nothing_undated);

    fun shows(day: String?, today: String): Boolean = when (this) {
        TODAY -> day == today
        SCHEDULE -> day != null
        NO_DATE -> day == null
    }

    companion object {
        fun fromKey(key: String?) = entries.firstOrNull { it.key == key }
    }
}
