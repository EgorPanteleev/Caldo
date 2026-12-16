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
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import java.io.File
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext

/** Looks for releases while Caldo is closed, independently of account sync. */
class UpdateCheck(context: Context, params: WorkerParameters) :
    CoroutineWorker(context, params) {

    override suspend fun doWork(): Result = withContext(Dispatchers.Main) {
        val context = applicationContext
        if (!NotificationManagerCompat.from(context).areNotificationsEnabled()) {
            return@withContext Result.success()
        }
        val notice = suspendCancellableCoroutine<Map<*, *>?> { waiting ->
            Headless.call(context, "updateNotice", info(context), 9 * 60_000L) { answer ->
                if (waiting.isActive) waiting.resume(answer as? Map<*, *>)
            }
        } ?: return@withContext Result.retry()
        publish(context, notice)
        Result.success()
    }

    companion object {
        private const val ACTION_ALIAS = "com.igor.caldo.UpdateAction"
        private const val NAME = "caldo-update-check"
        private const val NOTICE_ID = 1
        private const val LAST_VERSION = "version"
        // A tag keeps the notice out of the id space used by task reminders.
        private const val NOTICE_TAG = "caldo-update-available"

        fun keep(context: Context) {
            val request = PeriodicWorkRequestBuilder<UpdateCheck>(12, TimeUnit.HOURS)
                // The app checks on launch, so the first periodic look can wait.
                .setInitialDelay(12, TimeUnit.HOURS)
                .setConstraints(
                    Constraints.Builder()
                        .setRequiredNetworkType(NetworkType.CONNECTED)
                        .build(),
                )
                .build()
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                NAME,
                ExistingPeriodicWorkPolicy.KEEP,
                request,
            )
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

        fun requested(intent: Intent): Boolean = intent.component?.className == ACTION_ALIAS

        /** Both engines publish here on the main thread, so a release only rings once. */
        fun publish(context: Context, notice: Map<*, *>) {
            val version = notice["version"] as? String
            if (version == null) {
                clear(context)
                return
            }
            val prefs = context.getSharedPreferences(NAME, Context.MODE_PRIVATE)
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
            val action = Intent()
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
}
