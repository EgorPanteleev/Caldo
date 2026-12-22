package com.igor.caldo

import org.json.JSONObject
import java.text.SimpleDateFormat
import java.time.LocalDate
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/** Schedule and Calendar runs from a saved widget snapshot at a given instant. */
internal object WidgetAgenda {
    enum class Badge { OVERDUE, TODAY, TOMORROW, UNDATED }

    data class Heading(val badge: Badge?, val day: String?)

    /**
     * A run: its heading, whether to show an empty Today note, and its
     * cards. [key] is the run's own, the same from one drawing to the next,
     * so the launcher keeps the views it had for it.
     */
    data class Run(
        val key: Long,
        val heading: Heading?,
        val emptyToday: Boolean = false,
        val items: List<Item>,
    )

    data class Item(
        val id: Long,
        val title: String,
        val minute: Int?,
        /** Where a task with a length ends, in minutes from midnight. */
        val end: Int?,
        val done: Boolean,
        val colour: Int,
        /** Its time written in red, as the app writes an overdue task's. */
        val late: Boolean,
        val undated: Boolean = false,
        val occurrence: String? = null,
        /** Set for an event from the phone's calendars, which is no task. */
        val event: PhoneEvents.Event? = null,
    ) {
        val taskKey get() = WidgetTaskKey(id, occurrence)
    }

    data class Projection(val runs: List<Run>, val nextLate: Long?, val today: String)

    fun project(
        snapshot: WidgetSnapshot,
        now: Calendar,
        calendarDay: LocalDate?,
        showDone: Boolean,
        leaving: Set<WidgetTaskKey>,
        readEvents: (Long, Long) -> List<PhoneEvents.Event>,
    ): Projection {
        val iso = SimpleDateFormat("yyyy-MM-dd", Locale.US).apply { timeZone = now.timeZone }
        var nextLate: Long? = null
        val today = iso.format(now.time)
        val pickedDay = calendarDay?.toString()
        val minuteNow = now.get(Calendar.HOUR_OF_DAY) * 60 + now.get(Calendar.MINUTE)
        val tomorrow = iso.format(
            (now.clone() as Calendar).apply { add(Calendar.DAY_OF_MONTH, 1) }.time,
        )

        // Worked out against today as it is now, not as it was when the copy
        // was written: a copy from last night has yesterday's open tasks in
        // what is this morning's backlog.
        val overdue = mutableListOf<Item>()
        val undated = mutableListOf<Item>()
        val days = linkedMapOf<String, MutableList<Item>>()
        for (task in snapshot.tasks()) {
            val day = if (task.isNull("day")) null else task.getString("day")
            val minute = if (task.isNull("time")) null else task.getInt("time")
            val done = task.getBoolean("done")
            if (!done && day == today && minute != null && minute > minuteNow) {
                val due = (now.clone() as Calendar).apply {
                    set(Calendar.HOUR_OF_DAY, minute / 60)
                    set(Calendar.MINUTE, minute % 60)
                    set(Calendar.SECOND, 0)
                    set(Calendar.MILLISECOND, 0)
                }.timeInMillis
                nextLate = minOf(nextLate ?: due, due)
            }
            if (pickedDay != null && day != pickedDay) continue
            val item = Item(
                id = task.getLong("id"),
                title = task.getString("title"),
                minute = minute,
                end = if (task.isNull("end")) null else task.optInt("end"),
                done = done,
                occurrence = task.widgetOccurrence(),
                colour = task.getLong("colour").toInt(),
                // `Task.isOverdue`: an earlier day, or a time today gone by —
                // by the app's reckoning from the minute it is due, not the
                // one after.
                late = !done && day != null &&
                    (day < today || (day == today && minute != null && minute <= minuteNow)),
                undated = day == null,
            )
            when {
                // Shown while fading out of the run, though by then done.
                pickedDay == null && day != null && day < today ->
                    if (!item.done || item.taskKey in leaving) overdue.add(item)
                item.done && !showDone && item.taskKey !in leaving -> {}
                day == null -> undated.add(item)
                else -> days.getOrPut(day) { mutableListOf() }.add(item)
            }
        }

        // A day's events go ahead of its tasks, as Schedule puts them, and a
        // day with only events on it has a run of its own.
        val events = eventsByDay(snapshot.events, now, iso, pickedDay ?: today, pickedDay != null, readEvents)
        val all = (days.keys + events.keys).toSortedSet().associateWith {
            events[it].orEmpty() + days[it].orEmpty()
        }

        if (pickedDay != null) {
            val items = all[pickedDay].orEmpty()
            val runs = if (items.isEmpty()) emptyList() else listOf(Run(0, null, items = items.take(MOST)))
            return Projection(runs, nextLate, today)
        }

        val runs = buildList {
            if (overdue.isNotEmpty()) {
                add(Run(0, Heading(Badge.OVERDUE, null), items = overdue))
            }
            // Keep an empty Today heading when an earlier or later dated run is shown.
            if (today !in all && (overdue.isNotEmpty() || all.isNotEmpty())) {
                add(Run(dayKey(today), Heading(Badge.TODAY, today), emptyToday = true, items = emptyList()))
            }
            for ((day, items) in all) {
                val badge = when (day) {
                    today -> Badge.TODAY
                    tomorrow -> Badge.TOMORROW
                    else -> null
                }
                add(Run(dayKey(day), Heading(badge, day), items = items))
            }
            if (undated.isNotEmpty()) {
                add(Run(1, Heading(Badge.UNDATED, null), items = undated))
            }
        }
        return Projection(trimmed(runs), nextLate, today)
    }

