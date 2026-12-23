import 'dart:io';

import 'package:caldo/db/database.dart';
import 'package:caldo/db/sync_store.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/services/sync.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_server.dart';
import 'support/test_db.dart';

void main() {
  setUpAll(initTestDatabase);

  test(
    'waiting for rows spans bounded passes and ends on session drain',
    () async {
      final db = AppDatabase.named('wait_for_rows.db');
      addTearDown(db.close);
      final server = _CountingServer(pinHead: true);
      await server.seed([_task(1), _task(2)]);
      final sync = Sync(
        SyncStore(db),
        server: server,
        continueWindows: true,
        pagesPerRun: 1,
        pushSize: 1,
      );
      addTearDown(sync.drain);

      var finished = false;
      final waiting = sync.waitForRows().then((_) => finished = true);
      await sync.run();
      expect(sync.hasMore, isTrue);
      expect(finished, isFalse);
      await _finish(sync);
      await waiting;
      expect((await db.getTasks()).length, 2);

      await server.seed([_task(3), _task(4)]);
      finished = false;
      final abandoned = sync.waitForRows().then((_) => finished = true);
      await sync.run();
      expect(sync.hasMore, isTrue);
      expect(finished, isFalse);
      await sync.drain();
      await abandoned;
      expect(finished, isTrue);
    },
  );

  test(
    'outgoing snapshots stop at 800 rows and old-server retry skips sent rows',
    () async {
      final db = AppDatabase.named('send_windows.db');
      addTearDown(db.close);
      final raw = await db.database;
      final seed = raw.batch();
      for (var i = 0; i < 805; i++) {
        seed.insert('tasks', {'title': 'Task $i', 'created_at': i});
      }
      await seed.commit(noResult: true);

      final server = _CountingServer();
      final store = SyncStore(db);
      final sync = Sync(store, server: server);
      server.failPush = 2;
      await sync.run();
      expect(sync.error.value, isA<SocketException>());
      final sentBeforeFailure = server.pushes.first;
      expect(sentBeforeFailure, hasLength(200));

      server.pushes.clear();
      server.failPush = null;
      await db.close();
      await sync.run();
      expect(sync.error.value, isNull);
      expect(sync.hasMore, isTrue);
      expect(server.pushes.map((rows) => rows.length), [200, 200, 200, 6]);
      final sentAfterFailure = server.pushes.expand((rows) => rows).toSet();
      expect(sentAfterFailure.intersection(sentBeforeFailure.toSet()), isEmpty);
      expect(await store.hasOutgoing(), isFalse);
      await _finish(sync);

      // Another device enters the protocol with a backlog above the full
      // per-run send budget. Reads stop even though there is still work.
      final own = (await db.getTasks()).first;
      await db.update(own.copyWith(title: 'Old server edit'));
      final more = (await db.database).batch();
      for (var i = 0; i < 805; i++) {
        more.insert('tasks', {'title': 'More $i', 'created_at': i});
      }
      await more.commit(noResult: true);
      server.pushes.clear();
      await sync.run();
      expect(server.pushes.map((rows) => rows.length), [200, 200, 200, 200]);
      expect(await store.hasOutgoing(), isTrue);
      expect(sync.hasMore, isTrue);
      await _finish(sync);
      expect(server.pushes.last, hasLength(6));
      expect(server.refusedPatchSizes, isNotEmpty);
      expect(await store.hasOutgoing(), isFalse);
      expect(
        (await server.pull(
          0,
          4000,
        )).any((r) => r.data?['title'] == 'Old server edit'),
        isTrue,
      );
    },
  );

  test(
    '2000-row download resumes after network and SQLite interruption',
    () async {
      final db = AppDatabase.named('read_windows.db');
      addTearDown(db.close);
      await (await db.database).transaction((txn) async {
        await txn.update('sync_state', {'applying': 1});
        await txn.update('lists', {'dirty': 0});
        await txn.update('sync_state', {'applying': 0});
      });
      final server = _CountingServer(pinHead: true);
      await server.seed([for (var i = 1; i <= 2001; i++) _task(i)]);
      final store = SyncStore(db);
      final sync = Sync(store, server: server);
      Future<int> applied() async => (await store.state()).$2;
      Future<int> staged() async =>
          (await (await db.database).rawQuery(
                'SELECT COUNT(*) FROM sync_pull_rows',
              )).single.values.single
              as int;

      await sync.run();
      expect(server.headReads, 1);
      expect(server.pulls, [(0, 500), (500, 500), (1000, 500), (1500, 500)]);
      expect(await staged(), 2000);
      expect(await applied(), 0);
      expect(await db.getTasks(), isEmpty);
      expect(sync.hasMore, isTrue);
      await db.close();

      // A row at the saved head moves past it while this device is offline.
      // The pinned download still completes at 2001 before catching up.
      await server.seed([_task(2001, title: 'After head', stamp: 10)]);
      server.failNextPull = true;
      final restarted = Sync(SyncStore(db), server: server);
      await restarted.run();
      expect(restarted.error.value, isA<SocketException>());
      expect(server.pulls.last, (2000, 500));
      expect(await staged(), 2000);
      expect(await applied(), 0);

      await restarted.run();
      expect(server.pulls.last, (2000, 500));
      expect(server.headReads, 1);
      expect((await db.getTasks()).length, 800);
      expect(await staged(), 1200);
      expect(await applied(), 0);
      final fetched = server.pulls.length;
      await db.close();

      await restarted.run();
      expect((await db.getTasks()).length, 1600);
      expect(await staged(), 400);
      expect(await applied(), 0);
      await restarted.run();
      expect((await db.getTasks()).length, 2000);
      expect(await staged(), 0);
      expect(await applied(), 2001);
      expect(server.pulls, hasLength(fetched));
      expect(restarted.hasMore, isTrue);
      await _finish(restarted);
      expect(server.pulls.last, (2001, 500));
      expect(await applied(), 2002);
      expect(
        (await db.getTasks()).lastWhere((task) => task.title == 'After head'),
        isA<Task>(),
      );
    },
  );

  test(
    'group and Done links survive a moved head, reopen and later local edits',
    () async {
      final db = AppDatabase.named('late_links.db');
      addTearDown(db.close);
      final server = _CountingServer(pinHead: true, revisioned: true);
      final store = SyncStore(db);
      final sync = Sync(store, server: server);
      final group = _id(1);
      final other = _id(2);
      final logTask = _id(5);
      await server.seed([
        _task(3, title: 'Keep group', fields: {'list_uuid': group}),
        _task(4, title: 'Move locally', fields: {'list_uuid': group}),
        _task(10, title: 'Untouched task', fields: {'list_uuid': group}),
        _done(6, task: logTask, group: group),
        _done(7, task: logTask, group: group),
        _group(2, 'Other'),
        _group(1, 'Expected group'),
        _task(5, title: 'Completing task'),
      ]);
      server.afterHead = () => server.seed([
        _group(1, 'Updated group', stamp: 2),
        _task(5, title: 'Updated completing task', stamp: 2),
      ]);

      await sync.run();
      expect(sync.hasMore, isTrue);
      final raw = await db.database;
      expect((await store.state()).$2, server.pinnedHead);
      final before = await db.getTasks();
      final keep = before.singleWhere((t) => t.title == 'Keep group');
      final move = before.singleWhere((t) => t.title == 'Move locally');
      final home = keep.listId;
      expect(move.listId, home);
      expect((await raw.query('completions')).map((row) => row['task_id']), [
        null,
        null,
      ]);
      await db.close();

      final reopened = await db.database;
      final otherId =
          (await reopened.query(
                'lists',
                where: 'uuid = ?',
                whereArgs: [other],
              )).single['id']
              as int;
      await db.update(keep.copyWith(notes: 'Locally edited'));
      await db.update(move.copyWith(listId: otherId, title: 'Moved locally'));
      await reopened.update(
        'completions',
        {'title': 'Locally edited log'},
        where: 'uuid = ?',
        whereArgs: [_id(6)],
      );
      await reopened.update(
        'completions',
        {'task_id': move.id, 'list_id': otherId},
        where: 'uuid = ?',
        whereArgs: [_id(7)],
      );
      await _finish(Sync(SyncStore(db), server: server));

      final expected =
          (await reopened.query(
                'lists',
                where: 'uuid = ?',
                whereArgs: [group],
              )).single['id']
              as int;
      expect(expected, isNot(home));
      expect((await db.getTask(keep.id!))!.listId, expected);
      expect((await db.getTask(keep.id!))!.notes, 'Locally edited');
      expect(
        (await db.getTasks())
            .singleWhere((t) => t.title == 'Untouched task')
            .listId,
        expected,
      );
      expect((await db.getTask(move.id!))!.listId, otherId);
      expect((await db.getTask(move.id!))!.title, 'Moved locally');
      expect(server.dataOf('tasks', _id(3))!['list_uuid'], group);
      expect(server.dataOf('tasks', _id(4))!['list_uuid'], other);
      expect(server.dataOf('completions', _id(6))!['task_uuid'], logTask);
      expect(server.dataOf('completions', _id(6))!['list_uuid'], group);
      expect(
        server.dataOf('completions', _id(6))!['title'],
        'Locally edited log',
      );
      final logTaskId = (await db.getTasks())
          .singleWhere((t) => t.title == 'Updated completing task')
          .id;
      final logs = await reopened.query('completions', orderBy: 'uuid');
      expect(logs.map((row) => row['task_id']), [logTaskId, move.id]);
      expect(logs.map((row) => row['list_id']), [expected, otherId]);
      expect(await store.hasOutgoing(), isFalse);
    },
  );

  test('confirmed missing targets and newer log links stay settled', () async {
    final db = AppDatabase.named('late_link_tombstones.db');
    addTearDown(db.close);
    final server = _CountingServer(pinHead: true);
    final sync = Sync(SyncStore(db), server: server);
    final group = _id(1);
    final deadTask = _id(5);
    final movedTask = _id(8);
    await server.seed([
      _task(3, title: 'Task in missing group', fields: {'list_uuid': group}),
      _done(6, task: deadTask, group: group),
      _done(7, task: movedTask, group: group),
    ]);
    await _finish(sync);
    final raw = await db.database;
    final home = (await db.getTasks()).single.listId;

    await server.seed([
      SyncRow(table: 'lists', uuid: group, updatedAt: 2, deleted: true),
      SyncRow(table: 'tasks', uuid: deadTask, updatedAt: 2, deleted: true),
      // A newer row sequence can retain its original timestamp.
      _done(7, task: null, group: null),
      _done(9, task: deadTask, group: group),
    ]);
    await _finish(sync);
    await server.seed([
      _group(1, 'Restored group', stamp: 3),
      _task(5, title: 'Restored task', stamp: 3),
      _task(8, title: 'Late task'),
    ]);
    await _finish(sync);
    final tasks = await db.getTasks();
    expect(
      tasks.singleWhere((t) => t.title == 'Task in missing group').listId,
      home,
    );
    final logs = await raw.query('completions', orderBy: 'uuid');
    expect(logs.map((row) => row['task_id']), [null, null, null]);
    expect(logs.map((row) => row['list_id']), [home, home, home]);
  });

  test(
    'one-row pages preserve dependency order, quarantine and tombstones',
    () async {
      final db = AppDatabase.named('linked_windows.db');
      addTearDown(db.close);
      await (await db.database).transaction((txn) async {
        await txn.update('sync_state', {'applying': 1});
        await txn.update('lists', {'dirty': 0});
        await txn.update('sync_state', {'applying': 0});
      });
      final server = _CountingServer(pinHead: true);
      final store = SyncStore(db);
      final sync = Sync(
        store,
        server: server,
        pushSize: 1,
        pullSize: 1,
        pagesPerRun: 1,
      );
      final group = _id(1);
      final child = _id(2);
      final parent = _id(3);
      await server.seed([
        _task(
          2,
          title: 'Child',
          fields: {'list_uuid': group, 'parent_uuid': parent},
        ),
        const SyncRow(
          table: 'completions',
          uuid: '10000000-0000-4000-8000-000000000004',
          updatedAt: 1,
          data: {
            'title': 'Child done',
            'done_at': 7,
            'task_uuid': '10000000-0000-4000-8000-000000000002',
            'list_uuid': '10000000-0000-4000-8000-000000000001',
          },
        ),
        SyncRow(
          table: 'lists',
          uuid: group,
          data: {'name': 'Cloud group', 'created_at': 1},
          updatedAt: 1,
        ),
        _task(
          3,
          title: 'Parent',
          fields: {'list_uuid': group, 'priority': 'bad'},
        ),
      ]);
      await sync.run();
      await _finish(sync);
      expect(
        sync.error.value,
        isA<SyncPartial>().having((e) => e.rejected, 'count', 1),
      );
      expect((await store.state()).$2, 4);
      Future<int> childId() async => (await db.getTasks())
          .singleWhere((task) => task.title == 'Child')
          .id!;
      final raw = await db.database;
      expect(
        (await raw.query('completions')).single['task_id'],
        await childId(),
      );
      final cloudGroup = (await raw.query(
        'lists',
        where: 'uuid = ?',
        whereArgs: [group],
      )).single['id'];
      expect(
        (await raw.query(
          'tasks',
          where: 'uuid = ?',
          whereArgs: [child],
        )).single['list_id'],
        cloudGroup,
      );
      expect(
        (await raw.query('sync_task_parents')).single['parent_uuid'],
        parent,
      );
      await sync.run(retryRejected: true);
      await _finish(sync);
      expect(sync.error.value, isA<SyncPartial>());

      await server.seed([
        _task(
          3,
          title: 'Parent',
          stamp: 2,
          fields: {'priority': 0, 'list_uuid': group},
        ),
      ]);
      await _finish(sync);
      expect(sync.error.value, isNull);
      final tasks = await db.getTasks();
      expect(
        tasks.singleWhere((t) => t.title == 'Child').parentId,
        tasks.singleWhere((t) => t.title == 'Parent').id,
      );
      expect(await raw.query('sync_rejected'), isEmpty);
      expect(
        (await raw.query(
          'task_revisions',
          where: 'uuid = ?',
          whereArgs: [parent],
        )).single['revision'],
        5,
      );

      await server.seed([
        SyncRow(table: 'tasks', uuid: parent, updatedAt: 3, deleted: true),
        SyncRow(
          table: 'completions',
          uuid: _id(4),
          updatedAt: 3,
          deleted: true,
        ),
      ]);
      await _finish(sync);
      expect((await store.state()).$2, 7);
      expect(await raw.query('sync_task_parents'), isEmpty);
      expect(await raw.query('completions'), isEmpty);
      expect(
        (await raw.query(
          'task_revisions',
          where: 'uuid = ?',
          whereArgs: [parent],
        )).single['snapshot'],
        isNull,
      );
    },
  );
}

