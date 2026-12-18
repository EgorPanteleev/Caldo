import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../mcp/book.dart' show newUuid;
import 'database.dart';

part 'task_revisions.dart';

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

  /// What a row carries that is this device's alone, or put into a uuid.
  static const _local = {'id', 'uuid', 'updated_at', 'dirty'};
  static const _links = {
    'tasks': {
      'list_id': ('lists', 'list_uuid'),
      'parent_id': ('tasks', 'parent_uuid'),
    },
    'completions': {
      'list_id': ('lists', 'list_uuid'),
      'task_id': ('tasks', 'task_uuid'),
    },
  };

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
      await txn.update('sync_state', {'account': account, 'cursor': 0});
    });
  }

  /// Freeze task snapshots and their log effects in the same read. A tick
  /// made while a batch is being sent belongs to the next task snapshot.
  Future<List<SyncRow>> outgoing() async {
    final d = await db.database;
    return d.transaction((txn) async {
      final rows = <SyncRow>[];
      final owners = {
        for (final r in await txn.query(AppDatabase.taskTickOutbox))
          r['log_uuid'] as String: r['task_uuid'] as String,
      };
      final ticks = <String, List<SyncRow>>{};

      void add(SyncRow row) {
        final task = row.table == 'completions' ? owners[row.uuid] : null;
        if (task == null) {
          rows.add(row);
        } else {
          (ticks[task] ??= []).add(
            SyncRow(
              table: row.table,
              uuid: row.uuid,
              data: row.deleted ? null : {...?row.data, 'task_uuid': task},
              updatedAt: row.updatedAt,
              deleted: row.deleted,
            ),
          );
        }
      }

      for (final table in _tables) {
        final pendingTicks = table == 'tasks'
            ? ' OR r.uuid IN (SELECT task_uuid FROM ${AppDatabase.taskTickOutbox})'
            : '';
        for (final row in await _wireRows(
          txn,
          table,
          'r.dirty = 1$pendingTicks',
        )) {
          add(_wireRow(table, row));
        }
      }
      for (final row in await txn.query('tombstones')) {
        add(
          SyncRow(
            table: row['table_name'] as String,
            uuid: row['uuid'] as String,
            updatedAt: row['deleted_at'] as int,
            deleted: true,
          ),
        );
      }
      final bundled = <SyncRow>[];
      for (final row in rows) {
        final events = row.table == 'tasks' ? ticks.remove(row.uuid) : null;
        bundled.add(
          events == null
              ? row
              : SyncRow(
                  table: row.table,
                  uuid: row.uuid,
                  data: row.data,
                  updatedAt: row.updatedAt,
                  deleted: row.deleted,
                  ticks: events,
                ),
        );
      }
      for (final MapEntry(key: uuid, value: events) in ticks.entries) {
        // A remote deletion can overtake a new local tick while another
        // request is in flight. Its tombstone can settle the remaining log.
        final known = await _TaskRevision.read(txn, uuid);
        if (known != null && known.snapshot == null) {
          bundled.add(
            SyncRow(
              table: 'tasks',
              uuid: uuid,
              updatedAt: 0,
              deleted: true,
              ticks: events,
            ),
          );
        }
      }
      return bundled;
    });
  }

  static Future<List<Map<String, Object?>>> _wireRows(
    DatabaseExecutor db,
    String table,
    String where, [
    List<Object?> args = const [],
  ]) {
    final joins = StringBuffer();
    final picks = StringBuffer();
    var n = 0;
    for (final MapEntry(key: column, value: (target, name))
        in (_links[table] ?? const {}).entries) {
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

  static SyncRow _wireRow(String table, Map<String, Object?> r) {
    final links = _links[table] ?? const {};
    final data = {
      for (final MapEntry(:key, :value) in r.entries)
        if (!_local.contains(key) && !links.containsKey(key)) key: value,
    };
    if (table == 'tasks') _toDay(data);
    return SyncRow(
      table: table,
      uuid: r['uuid'] as String,
      updatedAt: r['updated_at'] as int,
      data: data,
    );
  }

  static Future<Map<String, Object?>?> _taskRow(
    DatabaseExecutor db,
    String uuid,
  ) async => (await _wireRows(db, 'tasks', 'r.uuid = ?', [uuid])).firstOrNull;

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
        final fields = _taskPatch(revision == 0 ? null : base, row.data);
        final mutation =
            known?.pending ??
            TaskMutation(
              newUuid(),
              revision,
              row.data,
              fields,
              ticks: row.ticks,
              initialUpdatedAt: revision == 0 ? row.updatedAt : null,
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

  static Object? _localDueAt(Object? due) {
    if (due is! String) return due;
    // Parsed without a zone, a date is this device's own midnight.
    final day = DateTime.tryParse(due);
    if (day == null) throw _Rejection.invalidPayload;
    return day.millisecondsSinceEpoch;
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
      return here != null && here['updated_at'] == row.updatedAt;
    }
    if (here != null) return false;
    // A tombstone can settle a rejected row or a pending parent reference
    // even when the deleted row has never existed locally.
    return (await d.rawQuery(
      'SELECT 1 FROM sync_rejected WHERE account = (SELECT account FROM sync_state) '
      'AND table_name = ? AND uuid = ? AND seq < ? '
      'UNION ALL SELECT 1 FROM sync_task_parents '
      "WHERE ? = 'tasks' AND account = (SELECT account FROM sync_state) "
      'AND parent_uuid = ? LIMIT 1',
      [row.table, row.uuid, row.seq, row.table, row.uuid],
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

  /// Applies compatible rows and keeps the others beside the new cursor.
  /// A later server version of the same row supersedes the retained one.
  /// An unchanged rejection is tried after a schema upgrade or on request.
  Future<({bool changed, int rejected})> apply(
    List<SyncRow> rows,
    int cursor, {
    required String account,
    bool retryRejected = false,
  }) async {
    final d = await db.database;
    final touched = <int>{};
    final result = await d.transaction((txn) async {
      final state = (await txn.query('sync_state')).single;
      if (state['account'] != account) {
        throw StateError('The sync account changed during a pull.');
      }
      final columns = {
        for (final t in _tables)
          t: {
            for (final c in await txn.rawQuery('PRAGMA table_info($t)'))
              c['name'] as String: c['type'] as String,
          },
      };
      final settled = {
        for (final row in await txn.query(
          _TaskRevision.table,
          columns: ['uuid', 'receipt'],
          where: 'receipt IS NOT NULL',
        ))
          row['uuid'] as String: _readReceipt(row['receipt'] as String),
      };
      final retained = await txn.rawQuery(
        'SELECT table_name, uuid, seq, '
        'CASE WHEN ? OR attempted_schema < ? THEN payload END AS replay '
        'FROM sync_rejected WHERE account = ?',
        [retryRejected ? 1 : 0, AppDatabase.schema, account],
      );
      final seen = {
        for (final row in retained)
          (row['table_name'] as String, row['uuid'] as String):
              row['seq'] as int,
      };
      final todo = {
        for (final row in retained)
          if (row['replay'] case final String payload)
            (
              row['table_name'] as String,
              row['uuid'] as String,
            ): SyncRow.fromJson(
              (jsonDecode(payload) as Map<String, dynamic>)
                  .cast<String, Object?>(),
            ),
      };
      for (final row in [
        ...rows,
        for (final done in settled.values) done.receipt.row,
      ]) {
        final key = (row.table, row.uuid);
        final known = seen[key];
        if (known != null && known >= row.seq) continue;
        final queued = todo[key];
        if (queued == null || queued.seq <= row.seq) todo[key] = row;
      }

      // Groups come before tasks, and tasks before their Done log entries.
      final ordered = [
        for (final t in _tables) ...todo.values.where((r) => r.table == t),
        ...todo.values.where((r) => !_tables.contains(r.table)),
      ];
      final deletedTasks = <String>{};
      final versions = <_TaskPull>[];
      var changed = false;
      await _quiet(txn, () async {
        for (final r in ordered) {
          final key = (r.table, r.uuid);
          try {
            final fields = columns[r.table];
            if (fields == null) throw _Rejection.unknownTable;
            final revisioned = r.table == 'tasks' && r.seq > 0;
            final task = revisioned
                ? await _taskPull(txn, r, settled[r.uuid])
                : null;
            if (revisioned && task == null) continue;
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
            if (seen.remove(key) != null) {
              await txn.delete(
                'sync_rejected',
                where: 'account = ? AND table_name = ? AND uuid = ?',
                whereArgs: [account, r.table, r.uuid],
              );
            }
          } on _Rejection catch (reason) {
            await txn.insert('sync_rejected', {
              'account': account,
              'table_name': r.table,
              'uuid': r.uuid,
              'seq': r.seq,
              'payload': jsonEncode({...r.toJson(), 'seq': r.seq}),
              'reason': reason.name,
              'attempted_schema': AppDatabase.schema,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
            seen[key] = r.seq;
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
        changed = await _linkParents(txn, account, touched) || changed;
        for (final task in versions) {
          await _keepTaskRevision(txn, task);
        }
        await txn.update('sync_state', {
          'cursor': cursor > (state['cursor'] as int)
              ? cursor
              : state['cursor'],
        });
      });
      // A group deleted elsewhere while this device still had tasks in it:
      // they go into the default group, as a deletion here would put them,
      // and that is a change of this device's to send.
      final home = await _defaultList(txn);
      if (home != null) {
        final moved = await txn.rawUpdate(
          'UPDATE tasks SET list_id = ? '
          'WHERE list_id NOT IN (SELECT id FROM lists)',
          [home],
        );
        if (moved > 0) changed = true;
      }
      return (changed: changed, rejected: seen.length);
    });
    touchedTasks.addAll(touched);
    return result;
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
            : here['dirty'] == 0 && here['updated_at'] == r.updatedAt);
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
      for (final MapEntry(key: column, value: (target, name))
          in (_links[r.table] ?? const {}).entries) {
        final linked = r.data![name] as String?;
        var id = linked == null ? null : await _idOf(txn, target, linked);
        // A task needs a group; a tick may outlive its task.
        if (id == null && target == 'lists') id = await _defaultList(txn);
        if (column == 'parent_id' && id == null) pendingParent = linked;
        values[column] = id;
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
      if (r.table == 'tasks') {
        await _rememberParent(txn, account, r.uuid, pendingParent);
        touched.add(written);
      }
      changed = true;
    }
    if (r.deleted && r.table == 'tasks') deletedTasks.add(r.uuid);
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
    for (final (_, name) in (_links[r.table] ?? const {}).values) {
      final value = data[name];
      if (value != null && value is! String) throw _Rejection.invalidPayload;
    }
    return {
      for (final MapEntry(:key, :value) in data.entries)
        if (!_local.contains(key))
          if (columns[key] case final String type)
            key: _readableValue(
              type,
              r.table == 'tasks' && key == 'due_at'
                  ? _localDueAt(value)
                  : value,
            ),
    };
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
  static Future<bool> _linkParents(
    Transaction txn,
    String account,
    Set<int> touched,
  ) async {
    final links = await txn.rawQuery(
      '''
      SELECT child.id AS child_id, parent.id AS parent_id
      FROM sync_task_parents pending
      JOIN tasks child ON child.uuid = pending.child_uuid
      JOIN tasks parent ON parent.uuid = pending.parent_uuid
      WHERE pending.account = ? AND child.parent_id IS NULL
    ''',
      [account],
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
    return links.isNotEmpty;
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
