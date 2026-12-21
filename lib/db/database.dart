import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/completion.dart';
import '../models/special_day.dart';
import '../models/task.dart';
import '../models/task_completion.dart';
import '../models/task_list.dart';
import '../models/task_move.dart';
import '../utils/days.dart';
import '../services/vault_storage.dart';
import 'sync_columns.dart';
import 'task_dispatch.dart';

part 'attachment_scan.dart';

enum BackupCopyResult { copied, alreadyCopied, wrongAccount }

class _BackupDestinationChanged implements Exception {
  const _BackupDestinationChanged();
}

/// Thin wrapper around the local sqflite database that stores task lists and
/// the tasks they contain.
class AppDatabase implements VaultStore {
  AppDatabase._(this._dbName);
  static final AppDatabase instance = AppDatabase._('caldo.db');

  /// A database of its own under [name], for a test that needs two devices
  /// at once — a sync's two ends.
  @visibleForTesting
  factory AppDatabase.named(String name) => AppDatabase._(name);

  final String _dbName;
  static const _dbVersion = 23;
  static const _lists = 'lists';
  static const _tasks = 'tasks';
  static const _completions = 'completions';
  static const _vaultKeys = 'vault_keys';
  static const _secrets = 'secrets';
  static const _specialDays = 'special_days';
  static const _syncState = 'sync_state';
  static const _tombstones = 'tombstones';
  static const _taskDispatches = 'task_agent_outbox';
  static const taskTickOutbox = 'task_tick_outbox';