    private fun dayKey(day: String) = day.replace("-", "").toLong()

    /**
     * The phone's events for today and the agenda's days after it, by day,
     * all-day ones first and then by when they start. Read here, as the
     * widget is drawn, rather than from the copy: they change in other apps,
     * and the copy only changes when Caldo does. The copy says whether they
     * are wanted, and which calendars are left out ([wanted]).
     *
     * An all-day event is on every day it covers; a timed one on the day it
     * starts, with its end written only when it ends that day.
     */
    private fun eventsByDay(
        wanted: JSONObject?,
        now: Calendar,
        iso: SimpleDateFormat,
        today: String,
        selectedDay: Boolean,
        readEvents: (Long, Long) -> List<PhoneEvents.Event>,
    ): Map<String, List<Item>> {
        if (wanted == null || !wanted.optBoolean("on")) return emptyMap()
        val hidden = wanted.optJSONArray("hidden")
            ?.let { list -> (0 until list.length()).map { list.getString(it) }.toSet() }
            .orEmpty()
        val start = iso.parse(today)!!.time
        val to = (now.clone() as Calendar).apply {
            timeInMillis = start
            add(Calendar.DAY_OF_MONTH, if (selectedDay) 1 else DAYS)
        }.timeInMillis
        // All-day events are stored at midnight UTC on their dates, which is
        // the day before somewhere west of Greenwich: read off in UTC.
        val utc = SimpleDateFormat("yyyy-MM-dd", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }
        val firstCivil = utc.parse(today)!!.time
        val afterLastCivil = utc.parse(iso.format(Date(to)))!!.time
        val byDay = sortedMapOf<String, MutableList<Item>>()
        fun put(day: String, item: Item) = byDay.getOrPut(day) { mutableListOf() }.add(item)
        for (event in readEvents(start, to)) {
            if (event.calendar in hidden) continue
            if (event.allDay) {
                var at = maxOf(event.begin, firstCivil)
                val end = minOf(event.end, afterLastCivil)
                while (at < end) {
                    val day = utc.format(Date(at))
                    put(day, eventItem(event, day, null, null))
                    at += DAY_MS
                }
                continue
            }
            if (event.begin < start || event.begin >= to) continue
            val from = (now.clone() as Calendar).apply { timeInMillis = event.begin }
            val until = (now.clone() as Calendar).apply { timeInMillis = event.end }
            val day = iso.format(from.time)
            fun minute(at: Calendar) = at.get(Calendar.HOUR_OF_DAY) * 60 + at.get(Calendar.MINUTE)
            val sameDay = iso.format(until.time) == day
            put(day, eventItem(event, day, minute(from), if (sameDay) minute(until) else null))
        }
        for (items in byDay.values) items.sortBy { it.minute ?: -1 }
        return byDay
    }

    private fun eventItem(event: PhoneEvents.Event, day: String, minute: Int?, end: Int?) = Item(
        // Kept clear of the tasks' ids and the headings' negative keys, and
        // one for each day an event is on.
        id = EVENT_KEYS + (event.id % 100_000) * 1_000 + day.replace("-", "").toLong() % 1_000,
        title = event.title,
        minute = minute,
        end = end,
        done = false,
        colour = event.colour,
        late = false,
        event = event,
    )

    /**
     * The runs cut down to [MOST] cards: the list scrolls them, but it is
     * one row, and every card in it is sent to the launcher whole each time
     * the widget is drawn.
     */
    private fun trimmed(runs: List<Run>): List<Run> {
        var left = MOST
        return buildList {
            for (run in runs) {
                if (left <= 0) break
                add(run.copy(items = run.items.take(left)))
                left -= run.items.size
            }
        }
    }

    private const val MOST = 60

    /** How many days past today events are read for: the agenda's. */
    private const val DAYS = 31
    private const val DAY_MS = 24 * 60 * 60 * 1000L

    /** Where events' keys start, clear of any task's id. */
    private const val EVENT_KEYS = 1_000_000_000L
}
