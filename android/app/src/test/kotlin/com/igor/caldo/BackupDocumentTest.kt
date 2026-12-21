package com.igor.caldo

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.io.SequenceInputStream
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class BackupDocumentTest {
    @Test
    fun probingAShortDocumentOrBundlePreservesEveryByte() {
        for (text in listOf("{}", "CALDO-BACKUP\nmanifest\nrest")) {
            val bytes = text.toByteArray()
            val output = ByteArrayOutputStream()

            copyBackup(bytes.inputStream()) { output }

            assertArrayEquals(bytes, output.toByteArray())
        }
    }

    @Test
    fun jsonCapDoesNotLimitABundleWithItsSignature() {
        val cap = 64 * 1024 * 1024
        val payload = cap + 1
        val accepted = Counter()
        copyBackup(zeros(cap)) { accepted }
        assertEquals(cap, accepted.count)

        val rejected = Counter()
        assertThrows(IOException::class.java) {
            copyBackup(zeros(payload)) { rejected }
        }
        assertTrue(rejected.count <= cap)

        val signature = "CALDO-BACKUP\n".toByteArray()
        val copied = Counter()
        SequenceInputStream(signature.inputStream(), zeros(payload)).use { bundle ->
            copyBackup(bundle) { copied }
        }
        assertEquals(signature.size + payload, copied.count)
    }

    private fun zeros(size: Int) = object : InputStream() {
        private var remaining = size

        override fun read(): Int {
            if (remaining == 0) return -1
            remaining--
            return 0
        }

        override fun read(bytes: ByteArray, offset: Int, length: Int): Int {
            if (remaining == 0) return -1
            val count = minOf(length, remaining)
            bytes.fill(0, offset, offset + count)
            remaining -= count
            return count
        }
    }

    private class Counter : OutputStream() {
        var count = 0
            private set

        override fun write(value: Int) {
            count++
        }

        override fun write(bytes: ByteArray, offset: Int, length: Int) {
            count += length
        }
    }
}
