package com.igor.caldo

import com.igor.caldo.UpdateNotice.Effect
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

    @Test
    fun keepsThePushAndItsActionThroughStaleCatalogsAndConfirmation() {
        val pushed = UpdateNotice.decision(0, null, 8, "2.148.0")
        assertEquals(Effect.POST, pushed.effect)
        assertEquals("com.igor.caldo.UpdateAction.2.148.0:8", pushed.action)

        for (staleVersion in listOf(null, "2.147.0")) {
            val stale = UpdateNotice.decision(8, "2.148.0", 7, staleVersion)
            assertEquals(Effect.KEEP, stale.effect)
            assertNull(stale.action)
        }
        val matching = UpdateNotice.decision(8, "2.148.0", 8, "2.148.0")
        assertEquals(Effect.KEEP, matching.effect)
        assertNull(matching.action)
    }

    @Test
    fun aCurrentWithdrawalCanClearOrReplaceAnOfferAndAllowItToReturn() {
        assertEquals(Effect.CLEAR, UpdateNotice.decision(8, "2.148.0", 9, null).effect)
        assertEquals(Effect.KEEP, UpdateNotice.decision(9, null, 8, "2.148.0").effect)
        val restored = UpdateNotice.decision(9, null, 10, "2.148.0")
        assertEquals(Effect.POST, restored.effect)
        assertEquals("com.igor.caldo.UpdateAction.2.148.0:10", restored.action)

        val fallback = UpdateNotice.decision(8, "2.148.0", 9, "2.147.0")
        assertEquals(Effect.POST, fallback.effect)
        assertEquals("com.igor.caldo.UpdateAction.2.147.0:9", fallback.action)
    }
}
