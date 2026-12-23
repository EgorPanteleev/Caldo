import 'package:caldo_worker/utils/days.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo_worker/models/task_agenda_projection.dart';

enum TaskRunKind { overdue, dated, undated }

/// One run in Schedule or Search. Tasks come in display order.
class TaskRun {
  final String id;
  final TaskRunKind kind;
  final DateTime? day;
  final List<Task> tasks;

  const TaskRun.overdue(this.tasks)
    : id = 'overdue',
      kind = TaskRunKind.overdue,
      day = null;
  const TaskRun.undated(this.tasks)
    : id = 'undated',
      kind = TaskRunKind.undated,
      day = null;
  TaskRun.dated(DateTime this.day, this.tasks)
    : id = day.toString(),
      kind = TaskRunKind.dated;

  bool get takesDrops => kind != TaskRunKind.overdue;
  int get openCount => openTaskCount(tasks);

  /// The destination may have changed since the drag entered it.
  List<Task>? orderWithDrop(Task task, int index) {
    if (!takesDrops || tasks.any((other) => other.id == task.id)) return null;
    return [...tasks]..insert(index.clamp(0, tasks.length), task);
  }
}

int openTaskCount(List<Task> tasks) {
  final done = tasks.indexWhere((task) => task.done);
  return done < 0 ? tasks.length : done;
}

List<TaskRun> scheduleTaskRuns({
  required List<Task> overdue,
  required Map<DateTime, List<Task>> byDay,
  required List<Task> undated,
  required DateTime today,
  required DateTime horizon,
  required Iterable<DateTime> eventDays,
  required Iterable<DateTime> specialDays,
}) {
  final days = {
    ...byDay.keys,
    for (final day in eventDays)
      if (compareAgendaDays(day, today) >= 0 &&
          compareAgendaDays(day, horizon) < 0)
        day,
    ...specialDays,
  }.toList()..sort(compareAgendaDays);
  return [
    if (overdue.isNotEmpty) TaskRun.overdue(overdue),
    for (final day in days) TaskRun.dated(day, byDay[day] ?? const []),
    if (undated.isNotEmpty) TaskRun.undated(undated),
  ];
}

List<TaskRun> searchTaskRuns(List<Task> tasks, CivilDate today) {
  final overdue = <Task>[];
  final ahead = <DateTime, List<Task>>{};
  final undated = <Task>[];
  final past = <DateTime, List<Task>>{};
  for (final task in tasks) {
    final day = task.dueDay;
    if (day == null) {
      undated.add(task);
    } else if (isAgendaBacklog(task, today)) {
      overdue.add(task);
    } else {
      final runs = task.civilDueDay!.compareTo(today) >= 0 ? ahead : past;
      (runs[day] ??= []).add(task);
    }
  }

  List<Task> openFirst(List<Task> tasks) => [
    for (final task in tasks)
      if (!task.done) task,
    for (final task in tasks)
      if (task.done) task,
  ];

  return [
    if (overdue.isNotEmpty) TaskRun.overdue(overdue),
    for (final day in ahead.keys.toList()..sort(compareAgendaDays))
      TaskRun.dated(day, openFirst(ahead[day]!)),
    if (undated.isNotEmpty) TaskRun.undated(openFirst(undated)),
    for (final day in (past.keys.toList()..sort(compareAgendaDays)).reversed)
      TaskRun.dated(day, past[day]!),
  ];
}

/// Board keeps its own ordering within each lane.
Map<Stage, List<Task>> boardTaskColumns(List<Task> tasks, {int? group}) {
  final columns = {for (final stage in Stage.values) stage: <Task>[]};
  for (final task in tasks) {
    if (group == null || task.listId == group) {
      columns[task.stage]!.add(task);
    }
  }
  columns[Stage.notStarted]!.sort((a, b) {
    final left = a.dueAt;
    final right = b.dueAt;
    if (left == null && right != null) return 1;
    if (left != null && right == null) return -1;
    final byDue = (left ?? 0).compareTo(right ?? 0);
    return byDue != 0 ? byDue : b.createdAt.compareTo(a.createdAt);
  });
  columns[Stage.inProgress]!.sort(
    (a, b) => (b.startedAt ?? 0).compareTo(a.startedAt ?? 0),
  );
  columns[Stage.done]!.sort(
    (a, b) => (b.completedAt ?? 0).compareTo(a.completedAt ?? 0),
  );
  return columns;
}
