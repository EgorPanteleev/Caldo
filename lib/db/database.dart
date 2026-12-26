import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'package:caldo_worker/models/completion.dart';
import '../models/special_day.dart';
import 'package:caldo_worker/models/task.dart';
import '../models/task_list.dart';
import '../models/task_move.dart';
import '../services/vault_storage.dart';
import 'package:caldo_worker/utils/days.dart';
import 'database_schema.dart';
import 'task_dispatch.dart';
import 'task_repository.dart';

export 'task_repository.dart' show TaskSearch;

part 'attachment_scan.dart';

typedef AgentTaskDraft = ({
  String owner,
  String id,
  String message,
  String? choices,
});

enum BackupCopyResult { copied, alreadyCopied, wrongAccount }

class _BackupDestinationChanged implements Exception {
  const _BackupDestinationChanged();
}

/// Owns the local sqflite connection and the app's storage entry points.
class AppDatabase implements VaultStore {
  AppDatabase._(this._dbName);
  static final AppDatabase instance = AppDatabase._('caldo.db');

  /// A database of its own under [name], for a test that needs two devices
  /// at once — a sync's two ends.
  @visibleForTesting
  factory AppDatabase.named(String name) => AppDatabase._(name);

  final String _dbName;
  static const _lists = DatabaseSchema.lists;
  static const _tasks = DatabaseSchema.tasks;
  static const _completions = DatabaseSchema.completions;
  static const _vaultKeys = DatabaseSchema.vaultKeys;
  static const _secrets = DatabaseSchema.secrets;
  static const _specialDays = DatabaseSchema.specialDays;
  static const _syncState = DatabaseSchema.syncState;
  static const _taskDispatches = DatabaseSchema.taskDispatches;
  static const taskTickOutbox = DatabaseSchema.taskTickOutbox;

  /// The uuid the default group has on every device. Each one makes its own
  /// "Personal" on first run; sharing a uuid, they are one group to a sync
  /// rather than a second "Personal" turning up beside the first.
  static const defaultListUuid = DatabaseSchema.defaultListUuid;

  /// Columns that say how a row stands with the sync rather than what it
  /// holds. A backup leaves them out: a restore is a change of its own, and
  /// is stamped as one.
  static const _bookkeeping = {'updated_at', 'dirty'};

  Database? _db;

  Future<Database> get database async {
    return _db ??= await _open();
  }

  Future<Database> _open() async {
    final dir = await getDatabasesPath();
    final path = p.join(dir, _dbName);
    return openDatabase(
      path,
      version: DatabaseSchema.version,
      onCreate: DatabaseSchema.create,
      onUpgrade: DatabaseSchema.upgrade,
    );
  }

  // ---- Lists --------------------------------------------------------------

