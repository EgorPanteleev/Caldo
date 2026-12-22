import 'dart:convert';
import 'dart:io';

import '../utils/uuid.dart';
import 'task_report.dart';

/// Who this worker is, kept beside the session so it is the same worker
/// each time it starts, and where each chat it runs had got to.
class WorkerState {
  final File file;
  late String id;
  String? name;

  /// Per chat: how far into its output file has been sent, the seq the next
  /// piece is sent as, the last two snapshots' seqs, and how far into its
  /// events file has been read.
  final Map<String, Map<String, int>> chats = {};

  /// Per chat moved from its chat to its terminal: when, so what was said
  /// there is read back into the chat from its transcript on the way back.
  final Map<String, int> marks = {};

  /// Per chat spoken to in messages: how far into its program's output has
  /// been handed on, for a worker started again to read on from.
  final Map<String, int> talks = {};

  /// The Start command that owns a chat's current run, if it had one.
  /// A targeted Stop can arrive after this worker has been restarted.
  final startKeys = <String, String>{};

  /// A clear or compact accepted while a turn is still running.
  final deferred = <String, String>{};

  /// Task reports live in the same restart checkpoint as the agent sessions.
  final taskReports = <TaskReport>[];

  /// The folders a project's info was written into one way, before
  /// [ProjectSync] keeps its own list: read once, for their copies to go.
  final Set<String> projectDirs = {};

  WorkerState(this.file, {void Function(String)? log}) {
    void ignored(String location) {
      log?.call('Ignored malformed worker checkpoint at $location.');
    }

    final json = _read(file, ignored);
    final savedId = json['id'];
    id = savedId is String ? savedId : newUuid();
    if (savedId != null && savedId is! String) ignored('id');
    final savedName = json['name'];
    if (savedName is String) {
      name = savedName;
    } else if (savedName != null) {
      ignored('name');
    }

    for (final MapEntry(key: chat, :value) in _fields<Map<String, Object?>>(
      json['chats'],
      'chats',
      ignored,
    ).entries) {
      chats[chat] = _fields<int>(value, 'chats.$chat', ignored);
    }
    marks.addAll(_fields<int>(json['marks'], 'marks', ignored));
    talks.addAll(_fields<int>(json['talks'], 'talks', ignored));
    startKeys.addAll(
      _fields<String>(json['start_keys'], 'start_keys', ignored),
    );
    deferred.addAll(_fields<String>(json['deferred'], 'deferred', ignored));

    final reports = json['task_reports'];
    if (reports is List) {
      for (final (index, row) in reports.indexed) {
        try {
          taskReports.add(TaskReport.fromJson(row as Map));
        } catch (error) {
          if (error is! TypeError && error is! ArgumentError) rethrow;
          ignored('task_reports[$index]');
        }
      }
    } else if (reports != null) {
      ignored('task_reports');
    }

    final directories = json['project_dirs'];
    if (directories is List) {
      for (final (index, directory) in directories.indexed) {
        if (directory is String) {
          projectDirs.add(directory);
        } else {
          ignored('project_dirs[$index]');
        }
      }
    } else if (directories != null) {
      ignored('project_dirs');
    }
  }

  static Map<String, Object?> _read(File file, void Function(String) ignored) {
    if (!file.existsSync()) return const {};
    try {
      final json = jsonDecode(file.readAsStringSync());
      if (json is Map<String, Object?>) return json;
    } on FormatException {
      // A damaged checkpoint must not prevent the worker from starting.
    } on FileSystemException {
      // The file can disappear between the existence check and read.
    }
    ignored('document');
    return const {};
  }

  static Map<String, T> _fields<T>(
    Object? raw,
    String location,
    void Function(String) ignored,
  ) {
    if (raw is! Map<String, Object?>) {
      if (raw != null) ignored(location);
      return {};
    }
    final fields = <String, T>{};
    for (final MapEntry(:key, :value) in raw.entries) {
      if (value is T) {
        fields[key] = value;
      } else {
        ignored('$location.$key');
      }
    }
    return fields;
  }

  /// What was last written, so a save with nothing changed writes
  /// nothing: the worker saves every second while a terminal is open.
  String? _saved;

  void save({bool flush = false}) {
    final text = jsonEncode({
      'id': id,
      'name': name,
      'chats': chats,
      'marks': marks,
      'talks': talks,
      'start_keys': startKeys,
      'deferred': deferred,
      'task_reports': [for (final report in taskReports) report.toJson()],
      'project_dirs': projectDirs.toList(),
    });
    if (text == _saved) return;
    file.parent.createSync(recursive: true);
    final next = File('${file.path}.next')
      ..writeAsStringSync(text, flush: flush);
    next.renameSync(file.path);
    _saved = text;
  }
}
