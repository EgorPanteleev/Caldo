import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:caldo/db/database.dart';
import 'package:caldo/db/sync_store.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/models/task_list.dart';
import 'package:caldo/services/file_sync.dart';
import 'package:caldo/services/sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_server.dart';
import 'support/test_db.dart';

/// One phone: its own database and attachments, synced with [server].
class Device {
  final AppDatabase db;
  final Directory files = Directory.systemTemp.createTempSync('caldo_files');
  late final Sync sync;

  Device(String name, SyncServer server) : db = AppDatabase.named(name) {
    sync = Sync(
      SyncStore(db),
      server: server,
      files: FileSync(db, dir: () => files.path),
    );
  }

  /// A task with a file attached, its copy written here.
  Future<Task> attach(String title, String folder, String text) async {
    final copy = File('${files.path}/$folder/note.txt');
    await copy.parent.create();
    await copy.writeAsString(text);
    return db.insert(
      Task(
        listId: 1,
        title: title,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        attachments: [
          Attachment(
            file: '$folder/note.txt',
            name: 'note.txt',
            mime: 'text/plain',
          ),
        ],
      ),
    );
  }

  File copyOf(String folder) => File('${files.path}/$folder/note.txt');

  /// A round, and the files it set going.
  Future<void> round() async {
    await sync.run();
    await sync.carried;
  }

  Future<Database> get raw => db.database;

  Future<Task?> named(String title) async {
    final rows = await (await raw).query(
      'tasks',
      where: 'title = ?',
      whereArgs: [title],
    );
    return rows.isEmpty ? null : Task.fromMap(rows.single);
  }

  Future<String> uuidOf(String table, int id) async =>
      (await (await raw).query(
            table,
            where: 'id = ?',
            whereArgs: [id],
          )).single['uuid']
          as String;

  Future<int> count(String sql) async =>
      (await (await raw).rawQuery(sql)).single.values.single as int;

  Future<int> dirty() async {
    var n = await count('SELECT COUNT(*) FROM tombstones');
    for (final t in ['lists', 'tasks', 'completions']) {
      n += await count('SELECT COUNT(*) FROM $t WHERE dirty = 1');
    }
    return n;
  }

  Future<Task> add(String title, {int listId = 1}) => db.insert(
    Task(
      listId: listId,
      title: title,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    ),
  );
}

/// The stamps are the clock's milliseconds; two edits a test means to be one
/// after the other must not land in the same one.
Future<void> tick() => Future.delayed(const Duration(milliseconds: 5));