  Future<List<TaskList>> getLists() async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT l.*,
        (SELECT COUNT(*) FROM $_tasks t WHERE t.list_id = l.id) AS task_count,
        (SELECT COUNT(*) FROM $_tasks t WHERE t.list_id = l.id AND t.done = 0)
          AS open_count
      FROM $_lists l
      ORDER BY (l.sort_order IS NULL) ASC, l.sort_order ASC, l.created_at ASC
    ''');
    return rows.map(TaskList.fromMap).toList();
  }

  /// Writes the order the groups were dragged into: the position of each id
  /// in [ids] becomes its `sort_order`. A group made after that has none and
  /// goes after the lot, at the end of the row where its plus was.
  Future<void> reorderLists(List<int> ids) async {
    final db = await database;
    final batch = db.batch();
    for (var i = 0; i < ids.length; i++) {
      batch.update(
        _lists,
        {'sort_order': i},
        where: 'id = ?',
        whereArgs: [ids[i]],
      );
    }
    await batch.commit(noResult: true);
  }

  Future<TaskList> insertList(TaskList list) async {
    final db = await database;
    final id = await db.insert(_lists, list.toMap()..remove('id'));
    return list.copyWith(id: id);
  }

  /// Writes back a group's name and colour.
  Future<void> updateList(TaskList list) async {
    final db = await database;
    await db.update(
      _lists,
      list.toMap()..remove('id'),
      where: 'id = ?',
      whereArgs: [list.id],
    );
  }

  /// Deletes the group [id], moving its tasks into [into] rather than
  /// deleting them with it: a group is a way of looking at tasks, and taking
  /// one away should not take away what was in it.
  Future<void> deleteList(int id, {required int into}) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.update(
        _tasks,
        {'list_id': into},
        where: 'list_id = ?',
        whereArgs: [id],
      );
      await txn.delete(_lists, where: 'id = ?', whereArgs: [id]);
    });
  }

  // ---- Tasks --------------------------------------------------------------

  late final _taskRows = TaskRepository(() => database);

  Future<List<Task>> getTasks({String query = '', bool includeDone = true}) =>
      _taskRows.getTasks(query: query, includeDone: includeDone);

  static List<Task> matching(List<Task> tasks, String query) =>
      TaskRepository.matching(tasks, query);

  Future<List<Task>> getTasksInRange(DateTime from, DateTime to) =>
      _taskRows.getTasksInRange(from, to);

  Future<List<Task>> getUndated() => _taskRows.getUndated();

  Future<List<Task>> getBoard() => _taskRows.getBoard();

  Future<void> withTaskSnapshot(Future<void> Function(List<Task>) read) =>
      _taskRows.withTaskSnapshot((tasks, _) => read(tasks));

  Future<void> withAttachmentSnapshot(
    Future<void> Function(List<Task>, Set<String>) read,
  ) => _taskRows.withTaskSnapshot((tasks, txn) async {
    final rows = await txn.query(
      'chat_outbox',
      columns: ['files'],
      where: "files != '[]'",
    );
    final queued = {
      for (final row in rows)
        for (final file in jsonDecode(row['files'] as String) as List)
          (file as Map)['file'] as String,
    };
    await read(tasks, queued);
  });

  Future<List<Task>> getOverdue(DateTime before) =>
      _taskRows.getOverdue(before);

  Future<Task?> getTask(int id) => _taskRows.getTask(id);

  Future<Task?> taskByUuid(String uuid) => _taskRows.taskByUuid(uuid);

  Future<String?> taskUuid(int id) => _taskRows.taskUuid(id);

  Future<List<AgentTaskDraft>> agentDrafts(String owner) async {
    final rows = await (await database).query(
      'agent_task_drafts',
      where: 'owner = ?',
      whereArgs: [owner],
      orderBy: 'updated_at DESC',
    );
    return [
      for (final row in rows)
        (
          owner: owner,
          id: row['id'] as String,
          message: row['message'] as String,
          choices: row['choices'] as String?,
        ),
    ];
  }

  // A stale form cannot resurrect the old ID after a conflict was resolved
  // or discard a newer edit when a Create response arrives.
  static const _sameDraft =
      "owner = ? AND id = ? AND message = ? AND COALESCE(choices, '') = ?";

  Future<void> saveAgentDraft(
    AgentTaskDraft before,
    AgentTaskDraft draft,
  ) async {
    final db = await database;
    final values = {
      'owner': draft.owner,
      'id': draft.id,
      'message': draft.message,
      'choices': draft.choices,
      'updated_at': DateTime.now().microsecondsSinceEpoch,
    };
    if (before.message.isEmpty) {
      await db.insert('agent_task_drafts', values);
    } else {
      final changed = await db.update(
        'agent_task_drafts',
        values,
        where: _sameDraft,
        whereArgs: [
          before.owner,
          before.id,
          before.message,
          before.choices ?? '',
        ],
      );
      if (changed != 1) throw StateError('The draft changed.');
    }
  }

  Future<void> removeAgentDraft(AgentTaskDraft draft) async {
    await (await database).delete(
      'agent_task_drafts',
      where: _sameDraft,
      whereArgs: [draft.owner, draft.id, draft.message, draft.choices ?? ''],
    );
  }

  Future<TaskDispatch> queueTaskDispatch({
    required String owner,
    required Task selected,
    required String label,
    required Map<String, Object?> chat,
  }) => _taskRows.queueTaskDispatch(
    owner: owner,
    selected: selected,
    label: label,
    chat: chat,
  );

  Future<List<TaskDispatch>> taskDispatches(String owner) =>
      _taskRows.taskDispatches(owner);

  Future<TaskDispatch?> taskDispatch(String owner, String chat) =>
      _taskRows.taskDispatch(owner, chat);

  Future<bool> cancelTaskDispatch(
    String owner,
    String chat, {
    bool removeChat = false,
  }) => _taskRows.cancelTaskDispatch(owner, chat, removeChat: removeChat);

  Future<void> rejectTaskDispatch(TaskDispatch request, String reason) =>
      _taskRows.rejectTaskDispatch(request, reason);

  Future<bool> removeFailedTaskDispatch(TaskDispatch request) =>
      _taskRows.removeFailedTaskDispatch(request);

  Future<void> finishTaskDispatch(TaskDispatch request) =>
      _taskRows.finishTaskDispatch(request);

  Future<Task> insert(Task task) => _taskRows.insert(task);

  Future<void> update(Task task) => _taskRows.update(task);

  Future<void> delete(int id) => _taskRows.delete(id);

  Future<void> updateAll(List<Task> tasks) => _taskRows.updateAll(tasks);

  Future<void> moveTasksToDay(
    List<Task> tasks,
    CivilDate? day, {
    List<Task>? among,
  }) => _taskRows.moveTasksToDay(tasks, day, among: among);

  Future<TaskDayMove?> putTaskOff(Task shown, CivilDate day) =>
      _taskRows.putTaskOff(shown, day);

  Future<bool> undoDayMove(TaskDayMove move) => _taskRows.undoDayMove(move);

  Future<void> moveTasksToGroup(List<Task> tasks, int group) =>
      _taskRows.moveTasksToGroup(tasks, group);

  Future<void> deleteAll(List<int> ids) => _taskRows.deleteAll(ids);

  Future<List<Task>> getFamilies() => _taskRows.getFamilies();

  Future<void> setOrder(List<int> ids) => _taskRows.setOrder(ids);

  // ---- Ticks ---------------------------------------------------------------

  Future<Task?> complete(Task task, int now) => _taskRows.complete(task, now);

  Future<Task?> setDone(
    int id,
    String? occurrence, {
    required bool done,
    required int now,
    Stage reopenTo = Stage.notStarted,
  }) => _taskRows.setDone(
    id,
    occurrence,
    done: done,
    now: now,
    reopenTo: reopenTo,
  );

  Future<void> moveTaskToStage(Task shown, Stage stage, int now) =>
      _taskRows.moveTaskToStage(shown, stage, now);

  Future<void> completeAll(List<Task> tasks, int now) =>
      _taskRows.completeAll(tasks, now);

  Future<void> reopenAll(List<Task> tasks, int now) =>
      _taskRows.reopenAll(tasks, now);

  Future<bool> undoCompletion(Task original) =>
      _taskRows.undoCompletion(original);

  Future<void> assignAgents(Map<Task, String> sent, Set<Task> later, int now) =>
      _taskRows.assignAgents(sent, later, now);

  Future<List<Completion>> getCompletions(int sinceMs) =>
      _taskRows.getCompletions(sinceMs);

  Future<int> clearCompleted() => _taskRows.clearCompleted();

  // ---- The vault ----------------------------------------------------------

  /// Every key the vault has been sealed with, oldest first. Usually one; a
  /// second comes of two devices each making a vault before either had
  /// heard of the other's, until one of them is unlocked with both.
  @override
  Future<List<Map<String, Object?>>> getVaultKeys() async {
    final db = await database;
    return db.query(_vaultKeys, orderBy: 'created_at ASC, uuid ASC');
  }

  @override
  Future<void> insertVaultKey(Map<String, Object?> key) async {
    final db = await database;
    await db.insert(_vaultKeys, key);
  }

  /// Writes back the key [uuid] sealed afresh, as a new master password
  /// does.
  @override
  Future<void> updateVaultKey(String uuid, Map<String, Object?> key) async {
    final db = await database;
    await db.update(_vaultKeys, key, where: 'uuid = ?', whereArgs: [uuid]);
  }

  /// Every secret, still sealed.
  @override
  Future<List<Map<String, Object?>>> getSecrets() async {
    final db = await database;
    return db.query(_secrets);
  }

  /// Writes a sealed secret under its own [uuid], over the one of that uuid
  /// if there is one.
  @override
  Future<void> putSecret({
    required String uuid,
    required String keyId,
    required String sealed,
    required int createdAt,
  }) async {
    final db = await database;
    final values = {'key_id': keyId, 'sealed': sealed};
    final written = await db.update(
      _secrets,
      values,
      where: 'uuid = ?',
      whereArgs: [uuid],
    );
    if (written == 0) {
      await db.insert(_secrets, {
        ...values,
        'uuid': uuid,
        'created_at': createdAt,
      });
    }
  }

  @override
  Future<void> deleteSecret(String uuid) async {
    final db = await database;
    await db.delete(_secrets, where: 'uuid = ?', whereArgs: [uuid]);
  }

  /// Moves the secrets sealed with the keys [from] over to [into], written
  /// with each one's box sealed afresh, and lets those keys go — all at
  /// once, so no secret is ever left sealed with a key that has gone.
  @override
  Future<void> mergeVaultKeys({
    required Set<String> from,
    required String into,
    required Map<String, String> resealed,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      for (final MapEntry(key: uuid, value: sealed) in resealed.entries) {
        await txn.update(
          _secrets,
          {'key_id': into, 'sealed': sealed},
          where: 'uuid = ?',
          whereArgs: [uuid],
        );
      }
      for (final key in from) {
        await txn.delete(_vaultKeys, where: 'uuid = ?', whereArgs: [key]);
      }
    });
  }

  /// Deletes the vault: every key and every secret, here and — through the
  /// tombstones — on every device that syncs with this one.
  @override
  Future<void> deleteVault() async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete(_secrets);
      await txn.delete(_vaultKeys);
    });
  }

  // ---- Special days -------------------------------------------------------

  /// Every special day, in the order of the year: January's first.
  Future<List<SpecialDay>> getSpecialDays() async {
    final db = await database;
    final rows = await db.query(
      _specialDays,
      orderBy: 'month ASC, day ASC, created_at ASC',
    );
    return rows.map(SpecialDay.fromMap).toList();
  }

  Future<SpecialDay> insertSpecialDay(SpecialDay day) async {
    final db = await database;
    final id = await db.insert(_specialDays, day.toMap()..remove('id'));
    return day.copyWith(id: id);
  }

  Future<void> updateSpecialDay(SpecialDay day) async {
    final db = await database;
    await db.update(
      _specialDays,
      day.toMap()..remove('id'),
      where: 'id = ?',
      whereArgs: [day.id],
    );
  }

  Future<void> deleteSpecialDay(int id) async {
    final db = await database;
    await db.delete(_specialDays, where: 'id = ?', whereArgs: [id]);
  }

  // ---- Backups ------------------------------------------------------------

  /// The tables a backup carries, in the order they are written back: a
  /// task names its group and a tick names its task.
  ///
  /// The vault's go too, as sealed as they are here: a backup is a file
  /// left lying about, and opens no secret without the master password.
  static const backedUp = [
    _lists,
    _tasks,
    _completions,
    _vaultKeys,
    _secrets,
    _specialDays,
  ];

  /// The tables made after backups were, which a backup from before them
  /// does not have.
  static const _laterTables = {_vaultKeys, _secrets, _specialDays};

  // Local backup bookkeeping, created on demand outside the portable schema.
  static const _restoreSettings = 'backup_restore_settings';
  static const _backupCopyReceipts = 'backup_import_receipts';

  static int get schema => DatabaseSchema.version;

  /// The last schema that changed the exported data. Sync bookkeeping alone
  /// does not make a backup incompatible with an older release.
  static const backupSchema = 22;

  /// Every row of every table, as the database holds it. Rows rather than
  /// models, so a column added later is carried without anyone remembering
  /// to add it here.
  Future<Map<String, List<Map<String, Object?>>>> dump() async {
    final db = await database;
    return db.transaction(
      (txn) async => {
        for (final table in backedUp)
          table: [
            for (final row in await txn.query(table))
              {
                for (final MapEntry(:key, :value) in row.entries)
                  if (!_bookkeeping.contains(key)) key: value,
              },
          ],
      },
    );
  }

  /// Replaces everything with [tables], in one transaction: a restore that
  /// fails halfway leaves what was there, not half of each.
  ///
  /// Only the columns this schema has are written. A backup from before a
  /// column existed leaves it to its default, which is what the migration
  /// that added it would have done.
  Future<void> replaceAll(
    Map<String, List<Map<String, Object?>>> tables, {
    void Function()? publishFiles,
    String? portableSettings,
  }) async {
    final db = await database;
    // A backup made before there was a vault leaves the vault as it is
    // rather than emptying it: restoring last month's tasks should not cost
    // every password. Nor every birthday, made since.
    final restored = [
      for (final table in backedUp)
        if (!_laterTables.contains(table) || tables.containsKey(table)) table,
    ];
    await db.transaction((txn) async {
      await txn.update(_taskDispatches, {
        'cancelled': 1,
      }, where: 'cancelled = 0 AND failure IS NULL');
      for (final table in restored.reversed) {
        await txn.delete(table);
      }
      for (final table in restored) {
        final columns = {
          for (final c in await txn.rawQuery('PRAGMA table_info($table)'))
            c['name'] as String: c['type'] as String,
        };
        for (final row in tables[table] ?? const []) {
          final values = <String, Object?>{
            for (final MapEntry(:key, :value) in row.entries)
              if (columns.containsKey(key) && !_bookkeeping.contains(key))
                key: switch ((columns[key], value)) {
                  ('INTEGER', final n?) when n is! int =>
                    throw const FormatException('non-integer backup value'),
                  ('TEXT', final text?) when text is! String =>
                    throw const FormatException('non-text backup value'),
                  _ => value,
                },
          };
          if (values['due_at'] case final int epoch
              when table == _tasks && values['has_time'] != 1) {
            values['due_day'] ??= CivilDate.fromLegacy(epoch).toString();
            values['due_at'] = null;
          }
          await txn.insert(table, values);
        }
      }
      // A backup from before v11 has no uuids, and its rows were given
      // fresh ones as they went in.
      await DatabaseSchema.claimDefaultList(txn);
      await _pruneBackupCopyReceipts(txn);
      if (portableSettings != null) {
        // Preferences have their own storage. Commit the desired values
        // with the rows, so a process stopped before writing preferences
        // can finish applying them on its next start.
        await txn.execute(
          'CREATE TABLE IF NOT EXISTS $_restoreSettings (data TEXT NOT NULL)',
        );
        await txn.delete(_restoreSettings);
        await txn.insert(_restoreSettings, {'data': portableSettings});
      }
      await AttachmentScan._reset(txn);
      // A file must be complete before a committed task can refer to it.
      // Publishing only new copies also makes a crash before commit safe.
      publishFiles?.call();
    });
  }

  static Future<List<String>> _rowUuids(
    DatabaseExecutor db,
    String table, {
    int? first,
  }) async => [
    for (final row in await db.query(
      table,
      columns: ['uuid'],
      where: first == null ? null : 'id >= ?',
      whereArgs: first == null ? null : [first],
    ))
      if (row['uuid'] case final String uuid) uuid,
  ];

  static Future<void> _pruneBackupCopyReceipts(DatabaseExecutor db) async {
    final present = await db.rawQuery(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
      [_backupCopyReceipts],
    );
    if (present.isEmpty) return;
    final receipts = await db.query(_backupCopyReceipts);
    if (receipts.isEmpty) return;
    final groups = (await _rowUuids(db, _lists)).toSet();
    final tasks = (await _rowUuids(db, _tasks)).toSet();
    for (final receipt in receipts) {
      final rows = jsonDecode(receipt['row_uuids'] as String) as Map;
      // UUIDs survive restore. Keep the receipt if any part of the copy
      // remains, even if its tasks have moved to other groups.
      if ((rows[_lists] as List).any(groups.contains) ||
          (rows[_tasks] as List).any(tasks.contains)) {
        continue;
      }
      await db.delete(
        _backupCopyReceipts,
        where: 'account = ? AND fingerprint = ?',
        whereArgs: [receipt['account'], receipt['fingerprint']],
      );
    }
  }

  Future<String?> backupCopyOwner() async =>
      (await (await database).query(_syncState)).single['account'] as String?;

  /// Adds a backup's supported rows without adopting a new owner or touching
  /// existing tasks. Receipt and rows commit together, so retry after restart
  /// cannot make another copy.
  Future<BackupCopyResult> copyBackup({
    required String owner,
    required String fingerprint,
    required bool Function() isCurrent,
    required List<TaskList> groups,
    required List<Task> tasks,
    required void Function() publishFiles,
  }) async {
    final db = await database;
    try {
      return await db.transaction((txn) async {
        final held = (await txn.query(_syncState)).single['account'];
        if (held != owner || !isCurrent()) return BackupCopyResult.wrongAccount;
        // Local bookkeeping like the restore settings journal, never exported.
        await txn.execute('''
          CREATE TABLE IF NOT EXISTS $_backupCopyReceipts (
            account TEXT NOT NULL,
            fingerprint TEXT NOT NULL,
            row_uuids TEXT NOT NULL,
            PRIMARY KEY (account, fingerprint)
          )
        ''');
        final seen = await txn.query(
          _backupCopyReceipts,
          where: 'account = ? AND fingerprint = ?',
          whereArgs: [owner, fingerprint],
          limit: 1,
        );
        if (seen.isNotEmpty) return BackupCopyResult.alreadyCopied;
        final now = DateTime.now().millisecondsSinceEpoch;
        final newest =
            (await txn.rawQuery(
                  'SELECT MAX(created_at) AS newest FROM $_lists',
                )).single['newest']
                as int?;
        final createdAt = newest != null && newest > now ? newest : now;
        final groupIds = <int, int>{};
        for (final group in groups) {
          final values = group.toMap()
            ..remove('id')
            ..['created_at'] = createdAt;
          groupIds[group.id!] = await txn.insert(_lists, values);
        }
        final taskIds = <int, int>{};
        for (final task in tasks) {
          final values = task.toMap()
            ..remove('id')
            ..['list_id'] = groupIds[task.listId]
            ..['parent_id'] = null;
          taskIds[task.id!] = await txn.insert(_tasks, values);
        }
        for (final task in tasks) {
          if (task.parentId case final parent?) {
            await txn.update(
              _tasks,
              {'parent_id': taskIds[parent]},
              where: 'id = ?',
              whereArgs: [taskIds[task.id]],
            );
          }
        }
        // Both tables allocate increasing IDs. Only this transaction has
        // written rows from the first inserted ID onward.
        await txn.insert(_backupCopyReceipts, {
          'account': owner,
          'fingerprint': fingerprint,
          'row_uuids': jsonEncode({
            _lists: await _rowUuids(txn, _lists, first: groupIds.values.first),
            _tasks: taskIds.isEmpty
                ? const []
                : await _rowUuids(txn, _tasks, first: taskIds.values.first),
          }),
        });
        await AttachmentScan._reset(txn);
        if (!isCurrent()) throw const _BackupDestinationChanged();
        // Keep publication inside the same lock used by attachment sweep.
        publishFiles();
        return BackupCopyResult.copied;
      });
    } on _BackupDestinationChanged {
      return BackupCopyResult.wrongAccount;
    }
  }

  Future<String?> pendingBackupSettings() async {
    final db = await database;
    final present = await db.rawQuery(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
      [_restoreSettings],
    );
    if (present.isEmpty) return null;
    return (await db.query(_restoreSettings)).firstOrNull?['data'] as String?;
  }

  Future<void> finishBackupSettings(String applied) async {
    final db = await database;
    await db.delete(_restoreSettings, where: 'data = ?', whereArgs: [applied]);
  }

  /// Closes the connection, so the next access reopens the file. Used by
  /// tests, which start each case from a fresh database.
  Future<void> close() async {
    await _db?.close();
    _db = null;
  }
}
