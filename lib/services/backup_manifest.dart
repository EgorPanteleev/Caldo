import 'dart:convert';

import 'package:caldo_worker/models/task.dart';

/// Why a file could not be restored.
enum BackupProblem {
  /// Not a backup of Caldo's at all, or one cut short.
  notCaldo,

  /// Written by a Caldo whose database has columns this one does not know.
  newer,

  /// Android could not read or write the file.
  unreadable,
}

class BackupException implements Exception {
  final BackupProblem problem;
  const BackupException(this.problem);

  @override
  String toString() => 'BackupException(${problem.name})';
}

enum BackupFileState { bundled, onDevice, missing }

/// Portable metadata shared by legacy JSON and framed backups.
class BackupManifest {
  static const legacyFormat = 1;
  static const bundleFormat = 2;

  final DateTime savedAt;
  final int schema;
  final Map<String, List<Map<String, Object?>>> tables;
  final Map<String, Object?> settings;

  const BackupManifest({
    required this.savedAt,
    required this.schema,
    required this.tables,
    required this.settings,
  });

  Map<String, Object?> metadata(int version) => {
    'app': 'caldo',
    'format': version,
    'schema': schema,
    'savedAt': savedAt.millisecondsSinceEpoch,
    'tables': tables,
    'settings': settings,
  };

  String encode() => jsonEncode(metadata(legacyFormat));

  /// Reads a legacy JSON backup.
  static BackupManifest decode(
    String text, {
    required int maxSchema,
    required Iterable<String> supportedTables,
  }) {
    try {
      return fromJson(
        jsonDecode(text),
        maxSchema: maxSchema,
        supportedTables: supportedTables,
      );
    } on FormatException {
      throw const BackupException(BackupProblem.notCaldo);
    }
  }

  static BackupManifest fromJson(
    Object? json, {
    required int maxSchema,
    required Iterable<String> supportedTables,
    Iterable<String>? bundlePaths,
  }) {
    if (json is! Map ||
        json['app'] != 'caldo' ||
        json['schema'] is! int ||
        json['savedAt'] is! int ||
        json['tables'] is! Map ||
        json['format'] is! int? ||
        json['settings'] is! Map?) {
      throw const BackupException(BackupProblem.notCaldo);
    }
    final schema = json['schema'] as int;
    final version = json['format'] as int? ?? 0;
    if (schema > maxSchema ||
        version > (bundlePaths == null ? legacyFormat : bundleFormat)) {
      throw const BackupException(BackupProblem.newer);
    }
    if (bundlePaths != null && version != bundleFormat) {
      throw const BackupException(BackupProblem.notCaldo);
    }
    final tables = <String, List<Map<String, Object?>>>{};
    for (final table in supportedTables) {
      final rows = (json['tables'] as Map)[table];
      if (rows == null) continue;
      if (rows is! List || rows.any((r) => r is! Map)) {
        throw const BackupException(BackupProblem.notCaldo);
      }
      tables[table] = [
        for (final row in rows) Map<String, Object?>.from(row as Map),
      ];
    }
    // Every task names a group and the oldest one is the default; a file
    // with none is not a backup anything could be read back from.
    if (tables['lists']?.isEmpty ?? true) {
      throw const BackupException(BackupProblem.notCaldo);
    }
    final backup = BackupManifest(
      savedAt: DateTime.fromMillisecondsSinceEpoch(json['savedAt'] as int),
      schema: schema,
      tables: tables,
      settings: Map<String, Object?>.from(json['settings'] as Map? ?? const {}),
    );
    if (bundlePaths != null) {
      final named = backup.references;
      if (bundlePaths.any((name) => named[name]?.storageFolder == null)) {
        throw const BackupException(BackupProblem.notCaldo);
      }
    }
    return backup;
  }

  static List<Attachment> _attachmentsOf(Map<String, Object?> row) =>
      Task.attachmentsFrom(
        row['attachments'] is String ? row['attachments'] as String : null,
      );

  Map<String, Attachment> get references => {
    for (final row in tables['tasks'] ?? const [])
      for (final a in _attachmentsOf(row)) a.file: a,
  };

  List<({String name, BackupFileState state})> attachmentPreview({
    required bool Function(String path) isBundled,
    required bool Function(Attachment attachment) onDevice,
  }) => [
    for (final a in references.values)
      (
        name: a.name,
        state: isBundled(a.file)
            ? BackupFileState.bundled
            : onDevice(a)
            ? BackupFileState.onDevice
            : BackupFileState.missing,
      ),
  ];

  /// Applies the attachment destinations chosen by the storage adapter.
  Map<String, List<Map<String, Object?>>> restoreTables(
    Map<String, String> replacements,
  ) => {
    ...tables,
    if (tables['tasks'] case final rows?)
      'tasks': [for (final row in rows) _safeRow(row, replacements)],
  };

  static Map<String, Object?> _safeRow(
    Map<String, Object?> row,
    Map<String, String> replacements,
  ) {
    final attachments = _attachmentsOf(row);
    if (!attachments.any(
      (a) => a.storageFolder == null || replacements.containsKey(a.file),
    )) {
      return row;
    }
    return {
      ...row,
      'attachments': jsonEncode([
        for (final a in attachments)
          if (a.storageFolder != null)
            {...a.toJson(), 'file': replacements[a.file] ?? a.file},
      ]),
    };
  }
}
