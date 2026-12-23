package com.igor.caldo

import android.content.Context
import androidx.core.app.NotificationManagerCompat
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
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
        if (UpdateNotice.streamEnabled(context)) return@withContext Result.success()
        if (!NotificationManagerCompat.from(context).areNotificationsEnabled()) {
            return@withContext Result.success()
        }
        val notice = suspendCancellableCoroutine<Map<*, *>?> { waiting ->
            Headless.call(context, "updateNotice", UpdateNotice.info(context), 9 * 60_000L) { answer ->
                if (waiting.isActive) waiting.resume(answer as? Map<*, *>)
            }
        } ?: return@withContext Result.retry()
        UpdateNotice.publish(context, notice)
        Result.success()
    }

    companion object {
        private const val NAME = "caldo-update-check"

        fun retire(context: Context) {
            WorkManager.getInstance(context).cancelUniqueWork(NAME)
        }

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
    }
}
