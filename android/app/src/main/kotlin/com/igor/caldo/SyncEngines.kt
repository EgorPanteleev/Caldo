package com.igor.caldo

/** The app and WorkManager share one refresh token. All calls are on the main looper. */
internal class SyncEngines<T : Any> {
    private val apps = mutableListOf<T>()
    val foreground: T? get() = apps.firstOrNull()
    private var owner: T? = null
    private var headless = false
    private val waiters = mutableMapOf<T, MutableList<(Boolean) -> Unit>>()

    fun attach(engine: T) {
        apps.add(engine)
    }

    /** Stop routing to [engine] now, but keep its session lease until it is shut down. */
    fun retire(engine: T, shutdown: (() -> Unit) -> Unit, dispose: () -> Unit) {
        apps.removeAll { it === engine }
        waiters.remove(engine)?.forEach { it(false) }
        if (owner !== engine) {
            dispose()
            resumeForeground()
            return
        }
        shutdown {
            try {
                dispose()
            } finally {
                owner = null
                resumeForeground()
            }
        }
    }

    fun whenReady(engine: T, ready: (Boolean) -> Unit) {
        when {
            apps.none { it === engine } -> ready(false)
            owner === engine -> ready(true)
            else -> {
                waiters.getOrPut(engine) { mutableListOf() }.add(ready)
                resumeForeground()
            }
        }
    }

    fun beginHeadless(): Boolean {
        if (foreground != null || owner != null || headless) return false
        headless = true
        return true
    }

    fun endHeadless() {
        headless = false
        resumeForeground()
    }

    private fun resumeForeground() {
        if (headless || owner != null) return
        val engine = foreground ?: return
        val pending = waiters.remove(engine) ?: return
        owner = engine
        pending.forEach { it(true) }
    }
}
