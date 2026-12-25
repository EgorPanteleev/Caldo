package com.igor.caldo

import android.animation.ValueAnimator
import android.app.Activity
import android.os.Build
import android.os.SystemClock
import android.view.Choreographer
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsAnimation
import android.view.animation.AnimationUtils
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlin.math.max

internal class KeyboardChannel(private val activity: Activity, private val carry: KeysCarry) {
    private var imeSink: EventChannel.EventSink? = null

    /**
     * How much of the display lies below this window — the navigation bar
     * when the window stops above it, nothing when it is drawn edge to
     * edge. Worked out in [send] from [contentNav].
     */
    private var below = 0

    /**
     * The navigation bar as the content view is told about it: zero when
     * the window fits the system bars, because they have been taken out of
     * the insets before they reach it, and the bar's own height when the
     * window is drawn edge to edge. Negative until it has been told
     * anything.
     */
    private var contentNav = -1

    /**
     * The keyboard's slides now running, each with its [Slide] clock
     * once it starts. While any is here the window's own insets are
     * the slide's end, not where the keys are.
     */
    private val slides = HashMap<Any, KeyboardSlide<Slide>>()

    /**
     * One slide of the keyboard as Dart is told it: which it is, the IME
     * inset it runs from and to, and its curve read at [CURVE_STEPS]
     * even steps — sent once, with the slide's first report.
     */
    private class Slide(val id: Int, val from: Int, val to: Int, val curve: DoubleArray) {
        var told = false

        fun along(fraction: Float): Double {
            val at = fraction.coerceIn(0f, 1f) * (curve.size - 1)
            val i = at.toInt().coerceAtMost(curve.size - 2)
            val y = curve[i] + (curve[i + 1] - curve[i]) * (at - i)
            return from + (to - from) * y
        }
    }

    private var slideIds = 0

    /**
     * The vsync of the frame now being made, in `System.nanoTime`'s clock,
     * kept by [clock] while a slide runs. The slide's own animator reads
     * the same frame time, and so does Flutter's.
     */
    private var vsync = 0L
    private var clockRunning = false
    private val clock = object : Choreographer.FrameCallback {
        override fun doFrame(frameTimeNanos: Long) {
            vsync = frameTimeNanos
            if (slides.isEmpty()) {
                clockRunning = false
            } else {
                Choreographer.getInstance().postFrameCallback(this)
            }
        }
    }

    /** The keyboard's full height, from the last slide's bounds. */
    private var keysOpen = 0

    /**
     * The keyboard's full height while one of its slides runs, else 0: the
     * strip of the screen [ScreenRecord] lays over the app then. The
     * window's own insets are the slide's end — nothing at all from the
     * first frame of a closing — so a recording never showed where the
     * keys really were while they went, only the field following them.
     */
    val keysSliding: Int
        get() = max(if (slides.isNotEmpty()) keysOpen else 0, carry.covers(keysOpen))

    /** How far the keys reach into the window, px, as [send] last found. */
    private var lastReach = 0

    fun listen(messenger: BinaryMessenger) {
        EventChannel(messenger, "caldo/ime").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, sink: EventChannel.EventSink?) {
                    imeSink = sink
                    reportIme()
                }

