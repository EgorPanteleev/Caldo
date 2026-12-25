package com.igor.caldo

/** One pass over MediaStore metadata. Only counts and newest covers cross the channel. */
internal class GalleryAlbums {
    private class Album(val name: String, val bucket: String? = null, val videos: Boolean = false) {
        var count = 0
        var latest = 0L
        var id = -1L
        var cover = ""

        fun add(row: Long, video: Boolean, date: Long) {
            count++
            if (date > latest || date == latest && row > id) {
                id = row
                latest = date
                cover = if (video) "video:$row" else row.toString()
            }
        }

        fun wire() = buildMap<String, Any> {
            put("name", name)
            put("count", count)
            put("cover", cover)
            if (videos) put("videos", true)
            if (bucket != null) put("bucket", bucket)
        }
    }

    private val all = Album("")
    private val videos = Album("", videos = true)
    private val folders = mutableMapOf<String, Album>()

    fun add(row: Long, video: Boolean, date: Long, bucket: String?, name: String?) {
        all.add(row, video, date)
        if (video) videos.add(row, true, date)
        if (!bucket.isNullOrBlank() && !name.isNullOrBlank()) {
            folders.getOrPut(bucket) { Album(name, bucket) }.add(row, video, date)
        }
    }

    fun rows(): List<Map<String, Any>> = buildList {
        add(all.wire())
        if (videos.count > 0) add(videos.wire())
        val recent = compareByDescending<Album> { it.name.equals("Camera", ignoreCase = true) }
            .thenByDescending { it.latest }.thenByDescending { it.id }
        for (album in folders.values.sortedWith(recent)) add(album.wire())
    }
}
