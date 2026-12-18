part of 'sync_store.dart';

typedef _PullKey = (String table, String uuid);

const _pulled = 'sync_pull_rows';

SyncRow _unpackRow(String payload) =>
    SyncRow.fromJson((jsonDecode(payload) as Map).cast<String, Object?>());

extension SyncPullWindow on SyncStore {
  /// Start or resume a download. The fetch position can be ahead of the
  /// applied cursor, but only for pages durably kept in SQLite.
  Future<({int cursor, int? head, bool active, bool ready})> pullWindow(
    String account, {
    bool retryRejected = false,
  }) async {
    final database = await db.database;
    return database.transaction((txn) async {
      final state = await _ownedState(txn, account);
      if (retryRejected) {
        await txn.update('sync_state', {
          'replay': (state['replay'] as int) + 1,
        });
      }
      final fetched = state['pull_cursor'] as int?;
      return (
        cursor: fetched ?? state['cursor'] as int,
        head: state['pull_head'] as int?,
        active: fetched != null,
        ready: state['pull_ready'] == 1,
      );
    });
  }

  /// Pin the current server head for a finite window, including on restart.
  Future<void> beginPullWindow(String account, int since, int head) async {
    final database = await db.database;
    await database.transaction((txn) async {
      final state = await _ownedState(txn, account);
      if (state['pull_cursor'] != null || state['cursor'] != since) {
        throw StateError('The sync download position changed.');
      }
      await txn.update('sync_state', {
        'pull_cursor': since,
        'pull_head': head < since ? since : head,
      });
    });
  }

