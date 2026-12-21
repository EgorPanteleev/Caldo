/// Writes a report using task sync when the server predates report_task_chat.
typedef LegacyTaskReport =
    Future<void> Function(
      String uuid, {
      required String state,
      String? note,
      required String who,
    });

/// A result the worker still owes the task. This ID identifies the same
/// report after a retry, lost reply or worker restart.
class TaskReport {
  final String id;
  final String owner;
  final String chat;
  final String task;
  final String state;
  final String? note;
  final String who;
  final DateTime at;

  TaskReport({
    required this.id,
    required this.owner,
    required this.chat,
    required this.task,
    required this.state,
    required this.note,
    required this.who,
    required this.at,
  });

  factory TaskReport.fromJson(Map json) => TaskReport(
    id: json['id'] as String,
    owner: json['owner'] as String,
    chat: json['chat'] as String,
    task: json['task'] as String,
    state: json['state'] as String,
    note: json['note'] as String?,
    who: json['who'] as String,
    at: DateTime.fromMillisecondsSinceEpoch(json['at'] as int),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'owner': owner,
    'chat': chat,
    'task': task,
    'state': state,
    'note': note,
    'who': who,
    'at': at.millisecondsSinceEpoch,
  };
}

/// The line an agent's words in a task's notes stand under: who, and when
/// — "— Claude, 25.11 14:05 —".
String agentLine(String who, DateTime at) =>
    '— $who, ${at.day}.${at.month.toString().padLeft(2, '0')} '
    '${at.hour.toString().padLeft(2, '0')}:'
    '${at.minute.toString().padLeft(2, '0')} —';
