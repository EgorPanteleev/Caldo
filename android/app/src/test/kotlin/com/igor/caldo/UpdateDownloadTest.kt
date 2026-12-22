package com.igor.caldo

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException

class UpdateDownloadTest {
    @get:Rule val folder = TemporaryFolder()

    @Test
    fun missingSourceRetiresTheDownloadAndLeavesRoomForRetry() {
        val apk = File(folder.root, "Caldo.apk")
        var retired = 0
        assertThrows(FileNotFoundException::class.java) {
            UpdateDownload.stage(apk, 3, retire = { retired++ }) {
                throw FileNotFoundException("Download cache cleared")
            }
        }
        assertEquals(1, retired)
        assertFalse(apk.exists())

        UpdateDownload.stage(apk, 3, retire = { retired++ }) {
            "apk".byteInputStream()
        }
        assertEquals("apk", apk.readText())
        assertEquals(1, retired)
    }

    @Test
    fun incompleteSourceRetiresTheDownloadWithoutPublishingIt() {
        val apk = File(folder.root, "Caldo.apk")
        var retired = 0
        assertThrows(IOException::class.java) {
            UpdateDownload.stage(apk, 3, retire = { retired++ }) {
                "ap".byteInputStream()
            }
        }
        assertEquals(1, retired)
        assertFalse(apk.exists())
        assertFalse(File(folder.root, "Caldo.apk.part").exists())
    }
}
