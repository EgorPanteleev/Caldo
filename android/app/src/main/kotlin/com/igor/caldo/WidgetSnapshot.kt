package com.igor.caldo

import org.json.JSONObject

internal data class WidgetTaskKey(val id: Long, val occurrence: String?)

internal fun JSONObject.widgetOccurrence(): String? =
    if (isNull("occurrence")) null else optString("occurrence").ifEmpty { null }

internal sealed interface WidgetTaskAction {
    data object Missing : WidgetTaskAction
    data object Stale : WidgetTaskAction
    data class Toggle(val key: WidgetTaskKey, val done: Boolean, val leaves: Boolean) : WidgetTaskAction
}

/** Transient fades are tied to the occurrence, so a newer card can draw normally. */
internal object WidgetTaskActions {
    val leaving = mutableSetOf<WidgetTaskKey>()
}

/** Edits the existing preference payload in place, retaining fields from any app version. */
internal class WidgetSnapshot(copy: String) {
    private val json = JSONObject(copy)
    private val tasks = json.getJSONArray("tasks")

    val events: JSONObject? get() = json.optJSONObject("events")

    fun tasks(): Sequence<JSONObject> = (0 until tasks.length()).asSequence().map(tasks::getJSONObject)

    fun toggle(id: Long, done: Boolean?, occurrence: String?, today: String, showDone: Boolean): WidgetTaskAction {
        val task = tasks().firstOrNull { it.getLong("id") == id } ?: return WidgetTaskAction.Missing
        val saved = task.widgetOccurrence()
        if (occurrence != null && occurrence != saved) return WidgetTaskAction.Stale
        val ticking = done ?: !task.getBoolean("done")
        val leaves = ticking && (
            (!task.isNull("day") && task.getString("day") < today) ||
                task.optBoolean("repeats") || !showDone
            )
        return WidgetTaskAction.Toggle(WidgetTaskKey(id, saved), ticking, leaves)
    }

    /** The app can publish the next occurrence before the delayed animation runs. */
    fun mark(action: WidgetTaskAction.Toggle): Boolean {
        val index = indexOf(action.key) ?: return false
        tasks.getJSONObject(index).put("done", action.done)
        return true
    }

    /** Put the newly ticked card after the last card of its day. */
    fun moveToEnd(action: WidgetTaskAction.Toggle): Boolean {
        val at = indexOf(action.key) ?: return false
        val task = tasks.getJSONObject(at)
        val day = task.get("day")
        tasks.remove(at)
        val end = (0 until tasks.length()).lastOrNull { tasks.getJSONObject(it).get("day") == day }
        // A JSONArray only appends. Shift the entries after the destination.
        val to = if (end == null) at else end + 1
        tasks.put(task)
        for (i in tasks.length() - 1 downTo to + 1) tasks.put(i, tasks.getJSONObject(i - 1))
        tasks.put(to, task)
        return true
    }

    private fun indexOf(key: WidgetTaskKey): Int? =
        (0 until tasks.length()).firstOrNull {
            val task = tasks.getJSONObject(it)
            task.getLong("id") == key.id && task.widgetOccurrence() == key.occurrence
        }

    fun encode(): String = json.toString()
}
