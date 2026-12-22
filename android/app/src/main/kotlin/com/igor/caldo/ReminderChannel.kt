package com.igor.caldo

import android.app.Activity
import android.app.NotificationManager
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal class ReminderChannel(
    private val activity: Activity,
    private val covered: () -> Boolean,
) {
    fun listen(messenger: BinaryMessenger) {
        MethodChannel(messenger, "caldo/reminder").setMethodCallHandler { call, result ->
            when (call.method) {
                "covered" -> result.success(covered())
                "canFullScreen" -> result.success(canFullScreen())
                "allowFullScreen" -> result.success(allowFullScreen())
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Whether a reminder may take the screen. Android 14 made it a
     * permission the user can take away, and some phones' own builds of it
     * start with it taken; before that it was always allowed.
     */
    private fun canFullScreen(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE ||
            activity.getSystemService(NotificationManager::class.java)
                ?.canUseFullScreenIntent() != false

    /** Opens the page where Caldo is allowed to take the screen. */
    private fun allowFullScreen(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return false
        return try {
            activity.startActivity(
                Intent(
                    Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT,
                    Uri.parse("package:${activity.packageName}"),
                ),
            )
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }
}
