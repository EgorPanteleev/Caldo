import 'package:caldo_worker/models/task.dart';
import 'package:caldo/models/task_list_projection.dart';
import 'package:caldo/models/task_move.dart';
import 'package:caldo_worker/utils/days.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final today = DateTime(2026, 12, 22);
  final yesterday = addDays(today, -1);
  final tomorrow = addDays(today, 1);
  final later = addDays(today, 2);

  Task item(int id, DateTime? day, {bool done = false}) => Task(
    id: id,
    title: 'Task $id',
    listId: 1,
    dueDate: day == null ? null : CivilDate.of(day),
    createdAt: id,
    done: done,
  );

  test('Schedule merges dated, event-only and special-only runs', () {
    final late = item(1, yesterday);
    final due = item(2, today);
    final undated = item(3, null);
    final runs = scheduleTaskRuns(
      overdue: [late],
      byDay: {
        today: [due],
      },
      undated: [undated],
      today: today,
      horizon: addDays(today, 3),
      eventDays: [yesterday, tomorrow, today, addDays(today, 3)],
      specialDays: [later, tomorrow],
    );
    expect(runs.map((r) => r.day), [null, today, tomorrow, later, null]);
    expect(runs.map((r) => r.tasks), [
      [late],
      [due],
      [],
      [],
      [undated],
    ]);
    expect(runs.map((r) => r.takesDrops), [false, true, true, true, true]);
    expect(runs.first.orderWithDrop(due, 0), isNull);
    expect(runs[1].orderWithDrop(due.copyWith(notes: 'New'), 0), isNull);
    expect(runs[2].orderWithDrop(due, 4), [due]);
    expect(runs.last.orderWithDrop(due, -1), [due, undated]);
  });

  test('Search keeps open tasks first and displays past days latest first', () {
    final yesterdayDone = item(1, yesterday, done: true);
    final todayDone = item(2, today, done: true);
    final todayOpen = item(3, today);
    final overdue = item(4, yesterday);
    final undated = item(5, null);
    final older = item(6, addDays(yesterday, -1), done: true);
    final ahead = item(7, tomorrow);
    final runs = searchTaskRuns([
      yesterdayDone,
      todayDone,
      todayOpen,
      overdue,
      undated,
      older,
      ahead,
    ], CivilDate.of(today));
    expect(runs.map((r) => r.kind), [
      TaskRunKind.overdue,
      TaskRunKind.dated,
      TaskRunKind.dated,
      TaskRunKind.undated,
      TaskRunKind.dated,
      TaskRunKind.dated,
    ]);
    expect(runs.map((r) => r.tasks), [
      [overdue],
      [todayOpen, todayDone],
      [ahead],
      [undated],
      [yesterdayDone],
      [older],
    ]);
    expect(runs[1].openCount, 1);
  });

  test('Board filters by group and preserves each lane order', () {
    final undated = item(1, null);
    final due = item(2, today);
    final newer = item(3, today);
    final otherGroup = item(4, yesterday).copyWith(listId: 2);
    final started = item(5, today).toStage(Stage.inProgress, 10);
    final startedLater = item(6, today).toStage(Stage.inProgress, 12);
    final ticked = item(7, today).completed(8);
    final tickedLater = item(8, today).completed(9);
    final columns = boardTaskColumns([
      undated,
      due,
      otherGroup,
      newer,
      started,
      startedLater,
      ticked,
      tickedLater,
    ], group: 1);
    expect(columns[Stage.notStarted], [newer, due, undated]);
    expect(columns[Stage.inProgress], [startedLater, started]);
    expect(columns[Stage.done], [tickedLater, ticked]);
  });

  test('reorder uses the insertion slot before removal', () {
    final tasks = [item(1, today), item(2, today), item(3, today)];
    expect(reorderTaskRun(tasks, 0, 3), [tasks[1], tasks[2], tasks[0]]);
    expect(reorderTaskRun(tasks, 2, 0), [tasks[2], tasks[0], tasks[1]]);
    expect(reorderTaskRun(tasks, 1, 2), isNull);
  });
}
