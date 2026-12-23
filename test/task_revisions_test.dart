import 'dart:convert';

import 'package:caldo/db/database.dart';
import 'package:caldo/db/sync_store.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/services/sync.dart';
import 'package:caldo_worker/utils/days.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_server.dart';
import 'support/test_db.dart';
import 'sync_test.dart' show Device;

void main() {
  setUpAll(initTestDatabase);
  late FakeServer server;
  late Device a;
  late Device b;
  late String uuid;
  late int id;
  var count = 0;

  setUp(() async {
    server = FakeServer(revisioned: true);
    a = Device('revision_a_${++count}.db', server);
    b = Device('revision_b_$count.db', server);
    final task = await a.add('Original');
    id = task.id!;
    await a.round();
    await b.round();
    uuid = await a.uuidOf('tasks', id);
  });

  tearDown(() async {
    await a.db.close();
    await b.db.close();
    await a.files.delete();
    await b.files.delete();
  });

  for (final (label, loseReply, losePull) in [
    ('lost reply, then pull succeeds', true, false),
    ('lost reply, then pull is interrupted', true, true),
    ('acknowledged first write with an interrupted pull', false, true),
  ]) {
    test('a stale Undo cannot roll back the first upload ($label)', () async {
      final morning = DateTime(2026, 12, 14).millisecondsSinceEpoch;
      final original = await a.db.insert(
        Task(
          listId: 1,
          title: 'Water',
          createdAt: morning,
          dueAt: morning,
          repeat: Repeat.daily,
        ),
      );
      expect(await a.db.complete(original, morning), isNotNull);
      if (loseReply) {
        server.afterEdits = () async {
          server.afterEdits = null;
          throw const FormatException('first reply lost');
        };
      } else {
        server.beforePull = () async {
          server.beforePull = null;
          throw const FormatException('first pull lost');
        };
      }
      await a.round();
      expect(a.sync.error.value, isA<FormatException>());
      final upload = server.receivedEdits.lastOrNull;
      final water = await a.uuidOf('tasks', original.id!);

      await b.round();
      final next = (await b.named('Water'))!;
      expect(next.dueDay, DateTime(2026, 12, 15));
      expect(await b.db.complete(next, morning + 1), isNotNull);
      await b.round();
      // The unversioned fallback accepts the stale Undo by wall-clock order.
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(await a.db.undoCompletion(original), isTrue);
      await a.db.close();

      if (loseReply && losePull) {
        server.beforePull = () async {
          server.beforePull = null;
          throw const FormatException('pull lost after retry receipt');
        };
        await a.round();
        expect(a.sync.error.value, isA<FormatException>());
        await a.db.close();
      }
      await a.round();
      if (loseReply) await a.round();
      await b.round();

      expect(b.sync.error.value, isNull);
      expect(a.sync.error.value, isNull);
      for (final device in [a, b]) {
        expect((await device.named('Water'))!.dueDay, DateTime(2026, 12, 16));
        final logs = await device.db.getCompletions(0);
        expect(logs.map((log) => log.doneAt), [morning + 1, morning]);
      }

      expect(upload, isNotNull);
      expect(upload!.base, 0);
      expect(upload.ticks.single.data?['task_uuid'], water);
      expect(
        server.receivedEdits.where((edit) => edit.id == upload.id),
        hasLength(loseReply ? 2 : 1),
      );
      expect(await (await a.raw).query('task_tick_outbox'), isEmpty);
    });
  }

  test(
    'a second offline tick cannot borrow the first upload’s new baseline',
    () async {
      final morning = DateTime(2026, 12, 14).millisecondsSinceEpoch;
      final original = await a.db.insert(
        Task(
          listId: 1,
          title: 'Water',
          createdAt: morning,
          dueAt: morning,
          repeat: Repeat.daily,
        ),
      );
      final next = (await a.db.complete(original, morning))!;
      server.afterEdits = () async {
        server.afterEdits = null;
        throw const FormatException('first reply lost');
      };
      await a.round();
      expect(a.sync.error.value, isA<FormatException>());
      final uploadId = server.receivedEdits.last.id;
      expect(await a.db.complete(next, morning + 1), isNotNull);

      await b.round();
      final moved = DateTime(2026, 12, 24);
      await b.db.update(
        (await b.named('Water'))!.copyWith(dueAt: moved.millisecondsSinceEpoch),
      );
      await b.round();
      await a.round();
      expect(server.receivedEdits.last.id, uploadId);
      await a.db.close();
      await a.round();
      await b.round();

      expect(a.sync.error.value, isNull);
      expect(b.sync.error.value, isNull);
      expect(server.receivedEdits.last.tickGuard?['due_at'], '2026-12-15');
      for (final device in [a, b]) {
        expect((await device.named('Water'))!.dueDay, moved);
        expect((await device.db.getCompletions(0)).single.doneAt, morning);
      }
      expect(await (await a.raw).query('task_tick_outbox'), isEmpty);
    },
  );

  for (final (label, rescheduled, lostReply, legacyDirty) in [
    ('unchanged cloud task', false, false, false),
    ('competing reschedule', true, false, false),
    ('lost reply with an offline upgrade', false, true, false),
    ('rename already dirty in v19', false, false, true),
  ]) {
    test(
      'a v19 upgrade keeps offline edits and checks the occurrence ($label)',
      () async {
        final originalDay = DateTime(2026, 12, 14);
        final original = (await a.named('Original'))!;
        await a.db.update(
          original.copyWith(dueAt: originalDay.millisecondsSinceEpoch),
        );
        await a.round();
        await b.round();
        server.receivedEdits.clear();

        final old = await a.raw;
        // v19 stored local midnight. Recreate it without stamping an edit.
        await old.update('sync_state', {'applying': 1});
        await old.execute(
          'UPDATE tasks SET due_at = ?, due_day = NULL WHERE uuid = ?',
          [originalDay.millisecondsSinceEpoch, uuid],
        );
        await old.update('sync_state', {'applying': 0});
        await dropSyncWindows(old);
        await dropCivilDateColumn(old);
        await old.execute('DROP TABLE task_revisions');
        await old.execute('ALTER TABLE tasks DROP COLUMN tick_mark');
        await old.execute('DROP TABLE task_tick_outbox');
        await old.execute('PRAGMA user_version = 19');
        if (legacyDirty) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          await old.update(
            'tasks',
            {'title': 'Offline title'},
            where: 'uuid = ?',
            whereArgs: [uuid],
          );
        }
        await a.db.close();

        if (!legacyDirty) {
          final offline = (await a.named('Original'))!;
          await a.db.update(offline.copyWith(title: 'Offline title'));
        }
        final at = originalDay.millisecondsSinceEpoch;
        expect(
          await a.db.complete((await a.named('Offline title'))!, at),
          isNotNull,
        );
        final moved = DateTime(2026, 12, 24);
        if (rescheduled) {
          final remote = (await b.named('Original'))!;
          await b.db.update(
            remote.copyWith(
              dueAt: moved.millisecondsSinceEpoch,
              notes: 'Remote notes',
            ),
          );
          await b.round();
        }
        if (lostReply) {
          server.afterEdits = () async {
            server.afterEdits = null;
            throw const FormatException('first reply lost');
          };
        }
        await a.round();
        if (lostReply) {
          expect(a.sync.error.value, isA<FormatException>());
          final mutation = server.receivedEdits.last.id;
          await a.db.close();
          await a.round();
          expect(server.receivedEdits.last.id, mutation);
        }
        await b.round();

        expect(a.sync.error.value, isNull);
        for (final device in [a, b]) {
          final task = await device.named('Offline title');
          expect(task, isNotNull);
          expect(task!.dueDay, rescheduled ? moved : originalDay);
          expect(task.done, !rescheduled);
          expect(task.notes, rescheduled ? 'Remote notes' : '');
          expect(
            await device.db.getCompletions(0),
            hasLength(rescheduled ? 0 : 1),
          );
        }
        expect(await (await a.raw).query('task_tick_outbox'), isEmpty);
      },
    );
  }

  test('stale Undo keeps both ticks across outbound sync batches', () async {
    final today = DateTime(2026, 12, 14);
    final morning = today.millisecondsSinceEpoch;
    final original = await a.db.insert(
      Task(
        listId: 1,
        title: 'Water',
        createdAt: morning,
        dueAt: morning,
        repeat: Repeat.daily,
      ),
    );
    await a.round();
    await a.db.complete(original, morning);
    await a.round();
    await b.round();
    final second = (await b.named('Water'))!;
    await b.db.complete(second, morning + 1);
    await b.round();

    // Put the task change and the old standalone log tombstone into
    // different batches. A must restore the log locally as well.
    for (var n = 0; n < 201; n++) {
      await a.add('Filler $n');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(await a.db.undoCompletion(original), isTrue);
    await a.round();
    await b.round();
    expect(a.sync.error.value, isNull);
    expect((await a.named('Water'))!.dueDay, DateTime(2026, 12, 16));
    expect(await a.db.getCompletions(0), hasLength(2));
    expect(await b.db.getCompletions(0), hasLength(2));
  });

  test('an accepted Undo and its log deletion survive a lost reply', () async {
    final today = DateTime(2026, 12, 14);
    final morning = today.millisecondsSinceEpoch;
    final original = await a.db.insert(
      Task(
        listId: 1,
        title: 'Water',
        createdAt: morning,
        dueAt: morning,
        repeat: Repeat.daily,
      ),
    );
    await a.round();
    await a.db.complete(original, morning);
    await a.round();
    await b.round();
    expect(await b.db.getCompletions(0), hasLength(1));

    expect(await a.db.undoCompletion(original), isTrue);
    server.afterEdits = () async {
      server.afterEdits = null;
      throw const FormatException('reply lost');
    };
    await a.round();
    expect(a.sync.error.value, isA<FormatException>());
    final sent = server.receivedEdits.last;
    expect(sent.ticks.single.deleted, isTrue);
    await a.db.close();

    await a.round();
    await b.round();
    expect(a.sync.error.value, isNull);
    expect(server.receivedEdits.last.id, sent.id);
    expect((await b.named('Water'))!.dueDay, today);
    expect(await b.db.getCompletions(0), isEmpty);
    expect(await (await a.raw).query('task_tick_outbox'), isEmpty);
  });

  test(
    'a pull cannot discard an Undo queued while its tick was in flight',
    () async {
      final today = DateTime(2026, 12, 14);
      final morning = today.millisecondsSinceEpoch;
      final original = await a.db.insert(
        Task(
          listId: 1,
          title: 'Water',
          createdAt: morning,
          dueAt: morning,
          repeat: Repeat.daily,
        ),
      );
      await a.round();
      await server.push([
        SyncRow(
          table: 'tasks',
          uuid: await a.uuidOf('tasks', original.id!),
          updatedAt: DateTime.now()
              .add(const Duration(days: 1))
              .millisecondsSinceEpoch,
          data: {'notes': 'Faster clock'},
        ),
      ]);
      await a.round();
      await a.db.complete(original, morning);
      server.afterEdits = () async {
        server.afterEdits = null;
        expect(await a.db.undoCompletion(original), isTrue);
      };
      await a.round();
      expect(a.sync.error.value, isNull);
      expect(await a.db.getCompletions(0), isEmpty);
      expect(await (await a.raw).query('task_tick_outbox'), hasLength(1));

      await a.round();
      await b.round();
      expect(a.sync.error.value, isNull);
      expect((await b.named('Water'))!.dueDay, today);
      expect(await b.db.getCompletions(0), isEmpty);
      expect(await (await a.raw).query('task_tick_outbox'), isEmpty);
    },
  );

  for (final (label, failPull, remoteTick) in [
    ('successful pull', false, false),
    ('failed pull and reopen', true, false),
    ('same tick valid on the other device', false, true),
  ]) {
    test(
      'a rejected in-flight tick cannot undo a reschedule ($label)',
      () async {
        final originalDay = DateTime(2026, 12, 14);
        final original = await a.db.insert(
          Task(
            listId: 1,
            title: 'Water',
            createdAt: originalDay.millisecondsSinceEpoch,
            dueAt: originalDay.millisecondsSinceEpoch,
            repeat: Repeat.daily,
          ),
        );
        await a.round();
        await b.round();
        final moved = DateTime(2026, 12, 24);
        Task? completed;
        if (remoteTick) {
          completed = await b.db.complete(
            (await b.named('Water'))!,
            originalDay.millisecondsSinceEpoch + 1,
          );
          expect(completed, isNotNull);
        }
        await b.db.update(
          (await b.named(
            'Water',
          ))!.copyWith(dueAt: moved.millisecondsSinceEpoch),
        );
        await b.round();

        expect(
          await a.db.complete(original, originalDay.millisecondsSinceEpoch),
          isNotNull,
        );
        server.afterEdits = () async {
          server.afterEdits = null;
          expect(await a.db.undoCompletion(original), isTrue);
          await a.db.update(
            (await a.named('Water'))!.copyWith(notes: 'Bring hose'),
          );
        };
        if (failPull) {
          server.beforePull = () async {
            server.beforePull = null;
            throw const FormatException('pull lost');
          };
        }
        await a.round();
        if (failPull) {
          expect(a.sync.error.value, isA<FormatException>());
          await a.db.close();
        } else {
          expect(a.sync.error.value, isNull);
          expect((await a.named('Water'))!.dueDay, moved);
          expect(await (await a.raw).query('task_tick_outbox'), isEmpty);
        }
        await a.round();
        await b.round();

        expect(a.sync.error.value, isNull);
        for (final device in [a, b]) {
          final task = (await device.named('Water'))!;
          expect(task.dueDay, moved);
          expect(task.notes, 'Bring hose');
          expect(task.tickMark, completed?.tickMark);
          final logs = await device.db.getCompletions(0);
          expect(logs, hasLength(remoteTick ? 1 : 0));
          if (remoteTick) expect(logs.single.doneAt, completed!.completedAt);
        }
        expect(await (await a.raw).query('task_tick_outbox'), isEmpty);
      },
    );
  }

  for (final (label, upgrade, remoteTimed, laterTimedEdit) in [
    ('current schema', false, false, false),
    ('v21 with a pending Undo', true, false, false),
    ('a remote timed reschedule', false, true, false),
    ('a later local timed edit', false, false, true),
  ]) {
    test(
      'a rejected all-day tick discards its queued Undo after a lost reply ($label)',
      () async {
        final originalDay = CivilDate.tryParse('2026-12-14')!;
        final remoteDay = CivilDate.tryParse('2026-12-24')!;
        final remoteTime = DateTime(2026, 12, 24, 15).millisecondsSinceEpoch;
        final now = originalDay.atLocal().millisecondsSinceEpoch;
        final original = await a.db.insert(
          Task(
            listId: 1,
            title: 'Water',
            createdAt: now,
            dueDate: originalDay,
            repeat: Repeat.daily,
          ),
        );
        final water = await a.uuidOf('tasks', original.id!);
        await a.round();
        await b.round();
        final remote = (await b.named('Water'))!;
        await b.db.update(
          remoteTimed
              ? remote.copyWith(hasTime: true, dueAt: remoteTime)
              : remote.copyWith(dueDate: remoteDay),
        );
        await b.round();

        expect(await a.db.complete(original, now), isNotNull);
        server.afterEdits = () async {
          server.afterEdits = null;
          throw const FormatException('tick reply lost');
        };
        await a.round();
        expect(a.sync.error.value, isA<FormatException>());
        final upload = server.receivedEdits.last;
        expect(upload.ticks.single.deleted, isFalse);
        expect(await a.db.undoCompletion(original), isTrue);
        expect((await a.named('Water'))!.dueDate, originalDay);

        final raw = await a.raw;
        final queued = (await raw.query('task_tick_outbox')).single;
        final fields = jsonDecode(queued['undo_fields']! as String) as Map;
        expect(fields['due_day'], originalDay.toString());
        final before = await raw.query(
          'task_revisions',
          where: 'uuid = ?',
          whereArgs: [water],
        );
        if (upgrade) {
          // The v21 task and Undo outbox saved local midnight. The immutable
          // pending upload, its occurrence guard and the cursor were wire data.
          fields.remove('due_day');
          fields['due_at'] = now;
          await raw.update('task_tick_outbox', {
            'undo_fields': jsonEncode(fields),
          });
          await raw.update('sync_state', {'applying': 1});
          await raw.update(
            'tasks',
            {'due_day': null, 'due_at': now},
            where: 'uuid = ?',
            whereArgs: [water],
          );
          await raw.update('sync_state', {'applying': 0});
          await dropSyncWindows(raw);
          await dropCivilDateColumn(raw);
          await raw.execute('PRAGMA user_version = 21');
        }

        final localTime = DateTime(2026, 12, 28, 16).millisecondsSinceEpoch;
        await a.db.close();
        expect((await a.named('Water'))!.dueDate, originalDay);
        final reopened = await a.raw;
        expect(
          (await reopened.rawQuery(
            'PRAGMA user_version',
          )).single['user_version'],
          AppDatabase.schema,
        );
        expect(
          await reopened.query(
            'task_revisions',
            where: 'uuid = ?',
            whereArgs: [water],
          ),
          before,
        );
        final kept = (await reopened.query('task_tick_outbox')).single;
        final keptFields = jsonDecode(kept['undo_fields']! as String) as Map;
        expect(keptFields['due_day'], originalDay.toString());
        expect(keptFields, isNot(contains('due_at')));
        final held = (await a.named('Water'))!;
        await a.db.update(
          laterTimedEdit
              ? held.copyWith(
                  notes: 'Bring hose',
                  dueAt: localTime,
                  hasTime: true,
                )
              : held.copyWith(notes: 'Bring hose'),
        );

        await a.round();
        expect(a.sync.error.value, isNull);
        expect(server.receivedEdits.last.id, upload.id);
        if (!laterTimedEdit) {
          final reconciled = (await a.named('Water'))!;
          expect(reconciled.dueDate, remoteTimed ? null : remoteDay);
          if (remoteTimed) expect(reconciled.dueAt, remoteTime);
        }
        await a.round();
        await b.round();
        expect(a.sync.error.value, isNull);
        expect(b.sync.error.value, isNull);
        expect(server.receivedEdits.last.fields, {
          'notes': 'Bring hose',
          if (laterTimedEdit) ...{'has_time': 1, 'due_at': localTime},
        });
        for (final device in [a, b]) {
          final task = (await device.named('Water'))!;
          expect(
            task.dueDate,
            laterTimedEdit || remoteTimed ? null : remoteDay,
          );
          if (laterTimedEdit || remoteTimed) {
            expect(task.dueAt, laterTimedEdit ? localTime : remoteTime);
          }
          expect(task.notes, 'Bring hose');
          expect(task.tickMark, isNull);
          expect(await device.db.getCompletions(0), isEmpty);
        }
        expect(await reopened.query('task_tick_outbox'), isEmpty);
      },
    );
  }

  test(
    'moving back lets a new tick publish a previously rejected log',
    () async {
      final day = DateTime(2026, 12, 14);
      final morning = day.millisecondsSinceEpoch;
      final original = await a.db.insert(
        Task(
          listId: 1,
          title: 'Water',
          createdAt: morning,
          dueAt: morning,
          repeat: Repeat.daily,
        ),
      );
      await a.round();
      await b.round();
      final taskId = await a.uuidOf('tasks', original.id!);
      final tick = Task.tickId(taskId, original.occurrence);
      final moved = DateTime(2026, 12, 24);
      await b.db.update(
        (await b.named('Water'))!.copyWith(dueAt: moved.millisecondsSinceEpoch),
      );
      await b.round();

      expect(await a.db.complete(original, morning), isNotNull);
      await a.round();
      expect((await a.named('Water'))!.dueDay, moved);
      expect(await a.db.getCompletions(0), isEmpty);

      await b.db.update((await b.named('Water'))!.copyWith(dueAt: morning));
      await b.round();
      final restored = (await b.named('Water'))!;
      final completed = await b.db.complete(restored, morning + 1);
      expect(completed!.tickMark, tick);
      await b.round();
      await a.round();
      for (final device in [a, b]) {
        expect(device.sync.error.value, isNull);
        expect((await device.named('Water'))!.dueDay, DateTime(2026, 12, 15));
        final logs = await device.db.getCompletions(0);
        expect(logs, hasLength(1));
        expect(logs.single.doneAt, morning + 1);
      }

      expect(await b.db.undoCompletion(restored), isTrue);
      await b.round();
      await a.round();
      expect((await a.named('Water'))!.dueDay, day);
      expect(await a.db.getCompletions(0), isEmpty);
      expect(await b.db.getCompletions(0), isEmpty);
    },
  );

  test(
    'a reschedule discards both offline ticks and their Done entries',
    () async {
      final today = DateTime(2026, 12, 14);
      final morning = today.millisecondsSinceEpoch;
      final original = await a.db.insert(
        Task(
          listId: 1,
          title: 'Water',
          createdAt: morning,
          dueAt: morning,
          repeat: Repeat.daily,
        ),
      );
      await a.round();
      await b.round();
      final next = (await a.db.complete(original, morning))!;
      await a.db.complete(next, morning + 1);
      final moved = DateTime(2026, 12, 18);
      await b.db.update(
        (await b.named('Water'))!.copyWith(dueAt: moved.millisecondsSinceEpoch),
      );
      await b.round();

      await a.round();
      await b.round();
      expect(a.sync.error.value, isNull);
      expect((await a.named('Water'))!.dueDay, moved);
      expect(await a.db.getCompletions(0), isEmpty);
      expect(await b.db.getCompletions(0), isEmpty);
    },
  );

  test(
    'legacy rows with identical clocks still converge on a clean device',
    () async {
      final row = (await server.pull(
        0,
        500,
      )).singleWhere((r) => r.uuid == uuid);
      await server.push([
        SyncRow(
          table: 'tasks',
          uuid: uuid,
          updatedAt: row.updatedAt,
          data: {'title': 'Remote winner'},
        ),
      ]);
      await a.round();
      expect(await a.named('Remote winner'), isNotNull);
    },
  );

  test(
    'disjoint edits merge, including across clocks and unknown fields',
    () async {
      final row = (await server.pull(
        0,
        500,
      )).singleWhere((r) => r.uuid == uuid);
      await server.push([
        SyncRow(
          table: 'tasks',
          uuid: uuid,
          updatedAt: row.updatedAt + 365 * Duration.millisecondsPerDay,
          data: {'future_column': 'keep'},
        ),
      ]);
      final before = (await a.named('Original'))!;
      await a.db.update(before.copyWith(title: 'New title'));
      await b.db.update(
        (await b.named('Original'))!.copyWith(notes: 'New notes'),
      );
      await a.round();
      await b.round();
      await a.round();

      expect((await a.named('New title'))!.notes, 'New notes');
      expect((await b.named('New title'))!.notes, 'New notes');
      expect(server.receivedEdits.map((e) => e.fields), [
        {'title': 'New title'},
        {'notes': 'New notes'},
      ]);
      expect(server.dataOf('tasks', uuid)!['future_column'], 'keep');
      expect(await a.dirty(), 0);
      expect(await b.dirty(), 0);
    },
  );

  test('overlapping fields follow server commit order', () async {
    await a.db.update((await a.named('Original'))!.copyWith(title: 'A'));
    await b.db.update((await b.named('Original'))!.copyWith(title: 'B'));
    await b.round();
    await a.round();
    await b.round();
    expect(await a.named('A'), isNotNull);
    expect(await b.named('A'), isNotNull);
    expect(server.receivedEdits[0].base, server.receivedEdits[1].base);
  });

  test('an in-flight edit with the same timestamp stays dirty', () async {
    final task = (await a.named('Original'))!;
    await a.db.update(task.copyWith(title: 'Sent'));
    server.afterEdits = () async {
      server.afterEdits = null;
      final raw = await a.raw;
      await raw.transaction((txn) async {
        await txn.update('sync_state', {'applying': 1});
        await txn.update(
          'tasks',
          {'notes': 'In flight'},
          where: 'id = ?',
          whereArgs: [id],
        );
        await txn.update('sync_state', {'applying': 0});
      });
      await b.db.update(
        (await b.named('Original'))!.copyWith(priority: Priority.high),
      );
      await b.round();
    };
    await a.round();
    expect(await a.dirty(), 1);
    expect((await a.named('Sent'))!.notes, 'In flight');
    expect((await a.named('Sent'))!.priority, Priority.high);
    await a.round();
    expect(server.receivedEdits.last.fields, {'notes': 'In flight'});
    expect(await a.dirty(), 0);
  });

  test('reopen retries the same mutation after a lost response', () async {
    await a.db.update((await a.named('Original'))!.copyWith(title: 'First'));
    server.afterEdits = () async {
      server.afterEdits = null;
      throw StateError('lost response');
    };
    await a.round();
    expect(a.sync.error.value, isNotNull);
    final first = server.receivedEdits.single;
    await a.db.close();
    await b.round();
    await b.db.update((await b.named('First'))!.copyWith(title: 'Later'));
    await b.round();
    await a.round();

    expect(server.receivedEdits.last.id, first.id);
    expect(server.dataOf('tasks', uuid)!['title'], 'Later');
    expect(await a.named('Later'), isNotNull);
    expect(await a.dirty(), 0);
  });

  test(
    'a receipt survives a failed pull without retransmitting its edit',
    () async {
      final row = (await server.pull(
        0,
        500,
      )).singleWhere((r) => r.uuid == uuid);
      await server.push([
        SyncRow(
          table: 'tasks',
          uuid: uuid,
          updatedAt: row.updatedAt + 1,
          data: {'notes': 'Already on the server'},
        ),
      ]);
      await a.db.update((await a.named('Original'))!.copyWith(title: 'Sent'));
      server.beforePull = () async {
        server.beforePull = null;
        throw StateError('pull lost after receipt');
      };

      await a.round();
      expect(a.sync.error.value, isA<StateError>());
      expect(server.receivedEdits, hasLength(1));
      expect(await a.dirty(), 0);
      expect((await a.named('Sent'))!.notes, isEmpty);

      await a.db.close();
      await a.round();
      expect(a.sync.error.value, isNull);
      expect(server.receivedEdits, hasLength(1));
      expect((await a.named('Sent'))!.notes, 'Already on the server');
    },
  );

  test('a stale edit does not revive a remote tombstone', () async {
    await a.db.update((await a.named('Original'))!.copyWith(title: 'Offline'));
    await b.db.delete((await b.named('Original'))!.id!);
    await b.round();
    await a.round();
    expect(server.dataOf('tasks', uuid), isNull);
    expect(await a.named('Offline'), isNull);
    expect(await a.dirty(), 0);
  });

  test(
    'a rejected edit cannot borrow a tombstone after a failed pull',
    () async {
      await a.db.update(
        (await a.named('Original'))!.copyWith(title: 'Offline'),
      );
      await b.db.delete((await b.named('Original'))!.id!);
      await b.round();

      server.beforePull = () async {
        server.beforePull = null;
        throw StateError('pull lost after rejected receipt');
      };
      await a.round();
      expect(a.sync.error.value, isA<StateError>());
      expect(await a.named('Offline'), isNotNull);
      final rejected = server.receivedEdits.last;

      await a.db.close();
      await a.db.update(
        (await a.named('Offline'))!.copyWith(notes: 'Later edit'),
      );
      await a.round();

      final row = (await server.pull(
        0,
        500,
      )).singleWhere((r) => r.uuid == uuid);
      expect(row.deleted, isTrue);
      expect(row.data, isNull);
      expect(server.receivedEdits.last.id, isNot(rejected.id));
      expect(server.receivedEdits.last.base, rejected.base);
      expect(await a.named('Offline'), isNull);
      expect(await a.dirty(), 0);
      expect(a.sync.error.value, isNull);
    },
  );

  test('undo of an in-flight deletion restores against its receipt', () async {
    final raw = await a.raw;
    final original = (await raw.query(
      'tasks',
      where: 'id = ?',
      whereArgs: [id],
    )).single;
    await a.db.delete(id);
    server.afterEdits = () async {
      server.afterEdits = null;
      await raw.insert('tasks', original);
    };
    await a.round();
    expect(await a.named('Original'), isNotNull);
    expect(await a.dirty(), 1);
    await a.round();
    await b.round();
    expect(await b.named('Original'), isNotNull);
    expect(await a.dirty(), 0);
  });

  test(
    'undo uses the acknowledged local tombstone even if its pull failed',
    () async {
      final raw = await a.raw;
      final original = (await raw.query(
        'tasks',
        where: 'id = ?',
        whereArgs: [id],
      )).single;
      await a.db.delete(id);
      server.beforePull = () async {
        server.beforePull = null;
        throw StateError('pull lost after accepting the deletion');
      };
      await a.round();
      expect(a.sync.error.value, isA<StateError>());
      final deleted = (await server.pull(
        0,
        500,
      )).singleWhere((r) => r.uuid == uuid);
      expect(deleted.deleted, isTrue);

      await a.db.close();
      await (await a.raw).insert('tasks', original);
      await a.round();
      await b.round();

      final undo = server.receivedEdits.last;
      expect(undo.base, deleted.seq);
      expect(undo.fields['title'], 'Original');
      expect(server.dataOf('tasks', uuid)?['title'], 'Original');
      expect(await b.named('Original'), isNotNull);
      expect(await a.dirty(), 0);
      expect(a.sync.error.value, isNull);
    },
  );

  test('a patch can name a parent created in the same round', () async {
    final parent = await a.add('Parent');
    final original = (await a.named('Original'))!;
    await a.db.update(original.copyWith(parentId: parent.id));
    await a.round();
    await b.round();
    expect(
      (await b.named('Original'))!.parentId,
      (await b.named('Parent'))!.id,
    );
    expect(server.receivedEdits.single.fields, {
      'parent_uuid': await a.uuidOf('tasks', parent.id!),
    });
  });

  test(
    'a v17 database replays clean task baselines without sending them',
    () async {
      final raw = await a.raw;
      await dropSyncWindows(raw);
      await dropCivilDateColumn(raw);
      await raw.execute('DROP TABLE task_revisions');
      await raw.execute('ALTER TABLE tasks DROP COLUMN tick_mark');
      await raw.execute('DROP TABLE task_tick_outbox');
      await raw.execute('DROP TABLE sync_rejected');
      await raw.execute('DROP TRIGGER sync_task_reparented');
      await raw.execute('DROP TRIGGER sync_task_removed');
      await raw.execute('DROP TABLE sync_task_parents');
      await raw.execute('PRAGMA user_version = 17');
      await a.db.close();

      await a.round();
      expect(await a.named('Original'), isNotNull);
      expect(server.receivedEdits, isEmpty);
      await a.db.update(
        (await a.named('Original'))!.copyWith(title: 'Migrated'),
      );
      await a.round();
      expect(server.receivedEdits.single.fields, {'title': 'Migrated'});
    },
  );

  test(
    'the same device can fix a quarantined receipt after reopening',
    () async {
      final original = (await a.named('Original'))!;
      final row = (await server.pull(
        0,
        500,
      )).singleWhere((r) => r.uuid == uuid);
      await server.push([
        SyncRow(
          table: 'tasks',
          uuid: uuid,
          updatedAt: row.updatedAt + 1,
          data: {'priority': 'urgent'},
        ),
      ]);
      await a.db.update(original.copyWith(title: 'Sent'));
      server.afterEdits = () async {
        server.afterEdits = null;
        await a.db.update(
          (await a.named('Sent'))!.copyWith(priority: Priority.high),
        );
      };

      await a.round();
      final pending = server.receivedEdits.single;
      final raw = await a.raw;
      final saved = (await raw.query('sync_rejected')).single;
      expect(saved['account'], server.keyFor('me'));
      expect(saved['uuid'], uuid);
      expect(saved['reason'], 'invalidPayload');
      expect(saved['payload'], contains('"priority":"urgent"'));
      expect(a.sync.error.value, isA<SyncPartial>());
      expect(await a.dirty(), 1);
      expect((await a.named('Sent'))!.priority, Priority.high);

      await a.db.close();
      await a.round();
      await a.round();
      expect(a.sync.error.value, isNull);
      expect(server.receivedEdits, hasLength(2));
      expect(server.receivedEdits.last.id, isNot(pending.id));
      expect(server.receivedEdits.last.fields, {
        'priority': Priority.high.index,
      });
      expect(server.dataOf('tasks', uuid)?['priority'], Priority.high.index);
      expect(await (await a.raw).query('sync_rejected'), isEmpty);
      expect((await a.named('Sent'))!.priority, Priority.high);
      expect(await a.dirty(), 0);
    },
  );

  test(
    'v18 pending links survive revision receipts and later recovery',
    () async {
      const parentUuid = '10000000-0000-4000-8000-000000000008';
      final row = (await server.pull(
        0,
        500,
      )).singleWhere((r) => r.uuid == uuid);
      await server.push([
        SyncRow(
          table: 'tasks',
          uuid: uuid,
          updatedAt: row.updatedAt + 1,
          data: {'parent_uuid': parentUuid},
        ),
        const SyncRow(
          table: 'tasks',
          uuid: parentUuid,
          data: {'title': 'Parent', 'created_at': 13, 'priority': 'urgent'},
          updatedAt: 13,
        ),
      ]);
      await a.round();
      expect(a.sync.error.value, isA<SyncPartial>());
      final raw = await a.raw;
      final owner = server.keyFor('me');
      expect((await raw.query('sync_task_parents')).single, {
        'account': owner,
        'child_uuid': uuid,
        'parent_uuid': parentUuid,
      });
      await raw.update('sync_rejected', {'attempted_schema': 18});
      await dropSyncWindows(raw);
      await dropCivilDateColumn(raw);
      await raw.execute('DROP TABLE task_revisions');
      await raw.execute('ALTER TABLE tasks DROP COLUMN tick_mark');
      await raw.execute('DROP TABLE task_tick_outbox');
      await raw.execute('PRAGMA user_version = 18');
      await a.db.close();

      await a.round();
      expect(a.sync.error.value, isA<SyncPartial>());
      expect((await a.named('Original'))!.parentId, isNull);
      await a.db.update(
        (await a.named('Original'))!.copyWith(notes: 'Waiting'),
      );
      await a.round();

      expect(server.receivedEdits.single.fields, {'notes': 'Waiting'});
      expect(server.dataOf('tasks', uuid)?['parent_uuid'], parentUuid);
      expect(
        (await (await a.raw).query('sync_rejected')).single['account'],
        owner,
      );
      expect(
        (await (await a.raw).query('sync_task_parents')).single['account'],
        owner,
      );

      await server.push([
        const SyncRow(
          table: 'tasks',
          uuid: parentUuid,
          data: {'priority': 0},
          updatedAt: 14,
        ),
      ]);
      await a.round();
      final child = (await a.named('Original'))!;
      expect(child.parentId, (await a.named('Parent'))!.id);
      expect(child.notes, 'Waiting');
      expect(await (await a.raw).query('sync_task_parents'), isEmpty);
      expect(await (await a.raw).query('sync_rejected'), isEmpty);
      expect(a.sync.error.value, isNull);
    },
  );

  test('a slower legacy write still follows a revision edit', () async {
    const slowUuid = '10000000-0000-4000-8000-000000000009';
    await server.push([
      const SyncRow(
        table: 'tasks',
        uuid: slowUuid,
        updatedAt: 1000,
        data: {'title': 'Slow device', 'created_at': 1000},
      ),
    ]);
    await a.round();
    await b.round();
    final task = (await a.named('Slow device'))!;
    await a.db.update(task.copyWith(title: 'New title'));
    await a.round();

    final patched = (await server.pull(
      0,
      500,
    )).singleWhere((r) => r.uuid == slowUuid);
    expect(patched.updatedAt, 1001);
    expect(await b.sync.store.holds(patched), isFalse);
    await b.round();
    expect(await b.named('New title'), isNotNull);

    await server.push([
      const SyncRow(
        table: 'tasks',
        uuid: slowUuid,
        updatedAt: 2000,
        data: {'notes': 'Legacy edit after reading revision'},
      ),
    ]);
    await a.round();
    final finalTask = (await a.named('New title'))!;
    expect(finalTask.notes, 'Legacy edit after reading revision');
  });

  test('an older server accepts the legacy fallback', () async {
    server.revisioned = false;
    await a.db.update((await a.named('Original'))!.copyWith(title: 'Legacy'));
    await a.round();
    await b.round();
    expect(await b.named('Legacy'), isNotNull);
    expect(await a.dirty(), 0);

    server.revisioned = true;
    await a.db.update(
      (await a.named('Legacy'))!.copyWith(notes: 'After upgrade'),
    );
    await a.round();
    expect(server.receivedEdits.single.fields, {'notes': 'After upgrade'});
    expect(server.dataOf('tasks', uuid)!['title'], 'Legacy');
  });
}
