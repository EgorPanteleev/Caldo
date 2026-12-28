package com.igor.caldo

import android.app.KeyguardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** Owns the Flutter activity, launch routing and the foreground engine's lease. */
class MainActivity : FlutterActivity() {
    private val carry by lazy { KeysCarry(this) }
    private val keyboard by lazy { KeyboardChannel(this, carry) }
    private val launches by lazy { WidgetLaunchChannel(this) }
    private val pairing by lazy { WorkerBluetooth(this) }
    private val calendars by lazy { CalendarsChannel(this) }
    private val backups by lazy { BackupChannel(this) }
    private val updates by lazy { UpdatesChannel(this) }
    private val attachments by lazy { Attachments(this) }
    private val vault by lazy { Vault(this) }
    private var syncChannel: MethodChannel? = null
    private var recording: ScreenRecord? = null

    val keysSliding: Int get() = keyboard.keysSliding

    override fun onCreate(savedInstanceState: Bundle?) {
        updates.readLaunch(intent)
        super.onCreate(savedInstanceState)
        if (UpdateNotice.streamEnabled(applicationContext)) {
            UpdateCheck.retire(applicationContext)
            Push.keepReleaseAnnouncements(applicationContext)
        } else {
            UpdateCheck.keep(applicationContext)
        }
        carry.attach()
        useFastestRefreshRate()
        wakeFor(intent)
        SelfUpdate.answer(this, intent, updates::refused)
    }

    /** The reminder over the lock screen, while one is up. */
    private val cover by lazy { ReminderCover(this, ::answered) }

    /**
     * A reminder's own intent — the one the notification plugin puts on it,
     * for a tap and for taking the screen — puts the reminder up full screen,
     * over the lock screen, but only while the phone is locked or asleep: a
     * tap with the phone in use opens the task instead (Dart asks
     * `covered`). Leaving the app, or answering, gives the lock screen back:
     * the app is never left showing on a locked phone.
     */
    private fun wakeFor(intent: Intent?) {
        if (intent?.action != REMINDER_ACTION || !isLocked()) return
        if (cover.show(intent)) overLock(true)
    }

    private fun isLocked(): Boolean {
        val keyguard = getSystemService(KeyguardManager::class.java)
        val power = getSystemService(PowerManager::class.java)
        return keyguard?.isKeyguardLocked == true || power?.isInteractive == false
    }

    /**
     * The reminder has been answered or put aside: off the lock screen, and
     * out of the way if the phone is still locked, so it goes back to its
     * lock screen rather than to the app.
     */
    private fun answered() {
        cover.hide()
        overLock(false)
        val keyguard = getSystemService(KeyguardManager::class.java)
        if (keyguard?.isKeyguardLocked == true) moveTaskToBack(true)
    }

    @Deprecated("Flutter's activity still routes Back through here")
    override fun onBackPressed() {
        if (cover.shown) answered() else super.onBackPressed()
    }

    private fun overLock(on: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(on)
            setTurnScreenOn(on)
        } else {
            @Suppress("DEPRECATION")
            val flags = WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            if (on) window.addFlags(flags) else window.clearFlags(flags)
        }
    }

    override fun onDestroy() {
        // A recording going keeps what it has.
        recording?.release()
        super.onDestroy()
    }

    override fun onResume() {
        super.onResume()
        Push.inFront = true
    }

    override fun onPause() {
        Push.inFront = false
        super.onPause()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        // The keyboard may have gone while another window had focus.
        if (hasFocus) window.decorView.requestApplyInsets()
    }

    override fun onStop() {
        super.onStop()
        keyboard.stopped()
        overLock(false)
        if (leftForGood()) LauncherIcon.pick(this)
    }

    /**
     * Whether this stop is the user leaving Caldo rather than something
     * opening over it, which is the only moment the launcher icon can be
     * switched (LauncherIcon): Android closes a task whose launcher entry
     * is switched off. Done on opening, it threw the first launch back to
     * the home screen; on onUserLeaveHint, it did the same under the
     * notification permission's prompt, which counts as the user leaving.
     * So: the screen still on (switched as it goes off, unlocking would
     * land on the home screen), and nothing of another app's over this one
     * in its own task — the backup's document picker, an event opened in
     * the calendar app — which would be closed along with it.
     */
    private fun leftForGood(): Boolean {
        if (isChangingConfigurations) return false
        if (!(getSystemService(POWER_SERVICE) as PowerManager).isInteractive) return false
        val top = (getSystemService(ACTIVITY_SERVICE) as android.app.ActivityManager)
            .appTasks.firstOrNull { it.taskInfo.taskId == taskId }?.taskInfo?.topActivity
        return top?.className == MainActivity::class.java.name
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        keyboard.listen(messenger)
        updates.listen(messenger)
        launches.listen(messenger)
        calendars.listen(messenger)
        pairing.listen(messenger)
        backups.listen(messenger)
        syncChannel = DailySync.listen(applicationContext, messenger)
        MethodChannel(messenger, "caldo/attachments").setMethodCallHandler { call, result ->
            attachments.call(call, result)
        }
        MethodChannel(messenger, "caldo/vault").setMethodCallHandler { call, result ->
            vault.call(call, result)
        }
        MethodChannel(messenger, "caldo/record").let { channel ->
            val recording = ScreenRecord(this, channel)
            this.recording = recording
            channel.setMethodCallHandler { call, result -> recording.call(call, result) }
        }
        Push.listen(applicationContext, messenger)
        ReminderChannel(this) { cover.shown }.listen(messenger)
    }

    // The delegate detaches the Activity now. Dart must stay alive long
    // enough to finish writing any token that its refresh just rotated.
    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        pairing.cancel()
        val sync = syncChannel
        syncChannel = null
        Push.dart = null
        super.cleanUpFlutterEngine(flutterEngine)
        Handler(Looper.getMainLooper()).post {
            // Run after the embedding detaches the Activity and its plugins.
            if (sync == null) flutterEngine.destroy()
            else DailySync.retire(sync, flutterEngine::destroy)
        }
    }

    @Deprecated("Flutter's activity is not an AndroidX one, so it has no result API")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (attachments.answered(requestCode, resultCode, data)) return
        if (recording?.answered(requestCode, resultCode, data) == true) return
        backups.answered(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val granted = grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
        if (attachments.permissionAnswered(requestCode, granted)) return
        pairing.permissionAnswered(requestCode, granted)
        calendars.permissionAnswered(requestCode, granted)
    }

    override fun onNewIntent(intent: Intent) {
        if (SelfUpdate.answer(this, intent, updates::refused)) return
        // Before the plugins hear of it, so the cover is up by the time Dart
        // asks whether the reminder is on one.
        wakeFor(intent)
        super.onNewIntent(intent)
        if (!updates.open(intent)) launches.open(intent)
    }

    @Suppress("DEPRECATION")
    private fun useFastestRefreshRate() {
        val display =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) display
            else windowManager.defaultDisplay
        val current = display?.mode ?: return
        val fastest = display.supportedModes
            ?.filter {
                it.physicalWidth == current.physicalWidth &&
                    it.physicalHeight == current.physicalHeight
            }
            ?.maxByOrNull { it.refreshRate }
            ?: return
        if (fastest.modeId == current.modeId) return
        window.attributes = window.attributes.apply {
            preferredDisplayModeId = fastest.modeId
        }
    }

    private companion object {
        /** What the notification plugin calls the intent on a reminder. */
        const val REMINDER_ACTION = "SELECT_NOTIFICATION"
    }
}
