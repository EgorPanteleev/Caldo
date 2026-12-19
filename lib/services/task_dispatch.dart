import '../db/database.dart';
import '../db/task_dispatch.dart';

/// Send only after the account's task rows have reached the server. An
/// interrupted reply leaves the immutable request to be retried by its id.
class TaskDispatchDelivery {
  final AppDatabase db;

  TaskDispatchDelivery(this.db);

  Future<Map<String, dynamic>?> send(
    TaskDispatch original, {
    required Future<void> Function() sync,
    required Future<Map<String, dynamic>?> Function(TaskDispatch) publish,
  }) async {
    var request = await _current(original);
    if (request == null) return null;
    if (!request.cancelled) await sync();
    request = await _current(original);
    if (request == null) return null;
    final row = await publish(request);
    // Edits can commit locally while the server is accepting the request.
    // Keep a newly required cancellation even if that response arrived.
    if (!request.cancelled) await _current(request);
    await db.finishTaskDispatch(request);
    return row;
  }

  Future<TaskDispatch?> _current(TaskDispatch original) async {
    final request = await db.taskDispatch(original.owner, original.id);
    if (request == null ||
        request.cancelled ||
        request.stillApplies(await db.taskByUuid(request.task))) {
      return request;
    }
    await db.cancelTaskDispatch(request.owner, request.id);
    return db.taskDispatch(request.owner, request.id);
  }
}
