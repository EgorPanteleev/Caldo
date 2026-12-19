package com.igor.caldo

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.RemoteViews
import org.json.JSONArray
import org.json.JSONObject
import java.time.DayOfWeek
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Locale
import kotlin.math.roundToInt

/**
 * The home-screen widget shows today's agenda, the full schedule, or
 * undated tasks. Its ticks work without opening the app.
 *
 * It draws from a copy of the agenda the app leaves in its preferences
 * (`today_widget.dart`), and is redrawn whenever that copy changes
 * ([CaldoApplication]). A tick is shown at once, in the copy, and then done
 * for real by Dart on an engine of its own ([Headless]) — which writes the
 * task, puts its alarm right and leaves a fresh copy behind it.
 */
class TodayWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        for (id in ids) manager.updateAppWidget(id, views(context, manager, id))
    }

    // Resized: the cards are placed by their measured heights, and a title
    // that wraps at one width need not at another.
    override fun onAppWidgetOptionsChanged(
        context: Context,
        manager: AppWidgetManager,
        id: Int,
        options: Bundle,
    ) {
        manager.updateAppWidget(id, views(context, manager, id))
    }

    override fun onDeleted(context: Context, ids: IntArray) {
        val edit = tabs(context).edit()
        for (id in ids) {
            edit.remove(id.toString()).remove("day:$id")
            TodayWidgetRuns.forget(id)
        }
        edit.apply()
    }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            ACTION_TAB, ACTION_DAY -> {
                val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
                val manager = AppWidgetManager.getInstance(context)
                if (manager.getAppWidgetInfo(id)?.provider != ComponentName(context, TodayWidget::class.java)) return
                val appearance = WidgetAppearance(context)
                val selection = tabs(context)
                val active = WidgetTab.selected(selection.getString(id.toString(), null), appearance.visible)
                if (intent.action == ACTION_TAB) {
                    val tab = WidgetTab.fromKey(intent.getStringExtra(EXTRA_TAB)) ?: return
                    if (tab == active || tab !in appearance.visible) return
                    selection.edit().putString(id.toString(), tab.key).apply()
                } else {
                    val day = intent.getStringExtra(EXTRA_DAY) ?: return
                    if (active != WidgetTab.CALENDAR ||
                        WidgetTab.week(LocalDate.now(), appearance.monday).none { it.toString() == day }
                    ) return
                    selection.edit().putString("day:$id", day).apply()
                }
                TodayWidgetRuns.forget(id)
                manager.updateAppWidget(id, views(context, manager, id))
            }
            ACTION_ITEM -> {
                if (intent.getStringExtra(EXTRA_OP) == OP_CHAT) {
                    val chat = intent.getStringExtra(Push.EXTRA_OPEN_CHAT) ?: return
                    if (chats(context).none { it.optString("id") == chat }) return
                    context.startActivity(openApp(context, null).putExtra(Push.EXTRA_OPEN_CHAT, chat))
                    return
                }
                val id = intent.getLongExtra(EXTRA_TASK, -1)
                if (id < 0) return
                when (intent.getStringExtra(EXTRA_OP)) {
                    // The box says what it now is, where it is a box; an
                    // older phone's tick is a plain tap, and turns over.
                    OP_TOGGLE -> tick(
                        context,
                        id,
                        if (intent.hasExtra(RemoteViews.EXTRA_CHECKED)) {
                            intent.getBooleanExtra(RemoteViews.EXTRA_CHECKED, false)
                        } else if (intent.hasExtra(EXTRA_DONE)) {
                            intent.getBooleanExtra(EXTRA_DONE, false)
                        } else {
                            null
                        },
                        intent.getStringExtra(EXTRA_OCCURRENCE),
                    )
                    OP_OPEN -> context.startActivity(openApp(context, id))
                    OP_EVENT -> try {
                        context.startActivity(
                            PhoneEvents.view(
                                intent.getLongExtra(EXTRA_EVENT, -1),
                                intent.getLongExtra(EXTRA_BEGIN, 0),
                                intent.getLongExtra(EXTRA_END, 0),
                            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                        )
                    } catch (_: android.content.ActivityNotFoundException) {
                        // No app on the phone keeps a calendar to open it in.
                    }
                }
            }
            ACTION_WAKE -> refresh(context)
            else -> super.onReceive(context, intent)
        }
    }

    /**
     * Ticks [id] — or takes the tick back — as [done] says, or turns it
     * over when the tap does not say.
     *
     * Played step for step as the app plays it (`TaskProvider.toggleDone`).
     * From Android 12 the box is a checkbox the launcher animates itself the
     * moment it is tapped, the square filling and the check drawn through
     * it. [SETTLE] after the tap — the tick and then a beat — the card is
     * crossed out. A card that stays in its run holds there [HOLD] and then
     * slides to the end of its day; one that leaves its run — out of the
     * backlog, rolling on to its next date — fades while the cards after it
     * close up, over [LEAVE]. Taken back, a tick is un-crossed at once and
     * the run read back once the box has emptied.
     *
     * The moves are worked out here, in the copy, rather than waited for:
     * Dart writes the task only once the card has gone where it is going,
     * and its copy, landing tens of milliseconds later, then says what is
     * already shown. Asked any sooner, a warm engine's copy rebuilt the row
     * before its square had filled. The receiver is held open until Dart has
     * finished, or the process could be let go mid-write.
     */
    private fun tick(context: Context, id: Long, done: Boolean?, occurrence: String?) {
        val task = task(context, id) ?: return
        if (occurrence != null && task.optString("occurrence") != occurrence) {
            refresh(context)
            return
        }
        val ticking = done ?: !task.getBoolean("done")
        val pending = goAsync()
        val main = Handler(Looper.getMainLooper())
        val args = mutableMapOf<String, Any>("id" to id, "done" to ticking)
        if (occurrence != null) args["occurrence"] = occurrence
        // A last drawing once Dart is done, should its copy say nothing new:
        // a card that was leaving is shown again if it has only rolled on.
        val write = Runnable {
            Headless.call(context, "toggle", args) {
                refresh(context)
                pending.finish()
            }
        }
        if (!ticking) {
            mark(context, id, false)
            main.postDelayed(write, UNSETTLE)
            return
        }
        val prefs = prefs(context)
        val leaves = (!task.isNull("day") && task.getString("day") < today()) ||
            task.optBoolean("repeats") ||
            !prefs.getBoolean(KEY_SHOW_DONE, true)
        main.postDelayed({
            if (leaves) TodayWidgetRuns.leaving.add(id)
            mark(context, id, true)
        }, SETTLE)
        if (leaves) {
            main.postDelayed({
                TodayWidgetRuns.leaving.remove(id)
                write.run()
            }, SETTLE + LEAVE)
        } else {
            main.postDelayed({
                last(context, id)
                write.run()
            }, SETTLE + HOLD)
        }
    }

    /** Task [id] as the copy has it. */
    private fun task(context: Context, id: Long): JSONObject? {
        val copy = prefs(context).getString(KEY, null) ?: return null
        val tasks = JSONObject(copy).getJSONArray("tasks")
        for (i in 0 until tasks.length()) {
            if (tasks.getJSONObject(i).getLong("id") == id) return tasks.getJSONObject(i)
        }
        return null
    }

    private fun today() = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Calendar.getInstance().time)

    /** Shows [id] ticked or not in the copy, ahead of Dart's own. */
    private fun mark(context: Context, id: Long, done: Boolean) {
        edit(context) { tasks ->
            for (i in 0 until tasks.length()) {
                val task = tasks.getJSONObject(i)
                if (task.getLong("id") == id) task.put("done", done)
            }
        }
    }

    /**
     * Moves [id] to the end of its day in the copy, where the app puts a
     * task just ticked: after its day's open tasks and after every task
     * ticked before it.
     */
    private fun last(context: Context, id: Long) {
        edit(context) { tasks ->
            val at = (0 until tasks.length()).firstOrNull { tasks.getJSONObject(it).getLong("id") == id }
                ?: return@edit
            val task = tasks.getJSONObject(at)
            val day = task.get("day")
            tasks.remove(at)
            val end = (0 until tasks.length()).lastOrNull { tasks.getJSONObject(it).get("day") == day }
            // A JSONArray only appends; the rest is moved along by hand.
            val to = if (end == null) at else end + 1
            tasks.put(task)
            for (i in tasks.length() - 1 downTo to + 1) tasks.put(i, tasks.getJSONObject(i - 1))
            tasks.put(to, task)
        }
    }

    private fun edit(context: Context, change: (JSONArray) -> Unit) {
        val prefs = prefs(context)
        val copy = prefs.getString(KEY, null) ?: return
        val json = JSONObject(copy)
        change(json.getJSONArray("tasks"))
        prefs.edit().putString(KEY, json.toString()).apply()
    }

    companion object {
        const val ACTION_ITEM = "com.igor.caldo.widget.ITEM"
        private const val ACTION_TAB = "com.igor.caldo.widget.TAB"
        private const val ACTION_DAY = "com.igor.caldo.widget.DAY"
        private const val EXTRA_TAB = "tab"
        private const val EXTRA_DAY = "day"
        private const val OP_CHAT = "chat"
        // Named for what it first woke the widget for; kept, since a wake
        // already booked carries it.
        const val ACTION_WAKE = "com.igor.caldo.widget.MIDNIGHT"
        const val EXTRA_OP = "op"
        const val EXTRA_TASK = "task"
        const val EXTRA_DONE = "done"
        const val EXTRA_OCCURRENCE = "occurrence"
        const val OP_TOGGLE = "toggle"
        const val OP_OPEN = "open"
        const val OP_EVENT = "event"
        const val EXTRA_EVENT = "event"
        const val EXTRA_BEGIN = "begin"
        const val EXTRA_END = "end"

        /**
         * From the tap to the card being crossed out: the tick drawn, then
         * a beat (`TaskProvider.settle` and `linger`).
         */
        const val SETTLE = 490L

        /** From a tick taken back to the run read back (`TaskProvider.settle`). */
        const val UNSETTLE = 240L

        /** From crossed out to moving to the end of its day (`TaskProvider.hold`). */
        const val HOLD = 150L

        /** How long a leaving card takes to fade and close up (`TaskProvider.leave`). */
        const val LEAVE = 280L

        /** Read by [MainActivity]: the task a tap asked to have opened. */
        const val EXTRA_OPEN_TASK = "caldo.open_task"

        /** Read by [MainActivity]: the add button was tapped. */
        const val EXTRA_NEW_TASK = "caldo.new_task"
        const val EXTRA_OPEN_TAB = "caldo.open_tab"
        const val EXTRA_NEW_DAY = "caldo.new_day"

        /** Where the app leaves the copy, as `shared_preferences` writes it. */
        const val PREFS = "FlutterSharedPreferences"
        const val KEY = "flutter.today_widget"
        const val KEY_SHOW_DONE = "flutter.show_completed"
        const val KEY_24_HOUR = "flutter.use_24_hour"

        fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

        private fun tabs(context: Context) = context.getSharedPreferences("widget_tabs", Context.MODE_PRIVATE)

        /**
         * The language the app is speaking, which the copy carries: the
         * widget is drawn by the launcher in the phone's language, and the
         * one chosen in Caldo's Settings need not be that.
         */
        fun language(context: Context): Locale {
            val prefs = prefs(context)
            val code = objectIn(prefs.getString(WidgetAppearance.KEY, null))?.optString("lang")
                ?.takeIf { it.isNotEmpty() } ?: objectIn(prefs.getString(KEY, null))?.optString("lang")
            return if (code.isNullOrEmpty()) Locale.getDefault() else Locale(code)
        }

        /** [context] answering in [locale], for the widget's own words. */
        fun speaking(context: Context, locale: Locale): Context =
            context.createConfigurationContext(
                Configuration(context.resources.configuration).apply { setLocale(locale) },
            )

        /**
         * A date pattern for [skeleton] — which fields, in no order — as
         * [locale] orders and punctuates them: "d MMMM" is "2 ноября" in
         * Russian and "2. November" in German. English keeps the order
         * the app writes it in, day before month.
         */
        fun pattern(locale: Locale, skeleton: String, english: String): String =
            if (locale.language == "en") english
            else android.text.format.DateFormat.getBestDateTimePattern(locale, skeleton)

        /** "понедельник" opens a line as "Понедельник". */
        fun capitalised(text: String, locale: Locale) =
            text.replaceFirstChar { if (it.isLowerCase()) it.titlecase(locale) else it.toString() }

        /** Redraws every copy of the widget on the home screen. */
        fun refresh(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, TodayWidget::class.java))
            if (ids.isEmpty()) return
            for (id in ids) manager.updateAppWidget(id, views(context, manager, id))
        }

        fun objectIn(value: String?): JSONObject? =
            value?.let { runCatching { JSONObject(it) }.getOrNull() }

        private fun chats(context: Context): List<JSONObject> {
            val account = WidgetAccount.read(context) ?: return emptyList()
            val copy = objectIn(prefs(context).getString(WidgetAccount.CHATS, null)) ?: return emptyList()
            if (!account.matches(copy)) return emptyList()
            val rows = copy.optJSONArray("chats") ?: return emptyList()
            return (0 until minOf(rows.length(), 8)).mapNotNull(rows::optJSONObject)
        }

        private fun widgetTap(context: Context, id: Int, action: String, key: String, value: String) =
            PendingIntent.getBroadcast(
                context,
                id,
                Intent(context, TodayWidget::class.java)
                    .setAction(action)
                    .setData(Uri.parse("caldo://widget/$key/$value"))
                    .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                    .putExtra(key, value),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )

        private fun openTab(context: Context, tab: WidgetTab) = PendingIntent.getActivity(
            context, tab.label, openApp(context, null).putExtra(EXTRA_OPEN_TAB, tab.key),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        private fun RemoteViews.tint(view: Int, colour: Int) = setInt(view, "setColorFilter", colour)

        private fun RemoteViews.selected(context: Context, view: Int, active: Boolean) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                setCharSequence(view, "setStateDescription", if (active) context.getText(R.string.widget_tab_selected) else null)
            }
        }

        private fun views(context: Context, manager: AppWidgetManager, id: Int): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_today)
            val locale = language(context)
            val words = speaking(context, locale)
            val appearance = WidgetAppearance(context)
            val tab = WidgetTab.selected(tabs(context).getString(id.toString(), null), appearance.visible)
            val today = LocalDate.now()
            val week = WidgetTab.week(today, appearance.monday)
            val day = week.firstOrNull { it.toString() == tabs(context).getString("day:$id", null) } ?: today
            val agenda = tab == WidgetTab.TASKS || tab == WidgetTab.CALENDAR
            val runs = if (agenda) TodayWidgetRuns(context, id, appearance, day.takeIf { tab == WidgetTab.CALENDAR })
                .apply { load() } else null
            if (runs != null) wake(context, runs.nextLate)
            val overdue = runs?.hasOverdue ?: hasOverdue(context, today.toString())
            views.setInt(
                R.id.widget_ground, "setBackgroundColor",
                if (tab == WidgetTab.CALENDAR) appearance.calendar else appearance.ground,
            )
            views.tint(R.id.widget_bar_fill, appearance.bar(tab))
            views.tint(R.id.widget_bar_rim, appearance.rim)
            views.removeAllViews(R.id.widget_tabs)
            fun label(choice: WidgetTab) = appearance.label(choice.key, words.getString(choice.label))
            for (choice in appearance.visible) {
                val active = choice == tab
                val ink = if (active) appearance.text else appearance.muted
                val button = RemoteViews(context.packageName, R.layout.widget_tab)
                button.setContentDescription(R.id.widget_tab, label(choice))
                button.selected(words, R.id.widget_tab, active)
                button.setTextViewText(R.id.widget_tab_label, label(choice))
                button.setTextColor(R.id.widget_tab_label, ink)
                button.setImageViewResource(R.id.widget_tab_icon, if (active) choice.activeIcon else choice.icon)
                button.tint(R.id.widget_tab_icon, ink)
                button.tint(R.id.widget_tab_selection, appearance.selection(tab))
                button.setViewVisibility(R.id.widget_tab_selection, if (active) View.VISIBLE else View.GONE)
                if (choice == WidgetTab.TASKS) {
                    button.setViewVisibility(R.id.widget_tab_tick, View.VISIBLE)
                    button.setInt(R.id.widget_tab_tick, "setImageAlpha", if (active) 255 else 175)
                }
                val lateTab = if (appearance.hasSchedule) WidgetTab.TASKS else WidgetTab.CALENDAR
                val dot = overdue && choice == lateTab
                button.setViewVisibility(R.id.widget_tab_dot, if (dot) View.VISIBLE else View.GONE)
                button.tint(R.id.widget_tab_dot, appearance.overdue)
                button.setOnClickPendingIntent(R.id.widget_tab, widgetTap(context, id, ACTION_TAB, EXTRA_TAB, choice.key))
                views.addView(R.id.widget_tabs, button)
            }

            val header = when (tab) {
                WidgetTab.TASKS -> appearance.label("schedule", words.getString(R.string.widget_schedule))
                WidgetTab.CALENDAR -> capitalised(
                    day.format(DateTimeFormatter.ofPattern(pattern(locale, "yMMMM", "MMMM yyyy"), locale)), locale,
                )
                else -> label(tab)
            }
            views.setTextViewText(R.id.widget_title_bar, header)
            views.setTextColor(R.id.widget_title_bar, appearance.text)
            views.setOnClickPendingIntent(R.id.widget_title_bar, openTab(context, tab))
            views.setViewVisibility(R.id.widget_add, if (agenda) View.VISIBLE else View.GONE)
            views.tint(R.id.widget_add_icon, appearance.text)
            views.tint(R.id.widget_add_fill, appearance.bar(tab))
            views.tint(R.id.widget_add_rim, appearance.rim)
            views.setContentDescription(R.id.widget_add, words.getString(R.string.widget_new_task))
            views.setOnClickPendingIntent(
                R.id.widget_add,
                PendingIntent.getActivity(
                    context, 2, openApp(context, null)
                        .setData(Uri.parse("caldo://widget/add/$id"))
                        .putExtra(EXTRA_NEW_TASK, true)
                        .putExtra(EXTRA_NEW_DAY, day.toString().takeIf { tab == WidgetTab.CALENDAR }),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )

            views.setViewVisibility(R.id.widget_week, if (tab == WidgetTab.CALENDAR) View.VISIBLE else View.GONE)
            views.removeAllViews(R.id.widget_week)
            if (tab == WidgetTab.CALENDAR) {
                val weekday = DateTimeFormatter.ofPattern("EEE", locale)
                val date = DateTimeFormatter.ofLocalizedDate(java.time.format.FormatStyle.FULL).withLocale(locale)
                for (d in week) {
                    val cell = RemoteViews(context.packageName, R.layout.widget_day)
                    cell.setTextViewText(R.id.widget_weekday, d.format(weekday))
                    cell.setTextColor(R.id.widget_weekday, if (d.dayOfWeek == DayOfWeek.SUNDAY) appearance.weekend else appearance.muted)
                    cell.setTextViewText(R.id.widget_day_number, d.format(DateTimeFormatter.ofPattern("d", locale)))
                    cell.setTextColor(R.id.widget_day_number, if (d.dayOfWeek == DayOfWeek.SUNDAY) appearance.weekend else appearance.text)
                    cell.setContentDescription(R.id.widget_day, d.format(date))
                    cell.selected(words, R.id.widget_day, d == day)
                    cell.setViewVisibility(R.id.widget_day_dot, if (d == day) View.VISIBLE else View.INVISIBLE)
                    cell.tint(R.id.widget_day_dot, appearance.text)
                    cell.setOnClickPendingIntent(R.id.widget_day, widgetTap(context, id, ACTION_DAY, EXTRA_DAY, d.toString()))
                    views.addView(R.id.widget_week, cell)
                }
            }

            val agents = if (tab == WidgetTab.AGENTS) chats(context) else emptyList()
            val hasRows = runs?.isEmpty == false || agents.isNotEmpty()
            fun populate(parent: RemoteViews, container: Int) {
                if (runs != null) {
                    runs.addTo(parent, container, cardWidth(context, manager, id))
                } else {
                    parent.removeAllViews(container)
                    if (agents.isNotEmpty()) parent.addView(container, agentRows(context, agents, appearance))
                }
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val items = RemoteViews.RemoteCollectionItems.Builder().setHasStableIds(true).setViewTypeCount(1)
                if (hasRows) {
                    val page = RemoteViews(context.packageName, R.layout.widget_page)
                    populate(page, R.id.widget_page)
                    items.addItem(tab.ordinal * 100L + if (tab == WidgetTab.CALENDAR) day.dayOfMonth else 0, page)
                }
                views.setRemoteAdapter(R.id.widget_list, items.build())
                views.setPendingIntentTemplate(
                    R.id.widget_list,
                    PendingIntent.getBroadcast(
                        context, 0, Intent(context, TodayWidget::class.java).setAction(ACTION_ITEM),
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
                    ),
                )
            } else {
                populate(views, R.id.widget_runs)
            }
            val open = words.getString(R.string.widget_open)
            val empty = when (tab) {
                WidgetTab.TASKS -> words.getString(R.string.widget_nothing)
                WidgetTab.CALENDAR -> appearance.label("emptyDay", words.getString(R.string.widget_nothing_on_day))
                WidgetTab.VAULT -> appearance.label("vaultLocked", words.getString(R.string.widget_vault_locked)) + "\n" + open
                WidgetTab.SETTINGS -> open
                WidgetTab.AGENTS -> if (WidgetAccount.read(context) == null)
                    appearance.label("agentsSignIn", words.getString(R.string.widget_agents_sign_in))
                else appearance.label("noChats", words.getString(R.string.widget_no_chats))
            }
            views.setTextViewText(R.id.widget_empty, empty)
            views.setTextColor(R.id.widget_empty, appearance.muted)
            views.setViewVisibility(R.id.widget_empty, if (hasRows) View.GONE else View.VISIBLE)
            views.setOnClickPendingIntent(R.id.widget_empty, openTab(context, tab))
            return views
        }

        private fun agentRows(context: Context, chats: List<JSONObject>, appearance: WidgetAppearance): RemoteViews {
            val rows = RemoteViews(context.packageName, R.layout.widget_agents)
            for (chat in chats) {
                val id = chat.optString("id")
                val row = RemoteViews(context.packageName, R.layout.widget_agent)
                row.setTextViewText(R.id.widget_agent_title, chat.optString("title"))
                row.setTextColor(R.id.widget_agent_title, appearance.text)
                row.tint(R.id.widget_agent_icon, appearance.muted)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    row.setOnClickFillInIntent(
                        R.id.widget_agent, Intent().putExtra(EXTRA_OP, OP_CHAT).putExtra(Push.EXTRA_OPEN_CHAT, id),
                    )
                } else {
                    row.setOnClickPendingIntent(
                        R.id.widget_agent,
                        PendingIntent.getBroadcast(
                            context, 0, Intent(context, TodayWidget::class.java).setAction(ACTION_ITEM)
                                .setData(Uri.parse("caldo://widget/chat/$id")).putExtra(EXTRA_OP, OP_CHAT)
                                .putExtra(Push.EXTRA_OPEN_CHAT, id),
                            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                        ),
                    )
                }
                rows.addView(R.id.widget_agents_rows, row)
            }
            return rows
        }

        private fun hasOverdue(context: Context, today: String): Boolean {
            val rows = objectIn(prefs(context).getString(KEY, null))?.optJSONArray("tasks") ?: return false
            return (0 until rows.length()).any {
                val row = rows.getJSONObject(it)
                !row.optBoolean("done") && !row.isNull("day") && row.optString("day") < today
            }
        }

        /**
         * How wide widget [id]'s cards are, in pixels: its width on the home
         * screen as the phone is held now, less its padding. The launcher
         * reports the width upright as the least and on its side as the
         * most.
         */
        private fun cardWidth(context: Context, manager: AppWidgetManager, id: Int): Int {
            val res = context.resources
            val options = manager.getAppWidgetOptions(id)
            val dp = options.getInt(
                if (res.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE) {
                    AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH
                } else {
                    AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH
                },
            )
            val width = if (dp > 0) dp * res.displayMetrics.density else res.displayMetrics.widthPixels.toFloat()
            return (width - 2 * res.getDimension(R.dimen.widget_padding)).roundToInt()
        }

        /**
         * The app brought forward — onto [task]'s form when there is one.
         * Brought forward rather than started again: a Caldo already open
         * is handed the request ([MainActivity.onNewIntent]).
         */
        private fun openApp(context: Context, task: Long?) =
            Intent(context, MainActivity::class.java).apply {
                addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP,
                )
                if (task != null) putExtra(EXTRA_OPEN_TASK, task)
            }

        /**
         * Books the widget's next drawing for when what it shows changes
         * with the clock alone, the copy being the same: at midnight, since
         * the runs are sorted into Today, Tomorrow and the rest as it is
         * drawn and yesterday's Today is not today's; or sooner, at [late],
         * when a task of today's comes due and its time turns red, as it
         * does in the app.
         *
         * Booked on every drawing, the one it wakes included, so each wake
         * books the next. Not a wakeup: a phone asleep is shown the change
         * when it wakes. Exact where Caldo may be (its reminders need it):
         * a plain alarm may come as late as three quarters of the wait
         * again, which left a task due this evening black for hours.
         */
        private fun wake(context: Context, late: Long?) {
            val midnight = Calendar.getInstance().apply {
                add(Calendar.DAY_OF_MONTH, 1)
                set(Calendar.HOUR_OF_DAY, 0)
                set(Calendar.MINUTE, 0)
                set(Calendar.SECOND, 5)
                set(Calendar.MILLISECOND, 0)
            }.timeInMillis
            // A second into its minute, so it is drawn as due.
            val at = if (late != null) minOf(late + 1_000, midnight) else midnight
            val alarm = context.getSystemService(AlarmManager::class.java) ?: return
            val drawing = PendingIntent.getBroadcast(
                context,
                3,
                Intent(context, TodayWidget::class.java).setAction(ACTION_WAKE),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S || alarm.canScheduleExactAlarms()) {
                alarm.setExact(AlarmManager.RTC, at, drawing)
            } else {
                alarm.set(AlarmManager.RTC, at, drawing)
            }
        }
    }
}

