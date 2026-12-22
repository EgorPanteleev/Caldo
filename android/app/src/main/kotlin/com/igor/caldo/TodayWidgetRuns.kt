package com.igor.caldo

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.text.SpannableString
import android.text.Spanned
import android.text.format.DateFormat
import android.text.style.StrikethroughSpan
import android.util.TypedValue.COMPLEX_UNIT_PX
import android.view.View
import android.widget.FrameLayout
import android.widget.RemoteViews
import android.widget.TextView
import com.igor.caldo.WidgetAgenda.Item
import com.igor.caldo.WidgetAgenda.Run
import java.text.SimpleDateFormat
import java.time.LocalDate
import java.util.Calendar
import java.util.Locale
import java.util.TimeZone

/**
 * The selected widget tab, read from the agenda copy in Schedule order.
 * Calendar picks a single day. Tasks includes undated tasks at the end.
 *
 * Drawn straight into the widget rather than handed to a list. A widget's
 * list moves nothing: a card that changed place was rebound where it now
 * stood, so a ticked task teleported to the end of its day — and a list
 * whose rows were whole runs, tried next, swapped each run out whole behind
 * a "Loading…" flash. A plain layout is drawn over the one already on the
 * home screen, and each run and card is added under its own key
 * (`addStableView`), so the launcher keeps the views it has. On Android 12
 * and up, those views live in a single scrollable list row.
 *
 * Keeping a view is not moving it, though. The launcher keeps the views
 * whose keys come in the order it already has them and takes out the ones
 * in between, so a card stacked under the others that went to the end of
 * its day was taken out and a new one put in at the end: it faded out
 * where it stood and in where it went, which read as the same teleport.
 * So nothing is stacked. Every heading and card stands in one frame in the
 * order of its key, which a move never changes, placed by a top margin
 * worked out from the heights of everything above it ([fit]), and a move is
 * only a margin changed.
 *
 * And it moves as the app's card does, on the app's timings and curves
 * rather than the launcher's (`SlideIntoPlace`, `TaskCard`): a view that
 * has moved is drawn back where it was (`translationY`) and an animator of
 * its own eases it home, started by flipping the view's enabled state —
 * the one thing a widget may change on a view that an animator answers to
 * (animator/widget_*.xml). The ink sinking and the title being crossed out
 * are started the same way.
 */