  /// Keep an ordered page and its checkpoint together. A failed next
  /// request can pick up from here after closing and reopening SQLite.
  Future<int> savePullPage(
    String account,
    int since,
    List<SyncRow> rows, {
    required bool last,
    required bool newer,
  }) async {
    final database = await db.database;
    return database.transaction((txn) async {
      final state = await _ownedState(txn, account);
      if (state['pull_ready'] == 1 ||
          (state['pull_cursor'] ?? state['cursor']) != since) {
        throw StateError('The sync download position changed.');
      }
      var cursor = since;
      final batch = txn.batch();
      for (final row in rows) {
        if (row.seq <= cursor) throw StateError('Sync page is out of order.');
        cursor = row.seq;
        batch.insert(_pulled, {
          'account': account,
          'table_name': row.table,
          'uuid': row.uuid,
          'payload': jsonEncode({...row.toJson(), 'seq': row.seq}),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      // A server row updated during the window can move above its head.
      // Resume from the head, not the skipped row's new sequence.
      if (last) cursor = state['pull_head'] as int? ?? cursor;
      batch.update('sync_state', {
        'pull_cursor': cursor,
        'pull_ready': last ? 1 : 0,
        'pull_newer': newer ? 1 : 0,
      });
      await batch.commit(noResult: true);
      return cursor;
    });
  }

  /// Apply a bounded piece of a complete download. The table order still
  /// gives tasks their groups and log entries their tasks, even when the
  /// parent record had a higher server sequence and arrived in a later page.
  Future<({bool changed, int? rejected, bool newer})> applyPullWindow(
    String account,
    int limit,
  ) async {
    assert(limit > 0);
    final database = await db.database;
    final touched = <int>{};
    final result = await database.transaction((txn) async {
      final state = await _ownedState(txn, account);
      if (state['pull_ready'] != 1) {
        throw StateError('The sync download is incomplete.');
      }
      final replay = state['replay'] as int;
      final keys = <_PullKey>[];
      for (final table in [...SyncStore._tables, null]) {
        keys.addAll(
          await _pullKeys(txn, account, table, replay, limit - keys.length),
        );
        if (keys.length == limit) break;
      }
      final work = <SyncRow>[];
      final settled = <String, SettledTask>{};
      for (final (table, uuid) in keys) {
        final saved = (await txn.query(
          _pulled,
          columns: ['payload'],
          where: 'account = ? AND table_name = ? AND uuid = ?',
          whereArgs: [account, table, uuid],
        )).firstOrNull;
        final row = saved == null
            ? null
            : _unpackRow(saved['payload'] as String);
        final known = table == 'tasks'
            ? await _TaskRevision.read(txn, uuid)
            : null;
        final receipt = known?.acknowledged;
        final rejected = await _rejectedRow(txn, account, table, uuid);
        final picked = _chooseRow(row, receipt, rejected, replay);
        if (picked != null) {
          work.add(picked);
          if (receipt != null) settled[uuid] = receipt;
        }
      }
      var changed = await _applyRows(
        txn,
        account,
        replay,
        work,
        settled,
        touched,
      );
      final discard = txn.batch();
      for (final (table, uuid) in keys) {
        discard.delete(
          _pulled,
          where: 'account = ? AND table_name = ? AND uuid = ?',
          whereArgs: [account, table, uuid],
        );
      }
      await discard.commit(noResult: true);

      // Finish the links and group moves in the same budget as row writes.
      // Let groups and parents from later batches arrive before repairing.
      var room = limit - keys.length;
      if (room == 0) {
        return (changed: changed, rejected: null as int?, newer: false);
      }
      var linked = 0;
      await SyncStore._quiet(txn, () async {
        linked = await SyncStore._linkParents(txn, account, touched, room);
        if (linked < room) {
          linked += await _recoverDeferredLinks(
            txn,
            account,
            touched,
            room - linked,
          );
        }
      });
      room -= linked;
      changed |= linked != 0;
      if (room == 0) {
        return (changed: changed, rejected: null as int?, newer: false);
      }
      final moved = await SyncStore._repairGroups(txn, room);
      changed |= moved != 0;
      if (moved == room) {
        return (changed: changed, rejected: null as int?, newer: false);
      }
      await txn.update('sync_state', {
        'cursor': state['pull_cursor'],
        'pull_cursor': null,
        'pull_head': null,
        'pull_newer': 0,
        'pull_ready': 0,
      });
      return (
        changed: changed,
        rejected: await _rejectedCount(txn, account),
        newer: state['pull_newer'] == 1,
      );
    });
    touchedTasks.addAll(touched);
    return result;
  }
}

Future<Map<String, Object?>> _ownedState(
  Transaction txn,
  String account,
) async {
  final state = (await txn.query('sync_state')).single;
  if (state['account'] != account) {
    throw StateError('The sync account changed during a pull.');
  }
  return state;
}

/// Select at most [limit] keys per source before combining. Payloads are
/// only decoded for the winning keys, not all saved receipts or rejections.
Future<List<_PullKey>> _pullKeys(
  Transaction txn,
  String account,
  String? table,
  int replay,
  int limit,
) async {
  final tables = SyncStore._tables;
  final filter = table == null
      ? 'table_name NOT IN (${List.filled(tables.length, '?').join(', ')})'
      : 'table_name = ?';
  final scope = [account, if (table == null) ...tables else table];
  final keys = <_PullKey>{};
  for (final row in await txn.rawQuery(
    'SELECT table_name, uuid FROM $_pulled WHERE account = ? AND $filter '
    'ORDER BY table_name, uuid LIMIT ?',
    [...scope, limit],
  )) {
    keys.add((row['table_name'] as String, row['uuid'] as String));
  }
  for (final (attempt, ceiling) in [
    ('attempted_schema', AppDatabase.schema),
    ('attempted_replay', replay),
  ]) {
    for (final row in await txn.rawQuery(
      'SELECT table_name, uuid FROM sync_rejected WHERE account = ? AND $filter '
      'AND $attempt < ? ORDER BY table_name, $attempt, uuid LIMIT ?',
      [...scope, ceiling, limit],
    )) {
      keys.add((row['table_name'] as String, row['uuid'] as String));
    }
  }
  if (table == 'tasks') {
    for (final row in await txn.rawQuery(
      '''
      SELECT r.uuid
      FROM task_revisions r
      LEFT JOIN sync_rejected q ON q.account = ?
        AND q.table_name = 'tasks' AND q.uuid = r.uuid
      WHERE r.receipt IS NOT NULL AND (
        q.seq IS NULL OR q.seq < json_extract(r.receipt, ?)
      )
      ORDER BY r.uuid LIMIT ?
    ''',
      [account, r'$.receipt.row.seq', limit],
    )) {
      keys.add(('tasks', row['uuid'] as String));
    }
  }
  final ordered = keys.toList()
    ..sort((a, b) {
      final byTable = a.$1.compareTo(b.$1);
      return byTable != 0 ? byTable : a.$2.compareTo(b.$2);
    });
  return ordered.take(limit).toList();
}

Future<Map<String, Object?>?> _rejectedRow(
  Transaction txn,
  String account,
  String table,
  String uuid,
) async => (await txn.query(
  'sync_rejected',
  columns: ['seq', 'attempted_schema', 'attempted_replay', 'payload'],
  where: 'account = ? AND table_name = ? AND uuid = ?',
  whereArgs: [account, table, uuid],
)).firstOrNull;

SyncRow? _chooseRow(
  SyncRow? row,
  SettledTask? receipt,
  Map<String, Object?>? rejected,
  int replay,
) {
  final known = rejected?['seq'] as int?;
  var picked = row;
  if (receipt case (
    mutation: _,
    receipt: final ack,
  ) when picked == null || picked.seq <= ack.row.seq) {
    picked = ack.row;
  }
  if (rejected == null) return picked;
  if (picked != null && picked.seq > known!) return picked;
  if ((rejected['attempted_schema'] as int) < AppDatabase.schema ||
      (rejected['attempted_replay'] as int) < replay) {
    return _unpackRow(rejected['payload'] as String);
  }
  return null;
}

Future<int> _rejectedCount(Transaction txn, String account) async =>
    (await txn.rawQuery(
          'SELECT COUNT(*) FROM sync_rejected WHERE account = ?',
          [account],
        )).single.values.single
        as int;
