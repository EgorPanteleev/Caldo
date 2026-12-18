import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../mcp/book.dart' show newUuid;
import '../models/task.dart';
import 'database.dart';
import 'sync_columns.dart';

part 'task_revisions.dart';
part 'sync_pull.dart';
part 'sync_links.dart';

/// One row as the server keeps it: the device's row without its local id,
/// and with the ids that point at other rows turned into their uuids.
class SyncRow {
  final String table;
  final String uuid;

  /// Null for a deletion.
  final Map<String, Object?>? data;
  final Object? _malformedData;

  /// When the device that wrote it last changed it, in epoch millis.
  final int updatedAt;
  final bool deleted;

  /// The server's count when it was written; 0 on the way up.
  final int seq;

  /// Done rows travelling inside this task's request, never as loose rows.
  final List<SyncRow> ticks;

  const SyncRow({
    required this.table,
    required this.uuid,
    this.data,
    required this.updatedAt,
    this.deleted = false,
    this.seq = 0,
    this.ticks = const [],
  }) : _malformedData = null;

  SyncRow._fromWire({
    required this.table,
    required this.uuid,
    required Object? payload,
    required this.updatedAt,
    required this.deleted,
    required this.seq,
  }) : data = payload is Map ? payload.cast<String, Object?>() : null,
       _malformedData = payload is Map ? null : payload,
       ticks = const [];

  Map<String, Object?> toJson() => {
    'tbl': table,
    'uuid': uuid,
    if (!deleted) 'data': _malformedData ?? data,
    'updated_at': updatedAt,
    'deleted': deleted,
  };

  factory SyncRow.fromJson(Map<String, Object?> json) => SyncRow._fromWire(
    table: json['tbl'] as String,
    uuid: json['uuid'] as String,
    payload: json['data'],
    updatedAt: (json['updated_at'] as num).toInt(),
    deleted: json['deleted'] as bool? ?? false,
    seq: (json['seq'] as num?)?.toInt() ?? 0,
  );
}

/// This device's pending changes belong to a different sync account.
class SyncAccountMismatch implements Exception {
  final bool legacyOwner;
  const SyncAccountMismatch({required this.legacyOwner});
}

typedef SyncSendCursor = (int, String);

/// The local side of a sync: what has changed here since the server last
/// heard, and what the server has that this device has not.
///
/// The app goes by integer ids and the server by uuids, so this is where one
/// is put into the other — a task's group, a tick's task and group. Nothing
/// else in the app knows a sync exists.
class SyncStore {
  final AppDatabase db;

  SyncStore([AppDatabase? db]) : db = db ?? AppDatabase.instance;

  /// The tasks a pull has written or deleted since this was last cleared,
  /// by id: what a round run with the app closed has to set alarms for.
  final touchedTasks = <int>{};

  /// In the order a pull writes them: a group before its tasks, a task
  /// before its ticks. The vault's are sealed already, and travel as they
  /// are kept; a secret names its key by uuid, not by id, so it needs no
  /// link put into one.
  static const _tables = [
    'lists',
    'tasks',
    'completions',
    'vault_keys',
    'secrets',
    'special_days',
  ];

  /// The account this device's rows were last synced with, and the server's
  /// count it has seen up to.
  Future<(String?, int)> state() async {
    final d = await db.database;
    final row = (await d.query('sync_state')).single;
    return (row['account'] as String?, row['cursor'] as int);
  }

  /// The first account takes up this installation's offline changes. Once
  /// claimed, every edit and tombstone stays with that owner.
  Future<void> adopt(
    String account, {
    required String user,
    bool confirmLegacy = false,
  }) async {
    final d = await db.database;
    await d.transaction((txn) async {
      final held = (await txn.query('sync_state')).single['account'];
      if (held == account) return;
      if (held != null && !(held == user && confirmLegacy)) {
        throw SyncAccountMismatch(legacyOwner: held == user);
      }
      // Replay when moving from an unscoped cursor, including rows an old
      // version may have skipped. Preserve dirty flags and tombstones.
      await txn.update('sync_state', {
        'account': account,
        'cursor': 0,
        'pull_cursor': null,
        'pull_head': null,
        'pull_newer': 0,
        'pull_ready': 0,
      });
    });
  }

