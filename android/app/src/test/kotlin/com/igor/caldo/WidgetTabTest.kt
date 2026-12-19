package com.igor.caldo

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WidgetTabTest {
    @Test
    fun storedKeysRestoreTheSameTab() {
        for (tab in WidgetTab.entries) assertEquals(tab, WidgetTab.fromKey(tab.key))
        assertNull(WidgetTab.fromKey(null))
        assertNull(WidgetTab.fromKey("unknown"))
    }

    @Test
    fun todayFollowsTheLocalDateWhileScheduleKeepsTheBacklogAndFuture() {
        val today = "2026-12-19"
        val yesterday = "2026-12-18"
        val tomorrow = "2026-12-20"
        val days = listOf(yesterday, today, tomorrow, null)
        assertEquals(listOf(today), days.filter { WidgetTab.TODAY.shows(it, today) })
        assertEquals(listOf(yesterday, today, tomorrow), days.filter { WidgetTab.SCHEDULE.shows(it, today) })
        assertEquals(listOf(null), days.filter { WidgetTab.NO_DATE.shows(it, today) })
        assertEquals(listOf(tomorrow), days.filter { WidgetTab.TODAY.shows(it, tomorrow) })
    }
}
