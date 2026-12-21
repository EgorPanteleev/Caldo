package com.igor.caldo

import org.junit.Assert.assertEquals
import org.junit.Test

class CalendarPermissionTest {
    @Test
    fun existingPermissionAnswersImmediately() {
        var requests = 0
        val answers = mutableListOf<Boolean>()
        val permission = CalendarPermission({ true }) { requests++ }

        permission.ask { answers.add(it) }
        permission.answered(false)

        assertEquals(0, requests)
        assertEquals(listOf(true), answers)
    }

    @Test
    fun repeatedAskCompletesTheEarlierCallerAndKeepsTheNewOne() {
        var requests = 0
        val answers = mutableListOf<Pair<Int, Boolean>>()
        val permission = CalendarPermission({ false }) { requests++ }

        permission.ask { answers.add(1 to it) }
        assertEquals(emptyList<Pair<Int, Boolean>>(), answers)
        permission.ask { answers.add(2 to it) }
        assertEquals(listOf(1 to false), answers)
        permission.answered(true)
        permission.answered(false)

        assertEquals(2, requests)
        assertEquals(listOf(1 to false, 2 to true), answers)
    }
}
