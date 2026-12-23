import 'package:timezone/timezone.dart' as tz;

import '../models/special_day.dart';
import 'package:caldo_worker/models/task.dart';
import '../models/task_agenda.dart';
import 'package:caldo_worker/utils/days.dart';

enum ReminderReset { none, initial, pending }

/// Alarm selection and replacement decisions, without notification calls.
abstract final class ReminderPlanner {
  /// The app refreshes its rolling agenda and the corresponding alarm window.
  static const horizon = Duration(days: taskAgendaDays + 1);

  /// The number of task alarms kept at once, soonest first.
  static const taskLimit = 60;

  static ({
    List<({DateTime at, Task task})> tasks,
    List<({DateTime at, DateTime day, SpecialDay event})> specialDays,
  })
  plan(
    Iterable<Task> tasks,
    Iterable<SpecialDay> specialDays, {
    required DateTime now,
    required tz.Location zone,
    required int allDayMinutes,
    required int lead,
  }) {
    final until = now.add(horizon);
    final due = <({DateTime at, Task task})>[];
    for (final task in tasks) {
      final at = whenToAnnounce(task, allDayMinutes, lead: lead, zone: zone);
      if (at == null || at.isBefore(now) || at.isAfter(until)) continue;
      due.add((at: at, task: task));
    }
    due.sort((a, b) => a.at.compareTo(b.at));

    final today = dayOf(now);
    final special = <({DateTime at, DateTime day, SpecialDay event})>[];
    for (final event in specialDays) {
      if (!event.remind || event.id == null) continue;
      final day = event.nextFrom(today);
      final at = tz.TZDateTime(
        zone,
        day.year,
        day.month,
        day.day,
        0,
        allDayMinutes,
      );
      // After today's hour there is nothing to book within this window.
      if (at.isBefore(now) || at.isAfter(until)) continue;
      special.add((at: at, day: day, event: event));
    }
    return (tasks: due.take(taskLimit).toList(), specialDays: special);
  }

  /// A pending rebook replaces the schedule after a timezone change and
  /// preserves notifications the user already sees.
  static ({ReminderReset reset, List<int> cancel}) changes(
    Map<int, String>? standing,
    Map<int, String> wanted, {
    required bool rebookPending,
  }) {
    if (rebookPending) return (reset: ReminderReset.pending, cancel: const []);
    if (standing == null) {
      return (reset: ReminderReset.initial, cancel: const []);
    }
    return (
      reset: ReminderReset.none,
      cancel: [
        for (final entry in standing.entries)
          if (wanted[entry.key] != entry.value) entry.key,
      ],
    );
  }

  /// When [task] should be announced, or null if it never should — it has no
  /// date, it is already done, it is [Task.silent], or it has no id to hang
  /// an alarm on.
  ///
  /// [lead] is how far ahead a timed task is announced when it does not say
  /// for itself. An all-day task takes only whole days of its own lead and
  /// none of the default: it is announced at [allDayMinutes] on its day, or
  /// on a day before, and "fifteen minutes before nine" on a day it has no
  /// time on would be a reminder set off by nothing.
  ///
  /// [zone] resolves civil dates independently of the process timezone.
  static DateTime? whenToAnnounce(
    Task task,
    int allDayMinutes, {
    int lead = 0,
    tz.Location? zone,
  }) {
    if (task.id == null || task.done) return null;
    final snoozed = task.snoozedUntil;
    if (snoozed != null) return DateTime.fromMillisecondsSinceEpoch(snoozed);
    final before = task.remindBefore;
    if (before != null && before < 0) return null;
    if (task.dueDate case final day?) {
      final days = (before ?? 0) ~/ Duration.minutesPerDay;
      final alarmDay = CivilDate.of(
        DateTime.utc(day.year, day.month, day.day - days),
      );
      // Resolve the wall time in the alarm zone. If the entire date was
      // skipped, there is no alarm instant for that day.
      final at = zone == null
          ? alarmDay.atLocal(minutes: allDayMinutes)
          : tz.TZDateTime(
              zone,
              alarmDay.year,
              alarmDay.month,
              alarmDay.day,
              0,
              allDayMinutes,
            );
      return CivilDate.of(at) == alarmDay ? at : null;
    }
    return task.due?.subtract(Duration(minutes: before ?? lead));
  }
}
