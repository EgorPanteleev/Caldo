package com.igor.caldo

import android.content.Context
import android.content.res.Configuration
import org.json.JSONObject

/** The colours and main tabs last published by Flutter's settings. */
class WidgetAppearance(context: Context) {
    private val prefs = TodayWidget.prefs(context)
    private val saved = TodayWidget.objectIn(prefs.getString(KEY, null))
    private val dark = when (saved?.optString("mode") ?: prefs.getString("flutter.theme_mode", null)) {
        "light" -> false
        "system" -> context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
        else -> true
    }
    private val palette = saved?.optJSONObject(if (dark) "dark" else "light")
    private val labels = saved?.optJSONObject("labels")

    val visible = saved?.optJSONArray("visible")?.let { list ->
        WidgetTab.entries.filter { tab ->
            tab == WidgetTab.SETTINGS || (0 until list.length()).any { list.optString(it) == tab.key }
        }
    } ?: WidgetTab.entries
    val monday = saved?.optBoolean("monday", true) ?: true
    val hasSchedule = saved?.optBoolean("schedule", true) ?: true

    private fun colour(key: String, night: Long, day: Long) =
        (palette?.optLong(key, if (dark) night else day) ?: if (dark) night else day).toInt()

    fun label(key: String, fallback: String) = labels?.optString(key, fallback) ?: fallback

    val ground = colour("ground", 0xFF111112, 0xFFF7F7F8)
    val calendar = colour("calendar", 0xFF111112, 0xFFFFFFFF)
    fun bar(tab: WidgetTab) = colour(
        if (tab == WidgetTab.CALENDAR) "calendarBar" else "bar", 0xFF26262A, 0xFFF1F1F3,
    )
    fun selection(tab: WidgetTab) = colour(
        if (tab == WidgetTab.CALENDAR) "calendarSelection" else "selection", 0xFF404045, 0xFFCDCDD4,
    )
    val rim = colour("rim", 0xFF49494E, 0xFFC2C2CA)
    val dayBadge = colour("dayBadge", 0xFFE9E9EB, 0xFF18181B)
    val text = colour("text", 0xFFE9E9EB, 0xFF18181B)
    val muted = colour("muted", 0xFF9B9BA1, 0xFF5C5D6B)
    val overdue = colour("overdue", 0xFFE05252, 0xFFE05252)
    val weekend = colour("weekend", 0xFFE05252, 0xFFE05252)

    companion object {
        const val KEY = "flutter.widget_appearance"
    }
}

data class WidgetAccount(val user: String, val server: String?) {
    fun matches(copy: JSONObject): Boolean =
        copy.optString("user") == user &&
            (if (copy.isNull("server")) null else copy.optString("server")) == server

    companion object {
        const val SESSION = "flutter.sync_session"
        const val SERVER = "flutter.sync_server"
        const val CHATS = "flutter.widget_chats"

        fun read(context: Context): WidgetAccount? {
            val prefs = TodayWidget.prefs(context)
            val user = TodayWidget.objectIn(prefs.getString(SESSION, null))
                ?.optJSONObject("user")?.optString("id")?.takeIf { it.isNotEmpty() } ?: return null
            return WidgetAccount(user, prefs.getString(SERVER, null))
        }
    }
}
