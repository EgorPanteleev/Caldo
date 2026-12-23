import 'package:caldo_worker/models/task.dart';
import 'task_list.dart';

/// The agenda window also used to book reminders.
const taskAgendaDays = 30;

/// The full agenda as read from storage, before screen filters.
typedef TaskAgenda = ({
  List<TaskList> lists,
  List<Task> overdue,
  List<Task> upcoming,
  Map<DateTime, List<Task>> upcomingByDay,
  List<Task> undated,
});