  /// The uuid the default group has on every device. Each one makes its own
  /// "Personal" on first run; sharing a uuid, they are one group to a sync
  /// rather than a second "Personal" turning up beside the first.
  static const defaultListUuid = '00000000-0000-4000-8000-000000000001';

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
      version: _dbVersion,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE $_lists (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            style_id TEXT NOT NULL DEFAULT 'violet',
            created_at INTEGER NOT NULL,
            sort_order INTEGER
          )
        ''');
        await db.execute('''
          CREATE TABLE $_tasks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            list_id INTEGER NOT NULL DEFAULT 1,
            title TEXT NOT NULL,
            notes TEXT NOT NULL DEFAULT '',
            due_at INTEGER,
            has_time INTEGER NOT NULL DEFAULT 0,
            done INTEGER NOT NULL DEFAULT 0,
            priority INTEGER NOT NULL DEFAULT 0,
            repeat_rule TEXT NOT NULL DEFAULT 'none',
            style_id TEXT,
            created_at INTEGER NOT NULL,
            completed_at INTEGER,
            tick_mark TEXT,
            sort_order INTEGER,
            subtasks TEXT NOT NULL DEFAULT '[]',
            attachments TEXT NOT NULL DEFAULT '[]',
            remind_before INTEGER,
            snoozed_until INTEGER,
            started_at INTEGER,
            duration INTEGER,
            claude TEXT,
            agent TEXT,
            agent_state TEXT,
            parent_id INTEGER
          )
        ''');
        await db.execute('CREATE INDEX idx_tasks_due ON $_tasks (due_at)');
        await db.execute('CREATE INDEX idx_tasks_list ON $_tasks (list_id)');
        await _addParents(db);
        await _createCompletions(db);
        // The same steps an upgrade takes, so a new install and an old one
        // cannot come out with different triggers.
        await _addSync(db);
        await _addSyncRecovery(db);
        await _addVault(db);
        await _addSpecialDays(db);
        await _addTaskRevisions(db);
        await _addTaskTickOutbox(db);
        await _addCivilDates(db);
        await _addTaskDispatches(db);
        await db.insert(_lists, {
          'name': 'Personal',
          'style_id': 'violet',
          'created_at': DateTime.now().millisecondsSinceEpoch,
          'uuid': defaultListUuid,
        });
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          // v1 -> a task can override the colour it takes from its list.
          await db.execute('ALTER TABLE $_tasks ADD COLUMN style_id TEXT');
        }
        if (oldVersion < 3) {
          // v2 -> a day can be put in an order of the user's own. Null until
          // one is, so every day that has never been dragged keeps the
          // ordering it has always had.
          await db.execute('ALTER TABLE $_tasks ADD COLUMN sort_order INTEGER');
        }
        if (oldVersion < 4) {
          // v3 -> a task can carry a checklist, as JSON beside it.
          await db.execute(
            "ALTER TABLE $_tasks ADD COLUMN subtasks TEXT NOT NULL DEFAULT '[]'",
          );
        }
        if (oldVersion < 5) {
          // v4 -> a task can be announced ahead of its time, and a reminder
          // put off from its notification. Null for both follows Settings.
          await db.execute(
            'ALTER TABLE $_tasks ADD COLUMN remind_before INTEGER',
          );
          await db.execute(
            'ALTER TABLE $_tasks ADD COLUMN snoozed_until INTEGER',
          );
        }
        if (oldVersion < 6) {
          // v5 -> a log of ticks, for the Done screen. Started from the
          // last tick each task remembers: a repeating task's earlier rounds
          // were never written down, but its latest one was.
          await _createCompletions(db);
          await db.execute('''
            INSERT INTO $_completions
              (task_id, title, list_id, style_id, done_at)
            SELECT id, title, list_id, style_id, completed_at
            FROM $_tasks WHERE completed_at IS NOT NULL
          ''');
        }
        if (oldVersion < 7) {
          // v6 -> a task can be put in progress on the board. Null for every
          // task there already is: none of them has been.
          await db.execute('ALTER TABLE $_tasks ADD COLUMN started_at INTEGER');
        }
        if (oldVersion < 8) {
          // v7 -> a timed task can have a length, and so an end. Null for
          // every task there already is: each only ever had a start.
          await db.execute('ALTER TABLE $_tasks ADD COLUMN duration INTEGER');
        }
        if (oldVersion < 9) {
          // v8 -> the groups can be put in an order of the user's own. Null
          // until they are, so they stay in the order they were made.
          await db.execute('ALTER TABLE $_lists ADD COLUMN sort_order INTEGER');
        }
        if (oldVersion < 10) {
          // v9 -> a task can carry files and photos, as JSON beside it.
          await db.execute(
            "ALTER TABLE $_tasks ADD COLUMN attachments TEXT NOT NULL DEFAULT '[]'",
          );
        }
        if (oldVersion < 11) {
          // v10 -> every row is ready to be synced: a uuid, a stamp, and a
          // note of what has changed since. Everything there is counts as
          // changed, since no server has seen any of it.
          await _addSync(db);
          await _claimDefault(db);
        }
        if (oldVersion < 12) {
          // v11 -> the vault: its keys and the secrets they seal.
          await _addVault(db);
        }
        if (oldVersion < 13) {
          // v12 -> birthdays and other days of the user's own.
          await _addSpecialDays(db);
        }
        if (oldVersion < 14) {
          // v13 -> a task can be handed to Claude, with the model to use.
          await db.execute('ALTER TABLE $_tasks ADD COLUMN claude TEXT');
        }
        if (oldVersion < 15) {
          // v14 -> what a task was sent to from Schedule or the calendar.
          await db.execute('ALTER TABLE $_tasks ADD COLUMN agent TEXT');
        }
        if (oldVersion < 16) {
          // v15 -> where the agent a task was sent to stands with it.
          await db.execute('ALTER TABLE $_tasks ADD COLUMN agent_state TEXT');
        }
        if (oldVersion < 17) {
          // v16 -> a task can sit under another, as its subtask. Null for
          // every task there already is: each stood alone.
          await db.execute('ALTER TABLE $_tasks ADD COLUMN parent_id INTEGER');
          await _addParents(db);
        }
        if (oldVersion < 18) {
          await _addSyncRecovery(db);
        }
        if (oldVersion < 20) {
          await _addTaskRevisions(db);
          // Replay confirmed accounts to recover earlier skips and learn
          // task baselines. Legacy cursors still wait for owner confirmation.
          await db.update(_syncState, {
            'cursor': 0,
          }, where: "account LIKE '[%'");
        }
        if (oldVersion < 21) {
          await db.execute('ALTER TABLE $_tasks ADD COLUMN tick_mark TEXT');
          await _addTaskTickOutbox(db);
          await _saveUnbasedTasks(db);
        }
        if (oldVersion < 22) {
          await _addCivilDates(db);
          await _freezeLegacyDates(db);
        }
        if (oldVersion < 23) await _addTaskDispatches(db);
      },
    );
  }

  static Future<void> _addTaskDispatches(DatabaseExecutor db) => db.execute('''
    CREATE TABLE IF NOT EXISTS $_taskDispatches (
      id TEXT PRIMARY KEY, owner TEXT NOT NULL, task_uuid TEXT NOT NULL,
      chat TEXT NOT NULL, label TEXT NOT NULL, completed_at INTEGER,
      tick_mark TEXT, reopen_mark TEXT, cancelled INTEGER NOT NULL DEFAULT 0,
      failure TEXT
    )
  ''');

  static Future<void> _addCivilDates(DatabaseExecutor db) async {
    await db.execute('''
      ALTER TABLE $_tasks ADD COLUMN due_day TEXT
      CHECK (
        due_day IS NULL OR
        (has_time = 0 AND due_at IS NULL AND date(due_day, '+0 days') IS due_day)
      )
    ''');
    await db.execute('CREATE INDEX idx_tasks_due_day ON $_tasks (due_day)');
  }

  /// A clean task's revision can still know its exact date from the wire.
  /// For other legacy tasks use the day visible now, without stamping an
  /// edit or changing the server's task baseline.
  static Future<void> _freezeLegacyDates(DatabaseExecutor db) async {
    const day = "date(due_at / 1000.0, 'unixepoch', 'localtime')";
    await db.update(_syncState, {'applying': 1});
    final known = await db.rawQuery('''
      SELECT t.id, r.snapshot FROM $_tasks t
      JOIN task_revisions r ON r.uuid = t.uuid
      WHERE t.dirty = 0 AND t.has_time = 0 AND t.due_at IS NOT NULL
        AND r.snapshot IS NOT NULL
    ''');
    final dates = db.batch();
    for (final row in known) {
      final Object? snapshot;
      try {
        snapshot = jsonDecode(row['snapshot'] as String);
      } on FormatException {
        continue;
      }
      if (snapshot is Map && snapshot['has_time'] == 0) {
        final date = CivilDate.tryParse(snapshot['due_at']);
        if (date != null) {
          dates.update(
            _tasks,
            {'due_day': date.toString(), 'due_at': null},
            where: 'id = ?',
            whereArgs: [row['id']],
          );
        }
      }
    }
    // Freeze an outstanding Undo's matching epoch with its task. A later
    // timezone change must not make the queued Undo look like a new edit.
    final queued = await db.rawQuery('''
      SELECT o.log_uuid, o.undo_fields, t.due_at, $day AS frozen_day
      FROM $taskTickOutbox o JOIN $_tasks t ON t.uuid = o.task_uuid
      WHERE o.undo_fields IS NOT NULL AND t.has_time = 0 AND $day IS NOT NULL
    ''');
    for (final row in queued) {
      final fields = jsonDecode(row['undo_fields']! as String) as Map;
      if (fields['due_at'] != row['due_at']) continue;
      fields.remove('due_at');
      fields['due_day'] = row['frozen_day'];
      dates.update(
        taskTickOutbox,
        {'undo_fields': jsonEncode(fields)},
        where: 'log_uuid = ?',
        whereArgs: [row['log_uuid']],
      );
    }
    await dates.commit(noResult: true);
    await db.execute('''
      UPDATE $_tasks SET due_day = $day, due_at = NULL
      WHERE has_time = 0 AND $day IS NOT NULL
    ''');
    await db.update(_syncState, {'applying': 0});
  }

  /// Keep the last local shape before edits on the new client. Clean rows
  /// are the observed baseline. Pending legacy writes still have their
  /// original timestamp for applying the older client's ordering rule.
  static Future<void> _saveUnbasedTasks(DatabaseExecutor db) async {
    final rows = await SyncColumns.rows(
      db,
      _tasks,
      '(SELECT account FROM $_syncState) IS NOT NULL AND '
      'NOT EXISTS (SELECT 1 FROM task_revisions WHERE uuid = r.uuid)',
    );
    final batch = db.batch();
    for (final row in rows) {
      final baseline = SyncColumns.data(_tasks, row);
      if (row['dirty'] == 1) baseline['updated_at'] = row['updated_at'];
      batch.insert('task_revisions', {
        'uuid': row['uuid'],
        'revision': 0,
        'snapshot': jsonEncode(baseline),
      });
    }
    await batch.commit(noResult: true);
  }

  static Future<void> _addTaskTickOutbox(DatabaseExecutor db) => db.execute('''
        CREATE TABLE $taskTickOutbox (
          log_uuid TEXT PRIMARY KEY NOT NULL,
          task_uuid TEXT NOT NULL,
          undo_fields TEXT
        )
      ''');

  static Future<void> _addTaskRevisions(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE task_revisions (
        uuid TEXT PRIMARY KEY NOT NULL,
        revision INTEGER NOT NULL,
        snapshot TEXT,
        pending TEXT,
        receipt TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX task_revision_receipts ON task_revisions (uuid) '
      'WHERE receipt IS NOT NULL',
    );
  }

  static Future<void> _addParents(DatabaseExecutor db) =>
      db.execute('CREATE INDEX idx_tasks_parent ON $_tasks (parent_id)');

  /// Now in epoch millis, in SQL. `unixepoch('subsec')` would say it more
  /// plainly but needs SQLite 3.42, newer than older Androids carry.
  static const _nowMs =
      "CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER)";

  /// A random (version 4) uuid, in SQL, made afresh for each row.
  static const _newUuid =
      "lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' "
      "|| substr(lower(hex(randomblob(2))), 2) || '-' "
      "|| substr('89ab', 1 + (random() & 3), 1) "
      "|| substr(lower(hex(randomblob(2))), 2) || '-' "
      '|| lower(hex(randomblob(6)))';

  /// Makes every table syncable (schema v11).
  ///
  /// Rows keep their integer ids, which the alarms, the widget and every
  /// screen go by; a uuid beside each is what devices know a row by, since
  /// two of them offline would both hand out the next integer. Ids that
  /// point at other rows (a task's group, a tick's task) are put into uuids
  /// only on the way to the server.
  ///
  /// The stamping is done by triggers rather than by each write: a write
  /// comes from a screen, a reminder's button, the widget's tick on an
  /// isolate of its own, or a restore, and a path that forgot to stamp would
  /// be a change no other device ever hears of. A deletion leaves a
  /// tombstone, or a device could not tell a row deleted here from one it
  /// has not been sent yet. While `sync_state.applying` is set — a sync
  /// writing what it pulled — none of them fire, so what came from the
  /// server is not sent straight back to it.
  static Future<void> _addSync(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE $_syncState (
        id INTEGER PRIMARY KEY CHECK (id = 0),
        applying INTEGER NOT NULL DEFAULT 0,
        cursor INTEGER NOT NULL DEFAULT 0,
        account TEXT
      )
    ''');
    await db.insert(_syncState, {'id': 0});
    await db.execute('''
      CREATE TABLE $_tombstones (
        table_name TEXT NOT NULL,
        uuid TEXT NOT NULL,
        deleted_at INTEGER NOT NULL,
        PRIMARY KEY (table_name, uuid)
      )
    ''');
    for (final table in const [_lists, _tasks, _completions]) {
      await db.execute('ALTER TABLE $table ADD COLUMN uuid TEXT');
      await db.execute(
        'ALTER TABLE $table ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute(
        'ALTER TABLE $table ADD COLUMN dirty INTEGER NOT NULL DEFAULT 1',
      );
      await db.execute(
        'UPDATE $table SET uuid = $_newUuid, updated_at = $_nowMs',
      );
      await _stamp(db, table);
    }
  }

  static Future<void> _addSyncRecovery(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE sync_rejected (
        account TEXT NOT NULL,
        table_name TEXT NOT NULL,
        uuid TEXT NOT NULL,
        seq INTEGER NOT NULL,
        payload TEXT NOT NULL,
        reason TEXT NOT NULL,
        attempted_schema INTEGER NOT NULL,
        PRIMARY KEY (account, table_name, uuid)
      )
    ''');
    await db.execute('''
      CREATE TABLE sync_task_parents (
        account TEXT NOT NULL,
        child_uuid TEXT NOT NULL,
        parent_uuid TEXT NOT NULL,
        PRIMARY KEY (account, child_uuid)
      )
    ''');
    // An explicit change of parent replaces the remembered server link.
    await db.execute('''
      CREATE TRIGGER sync_task_reparented AFTER UPDATE OF parent_id ON tasks
        WHEN NEW.parent_id IS NOT OLD.parent_id
      BEGIN
        DELETE FROM sync_task_parents WHERE child_uuid = NEW.uuid
          AND account = (SELECT account FROM sync_state);
      END
    ''');
    await db.execute('''
      CREATE TRIGGER sync_task_removed AFTER DELETE ON tasks
      BEGIN
        DELETE FROM sync_task_parents WHERE child_uuid = OLD.uuid
          AND account = (SELECT account FROM sync_state);
      END
    ''');
  }

  /// The columns a table made after v11 is born with, for the sync.
  static const _syncColumns =
      'uuid TEXT, updated_at INTEGER NOT NULL DEFAULT 0, '
      'dirty INTEGER NOT NULL DEFAULT 1';

  /// Gives [table] — one with the sync's columns — the triggers that stamp
  /// its changes and bury its deletions.
  static Future<void> _stamp(DatabaseExecutor db, String table) async {
    const quiet = '(SELECT applying FROM $_syncState) = 0';
    await db.execute('CREATE UNIQUE INDEX idx_${table}_uuid ON $table (uuid)');
    // A row given a uuid keeps it: a restore, and later a sync, write
    // rows that already have one.
    await db.execute('''
      CREATE TRIGGER ${table}_inserted AFTER INSERT ON $table WHEN $quiet
      BEGIN
        UPDATE $table
          SET uuid = COALESCE(NEW.uuid, $_newUuid),
              updated_at = $_nowMs, dirty = 1
          WHERE id = NEW.id;
        DELETE FROM $_tombstones
          WHERE table_name = '$table' AND uuid = NEW.uuid;
      END
    ''');
    await db.execute('''
      CREATE TRIGGER ${table}_updated AFTER UPDATE ON $table WHEN $quiet
      BEGIN
        UPDATE $table SET updated_at = $_nowMs, dirty = 1 WHERE id = NEW.id;
      END
    ''');
    await db.execute('''
      CREATE TRIGGER ${table}_deleted AFTER DELETE ON $table
        WHEN OLD.uuid IS NOT NULL AND $quiet
      BEGIN
        INSERT OR REPLACE INTO $_tombstones (table_name, uuid, deleted_at)
          VALUES ('$table', OLD.uuid, $_nowMs);
      END
    ''');
  }

  /// The vault (schema v12): the keys secrets are sealed with, each sealed
  /// in turn with the master password, and the secrets.
  ///
  /// Nothing here can be read without the password. A key's row holds the
  /// salt and the setting the password is made into a key with, the vault's
  /// key sealed with that, and a box (`proof`) that only the vault's key
  /// opens — how a key handed back by the fingerprint is known to be the
  /// right one. A secret's row holds the uuid of the key it is sealed with
  /// and the box; even its name is inside.
  ///
  /// Synced and backed up like every other table: what leaves the device is
  /// what is here, already sealed.
  static Future<void> _addVault(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE $_vaultKeys (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        salt TEXT NOT NULL,
        kdf TEXT NOT NULL,
        wrapped TEXT NOT NULL,
        proof TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        $_syncColumns
      )
    ''');
    await db.execute('''
      CREATE TABLE $_secrets (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        key_id TEXT NOT NULL,
        sealed TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        $_syncColumns
      )
    ''');
    await _stamp(db, _vaultKeys);
    await _stamp(db, _secrets);
  }

  /// Birthdays, anniversaries and other days that come back every year
  /// (schema v13): a month and a day, the year it began when known.
  static Future<void> _addSpecialDays(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE $_specialDays (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        kind TEXT NOT NULL DEFAULT 'birthday',
        month INTEGER NOT NULL,
        day INTEGER NOT NULL,
        year INTEGER,
        style_id TEXT NOT NULL DEFAULT 'pink',
        remind INTEGER NOT NULL DEFAULT 1,
        created_at INTEGER NOT NULL,
        $_syncColumns
      )
    ''');
    await _stamp(db, _specialDays);
  }

  /// Gives the oldest group — the default, which cannot be deleted — the
  /// uuid every device's default has, unless one already has it.
  static Future<void> _claimDefault(DatabaseExecutor db) async {
    final held = await db.query(
      _lists,
      where: 'uuid = ?',
      whereArgs: [defaultListUuid],
    );
    if (held.isNotEmpty) return;
    await db.rawUpdate(
      'UPDATE $_lists SET uuid = ? WHERE id = '
      '(SELECT id FROM $_lists ORDER BY created_at ASC, id ASC LIMIT 1)',
      [defaultListUuid],
    );
    await db.delete(
      _tombstones,
      where: 'table_name = ? AND uuid = ?',
      whereArgs: [_lists, defaultListUuid],
    );
  }

  static Future<void> _createCompletions(Database db) async {
    await db.execute('''
      CREATE TABLE $_completions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        task_id INTEGER,
        title TEXT NOT NULL,
        list_id INTEGER NOT NULL DEFAULT 1,
        style_id TEXT,
        done_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_completions_at ON $_completions (done_at)',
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

  /// Every task, which is what the search screen asks for. [query] matches
  /// the title, the notes, a subtask or an attachment's name; when [includeDone] is false only open
  /// tasks come back.
  Future<List<Task>> getTasks({
    String query = '',
    bool includeDone = true,
  }) async {
    final db = await database;
    final rows = await db.query(
      _tasks,
      where: includeDone ? null : 'done = 0',
      orderBy: _order,
    );
    return matching(rows.map(Task.fromMap).toList(), query);
  }

  /// Those of [tasks] whose title, notes, a step of their checklist or an
  /// attachment's name hold [query], in any case; all of them for none.
  static List<Task> matching(List<Task> tasks, String query) {
    if (query.isEmpty) return tasks;
    // Matched here rather than with LIKE, which SQLite folds case for in
    // ASCII alone: "задача" never found "Задача", and the LIKE ran ahead of
    // the match here and threw it away. The checklist and the attachments
    // are JSON besides, which a LIKE for "done" or "mime" matched in every
    // task that had either. A LIKE over four columns read every row anyway.
    final needle = query.toLowerCase();
    return [
      for (final task in tasks)
        if (_searchFields(
          task,
        ).any((text) => text.toLowerCase().contains(needle)))
          task,
    ];
  }

  /// Keep fields separate so matching cannot span a title and its notes.
  static Iterable<String> _searchFields(Task task) sync* {
    yield task.title;
    yield task.notes;
    for (final step in task.subtasks) {
      yield step.title;
    }
    for (final attachment in task.attachments) {
      yield attachment.name;
    }
  }

  /// Every dated task inside the calendar's half-open local day window.
  Future<List<Task>> getTasksInRange(DateTime from, DateTime to) async {
    final db = await database;
    final rows = await db.query(
      _tasks,
      where: '(due_at >= ? AND due_at < ?) OR (due_day >= ? AND due_day < ?)',
      whereArgs: [
        _localBoundary(from),
        _localBoundary(to),
        CivilDate.of(from).toString(),
        CivilDate.of(to).toString(),
      ],
      orderBy: _order,
    );
    return rows.map(Task.fromMap).toList();
  }

  // The calendar uses UTC as a carrier for a day that the local zone skipped.
  // The timed range still starts and ends at the local wall-clock boundary.
  static int _localBoundary(DateTime day) => day.isUtc
      ? CivilDate.of(day).atLocal().millisecondsSinceEpoch
      : day.millisecondsSinceEpoch;

  /// Tasks with no due date at all — they belong to their list only.
  Future<List<Task>> getUndated() async {
    final db = await database;
    final rows = await db.query(
      _tasks,
      where: 'due_at IS NULL AND due_day IS NULL',
      orderBy: _order,
    );
    return rows.map(Task.fromMap).toList();
  }

  /// What the board sorts into its columns: every open task, and every done
  /// one that is still kept. A repeating task is never among the done ones —
  /// ticked, it rolls on to its next round, which has not been started.
  Future<List<Task>> getBoard() async {
    final db = await database;
    final rows = await db.query(_tasks);
    return rows.map(Task.fromMap).toList();
  }

  /// Holds the task references stable while the attachment sweep deletes
  /// unreferenced files. Restore publishes new files under the same lock.
  Future<void> withTaskSnapshot(Future<void> Function(List<Task>) read) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query(_tasks);
      await read(rows.map(Task.fromMap).toList());
    });
  }

  /// Open tasks that were due before the local day [before] — the backlog.
  Future<List<Task>> getOverdue(DateTime before) async {
    final db = await database;
    final rows = await db.query(
      _tasks,
      where: 'done = 0 AND (due_at < ? OR due_day < ?)',
      whereArgs: [_localBoundary(before), CivilDate.of(before).toString()],
      // High priority first and then however late each one is, unless the
      // backlog has been dragged into an order of its own — the rule a day
      // nobody has arranged follows (`TaskProvider._compare`).
      orderBy:
          '(sort_order IS NULL) ASC, sort_order ASC, priority DESC, '
          '$_dueOrder ASC',
    );
    return rows.map(Task.fromMap).toList();
  }

  /// The task with [id], or null if there is none any more — what a
  /// notification's button or the widget asks for, holding only an id.
  Future<Task?> getTask(int id) async {
    final db = await database;
    final rows = await db.query(_tasks, where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : Task.fromMap(rows.first);
  }

  /// The task going by [uuid] on the server, as a chat names its own;
  /// null if it is not on this device.
  Future<Task?> taskByUuid(String uuid) async {
    final db = await database;
    final rows = await db.query(_tasks, where: 'uuid = ?', whereArgs: [uuid]);
    return rows.isEmpty ? null : Task.fromMap(rows.first);
  }

  /// The uuid a task goes by on the server: the Agents tab's chats name
  /// their task by it.
  Future<String?> taskUuid(int id) async {
    final db = await database;
    final rows = await db.query(
      _tasks,
      columns: ['uuid'],
      where: 'id = ?',
      whereArgs: [id],
    );
    return rows.isEmpty ? null : rows.first['uuid'] as String?;
  }

  /// Keep an unsent assignment and its original chat id across restarts.
  /// The server will mark or reopen the task when it accepts the chat.
  Future<TaskDispatch> queueTaskDispatch({
    required String owner,
    required Task selected,
    required String label,
    required Map<String, Object?> chat,
  }) async {
    final db = await database;
    return db.transaction((txn) async {
      final held = (await txn.query(_syncState)).single['account'];
      if (held != null && held != owner) {
        throw StateError('This device’s tasks belong to another account.');
      }
      final id = selected.id;
      final row = id == null ? null : await _tickRow(txn, id);
      final current = row == null ? null : Task.fromMap(row);
      if (current == null ||
          current.done != selected.done ||
          current.completedAt != selected.completedAt ||
          current.tickMark != selected.tickMark) {
        throw StateError('The selected task was completed or removed.');
      }
      final task = row!['uuid'] as String;
      final earlier = (await txn.query(
        _taskDispatches,
        where:
            'owner = ? AND task_uuid = ? AND cancelled = 0 AND failure IS NULL',
        whereArgs: [owner, task],
      )).map(TaskDispatch.fromRow);
      for (final request in earlier) {
        if (request.stillApplies(current)) return request;
      }
      final request = TaskDispatch(
        owner: owner,
        chat: {...chat, 'task_uuid': task, 'title': current.title.trim()},
        label: label,
        completedAt: current.completedAt,
        tickMark: current.tickMark,
        reopenMark: current.done
            ? Task.reopenMark(task, current.occurrence)
            : null,
      );
      await txn.insert(_taskDispatches, request.toRow());
      return request;
    });
  }

  Future<List<TaskDispatch>> taskDispatches(String owner) async {
    final db = await database;
    final rows = await db.query(
      _taskDispatches,
      where: 'owner = ?',
      whereArgs: [owner],
      orderBy: 'rowid',
    );
    return rows.map(TaskDispatch.fromRow).toList();
  }

  Future<TaskDispatch?> taskDispatch(String owner, String chat) async {
    final db = await database;
    final row = (await db.query(
      _taskDispatches,
      where: 'owner = ? AND id = ?',
      whereArgs: [owner, chat],
    )).firstOrNull;
    return row == null ? null : TaskDispatch.fromRow(row);
  }

  Future<bool> cancelTaskDispatch(
    String owner,
    String chat, {
    bool removeChat = false,
  }) async {
    final db = await database;
    final changed = await db.rawUpdate(
      'UPDATE $_taskDispatches SET cancelled = MAX(cancelled, ?) '
      'WHERE owner = ? AND id = ? AND failure IS NULL',
      [removeChat ? 2 : 1, owner, chat],
    );
    return changed != 0;
  }

  /// The server definitively rejected creation. Keep the failed opening
  /// for the user, unless they already asked to remove it.
  Future<void> rejectTaskDispatch(TaskDispatch request, String reason) async {
    final db = await database;
    await db.transaction((txn) async {
      final keys = [request.owner, request.id];
      await txn.delete(
        _taskDispatches,
        where: 'owner = ? AND id = ? AND cancelled = 2',
        whereArgs: keys,
      );
      await txn.update(
        _taskDispatches,
        {'failure': reason, 'cancelled': 0},
        where: 'owner = ? AND id = ?',
        whereArgs: keys,
      );
    });
  }

  Future<bool> removeFailedTaskDispatch(TaskDispatch request) async {
    final db = await database;
    final removed = await db.delete(
      _taskDispatches,
      where: 'owner = ? AND id = ? AND failure IS NOT NULL',
      whereArgs: [request.owner, request.id],
    );
    return removed != 0;
  }

  /// A cancellation queued during the request still needs its own reply,
  /// even if the create happened to finish first.
  Future<void> finishTaskDispatch(TaskDispatch request) async {
    final db = await database;
    await db.delete(
      _taskDispatches,
      where: 'owner = ? AND id = ? AND cancelled = ? AND failure IS NULL',
      whereArgs: [request.owner, request.id, request.cancellation],
    );
  }

  Future<Task> insert(Task task) async {
    final db = await database;
    final id = await db.insert(_tasks, task.toMap()..remove('id'));
    return task.copyWith(id: id);
  }

  Future<void> update(Task task) async {
    final db = await database;
    await db.update(
      _tasks,
      task.toMap(),
      where: 'id = ?',
      whereArgs: [task.id],
    );
  }

  /// Deletes task [id] and its subtasks, to any depth: a subtask is a piece
  /// of its parent's work, and left behind it would be a piece of nothing.
  Future<void> delete(int id) => deleteAll([id]);

  /// Writes back every one of [tasks] in one transaction — for what is
  /// done to several picked out at once, which should not be left half done
  /// or cost a round trip each.
  Future<void> updateAll(List<Task> tasks) async {
    if (tasks.isEmpty) return;
    final db = await database;
    final batch = db.batch();
    for (final task in tasks) {
      batch.update(_tasks, task.toMap(), where: 'id = ?', whereArgs: [task.id]);
    }
    await batch.commit(noResult: true);
  }

  /// Apply a day move and its destination ordering together. A card may
  /// have changed while it was lifted, so only the current row supplies
  /// its time and fields outside the move.
  Future<void> moveTasksToDay(
    List<Task> tasks,
    CivilDate? day, {
    List<Task>? among,
  }) async {
    if (tasks.isEmpty) return;
    final db = await database;
    await db.transaction((txn) async {
      var moved = false;
      for (final shown in tasks) {
        if (await _writeDayMove(txn, shown, day) != null) moved = true;
      }
      if (!moved || among == null) return;
      final ordered = among.where((task) => task.id != null).toList();
      if (ordered.length < 2) return;
      // Old target rows can have left the day before this transaction.
      final match = day == null
          ? 'due_at IS NULL AND due_day IS NULL'
          : '(due_day = ? OR (due_at >= ? AND due_at < ?))';
      final dayArgs = day == null
          ? const <Object>[]
          : [
              day.toString(),
              _localBoundary(day.calendar),
              _localBoundary(addDays(day.calendar, 1)),
            ];
      final batch = txn.batch();
      for (var i = 0; i < ordered.length; i++) {
        final task = ordered[i];
        batch.update(
          _tasks,
          {'sort_order': i},
          where: 'id = ? AND created_at = ? AND list_id = ? AND $match',
          whereArgs: [task.id, task.createdAt, task.listId, ...dayArgs],
        );
      }
      await batch.commit(noResult: true);
    });
  }

  /// Put Off keeps the actual move so its Undo can be checked later.
  Future<TaskDayMove?> putTaskOff(Task shown, CivilDate day) async {
    final db = await database;
    return db.transaction((txn) async {
      final move = await _writeDayMove(txn, shown, day);
      return move == null || move.changes.isEmpty ? null : move;
    });
  }

  Future<TaskDayMove?> _writeDayMove(
    Transaction txn,
    Task shown,
    CivilDate? day,
  ) async {
    final id = shown.id;
    if (id == null) return null;
    final row = await _tickRow(txn, id);
    if (row == null) return null;
    final current = Task.fromMap(row);
    // A repeat may have advanced while this card or its picker was open.
    if (current.occurrence != shown.occurrence) return null;
    final move = TaskDayMove(
      row['uuid'] as String,
      current,
      taskOnDay(current, day),
    );
    final fields = move.changes;
    if (fields.isNotEmpty) {
      await txn.update(_tasks, fields, where: 'id = ?', whereArgs: [id]);
    }
    return move;
  }

  Future<bool> undoDayMove(TaskDayMove move) async {
    final id = move.after.id;
    if (id == null) return false;
    final db = await database;
    return db.transaction((txn) async {
      final row = await _tickRow(txn, id);
      if (row == null || row['uuid'] != move.uuid) return false;
      final fields = move.undoFields(Task.fromMap(row));
      if (fields.isEmpty) return false;
      await txn.update(_tasks, fields, where: 'id = ?', whereArgs: [id]);
      return true;
    });
  }

  /// Moving groups changes the group and inherited colour together.
  Future<void> moveTasksToGroup(List<Task> tasks, int group) async {
    final db = await database;
    final batch = db.batch();
    for (final task in tasks) {
      final id = task.id;
      if (id == null) continue;
      batch.update(
        _tasks,
        {'list_id': group, 'style_id': null},
        where: 'id = ? AND created_at = ? AND list_id != ?',
        whereArgs: [id, task.createdAt, group],
      );
    }
    await batch.commit(noResult: true);
  }

  /// Deletes every one of [ids], with their subtasks, as [delete] does.
  Future<void> deleteAll(List<int> ids) async {
    if (ids.isEmpty) return;
    final db = await database;
    await db.rawDelete(
      'WITH RECURSIVE gone(id) AS ('
      'SELECT id FROM $_tasks '
      'WHERE id IN (${List.filled(ids.length, '?').join(',')}) '
      'UNION SELECT t.id FROM $_tasks t JOIN gone g ON t.parent_id = g.id) '
      'DELETE FROM $_tasks WHERE id IN (SELECT id FROM gone)',
      ids,
    );
  }

  /// Every task that has a subtask or is one: few, and what a subtask's
  /// card, its form and an agent it is sent to need of the rest.
  Future<List<Task>> getFamilies() async {
    final db = await database;
    // Find both sets of IDs through the parent index before fetching the
    // participating rows. Testing both conditions on every task scans the
    // whole table, even when only a few tasks belong to a family.
    final rows = await db.rawQuery('''
      SELECT t.* FROM (
        SELECT DISTINCT id FROM (
          SELECT id FROM $_tasks WHERE parent_id IS NOT NULL
          UNION ALL
          SELECT parent_id FROM $_tasks WHERE parent_id IS NOT NULL
        )
      ) AS family JOIN $_tasks AS t ON t.id = family.id
      ORDER BY t.created_at ASC, t.id ASC
    ''');
    return rows.map(Task.fromMap).toList();
  }

  // ---- Ticks ---------------------------------------------------------------

  /// A completion applies only to the occurrence shown to the caller.
  /// Its check, task update and Done entry all share the same transaction.
  Future<Task?> complete(Task task, int now) async {
    final id = task.id;
    if (id == null) return null;
    return setDone(id, task.occurrence, done: true, now: now);
  }

  Future<Task?> setDone(
    int id,
    String? occurrence, {
    required bool done,
    required int now,
    Stage reopenTo = Stage.notStarted,
  }) async {
    final db = await database;
    return db.transaction((txn) async {
      final row = await _tickRow(txn, id);
      if (row == null) return null;
      final current = Task.fromMap(row);
      final uuid = row['uuid'] as String;
      // Notifications from before the occurrence payload can still finish
      // an untouched one-off. They cannot identify a repeating occurrence.
      if (occurrence == null) {
        if (current.repeat.unit != RepeatUnit.none ||
            current.tickMark != null) {
          return null;
        }
      } else if (current.occurrence != occurrence) {
        // The widget can take its optimistic one-off tick straight back,
        // before it has drawn the committed row with its new occurrence.
        if (done ||
            !current.done ||
            current.tickMark != Task.tickId(uuid, occurrence) ||
            await _completionUuid(txn, current) != current.tickMark) {
          return null;
        }
      }
      if (current.done == done) return null;
      return done
          ? _complete(txn, current, uuid, now)
          : _reopen(txn, current, uuid, now, reopenTo);
    });
  }

  /// Commit a board move against the lane and occurrence the drag saw.
  Future<void> moveTaskToStage(Task shown, Stage stage, int now) async {
    final id = shown.id;
    if (id == null) return;
    final db = await database;
    await db.transaction((txn) async {
      final row = await _tickRow(txn, id);
      if (row == null) return;
      final current = Task.fromMap(row);
      final moved = boardTaskMove(shown, current, stage, now);
      if (moved == null) return;
      final uuid = row['uuid'] as String;
      if (stage == Stage.done) {
        await _complete(txn, current, uuid, now);
      } else if (current.done) {
        await _reopen(txn, current, uuid, now, stage);
      } else {
        await txn.update(
          _tasks,
          moved.toMap(),
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    });
  }

  /// Completes the selected occurrences together; a stale selection is
  /// skipped individually, without moving the next recurrence or its log.
  Future<void> completeAll(List<Task> tasks, int now) =>
      _setAllDone(tasks, true, now);

  Future<void> reopenAll(List<Task> tasks, int now) =>
      _setAllDone(tasks, false, now);

  Future<void> _setAllDone(List<Task> tasks, bool done, int now) async {
    if (tasks.isEmpty) return;
    final db = await database;
    await db.transaction((txn) async {
      for (final task in tasks) {
        final id = task.id;
        if (id == null) continue;
        final row = await _tickRow(txn, id);
        if (row == null) continue;
        final current = Task.fromMap(row);
        if (current.done == done || current.occurrence != task.occurrence) {
          continue;
        }
        final uuid = row['uuid'] as String;
        if (done) {
          await _complete(txn, current, uuid, now);
        } else {
          await _reopen(txn, current, uuid, now, Stage.notStarted);
        }
      }
    });
  }

  static Future<Map<String, Object?>?> _tickRow(
    Transaction txn,
    int id,
  ) async =>
      (await txn.query(_tasks, where: 'id = ?', whereArgs: [id])).firstOrNull;

  Future<Task> _complete(
    Transaction txn,
    Task task,
    String uuid,
    int now,
  ) async {
    final (task: written, :tickId, :entry) = completeOccurrence(
      task,
      taskUuid: uuid,
      now: now,
    );
    await txn.update(
      _tasks,
      written.toMap(),
      where: 'id = ?',
      whereArgs: [task.id],
    );
    final log = entry.toMap()..remove('id');
    await txn.insert(_completions, {...log, 'uuid': tickId});
    await _queueTick(txn, uuid, tickId);
    return written;
  }

  Future<Task> _reopen(
    Transaction txn,
    Task current,
    String uuid,
    int now,
    Stage stage,
  ) async {
    final written = current
        .toStage(stage, now)
        .copyWith(tickMark: Task.reopenMark(uuid, current.occurrence));
    await _writeUndo(txn, uuid, current, written);
    return written;
  }

  /// Undo the exact tick made from [original]. Restore its scheduling and
  /// completion fields without writing stale title, notes or other edits.
  Future<bool> undoCompletion(Task original) async {
    final id = original.id;
    if (id == null) return false;
    final db = await database;
    return db.transaction((txn) async {
      final row = await _tickRow(txn, id);
      if (row == null) return false;
      final current = Task.fromMap(row);
      final at = current.completedAt;
      final uuid = row['uuid'] as String;
      if (at == null ||
          current.tickMark != Task.tickId(uuid, original.occurrence) ||
          await _completionUuid(txn, current) != current.tickMark) {
        return false;
      }
      final after = original.completed(at).toMap();
      final fields = current.toMap();
      if (fields['due_day'] != after['due_day'] ||
          fields['due_at'] != after['due_at'] ||
          fields['repeat_rule'] != after['repeat_rule'] ||
          fields['has_time'] != after['has_time'] ||
          fields['done'] != after['done']) {
        return false;
      }
      final before = original.toMap();
      for (final key in [
        'due_at',
        'due_day',
        'repeat_rule',
        'done',
        'completed_at',
        'started_at',
        'snoozed_until',
        'agent_state',
        'subtasks',
      ]) {
        if (fields[key] == after[key]) fields[key] = before[key];
      }
      fields['tick_mark'] = Task.reopenMark(uuid, current.occurrence);
      await _writeUndo(txn, uuid, current, Task.fromMap(fields));
      return true;
    });
  }

  Future<void> _writeUndo(
    Transaction txn,
    String taskUuid,
    Task current,
    Task written,
  ) async {
    final fields = written.toMap();
    await txn.update(_tasks, fields, where: 'id = ?', whereArgs: [current.id]);
    final tick = await _completionUuid(txn, current);
    if (tick != null) {
      await txn.delete(_completions, where: 'uuid = ?', whereArgs: [tick]);
      final before = current.toMap();
      await _queueTick(
        txn,
        taskUuid,
        tick,
        undoFields: {
          for (final MapEntry(:key, :value) in fields.entries)
            if (before[key] != value) key: value,
        },
      );
    }
  }

  /// A legacy completion can retain the previous tick's mark.
  static Future<String?> _completionUuid(Transaction txn, Task task) async {
    final rows = await txn.rawQuery(
      'SELECT uuid FROM $_completions WHERE task_id = ? AND done_at = ? '
      'ORDER BY (uuid = ?) DESC, id DESC LIMIT 1',
      [task.id, task.completedAt, task.tickMark],
    );
    return rows.firstOrNull?['uuid'] as String?;
  }

  /// The row or its tombstone stays local until a task request carries it.
  static Future<void> _queueTick(
    Transaction txn,
    String task,
    String tick, {
    Map<String, Object?>? undoFields,
  }) => txn.insert(taskTickOutbox, {
    'log_uuid': tick,
    'task_uuid': task,
    'undo_fields': undoFields == null ? null : jsonEncode(undoFields),
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  /// Record tasks already sent to agents. Move only the observed occurrence
  /// to its new stage, bundling any removed Done entry with the task.
  Future<void> assignAgents(
    Map<Task, String> sent,
    Set<Task> later,
    int now,
  ) async {
    if (sent.isEmpty) return;
    final db = await database;
    await db.transaction((txn) async {
      for (final MapEntry(key: shown, value: label) in sent.entries) {
        final id = shown.id;
        if (id == null) continue;
        final row = await _tickRow(txn, id);
        if (row == null) continue;
        final current = Task.fromMap(row);
        final sameOccurrence = current.occurrence == shown.occurrence;
        final waits = later.contains(shown);
        if (sameOccurrence && current.done) {
          await _reopen(
            txn,
            current,
            row['uuid'] as String,
            now,
            waits ? Stage.notStarted : Stage.inProgress,
          );
        }
        await txn.update(
          _tasks,
          {
            'agent': label,
            'agent_state': AgentState.waiting,
            if (sameOccurrence &&
                !current.done &&
                !waits &&
                current.startedAt == null)
              'started_at': now,
          },
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    });
  }

  /// The ticks made since [sinceMs], latest first.
  Future<List<Completion>> getCompletions(int sinceMs) async {
    final db = await database;
    final rows = await db.query(
      _completions,
      where: 'done_at >= ?',
      whereArgs: [sinceMs],
      orderBy: 'done_at DESC, id DESC',
    );
    return rows.map(Completion.fromMap).toList();
  }

  /// Removes every completed task. A subtask still open under one stays,
  /// standing alone — as when its parent is deleted on another device —
  /// rather than pointing at a task that is gone, or going with it: it is
  /// work still to do.
  Future<int> clearCompleted() async {
    final db = await database;
    return db.transaction((txn) async {
      await txn.rawUpdate(
        'UPDATE $_tasks SET parent_id = NULL WHERE done = 0 AND parent_id IN '
        '(SELECT id FROM $_tasks WHERE done = 1)',
      );
      return txn.delete(_tasks, where: 'done = 1');
    });
  }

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

  static int get schema => _dbVersion;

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
      await _claimDefault(txn);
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

  /// Open first, then by priority, highest first, then by due date (undated
  /// last), then newest first. A hand-placed task goes where it was put;
  /// one that has never been dragged falls through to the ordinary rules,
  /// after the placed ones.
  ///
  /// The placement is read before the date, not after it. A run the user has
  /// arranged by hand — the overdue backlog, the undated tail — is made of
  /// tasks from different days, and sorting by date first would quietly undo
  /// the arranging. A day's own tasks share a date anyway, so nothing changes
  /// for them.
  ///
  /// Done tasks are in the order they were ticked, the latest last — see
  /// `TaskProvider._compare`. For open tasks the `CASE` is null throughout
  /// and changes nothing.
  // Only sorting needs an instant for an all-day task. The range queries
  // compare the stored date directly and can use each due column's index.
  static const _dueOrder =
      "COALESCE(due_at, CAST(strftime('%s', due_day, 'utc') AS INTEGER) * 1000)";

  static const _order =
      'done ASC, CASE WHEN done = 1 THEN completed_at END ASC, '
      '(sort_order IS NULL) ASC, sort_order ASC, priority DESC, '
      '(due_at IS NULL AND due_day IS NULL) ASC, $_dueOrder ASC, created_at DESC';

  /// Writes the order a day was dragged into: the position of each id in
  /// [ids] becomes its `sort_order`. Every task of the day is written, not
  /// only the one that moved, so the day is left with a complete order rather
  /// than one task holding a number and the rest guessing.
  Future<void> setOrder(List<int> ids) async {
    final db = await database;
    final batch = db.batch();
    for (var i = 0; i < ids.length; i++) {
      batch.update(
        _tasks,
        {'sort_order': i},
        where: 'id = ?',
        whereArgs: [ids[i]],
      );
    }
    await batch.commit(noResult: true);
  }
}

/// Case-folded fields for a search that keeps the same task snapshot while
/// the user types. Keeping fields separate preserves the one-shot match.
class TaskSearch {
  TaskSearch(List<Task> tasks)
    : _rows = [
        for (final task in tasks)
          (
            task,
            AppDatabase._searchFields(
              task,
            ).map((text) => text.toLowerCase()).toList(),
          ),
      ];

  final List<(Task, List<String>)> _rows;

  List<Task> matching(String query) {
    final needle = query.toLowerCase();
    return [
      for (final (task, fields) in _rows)
        if (fields.any((text) => text.contains(needle))) task,
    ];
  }
}