/**
 * Runs Dart for the widget while the app may not be open, on one engine
 * kept for the life of the process and fed one request at a time.
 *
 * One engine rather than one per tap: two ticks in quick succession on two
 * engines would each redraw the widget from their own read of the database,
 * and whichever finished last would win even if it read first.
 */
object Headless {
    private const val CHANNEL = "caldo/headless"

    /** Long enough for a cold engine; short of the receiver's own limit. */
    private const val PATIENCE = 9_000L

    private class Request(val method: String, val args: Map<String, Any>, val done: (Any?) -> Unit)

    private var channel: io.flutter.plugin.common.MethodChannel? = null
    private var ready = false
    private val waiting = ArrayDeque<Request>()
    private val main = Handler(Looper.getMainLooper())

    /** [done] is given Dart's answer, or null if the wait ran out. */
    fun call(
        context: Context,
        method: String,
        args: Map<String, Any>,
        patience: Long = PATIENCE,
        settled: () -> Unit = {},
        done: (Any?) -> Unit,
    ) {
        // Once only, whether Dart answers or the wait runs out.
        var finished = false
        val once = { result: Any? ->
            if (!finished) {
                finished = true
                done(result)
            }
        }
        main.postDelayed({ once(null) }, patience)
        waiting.addLast(Request(method, args) { result ->
            // Timing out the caller does not stop Dart's work.
            try {
                once(result)
            } finally {
                settled()
            }
        })
        if (channel == null) start(context.applicationContext) else if (ready) drain()
    }

