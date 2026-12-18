import 'dart:io';

import 'package:caldo/db/database.dart';
import 'package:caldo/db/sync_store.dart';
import 'package:caldo/models/task.dart';
import 'package:caldo/services/sync.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_server.dart';
import 'support/test_db.dart';

void main() {
  setUpAll(initTestDatabase);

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

Future<void> _finish(Sync sync) async {
  for (var i = 0; i < 30; i++) {
    await sync.run();
    if (!sync.hasMore) return;
  }
  fail('Sync did not reach the end of its work.');
}

class _CountingServer extends FakeServer {
  _CountingServer({this.pinHead = false});

  final bool pinHead;
  var headReads = 0;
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
    return rows.lastOrNull?.seq ?? 0;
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
    refusedPatchSizes.add(edits.length);
    return null;
  }
}
