package com.igor.caldo

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.util.UUID

internal data class AttachmentInput(
    val name: String,
    val length: Long,
    val mime: () -> String,
    val open: () -> InputStream?,
)

/** Stages copies while the caller still owns access to the supplied input. */
internal class AttachmentIngestion(
    private val dir: File,
    private val limit: Long = 100L * 1024 * 1024,
) {
    fun <T> copyPicked(inputs: Iterable<T>, resolve: (T) -> AttachmentInput): Map<String, Any> {
        val attached = mutableListOf<Map<String, Any>>()
        val tooBig = mutableListOf<String>()
        var unreadable = 0
        for (picked in inputs) {
            try {
                val input = resolve(picked)
                val entry = if (input.length > limit) null else copy(input)
                if (entry == null) tooBig.add(input.name) else attached.add(entry)
            } catch (_: Exception) {
                unreadable++
            }
        }
        return mapOf("attached" to attached, "tooBig" to tooBig, "unreadable" to unreadable)
    }

    private fun copy(input: AttachmentInput): Map<String, Any>? {
        val mime = input.mime()
        val target = place(input.name)
        var kept = false
        try {
            var written = 0L
            requireNotNull(input.open()).use { source ->
                target.outputStream().use { out ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val n = source.read(buffer)
                        if (n < 0) break
                        written += n
                        if (written > limit) return null
                        out.write(buffer, 0, n)
                    }
                }
            }
            return entry(target, input.name, mime, written).also { kept = true }
        } finally {
            if (!kept) discard(target)
        }
    }

    fun finishCamera(file: File?): Map<String, Any> {
        val size = file?.length() ?: 0L
        val attached = if (file != null && size in 1..limit) {
            listOf(entry(file, file.name, "image/jpeg", size))
        } else {
            discard(file)
            emptyList()
        }
        val tooBig = if (file != null && size > limit) listOf(file.name) else emptyList()
        return mapOf("attached" to attached, "tooBig" to tooBig)
    }

    /** The camera app writes directly to a staged file under this same root. */
    fun place(name: String): File {
        val safe = name.map { if (it in "/\\\u0000") '_' else it }
            .joinToString("").trim().take(120)
            .takeUnless { it.isEmpty() || it == "." || it == ".." } ?: "file"
        dir.mkdirs()
        val folder = File(dir, UUID.randomUUID().toString())
        if (!folder.mkdir()) throw IOException("Could not stage an attachment")
        return File(folder, safe)
    }

    fun discard(file: File?) {
        file?.delete()
        file?.parentFile?.delete()
    }

    private fun entry(file: File, name: String, mime: String, size: Long): Map<String, Any> =
        mapOf("file" to file.relativeTo(dir).path, "name" to name, "mime" to mime, "size" to size)
}
