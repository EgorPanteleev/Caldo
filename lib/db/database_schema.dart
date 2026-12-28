import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../utils/days.dart';
import 'sync_columns.dart';

/// The on-disk schema shared by fresh installs and upgrades. Sqflite runs
/// both callbacks in its database-opening transaction.
abstract final class DatabaseSchema {
  static const version = 26;
  static const lists = 'lists';
  static const tasks = 'tasks';
  static const completions = 'completions';
  static const vaultKeys = 'vault_keys';
  static const secrets = 'secrets';
  static const specialDays = 'special_days';
  static const syncState = 'sync_state';
  static const tombstones = 'tombstones';
  static const taskDispatches = 'task_agent_outbox';
  static const taskTickOutbox = 'task_tick_outbox';

  /// Every device gives its oldest group this identity.
  static const defaultListUuid = '00000000-0000-4000-8000-000000000001';

  static Future<void> create(Database db, int version) async {
    await db.execute('''
      CREATE TABLE $lists (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        style_id TEXT NOT NULL DEFAULT 'violet',
        created_at INTEGER NOT NULL,
        sort_order INTEGER
      )
    ''');
    await db.execute('''
      CREATE TABLE $tasks (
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
    await db.execute('CREATE INDEX idx_tasks_due ON $tasks (due_at)');
    await db.execute('CREATE INDEX idx_tasks_list ON $tasks (list_id)');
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
    await _addSyncWindows(db);
    await _addAgentDrafts(db);
    await _addChatOutbox(db);
    await db.insert(lists, {
      'name': 'Personal',
      'style_id': 'violet',
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'uuid': defaultListUuid,
    });
  }

  static Future<void> upgrade(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    if (oldVersion < 2) {
      // v1 -> a task can override the colour it takes from its list.
      await db.execute('ALTER TABLE $tasks ADD COLUMN style_id TEXT');
    }
    if (oldVersion < 3) {
      // v2 -> a day can be put in an order of the user's own. Null until
      // one is, so every day that has never been dragged keeps the
      // ordering it has always had.
      await db.execute('ALTER TABLE $tasks ADD COLUMN sort_order INTEGER');
    }
    if (oldVersion < 4) {
      // v3 -> a task can carry a checklist, as JSON beside it.
      await db.execute(
        "ALTER TABLE $tasks ADD COLUMN subtasks TEXT NOT NULL DEFAULT '[]'",
      );
    }
    if (oldVersion < 5) {
      // v4 -> a task can be announced ahead of its time, and a reminder
      // put off from its notification. Null for both follows Settings.
      await db.execute('ALTER TABLE $tasks ADD COLUMN remind_before INTEGER');
      await db.execute('ALTER TABLE $tasks ADD COLUMN snoozed_until INTEGER');
    }
    if (oldVersion < 6) {
      // v5 -> a log of ticks, for the Done screen. Started from the
      // last tick each task remembers: a repeating task's earlier rounds
      // were never written down, but its latest one was.
      await _createCompletions(db);
      await db.execute('''
        INSERT INTO $completions
          (task_id, title, list_id, style_id, done_at)
        SELECT id, title, list_id, style_id, completed_at
        FROM $tasks WHERE completed_at IS NOT NULL
      ''');
    }
    if (oldVersion < 7) {
      // v6 -> a task can be put in progress on the board. Null for every
      // task there already is: none of them has been.
      await db.execute('ALTER TABLE $tasks ADD COLUMN started_at INTEGER');
    }
    if (oldVersion < 8) {
      // v7 -> a timed task can have a length, and so an end. Null for
      // every task there already is: each only ever had a start.
      await db.execute('ALTER TABLE $tasks ADD COLUMN duration INTEGER');
    }
    if (oldVersion < 9) {
      // v8 -> the groups can be put in an order of the user's own. Null
      // until they are, so they stay in the order they were made.
      await db.execute('ALTER TABLE $lists ADD COLUMN sort_order INTEGER');
    }
    if (oldVersion < 10) {
      // v9 -> a task can carry files and photos, as JSON beside it.
      await db.execute(
        "ALTER TABLE $tasks ADD COLUMN attachments TEXT NOT NULL DEFAULT '[]'",
      );
    }
    if (oldVersion < 11) {
      // v10 -> every row is ready to be synced: a uuid, a stamp, and a
      // note of what has changed since. Everything there is counts as
      // changed, since no server has seen any of it.
      await _addSync(db);
      await claimDefaultList(db);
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
      await db.execute('ALTER TABLE $tasks ADD COLUMN claude TEXT');
    }
    if (oldVersion < 15) {
      // v14 -> what a task was sent to from Schedule or the calendar.
      await db.execute('ALTER TABLE $tasks ADD COLUMN agent TEXT');
    }
    if (oldVersion < 16) {
      // v15 -> where the agent a task was sent to stands with it.
      await db.execute('ALTER TABLE $tasks ADD COLUMN agent_state TEXT');
    }
    if (oldVersion < 17) {
      // v16 -> a task can sit under another, as its subtask. Null for
      // every task there already is: each stood alone.
      await db.execute('ALTER TABLE $tasks ADD COLUMN parent_id INTEGER');
      await _addParents(db);
    }
    if (oldVersion < 18) {
      await _addSyncRecovery(db);
    }
    if (oldVersion < 20) {
      await _addTaskRevisions(db);
      // Replay confirmed accounts to recover earlier skips and learn
      // task baselines. Legacy cursors still wait for owner confirmation.
      await db.update(syncState, {'cursor': 0}, where: "account LIKE '[%'");
    }
    if (oldVersion < 21) {
      await db.execute('ALTER TABLE $tasks ADD COLUMN tick_mark TEXT');
      await _addTaskTickOutbox(db);
      await _saveUnbasedTasks(db);
    }
    if (oldVersion < 22) {
      await _addCivilDates(db);
      await _freezeLegacyDates(db);
    }
    if (oldVersion < 23) await _addTaskDispatches(db);
    if (oldVersion < 24) await _addSyncWindows(db);
    if (oldVersion < 25) await _addAgentDrafts(db);
    if (oldVersion < 26) await _addChatOutbox(db);
  }

  // Preserve the v26 tables for existing drafts and queued attachment references.
  static Future<void> _addChatOutbox(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE chat_outbox (
        owner TEXT NOT NULL, chat TEXT NOT NULL, key TEXT NOT NULL,
        at INTEGER NOT NULL, message TEXT NOT NULL, files TEXT NOT NULL,
        PRIMARY KEY (owner, chat, key)
      )
    ''');
    await db.execute('''
      CREATE TABLE chat_workers (owner TEXT PRIMARY KEY, workers TEXT NOT NULL)
    ''');
  }

