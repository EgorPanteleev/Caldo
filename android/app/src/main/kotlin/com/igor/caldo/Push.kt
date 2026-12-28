package com.igor.caldo

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.google.firebase.FirebaseApp
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/** Old device registrations may still receive data intended for other features. */
class PushService : FirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        if (message.data["kind"] == "release") {
            Push.showRelease(this, message.data)
        }
    }
}

object Push {
    private const val RELEASE_TOPIC = "caldo-releases-v1"
    private val main = Handler(Looper.getMainLooper())

    fun keepReleaseAnnouncements(context: Context) {
        if (FirebaseApp.getApps(context).isEmpty()) return
        FirebaseMessaging.getInstance().subscribeToTopic(RELEASE_TOPIC)
    }

    fun showRelease(context: Context, data: Map<String, String>) {
        main.post { UpdateNotice.receive(context.applicationContext, data) }
    }
}
