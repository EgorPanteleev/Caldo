package com.igor.caldo

import java.time.DayOfWeek
import java.time.LocalDate
import java.time.temporal.TemporalAdjusters

enum class WidgetTab(val key: String, val label: Int, val icon: Int, val activeIcon: Int = icon) {
    TASKS("tasks", R.string.widget_tasks, R.drawable.widget_icon_tasks),
    CALENDAR("calendar", R.string.widget_calendar, R.drawable.widget_icon_calendar, R.drawable.widget_icon_calendar_on),
    VAULT("vault", R.string.widget_vault, R.drawable.widget_icon_vault, R.drawable.widget_icon_vault_on),
    AGENTS("agents", R.string.widget_agents, R.drawable.widget_icon_agents),
    SETTINGS("settings", R.string.widget_settings, R.drawable.widget_icon_settings, R.drawable.widget_icon_settings_on);

    companion object {
        fun fromKey(key: String?) = entries.firstOrNull { it.key == key }

        fun selected(key: String?, visible: List<WidgetTab>): WidgetTab =
            fromKey(key)?.takeIf { it in visible } ?: visible.firstOrNull() ?: SETTINGS

        fun week(today: LocalDate, monday: Boolean): List<LocalDate> {
            val first = today.with(TemporalAdjusters.previousOrSame(if (monday) DayOfWeek.MONDAY else DayOfWeek.SUNDAY))
            return (0L..6L).map(first::plusDays)
        }
    }
}