  /// Freeze at most [limit] independent writes and their Done effects in
  /// one read. A task and its log changes are a single indivisible write.
  Future<({List<SyncRow> rows, SyncSendCursor? next})> outgoingPage(
    int limit, {
    SyncSendCursor? after,
  }) async {
    assert(limit > 0);
    final db = await this.db.database;
    return db.transaction((txn) async {
      final rows = <SyncRow>[];
      var (phase, key) = after ?? (0, '');
      while (phase <= 2 * _tables.length) {
        final room = limit - rows.length;
        final page = await _outgoingRows(txn, phase, key, room);
        for (final row in page) {
          rows.add(row.table == 'tasks' ? await _withTicks(txn, row) : row);
        }
        if (page.length == room) {
          return (rows: rows, next: (phase, page.last.uuid));
        }
        phase++;
        key = '';
      }
      return (rows: rows, next: null);
    });
  }

  static Future<List<SyncRow>> _outgoingRows(
    Transaction txn,
    int phase,
    String key,
    int limit,
  ) async {
    const outbox = AppDatabase.taskTickOutbox;
    if (phase < _tables.length) {
      final table = _tables[phase];
      final bundled = table == 'completions'
          ? ' AND NOT EXISTS (SELECT 1 FROM $outbox WHERE log_uuid = r.uuid)'
          : '';
      // Keep dirty tasks and outstanding tick effects independently
      // indexable. Either source can fill the page by itself.
      final where = table == 'tasks'
          ? '''
          r.uuid IN (
            SELECT uuid FROM (
              SELECT uuid FROM tasks WHERE uuid > ? AND dirty = 1
              ORDER BY uuid LIMIT ?
            )
            UNION
            SELECT task_uuid FROM (
              SELECT DISTINCT tick.task_uuid
              FROM $outbox tick JOIN tasks t ON t.uuid = tick.task_uuid
              WHERE tick.task_uuid > ? AND t.dirty = 0
              ORDER BY tick.task_uuid LIMIT ?
            )
          )
        '''
          : 'r.uuid > ? AND r.dirty = 1$bundled';
      final rows = await SyncColumns.rows(
        txn,
        table,
        where,
        args: [
          key,
          if (table == 'tasks') ...[limit, key, limit],
        ],
        limit: limit,
        pendingLinks: true,
      );
      return [for (final row in rows) _wireRow(table, row)];
    }
    if (phase < 2 * _tables.length) {
      final table = _tables[phase - _tables.length];
      final bundled = table == 'completions'
          ? ' AND NOT EXISTS (SELECT 1 FROM $outbox WHERE log_uuid = uuid)'
          : '';
      final rows = await txn.query(
        'tombstones',
        where: 'table_name = ? AND uuid > ?$bundled',
        whereArgs: [table, key],
        orderBy: 'uuid',
        limit: limit,
      );
      return [for (final row in rows) _tombstone(row)];
    }
    // A remote deletion can overtake a new local tick. Its revision can
    // settle the remaining log even without a task or local tombstone.
    final gone = await txn.rawQuery(
      '''
      SELECT DISTINCT r.uuid FROM $outbox tick
      JOIN task_revisions r ON r.uuid = tick.task_uuid
      WHERE tick.task_uuid > ? AND r.snapshot IS NULL
        AND NOT EXISTS (SELECT 1 FROM tasks WHERE uuid = tick.task_uuid)
        AND NOT EXISTS (
          SELECT 1 FROM tombstones
          WHERE table_name = 'tasks' AND uuid = tick.task_uuid
        )
      ORDER BY r.uuid LIMIT ?
    ''',
      [key, limit],
    );
    return [
      for (final row in gone)
        SyncRow(
          table: 'tasks',
          uuid: row['uuid'] as String,
          updatedAt: 0,
          deleted: true,
        ),
    ];
  }