                override fun onCancel(args: Any?) {
                    imeSink = null
                }
            },
        )
        watchIme()
        MethodChannel(messenger, "caldo/carry").setMethodCallHandler(carry::call)
    }

    /**
     * How far the keyboard reaches into this window, in logical pixels.
     *
     * One number, from one place, on every frame of a slide and whenever
     * the insets are applied. `Type.ime()` is measured from the bottom of
     * the display, and the window does not always reach that far: below
     * Android 15 it stops above the navigation bar, which is its own
     * window. What the keys take from us is therefore the keyboard's height
     * less whatever lies between our bottom edge and the display's —
     * nothing at all when the window is drawn edge to edge.
     *
     * This replaced a cleverer thing that sent only what Flutter's own
     * `viewInsets.bottom` was missing, and only while an animation was
     * running. Flutter's number is not one measurement: on an edge-to-edge
     * window it leaves the system bar strip out of a slide's animated
     * values and puts it back at the end, but *which* slides leave it out
     * varies — opening, closing and opening again quickly produced one of
     * each. Correcting a number whose meaning changes needs a flag saying
     * which meaning is in force, and a flag that arrives down one channel
     * while the number arrives down another is a race: it was reported as
     * the field sitting a strip too high for the whole of every other
     * opening, and only when the field was opened and closed quickly.
     * Reporting where the keyboard is cannot race with itself.
     */
    @RequiresApi(Build.VERSION_CODES.R)
    private fun send(
        insets: WindowInsets,
        sliding: Boolean = false,
        running: List<WindowInsetsAnimation> = emptyList(),
    ) {
        val keys = insets.getInsets(WindowInsets.Type.ime()).bottom
        val nav = insets.getInsets(WindowInsets.Type.navigationBars()).bottom
        // Whether this window reaches past the system bars is read from
        // what the bars look like *to the content view*, not from how tall
        // that view happens to be. A window that fits them has them taken
        // out of the insets handed down to it; one drawn edge to edge
        // does not. Nothing about that reading moves with `adjustResize`.
        //
        // It used to be worked out from the content view's height against
        // the display's, and that is what four attempts at one bug came
        // down to: `adjustResize` leaves the view between its two heights
        // for a while after the keys have gone, a reading taken then says
        // the window reaches the bottom of the display when it does not,
        // and once believed it was never contradicted — on this phone no
        // honest reading ever says the opposite, because the honest answer
        // is the default. From then on the keyboard was reported a bar too
        // tall, and the field rode a bar above the keys, for the length of
        // every slide.
        // Until the content view has been handed a set of insets to judge
        // by, assume the window stops above the bars: that under-reports
        // the keyboard on a window that does not, and Dart holds the larger
        // of this and its own number, so an under-report costs nothing
        // while an over-report lifts the bar clear of the keys.
        below = when (contentNav) {
            -1 -> nav
            0 -> nav
            else -> 0
        }
        val off = below
        // Visibility can already describe the destination during a slide.
        val visible = insets.isVisible(WindowInsets.Type.ime())
        val reach = if (sliding || visible) (keys - off).coerceAtLeast(0) else 0
        lastReach = reach
        val sink = imeSink ?: return
        val density = activity.resources.displayMetrics.density
        // The raw figures travel with it, for the numbers a long press puts
        // on screen: a recording of a fault is worth a great deal more when
        // what each side of it believed is written across the top.
        // `sliding` rides in the same message as the number it qualifies,
        // so the two cannot arrive apart.
        val report = mutableMapOf<String, Any>(
            "reach" to reach / density,
            "ime" to keys / density,
            "nav" to nav / density,
            "below" to off / density,
            "sliding" to sliding,
            "visible" to visible,
            // Android 11 and later carry the add field on the keys.
            "carries" to true,
        )
        if (sliding) {
            report["at"] = frameNow() / 1000
            report["period"] = framePeriod() / 1000.0
            clockOf(keys, running)?.let { report.putAll(it) }
        }
        sink.success(report)
    }

    /**
     * The vsync of the frame now being made, in `System.nanoTime`'s clock:
     * [clock]'s reading when it has run this frame — it is posted from
     * onPrepare, and so can miss a slide's first frame — else the
     * animation clock, which Android holds at the frame's time to the
     * millisecond.
     */
    private fun frameNow(): Long {
        val frameMs = AnimationUtils.currentAnimationTimeMillis()
        return if (vsync / 1_000_000 == frameMs) vsync else frameMs * 1_000_000 + 500_000
    }

    /** How long a frame of the display lasts, in nanoseconds. */
    @Suppress("DEPRECATION")
    private fun framePeriod(): Double {
        val display =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) activity.display
            else activity.windowManager.defaultDisplay
        val rate = display?.refreshRate ?: 60f
        return 1e9 / (if (rate > 1f) rate else 60f)
    }

    /**
     * The slide under way as a clock Dart can read for itself, or null
     * when it cannot be read as one.
     *
     * A report made in Android's frame reaches Dart after Flutter has
     * begun its own frame for that vsync: in a 2.11.23 recording from the
     * 120Hz Galaxy every report of an opening came 0.2–1.1ms after the
     * frame it belonged to had started, so the field was drawn a frame
     * behind the keys, every frame. Reading a few milliseconds ahead
     * (2.11.23–2.11.27) only moved the error from one side to the other,
     * and it rode on when each message happened to land. So Dart is given
     * the slide itself — where it was at which vsync, how long it runs and
     * its curve — and places the field for the vsync each of its frames
     * starts at, on the same clock. Messages then only correct the clock;
     * when one lands no longer matters.
     *
     * Only when the curve read at the slide's fraction gives back what is
     * being reported; a slide driven by a finger (Android 16's swipe
     * back) has no length or curve, and Dart carries its last two reports
     * on instead.
     */
    @RequiresApi(Build.VERSION_CODES.R)
    private fun clockOf(keys: Int, running: List<WindowInsetsAnimation>): Map<String, Any>? {
        val near = 2 * activity.resources.displayMetrics.density
        val scale = ValueAnimator.getDurationScale()
        for (animation in running) {
            if (animation.typeMask and WindowInsets.Type.ime() == 0) continue
            val slide = slides[animation]?.clock ?: continue
            val length = animation.durationMillis * scale
            if (length <= 0) continue
            if (Math.abs(slide.along(animation.fraction) - keys) > near) continue
            val density = activity.resources.displayMetrics.density
            val clock = mutableMapOf<String, Any>(
                "slide" to slide.id,
                "fraction" to animation.fraction.toDouble(),
                "length" to length.toDouble(),
                "from" to slide.from / density,
                "to" to slide.to / density,
            )
            if (!slide.told) {
                clock["curve"] = slide.curve.toList()
                slide.told = true
            }
            return clock
        }
        return null
    }

    private fun reportIme() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val insets = activity.window.decorView.rootWindowInsets ?: return
        send(insets)
    }

    /**
     * The keys' slides are over. Dart hears where they came to rest first,
     * so it draws its field there, and then says so ([KeysCarry]).
     */
    private fun rested() {
        reportIme()
        carry.settle(lastReach)
    }

    // An interrupted slide can miss onEnd even after it started. Release
    // just that slide, so a newer one can still finish on its own clock.
    @RequiresApi(Build.VERSION_CODES.R)
    private fun checkSlide(animation: WindowInsetsAnimation) {
        val slide = slides[animation] ?: return
        val left = slide.remaining(SystemClock.uptimeMillis(), animation.durationMillis) ?: return
        if (left > 0) {
            activity.window.decorView.postDelayed({ checkSlide(animation) }, left)
            return
        }
        slides.remove(animation)
        if (slides.isEmpty()) rested()
    }

    fun stopped() {
        // No slide can continue across a stopped Activity.
        slides.clear()
        lastReach = 0
        carry.settle(0)
    }

    private fun watchIme() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val back = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            KeyboardBack(activity.onBackInvokedDispatcher) {
                activity.window.insetsController?.hide(WindowInsets.Type.ime())
            }
        } else null
        // Every frame of a slide. Attached to the decor view and passed on
        // through the subtree, so the engine's own inset handling runs
        // exactly as it did — this listens, it does not take over.
        activity.window.decorView.setWindowInsetsAnimationCallback(
            object :
                WindowInsetsAnimation.Callback(DISPATCH_MODE_CONTINUE_ON_SUBTREE) {
                override fun onPrepare(animation: WindowInsetsAnimation) {
                    if (animation.typeMask and WindowInsets.Type.ime() != 0) {
                        slides[animation] = KeyboardSlide(SystemClock.uptimeMillis())
                        if (!clockRunning) {
                            clockRunning = true
                            Choreographer.getInstance().postFrameCallback(clock)
                        }
                        activity.window.decorView.postDelayed(
                            { checkSlide(animation) }, KeyboardSlide.IDLE_MS,
                        )
                        // The field goes up over Flutter's where it stands,
                        // before anything moves, and Dart is told to leave
                        // its own undrawn.
                        if (carry.prepare(lastReach)) imeSink?.success(mapOf("carry" to true))
                    }
                }

                override fun onStart(
                    animation: WindowInsetsAnimation,
                    bounds: WindowInsetsAnimation.Bounds,
                ): WindowInsetsAnimation.Bounds {
                    if (animation.typeMask and WindowInsets.Type.ime() != 0) {
                        val slide = slides[animation] ?: return bounds
                        // The window's insets are already the slide's end,
                        // so they say which way it goes.
                        val opening = activity.window.decorView.rootWindowInsets
                            ?.isVisible(WindowInsets.Type.ime()) ?: true
                        val shut = bounds.lowerBound.bottom
                        val open = bounds.upperBound.bottom
                        if (open > 0) keysOpen = open
                        val curve = animation.interpolator
                        slide.lastProgress = SystemClock.uptimeMillis()
                        slide.clock = Slide(
                            ++slideIds,
                            if (opening) shut else open,
                            if (opening) open else shut,
                            DoubleArray(CURVE_STEPS + 1) { i ->
                                val x = i.toFloat() / CURVE_STEPS
                                (curve?.getInterpolation(x) ?: x).toDouble()
                            },
                        )
                    }
                    return bounds
                }

                override fun onProgress(
                    insets: WindowInsets,
                    running: MutableList<WindowInsetsAnimation>,
                ): WindowInsets {
                    for (animation in running) {
                        slides[animation]?.lastProgress = SystemClock.uptimeMillis()
                    }
                    // Where Android says the keys are, with the slide as a
                    // clock for Dart to read at its own frames ([clockOf]).
                    send(insets, sliding = slides.isNotEmpty(), running = running)
                    // In this frame of the slide, the one that moves the
                    // keys: the carried field is drawn on them in it.
                    carry.follow(lastReach)
                    return insets
                }

                override fun onEnd(animation: WindowInsetsAnimation) {
                    slides.remove(animation)
                    // A slide overtaken by another is not the end of the
                    // keys' moving: the window's insets are the new one's
                    // end, and sending them would jump the field there.
                    if (slides.isEmpty()) rested()
                }
            },
        )
        // The animation callback covers the slide; this covers everything
        // else — a rotation, a split-screen resize, a keyboard that appears
        // without animating at all. Not during a slide: the insets applied
        // then are where it will end, handed over before it starts.
        activity.window.decorView.setOnApplyWindowInsetsListener { view: View, insets: WindowInsets ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                back?.visible = insets.isVisible(WindowInsets.Type.ime())
            }
            if (slides.isEmpty()) send(insets)
            view.onApplyWindowInsets(insets)
        }
        // What the bars look like by the time they reach the content view,
        // which is how [send] tells a window that fits them from one drawn
        // edge to edge. Passed straight on; this only reads.
        activity.findViewById<View>(android.R.id.content)?.setOnApplyWindowInsetsListener {
            view: View,
            insets: WindowInsets,
            ->
            contentNav = insets.getInsets(WindowInsets.Type.navigationBars()).bottom
            view.onApplyWindowInsets(insets)
        }
        // Once the view tree has been laid out and the insets have been
        // round the houses at least once.
        activity.window.decorView.post { reportIme() }
    }

    private companion object {
        /** The keyboard's curve is sampled every 1/128 of its slide. */
        const val CURVE_STEPS = 128
    }
}

/** A timed slide can be slow, but should keep reporting progress. */
internal class KeyboardSlide<T : Any>(var lastProgress: Long) {
    var clock: T? = null

    fun remaining(now: Long, duration: Long): Long? {
        // A finger can hold an interactive slide still indefinitely.
        if (clock != null && duration < 0) return null
        return (IDLE_MS - (now - lastProgress)).coerceAtLeast(0)
    }

    companion object {
        const val IDLE_MS = 500L
    }
}

/** Take Back ahead of the IME's predictive slide only while the keys are up.
 * A plain callback runs on commit, so cancelling never moves the keyboard. */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
internal class KeyboardBack(
    private val dispatcher: OnBackInvokedDispatcher,
    hide: () -> Unit,
) {
    private val callback = OnBackInvokedCallback { if (visible) hide() }

    var visible = false
        set(value) {
            if (value == field) return
            field = value
            if (value) {
                dispatcher.registerOnBackInvokedCallback(
                    OnBackInvokedDispatcher.PRIORITY_OVERLAY, callback,
                )
            } else {
                dispatcher.unregisterOnBackInvokedCallback(callback)
            }
        }
}
