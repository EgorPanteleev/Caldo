import '../utils/days.dart';
import 'task.dart';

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