  static SyncRow _tombstone(Map<String, Object?> row) => SyncRow(
    table: row['table_name'] as String,
    uuid: row['uuid'] as String,
    updatedAt: row['deleted_at'] as int,
    deleted: true,
  );

  static Future<SyncRow> _withTicks(Transaction txn, SyncRow task) async {
    const owned =
        'SELECT log_uuid FROM ${AppDatabase.taskTickOutbox}'
        ' WHERE task_uuid = ?';
    final live = await SyncColumns.rows(
      txn,
      'completions',
      'r.dirty = 1 AND r.uuid IN ($owned)',
      args: [task.uuid],
      pendingLinks: true,
    );
    final gone = await txn.query(
      'tombstones',
      where: "table_name = 'completions' AND uuid IN ($owned)",
      whereArgs: [task.uuid],
    );
    if (live.isEmpty && gone.isEmpty) return task;
    return SyncRow(
      table: task.table,
      uuid: task.uuid,
      data: task.data,
      updatedAt: task.updatedAt,
      deleted: task.deleted,
      ticks: [
        for (final row in live)
          _wireRow('completions', {...row, 'task_uuid': task.uuid}),
        for (final row in gone) _tombstone(row),
      ],
    );
  }

  static SyncRow _wireRow(String table, Map<String, Object?> row) => SyncRow(
    table: table,
    uuid: row['uuid'] as String,
    updatedAt: row['updated_at'] as int,
    data: SyncColumns.data(table, row),
  );

  static Future<Map<String, Object?>?> _taskRow(
    DatabaseExecutor db,
    String uuid,
  ) async => (await SyncColumns.rows(
    db,
    'tasks',
    'r.uuid = ?',
    args: [uuid],
    pendingLinks: true,
  )).firstOrNull;

  /// Freeze known task edits and first writes that carry Done changes.
  /// Keep the exact command through later edits, restarts and lost replies.
  Future<Map<String, TaskMutation>> taskMutations(List<SyncRow> rows) async {
    final tasks = rows.where((r) => r.table == 'tasks').toList();
    if (tasks.isEmpty) return {};
    final d = await db.database;
    return d.transaction((txn) async {
      final edits = <String, TaskMutation>{};
      for (final row in tasks) {
        final known = await _TaskRevision.read(txn, row.uuid);
        if (known == null && row.ticks.isEmpty) continue;
        final acknowledged = known?.acknowledged;
        final base = acknowledged == null
            ? known?.snapshot
            : acknowledged.mutation.snapshot;
        // A rejected edit can observe a tombstone without making that
        // tombstone the base for subsequent patches.
        final revision = switch (acknowledged) {
          (mutation: final sent, receipt: final receipt) =>
            receipt.applied ? receipt.revision : sent.base,
          null => known?.revision ?? 0,
        };
        final observed = revision == 0 ? known?.snapshot : null;
        final fields = _taskPatch(
          revision == 0 && observed == null ? null : base,
          row.data,
        );
        final mutation =
            known?.pending ??
            TaskMutation(
              newUuid(),
              revision,
              row.data,
              fields,
              ticks: row.ticks,
              initialUpdatedAt: revision == 0 ? row.updatedAt : null,
              initialBaseline: observed == null
                  ? null
                  : {
                      if (observed['updated_at'] case final int stamp) ...{
                        'updated_at': stamp,
                        'data': {
                          for (final MapEntry(:key, :value) in observed.entries)
                            if (key != 'updated_at' && key != 'tick_mark')
                              key: value,
                        },
                      },
                    },
              tickGuard:
                  base != null &&
                      (fields['tick_mark'] != null || row.ticks.isNotEmpty)
                  ? {
                      for (final key in TaskMutation.tickPreconditions)
                        key: base[key],
                    }
                  : null,
            );
        if (known == null) {
          await txn.insert(_TaskRevision.table, {
            'uuid': row.uuid,
            'revision': 0,
            'pending': mutation.encode(),
          });
        } else if (known.pending == null) {
          await txn.update(
            _TaskRevision.table,
            {'pending': mutation.encode()},
            where: 'uuid = ?',
            whereArgs: [row.uuid],
          );
        }
        edits[row.uuid] = mutation;
      }
      return edits;
    });
  }

