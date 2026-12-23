import '../models/special_day.dart';
import 'package:caldo_worker/models/task.dart';
import '../models/task_agenda.dart';
import '../models/task_list.dart';
import 'reminders.dart';
import 'sync.dart';
import 'today_widget.dart';

typedef TaskReminderRefresh =
    Future<bool> Function(
      List<TaskList> lists,
      List<Task> tasks,
      List<SpecialDay> days, {
      required bool rebookPending,
    });

/// Keeps the foreground reminders, widget, and sync in step with the last
/// committed agenda. The screen decides when to read and publish the agenda.
class TaskEffects {
  final bool Function() _remindersReady;
  final TaskReminderRefresh _refreshReminders;
  final Future<void> Function(TaskAgenda) _publishWidget;
  final void Function() _sendChanges;

  const TaskEffects({
    required bool Function() remindersReady,
    required TaskReminderRefresh refreshReminders,
    required Future<void> Function(TaskAgenda) publishWidget,
    required void Function() sendChanges,
  }) : _remindersReady = remindersReady,
       _refreshReminders = refreshReminders,
       _publishWidget = publishWidget,
       _sendChanges = sendChanges;

  static final instance = TaskEffects(
    remindersReady: () => Reminders.instance.ready,
    refreshReminders: (lists, tasks, days, {required rebookPending}) {
      final reminders = Reminders.instance..lists = lists;
      return reminders.sync(tasks, days: days, rebookPending: rebookPending);
    },
    publishWidget: TodayWidget.publish,
    sendChanges: Sync.instance.sendSoon,
  );

  Future<bool> refresh(
    TaskAgenda Function() currentAgenda, {
    required List<SpecialDay> specialDays,
    required Future<List<Task>> Function() remindedAhead,
    bool rebookPending = false,
  }) async {
    final agenda = currentAgenda();
    final booked = await _refreshReminders(
      agenda.lists,
      [
        // An overdue task may still have a snoozed alarm ahead.
        ...agenda.overdue,
        ...agenda.upcoming,
        if (_remindersReady()) ...await remindedAhead(),
      ],
      specialDays,
      rebookPending: rebookPending,
    );
    // Booking can take long enough for a later read-back to finish. Publish
    // what the foreground holds now, so an earlier tick cannot draw it back.
    await _publishWidget(currentAgenda());
    _sendChanges();
    return booked;
  }
}
