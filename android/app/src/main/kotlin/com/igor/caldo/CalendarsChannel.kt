package com.igor.caldo

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.pm.PackageManager
import android.provider.CalendarContract
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal class CalendarsChannel(private val activity: Activity) {
    private val permission = CalendarPermission(::canReadCalendars) {
        activity.requestPermissions(arrayOf(Manifest.permission.READ_CALENDAR), ASK_CALENDARS)
    }

    fun listen(messenger: BinaryMessenger) {
        MethodChannel(messenger, "caldo/calendars").setMethodCallHandler(::calendarCall)
    }

    fun permissionAnswered(requestCode: Int, granted: Boolean) {
        if (requestCode == ASK_CALENDARS) permission.answered(granted)
    }

    private fun canReadCalendars() =
        activity.checkSelfPermission(Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED

    /**
     * The phone's own calendars, read and never written: the events in them
     * are shown beside the tasks the way public holidays are. Everything is
     * read off the main thread — a busy calendar is not instant — and
     * answered back on it.
     */
    private fun calendarCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "permitted" -> result.success(canReadCalendars())
            "ask" -> permission.ask { result.success(it) }
            "calendars" -> readOffMain(result) { calendars() }
            "events" -> {
                val from = call.argument<Number>("from")!!.toLong()
                val to = call.argument<Number>("to")!!.toLong()
                readOffMain(result) { events(from, to) }
            }
            "open" -> result.success(
                openEvent(
                    call.argument<Number>("id")!!.toLong(),
                    call.argument<Number>("begin")!!.toLong(),
                    call.argument<Number>("end")!!.toLong(),
                ),
            )
            else -> result.notImplemented()
        }
    }

    /** Runs [read] on a thread of its own; nothing at all if not allowed. */
    private fun readOffMain(result: MethodChannel.Result, read: () -> Any) {
        if (!canReadCalendars()) {
            result.success(emptyList<Any>())
            return
        }
        Thread {
            val answer = try {
                read()
            } catch (_: SecurityException) {
                emptyList<Any>()
            }
            activity.runOnUiThread { result.success(answer) }
        }.start()
    }

    private fun calendars(): List<Map<String, Any?>> {
        val columns = arrayOf(
            CalendarContract.Calendars._ID,
            CalendarContract.Calendars.CALENDAR_DISPLAY_NAME,
            CalendarContract.Calendars.ACCOUNT_NAME,
            CalendarContract.Calendars.CALENDAR_COLOR,
        )
        val found = mutableListOf<Map<String, Any?>>()
        activity.contentResolver.query(
            CalendarContract.Calendars.CONTENT_URI,
            columns,
            "${CalendarContract.Calendars.VISIBLE} = 1",
            null,
            "${CalendarContract.Calendars.ACCOUNT_NAME}, " +
                CalendarContract.Calendars.CALENDAR_DISPLAY_NAME,
        )?.use { c ->
            while (c.moveToNext()) {
                found.add(
                    mapOf(
                        "id" to c.getLong(0).toString(),
                        "name" to c.getString(1),
                        "account" to c.getString(2),
                        "colour" to c.getInt(3),
                    ),
                )
            }
        }
        return found
    }

    /** Every event between [from] and [to], as Dart reads them. */
    private fun events(from: Long, to: Long): List<Map<String, Any?>> =
        PhoneEvents.between(activity, from, to).map {
            mapOf(
                "id" to it.id,
                "begin" to it.begin,
                "end" to it.end,
                "allDay" to it.allDay,
                "title" to it.title,
                "colour" to it.colour,
                "calendar" to it.calendar,
                "calendarName" to it.calendarName,
            )
        }

    /** Shows an event in whichever app keeps the calendar. */
    private fun openEvent(id: Long, begin: Long, end: Long): Boolean = try {
        activity.startActivity(PhoneEvents.view(id, begin, end))
        true
    } catch (_: ActivityNotFoundException) {
        false
    }

    private companion object {
        const val ASK_CALENDARS = 7
    }
}

/** A renewed request hands the old caller its answer before retaining the new one. */
internal class CalendarPermission(
    private val permitted: () -> Boolean,
    private val request: () -> Unit,
) {
    private var pending: ((Boolean) -> Unit)? = null

    fun ask(answer: (Boolean) -> Unit) {
        if (permitted()) {
            answer(true)
        } else {
            pending?.invoke(false)
            pending = answer
            request()
        }
    }

    fun answered(granted: Boolean) {
        pending?.invoke(granted)
        pending = null
    }
}
