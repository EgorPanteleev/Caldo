package com.igor.caldo

import android.app.DownloadManager
import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.io.IOException

/** The system owns the transfer. Only a completed APK goes to SelfUpdate. */
object UpdateDownload {
    private const val PREFS = "caldo_update_download"
    private const val ID = "id"
    private const val UPDATE = "update"
    private const val VERSION = "version"
    private val versionPattern = Regex("[0-9]+(\\.[0-9]+)*(\\+[0-9]+)?")

    fun listen(context: Context, messenger: BinaryMessenger) {
        // Queries and the copy out of DownloadManager's cache can block.
        MethodChannel(
            messenger, "caldo/update-download", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "current" -> result.success(prefs(context).getString(UPDATE, null))
                    "begin" -> result.success(begin(
                        context, call.argument<String>(VERSION)!!,
                        call.argument<String>("url")!!, call.argument<String>(UPDATE)!!,
                    ))
                    "status" -> result.success(status(context))
                    "clear" -> {
                        clear(context)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("update-download", error.message, null)
            }
        }
    }

    private fun manager(context: Context) = context.getSystemService(DownloadManager::class.java)
        ?: error("Android DownloadManager is unavailable")

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun apk(context: Context, version: String): File {
        require(versionPattern.matches(version))
        return File(context.cacheDir, "updates/Caldo-$version.apk")
    }

    // A cached APK can be reused after Cancel or granting install permission.
    @Suppress("DEPRECATION")
    private fun begin(context: Context, version: String, url: String, update: String): String? {
        val file = apk(context, version)
        if (prefs(context).getString(UPDATE, null) == update) return null
        clear(context)
        if (file.isFile) return file.absolutePath
        file.parentFile?.listFiles()?.forEach { it.delete() }
        val uri = Uri.parse(url)
        require(uri.scheme == "https" && !uri.host.isNullOrEmpty())
        val id = manager(context).enqueue(
            DownloadManager.Request(uri)
                .setNotificationVisibility(DownloadManager.Request.VISIBILITY_HIDDEN)
                .setVisibleInDownloadsUi(false),
        )
        if (id < 0 || !prefs(context).edit()
                .putLong(ID, id).putString(UPDATE, update).putString(VERSION, version).commit()
        ) {
            if (id >= 0) manager(context).remove(id)
            throw IOException("Could not save update download")
        }
        return null
    }

    private fun status(context: Context): Map<String, Any> {
        val prefs = prefs(context)
        val id = prefs.getLong(ID, -1)
        val downloads = manager(context)
        val query = DownloadManager.Query().setFilterById(id)
        downloads.query(query)?.use { row ->
            if (row.moveToFirst()) {
                fun column(name: String) = row.getLong(row.getColumnIndexOrThrow(name))
                val total = column(DownloadManager.COLUMN_TOTAL_SIZE_BYTES)
                when (column(DownloadManager.COLUMN_STATUS).toInt()) {
                    DownloadManager.STATUS_SUCCESSFUL -> {
                        val file = apk(context, prefs.getString(VERSION, "")!!)
                        if (!file.isFile) stage(downloads, id, file, total)
                        return mapOf("path" to file.absolutePath)
                    }
                    DownloadManager.STATUS_PENDING, DownloadManager.STATUS_RUNNING,
                    DownloadManager.STATUS_PAUSED -> {
                        val received = column(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR)
                        val progress = if (total > 0) {
                            (received.toDouble() / total).coerceIn(0.0, 1.0)
                        } else {
                            0.0
                        }
                        return mapOf("progress" to progress)
                    }
                }
            }
        }
        clear(context)
        throw IOException("Android could not download the update")
    }

    private fun stage(downloads: DownloadManager, id: Long, file: File, total: Long) {
        val partial = File("${file.path}.part")
        file.parentFile?.mkdirs()
        try {
            val copied = ParcelFileDescriptor.AutoCloseInputStream(downloads.openDownloadedFile(id))
                .use { input -> partial.outputStream().use { input.copyTo(it) } }
            if (copied == 0L || (total >= 0 && copied != total) || !partial.renameTo(file)) {
                throw IOException("Could not stage completed update")
            }
        } finally {
            partial.delete()
        }
    }

    private fun clear(context: Context) {
        val prefs = prefs(context)
        val id = prefs.getLong(ID, -1)
        if (id >= 0) {
            manager(context).remove(id)
            prefs.edit().clear().commit()
        }
    }
}
