package com.igor.caldo

import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.util.Date

class ScreenRecordTest {
    @get:Rule val folder = TemporaryFolder()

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
