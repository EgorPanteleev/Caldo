part of 'sync_store.dart';

const _deferredLinks = 'sync_row_links';
const _linkTombstones = 'sync_link_tombstones';

Future<void> _rememberLinkedRow(
  Transaction txn,
  String account,
  SyncRow row,
  Map<String, String> missing,
) async {
  for (final column in SyncColumns.deferred[row.table] ?? const <String>[]) {
    final uuid = missing[column];
    if (uuid == null) {
      await txn.delete(
        _deferredLinks,
        where:
            'account = ? AND source_table = ? AND source_column = ? AND source_uuid = ?',
        whereArgs: [account, row.table, column, row.uuid],
      );
    } else {
      await txn.insert(_deferredLinks, {
        'account': account,
        'source_table': row.table,
        'source_column': column,
        'source_uuid': row.uuid,
        'target_table': SyncColumns.links[row.table]![column]!.$1,
        'target_uuid': uuid,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }
}

Future<void> _recordLinkTarget(
  Transaction txn,
  String account,
  SyncRow row,
) async {
  if (row.table != 'lists' && row.table != 'tasks') return;
  if (row.deleted) {
    await txn.insert(_linkTombstones, {
      'account': account,
      'table_name': row.table,
      'uuid': row.uuid,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  } else {
    await txn.delete(
      _linkTombstones,
      where: 'account = ? AND table_name = ? AND uuid = ?',
      whereArgs: [account, row.table, row.uuid],
    );
  }
}

Future<bool> _linkTargetDeleted(
  Transaction txn,
  String account,
  String table,
  String uuid,
) async => (await txn.query(
  _linkTombstones,
  columns: ['uuid'],
  where: 'account = ? AND table_name = ? AND uuid = ?',
  whereArgs: [account, table, uuid],
  limit: 1,
)).isNotEmpty;

/// Spend the same budget as applying rows. A target that is still absent
/// without a tombstone stays pending for a later window.
Future<int> _recoverDeferredLinks(
  Transaction txn,
  String account,
  Set<int> touched,
  int limit,
) async {
  var recovered = 0;
  for (final MapEntry(key: table, value: columns)
      in SyncColumns.deferred.entries) {
    for (final column in columns) {
      final (target, _) = SyncColumns.links[table]![column]!;
      final links = await txn.rawQuery(
        '''
        SELECT src.id AS source_id, src.uuid AS source_uuid, dst.id AS target_id
        FROM $_deferredLinks pending
        JOIN $table src ON src.uuid = pending.source_uuid
        LEFT JOIN $target dst ON dst.uuid = pending.target_uuid
        LEFT JOIN $_linkTombstones gone
          ON gone.account = pending.account
          AND gone.table_name = pending.target_table AND gone.uuid = pending.target_uuid
        WHERE pending.account = ?
          AND pending.source_table = ? AND pending.source_column = ?
          AND (dst.id IS NOT NULL OR gone.uuid IS NOT NULL)
        LIMIT ?
      ''',
        [account, table, column, limit - recovered],
      );
      for (final row in links) {
        final id = row['source_id'] as int;
        if (row['target_id'] case final int targetId) {
          await txn.update(
            table,
            {column: targetId},
            where: 'id = ?',
            whereArgs: [id],
          );
          if (table == 'tasks') touched.add(id);
        }
        await txn.delete(
          _deferredLinks,
          where:
              'account = ? AND source_table = ? AND source_column = ? AND source_uuid = ?',
          whereArgs: [account, table, column, row['source_uuid']],
        );
      }
      recovered += links.length;
      if (recovered == limit) return recovered;
    }
  }
  return recovered;
}

/// Legacy log rows can acquire a different server sequence at the same
/// timestamp. An echo can skip the write only if its links also agree.
Future<bool> _sameDoneLinks(DatabaseExecutor db, SyncRow row) async {
  final incoming = row.data;
  if (incoming == null) return false;
  final local = (await SyncColumns.rows(
    db,
    'completions',
    'r.uuid = ?',
    args: [row.uuid],
    pendingLinks: true,
  )).firstOrNull;
  if (local == null) return false;
  return SyncColumns.links['completions']!.values.every((link) {
    final (_, name) = link;
    if (!incoming.containsKey(name) || incoming[name] == local[name]) {
      return true;
    }
    return name == 'list_uuid' &&
        incoming[name] == null &&
        local[name] == AppDatabase.defaultListUuid;
  });
}
