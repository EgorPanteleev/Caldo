import 'dart:convert';

import 'package:caldo_worker/models/task.dart';

/// The chat request and the completion state the user meant to assign. A
/// reschedule or an edit may change the opening, but a new completion may
/// not take the place of the one the user selected.
class TaskDispatch {
  final String owner;
  final Map<String, Object?> chat;
  final String label;
  final int? completedAt;
  final String? tickMark;
  final String? reopenMark;
  final int cancellation;
  final String? failure;

  TaskDispatch({
    required this.owner,
    required this.chat,
    required this.label,
    required this.completedAt,
    required this.tickMark,
    required this.reopenMark,
    this.cancellation = 0,
    this.failure,
  });

  bool get cancelled => cancellation != 0;
  bool get removeChat => cancellation == 2;

  String get id => chat['id'] as String;
  String get task => chat['task_uuid'] as String;

  bool stillApplies(Task? task) =>
      task != null &&
      ((task.done == (reopenMark != null) &&
              task.completedAt == completedAt &&
              task.tickMark == tickMark) ||
          // Sync may have pulled this handoff's reopen after a lost reply.
          (reopenMark != null &&
              !task.done &&
              task.completedAt == null &&
              task.tickMark == reopenMark));

  Map<String, Object?> toRow() => {
    'id': id,
    'owner': owner,
    'task_uuid': task,
    'chat': jsonEncode(chat),
    'label': label,
    'completed_at': completedAt,
    'tick_mark': tickMark,
    'reopen_mark': reopenMark,
    'cancelled': cancellation,
    'failure': failure,
  };

  factory TaskDispatch.fromRow(Map<String, Object?> row) => TaskDispatch(
    owner: row['owner'] as String,
    chat: (jsonDecode(row['chat'] as String) as Map).cast<String, Object?>(),
    label: row['label'] as String,
    completedAt: row['completed_at'] as int?,
    tickMark: row['tick_mark'] as String?,
    reopenMark: row['reopen_mark'] as String?,
    cancellation: row['cancelled'] as int,
    failure: row['failure'] as String?,
  );
}