  /// Retire the outbound command as soon as its receipt is definitive.
  /// The canonical row is still needed for the pull, which can fail or
  /// quarantine the row without holding up the next local patch.
  Future<void> acknowledgeTasks(
    String account,
    Iterable<SettledTask> accepted,
  ) async {
    final d = await db.database;
    await d.transaction((txn) async {
      final state = (await txn.query('sync_state')).single;
      if (state['account'] != account) {
        throw StateError(
          'The sync account changed during task acknowledgement.',
        );
      }
      await _quiet(txn, () async {
        for (final done in accepted) {
          final uuid = done.receipt.row.uuid;
          final known = await _TaskRevision.read(txn, uuid);
          if (known?.pending?.id != done.mutation.id) continue;
          await _settleTicks(txn, done.mutation.ticks);
          await txn.update(
            _TaskRevision.table,
            {'pending': null, 'receipt': _saveReceipt(done)},
            where: 'uuid = ?',
            whereArgs: [uuid],
          );

          final current = await _taskRow(txn, uuid);
          final sent = done.mutation.snapshot;
          if (sent == null && current == null) {
            await txn.delete(
              'tombstones',
              where: 'table_name = ? AND uuid = ?',
              whereArgs: ['tasks', uuid],
            );
          } else if (sent != null &&
              current != null &&
              _taskPatch(sent, _wireRow('tasks', current).data).isEmpty) {
            await txn.update(
              'tasks',
              {'dirty': 0},
              where: 'uuid = ?',
              whereArgs: [uuid],
            );
          }
        }
      });
    });
  }

  /// SQLite may store text or a fraction in an integer column. The model
  /// readers cast those columns to int, and their text columns to String.
  static Object? _readableValue(String type, Object? value) {
    const integerLimit = 9223372036854775808.0;
    return switch ((type, value)) {
      (_, null) || ('INTEGER', int()) || ('TEXT', String()) => value,
      ('INTEGER', final double n)
          when n >= -integerLimit &&
              n < integerLimit &&
              n == n.truncateToDouble() =>
        n.toInt(),
      _ => throw _Rejection.invalidPayload,
    };
  }

  /// Whether anything here is still to be sent.
  Future<bool> hasOutgoing() async {
    final d = await db.database;
    for (final t in _tables) {
      final rows = await d.rawQuery('SELECT 1 FROM $t WHERE dirty = 1 LIMIT 1');
      if (rows.isNotEmpty) return true;
    }
    return (await d.rawQuery('SELECT 1 FROM tombstones LIMIT 1')).isNotEmpty;
  }

  /// Whether [row], as the server now holds it, is what is here already —
  /// this device's own change, heard back from the server once it was
  /// sent, which a round would only bring down to leave as it is.
  Future<bool> holds(SyncRow row) async {
    if (!_tables.contains(row.table)) return false;
    final d = await db.database;
    if (row.table == 'tasks' && !row.deleted) {
      final known = await _TaskRevision.read(d, row.uuid);
      if (known != null && known.revision >= row.seq && row.seq > 0) {
        return true;
      }
      final local = await _taskRow(d, row.uuid);
      return local != null &&
          _sameTask(_wireRow('tasks', local).data!, row.data);
    }
    final here = (await d.query(
      row.table,
      columns: ['updated_at'],
      where: 'uuid = ?',
      whereArgs: [row.uuid],
    )).firstOrNull;
    if (!row.deleted) {
      return here != null &&
          here['updated_at'] == row.updatedAt &&
          (row.table != 'completions' || await _sameDoneLinks(d, row));
    }
    if (here != null) return false;
    // A tombstone can settle a rejected row or a pending parent reference
    // even when the deleted row has never existed locally.
    return (await d.rawQuery(
      'SELECT 1 FROM sync_rejected WHERE account = (SELECT account FROM sync_state) '
      'AND table_name = ? AND uuid = ? AND seq < ? '
      'UNION ALL SELECT 1 FROM sync_task_parents '
      "WHERE ? = 'tasks' AND account = (SELECT account FROM sync_state) "
      'AND parent_uuid = ? '
      'UNION ALL SELECT 1 FROM $_deferredLinks '
      'WHERE account = (SELECT account FROM sync_state) '
      'AND target_table = ? AND target_uuid = ? LIMIT 1',
      [row.table, row.uuid, row.seq, row.table, row.uuid, row.table, row.uuid],
    )).isEmpty;
  }

