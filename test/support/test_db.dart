import 'dart:io';

import 'package:caldo/db/database.dart';
import 'package:caldo/db/sync_store.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/models/task_list.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Points sqflite at the host's sqlite and at a directory of this suite's
/// own, so test files running in parallel never share a database file.
Future<void> initTestDatabase({bool singleIsolate = false}) async {
  sqfliteFfiInit();
  databaseFactory = singleIsolate
      ? databaseFactoryFfiNoIsolate
      : databaseFactoryFfi;
  final directory = await Directory.systemTemp.createTemp('caldo_test');
  addTearDown(() async {
    await AppDatabase.instance.close();
    await for (final entry in directory.list(followLinks: false)) {
      await entry.delete();
    }
    await directory.delete();
  });
  await databaseFactory.setDatabasesPath(directory.path);
}

/// Deletes the on-disk test database so each test starts from the schema the
/// app creates on first run.
Future<void> resetTestDatabase() async {
  await AppDatabase.instance.close();
  final dir = await databaseFactory.getDatabasesPath();
  await databaseFactory.deleteDatabase('$dir/caldo.db');
}

/// Removes local drafts and the bounded-round journal from an older fixture.
Future<void> dropSyncWindows(Database db) async {
  await db.execute('DROP TABLE chat_outbox');
  await db.execute('DROP TABLE chat_workers');
  await db.execute('DROP TABLE agent_task_drafts');
  await db.execute('DROP TABLE sync_pull_rows');
  for (final (table, column) in [
    ('tasks', 'list_id'),
    ('tasks', 'deleted'),
    ('completions', 'list_id'),
    ('completions', 'task_id'),
    ('completions', 'deleted'),
  ]) {
    await db.execute('DROP TRIGGER sync_link_${table}_$column');
  }
  await db.execute('DROP TABLE sync_row_links');
  await db.execute('DROP TABLE sync_link_tombstones');
  await db.execute('DROP INDEX idx_pending_parent');
  await db.execute('DROP INDEX idx_tick_owner');
  for (final table in [
    'lists',
    'tasks',
    'completions',
    'vault_keys',
    'secrets',
    'special_days',
  ]) {
    await db.execute('DROP INDEX idx_${table}_dirty');
  }
  for (final attempt in ['attempted_schema', 'attempted_replay']) {
    await db.execute('DROP INDEX idx_rejected_$attempt');
  }
  await db.execute('ALTER TABLE sync_rejected DROP COLUMN attempted_replay');
  for (final column in [
    'pull_cursor',
    'pull_head',
    'pull_newer',
    'pull_ready',
    'replay',
  ]) {
    await db.execute('ALTER TABLE sync_state DROP COLUMN $column');
  }
}

/// Removes the columns added for civil dates from an old-schema fixture.
Future<void> dropCivilDateColumn(Database db) async {
  await db.execute('DROP INDEX idx_tasks_due_day');
  await db.execute('ALTER TABLE tasks DROP COLUMN due_day');
}

/// A provider holding a "Work" list opened with three tasks: a timed one due
/// today, an overdue weekly one, and an undated one.
Future<TaskProvider> seedProvider() async {
  final now = DateTime.now();
  final today = dayOf(now);
  final provider = TaskProvider();
  await provider.loadLists();
  final work = await provider.addList(
    TaskList(
      name: 'Work',
      styleId: 'blue',
      createdAt: now.millisecondsSinceEpoch,
    ),
  );
  await provider.add(
    Task(
      listId: work.id!,
      title: 'Ship',
      notes: 'tag it first',
      dueAt: today.add(const Duration(hours: 15)).millisecondsSinceEpoch,
      hasTime: true,
      priority: Priority.high,
      createdAt: now.millisecondsSinceEpoch,
    ),
  );
  await provider.add(
    Task(
      listId: work.id!,
      title: 'Water',
      dueAt: today.subtract(const Duration(days: 2)).millisecondsSinceEpoch,
      repeat: Repeat.weekly,
      createdAt: now.millisecondsSinceEpoch,
    ),
  );
  await provider.add(
    Task(
      listId: work.id!,
      title: 'Someday idea',
      createdAt: now.millisecondsSinceEpoch,
    ),
  );
  await provider.loadTasks();
  await provider.loadMonth(today);
  return provider;
}

/// The stored task called [title], read straight from the database.
Future<Task> taskNamed(String title) async =>
    (await AppDatabase.instance.getTasks()).firstWhere((t) => t.title == title);

/// Every stored task.
Future<List<Task>> allTasks() => AppDatabase.instance.getTasks();

/// Exercises the normal pull writer with an explicit small server window.
extension SyncFixture on SyncStore {
  Future<({bool changed, int rejected})> applyFixture(
    List<SyncRow> rows,
    int cursor, {
    required String account,
  }) async {
    final (_, since) = await state();
    await beginPullWindow(account, since, cursor);
    await savePullPage(account, since, rows, last: true, newer: false);
    final result = await applyPullWindow(account, rows.length + 10);
    return (changed: result.changed, rejected: result.rejected!);
  }
}