void main() {
  setUpAll(initTestDatabase);

  late FakeServer server;
  late Device a;
  late Device b;

  setUp(() async {
    final dir = await databaseFactory.getDatabasesPath();
    for (final name in ['a.db', 'b.db']) {
      await databaseFactory.deleteDatabase('$dir/$name');
    }
    server = FakeServer();
    a = Device('a.db', server);
    b = Device('b.db', server);
  });

  tearDown(() async {
    await a.db.close();
    await b.db.close();
    await a.files.delete(recursive: true);
    await b.files.delete(recursive: true);
  });

  test('a task made on one phone turns up on the other', () async {
    final made = await a.add('Ship');
    await a.sync.run();
    expect(await b.sync.run(), isTrue);

    final there = await b.named('Ship');
    expect(there, isNotNull);
    expect(
      await b.uuidOf('tasks', there!.id!),
      await a.uuidOf('tasks', made.id!),
    );
    // Both phones' Personal is one group, so it lands in B's own.
    final lists = await (await b.raw).query('lists');
    expect(lists, hasLength(1));
    expect(there.listId, lists.single['id']);
    expect(await a.dirty(), 0);
    expect(await b.dirty(), 0);
  });

  test('a subtask finds its parent, even one that comes after it', () async {
    final parent = await a.add('Ship');
    final child = await a.db.insert(
      Task(
        listId: 1,
        title: 'Write the notes',
        createdAt: DateTime.now().millisecondsSinceEpoch,
        parentId: parent.id,
      ),
    );
    await a.sync.run();
    expect(
      server.dataOf(
        'tasks',
        await a.uuidOf('tasks', child.id!),
      )?['parent_uuid'],
      await a.uuidOf('tasks', parent.id!),
    );
    expect(
      server.dataOf('tasks', await a.uuidOf('tasks', child.id!)),
      isNot(contains('parent_id')),
      reason: 'a device\'s own id means nothing to another',
    );
    // Changed after its subtask was made, the parent comes down after it.
    await tick();
    await a.db.update(parent.copyWith(title: 'Ship it'));
    await a.sync.run();

    await b.sync.run();
    final there = (await b.named('Write the notes'))!;
    expect(there.parentId, (await b.named('Ship it'))!.id);

    // Deleted with its parent, on the other phone too.
    await a.db.delete(parent.id!);
    expect(await a.named('Write the notes'), isNull);
    await a.sync.run();
    await b.sync.run();
    expect(await b.named('Write the notes'), isNull);
    expect(await b.named('Ship it'), isNull);
  });

  test('a round with nothing new changes nothing', () async {
    await a.add('Ship');
    await a.sync.run();
    expect(await a.sync.run(), isFalse, reason: 'its own rows come back');
    expect(await a.dirty(), 0);
  });

  test('a phone knows its own rows when the server tells them back', () async {
    // A new phone's default group is still to go up.
    expect(await a.sync.store.hasOutgoing(), isTrue);
    await a.sync.run();
    expect(await a.sync.store.hasOutgoing(), isFalse);
    await a.add('Ship');
    expect(await a.sync.store.hasOutgoing(), isTrue);
    await a.sync.run();
    expect(await a.sync.store.hasOutgoing(), isFalse);

    final told = await server.pull(0, 500);
    final ship = told.singleWhere((r) => r.table == 'tasks');
    // Its own change, heard back: nothing to fetch.
    expect(await a.sync.store.holds(ship), isTrue);
    // The other phone has yet to have it.
    expect(await b.sync.store.holds(ship), isFalse);

    // Edited elsewhere, the server's copy is no longer the one here.
    await b.sync.run();
    await tick();
    await b.db.update((await b.named('Ship'))!.copyWith(title: 'Ship it'));
    await b.sync.run();
    final edited = (await server.pull(
      0,
      500,
    )).singleWhere((r) => r.table == 'tasks');
    expect(await a.sync.store.holds(edited), isFalse);
  });

  test('an edit and a deletion travel, and leave nothing to send', () async {
    await a.add('Ship');
    await a.sync.run();
    await b.sync.run();

    await tick();
    final there = (await b.named('Ship'))!;
    await b.db.update(there.copyWith(title: 'Ship it'));
    await b.sync.run();
    await a.sync.run();
    expect(await a.named('Ship it'), isNotNull);
    expect(await a.dirty(), 0);

    await tick();
    await a.db.delete((await a.named('Ship it'))!.id!);
    await a.sync.run();
    await b.sync.run();
    expect(await b.named('Ship it'), isNull);
    expect(
      await b.dirty(),
      0,
      reason: 'a deletion from elsewhere is no tombstone',
    );
  });

  test(
    'a pull notes the tasks it wrote or deleted, for their alarms',
    () async {
      final kept = await a.add('Ship');
      final dropped = await a.add('Drop');
      await a.sync.run();
      await b.sync.run();
      final there = (await b.named('Ship'))!.id!;
      final gone = (await b.named('Drop'))!.id!;
      expect(b.sync.store.touchedTasks, {there, gone});

      b.sync.store.touchedTasks.clear();
      await tick();
      await a.db.update(kept.copyWith(title: 'Ship it'));
      await a.db.delete(dropped.id!);
      await a.sync.run();
      await b.sync.run();
      expect(b.sync.store.touchedTasks, {there, gone});
      expect(
        a.sync.store.touchedTasks,
        isEmpty,
        reason: 'its own rows coming back write nothing',
      );
    },
  );

  test('of two edits made apart, the later wins on both phones', () async {
    await a.add('Ship');
    await a.sync.run();
    await b.sync.run();

    final onA = (await a.named('Ship'))!;
    final onB = (await b.named('Ship'))!;
    await b.db.update(onB.copyWith(title: 'From B'));
    await tick();
    await a.db.update(onA.copyWith(title: 'From A'));

    await b.sync.run();
    await a.sync.run();
    await b.sync.run();
    expect(await a.named('From A'), isNotNull);
    expect(await b.named('From A'), isNotNull);
    expect(await b.named('From B'), isNull);
  });

  test('an older copy pulled does not overwrite a newer edit here', () async {
    await a.add('Ship');
    await a.sync.run();
    await b.sync.run();
    await a.db.update((await a.named('Ship'))!.copyWith(title: 'A first'));
    await a.sync.run();
    await tick();
    // B changes it after A did, but pulls before it pushes.
    await b.db.update((await b.named('Ship'))!.copyWith(title: 'B later'));
    final store = SyncStore(b.db);
    final (_, since) = await store.state();
    await store.applyFixture(
      await server.pull(since, 500),
      99,
      account: server.keyFor('me'),
    );
    expect(await b.named('B later'), isNotNull);
    expect(await b.dirty(), 1);
  });

  test('a new group and its tasks arrive together', () async {
    final uni = await a.db.insertList(
      TaskList(name: 'Uni', styleId: 'blue', createdAt: 5),
    );
    await a.add('Essay', listId: uni.id!);
    await a.sync.run();
    await b.sync.run();

    final group = (await (await b.raw).query(
      'lists',
      where: 'name = ?',
      whereArgs: ['Uni'],
    )).single;
    expect((await b.named('Essay'))!.listId, group['id']);
  });

  test('a tick and its log entry travel, pointing at the right task', () async {
    final made = await a.add('Ship');
    server.revisioned = true;
    await a.db.complete(made, 1000);
    await a.sync.run();
    await b.sync.run();

    final there = (await b.named('Ship'))!;
    expect(there.done, isTrue);
    final log = await b.db.getCompletions(0);
    expect(log.single.taskId, there.id);
  });

  test('a group deleted elsewhere hands its tasks to the default', () async {
    final uni = await a.db.insertList(
      TaskList(name: 'Uni', styleId: 'blue', createdAt: 5),
    );
    await a.sync.run();
    await b.sync.run();
    final uniOnB =
        (await (await b.raw).query(
              'lists',
              where: 'name = ?',
              whereArgs: ['Uni'],
            )).single['id']
            as int;
    // B files a task in it before hearing that A deleted the group.
    await a.db.deleteList(uni.id!, into: 1);
    await a.sync.run();
    await b.add('Essay', listId: uniOnB);
    await b.sync.run();
    expect((await b.named('Essay'))!.listId, 1);
    await a.sync.run();
    expect((await a.named('Essay'))!.listId, 1);
  });

  test(
    'a column the server has and this version does not is passed by',
    () async {
      final made = await a.add('Ship');
      await a.sync.run();
      final uuid = await a.uuidOf('tasks', made.id!);
      await server.push([
        SyncRow(
          table: 'tasks',
          uuid: uuid,
          updatedAt: DateTime.now().millisecondsSinceEpoch + 1000,
          data: {'title': 'Ship v2', 'from_the_future': 1},
        ),
      ]);
      await a.sync.run();
      expect(await a.named('Ship v2'), isNotNull);
      // And sending it back up does not wipe what this version cannot see.
      await tick();
      await a.db.update((await a.named('Ship v2'))!.copyWith(notes: 'n'));
      await a.sync.run();
      expect(server.dataOf('tasks', uuid)?['from_the_future'], 1);
    },
  );

  test('an all-day task travels as a day, a timed one as an instant', () async {
    final day = DateTime(2026, 11, 16);
    await a.db.insert(
      Task(
        listId: 1,
        title: 'All day',
        dueAt: day.millisecondsSinceEpoch,
        createdAt: 1,
      ),
    );
    final at = DateTime(2026, 11, 16, 15, 30).millisecondsSinceEpoch;
    await a.db.insert(
      Task(listId: 1, title: 'Timed', dueAt: at, hasTime: true, createdAt: 1),
    );
    final sent = {
      for (final r in (await SyncStore(a.db).outgoingPage(200)).rows)
        if (r.table == 'tasks') r.data!['title']: r.data!['due_at'],
    };
    expect(sent, {'All day': '2026-11-16', 'Timed': at});

    await a.sync.run();
    await b.sync.run();
    expect((await b.named('All day'))!.dueAt, day.millisecondsSinceEpoch);
    expect((await b.named('Timed'))!.dueAt, at);
  });

  test('another account leaves rows and pending changes local', () async {
    final task = await a.add('Ship');
    await a.sync.run();
    final own = await a.sync.store.state();

    await tick();
    await a.db.update(task.copyWith(title: 'New local title'));
    server.account = 'other';
    expect(await a.sync.run(), isFalse);
    expect(a.sync.error.value, isA<SyncAccountMismatch>());
    expect(await a.sync.store.state(), own);
    expect(await a.named('New local title'), isNotNull);
    expect(await a.dirty(), 1);
    expect(await server.pull(0, 500), isEmpty);

    server.account = 'me';
    await a.sync.run();
    expect(a.sync.error.value, isNull);
    expect(await a.dirty(), 0);
  });

  test('the same user ID on another server cannot take up this data', () async {
    await a.add('Main server');
    await a.sync.run();
    final state = await a.sync.store.state();
    await a.sync.drain();
    final second = FakeServer(address: 'https://other.example');
    a.sync.bind(second);

    expect(await a.sync.run(), isFalse);
    expect(a.sync.error.value, isA<SyncAccountMismatch>());
    expect(await a.sync.store.state(), state);
    expect(await second.pull(0, 500), isEmpty);
  });

  test('a legacy cursor requires confirmation even for the same ID', () async {
    final db = await a.raw;
    final task = await a.add('Offline edit');
    await db.update('sync_state', {'account': 'me', 'cursor': 83});

    expect(await a.sync.run(), isFalse);
    expect((a.sync.error.value as SyncAccountMismatch).legacyOwner, isTrue);
    expect(await a.sync.store.state(), ('me', 83));
    expect(await server.pull(0, 500), isEmpty);
    await expectLater(
      a.sync.store.adopt(
        server.keyFor('other'),
        user: 'other',
        confirmLegacy: true,
      ),
      throwsA(isA<SyncAccountMismatch>()),
    );

    await a.sync.store.adopt(
      server.keyFor('me'),
      user: 'me',
      confirmLegacy: true,
    );
    await a.sync.run();
    final (owner, position) = await a.sync.store.state();
    expect(owner, server.keyFor('me'));
    expect(position, lessThan(83));
    expect(
      server.dataOf('tasks', await a.uuidOf('tasks', task.id!)),
      isNotNull,
    );
  });

  test('draining waits for the old pull and refuses another round', () async {
    final first = _PausedPullServer();
    await a.sync.drain();
    a.sync.bind(first);
    await a.add('Queued');
    final round = a.sync.run();
    await first.pulling.future;

    var drained = false;
    final drain = a.sync.drain().then((_) => drained = true);
    expect(await a.sync.run(), isFalse);
    expect(drained, isFalse);
    first.release.complete();
    await round;
    await drain;
    expect(first.pulls, 1);
    expect(await a.dirty(), 0);
    expect(a.sync.server, isNull);
  });

  group('rejected sync rows', () {
    const broken = SyncRow(
      table: 'tasks',
      uuid: '10000000-0000-4000-8000-000000000001',
      data: {'created_at': 10},
      updatedAt: 10,
    );
    const compatible = SyncRow(
      table: 'tasks',
      uuid: '10000000-0000-4000-8000-000000000002',
      data: {'created_at': 11, 'title': 'Compatible'},
      updatedAt: 11,
    );
    const recoverable = SyncRow(
      table: 'tasks',
      uuid: '10000000-0000-4000-8000-000000000003',
      data: {'created_at': 12, 'title': 'Recoverable'},
      updatedAt: 12,
    );

    String owner() => server.keyFor('me');

    Future<List<Map<String, Object?>>> rejected() async =>
        (await a.raw).query('sync_rejected');

    Future<void> useV17(String account, int cursor) async {
      final old = await a.raw;
      await dropSyncWindows(old);
      await dropCivilDateColumn(old);
      await old.execute('DROP TABLE task_revisions');
      await old.execute('ALTER TABLE tasks DROP COLUMN tick_mark');
      await old.execute('DROP TABLE task_tick_outbox');
      await old.execute('DROP TABLE sync_rejected');
      await old.execute('DROP TRIGGER sync_task_reparented');
      await old.execute('DROP TRIGGER sync_task_removed');
      await old.execute('DROP TABLE sync_task_parents');
      await old.update('sync_state', {'account': account, 'cursor': cursor});
      await old.setVersion(17);
      await a.db.close();
    }

    Future<void> rejectRecoverable() async {
      await (await a.raw).execute("""
        CREATE TRIGGER reject_recoverable BEFORE INSERT ON tasks
          WHEN NEW.title = 'Recoverable'
        BEGIN
          SELECT RAISE(ABORT, 'temporarily unsupported');
        END
      """);
    }

    test('a rejected task does not hold back the rest of the pull', () async {
      await a.sync.run();
      final last = a.sync.lastSynced.value;
      var notified = 0;
      a.sync.onChanged = () => notified++;
      await server.push([broken, compatible]);
      final rows = await server.pull(0, 500);

      expect(await a.sync.run(), isTrue);
      expect(await a.named('Compatible'), isNotNull);
      expect(await a.sync.store.state(), (owner(), rows.last.seq));
      expect(
        a.sync.error.value,
        isA<SyncPartial>().having((error) => error.rejected, 'rejected', 1),
      );
      expect(a.sync.reachedServer, isTrue);
      expect(a.sync.lastSynced.value, last);
      expect(notified, 1);
      expect((await a.sync.store.outgoingPage(200)).rows, isEmpty);
      final saved = (await rejected()).single;
      final serverRow = rows.singleWhere((r) => r.uuid == broken.uuid);
      expect(saved['account'], owner());
      expect(saved['reason'], 'constraint');
      expect(jsonDecode(saved['payload'] as String), {
        ...serverRow.toJson(),
        'seq': serverRow.seq,
      });
    });

    test('an unreadable scalar is rejected beside a readable task', () async {
      await a.sync.run();
      const invalid = SyncRow(
        table: 'tasks',
        uuid: '10000000-0000-4000-8000-000000000004',
        data: {
          'title': 'Invalid priority',
          'created_at': 13,
          'priority': 'urgent',
        },
        updatedAt: 13,
      );
      const valid = SyncRow(
        table: 'tasks',
        uuid: '10000000-0000-4000-8000-000000000005',
        data: {
          'title': 'Readable',
          'created_at': 14,
          'priority': 2.0,
          'due_at': '2026-11-16',
        },
        updatedAt: 14,
      );
      await server.push([invalid, valid]);

      expect(await a.sync.run(), isTrue);
      final tasks = await a.db.getBoard();
      final task = tasks.single;
      expect(task.title, 'Readable');
      expect(task.priority, Priority.byIndex(2));
      expect(task.dueAt, DateTime(2026, 11, 16).millisecondsSinceEpoch);
      expect(a.sync.error.value, isA<SyncPartial>());
      final saved = (await rejected()).single;
      expect(saved['uuid'], invalid.uuid);
      expect(saved['reason'], 'invalidPayload');
    });

    test('a subtask finds its quarantined parent after a later pull', () async {
      await a.sync.run();
      final child = SyncRow(
        table: 'tasks',
        uuid: compatible.uuid,
        data: {...compatible.data!, 'parent_uuid': broken.uuid},
        updatedAt: compatible.updatedAt,
      );
      await server.push([child, broken]);
      await a.sync.run();
      final before = (await a.named('Compatible'))!;
      expect(before.parentId, isNull);
      expect(a.sync.error.value, isA<SyncPartial>());

      await a.db.update(before.copyWith(notes: 'Edited while waiting'));
      await a.sync.run();
      expect(server.dataOf('tasks', child.uuid)?['parent_uuid'], broken.uuid);
      final (_, cursor) = await a.sync.store.state();

      await a.db.close();
      final restarted = Sync(SyncStore(a.db), server: server);
      await server.push([
        SyncRow(
          table: 'tasks',
          uuid: broken.uuid,
          data: {'title': 'Recovered parent'},
          updatedAt: compatible.updatedAt + 1,
        ),
      ]);
      expect((await server.pull(cursor, 500)).map((r) => r.uuid), [
        broken.uuid,
      ]);

      expect(await restarted.run(), isTrue);
      final parent = (await a.named('Recovered parent'))!;
      final after = (await a.named('Compatible'))!;
      expect(after.id, before.id);
      expect(after.parentId, parent.id);
      expect(after.notes, 'Edited while waiting');
      expect(restarted.store.touchedTasks, contains(after.id));
      expect((await restarted.store.outgoingPage(200)).rows, isEmpty);
      expect(restarted.error.value, isNull);
    });

    test('a newer child can clear its unresolved parent', () async {
      await a.sync.run();
      await server.push([
        broken,
        SyncRow(
          table: 'tasks',
          uuid: compatible.uuid,
          data: {...compatible.data!, 'parent_uuid': broken.uuid},
          updatedAt: compatible.updatedAt,
        ),
      ]);
      await a.sync.run();
      expect(a.sync.error.value, isA<SyncPartial>());

      await server.push([
        SyncRow(
          table: 'tasks',
          uuid: compatible.uuid,
          data: {'parent_uuid': null},
          updatedAt: compatible.updatedAt + 1,
        ),
      ]);
      await a.sync.run();
      await server.push([
        SyncRow(
          table: 'tasks',
          uuid: broken.uuid,
          data: {'title': 'Recovered parent'},
          updatedAt: compatible.updatedAt + 2,
        ),
      ]);
      await a.sync.run();
      expect(await a.named('Recovered parent'), isNotNull);
      expect((await a.named('Compatible'))!.parentId, isNull);
      expect(a.sync.error.value, isNull);
    });

    test('a tombstone clears an unresolved parent after a pull', () async {
      await a.sync.run();
      await server.push([
        SyncRow(
          table: 'tasks',
          uuid: compatible.uuid,
          data: {...compatible.data!, 'parent_uuid': broken.uuid},
          updatedAt: compatible.updatedAt,
        ),
      ]);
      await a.sync.run();
      final child = (await a.named('Compatible'))!;

      await server.push([
        SyncRow(
          table: 'tasks',
          uuid: broken.uuid,
          deleted: true,
          updatedAt: compatible.updatedAt + 1,
        ),
      ]);
      final tombstone = (await server.pull(0, 500)).last;
      expect(await a.sync.store.holds(tombstone), isFalse);
      await a.sync.run();

      await a.db.update(child.copyWith(notes: 'Edited later'));
      final outgoing = ((await a.sync.store.outgoingPage(200)).rows).single;
      expect(outgoing.data?['parent_uuid'], isNull);
      expect(a.sync.error.value, isNull);
    });

    test('manual retry reads the saved row after reopening SQLite', () async {
      await a.sync.run();
      await rejectRecoverable();
      await server.push([recoverable]);
      await a.sync.run();
      final cursor = (await a.sync.store.state()).$2;
      expect((await rejected()).single['uuid'], recoverable.uuid);

      await (await a.raw).execute('DROP TRIGGER reject_recoverable');
      await a.db.close();
      final restarted = Sync(SyncStore(a.db), server: server);
      expect(await server.pull(cursor, 500), isEmpty);
      expect(await restarted.run(), isFalse);
      expect(await a.named('Recoverable'), isNull);
      expect(restarted.error.value, isA<SyncPartial>());
      expect(await restarted.run(retryRejected: true), isTrue);
      expect(await a.named('Recoverable'), isNotNull);
      expect(await rejected(), isEmpty);
      expect(restarted.error.value, isNull);
      expect(await restarted.store.state(), (owner(), cursor));
    });

    test('a schema upgrade replays the saved row on the next round', () async {
      await a.sync.run();
      await rejectRecoverable();
      await server.push([recoverable]);
      await a.sync.run();
      await (await a.raw).execute('DROP TRIGGER reject_recoverable');
      await (await a.raw).update('sync_rejected', {
        'attempted_schema': AppDatabase.schema - 1,
      });
      await a.db.close();

      expect(await a.sync.run(), isTrue);
      expect(await a.named('Recoverable'), isNotNull);
      expect(await rejected(), isEmpty);
    });

    test(
      'a v17 replay recovers the parent of an already saved subtask',
      () async {
        await a.add('Local task');
        await a.sync.run();
        await rejectRecoverable();
        await server.push([
          SyncRow(
            table: 'tasks',
            uuid: compatible.uuid,
            data: {...compatible.data!, 'parent_uuid': recoverable.uuid},
            updatedAt: compatible.updatedAt,
          ),
          recoverable,
        ]);
        await a.sync.run();
        final before = (await a.named('Compatible'))!;
        expect(before.parentId, isNull);
        expect(await a.named('Recoverable'), isNull);
        expect(await a.dirty(), 0);

        await (await a.raw).execute('DROP TRIGGER reject_recoverable');
        final latest = (await a.sync.store.state()).$2;
        await useV17(owner(), latest);

        expect(await a.sync.store.state(), (owner(), 0));
        expect(await a.named('Local task'), isNotNull);
        expect(await a.sync.run(), isTrue);
        final parent = (await a.named('Recoverable'))!;
        final after = (await a.named('Compatible'))!;
        expect(after.id, before.id);
        expect(after.parentId, parent.id);
        expect(await a.dirty(), 0);
        expect(await rejected(), isEmpty);
      },
    );

    test('a v17 replay preserves a newer local subtask edit', () async {
      final localParent = await a.add('New parent');
      final child = await a.add('Moved subtask');
      await a.sync.run();
      final uuid = await a.uuidOf('tasks', child.id!);
      final original = (await server.pull(
        0,
        500,
      )).singleWhere((row) => row.uuid == uuid);
      await server.push([
        SyncRow(
          table: 'tasks',
          uuid: uuid,
          data: {'parent_uuid': recoverable.uuid},
          updatedAt: original.updatedAt,
        ),
        recoverable,
      ]);
      final rows = await server.pull(0, 500);
      await useV17(owner(), rows.last.seq);

      await tick();
      await a.db.update(
        child.copyWith(notes: 'New local notes', parentId: localParent.id),
      );
      await a.sync.store.applyFixture(rows, rows.last.seq, account: owner());

      final after = (await a.named('Moved subtask'))!;
      expect(after.notes, 'New local notes');
      expect(after.parentId, localParent.id);
      expect(await a.named('Recoverable'), isNotNull);
      expect(await a.dirty(), 1);
    });

    test(
      'a v17 legacy cursor waits for owner confirmation before replay',
      () async {
        await server.push([recoverable]);
        final latest = (await server.pull(0, 500)).last.seq;
        await useV17('me', latest);

        expect(await a.sync.run(), isFalse);
        expect(await a.sync.store.state(), ('me', latest));
        expect((a.sync.error.value as SyncAccountMismatch).legacyOwner, isTrue);
        expect(await a.named('Recoverable'), isNull);

        await a.sync.store.adopt(owner(), user: 'me', confirmLegacy: true);
        expect(await a.sync.run(), isTrue);
        expect(await a.named('Recoverable'), isNotNull);
        expect(a.sync.error.value, isNull);
      },
    );

    for (final deleted in [false, true]) {
      test(
        'a newer ${deleted ? 'deletion' : 'correction'} replaces a saved row',
        () async {
          await a.sync.run();
          await server.push([broken]);
          await a.sync.run();
          expect(await rejected(), hasLength(1));

          await server.push([
            SyncRow(
              table: broken.table,
              uuid: broken.uuid,
              data: deleted ? null : {'title': 'Corrected'},
              deleted: deleted,
              updatedAt: broken.updatedAt + 1,
            ),
          ]);
          if (deleted) {
            final gone = (await server.pull(0, 500)).last;
            expect(await a.sync.store.holds(gone), isFalse);
          }
          await a.sync.run(retryRejected: true);
          expect(await rejected(), isEmpty);
          expect(a.sync.error.value, isNull);
          expect(await a.named('Corrected'), deleted ? isNull : isNotNull);
        },
      );
    }

    test('replay belongs to the confirmed server and user', () async {
      await a.sync.run();
      await rejectRecoverable();
      await server.push([recoverable]);
      await a.sync.run();
      await (await a.raw).execute('DROP TRIGGER reject_recoverable');

      server.account = 'other';
      expect(await a.sync.run(retryRejected: true), isFalse);
      expect(a.sync.error.value, isA<SyncAccountMismatch>());
      expect(await a.named('Recoverable'), isNull);

      server.account = 'me';
      await a.sync.drain();
      final other = FakeServer(address: 'https://other.example');
      a.sync.bind(other);
      expect(await a.sync.run(retryRejected: true), isFalse);
      expect(a.sync.error.value, isA<SyncAccountMismatch>());
      expect(await a.named('Recoverable'), isNull);
      expect((await rejected()).single['account'], owner());

      await a.sync.drain();
      a.sync.bind(server);
      expect(await a.sync.run(retryRejected: true), isTrue);
      expect(await a.named('Recoverable'), isNotNull);
      expect(await rejected(), isEmpty);
    });

    test('a payload with an unexpected shape is saved whole', () async {
      await a.sync.run();
      final (_, cursor) = await a.sync.store.state();
      final row = SyncRow.fromJson({
        ...broken.toJson(),
        'data': ['new envelope'],
        'seq': cursor + 1,
      });
      final result = await a.sync.store.applyFixture(
        [
          row,
          SyncRow.fromJson({...compatible.toJson(), 'seq': cursor + 2}),
        ],
        cursor + 2,
        account: owner(),
      );
      expect(result, (changed: true, rejected: 1));
      expect(await a.named('Compatible'), isNotNull);
      final saved = (await rejected()).single;
      expect(saved['reason'], 'invalidPayload');
      expect(jsonDecode(saved['payload'] as String)['data'], ['new envelope']);
    });

    test(
      'a failed quarantine write rolls back the cursor and the pull',
      () async {
        await a.sync.run();
        final state = await a.sync.store.state();
        await (await a.raw).execute("""
        CREATE TRIGGER reject_quarantine BEFORE INSERT ON sync_rejected
        BEGIN
          SELECT RAISE(ABORT, 'quarantine write failed');
        END
      """);
        await server.push([compatible, broken]);

        expect(await a.sync.run(), isFalse);
        expect(a.sync.error.value, isA<DatabaseException>());
        expect(a.sync.reachedServer, isFalse);
        expect(await a.sync.store.state(), state);
        expect(a.sync.store.touchedTasks, isEmpty);
        expect(await a.named('Compatible'), isNull);
        expect(await rejected(), isEmpty);
      },
    );
  });

  test('nothing is sent without an account', () async {
    await a.add('Ship');
    server.account = null;
    expect(await a.sync.run(), isFalse);
    expect(await a.dirty(), greaterThan(0));
  });

  group('attachments', () {
    const folder = '0a89f043-be94-4c3e-9d2b-5f1e2a3b4c5d';

    setUp(() => server.kept = FakeFiles());

    test('a file attached on one phone turns up on the other', () async {
      await a.attach('Receipt', folder, 'paid');
      await a.round();
      expect(server.kept!.kept.keys, [folder]);

      await b.round();
      expect(await b.copyOf(folder).readAsString(), 'paid');
      expect(
        b.files
            .listSync(recursive: true)
            .where((f) => f.path.endsWith('.part')),
        isEmpty,
      );
    });

    test('draining waits for an upload bound to the old server', () async {
      final old = server.kept = _PausedFiles();
      await a.attach('Receipt', folder, 'paid');
      await a.sync.run();
      await old.uploading.future;

      var drained = false;
      final drain = a.sync.drain().then((_) => drained = true);
      expect(await a.sync.run(), isFalse);
      expect(drained, isFalse);
      old.release.complete();
      await drain;
      expect(old.kept.keys, [folder]);

      final second = FakeServer(address: 'https://other.example');
      second.kept = FakeFiles();
      a.sync.bind(second);
      await a.round();
      expect(second.kept!.kept, isEmpty);
      expect(a.sync.error.value, isA<SyncAccountMismatch>());
    });

    test('a file goes up once, and only after its row', () async {
      await a.attach('Receipt', folder, 'paid');
      expect(await server.pull(0, 500), isEmpty);
      await a.round();
      final made = server.kept!.kept[folder]!.$2;
      server.kept!.now = made.add(const Duration(minutes: 1));
      await a.round();
      expect(server.kept!.kept[folder]!.$2, made, reason: 'not sent again');
    });

    test('a stale device leaves a referenced cloud file available', () async {
      await b.round();
      final store = server.kept!
        ..now = DateTime.now().subtract(const Duration(days: 2));
      await a.attach('Receipt', folder, 'paid');
      await a.round();

      expect(await b.named('Receipt'), isNull);
      // A file pass can run before this device has pulled the new task.
      final pass = await b.sync.files.carry(store, server.keyFor('me'));
      expect(pass.changed, isFalse);
      expect(store.kept, contains(folder));

      await b.round();
      expect(await b.copyOf(folder).readAsString(), 'paid');
    });

    test('removing an attachment leaves cloud cleanup to the server', () async {
      final store = server.kept!
        ..now = DateTime.now().subtract(const Duration(days: 2));
      final task = await a.attach('Receipt', folder, 'paid');
      await a.round();
      expect(store.kept, contains(folder));

      await a.db.update(task.copyWith(attachments: const []));
      await a.round();
      expect((await a.named('Receipt'))!.attachments, isEmpty);
      expect(store.kept, contains(folder));
    });

    test('a file named anywhere but its own folder is left alone', () {
      Attachment named(String file) =>
          Attachment(file: file, name: 'x', mime: 'text/plain');
      expect(FileSync.keyOf(named('$folder/note.txt')), folder);
      expect(FileSync.keyOf(named('../databases/caldo.db')), isNull);
      expect(FileSync.keyOf(named('$folder/..')), isNull);
      expect(FileSync.keyOf(named('$folder/a/b')), isNull);
    });
  });
}

class _PausedPullServer extends FakeServer {
  final pulling = Completer<void>();
  final release = Completer<void>();
  int pulls = 0;

  @override
  Future<List<SyncRow>> pull(int since, int page) async {
    pulls++;
    if (!pulling.isCompleted) pulling.complete();
    await release.future;
    return super.pull(since, page);
  }
}

class _PausedFiles extends FakeFiles {
  final uploading = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> put(String key, Uint8List payload, String mime) async {
    uploading.complete();
    await release.future;
    await super.put(key, payload, mime);
  }
}
