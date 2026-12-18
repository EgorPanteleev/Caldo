import 'package:sqflite/sqflite.dart';

import '../models/task.dart';

/// The row representation shared by the wire mapper and upgrade snapshots.
abstract final class SyncColumns {
  /// What a row carries that is this device's alone, or put into a uuid.
  static const local = {'id', 'uuid', 'updated_at', 'dirty'};
  static const links = {
    'tasks': {
      'list_id': ('lists', 'list_uuid'),
      'parent_id': ('tasks', 'parent_uuid'),
    },
    'completions': {
      'list_id': ('lists', 'list_uuid'),
      'task_id': ('tasks', 'task_uuid'),
    },
  };

  static Future<List<Map<String, Object?>>> rows(
    DatabaseExecutor db,
    String table,
    String where, {
    List<Object?> args = const [],
    int? limit,
  }) {
    final joins = StringBuffer();
    final picks = StringBuffer();
    var n = 0;
    for (final MapEntry(key: column, value: (target, name))
        in (links[table] ?? const {}).entries) {
      final alias = 'j${n++}';
      joins.write(' LEFT JOIN $target $alias ON $alias.id = r.$column');
      if (column == 'parent_id') {
        joins.write(
          ' LEFT JOIN sync_task_parents pending ON pending.child_uuid = r.uuid'
          ' AND pending.account = (SELECT account FROM sync_state)',
        );
        picks.write(', COALESCE($alias.uuid, pending.parent_uuid) AS $name');
      } else {
        picks.write(', $alias.uuid AS $name');
      }
    }
    return db.rawQuery(
      'SELECT r.*$picks FROM $table r$joins WHERE $where'
      '${limit == null ? '' : ' ORDER BY r.uuid LIMIT ?'}',
      [...args, ?limit],
    );
  }

  static Map<String, Object?> data(String table, Map<String, Object?> row) {
    final linked = links[table] ?? const {};
    final result = {
      for (final MapEntry(:key, :value) in row.entries)
        if (!local.contains(key) && !linked.containsKey(key)) key: value,
    };
    if (table == 'tasks') Task.dateToWire(result);
    return result;
  }
}
