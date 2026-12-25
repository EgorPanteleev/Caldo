package com.igor.caldo

import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Test

class KeyboardBackTest {
    @Test
    fun onlyACommittedBackWhileVisibleHidesTheKeyboard() {
        var current: OnBackInvokedCallback? = null
        val dispatcher = object : OnBackInvokedDispatcher {
            override fun registerOnBackInvokedCallback(priority: Int, callback: OnBackInvokedCallback) {
                assertEquals(OnBackInvokedDispatcher.PRIORITY_OVERLAY, priority)
                assertNull(current)
                current = callback
            }

            override fun unregisterOnBackInvokedCallback(callback: OnBackInvokedCallback) {
                assertSame(current, callback)
                current = null
            }
        }
        var hides = 0
        val back = KeyboardBack(dispatcher) { hides++ }
        back.visible = false
        assertNull(current)
        back.visible = true
        back.visible = true
        val commit = checkNotNull(current)
        assertEquals(0, hides)
        commit.onBackInvoked()
        assertEquals(1, hides)

        back.visible = false
        back.visible = false
        assertNull(current)
        commit.onBackInvoked()
        assertEquals(1, hides)
        back.visible = true
        checkNotNull(current).onBackInvoked()
        assertEquals(2, hides)
    }
}
