package com.igor.caldo

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class UpdateNoticeTest {
    @Test
    fun pushOnlyAnnouncesANewerVersionForThisAbi() {
        val data = mapOf("arm64" to "2.10.23", "armv7" to "2.9.9", "universal" to "2.9.9")

        assertEquals("2.10.23", UpdateNotice.forDevice(data, "arm64-v8a", "2.10.9"))
        assertEquals("2.9.9", UpdateNotice.forDevice(data, "x86_64", "2.9.1"))
        assertNull(UpdateNotice.forDevice(data, "armeabi-v7a", "2.9.9+471"))
        assertNull(UpdateNotice.forDevice(data, "x86_64", "2.10.23"))
        assertNull(UpdateNotice.forDevice(mapOf("arm64" to "invalid"), "arm64-v8a", "2.9.1"))
        assertNull(UpdateNotice.forDevice(mapOf("arm64" to "2.10.23"), "x86_64", "2.9.1"))
    }
}