String _id(int i) => '10000000-0000-4000-8000-${i.toString().padLeft(12, '0')}';

SyncRow _task(
  int i, {
  String? title,
  int stamp = 1,
  Map<String, Object?> fields = const {},
}) => SyncRow(
  table: 'tasks',
  uuid: _id(i),
  data: {'title': title ?? 'Remote $i', 'created_at': i, ...fields},
  updatedAt: stamp,
);

SyncRow _group(int i, String name, {int stamp = 1}) => SyncRow(
  table: 'lists',
  uuid: _id(i),
  updatedAt: stamp,
  data: {'name': name, 'created_at': 1},
);

SyncRow _done(int i, {required String? task, required String? group}) =>
    SyncRow(
      table: 'completions',
      uuid: _id(i),
      updatedAt: 1,
      data: {
        'title': 'Done $i',
        'done_at': 7,
        'task_uuid': task,
        'list_uuid': group,
      },
    );

Future<void> _finish(Sync sync) async {
  for (var i = 0; i < 30; i++) {
    await sync.run();
    if (!sync.hasMore) return;
  }
  fail('Sync did not reach the end of its work.');
}

class _CountingServer extends FakeServer {
  _CountingServer({this.pinHead = false, super.revisioned});

  final bool pinHead;
  var headReads = 0;
  int pinnedHead = 0;
  Future<void> Function()? afterHead;
  bool failNextPull = false;
  int? failPush;
  final pushes = <List<String>>[];
  final pulls = <(int, int)>[];
  final refusedPatchSizes = <int>[];

  Future<void> seed(List<SyncRow> rows) => super.push(rows);

  @override
  Future<int?> pullHead() async {
    if (!pinHead) return null;
    headReads++;
    final rows = await super.pull(0, 4000);
    pinnedHead = rows.lastOrNull?.seq ?? 0;
    final callback = afterHead;
    afterHead = null;
    await callback?.call();
    return pinnedHead;
  }

  @override
  Future<List<SyncRow>> pull(int since, int page) async {
    pulls.add((since, page));
    if (failNextPull) {
      failNextPull = false;
      throw const SocketException('Interrupted pull');
    }
    return super.pull(since, page);
  }

  @override
  Future<void> push(List<SyncRow> rows) async {
    pushes.add([for (final row in rows) row.uuid]);
    if (pushes.length == failPush) {
      throw const SocketException('Interrupted push');
    }
    return super.push(rows);
  }

  @override
  Future<List<TaskReceipt>?> pushTaskEdits(
    List<SyncRow> rows,
    Map<String, TaskMutation> edits,
  ) async {
    if (!revisioned) refusedPatchSizes.add(edits.length);
    return super.pushTaskEdits(rows, edits);
  }
}
