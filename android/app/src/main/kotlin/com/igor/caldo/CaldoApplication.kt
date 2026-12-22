package com.igor.caldo

import android.app.Application
import android.content.SharedPreferences
import android.content.res.Configuration

/**
 * Redraws the home-screen widget whenever what it shows changes.
 *
 * The widget's copy of the agenda is written by Dart, from whichever engine
 * made the change — the app's own, the one a reminder's button starts, or
 * the widget's ([Headless]) — and only the app's has a channel of ours on
 * it. So nobody tells the widget anything: it is redrawn here, from the
 * preferences the copy is written to, which every engine in the process
 * shares.
 */
class CaldoApplication : Application() {
    private var widgetAccount: WidgetAccount? = null

    // Held here because the preferences only keep a weak hold on it.
    private val watcher = SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
        if (key == WidgetAccount.SESSION || key == WidgetAccount.SERVER) {
            val account = WidgetAccount.read(this)
            if (account != widgetAccount) {
                widgetAccount = account
                val prefs = TodayWidget.prefs(this)
                val chats = TodayWidget.objectIn(prefs.getString(WidgetAccount.CHATS, null))
                if (chats != null && account?.matches(chats) != true) {
                    prefs.edit().remove(WidgetAccount.CHATS).apply()
                }
                TodayWidget.refresh(this)
            }
        } else if (key in WATCHED) {
            TodayWidget.refresh(this)
        }
    }

    override fun onCreate() {
        super.onCreate()
        widgetAccount = WidgetAccount.read(this)
        TodayWidget.prefs(this).registerOnSharedPreferenceChangeListener(watcher)
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        TodayWidget.refresh(this)
    }

    private companion object {
        /** The copy itself, and the two settings that change how it reads. */
        val WATCHED = setOf(
            TodayWidget.KEY, TodayWidget.KEY_SHOW_DONE, TodayWidget.KEY_24_HOUR,
            WidgetAppearance.KEY, WidgetAccount.CHATS,
        )
    }
}
