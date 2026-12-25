package com.igor.caldo

import android.Manifest.permission
import android.app.Activity
import android.content.ContentResolver
import android.content.ContentUris
import android.content.pm.PackageManager
import android.database.Cursor
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.MediaStore
import android.provider.MediaStore.Files.FileColumns
import android.provider.MediaStore.MediaColumns
import android.util.Size
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

/** A read-only view of the photos and videos Android lets the chat picker see. */
class AttachmentGallery(
    private val activity: Activity,
    private val copy: (List<Uri>, MethodChannel.Result) -> Unit,
) {
    private var asking: MethodChannel.Result? = null

    fun call(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "galleryPage" -> {
                val offset = call.argument<Int>("offset") ?: 0
                val bucket = call.argument<String>("bucket")
                val videos = call.argument<Boolean>("videos") == true
                read(result) { page(offset, bucket, videos) }
            }
            "galleryAlbums" -> read(result) { albums() }
            "galleryAccess" -> requestAccess(result)
            "galleryThumbnail" -> {
                val id = call.argument<String>("id")
                val side = (call.argument<Int>("side") ?: 256).coerceIn(1, 384)
                read(result) { id?.let { thumbnail(it, side) } }
            }
            "galleryImage" -> {
                val id = call.argument<String>("id")
                val side = (call.argument<Int>("side") ?: 2048).coerceIn(1, 2048)
                read(result) { id?.let { image(it, side) } }
            }
            "galleryVideo" -> {
                val id = call.argument<String>("id")
                result.success(
                    id?.takeIf { it.startsWith("video:") && access() in listOf("full", "partial") }
                        ?.let(::uriOf)?.toString(),
                )
            }
            "galleryPick" -> {
                val ids = call.argument<List<String>>("ids").orEmpty()
                copy(ids.mapNotNull(::uriOf), result)
            }
            else -> result.notImplemented()
        }
    }

    private fun requestAccess(result: MethodChannel.Result) {
        if (asking != null || access() == "full" || Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.success(null)
            return
        }
        val permissions = when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE ->
                arrayOf(
                    permission.READ_MEDIA_IMAGES,
                    permission.READ_MEDIA_VIDEO,
                    permission.READ_MEDIA_VISUAL_USER_SELECTED,
                )
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU ->
                arrayOf(permission.READ_MEDIA_IMAGES, permission.READ_MEDIA_VIDEO)
            else -> arrayOf(permission.READ_EXTERNAL_STORAGE)
        }
        asking = result
        activity.requestPermissions(permissions, REQUEST)
    }

    fun permissionAnswered(requestCode: Int): Boolean {
        if (requestCode != REQUEST) return false
        val result = asking
        asking = null
        result?.success(null)
        return true
    }

    private fun allowed(name: String) =
        activity.checkSelfPermission(name) == PackageManager.PERMISSION_GRANTED

    private fun access(): String = when {
        Build.VERSION.SDK_INT < Build.VERSION_CODES.Q -> "unsupported"
        Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ->
            if (allowed(permission.READ_EXTERNAL_STORAGE)) "full" else "none"
        allowed(permission.READ_MEDIA_IMAGES) && allowed(permission.READ_MEDIA_VIDEO) -> "full"
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
            allowed(permission.READ_MEDIA_VISUAL_USER_SELECTED) -> "partial"
        allowed(permission.READ_MEDIA_IMAGES) || allowed(permission.READ_MEDIA_VIDEO) -> "partial"
        else -> "none"
    }

    private val mediaTypes = "${FileColumns.MEDIA_TYPE} IN (${FileColumns.MEDIA_TYPE_IMAGE}, ${FileColumns.MEDIA_TYPE_VIDEO})"

    private fun albums(): List<Map<String, Any>>? {
        if (access() !in listOf("full", "partial")) return null
        val media = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL)
        val fields = arrayOf(
            MediaColumns._ID, FileColumns.MEDIA_TYPE, MediaColumns.DATE_TAKEN,
            MediaColumns.DATE_MODIFIED, MediaColumns.BUCKET_ID, MediaColumns.BUCKET_DISPLAY_NAME,
        )
        return activity.contentResolver.query(media, fields, mediaTypes, null, null)?.use { cursor ->
            val albums = GalleryAlbums()
            while (cursor.moveToNext()) {
                val taken = cursor.getLong(2)
                albums.add(
                    cursor.getLong(0), cursor.getInt(1) == FileColumns.MEDIA_TYPE_VIDEO,
                    if (taken > 0) taken else cursor.getLong(3) * 1_000,
                    cursor.getString(4), cursor.getString(5),
                )
            }
            albums.rows()
        }
    }

    private fun page(offset: Int, bucket: String?, videos: Boolean): Map<String, Any> {
        val access = access()
        val photos = if (access == "full" || access == "partial") newest(offset, bucket, videos) else emptyList()
        return mapOf("access" to access, "photos" to photos.take(PAGE_SIZE), "more" to (photos.size > PAGE_SIZE))
    }

    /**
     * The media from [offset] on, newest first as a gallery app shows them:
     * by when they were taken, not when they reached the phone, which puts a
     * restored or copied library in whatever order it was copied in. Items
     * with no capture time (many downloads) go by when they were last
     * written instead, merged in before paging so each lands among the rest.
     */
    private fun newest(offset: Int, bucket: String?, videos: Boolean): List<Map<String, Any>> {
        val taken = MediaColumns.DATE_TAKEN
        val limit = offset + PAGE_SIZE + 1
        val filter = when {
            videos -> "${FileColumns.MEDIA_TYPE} = ${FileColumns.MEDIA_TYPE_VIDEO}"
            bucket != null -> "$mediaTypes AND ${MediaColumns.BUCKET_ID} = ?"
            else -> mediaTypes
        }
        fun query(date: String, condition: String) =
            dated(date, "($condition) AND $filter", limit, if (videos) null else bucket)
        val photos = mutableListOf<Map<String, Any>>()
        query(taken, "$taken > 0")?.use { byTaken ->
            query(MediaColumns.DATE_MODIFIED, "$taken IS NULL OR $taken <= 0")?.use { byModified ->
                var hasTaken = byTaken.moveToNext()
                var hasModified = byModified.moveToNext()
                var skipped = 0
                while (photos.size <= PAGE_SIZE && (hasTaken || hasModified)) {
                    val useTaken = hasTaken && (!hasModified || newer(byTaken, byModified))
                    val row = if (useTaken) byTaken else byModified
                    if (skipped < offset) {
                        skipped++
                    } else {
                        val video = row.getInt(3) == FileColumns.MEDIA_TYPE_VIDEO
                        val id = row.getLong(0).toString()
                        photos.add(buildMap {
                            put("id", if (video) "video:$id" else id)
                            put("name", row.getString(1).orEmpty())
                            put("video", video)
                            val date = row.getLong(2) * if (useTaken) 1L else 1_000L
                            if (date > 0) put("dateMs", date)
                            if (video) {
                                val duration = row.getLong(4)
                                if (duration > 0) put("durationMs", duration)
                            }
                        })
                    }
                    if (useTaken) hasTaken = byTaken.moveToNext() else hasModified = byModified.moveToNext()
                }
            }
        }
        return photos
    }

    private fun dated(date: String, selection: String, limit: Int, bucket: String?): Cursor? {
        val media = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL)
        val fields = arrayOf(
            MediaColumns._ID,
            MediaColumns.DISPLAY_NAME,
            date,
            FileColumns.MEDIA_TYPE,
            MediaColumns.DURATION,
        )
        val args = Bundle().apply {
            putString(ContentResolver.QUERY_ARG_SQL_SELECTION, selection)
            if (bucket != null) putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, arrayOf(bucket))
            // A direction on each column: some providers apply a single
            // QUERY_ARG_SORT_DIRECTION to the last column only.
            putString(ContentResolver.QUERY_ARG_SQL_SORT_ORDER, "$date DESC, ${MediaColumns._ID} DESC")
            putInt(ContentResolver.QUERY_ARG_LIMIT, limit)
        }
        return activity.contentResolver.query(media, fields, args, null)
    }

    private fun newer(taken: Cursor, modified: Cursor): Boolean {
        // DATE_TAKEN is in milliseconds, DATE_MODIFIED in seconds.
        val takenAt = taken.getLong(2)
        val modifiedAt = modified.getLong(2) * 1_000
        return takenAt > modifiedAt || (takenAt == modifiedAt && taken.getLong(0) > modified.getLong(0))
    }

    private fun uriOf(id: String): Uri? {
        val video = id.startsWith("video:")
        val row = id.removePrefix("video:").toLongOrNull() ?: return null
        val collection = if (video) {
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        } else {
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        }
        return ContentUris.withAppendedId(collection, row)
    }

    private fun thumbnail(id: String, side: Int): ByteArray? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        if (access() == "none") return null
        val uri = uriOf(id) ?: return null
        val image = activity.contentResolver.loadThumbnail(uri, Size(side, side), null)
        return try {
            ByteArrayOutputStream().use { out ->
                if (image.compress(Bitmap.CompressFormat.JPEG, 85, out)) out.toByteArray() else null
            }
        } finally {
            image.recycle()
        }
    }

    /**
     * The photo itself for the viewer, its longer side at most [side]:
     * decoded here rather than in Flutter so HEIC and a JPEG's rotation are
     * read as the phone's own gallery reads them.
     */
    private fun image(id: String, side: Int): ByteArray? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        if (access() == "none") return null
        if (id.startsWith("video:")) return null
        val uri = uriOf(id) ?: return null
        val source = ImageDecoder.createSource(activity.contentResolver, uri)
        val image = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            val longer = maxOf(info.size.width, info.size.height)
            if (longer > side) {
                decoder.setTargetSize(
                    maxOf(1, info.size.width * side / longer),
                    maxOf(1, info.size.height * side / longer),
                )
            }
            // A hardware bitmap can't be compressed.
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        }
        return try {
            ByteArrayOutputStream().use { out ->
                if (image.compress(Bitmap.CompressFormat.JPEG, 90, out)) out.toByteArray() else null
            }
        } finally {
            image.recycle()
        }
    }

    private fun read(result: MethodChannel.Result, action: () -> Any?) {
        reads.execute {
            val value = try {
                action()
            } catch (_: Exception) {
                // Access or a photo can disappear while the sheet is open.
                null
            }
            activity.runOnUiThread { result.success(value) }
        }
    }

    companion object {
        private const val REQUEST = 12
        private const val PAGE_SIZE = 60
        private val reads = Executors.newFixedThreadPool(2)
    }
}
