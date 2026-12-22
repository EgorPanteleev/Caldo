package com.igor.caldo

import android.app.Activity
import android.content.Intent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal class WidgetLaunchChannel(private val activity: Activity) {
    private var channel: MethodChannel? = null

    fun listen(messenger: BinaryMessenger) {
        // The request the app was started with is asked for once Dart is
        // ready to act on it; one made while it is open is sent straight on.
        channel = MethodChannel(messenger, "caldo/widget")
            .apply {
                setMethodCallHandler { call, result ->
                    if (call.method == "take") {
                        val intent = activity.intent
                        result.success(launchRequest(intent))
                        intent.removeExtra(TodayWidget.EXTRA_OPEN_TASK)
                        intent.removeExtra(TodayWidget.EXTRA_NEW_TASK)
                        intent.removeExtra(TodayWidget.EXTRA_NEW_DAY)
                        intent.removeExtra(TodayWidget.EXTRA_OPEN_TAB)
                        intent.removeExtra(Push.EXTRA_OPEN_CHAT)
                        intent.data = null
                    } else {
                        result.notImplemented()
                    }
                }
            }
    }

    fun open(intent: Intent) {
        launchRequest(intent)?.let { channel?.invokeMethod("open", it) }
    }

    /**
     * What a tap on the widget asked for: a task's form (its id), the form
     * for a new one (no id), or nothing beyond the app itself (null). Or an
     * invite link followed, caldo://invite/<code>, or a chat's notification
     * tapped (Push).
     */
    private fun launchRequest(intent: Intent?): Map<String, Any?>? {
        intent ?: return null
        val link = intent.data
        if (intent.action == Intent.ACTION_VIEW && link?.scheme == "caldo" && link.host == "invite") {
            return link.lastPathSegment?.let { mapOf("invite" to it) }
        }
        intent.getStringExtra(Push.EXTRA_OPEN_CHAT)?.let { return mapOf("chat" to it) }
        intent.getStringExtra(TodayWidget.EXTRA_OPEN_TAB)?.let { return mapOf("tab" to it) }
        if (intent.getBooleanExtra(TodayWidget.EXTRA_NEW_TASK, false)) {
            return mapOf("task" to null, "day" to intent.getStringExtra(TodayWidget.EXTRA_NEW_DAY))
        }
        val id = intent.getLongExtra(TodayWidget.EXTRA_OPEN_TASK, -1)
        return if (id >= 0) mapOf("task" to id) else null
    }
}
