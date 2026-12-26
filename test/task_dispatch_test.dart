import 'dart:async';
import 'dart:convert';

import 'package:caldo/db/database.dart';
import 'package:caldo/db/sync_store.dart';
import 'package:caldo/db/task_dispatch.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/services/sync.dart';
import 'package:caldo/services/task_dispatch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase/supabase.dart';

import 'support/fake_server.dart';
import 'support/test_db.dart';

const _owner = '["http://localhost:54321","me"]';

void main() {
  setUpAll(initTestDatabase);
  setUp(resetTestDatabase);

  final db = AppDatabase.instance;
  final delivery = TaskDispatchDelivery(db);

  Future<Task> task() => db.insert(
    const Task(
      listId: 1,
      title: 'Send this',
      notes: 'Initial notes',
      createdAt: 1,
    ),
  );

  Future<TaskDispatch> queue(Task selected, String chat) =>
      db.queueTaskDispatch(
        owner: _owner,
        selected: selected,
        label: 'Codex',
        chat: {'id': chat, 'preface': 'Please report back', 'state': 'waiting'},
      );

  test('fresh v26 creates dispatch and pull bookkeeping', () async {
    final selected = await task();
    expect((await queue(selected, 'fresh')).id, 'fresh');
    final raw = await db.database;
    expect(await raw.getVersion(), 26);
    expect(await raw.query('sync_pull_rows'), isEmpty);
    expect(await raw.query('sync_row_links'), isEmpty);
    expect(AppDatabase.backupSchema, 22);
  });

  test('upgrading v22 keeps the outbox outside portable backups', () async {
    final selected = await task();
    final previous = await db.database;
    await dropSyncWindows(previous);
    await previous.execute('DROP TABLE task_agent_outbox');
    await previous.execute('PRAGMA user_version = 22');
    await db.close();
    expect((await queue(selected, 'pending')).task, isNotEmpty);
    expect(
      (await (await db.database).rawQuery(
        'PRAGMA user_version',
      )).single['user_version'],
      AppDatabase.schema,
    );
    expect(await (await db.database).query('sync_pull_rows'), isEmpty);
    final backup = await db.dump();
    expect(backup.keys, isNot(contains('task_agent_outbox')));
    expect(backup.keys, isNot(contains('sync_pull_rows')));
    expect(backup['tasks']!.single['title'], 'Send this');
  });

  test(
    'upgrading v23 preserves queued dispatches and the applied cursor',
    () async {
      final selected = await task();
      final pending = await queue(selected, 'pending-v23');
      final previous = await db.database;
      await dropSyncWindows(previous);
      await previous.update('sync_state', {'account': _owner, 'cursor': 47});
      await previous.setVersion(23);
      await db.close();

      final raw = await db.database;
      expect(await raw.getVersion(), 26);
      expect((await db.taskDispatches(_owner)).single.toRow(), pending.toRow());
      expect(await SyncStore(db).state(), (_owner, 47));
      expect(await raw.query('sync_pull_rows'), isEmpty);
      expect(await raw.query('sync_row_links'), isEmpty);
      expect((await queue(selected, 'replacement')).id, pending.id);
    },
  );

  test(
    'an unfinished row pass leaves the task dispatch available for retry',
    () async {
      final selected = await task();
      final pending = await queue(selected, 'send-after-sync');
      final cloud = FakeServer(address: 'http://localhost:54321');
      final sync = Sync(
        SyncStore(db),
        server: cloud,
        pushSize: 1,
        pagesPerRun: 1,
      );
      addTearDown(sync.drain);
      var requests = 0;
      final client = SupabaseClient(
        cloud.address,
        'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          expect(request.url.pathSegments.last, 'dispatch_task_chat');
          expect(cloud.dataOf('tasks', pending.task), isNotNull);
          requests++;
          return http.Response(
            jsonEncode(pending.chat),
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(client.dispose);
      await _recoverSession(client);
      final delivery = TaskDispatchDelivery(
        db,
        sync: sync,
        client: () => client,
      );
      final scope = delivery.scope!;

      await expectLater(delivery.deliver(pending, scope), throwsStateError);
      expect(sync.hasMore, isTrue);
      expect(requests, 0);
      expect((await db.taskDispatches(_owner)).single.id, pending.id);

      for (var i = 0; i < 10 && sync.hasMore; i++) {
        await sync.run();
      }
      expect(sync.hasMore, isFalse);
      expect(await delivery.deliver(pending, scope), pending.chat);
      expect(requests, 1);
      expect(await db.taskDispatches(_owner), isEmpty);
    },
  );

  test(
    'duplicate submission and a lost reply keep the same chat after restart',
    () async {
      final selected = await task();
      final pending = await queue(selected, 'original');
      expect((await queue(selected, 'duplicate')).id, 'original');
      final cloud = <String, Map<String, dynamic>>{};
      final asked = <String>[];
      Future<Map<String, dynamic>?> send(TaskDispatch dispatch) async {
        asked.add(dispatch.id);
        final row = cloud.putIfAbsent(dispatch.id, () => {...dispatch.chat});
        if (asked.length == 1) throw StateError('The create reply was lost.');
        return row;
      }

      await expectLater(
        delivery.send(pending, sync: () async {}, publish: send),
        throwsStateError,
      );
      await db.close();
      final held = (await db.taskDispatches(_owner)).single;
      expect(held.chat['preface'], 'Please report back');
      expect(await db.taskDispatches('different account'), isEmpty);
      expect(
        await delivery.send(held, sync: () async {}, publish: send),
        cloud['original'],
      );
      expect(asked, ['original', 'original']);
      expect(cloud.length, 1);
      expect(await db.taskDispatches(_owner), isEmpty);
      expect((await db.getTask(selected.id!))!.notes, 'Initial notes');
    },
  );

  for (final deletion in [false, true]) {
    test(
      '${deletion ? 'deleted' : 'completed'} while waiting cancels dispatch',
      () async {
        final selected = await task();
        final pending = await queue(selected, 'pending');
        await delivery.send(
          pending,
          sync: () async {
            if (deletion) {
              await db.delete(selected.id!);
            } else {
              await db.complete(selected, 1234);
            }
          },
          publish: (request) async {
            expect(request.cancelled, isTrue);
            expect(request.removeChat, isFalse);
            expect(request.id, pending.id);
            return null;
          },
        );
        expect(await db.taskDispatches(_owner), isEmpty);
        if (!deletion) {
          expect((await db.getTask(selected.id!))!.done, isTrue);
          expect(await db.getCompletions(0), hasLength(1));
        }
      },
    );
  }

  test(
    'a cancelled create receipt still leaves the durable removal pending',
    () async {
      final pending = await queue(await task(), 'pending');
      final sending = Completer<void>();
      final response = Completer<void>();
      final send = delivery.send(
        pending,
        sync: () async {},
        publish: (request) async {
          sending.complete();
          await response.future;
          return {...request.chat};
        },
      );
      await sending.future;
      await db.cancelTaskDispatch(_owner, pending.id, removeChat: true);
      response.complete();
      await send;
      await db.close();
      final cancel = (await db.taskDispatches(_owner)).single;
      expect(cancel.cancelled, isTrue);
      expect(cancel.removeChat, isTrue);
      await delivery.send(
        cancel,
        sync: () async =>
            fail('An explicit cancellation does not need task sync'),
        publish: (request) async {
          expect(request.id, pending.id);
          expect(request.removeChat, isTrue);
          return null;
        },
      );
      expect(await db.taskDispatches(_owner), isEmpty);
    },
  );

  test(
    'a completion during acceptance queues a durable cancellation',
    () async {
      final selected = await task();
      final pending = await queue(selected, 'pending');
      await delivery.send(
        pending,
        sync: () async {},
        publish: (request) async {
          expect(request.cancelled, isFalse);
          await db.complete(selected, 1234);
          return {...request.chat};
        },
      );
      await db.close();
      final cancel = (await db.taskDispatches(_owner)).single;
      expect(cancel.id, pending.id);
      expect(cancel.cancelled, isTrue);
      expect(cancel.removeChat, isFalse);
    },
  );

  test('a pulled reopen does not cancel its own lost dispatch reply', () async {
    final selected = (await db.complete(await task(), 1234))!;
    final pending = await queue(selected, 'pending');
    expect(pending.reopenMark, isNotNull);
    await expectLater(
      delivery.send(
        pending,
        sync: () async {},
        publish: (_) async => throw StateError('The reopen reply was lost.'),
      ),
      throwsStateError,
    );
    await db.close();
    await delivery.send(
      pending,
      sync: () async {
        await db.update(
          selected
              .toStage(Stage.inProgress, 1235)
              .copyWith(tickMark: pending.reopenMark),
        );
      },
      publish: (request) async {
        expect(request.cancelled, isFalse);
        expect(request.id, pending.id);
        return {...request.chat};
      },
    );
    expect(await db.taskDispatches(_owner), isEmpty);
  });

  test('a task edit stays intact while the outbox is retried', () async {
    final selected = await task();
    final pending = await queue(selected, 'pending');
    await delivery.send(
      pending,
      sync: () => db.update(selected.copyWith(notes: 'New notes')),
      publish: (request) async {
        expect(request.cancelled, isFalse);
        expect((await db.getTask(selected.id!))!.notes, 'New notes');
        return {...request.chat};
      },
    );
  });

  for (final rejection in [null, '22023', 'PGRST202']) {
    test(
      switch (rejection) {
        '22023' =>
          'a permanent destination refusal allows a replacement assignment',
        'PGRST202' =>
          'an older server keeps the same dispatch available for retry',
        _ => 'opens the actual task chat before the server replies',
      },
      () async {
        final selected = await task();
        final requested = Completer<Map<String, dynamic>>();
        final answer = Completer<void>();
        final sent = <String>[];
        final client = SupabaseClient(
          'http://localhost:54321',
          'test-key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            expect(request.url.pathSegments.last, 'dispatch_task_chat');
            final data = jsonDecode(request.body) as Map<String, dynamic>;
            final destination = data['p_chat']['worker_id'] as String;
            sent.add(destination);
            if (!requested.isCompleted) requested.complete(data);
            await answer.future;
            if (rejection != null && sent.length == 1) {
              return http.Response(
                jsonEncode({
                  'code': rejection,
                  'message': rejection == '22023'
                      ? 'worker is unavailable'
                      : 'Missing RPC',
                }),
                rejection == '22023' ? 400 : 404,
                request: request,
                headers: {'content-type': 'application/json'},
              );
            }
            final row = <String, dynamic>{
              ...(data['p_chat'] as Map<String, dynamic>),
              'state': 'new',
              'created_at': '2026-12-19T12:00:00Z',
              'updated_at': '2026-12-19T12:00:00Z',
            };
            return http.Response(
              jsonEncode(row),
              200,
              request: request,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        await _recoverSession(client);
        final server = FakeServer();
        Sync.instance.bind(server);
        final agents = Agents.instance..clientForTest = client;
        addTearDown(() async {
          if (!answer.isCompleted) answer.complete();
          await Sync.instance.drain();
          agents.clientForTest = null;
          await client.dispose();
        });
        final chat = await agents.start(
          worker: 'stand-in',
          agent: 'codex',
          selectedTask: selected,
          taskAgentLabel: 'Codex',
          preface: 'From the task owner',
        );
        expect(agents.chat(chat.id)?.preface, 'From the task owner');
        final data = await requested.future;
        expect(data['p_chat']['id'], chat.id);
        expect(data['p_chat']['task_uuid'], await db.taskUuid(selected.id!));
        expect(
          (await db.taskDispatches(server.keyFor('me'))).single.id,
          chat.id,
        );
        // Again while the pending operation is running awaits that same request.
        final finished = agents.again(chat.id);
        answer.complete();
        if (rejection == '22023') {
          await expectLater(finished, throwsStateError);
          expect(agents.chat(chat.id)?.state, ChatState.failed);
          expect(agents.canStartAgain(chat.id), isFalse);
          await db.close();
          final failed = (await db.taskDispatches(server.keyFor('me'))).single;
          expect(failed.id, chat.id);
          expect(failed.failure, 'worker is unavailable');
          final replacement = await agents.start(
            worker: 'replacement',
            agent: 'codex',
            selectedTask: selected,
            taskAgentLabel: 'Codex',
          );
          expect(replacement.id, isNot(chat.id));
          await agents.again(replacement.id);
          expect(sent, ['stand-in', 'replacement']);
          expect(agents.chat(chat.id)?.state, ChatState.failed);
          await agents.remove(chat.id);
          expect(agents.chat(chat.id), isNull);
          expect(await db.taskDispatches(server.keyFor('me')), isEmpty);
        } else if (rejection == 'PGRST202') {
          await expectLater(finished, throwsA(isA<PostgrestException>()));
          expect(agents.canStartAgain(chat.id), isTrue);
          final pending = (await db.taskDispatches(server.keyFor('me'))).single;
          expect(pending.id, chat.id);
          expect(pending.failure, isNull);
          await agents.again(chat.id);
          expect(sent, ['stand-in', 'stand-in']);
          expect(await db.taskDispatches(server.keyFor('me')), isEmpty);
        } else {
          await finished;
          expect(await db.taskDispatches(server.keyFor('me')), isEmpty);
        }
      },
    );
  }
}

Future<void> _recoverSession(SupabaseClient client) async {
  String encode(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  final user = {
    'id': 'me',
    'aud': 'authenticated',
    'app_metadata': <String, dynamic>{},
    'user_metadata': <String, dynamic>{},
    'created_at': '2026-12-19T12:00:00Z',
  };
  final token =
      '${encode({'alg': 'HS256'})}.${encode({'exp': DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000, 'sub': 'me'})}.c2ln';
  await client.auth.recoverSession(
    jsonEncode({
      'access_token': token,
      'token_type': 'bearer',
      'refresh_token': 'token',
      'expires_in': 3600,
      'user': user,
    }),
  );
}
