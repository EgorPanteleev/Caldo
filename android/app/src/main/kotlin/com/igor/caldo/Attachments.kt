package com.igor.caldo

import android.Manifest.permission.CAMERA
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * The files and photos attached to tasks (`services/attachments.dart`).
 *
 * Whatever is picked is copied into [dir], and the task keeps the copy's
 * path there: a picked document's link lasts only as long as the grant that
 * came with it, and the original can be moved or deleted from under it.
 * Each copy is in a folder of its own under the name it came with, since
 * that name is what an app it is opened in shows, and what it shares it as;
 * the copy named by a UUID was opened as "0a89f043-be94-…". Photos
 * come from the system's photo picker, which needs no permission; files
 * from the document picker, which reaches Drive as readily as Downloads; a
 * photo taken there and then from the camera app, which is handed a file
 * of ours to write into. Android requires the same camera permission for
 * the Gallery preview and for handing off to the camera app.
 *
 * Opening one hands it to whatever app reads its type, through a
 * [FileProvider] that serves [dir] and nothing else.
 */
class Attachments(private val activity: Activity) {
    /** The pick waiting on a picker, and where the camera is writing. */
    private var answer: MethodChannel.Result? = null
    private var shot: File? = null
    private var cameraAnswer: ((Boolean) -> Unit)? = null
    private val ingestion by lazy { AttachmentIngestion(dir) }
    private val source by lazy { AndroidAttachmentSource(activity.contentResolver) }
    val gallery = AttachmentGallery(activity, ::copyPicked)

    val dir: File
        get() = File(activity.filesDir, DIR).apply { mkdirs() }

    fun call(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "dir" -> result.success(dir.absolutePath)
            "pick" -> {
                val from = call.argument<String>("from")!!
                if (from == "camera") {
                    cameraAccess(request = true) { allowed ->
                        if (allowed) pick(from, result) else result.success(null)
                    }
                } else {
                    pick(from, result)
                }
            }
            "cameraAccess" -> cameraAccess(call.argument<Boolean>("request") == true) {
                result.success(it)
            }
            "open" -> result.success(
                open(call.argument<String>("file")!!, call.argument<String>("mime")!!),
            )
            else -> gallery.call(call, result)
        }
    }

    private fun cameraAccess(request: Boolean, done: (Boolean) -> Unit) {
        val allowed = activity.checkSelfPermission(CAMERA) == PackageManager.PERMISSION_GRANTED
        if (allowed || !request || cameraAnswer != null ||
            !activity.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)
        ) {
            done(allowed)
        } else {
            cameraAnswer = done
            activity.requestPermissions(arrayOf(CAMERA), ASK_CAMERA)
        }
    }

    fun permissionAnswered(requestCode: Int, granted: Boolean): Boolean {
        if (requestCode != ASK_CAMERA) return gallery.permissionAnswered(requestCode)
        val done = cameraAnswer
        cameraAnswer = null
        done?.invoke(granted)
        return true
    }

    private fun pick(from: String, result: MethodChannel.Result) {
        answer?.success(null)
        answer = result
        val intent = when (from) {
            "camera" -> {
                val file = try {
                    ingestion.place(photoName())
                } catch (_: IOException) {
                    answer = null
                    result.success(null)
                    return
                }
                shot = file
                Intent(MediaStore.ACTION_IMAGE_CAPTURE)
                    .putExtra(MediaStore.EXTRA_OUTPUT, uriOf(file))
                    .addFlags(
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                            Intent.FLAG_GRANT_READ_URI_PERMISSION,
                    )
            }
            // The photo picker from Android 13; before it, the document
            // picker narrowed to images, which is what the photo picker
            // grew out of. Photos only: left to itself it offers videos as
            // well, which would come back as files under "Photo".
            "photos" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                Intent(MediaStore.ACTION_PICK_IMAGES)
                    .setType("image/*")
                    .putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, MediaStore.getPickImagesMaxLimit())
            } else {
                documents("image/*")
            }
            "media" -> documents("*/*")
                .putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/*", "video/*"))
            else -> documents("*/*")
        }
        val code = if (from == "camera") TAKE else PICK
        try {
            activity.startActivityForResult(intent, code)
        } catch (failure: RuntimeException) {
            if (failure !is ActivityNotFoundException && failure !is SecurityException) throw failure
            ingestion.discard(shot)
            shot = null
            answer = null
            result.success(null)
        }
    }

    private fun documents(type: String) =
        Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(type)
            .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)

    /** Takes a picker's answer; false if the request was not one of ours. */
    fun answered(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK && requestCode != TAKE) return false
        val result = answer ?: return true
        val taken = shot
        answer = null
        shot = null
        if (resultCode != Activity.RESULT_OK) {
            ingestion.discard(taken)
            result.success(null)
            return true
        }
        if (requestCode == PICK) {
            copyPicked(urisOf(data), result)
            return true
        }
        // Off the main thread: a picked file may be on Drive, or a film.
        Thread {
            val picked = ingestion.finishCamera(taken)
            activity.runOnUiThread { result.success(picked) }
        }.start()
        return true
    }

    private fun copyPicked(uris: List<Uri>, result: MethodChannel.Result) {
        Thread {
            val picked = ingestion.copyPicked(uris, source::read)
            activity.runOnUiThread { result.success(picked) }
        }.start()
    }

    private fun urisOf(data: Intent?): List<Uri> {
        val clip = data?.clipData
        if (clip != null) return (0 until clip.itemCount).map { clip.getItemAt(it).uri }
        return listOfNotNull(data?.data)
    }

    /** A photo taken from the camera is named as the camera app would. */
    private fun photoName() =
        "IMG_" + SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date()) + ".jpg"

    private fun open(name: String, mime: String): Boolean {
        val file = File(dir, name)
        if (!file.exists()) return false
        return try {
            // The provider refuses anything outside the attachments.
            val intent = Intent(Intent.ACTION_VIEW)
                .setDataAndType(uriOf(file), mime)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            activity.startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: IllegalArgumentException) {
            false
        }
    }

    private fun uriOf(file: File): Uri =
        FileProvider.getUriForFile(activity, "${activity.packageName}.files", file)

    companion object {
        /** Under the app's files; the daily sync's engine is told it too. */
        const val DIR = "attachments"
        private const val PICK = 10
        private const val TAKE = 11
        private const val ASK_CAMERA = 13
    }
}
