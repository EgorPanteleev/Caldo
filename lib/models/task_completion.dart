import 'completion.dart';
import 'task.dart';

/// Calculates the next task and its Done entry from the same occurrence.
/// The caller checks the occurrence and commits both results together.
({Task task, String tickId, Completion entry}) completeOccurrence(
  Task current, {
  required String taskUuid,
  required int now,
}) {
  final tickId = Task.tickId(taskUuid, current.occurrence);
  return (
    task: current.completed(now).copyWith(tickMark: tickId),
    tickId: tickId,
    entry: Completion(
      taskId: current.id,
      title: current.title,
      listId: current.listId,
      styleId: current.styleId,
      doneAt: now,
    ),
  );
}
