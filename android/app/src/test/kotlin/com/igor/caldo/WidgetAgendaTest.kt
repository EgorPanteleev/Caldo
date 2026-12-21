package com.igor.caldo

import java.time.Instant
import java.time.LocalDate
import java.util.Calendar
import java.util.TimeZone
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WidgetAgendaTest {
    @Test
    fun restartKeepsLegacySnapshotAndReclassifiesYesterday() {
        val original = snapshot(
            row(1, "2027-01-01"),
            row(2, "2027-01-01"),
            row(3, null),
        )
        val action = original.toggle(1, null, null, "2027-01-01", showDone = true) as WidgetTaskAction.Toggle
        assertTrue(action.done)
        assertFalse(action.leaves)
        assertNull(action.key.occurrence)
        assertTrue(original.mark(action))
        assertTrue(original.moveToEnd(action))

        val restored = WidgetSnapshot(original.encode())
        assertEquals(listOf(2L, 1L, 3L), restored.tasks().map { it.getLong("id") }.toList())
        assertEquals("kept", JSONObject(restored.encode()).getString("extra"))
        val schedule = project(restored, "2027-01-02T18:00:00Z")
        assertEquals(
            listOf(WidgetAgenda.Badge.OVERDUE, WidgetAgenda.Badge.TODAY, WidgetAgenda.Badge.UNDATED),
            schedule.runs.map { it.heading?.badge },
        )
        assertEquals(listOf(2L, 3L), schedule.runs.flatMap { it.items }.map { it.id })
        assertTrue(schedule.runs[1].emptyToday)

        val today = LocalDate.of(2027, 1, 2)
        val week = CalendarWidget.week(today, monday = true)
        val selected = CalendarWidget.selectedDay(week, today, "2027-01-01")
        val calendar = project(restored, "2027-01-02T18:00:00Z", selected)
        assertNull(calendar.runs.single().heading)
        assertEquals(listOf(2L, 1L), calendar.runs.single().items.map { it.id })
        assertTrue(calendar.runs.single().items.last().done)
    }

    @Test
    fun obsoleteActionCannotChangeOrMoveTheNextOccurrence() {
        val old = snapshot(row(1, "2027-01-02", occurrence = "before"))
        val action = old.toggle(1, true, "before", "2027-01-02", showDone = true) as WidgetTaskAction.Toggle
        val current = snapshot(
            row(1, "2027-01-02", occurrence = "after"),
            row(2, "2027-01-02"),
        )
        val saved = current.encode()
        assertEquals(WidgetTaskAction.Stale, current.toggle(1, true, "before", "2027-01-02", true))
        assertFalse(current.mark(action))
        assertFalse(current.moveToEnd(action))
        assertEquals(saved, current.encode())
    }

    @Test
    fun hiddenDoneAndLeavingCardsAreMatchedByOccurrence() {
        val current = snapshot(row(1, "2027-01-02", occurrence = "new", done = true))
        val instant = "2027-01-02T18:00:00Z"
        val leaving = WidgetTaskKey(1, "old")
        assertTrue(project(current, instant, showDone = false, leaving = setOf(leaving)).runs.isEmpty())
        val same = leaving.copy(occurrence = "new")
        val fading = project(current, instant, showDone = false, leaving = setOf(same))
        assertEquals(1L, fading.runs.single().items.single().id)
        val undo = current.toggle(1, null, "new", "2027-01-02", false) as WidgetTaskAction.Toggle
        assertFalse(undo.done)
        assertFalse(undo.leaves)
    }

    @Test
    fun eventsPrecedeTasksAndDueTimeUsesTheCurrentClock() {
        val current = snapshot(
            row(1, "2027-01-02", minute = 600),
            row(2, "2027-01-02", minute = 630),
            events = """
                ,"events":{"on":true,"hidden":["hidden"]}
            """.trimIndent(),
        )
        val instant = "2027-01-02T18:00:00Z"
        val timed = PhoneEvents.Event(
            1, millis(instant), millis("2027-01-02T19:00:00Z"), false, "Phone appointment", 0, "work", null,
        )
        val allDay = PhoneEvents.Event(
            2, millis("2027-01-02T00:00:00Z"), millis("2027-01-03T00:00:00Z"), true, "All day", 0, "work", null,
        )
        val day = LocalDate.of(2027, 1, 2)
        val result = project(current, instant, day) { start, until ->
            assertEquals(millis("2027-01-02T08:00:00Z"), start)
            assertEquals(millis("2027-01-03T08:00:00Z"), until)
            listOf(timed, allDay.copy(calendar = "hidden"), allDay)
        }
        val items = result.runs.single().items
        assertEquals(listOf("All day", "Phone appointment", "Task 1", "Task 2"), items.map { it.title })
        assertTrue(items[2].late)
        assertFalse(items[3].late)
        assertEquals(millis("2027-01-02T18:30:00Z"), result.nextLate)
    }

    private fun project(
        snapshot: WidgetSnapshot,
        now: String,
        day: LocalDate? = null,
        showDone: Boolean = true,
        leaving: Set<WidgetTaskKey> = emptySet(),
        events: (Long, Long) -> List<PhoneEvents.Event> = { _, _ -> emptyList() },
    ): WidgetAgenda.Projection {
        val clock = Calendar.getInstance(TimeZone.getTimeZone("America/Los_Angeles"))
            .apply { timeInMillis = millis(now) }
        return WidgetAgenda.project(snapshot, clock, day, showDone, leaving, events)
    }

    private fun millis(instant: String) = Instant.parse(instant).toEpochMilli()

    private fun snapshot(vararg rows: String, events: String = "") =
        WidgetSnapshot("""{"lang":"en","extra":"kept","tasks":[${rows.joinToString()}]$events}""")

    private fun row(
        id: Long,
        day: String?,
        minute: Int? = null,
        occurrence: String? = null,
        done: Boolean = false,
    ): String = JSONObject().apply {
        put("id", id)
        put("title", "Task $id")
        put("day", day ?: JSONObject.NULL)
        put("time", minute ?: JSONObject.NULL)
        put("done", done)
        put("colour", 4291599935)
        if (occurrence != null) put("occurrence", occurrence)
    }.toString()
}
