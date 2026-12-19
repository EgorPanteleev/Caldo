package com.igor.caldo

import java.time.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WidgetTabTest {
    @Test
    fun widgetUsesPhoneTabOrder() {
        assertEquals(listOf("tasks", "calendar", "vault", "agents", "settings"), WidgetTab.entries.map { it.key })
        for (tab in WidgetTab.entries) assertEquals(tab, WidgetTab.fromKey(tab.key))
        assertNull(WidgetTab.fromKey("unknown"))
    }

    @Test
    fun hiddenTabsAndOldDateFiltersFallBackToAVisibleTab() {
        val visible = listOf(WidgetTab.TASKS, WidgetTab.AGENTS, WidgetTab.SETTINGS)
        assertEquals(WidgetTab.AGENTS, WidgetTab.selected("agents", visible))
        assertEquals(WidgetTab.TASKS, WidgetTab.selected("calendar", visible))
        assertEquals(WidgetTab.TASKS, WidgetTab.selected("today", visible))
        assertEquals(WidgetTab.SETTINGS, WidgetTab.selected("tasks", listOf(WidgetTab.SETTINGS)))
    }

    @Test
    fun calendarUsesTheConfiguredWeekStartAcrossYears() {
        val today = LocalDate.of(2027, 1, 1)
        val week = WidgetTab.week(today, monday = true)
        assertEquals(LocalDate.of(2026, 12, 28), week.first())
        assertEquals(LocalDate.of(2027, 1, 3), week.last())
        assertEquals(LocalDate.of(2026, 12, 27), WidgetTab.week(today, monday = false).first())
    }
}