class TodayWidgetRuns(
    private val context: Context,
    private val widget: Int,
    private val appearance: WidgetAppearance,
    private val calendarDay: LocalDate?,
) {
    private data class Heading(val word: String?, val date: String?, val overdue: Boolean)

    private var rows: List<Run> = emptyList()

    /** Words and dates in the language the app is speaking. */
    private var locale: Locale = Locale.getDefault()
    private var words: Context = context

    /**
     * When the next of today's open tasks comes due, in milliseconds, or
     * null if none is still to come: its time is written in red from then
     * on, so the widget has to be drawn again then ([TodayWidget.wake]).
     */
    var nextLate: Long? = null
        private set

    private var headings: Map<Long, Heading> = emptyMap()

    fun load() {
        nextLate = null
        val prefs = TodayWidget.prefs(context)
        val snapshot = prefs.getString(TodayWidget.KEY, null)?.let(::WidgetSnapshot) ?: run {
            rows = emptyList()
            return
        }
        locale = TodayWidget.language(context)
        words = TodayWidget.speaking(context, locale)
        val agenda = WidgetAgenda.project(
            snapshot,
            Calendar.getInstance(),
            calendarDay,
            prefs.getBoolean(TodayWidget.KEY_SHOW_DONE, true),
            WidgetTaskActions.leaving,
        ) { start, end -> PhoneEvents.between(context, start, end) }
        rows = agenda.runs
        nextLate = agenda.nextLate

        // Parse civil labels in UTC so they also work on days the local zone skipped.
        val utc = TimeZone.getTimeZone("UTC")
        val civil = SimpleDateFormat("yyyy-MM-dd", Locale.US).apply { timeZone = utc }
        val label = SimpleDateFormat(TodayWidget.pattern(locale, "EEEdMMM", "EEE, d MMM"), locale)
            .apply { timeZone = utc }
        val labelYear = SimpleDateFormat(TodayWidget.pattern(locale, "yEEEdMMM", "EEE, d MMM yyyy"), locale)
            .apply { timeZone = utc }
        headings = buildMap {
            for (run in rows) {
                val heading = run.heading ?: continue
                val word = when (heading.badge) {
                    WidgetAgenda.Badge.OVERDUE -> R.string.widget_overdue
                    WidgetAgenda.Badge.TODAY -> R.string.widget_today
                    WidgetAgenda.Badge.TOMORROW -> R.string.widget_tomorrow
                    WidgetAgenda.Badge.UNDATED -> R.string.widget_no_date
                    null -> null
                }
                val date = heading.day?.let { day ->
                    val format = if (day.take(4) == agenda.today.take(4)) label else labelYear
                    TodayWidget.capitalised(format.format(civil.parse(day)!!), locale)
                }
                put(run.key, Heading(word?.let(words::getString), date, heading.badge == WidgetAgenda.Badge.OVERDUE))
            }
        }
    }

    private fun note(run: Run) = if (run.emptyToday) words.getString(R.string.widget_nothing_today) else null

    val isEmpty get() = rows.isEmpty()

    /**
     * Adds the runs to [container] in [views], each heading and card under
     * its own key, for cards [width] pixels wide.
     */
    fun addTo(views: RemoteViews, container: Int, width: Int) {
        views.removeAllViews(container)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            for (run in rows) {
                headings[run.key]?.let { views.addView(container, heading(run, it)) }
                for (item in run.items) {
                    views.addView(container, if (item.event != null) event(item) else item(item))
                }
            }
            return
        }

        // Laid out top to bottom. A card leaving its run keeps its place
        // while it fades, and takes no room: what comes after it closes up
        // over it, as the app's run does.
        val laid = mutableListOf<Laid>()
        var top = 0
        for (run in rows) {
            headings[run.key]?.let { heading ->
                val head = heading(run, heading)
                laid += Laid(headingKey(run), head, top, leaving = false)
                top += fit(head, width, "head|${heading.word}|${heading.date}|${note(run)}")
            }
            for (item in run.items) {
                val isEvent = item.event != null
                val card = if (isEvent) event(item) else box(item)
                val going = item.taskKey in WidgetTaskActions.leaving
                laid += Laid(item.id.toInt(), card, top, going)
                val height = fit(
                    card,
                    width,
                    "${if (isEvent) "event" else "card"}|${item.undated}|${item.title}",
                    crossed = !isEvent,
                )
                if (!going) top += height
            }
        }

        val before = placed[widget].orEmpty()
        // A card has just started leaving: what closes up after it does so
        // over the app's 280ms, not the 260 of a slide.
        val closing = laid.any { it.leaving && before[it.key] != null && it.key !in left[widget].orEmpty() }
        laid.forEachIndexed { index, it ->
            it.views.setViewLayoutMargin(R.id.widget_row, RemoteViews.MARGIN_TOP, it.top.toFloat(), COMPLEX_UNIT_PX)
            // Drawn in the order of the run, as the app paints it: a card
            // going to the end of its day passes over those it overtakes,
            // and one leaving is covered by the cards closing up over it.
            it.views.setFloat(R.id.widget_row, "setTranslationZ", index.toFloat())
            val was = before[it.key]
            // Only what has moved is touched. Drawn again in place — when
            // Dart's copy confirms the order already shown — a card in the
            // middle of its slide is left to finish it.
            if (was != null && was != it.top) {
                it.views.setFloat(R.id.widget_row, "setTranslationY", (was - it.top).toFloat())
                it.views.setBoolean(R.id.widget_row, "setEnabled", closing)
                it.views.setBoolean(R.id.widget_row, "setEnabled", !closing)
            }
        }
        placed[widget] = laid.associate { it.key to it.top }
        left[widget] = laid.filter { it.leaving }.map { it.key }.toSet()
        for (it in laid.sortedBy { it.key }) views.addStableView(container, it.views, it.key)
        // As tall as what is in it, said outright. Left to wrap it, the
        // frame is held to what the widget has left above its foot, and
        // gives each card only the room left above that: a card sent past
        // the foot — the ticked one going to the end of a long day — was
        // measured to nothing and vanished instead of sliding.
        views.setViewLayoutHeight(container, top.toFloat(), COMPLEX_UNIT_PX)
    }

    /** A heading or card, its key, and where it is laid out. */
    private class Laid(val key: Int, val views: RemoteViews, val top: Int, val leaving: Boolean)

    /** A run's heading's key, kept clear of the cards' (task ids) and of -1, which is none. */
    private fun headingKey(run: Run) = -2 - run.key.toInt()

    private fun heading(run: Run, heading: Heading): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_heading)
        if (heading.word == null) {
            views.setViewVisibility(R.id.widget_badge, View.GONE)
        } else {
            views.setViewVisibility(R.id.widget_badge, View.VISIBLE)
            views.setTextViewText(R.id.widget_badge, heading.word)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                views.setColorStateList(
                    R.id.widget_badge, "setBackgroundTintList",
                    ColorStateList.valueOf(if (heading.overdue) appearance.overdue else appearance.dayBadge),
                )
            } else {
                views.setInt(
                    R.id.widget_badge, "setBackgroundResource",
                    when {
                        heading.overdue -> R.drawable.widget_badge_overdue
                        Color.luminance(appearance.ground) > 0.5 -> R.drawable.widget_badge_light_theme
                        else -> R.drawable.widget_badge
                    },
                )
            }
            views.setTextColor(R.id.widget_badge, if (heading.overdue) Color.WHITE else appearance.ground)
        }
        views.setViewVisibility(R.id.widget_heading, if (heading.date == null) View.GONE else View.VISIBLE)
        views.setTextViewText(R.id.widget_heading, heading.date ?: "")
        views.setTextColor(R.id.widget_heading, appearance.text)
        views.setTextColor(R.id.widget_note, appearance.muted)
        val note = note(run)
        views.setViewVisibility(R.id.widget_note, if (note == null) View.GONE else View.VISIBLE)
        views.setTextViewText(R.id.widget_note, note ?: "")
        return views
    }

    /** What [fit] lays a view out in, for the layout parameters it takes. */
    private val frame by lazy { FrameLayout(context) }

    /**
     * How tall [views] stands at [width], a card's gap included — laid out
     * here, as the launcher will lay it out. A card's title is then held to
     * the lines it took: the launcher's width can be a pixel or two from the
     * one the widget is told, and a title that wrapped there and not here
     * would make the card taller than the room left for it.
     */
    private fun fit(views: RemoteViews, width: Int, what: String, crossed: Boolean = true): Int {
        // Laid out once for each text, width and text size, not on every
        // drawing: a list of fifty cards is drawn twice in a tick.
        val config = context.resources.configuration
        val key = "$what|$width|${config.fontScale}|${config.densityDpi}"
        val (height, lines) = measured.getOrPut(key) {
            if (measured.size > 500) measured.clear()
            val view = views.apply(context, frame)
            view.measure(
                View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
            )
            view.measuredHeight to (view.findViewById<TextView>(R.id.widget_title)?.lineCount ?: 0)
        }
        if (lines > 0) {
            views.setInt(R.id.widget_title, "setLines", lines)
            // Only a task's row has a crossed-out title: an action on a view
            // a row does not have fails the whole widget.
            if (crossed) views.setInt(R.id.widget_title_done, "setLines", lines)
        }
        return height
    }

    /**
     * A task from Android 12 on, drawn as the app's card is — inked with its
     * colour, crossed out and sunk once done — with a real checkbox for a
     * tick. The launcher animates a box's change itself the moment it is
     * tapped, from the drawable the row carries (`widget_check_*`): the
     * square fills, then the check is drawn through it. A drawable cannot be
     * tinted without the check going the same colour, so there is a row
     * layout per colour, each with its own; `tool/make_widget_ticks.py`
     * writes them.
     */
    private fun box(row: Item) = RemoteViews(context.packageName, layoutFor(row.colour)).apply {
        card(row)
        // Open is enabled, done is not: the pane and both titles each play
        // their part of the crossing out when it changes.
        val parts = intArrayOf(
            R.id.widget_ink,
            R.id.widget_rim,
            R.id.widget_title,
            R.id.widget_title_done,
        )
        for (part in parts) {
            setBoolean(part, "setEnabled", !row.done)
        }
        setTextViewText(R.id.widget_title, row.title)
        setTextViewText(R.id.widget_title_done, crossedOut(row.title))
        setBoolean(R.id.widget_card, "setEnabled", row.taskKey !in WidgetTaskActions.leaving)
        setCompoundButtonChecked(R.id.widget_tick, row.done)
        // Filled in on the list's intent, as a card in a list must be; the
        // box adds what it now shows.
        setOnCheckedChangeResponse(
            R.id.widget_tick,
            RemoteViews.RemoteResponse.fromFillInIntent(
                fillIn(TodayWidget.OP_TOGGLE, row.id)
                    .putExtra(TodayWidget.EXTRA_OCCURRENCE, row.occurrence),
            ),
        )
        setOnClickFillInIntent(R.id.widget_card, fillIn(TodayWidget.OP_OPEN, row.id))
    }

    /**
     * An event from the phone's calendars: its colour's pane and mark, its
     * title and time, and a tap that opens it in the calendar app.
     */
    private fun event(row: Item) = RemoteViews(context.packageName, R.layout.widget_event).apply {
        val event = row.event!!
        card(row)
        setInt(R.id.widget_event_icon, "setColorFilter", row.colour)
        setTextViewText(R.id.widget_title, row.title)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            setOnClickFillInIntent(R.id.widget_card, opening(fillIn(TodayWidget.OP_EVENT, row.id), event))
        } else {
            setOnClickPendingIntent(
                R.id.widget_card,
                tap(TodayWidget.OP_EVENT, row.id) { opening(it, event) },
            )
        }
    }

    /** [intent], saying which occurrence of [event] to open. */
    private fun opening(intent: Intent, event: PhoneEvents.Event) = intent
        .putExtra(TodayWidget.EXTRA_EVENT, event.id)
        .putExtra(TodayWidget.EXTRA_BEGIN, event.begin)
        .putExtra(TodayWidget.EXTRA_END, event.end)

    /** Which task, and which tap, for the list's intent. */
    private fun fillIn(op: String, id: Long) = Intent()
        .putExtra(TodayWidget.EXTRA_OP, op)
        .putExtra(TodayWidget.EXTRA_TASK, id)

    /**
     * A tap on a card before Android 12: an intent of its own, one per task
     * and tap, since there is no list to hold a template.
     */
    private fun tap(
        op: String,
        id: Long,
        more: (Intent) -> Intent = { it },
    ): PendingIntent = PendingIntent.getBroadcast(
        context,
        0,
        Intent(context, TodayWidget::class.java)
            .setAction(TodayWidget.ACTION_ITEM)
            // One intent per task and tap, not one shared and overwritten.
            .setData(Uri.parse("caldo://widget/$op/$id"))
            .putExtra(TodayWidget.EXTRA_OP, op)
            .putExtra(TodayWidget.EXTRA_TASK, id)
            .let(more),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
    )

    /** What every card has, whichever tick it wears. */
    private fun RemoteViews.card(row: Item) {
        setInt(R.id.widget_ink, "setColorFilter", row.colour)
        setInt(R.id.widget_rim, "setColorFilter", row.colour)
        setViewVisibility(R.id.widget_time, if (row.undated) View.GONE else View.VISIBLE)
        setTextViewText(
            R.id.widget_time,
            when {
                row.minute == null -> words.getString(R.string.widget_all_day)
                row.end == null -> time(row.minute)
                // As the app writes it on its cards.
                else -> "${time(row.minute)} – ${time(row.end)}"
            },
        )
        setTextColor(R.id.widget_title, appearance.text)
        if (row.event == null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            setTextColor(R.id.widget_title_done, appearance.muted)
        }
        setTextColor(R.id.widget_time, if (row.late) appearance.overdue else appearance.muted)
    }

    private fun crossedOut(title: String) = SpannableString(title).apply {
        setSpan(StrikethroughSpan(), 0, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
    }

    /** The row layout in the swatch nearest [colour]. */
    private fun layoutFor(colour: Int): Int {
        fun distance(a: Int, b: Int): Int {
            val r = Color.red(a) - Color.red(b)
            val g = Color.green(a) - Color.green(b)
            val bl = Color.blue(a) - Color.blue(b)
            return r * r + g * g + bl * bl
        }
        return SWATCHES.minBy { distance(it.key, colour) }.value
    }

    /**
     * A task before Android 12, which has no checkbox for a widget: the
     * tick is an image that changes when the list is next drawn.
     */
    private fun item(row: Item) = RemoteViews(context.packageName, R.layout.widget_task).apply {
        card(row)
        setInt(R.id.widget_ink, "setImageAlpha", if (row.done) INK_DONE else INK)
        setInt(R.id.widget_rim, "setImageAlpha", if (row.done) RIM_DONE else RIM)
        setTextViewText(R.id.widget_title, if (row.done) crossedOut(row.title) else row.title)
        setTextColor(R.id.widget_title, if (row.done) appearance.muted else appearance.text)
        setImageViewResource(
            R.id.widget_tick,
            if (row.done) R.drawable.widget_tick_done else R.drawable.widget_tick_open,
        )
        setInt(R.id.widget_tick, "setColorFilter", row.colour)
        // The empty square is outlined as the card is rimmed; the filled one
        // is the colour itself.
        setInt(R.id.widget_tick, "setImageAlpha", if (row.done) 255 else RIM)
        setViewVisibility(R.id.widget_check, if (row.done) View.VISIBLE else View.GONE)
        setOnClickPendingIntent(
            R.id.widget_tick_area,
            tap(TodayWidget.OP_TOGGLE, row.id) { intent ->
                intent.data = intent.data?.buildUpon()
                    ?.appendPath(row.occurrence.orEmpty())
                    ?.appendPath(row.done.toString())
                    ?.build()
                intent
                    .putExtra(TodayWidget.EXTRA_OCCURRENCE, row.occurrence)
                    .putExtra(TodayWidget.EXTRA_DONE, !row.done)
            },
        )
        setOnClickPendingIntent(R.id.widget_card, tap(TodayWidget.OP_OPEN, row.id))
    }

    /** On the clock Settings names, or the phone's until one is named. */
    private fun time(minute: Int): String {
        val prefs = TodayWidget.prefs(context)
        val h24 =
            if (prefs.contains(TodayWidget.KEY_24_HOUR)) {
                prefs.getBoolean(TodayWidget.KEY_24_HOUR, false)
            } else {
                DateFormat.is24HourFormat(context)
            }
        val at = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, minute / 60)
            set(Calendar.MINUTE, minute % 60)
        }
        return SimpleDateFormat(if (h24) "HH:mm" else "h:mm a", locale).format(at.time)
    }

    companion object {
        /**
         * The card's ink before Android 12, out of 255, as the app inks it
         * over the same black (`TaskCard.ink`, `doneInk`): 30% of the
         * task's colour, and 9.45% once done. From Android 12 the same is
         * played out by animator/widget_ink.xml.
         */
        private const val INK = 77
        private const val INK_DONE = 24

        /**
         * The card's rim before Android 12, out of 255 (`TaskCard.rimOf`):
         * 56% of its colour, and 17.6% once done (animator/widget_rim.xml).
         */
        private const val RIM = 143
        private const val RIM_DONE = 45

        /**
         * Where each widget last laid out each heading and card, by key, so
         * what has moved can be drawn back there and slide. Held in memory:
         * the process lives from a tick to the drawing that moves its card,
         * and a view missing here is only drawn in its place.
         */
        private val placed = mutableMapOf<Int, Map<Int, Int>>()

        /** Heights and title lines [fit] has worked out, by what was measured. */
        private val measured = HashMap<String, Pair<Int, Int>>()

        /** What each widget last drew leaving, so only a new leaver closes up. */
        private val left = mutableMapOf<Int, Set<Int>>()

        fun forget(widget: Int) {
            placed.remove(widget)
            left.remove(widget)
        }

        /**
         * `ListStyle`'s swatches, each with its row (see [box]). A colour
         * made on the app's custom sheet ticks in the nearest of them.
         */
        private val SWATCHES = mapOf(
            0xFFD9473F.toInt() to R.layout.widget_task_red,
            0xFFDB7A33.toInt() to R.layout.widget_task_orange,
            0xFFD99A2B.toInt() to R.layout.widget_task_amber,
            0xFFCCB529.toInt() to R.layout.widget_task_yellow,
            0xFF86AD34.toInt() to R.layout.widget_task_lime,
            0xFF35A06A.toInt() to R.layout.widget_task_green,
            0xFF16A394.toInt() to R.layout.widget_task_teal,
            0xFF1E94B0.toInt() to R.layout.widget_task_cyan,
            0xFF3B7DD8.toInt() to R.layout.widget_task_blue,
            0xFF5560D6.toInt() to R.layout.widget_task_indigo,
            0xFF7B61E8.toInt() to R.layout.widget_task_violet,
            0xFFA057D9.toInt() to R.layout.widget_task_purple,
            0xFFC451B5.toInt() to R.layout.widget_task_magenta,
            0xFFD9528A.toInt() to R.layout.widget_task_pink,
            0xFFA06E4E.toInt() to R.layout.widget_task_brown,
            0xFF7F858D.toInt() to R.layout.widget_task_graphite,
        )
    }
}