    private fun start(context: Context) {
        val loader = io.flutter.FlutterInjector.instance().flutterLoader()
        loader.startInitialization(context)
        loader.ensureInitializationComplete(context, null)
        val engine = io.flutter.embedding.engine.FlutterEngine(context)
        channel = io.flutter.plugin.common.MethodChannel(
            engine.dartExecutor.binaryMessenger,
            CHANNEL,
        ).apply {
            setMethodCallHandler { call, result ->
                if (call.method == "ready") {
                    ready = true
                    drain()
                }
                result.success(null)
            }
        }
        engine.dartExecutor.executeDartEntrypoint(
            io.flutter.embedding.engine.dart.DartExecutor.DartEntrypoint(
                loader.findAppBundlePath(),
                "package:caldo/services/background.dart",
                "widgetMain",
            ),
        )
    }

    private fun drain() {
        val channel = channel ?: return
        while (waiting.isNotEmpty()) {
            val request = waiting.removeFirst()
            channel.invokeMethod(
                request.method,
                request.args,
                object : io.flutter.plugin.common.MethodChannel.Result {
                    override fun success(result: Any?) = request.done(result)

                    override fun error(code: String, message: String?, details: Any?) =
                        request.done(null)

                    override fun notImplemented() = request.done(null)
                },
            )
        }
    }
}
