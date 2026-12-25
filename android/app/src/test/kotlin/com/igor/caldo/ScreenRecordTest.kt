package com.igor.caldo

import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.util.Date

class ScreenRecordTest {
    @get:Rule val folder = TemporaryFolder()

    @Test
    fun onlyMirrorTheVisibleKeyboardWhileFocused() {
        assertEquals(0, keyboardRows(true, 0, 0, 2400, 1280))
        assertEquals(0, keyboardRows(false, 900, 1100, 2400, 1280))
        assertEquals(480, keyboardRows(true, 900, 0, 2400, 1280))
        assertEquals(533, keyboardRows(true, 900, 1000, 2400, 1280))
        assertEquals(1280, keyboardRows(true, 0, 2500, 2400, 1280))
    }

    @Test
    fun repeatedClockKeepsEarlierVideoAndSkipsOrphanLog() {
        val dir = folder.root
        val now = Date()
        val first = nextRecording(dir, now)
        first.writeText("first")
        val log = folder.newFile("${first.nameWithoutExtension}-1.log.jsonl")
        log.writeText("older")
        val second = nextRecording(dir, now)
        second.writeText("second")
        assertEquals("${first.nameWithoutExtension}-2.mp4", second.name)
        assertEquals("first", first.readText())
        assertEquals("older", log.readText())
    }
}
