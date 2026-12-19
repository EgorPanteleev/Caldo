package com.igor.caldo

import java.time.DayOfWeek
import java.time.LocalDate
import java.time.temporal.TemporalAdjusters

enum class WidgetKind(
    val destination: String,
    val label: Int,
    val layout: Int,
    val provider: Class<out TodayWidget>,
) {
    SCHEDULE("schedule", R.string.widget_schedule, R.layout.widget_today, TodayWidget::class.java),
    CALENDAR("calendar", R.string.widget_calendar, R.layout.widget_calendar, CalendarWidget::class.java),
    CHATS("agents", R.string.widget_chats, R.layout.widget_chats, ChatsWidget::class.java),
}

class CalendarWidget : TodayWidget() {
    override val kind = WidgetKind.CALENDAR

    companion object {
        fun week(today: LocalDate, monday: Boolean): List<LocalDate> {
            val start = if (monday) DayOfWeek.MONDAY else DayOfWeek.SUNDAY
            val first = today.with(TemporalAdjusters.previousOrSame(start))
            return (0L..6L).map(first::plusDays)
        }

        fun selectedDay(week: List<LocalDate>, today: LocalDate, saved: String?): LocalDate =
            week.firstOrNull { it.toString() == saved } ?: today
    }
}

class ChatsWidget : TodayWidget() {
    override val kind = WidgetKind.CHATS
}
