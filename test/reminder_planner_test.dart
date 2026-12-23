import 'package:caldo/models/special_day.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/services/reminder_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

void main() {
  setUpAll(tzdata.initializeTimeZones);

  test('the alarm window keeps soonest tasks and independent special days', () {
    final zone = tz.getLocation('Europe/Berlin');
    final now = tz.TZDateTime(zone, 2026, 3, 29, 8);
    final epoch = now.millisecondsSinceEpoch;
    final tasks = [
      for (var id = 70; id > 0; id--)
        Task(
          id: id,
          listId: 1,
          title: 'Task',
          createdAt: epoch,
          dueAt: epoch + (id + 30) * Duration.millisecondsPerMinute,
          hasTime: true,
        ),
      Task(
        id: 71,
        listId: 1,
        title: 'Far away',
        createdAt: epoch,
        dueAt: now.add(const Duration(days: 100)).millisecondsSinceEpoch,
        hasTime: true,
      ),
      Task(
        id: 72,
        listId: 1,
        title: 'Done',
        createdAt: epoch,
        dueAt: epoch,
        hasTime: true,
        done: true,
      ),
    ];
    const today = SpecialDay(id: 1, name: 'Today', month: 3, day: 29);
    const silent = SpecialDay(
      id: 2,
      name: 'Silent',
      month: 3,
      day: 30,
      remind: false,
    );
    final plan = ReminderPlanner.plan(
      tasks,
      [today, silent],
      now: now,
      zone: zone,
      allDayMinutes: 9 * 60,
      lead: 30,
    );
    expect(plan.tasks.map((alarm) => alarm.task.id), [
      for (var id = 1; id <= 60; id++) id,
    ]);
    expect(plan.tasks.first.at.millisecondsSinceEpoch, epoch + 60000);
    expect(plan.specialDays.single.event, today);
    expect(plan.specialDays.single.at.toUtc(), DateTime.utc(2026, 3, 29, 7));
  });

  test('a snooze retains its instant after the original alarm passed', () {
    final zone = tz.getLocation('Pacific/Apia');
    final now = tz.TZDateTime(zone, 2011, 12, 31, 8);
    final snoozed = now.add(const Duration(minutes: 15));
    final task = Task(
      id: 1,
      listId: 1,
      title: 'Snoozed',
      createdAt: 0,
      dueAt: now.subtract(const Duration(hours: 4)).millisecondsSinceEpoch,
      hasTime: true,
      snoozedUntil: snoozed.millisecondsSinceEpoch,
    );
    final plan = ReminderPlanner.plan(
      [task],
      [],
      now: now,
      zone: zone,
      allDayMinutes: 9 * 60,
      lead: 0,
    );
    expect(
      plan.tasks.single.at.millisecondsSinceEpoch,
      snoozed.millisecondsSinceEpoch,
    );
  });

  test('a timezone rebook replaces pending alarms without dismissals', () {
    const standing = {1: 'same', 2: 'original', 3: 'removed'};
    const wanted = {1: 'same', 2: 'replacement', 4: 'new'};
    final ordinary = ReminderPlanner.changes(
      standing,
      wanted,
      rebookPending: false,
    );
    expect(ordinary.reset, ReminderReset.none);
    expect(ordinary.cancel, [2, 3]);
    final pending = ReminderPlanner.changes(
      standing,
      wanted,
      rebookPending: true,
    );
    expect(pending.reset, ReminderReset.pending);
    expect(pending.cancel, isEmpty);
    final initial = ReminderPlanner.changes(null, wanted, rebookPending: false);
    expect(initial.reset, ReminderReset.initial);
    expect(initial.cancel, isEmpty);
  });
}
