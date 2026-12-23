import 'package:caldo_worker/utils/days.dart';
import 'package:caldo_worker/models/task.dart';

/// The insertion slot is measured before the source row is removed.
List<Task>? reorderTaskRun(List<Task> tasks, int oldIndex, int slot) {
  final to = slot > oldIndex ? slot - 1 : slot;
  if (to == oldIndex) return null;
  final ordered = [...tasks];
  ordered.insert(to, ordered.removeAt(oldIndex));
  return ordered;
}

/// Move the date of the current row. A snooze belongs to the old date.
Task taskOnDay(Task current, CivilDate? day) {
  if (day == null) {
    return current.copyWith(
      clearDueAt: true,
      hasTime: false,
      clearSortOrder: true,
      clearSnoozedUntil: true,
    );
  }
  final due = current.due;
  final at = current.hasTime && due != null
      ? day.atLocal(minutes: due.hour * 60 + due.minute)
      : day.calendar;
  return current.copyWith(
    dueAt: current.hasTime ? at.millisecondsSinceEpoch : null,
    dueDate: current.hasTime ? null : day,
    clearSortOrder: true,
    clearSnoozedUntil: true,
  );
}

/// The two states of a single committed day move. Undo can only restore
/// the fields this move changed, while they and the occurrence still match.
class TaskDayMove {
  final String uuid;
  final Task before;
  final Task after;

  const TaskDayMove(this.uuid, this.before, this.after);

  static const _fields = [
    'due_at',
    'due_day',
    'has_time',
    'sort_order',
    'snoozed_until',
  ];

  Map<String, Object?> get changes {
    final old = before.toMap();
    final moved = after.toMap();
    return {
      for (final key in _fields)
        if (old[key] != moved[key]) key: moved[key],
    };
  }

  Map<String, Object?> undoFields(Task current) {
    if (current.occurrence != after.occurrence) return const {};
    final stored = current.toMap();
    final changed = changes;
    if (changed.entries.any((entry) => stored[entry.key] != entry.value)) {
      return const {};
    }
    final old = before.toMap();
    return {for (final key in changed.keys) key: old[key]};
  }
}

/// A board drag may outlive the lane or occurrence seen at lift. When it
/// still applies, use the current row so other edits travel with the card.
Task? boardTaskMove(Task shown, Task current, Stage to, int now) {
  if (shown.stage == to ||
      shown.startedAt != current.startedAt ||
      shown.occurrence != current.occurrence) {
    return null;
  }
  return current.toStage(to, now);
}
