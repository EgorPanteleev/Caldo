package com.igor.caldo

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothSocket
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
import kotlin.concurrent.thread

/** Only the one-use invitation crosses the secure RFCOMM socket. */
internal class WorkerBluetooth(private val activity: Activity) {
    private val main = Handler(Looper.getMainLooper())
    private var asking: MethodChannel.Result? = null
    private var socket: BluetoothSocket? = null
    private val timeout = Runnable { cancel() }

    fun listen(messenger: BinaryMessenger) {
        MethodChannel(messenger, "caldo/workerBluetooth").setMethodCallHandler { call, result ->
            when (call.method) {
                "devices" -> {
                    if (permitted()) devices(result)
                    else if (asking != null) result.error("busy", null, null)
                    else {
                        asking = result
                        activity.requestPermissions(arrayOf(Manifest.permission.BLUETOOTH_CONNECT), ASK)
                    }
                }
                "send" -> send(call.argument<String>("address"), call.argument<String>("code"), result)
                "settings" -> {
                    activity.startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
                    result.success(null)
                }
                "cancel" -> {
                    cancel()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun permitted() = Build.VERSION.SDK_INT < 31 ||
        activity.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) ==
        PackageManager.PERMISSION_GRANTED

    fun permissionAnswered(requestCode: Int, granted: Boolean) {
        if (requestCode != ASK) return
        val result = asking ?: return
        asking = null
        if (granted) devices(result) else result.error("permission", null, null)
    }

    @SuppressLint("MissingPermission")
    private fun bonded() = activity.getSystemService(BluetoothManager::class.java)?.adapter
        ?.takeIf { it.isEnabled }?.bondedDevices.orEmpty()

    private fun devices(result: MethodChannel.Result) {
        try {
            result.success(bonded().associate { it.address to it.name.orEmpty() })
        } catch (_: SecurityException) {
            result.error("permission", null, null)
        }
    }

    @SuppressLint("MissingPermission")
    private fun send(address: String?, code: String?, result: MethodChannel.Result) {
        if (socket != null || !permitted() || code == null) {
            result.error("unavailable", null, null)
            return
        }
        val link = try {
            bonded().first { it.address == address }.createRfcommSocketToServiceRecord(SERVICE)
        } catch (_: Exception) {
            result.error("unavailable", null, null)
            return
        }
        socket = link
        main.postDelayed(timeout, 90000)
        thread(name = "Worker pairing") {
            val paired = runCatching {
                link.use {
                    it.connect()
                    exchange(it.inputStream, it.outputStream, code)
                }
            }.isSuccess
            main.post {
                val current = socket === link
                if (current) {
                    main.removeCallbacks(timeout)
                    socket = null
                }
                result.success(current && paired)
            }
        }
    }

    fun cancel() {
        asking?.error("cancelled", null, null)
        asking = null
        main.removeCallbacks(timeout)
        val link = socket
        socket = null
        runCatching { link?.close() }
    }

    companion object {
        private const val ASK = 14
        private val SERVICE = UUID.fromString("e83c443b-b723-4d67-b598-07e78ea6ab6b")

        // Wait for the worker before disclosing the code, and for session save before success.
        internal fun exchange(input: InputStream, output: OutputStream, code: String) {
            require(Regex("[2-9A-HJ-NP-Z]{20}").matches(code))
            fun expect(frame: String) = check(frame.all { input.read() == it.code })
            expect("CALDO1\n")
            output.write("$code\n".toByteArray())
            output.flush()
            expect("OK\n")
        }
    }
}
