package com.igor.caldo

import java.time.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Test

class WidgetKindTest {
    @Test
    fun eachHomeScreenWidgetHasItsOwnProviderAndLayout() {
        val widgets = WidgetKind.entries
        assertEquals(
            listOf(TodayWidget::class.java, CalendarWidget::class.java, ChatsWidget::class.java),
            widgets.map { it.provider },
        )
        assertEquals(widgets.size, widgets.map { it.layout }.distinct().size)
        assertEquals(listOf("schedule", "calendar", "agents"), widgets.map { it.destination })
    }

    @Test
    fun calendarUsesTheConfiguredWeekStartAcrossYears() {
        val today = LocalDate.of(2027, 1, 1)
        val week = CalendarWidget.week(today, monday = true)
        assertEquals(LocalDate.of(2026, 12, 28), week.first())
        assertEquals(LocalDate.of(2027, 1, 3), week.last())
        assertEquals(LocalDate.of(2026, 12, 27), CalendarWidget.week(today, monday = false).first())
    }

    @Test
    fun calendarKeepsOnlyAPickInTheCurrentWeek() {
        val today = LocalDate.of(2027, 1, 1)
        val week = CalendarWidget.week(today, monday = true)
        assertEquals(week.first(), CalendarWidget.selectedDay(week, today, "2026-12-28"))
        assertEquals(week.last(), CalendarWidget.selectedDay(week, today, "2027-01-03"))
        assertEquals(today, CalendarWidget.selectedDay(week, today, "2026-12-27"))
        assertEquals(today, CalendarWidget.selectedDay(week, today, null))
    }
}
