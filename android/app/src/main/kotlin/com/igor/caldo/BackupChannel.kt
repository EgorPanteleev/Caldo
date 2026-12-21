package com.igor.caldo

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.InputStream
import java.io.OutputStream

/** Holds a single document picker result until Android returns it. */
internal class BackupChannel(private val activity: Activity) {
    private data class Pending(val result: MethodChannel.Result, val path: String?)

    private var pending: Pending? = null

    fun listen(messenger: BinaryMessenger) {
        MethodChannel(messenger, "caldo/backup").setMethodCallHandler(::call)
    }

    private fun call(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "cache" -> result.success(activity.cacheDir.path)
            "save" -> {
                pick(
                    Intent(Intent.ACTION_CREATE_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("application/octet-stream")
                        .putExtra(Intent.EXTRA_TITLE, call.argument<String>("name")),
                    SAVE_BACKUP,
                    result,
                    path = call.argument<String>("path")!!,
                )
            }
            // Both legacy JSON and bundles are copied as documents.
            "open" -> {
                pick(
                    Intent(Intent.ACTION_OPEN_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("*/*"),
                    OPEN_BACKUP,
                    result,
                    path = call.argument<String>("path")!!,
                )
            }
            // A folder for the automatic backups, kept for good:
            // they are written with nobody there to pick a file.
            "folder" -> pick(
                Intent(Intent.ACTION_OPEN_DOCUMENT_TREE),
                PICK_FOLDER,
                result,
            )
            "write" -> {
                val folder = Uri.parse(call.argument<String>("folder")!!)
                val name = call.argument<String>("name")!!
                val prefix = call.argument<String>("prefix")!!
                val text = call.argument<String>("text")!!
                val keep = call.argument<Int>("keep")!!
                Thread {
                    val failure = try {
                        writeInto(folder, name, prefix, text, keep)
                        null
                    } catch (e: Exception) {
                        e
                    }
                    activity.runOnUiThread {
                        if (failure != null) {
                            result.error("io", failure.message, null)
                        } else {
                            result.success(true)
                        }
                    }
                }.start()
            }
            else -> result.notImplemented()
        }
    }

    /**
     * A backup is a file the user keeps somewhere else, chosen in Android's
     * own picker, which can hand over a document on Drive as readily as one
     * in Downloads and needs no storage permission. Answered with null when
     * the picker is backed out of.
     */
    @Suppress("DEPRECATION")
    private fun pick(
        intent: Intent,
        code: Int,
        result: MethodChannel.Result,
        path: String? = null,
    ) {
        // A second picker cannot take ownership of the first one's document.
        if (pending != null) {
            result.success(null)
            return
        }
        pending = Pending(result, path)
        try {
            activity.startActivityForResult(intent, code)
        } catch (_: ActivityNotFoundException) {
            pending = null
            result.success(null)
        }
    }

    fun answered(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != SAVE_BACKUP && requestCode != OPEN_BACKUP &&
            requestCode != PICK_FOLDER
        ) {
            return
        }
        val (result, path) = pending ?: return
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return
        }
        if (requestCode == PICK_FOLDER) {
            result.success(keepFolder(uri))
            return
        }
        // Off the main thread: the document may be on Drive.
        Thread {
            val answer: Any? = try {
                val copy = File(checkNotNull(path))
                if (requestCode == SAVE_BACKUP) {
                    // "wt" truncates the previous contents on providers
                    // where "w" leaves trailing bytes.
                    copy.inputStream().use { input ->
                        activity.contentResolver.openOutputStream(uri, "wt")!!.use { input.copyTo(it) }
                    }
                } else {
                    activity.contentResolver.openInputStream(uri)!!.use { input ->
                        copyBackup(input, copy::outputStream)
                    }
                }
                true
            } catch (e: Exception) {
                e
            }
            activity.runOnUiThread {
                if (answer is Exception) {
                    result.error("io", answer.message, null)
                } else {
                    result.success(answer)
                }
            }
        }.start()
    }

    /**
     * Holds on to [tree] across restarts and lets go of any folder held
     * before it, since only one is written into. Answered with the folder's
     * address and the name it goes by, for Settings to show.
     */
    private fun keepFolder(tree: Uri): Map<String, String>? {
        val both = Intent.FLAG_GRANT_READ_URI_PERMISSION or
            Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        try {
            activity.contentResolver.takePersistableUriPermission(tree, both)
        } catch (_: SecurityException) {
            return null
        }
        for (held in activity.contentResolver.persistedUriPermissions) {
            if (held.uri != tree && DocumentsContract.isTreeUri(held.uri)) {
                activity.contentResolver.releasePersistableUriPermission(held.uri, both)
            }
        }
        val folder = DocumentsContract.buildDocumentUriUsingTree(
            tree,
            DocumentsContract.getTreeDocumentId(tree),
        )
        val name = activity.contentResolver.query(
            folder,
            arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
            null,
            null,
            null,
        )?.use { if (it.moveToFirst()) it.getString(0) else null }
        return mapOf("uri" to tree.toString(), "name" to (name ?: tree.lastPathSegment ?: ""))
    }

    /**
     * Writes [text] into [tree] as [name], over a file of that name if there
     * is one, and then deletes all but the latest [keep] files starting with
     * [prefix]. The names carry the date, so the latest sort last; files of
     * any other name are the user's and are left alone.
     */
    private fun writeInto(tree: Uri, name: String, prefix: String, text: String, keep: Int) {
        val id = DocumentsContract.getTreeDocumentId(tree)
        val ours = sortedMapOf<String, Uri>()
        activity.contentResolver.query(
            DocumentsContract.buildChildDocumentsUriUsingTree(tree, id),
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            ),
            null,
            null,
            null,
        )?.use {
            while (it.moveToNext()) {
                val child = it.getString(1) ?: continue
                if (child.startsWith(prefix) && child.endsWith(".json")) {
                    ours[child] = DocumentsContract.buildDocumentUriUsingTree(tree, it.getString(0))
                }
            }
        }
        val file = ours[name] ?: DocumentsContract.createDocument(
            activity.contentResolver,
            DocumentsContract.buildDocumentUriUsingTree(tree, id),
            "application/json",
            name,
        ) ?: throw java.io.IOException("$name could not be made")
        // "wt" cuts an older, longer copy of the same day down to this one.
        activity.contentResolver.openOutputStream(file, "wt")!!.use { it.write(text.toByteArray()) }
        ours[name] = file
        for (old in ours.keys.toList().dropLast(keep)) {
            DocumentsContract.deleteDocument(activity.contentResolver, ours[old]!!)
        }
    }

    private companion object {
        const val SAVE_BACKUP = 8
        const val OPEN_BACKUP = 9
        const val PICK_FOLDER = 12
    }
}

/** Bounds JSON and other documents while allowing streamed bundles. */
internal fun copyBackup(input: InputStream, output: () -> OutputStream) {
    val buffered = input.buffered()
    val signature = "CALDO-BACKUP\n".toByteArray()
    val prefix = ByteArray(signature.size)
    buffered.mark(signature.size)
    var filled = 0
    while (filled < prefix.size) {
        val count = buffered.read(prefix, filled, prefix.size - filled)
        if (count < 0) break
        filled += count
    }
    buffered.reset()
    output().use { destination ->
        if (prefix.contentEquals(signature)) {
            buffered.copyTo(destination)
        } else {
            val bytes = ByteArray(64 * 1024)
            var total = 0
            while (true) {
                val count = buffered.read(bytes)
                if (count < 0) break
                total += count
                if (total > 64 * 1024 * 1024) {
                    throw java.io.IOException("Backup document exceeds the JSON size limit")
                }
                destination.write(bytes, 0, count)
            }
        }
    }
}