  // Neither task sync nor a worker consumes drafts or their launch choices.
  static Future<void> _addAgentDrafts(DatabaseExecutor db) => db.execute('''
    CREATE TABLE agent_task_drafts (
      owner TEXT NOT NULL,
      id TEXT NOT NULL,
      message TEXT NOT NULL,
      choices TEXT,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (owner, id)
    )
  ''');

  /// Checkpoint downloads separately from the cursor that acknowledges a
  /// fully applied window. None of this bookkeeping is portable.
  static Future<void> _addSyncWindows(DatabaseExecutor db) async {
    await db.execute('ALTER TABLE sync_state ADD COLUMN pull_cursor INTEGER');
    await db.execute('ALTER TABLE sync_state ADD COLUMN pull_head INTEGER');
    await db.execute(
      'ALTER TABLE sync_state ADD COLUMN pull_newer INTEGER NOT NULL DEFAULT 0',
    );
    await db.execute(
      'ALTER TABLE sync_state ADD COLUMN pull_ready INTEGER NOT NULL DEFAULT 0',
    );
    await db.execute(
      'ALTER TABLE sync_state ADD COLUMN replay INTEGER NOT NULL DEFAULT 0',
    );
    await db.execute(
      'ALTER TABLE sync_rejected ADD COLUMN attempted_replay INTEGER NOT NULL DEFAULT 0',
    );
    await db.execute('''
      CREATE TABLE sync_pull_rows (
        account TEXT NOT NULL,
        table_name TEXT NOT NULL,
        uuid TEXT NOT NULL,
        payload TEXT NOT NULL,
        PRIMARY KEY (account, table_name, uuid)
      )
    ''');
    await _addDeferredLinks(db);
    for (final table in [
      lists,
      tasks,
      completions,
      vaultKeys,
      secrets,
      specialDays,
    ]) {
      await db.execute(
        'CREATE INDEX idx_${table}_dirty ON $table (uuid) WHERE dirty = 1',
      );
    }
    for (final attempt in ['attempted_schema', 'attempted_replay']) {
      await db.execute(
        'CREATE INDEX idx_rejected_$attempt ON sync_rejected (account, table_name, $attempt, uuid)',
      );
    }
    await db.execute(
      'CREATE INDEX idx_pending_parent ON sync_task_parents (account, parent_uuid)',
    );
    await db.execute(
      'CREATE INDEX idx_tick_owner ON $taskTickOutbox (task_uuid, log_uuid)',
    );
  }

