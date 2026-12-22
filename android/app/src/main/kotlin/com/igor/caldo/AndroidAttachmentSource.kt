package com.igor.caldo

import android.content.ContentResolver
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap

/** Resolves metadata and opens bytes while the picker grant is still valid. */
internal class AndroidAttachmentSource(private val resolver: ContentResolver) {
    fun read(uri: Uri): AttachmentInput {
        var name: String? = null
        var size = -1L
        resolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
            null,
            null,
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                if (!cursor.isNull(0)) name = cursor.getString(0)
                if (!cursor.isNull(1)) size = cursor.getLong(1)
            }
        }
        val shown = name ?: uri.lastPathSegment ?: "file"
        return AttachmentInput(
            shown,
            size,
            mime = {
                val ext = MimeTypeMap.getFileExtensionFromUrl(Uri.encode(shown))
                    .ifEmpty { shown.substringAfterLast('.', "") }
                    .lowercase()
                resolver.getType(uri)
                    ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
                    ?: "application/octet-stream"
            },
            open = { resolver.openInputStream(uri) },
        )
    }
}
