import '../utils/days.dart';
import 'task.dart';

/// Orders calendar keys by their dates, including UTC carriers for skipped
/// local dates.
int compareAgendaDays(DateTime a, DateTime b) =>
    CivilDate.of(a).compareTo(CivilDate.of(b));

/// An open task from an earlier day belongs to the Schedule backlog.
bool isAgendaBacklog(Task task, CivilDate today) =>
    !task.done && (task.civilDueDay?.compareTo(today) ?? 0) < 0;

/// Groups dated entries without changing the order within each day.
Map<DateTime, List<T>> groupAgendaDays<T>(
  Iterable<T> entries,
  Task Function(T entry) taskOf,
) {
  final days = <DateTime, List<T>>{};
  for (final entry in entries) {
    final day = taskOf(entry).dueDay;
    if (day != null) days.putIfAbsent(day, () => []).add(entry);
  }
  return days;
}

/// Hand placement wins over priority, and unplaced tasks follow the placed
/// ones. Callers apply completion and due-time ordering for their own views.
int compareAgendaPlacement(Task a, Task b) {
  final left = a.sortOrder;
  final right = b.sortOrder;
  if (left != right) {
    if (left == null) return 1;
    if (right == null) return -1;
    return left.compareTo(right);
  }
  return b.priority.index.compareTo(a.priority.index);
}