  /// Notes that [rows] have reached the server. Only as they were sent: a
  /// row changed again while they were on the way is still to be sent.
  Future<void> sent(List<SyncRow> rows) async {
    final d = await db.database;
    await d.transaction((txn) async {
      await _quiet(txn, () async {
        for (final r in rows) {
          if (r.table == 'tasks') {
            await _settleTicks(txn, r.ticks);
            // A legacy fallback may still be in use. Match the actual task
            // sent before taking it off the dirty list, even within one ms.
            await txn.update(
              _TaskRevision.table,
              {'pending': null},
              where: 'uuid = ?',
              whereArgs: [r.uuid],
            );
            final task = await _taskRow(txn, r.uuid);
            if (!r.deleted &&
                (task == null ||
                    _taskPatch(
                      _wireRow('tasks', task).data,
                      r.data,
                    ).isNotEmpty)) {
              continue;
            }
          }
          if (r.deleted) {
            await txn.delete(
              'tombstones',
              where: 'table_name = ? AND uuid = ? AND deleted_at = ?',
              whereArgs: [r.table, r.uuid, r.updatedAt],
            );
          } else {
            await txn.update(
              r.table,
              {'dirty': 0},
              where: 'uuid = ? AND updated_at = ?',
              whereArgs: [r.uuid, r.updatedAt],
            );
          }
        }
      });
    });
  }

  /// A later tick or Undo made during the request is still in the outbox.
  static Future<void> _settleTicks(Transaction txn, List<SyncRow> ticks) async {
    for (final tick in ticks) {
      final changed = tick.deleted
          ? await txn.delete(
              'tombstones',
              where: 'table_name = ? AND uuid = ? AND deleted_at = ?',
              whereArgs: ['completions', tick.uuid, tick.updatedAt],
            )
          : await txn.update(
              'completions',
              {'dirty': 0},
              where: 'uuid = ? AND updated_at = ?',
              whereArgs: [tick.uuid, tick.updatedAt],
            );
      if (changed != 0) {
        await txn.delete(
          AppDatabase.taskTickOutbox,
          where: 'log_uuid = ?',
          whereArgs: [tick.uuid],
        );
      }
    }
  }

