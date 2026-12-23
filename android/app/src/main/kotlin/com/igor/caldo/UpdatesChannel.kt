package com.igor.caldo

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

internal class UpdatesChannel(private val activity: Activity) {
    private var channel: MethodChannel? = null
    private var updateRequested: Map<String, String>? = null

    fun readLaunch(intent: Intent) {
        updateRequested = UpdateNotice.request(intent)
    }

    fun open(intent: Intent): Boolean {
        updateRequested = UpdateNotice.request(intent) ?: return false
        channel?.invokeMethod("updateRequested", null)
        return true
    }

    fun refused() {
        channel?.invokeMethod("refused", null)
    }

    fun listen(messenger: BinaryMessenger) {
        UpdateDownload.listen(activity.applicationContext, messenger)
        channel = MethodChannel(messenger, "caldo/updates").also {
            it.setMethodCallHandler(::call)
        }
    }

    private fun call(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "info" -> result.success(UpdateNotice.info(activity.applicationContext))
            "updateNotice" -> {
                UpdateNotice.publish(activity.applicationContext, call.arguments as Map<*, *>)
                result.success(null)
            }
            "takeUpdateAction" -> {
                val requested = updateRequested
                updateRequested = null
                if (UpdateNotice.request(activity.intent) != null) {
                    activity.intent.setComponent(ComponentName(activity, MainActivity::class.java))
                }
                result.success(requested)
            }
            // A web page in the browser: an agent account's sign-in.
            "open" -> result.success(
                try {
                    activity.startActivity(
                        Intent(Intent.ACTION_VIEW, Uri.parse(call.argument<String>("url")))
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    )
                    true
                } catch (e: ActivityNotFoundException) {
                    false
                },
            )
            "install" -> install(
                call.argument<String>("path")!!,
                call.argument<Map<String, String>>("words") ?: emptyMap(),
                result,
            )
            else -> result.notImplemented()
        }
    }

    /**
     * Installs a downloaded APK over this one ([SelfUpdate]). Android lets
     * an app do that only once the user has said it may install apps; until
     * then the settings page for exactly that is opened instead, and Dart is
     * told so it can say why nothing was installed. The copy into the
     * session is twenty to sixty megabytes, so it is made off this thread.
     */
    private fun install(path: String, words: Map<String, String>, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !activity.packageManager.canRequestPackageInstalls()
        ) {
            activity.startActivity(
                Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${activity.packageName}"),
                ),
            )
            result.success("needs-permission")
            return
        }
        Thread {
            val outcome = runCatching { SelfUpdate.install(activity.applicationContext, File(path), words) }
            activity.runOnUiThread {
                outcome.fold(
                    { result.success("started") },
                    { result.error("install", it.message, null) },
                )
            }
        }.start()
    }
}
