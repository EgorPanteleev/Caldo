import 'package:sqflite/sqflite.dart';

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
    String where, [
    List<Object?> args = const [],
  ]) {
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
      'SELECT r.*$picks FROM $table r$joins WHERE $where',
      args,
    );
  }

  static Map<String, Object?> data(String table, Map<String, Object?> row) {
    final linked = links[table] ?? const {};
    final result = {
      for (final MapEntry(:key, :value) in row.entries)
        if (!local.contains(key) && !linked.containsKey(key)) key: value,
    };
    if (table == 'tasks') _toDay(result);
    return result;
  }

  /// An all-day task is due on a day, not at an instant, and it travels as
  /// one ("2026-11-16"). Here it is kept as the local midnight that starts
  /// the day, and that instant sent as it is was a different day to a
  /// device in another time zone: filed on the 16th in Moscow, it arrived
  /// as the 15th in London, overdue. Each end turns the day into its own
  /// midnight.
  static void _toDay(Map<String, Object?> data) {
    final due = data['due_at'];
    if (data['has_time'] != 0 || due is! int) return;
    final day = DateTime.fromMillisecondsSinceEpoch(due);
    data['due_at'] =
        '${day.year.toString().padLeft(4, '0')}-'
        '${day.month.toString().padLeft(2, '0')}-'
        '${day.day.toString().padLeft(2, '0')}';
  }
}