  /// Applies one already ordered batch. The caller publishes its checkpoint
  /// in this same transaction.
  Future<bool> _applyRows(
    Transaction txn,
    String account,
    int replay,
    List<SyncRow> rows,
    Map<String, SettledTask> settled,
    Set<int> touched,
  ) async {
    final columns = {
      for (final t in rows.map((r) => r.table).toSet().where(_tables.contains))
        t: {
          for (final c in await txn.rawQuery('PRAGMA table_info($t)'))
            c['name'] as String: c['type'] as String,
        },
    };
    final deletedTasks = <String>{};
    final versions = <_TaskPull>[];
    var changed = false;
    await _quiet(txn, () async {
      for (final r in rows) {
        try {
          final fields = columns[r.table];
          if (fields == null) throw _Rejection.unknownTable;
          final revisioned = r.table == 'tasks' && r.seq > 0;
          final task = revisioned
              ? await _taskPull(txn, r, settled[r.uuid])
              : null;
          if (revisioned && task == null) {
            // A dirty row can defer a rejected candidate. Leave it for a
            // newer server row or replay, without picking it every batch.
            await txn.update(
              'sync_rejected',
              {
                'attempted_schema': AppDatabase.schema,
                'attempted_replay': replay,
              },
              where: 'account = ? AND table_name = ? AND uuid = ?',
              whereArgs: [account, r.table, r.uuid],
            );
            continue;
          }
          final write = revisioned ? task!.write : r;
          // Keep the canonical payload recoverable if a newer local
          // field would hide a bad server value in the merged row.
          if (!r.deleted && !identical(write, r)) _readValues(r, fields);
          if (write != null) {
            changed =
                await _applyOne(
                  txn,
                  write,
                  fields,
                  account,
                  deletedTasks,
                  touched,
                  revisioned: revisioned,
                  keepDirty: task?.local.isNotEmpty ?? false,
                ) ||
                changed;
          } else if (r.deleted) {
            deletedTasks.add(r.uuid);
            await _recordLinkTarget(txn, account, r);
          }
          if (task != null) {
            if (task.discardedUndo case final String tick) {
              await txn.delete(
                'tombstones',
                where: 'table_name = ? AND uuid = ?',
                whereArgs: ['completions', tick],
              );
              await txn.delete(
                AppDatabase.taskTickOutbox,
                where: 'log_uuid = ?',
                whereArgs: [tick],
              );
            }
            versions.add(task);
          }
          await txn.delete(
            'sync_rejected',
            where: 'account = ? AND table_name = ? AND uuid = ?',
            whereArgs: [account, r.table, r.uuid],
          );
        } on _Rejection catch (reason) {
          await txn.insert('sync_rejected', {
            'account': account,
            'table_name': r.table,
            'uuid': r.uuid,
            'seq': r.seq,
            'payload': jsonEncode({...r.toJson(), 'seq': r.seq}),
            'reason': reason.name,
            'attempted_schema': AppDatabase.schema,
            'attempted_replay': replay,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
      // A server deletion settles references to an absent parent as well.
      for (final uuid in deletedTasks) {
        await txn.delete(
          'sync_task_parents',
          where: 'account = ? AND parent_uuid = ?',
          whereArgs: [account, uuid],
        );
      }
      for (final task in versions) {
        await _keepTaskRevision(txn, task);
      }
    });
    return changed;
  }

  /// A task in a deleted group moves home and becomes a local edit to send.
  static Future<int> _repairGroups(Transaction txn, int limit) async {
    final home = await _defaultList(txn);
    if (home == null) return 0;
    return txn.rawUpdate(
      'UPDATE tasks SET list_id = ? WHERE id IN ('
      'SELECT id FROM tasks WHERE list_id NOT IN (SELECT id FROM lists) '
      'ORDER BY id LIMIT ?)',
      [home, limit],
    );
  }

  Future<bool> _applyOne(
    Transaction txn,
    SyncRow r,
    Map<String, String> columns,
    String account,
    Set<String> deletedTasks,
    Set<int> touched, {
    bool revisioned = false,
    bool keepDirty = false,
  }) async {
    final here = (await txn.query(
      r.table,
      columns: [
        'id',
        'updated_at',
        'dirty',
        if (r.table == 'tasks') 'parent_id',
      ],
      where: 'uuid = ?',
      whereArgs: [r.uuid],
    )).firstOrNull;
    final buried = (await txn.query(
      'tombstones',
      columns: ['deleted_at'],
      where: 'table_name = ? AND uuid = ?',
      whereArgs: [r.table, r.uuid],
    )).firstOrNull;
    // Pulling an earlier tick while this device is preparing its Undo
    // must not erase the still-pending log effect based on clock stamps.
    if (r.table == 'completions' &&
        (here?['dirty'] == 1 || buried != null) &&
        (await txn.query(
          AppDatabase.taskTickOutbox,
          columns: ['log_uuid'],
          where: 'log_uuid = ?',
          whereArgs: [r.uuid],
        )).isNotEmpty) {
      return false;
    }
    // Changed or deleted here since: this device's is the later word.
    if (!revisioned &&
        here != null &&
        here['dirty'] == 1 &&
        (here['updated_at'] as int) > r.updatedAt) {
      return false;
    }
    if (!revisioned &&
        buried != null &&
        (buried['deleted_at'] as int) > r.updatedAt) {
      return false;
    }
    // An echo of this device's own write has already been applied.
    final echo =
        !r.deleted &&
        here != null &&
        (revisioned
            ? _sameTask(
                _wireRow('tasks', (await _taskRow(txn, r.uuid))!).data!,
                r.data,
              )
            : here['dirty'] == 0 &&
                  here['updated_at'] == r.updatedAt &&
                  (r.table != 'completions' || await _sameDoneLinks(txn, r)));
    var changed = false;
    if (r.deleted && here != null) {
      final id = here['id'] as int;
      await _writeRow(
        () => txn.delete(r.table, where: 'id = ?', whereArgs: [id]),
      );
      if (r.table == 'tasks') touched.add(id);
      changed = true;
    } else if (echo) {
      // A replay can find a clean child that an older app saved before its
      // parent. Keep the missing link without rewriting the task.
      if (revisioned) {
        await txn.update(
          'tasks',
          {'updated_at': r.updatedAt, 'dirty': keepDirty ? 1 : 0},
          where: 'id = ?',
          whereArgs: [here['id']],
        );
      } else if (r.table == 'tasks' && here['parent_id'] == null) {
        if (r.data?['parent_uuid'] case final String parent) {
          await _rememberParent(txn, account, r.uuid, parent);
        }
      }
    } else if (!r.deleted) {
      final values = {
        ..._readValues(r, columns),
        'uuid': r.uuid,
        'updated_at': r.updatedAt,
        'dirty': keepDirty ? 1 : 0,
      };
      String? pendingParent;
      final missing = <String, String>{};
      for (final MapEntry(key: column, value: (target, name))
          in (SyncColumns.links[r.table] ?? const {}).entries) {
        final linked = r.data![name] as String?;
        final id = linked == null ? null : await _idOf(txn, target, linked);
        if (id == null && linked != null) {
          if (column == 'parent_id') {
            // A parent's tombstone can already have been applied in an
            // earlier batch of the same download.
            final gone =
                r.seq > 0 && await _TaskRevision.deletedInWindow(txn, linked);
            if (!gone) pendingParent = linked;
          } else if (!await _linkTargetDeleted(txn, account, target, linked)) {
            missing[column] = linked;
          }
        }
        // A task needs a group; a tick may outlive its task.
        values[column] =
            id ?? (target == 'lists' ? await _defaultList(txn) : null);
      }
      final int written;
      if (here == null) {
        written = await _writeRow(() => txn.insert(r.table, values));
      } else {
        written = here['id'] as int;
        await _writeRow(
          () => txn.update(
            r.table,
            values,
            where: 'id = ?',
            whereArgs: [written],
          ),
        );
      }
      await _rememberLinkedRow(txn, account, r, missing);
      if (r.table == 'tasks') {
        await _rememberParent(txn, account, r.uuid, pendingParent);
        touched.add(written);
      }
      changed = true;
    }
    if (r.deleted && r.table == 'tasks') deletedTasks.add(r.uuid);
    await _recordLinkTarget(txn, account, r);
    // A row that failed to write must leave its local deletion intact.
    if (buried != null) {
      await txn.delete(
        'tombstones',
        where: 'table_name = ? AND uuid = ?',
        whereArgs: [r.table, r.uuid],
      );
    }
    return changed;
  }

  static Map<String, Object?> _readValues(
    SyncRow r,
    Map<String, String> columns,
  ) {
    final data = r.data;
    if (data == null) throw _Rejection.invalidPayload;
    for (final (_, name) in (SyncColumns.links[r.table] ?? const {}).values) {
      final value = data[name];
      if (value != null && value is! String) throw _Rejection.invalidPayload;
    }
    final task = r.table == 'tasks';
    final values = {
      for (final MapEntry(:key, :value) in data.entries)
        if (!SyncColumns.local.contains(key) &&
            !(task && (key == 'due_day' || key == 'due_at')))
          if (columns[key] case final String type)
            key: _readableValue(type, value),
    };
    if (task && data.containsKey('due_at')) {
      final wire = data['due_at'];
      final due = Task.dateFromWire(
        wire is String ? wire : _readableValue('INTEGER', wire),
        hasTime: values['has_time'] == 1,
      );
      if (due == null) throw _Rejection.invalidPayload;
      values['due_at'] = due.dueAt;
      values['due_day'] = due.dueDate?.toString();
    }
    return values;
  }

  /// Remembers a remote parent even if only its subtask could be applied.
  /// A later version of the subtask can replace or clear the reference.
  static Future<void> _rememberParent(
    Transaction txn,
    String account,
    String child,
    String? parent,
  ) async {
    if (parent == null) {
      await txn.delete(
        'sync_task_parents',
        where: 'account = ? AND child_uuid = ?',
        whereArgs: [account, child],
      );
    } else {
      await txn.insert('sync_task_parents', {
        'account': account,
        'child_uuid': child,
        'parent_uuid': parent,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  /// Materializes links once both tasks are present, including parents
  /// recovered many pulls later. The update clears the pending reference.
  static Future<int> _linkParents(
    Transaction txn,
    String account,
    Set<int> touched,
    int limit,
  ) async {
    final links = await txn.rawQuery(
      '''
      SELECT child.id AS child_id, parent.id AS parent_id
      FROM sync_task_parents pending
      JOIN tasks child ON child.uuid = pending.child_uuid
      JOIN tasks parent ON parent.uuid = pending.parent_uuid
      WHERE pending.account = ? AND child.parent_id IS NULL
      LIMIT ?
    ''',
      [account, limit],
    );
    for (final row in links) {
      final child = row['child_id'] as int;
      await txn.update(
        'tasks',
        {'parent_id': row['parent_id']},
        where: 'id = ?',
        whereArgs: [child],
      );
      touched.add(child);
    }
    return links.length;
  }

  /// SQLite's statement rolls back a constraint failure. Storage errors,
  /// including a full disk or a locked database, abort the whole pull.
  static Future<int> _writeRow(Future<int> Function() write) async {
    try {
      return await write();
    } on DatabaseException catch (error) {
      final code = error.getResultCode();
      // The low byte is the primary code (SQLITE_CONSTRAINT or SQLITE_MISMATCH).
      if (code != null && ((code & 255) == 19 || (code & 255) == 20)) {
        throw _Rejection.constraint;
      }
      rethrow;
    }
  }

  static Future<int?> _idOf(Transaction txn, String table, String uuid) async =>
      (await txn.query(
            table,
            columns: ['id'],
            where: 'uuid = ?',
            whereArgs: [uuid],
          )).firstOrNull?['id']
          as int?;

  static Future<int?> _defaultList(Transaction txn) async =>
      await _idOf(txn, 'lists', AppDatabase.defaultListUuid) ??
      (await txn.query(
            'lists',
            columns: ['id'],
            orderBy: 'created_at ASC, id ASC',
            limit: 1,
          )).firstOrNull?['id']
          as int?;

  /// Runs [body] with the triggers silenced, inside a transaction already
  /// open, so no other connection ever sees them silent.
  static Future<void> _quiet(
    Transaction txn,
    Future<void> Function() body,
  ) async {
    await txn.update('sync_state', {'applying': 1});
    try {
      await body();
    } finally {
      await txn.update('sync_state', {'applying': 0});
    }
  }
}

enum _Rejection implements Exception {
  constraint,
  invalidPayload,
  unknownTable,
}
