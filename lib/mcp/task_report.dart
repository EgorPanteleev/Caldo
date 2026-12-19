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
