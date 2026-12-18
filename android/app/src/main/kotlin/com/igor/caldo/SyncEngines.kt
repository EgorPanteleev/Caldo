package com.igor.caldo

/** The app and WorkManager share one refresh token. All calls are on the main looper. */
internal class SyncEngines<T : Any> {
    private val apps = mutableListOf<T>()
    val foreground: T? get() = apps.firstOrNull()
    private var headless = false
    private val waiters = mutableMapOf<T, MutableList<(Boolean) -> Unit>>()

    fun attach(engine: T) {
        apps.add(engine)
    }

    fun detach(engine: T) {
        apps.removeAll { it === engine }
        waiters.remove(engine)?.forEach { it(false) }
        resumeForeground()
    }

    fun whenReady(engine: T, ready: (Boolean) -> Unit) {
        if (apps.none { it === engine }) {
            ready(false)
        } else {
            waiters.getOrPut(engine) { mutableListOf() }.add(ready)
            resumeForeground()
        }
    }

    fun beginHeadless(): Boolean {
        if (foreground != null || headless) return false
        headless = true
        return true
    }

    fun endHeadless() {
        headless = false
        resumeForeground()
    }

    private fun resumeForeground() {
        if (headless) return
        val engine = foreground ?: return
        waiters.remove(engine)?.forEach { it(true) }
    }
}
