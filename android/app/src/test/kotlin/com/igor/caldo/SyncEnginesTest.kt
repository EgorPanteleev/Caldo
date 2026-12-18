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
        engines.detach(app)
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
        engines.detach(leaving)
        assertEquals(listOf(leaving to false), answers)
        assertSame(incoming, engines.foreground)

        engines.endHeadless()
        assertEquals(listOf(leaving to false, incoming to true), answers)
    }

    @Test
    fun twoForegroundEnginesQueueAuthAcrossReplacement() {
        val engines = SyncEngines<Any>()
        val leaving = Any()
        val incoming = Any()
        val answers = mutableListOf<Pair<Any, Boolean>>()
        engines.attach(leaving)
        engines.whenReady(leaving) { answers.add(leaving to it) }
        engines.attach(incoming)
        engines.whenReady(incoming) { answers.add(incoming to it) }
        assertEquals(listOf(leaving to true), answers)
        assertFalse(engines.beginHeadless())

        engines.detach(leaving)
        assertEquals(listOf(leaving to true, incoming to true), answers)
        assertSame(incoming, engines.foreground)
    }
}
