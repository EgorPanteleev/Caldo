package com.igor.caldo

import org.junit.Assert.*
import org.junit.Test

class SyncEnginesTest {
    @Test
    fun foregroundWaitsForHeadlessToActuallyFinish() {
        val engines = SyncEngines<Any>()
        val app = Any()
        val answers = mutableListOf<Boolean>()
        assertTrue(engines.beginHeadless())
        engines.attach(app)
        engines.whenReady(app) { answers.add(it) }
        assertTrue(answers.isEmpty())
        assertFalse(engines.beginHeadless())

        engines.endHeadless()
        assertEquals(listOf(true), answers)
        assertFalse(engines.beginHeadless())
        engines.retire(app, shutdown = { it() }, dispose = {})
        assertTrue(engines.beginHeadless())
    }

    @Test
    fun aDetachingEngineCannotStartAuthAfterHeadlessCompletes() {
        val engines = SyncEngines<Any>()
        val leaving = Any()
        val incoming = Any()
        val answers = mutableListOf<Pair<Any, Boolean>>()
        assertTrue(engines.beginHeadless())
        engines.attach(leaving)
        engines.whenReady(leaving) { answers.add(leaving to it) }
        engines.attach(incoming)
        engines.whenReady(incoming) { answers.add(incoming to it) }
        engines.retire(leaving, shutdown = { fail("A waiting engine holds no lease") }, dispose = {})
        assertEquals(listOf(leaving to false), answers)
        assertSame(incoming, engines.foreground)

        engines.endHeadless()
        assertEquals(listOf(leaving to false, incoming to true), answers)
    }

    @Test
    fun replacementAndHeadlessWaitUntilTheOutgoingTokenIsWritten() {
        val engines = SyncEngines<Any>()
        val leaving = Any()
        val incoming = Any()
        val answers = mutableListOf<Pair<Any, Boolean>>()
        var disposed = false
        lateinit var finishWrite: () -> Unit
        engines.attach(leaving)
        engines.whenReady(leaving) { answers.add(leaving to it) }
        engines.retire(leaving, shutdown = { finishWrite = it }, dispose = { disposed = true })
        assertNull(engines.foreground)
        assertFalse(engines.beginHeadless())

        engines.attach(incoming)
        engines.whenReady(incoming) {
            assertTrue(disposed)
            answers.add(incoming to it)
        }
        assertEquals(listOf(leaving to true), answers)
        assertFalse(disposed)

        finishWrite()
        assertEquals(listOf(leaving to true, incoming to true), answers)
        assertSame(incoming, engines.foreground)
    }
}
