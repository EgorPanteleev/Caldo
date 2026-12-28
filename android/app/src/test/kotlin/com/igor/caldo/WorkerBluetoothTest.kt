package com.igor.caldo

import java.io.ByteArrayOutputStream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class WorkerBluetoothTest {
    private val code = "23456789ABCDEFGHJKLM"
    private val sent = ByteArrayOutputStream()

    @Test
    fun sendsOnlyCodeAfterGreeting() {
        WorkerBluetooth.exchange("CALDO1\nOK\n".byteInputStream(), sent, code)
        assertEquals("$code\n", sent.toString())
    }

    @Test
    fun wrongServiceGetsNothing() {
        assertThrows(IllegalStateException::class.java) {
            WorkerBluetooth.exchange("CALDO2\n".byteInputStream(), sent, code)
        }
        assertEquals(0, sent.size())
    }

    @Test
    fun disconnectDoesNotConfirmPairing() {
        assertThrows(IllegalStateException::class.java) {
            WorkerBluetooth.exchange("CALDO1\n".byteInputStream(), sent, code)
        }
        assertEquals("$code\n", sent.toString())
    }
}