  static Future<void> _addDeferredLinks(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE sync_row_links (
        account TEXT NOT NULL,
        source_table TEXT NOT NULL,
        source_uuid TEXT NOT NULL,
        source_column TEXT NOT NULL,
        target_table TEXT NOT NULL,
        target_uuid TEXT NOT NULL,
        PRIMARY KEY (account, source_table, source_uuid, source_column)
      )
    ''');
    await db.execute('''
      CREATE INDEX idx_sync_row_link_target
      ON sync_row_links (account, target_table, target_uuid)
    ''');
    await db.execute('''
      CREATE TABLE sync_link_tombstones (
        account TEXT NOT NULL,
        table_name TEXT NOT NULL,
        uuid TEXT NOT NULL,
        PRIMARY KEY (account, table_name, uuid)
      )
    ''');
    for (final MapEntry(key: table, value: columns)
        in SyncColumns.deferred.entries) {
      for (final column in columns) {
        await db.execute('''
          CREATE TRIGGER sync_link_${table}_$column AFTER UPDATE OF $column ON $table
            WHEN NEW.$column IS NOT OLD.$column
          BEGIN
            DELETE FROM sync_row_links WHERE source_table = '$table'
              AND source_column = '$column' AND source_uuid = OLD.uuid
              AND account = (SELECT account FROM sync_state);
          END
        ''');
      }
      await db.execute('''
        CREATE TRIGGER sync_link_${table}_deleted AFTER DELETE ON $table
        BEGIN
          DELETE FROM sync_row_links WHERE source_table = '$table'
            AND source_uuid = OLD.uuid AND account = (SELECT account FROM sync_state);
        END
      ''');
    }
  }

  static Future<void> _addTaskDispatches(DatabaseExecutor db) => db.execute('''
    CREATE TABLE IF NOT EXISTS $taskDispatches (
      id TEXT PRIMARY KEY, owner TEXT NOT NULL, task_uuid TEXT NOT NULL,
      chat TEXT NOT NULL, label TEXT NOT NULL, completed_at INTEGER,
      tick_mark TEXT, reopen_mark TEXT, cancelled INTEGER NOT NULL DEFAULT 0,
      failure TEXT
    )
  ''');

  static Future<void> _addCivilDates(DatabaseExecutor db) async {
    await db.execute('''
      ALTER TABLE $tasks ADD COLUMN due_day TEXT
      CHECK (
        due_day IS NULL OR
        (has_time = 0 AND due_at IS NULL AND date(due_day, '+0 days') IS due_day)
      )
    ''');
    await db.execute('CREATE INDEX idx_tasks_due_day ON $tasks (due_day)');
  }

  /// A clean task's revision can still know its exact date from the wire.
  /// For other legacy tasks use the day visible now, without stamping an
  /// edit or changing the server's task baseline.
  static Future<void> _freezeLegacyDates(DatabaseExecutor db) async {
    const day = "date(due_at / 1000.0, 'unixepoch', 'localtime')";
    await db.update(syncState, {'applying': 1});
    final known = await db.rawQuery('''
      SELECT t.id, r.snapshot FROM $tasks t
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
            tasks,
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
      FROM $taskTickOutbox o JOIN $tasks t ON t.uuid = o.task_uuid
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
      UPDATE $tasks SET due_day = $day, due_at = NULL
      WHERE has_time = 0 AND $day IS NOT NULL
    ''');
    await db.update(syncState, {'applying': 0});
  }

  /// Keep the last local shape before edits on the new client. Clean rows
  /// are the observed baseline. Pending legacy writes still have their
  /// original timestamp for applying the older client's ordering rule.
  static Future<void> _saveUnbasedTasks(DatabaseExecutor db) async {
    final rows = await SyncColumns.rows(
      db,
      tasks,
      '(SELECT account FROM $syncState) IS NOT NULL AND '
      'NOT EXISTS (SELECT 1 FROM task_revisions WHERE uuid = r.uuid)',
    );
    final batch = db.batch();
    for (final row in rows) {
      final baseline = SyncColumns.data(tasks, row);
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
      db.execute('CREATE INDEX idx_tasks_parent ON $tasks (parent_id)');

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
      CREATE TABLE $syncState (
        id INTEGER PRIMARY KEY CHECK (id = 0),
        applying INTEGER NOT NULL DEFAULT 0,
        cursor INTEGER NOT NULL DEFAULT 0,
        account TEXT
      )
    ''');
    await db.insert(syncState, {'id': 0});
    await db.execute('''
      CREATE TABLE $tombstones (
        table_name TEXT NOT NULL,
        uuid TEXT NOT NULL,
        deleted_at INTEGER NOT NULL,
        PRIMARY KEY (table_name, uuid)
      )
    ''');
    for (final table in const [lists, tasks, completions]) {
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
    const quiet = '(SELECT applying FROM $syncState) = 0';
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
        DELETE FROM $tombstones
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
        INSERT OR REPLACE INTO $tombstones (table_name, uuid, deleted_at)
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
      CREATE TABLE $vaultKeys (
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
      CREATE TABLE $secrets (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        key_id TEXT NOT NULL,
        sealed TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        $_syncColumns
      )
    ''');
    await _stamp(db, vaultKeys);
    await _stamp(db, secrets);
  }

  /// Birthdays, anniversaries and other days that come back every year
  /// (schema v13): a month and a day, the year it began when known.
  static Future<void> _addSpecialDays(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE $specialDays (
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
    await _stamp(db, specialDays);
  }

  /// Gives the oldest group — the default, which cannot be deleted — the
  /// uuid every device's default has, unless one already has it.
  static Future<void> claimDefaultList(DatabaseExecutor db) async {
    final held = await db.query(
      lists,
      where: 'uuid = ?',
      whereArgs: [defaultListUuid],
    );
    if (held.isNotEmpty) return;
    await db.rawUpdate(
      'UPDATE $lists SET uuid = ? WHERE id = '
      '(SELECT id FROM $lists ORDER BY created_at ASC, id ASC LIMIT 1)',
      [defaultListUuid],
    );
    await db.delete(
      tombstones,
      where: 'table_name = ? AND uuid = ?',
      whereArgs: [lists, defaultListUuid],
    );
  }

  static Future<void> _createCompletions(Database db) async {
    await db.execute('''
      CREATE TABLE $completions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        task_id INTEGER,
        title TEXT NOT NULL,
        list_id INTEGER NOT NULL DEFAULT 1,
        style_id TEXT,
        done_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_completions_at ON $completions (done_at)',
    );
  }
}
