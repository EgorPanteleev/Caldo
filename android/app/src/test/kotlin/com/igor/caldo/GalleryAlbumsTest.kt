package com.igor.caldo

import org.junit.Assert.assertEquals
import org.junit.Test

class GalleryAlbumsTest {
    @Test
    fun coversUseNewestThenHighestIdAndEqualNamesStaySeparate() {
        val albums = GalleryAlbums()
        albums.add(1, false, 100, "-1", "Camera")
        albums.add(4, true, 200, "2", "Telegram")
        albums.add(2, false, 200, "2", "Telegram")
        albums.add(3, false, 190, "3", "Telegram")
        albums.add(5, true, 150, null, null)
        val rows = albums.rows()
        assertEquals(listOf(5, 2, 1, 2, 1), rows.map { it["count"] })
        assertEquals(listOf(null, null, "-1", "2", "3"), rows.map { it["bucket"] })
        assertEquals(listOf("video:4", "video:4", "1", "video:4", "3"), rows.map { it["cover"] })
        assertEquals(true, rows[1]["videos"])
    }

    @Test
    fun noEmptyVideoAlbum() {
        val albums = GalleryAlbums()
        albums.add(9, false, 0, "4", null)
        assertEquals("9", albums.rows().single()["cover"])
    }
}
