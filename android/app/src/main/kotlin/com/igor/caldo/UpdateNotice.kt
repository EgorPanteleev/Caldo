package com.igor.caldo

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import java.io.File

/** Posts one notification per release, whether pushed or received on the stream. */
internal object UpdateNotice {
    private const val ACTION_ALIAS = "com.igor.caldo.UpdateAction"
    private const val RELEASE_ACTION = "$ACTION_ALIAS."
    private const val NAME = "caldo-update-check"
    private const val NOTICE_ID = 1
    private const val LAST_VERSION = "version"
    private const val NOTICE_TAG = "caldo-update-available"
    private const val VERSION_MARK = "{release}"
    private val versionPattern = Regex("""[0-9]{1,9}(\.[0-9]{1,9})*(\+[0-9]+)?""")
    private val labels = listOf("titleTemplate", "ready", "channel", "action")

    fun streamEnabled(context: Context): Boolean =
        context.resources.getBoolean(R.bool.release_announcements_enabled)

    /** Push payloads announce versions. The stream supplies the install metadata. */
    fun receive(context: Context, data: Map<String, String>) {
        if (!streamEnabled(context)) return
        val installed = info(context)
        val version = forDevice(
            data,
            installed.getValue("abi").toString(),
            installed.getValue("version").toString(),
        ) ?: return
        val prefs = context.getSharedPreferences(NAME, Context.MODE_PRIVATE)
        val last = prefs.getString(LAST_VERSION, null)
        if (last != null && !newer(version, last)) return
        val title = prefs.getString("titleTemplate", "Caldo $VERSION_MARK is out").orEmpty()
        publish(context, mapOf(
            "version" to version,
            "title" to title.replace(VERSION_MARK, version),
            "text" to prefs.getString("ready", "An update is ready."),
            "channel" to prefs.getString("channel", "Updates"),
            "action" to prefs.getString("action", "Update"),
        ))
    }

    internal fun forDevice(data: Map<String, String>, abi: String, installed: String): String? {
        val field = when (abi) {
            "arm64-v8a" -> "arm64"
            "armeabi-v7a" -> "armv7"
            else -> "universal"
        }
        return data[field]?.takeIf { newer(it, installed) }
    }

    private fun newer(candidate: String, installed: String): Boolean {
        if (!versionPattern.matches(candidate) || !versionPattern.matches(installed)) return false
        val a = candidate.substringBefore('+').split('.').map(String::toInt)
        val b = installed.substringBefore('+').split('.').map(String::toInt)
        for (i in 0 until maxOf(a.size, b.size)) {
            val left = a.getOrElse(i) { 0 }
            val right = b.getOrElse(i) { 0 }
            if (left != right) return left > right
        }
        return false
    }

    fun info(context: Context): Map<String, Any> {
        val version = context.packageManager.getPackageInfo(context.packageName, 0).versionName
        return mapOf(
            "version" to (version ?: ""),
            "abi" to (Build.SUPPORTED_ABIS.firstOrNull() ?: ""),
            "dir" to File(context.cacheDir, "updates").absolutePath,
        )
    }

    fun clear(context: Context) {
        NotificationManagerCompat.from(context).cancel(NOTICE_TAG, NOTICE_ID)
    }

    fun request(intent: Intent): Map<String, String>? {
        if (intent.component?.className != ACTION_ALIAS) return null
        val version = intent.action?.takeIf { it.startsWith(RELEASE_ACTION) }
            ?.removePrefix(RELEASE_ACTION)
        return if (version.isNullOrEmpty()) emptyMap() else mapOf("version" to version)
    }

    /** Both delivery paths publish on the main thread so a release only rings once. */
    fun publish(context: Context, notice: Map<*, *>) {
        val prefs = context.getSharedPreferences(NAME, Context.MODE_PRIVATE)
        val settings = prefs.edit()
        for (label in labels) {
            (notice[label] as? String)?.let { settings.putString(label, it) }
        }
        settings.apply()
        val version = notice["version"] as? String
        if (version == null) {
            clear(context)
            return
        }
        val notifications = NotificationManagerCompat.from(context)
        if (!notifications.areNotificationsEnabled() ||
            prefs.getString(LAST_VERSION, null) == version
        ) return
        val channel = notice["channel"] as? String ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            manager.createNotificationChannel(
                NotificationChannel(
                    SelfUpdate.CHANNEL_ID, channel, NotificationManager.IMPORTANCE_HIGH,
                ),
            )
            if (manager.getNotificationChannel(SelfUpdate.CHANNEL_ID)
                    ?.importance == NotificationManager.IMPORTANCE_NONE
            ) return
        }
        val open = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        // Give each release its own PendingIntent identity so a replacement
        // notification cannot change the version carried by an earlier tap.
        val action = Intent("$RELEASE_ACTION$version")
            .setComponent(ComponentName(context, ACTION_ALIAS))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val notification = NotificationCompat.Builder(context, SelfUpdate.CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(notice["title"] as? String)
            .setContentText(notice["text"] as? String)
            .setContentIntent(PendingIntent.getActivity(context, 0, open, flags))
            .addAction(
                0, notice["action"] as? String, PendingIntent.getActivity(context, 0, action, flags),
            )
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .build()
        try {
            notifications.notify(NOTICE_TAG, NOTICE_ID, notification)
            prefs.edit().putString(LAST_VERSION, version).apply()
        } catch (_: SecurityException) {
            // Permission can be revoked between checking and posting.
        }
    }
}
