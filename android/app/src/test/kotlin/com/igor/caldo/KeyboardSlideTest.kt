package com.igor.caldo

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class KeyboardSlideTest {
    @Test
    fun aMissingEndExpiresOnlyTheIdleSlide() {
        val old = KeyboardSlide<Unit>(100).apply { clock = Unit }
        val newer = KeyboardSlide<Unit>(200).apply { clock = Unit }
        newer.lastProgress = 550
        assertEquals(0L, old.remaining(600, 250))
        assertEquals(450L, newer.remaining(600, 250))
        assertEquals(0L, newer.remaining(1050, 250))
    }

    @Test
    fun onlyAStartedGestureCanWaitForAFingerIndefinitely() {
        val slide = KeyboardSlide<Unit>(100)
        assertEquals(0L, slide.remaining(600, -1))
        slide.clock = Unit
        assertNull(slide.remaining(5000, -1))
    }
}
