package com.igor.caldo

import java.io.File
import java.io.IOException
import java.io.InputStream
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class AttachmentIngestionTest {
    @get:Rule val temp = TemporaryFolder()

    @Test
    fun mixedBatchKeepsCompleteCopiesAndRemovesRejectedStages() {
        val root = temp.newFolder()
        val ingester = AttachmentIngestion(root, limit = 4)
        var closed = false
        val interrupted = object : InputStream() {
            private var first = true

            override fun read(): Int {
                if (!first) throw IOException("Read interrupted")
                first = false
                return 1
            }

            override fun close() { closed = true }
        }
        val inputs = listOf(
            AttachmentInput("known large", 5, { error("Must skip metadata") }, { error("Must skip stream") }),
            input("first.txt", 1, 2, 3, 4),
            AttachmentInput("interrupted", 3, { "text/plain" }, { interrupted }),
            AttachmentInput("grew", 2, { "text/plain" }, { ByteArray(5).inputStream() }),
            AttachmentInput("unknown large", -1, { "text/plain" }, { ByteArray(5).inputStream() }),
            input("last.txt", 5),
        )
        val result = ingester.copyPicked(inputs) { it }
        val entries = result["attached"] as List<*>
        assertEquals(listOf("first.txt", "last.txt"), entries.map { (it as Map<*, *>)["name"] })
        assertEquals(listOf("known large", "grew", "unknown large"), result["tooBig"])
        assertEquals(1, result["unreadable"])
        assertTrue(closed)
        assertEquals(2, root.listFiles()!!.size)
        val first = entries.first() as Map<*, *>
        assertEquals("text/plain", first["mime"])
        assertEquals(4L, first["size"])
        assertArrayEquals(byteArrayOf(1, 2, 3, 4), File(root, first["file"] as String).readBytes())
    }

    @Test
    fun malformedNamesKeepTheirDisplayNamesAndStayUnderTheRoot() {
        val root = temp.newFolder()
        val ingester = AttachmentIngestion(root)
        val names = listOf("..", " ", "a/b\\c\u0000.txt")
        val result = ingester.copyPicked(names) { input(it) }
        val entries = (result["attached"] as List<*>).map { it as Map<*, *> }
        val paths = entries.map { File(root, it["file"] as String) }

        assertEquals(names, entries.map { it["name"] })
        assertEquals(listOf("file", "file", "a_b_c_.txt"), paths.map { it.name })
        assertEquals(3, paths.map { it.parent }.toSet().size)
        assertTrue(paths.all { it.isFile && it.parentFile?.parentFile == root })
    }

    @Test
    fun cameraCompletesItsOwnStageAndCanDiscardAnUnfinishedOne() {
        val root = temp.newFolder()
        val ingester = AttachmentIngestion(root, limit = 4)
        val shot = ingester.place("IMG_1.jpg").apply { writeBytes(ByteArray(4)) }
        val empty = ingester.place("IMG_2.jpg").apply { createNewFile() }
        val oversized = ingester.place("IMG_3.jpg").apply { writeBytes(ByteArray(5)) }
        val canceled = ingester.place("IMG_4.jpg")

        assertEquals(1, (ingester.finishCamera(shot)["attached"] as List<*>).size)
        assertEquals(emptyList<Any>(), ingester.finishCamera(empty)["attached"])
        assertEquals(listOf("IMG_3.jpg"), ingester.finishCamera(oversized)["tooBig"])
        ingester.discard(canceled)
        assertTrue(shot.isFile)
        assertFalse(empty.parentFile!!.exists())
        assertFalse(oversized.parentFile!!.exists())
        assertFalse(canceled.parentFile!!.exists())
    }

    private fun input(name: String, vararg bytes: Byte): AttachmentInput =
        AttachmentInput(name, bytes.size.toLong(), { "text/plain" }, { bytes.inputStream() })
}
