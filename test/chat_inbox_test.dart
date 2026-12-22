import 'dart:convert';
import 'dart:io';

import 'package:caldo/mcp/agents.dart';
import 'package:caldo/mcp/book.dart';
import 'package:caldo/mcp/chat_inbox.dart';
import 'package:caldo/mcp/chat_tools.dart';
import 'package:caldo/mcp/remote.dart';
import 'package:caldo/mcp/scoped_worker.dart';
import 'package:caldo/mcp/talk.dart';
import 'package:caldo/mcp/terminal.dart';
import 'package:caldo/mcp/task_lookup.dart';
import 'package:caldo/mcp/worker.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/services/chat_list_source.dart';
import 'package:caldo_chat/caldo_chat.dart' show ChatInput;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

import 'support/fake_remote.dart';
import 'support/fake_server.dart';

const _chat = 'dddddddd-dddd-4ddd-8ddd-ddddddddddd1';
const _worker = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

const _oneTurn = r'''
reply() {
  id=${1#*\"id\":}
  printf '{"id":%s,"result":%s}\n' "${id%%,*}" "$2"
}
IFS= read -r initialize
reply "$initialize" '{}'
IFS= read -r initialized
IFS= read -r thread
reply "$thread" '{"thread":{"id":"inbox-thread"}}'
IFS= read -r turn
printf '%s' "$turn" > accepted
reply "$turn" '{"turn":{"id":"turn-1"}}'
IFS= read -r unused
''';

class _InboxServer {
  _InboxServer({bool started = false, this.legacy = false}) {
    row['delivery_started'] = started;
  }

  final row = <String, Object?>{
    'id': 42,
    'chat_id': _chat,
    'key': 'send-42',
    'kind': 'line',
    'data': 'Tell me the time.',
  };
  final bool legacy;
  final events = <String>[];
  final sent = <Map<String, dynamic>>[];
  final chatSelects = <String>[];
  bool lacksExcerpt = false;
  String? issue;
  bool pending = true;
  ({int id, String key})? startupStop;
  bool loseAcknowledgement = false;
  Map<String, Object?>? chatRow;
  String? chatNote;
  Future<void> Function()? atAcknowledgement;
  http.Response Function(http.Request)? download;

  late final client = SupabaseClient(
    'http://localhost:54321',
    'test-key',
    authOptions: const AuthClientOptions(autoRefreshToken: false),
    realtimeClientOptions: const RealtimeClientOptions(
      timeout: Duration(milliseconds: 100),
    ),
    httpClient: MockClient((request) async {
      if (request.url.path.startsWith('/storage/v1/object/') &&
          request.method == 'GET' &&
          download != null) {
        return download!(request);
      }
      final method = request.url.pathSegments.last;
      http.Response answer(Object? value) =>
          http.Response(jsonEncode(value), 200, request: request);
      switch (method) {
        case 'chat_inbox_open':
          if (legacy) {
            return http.Response(
              '{"code":"PGRST202","message":"Missing function"}',
              404,
              request: request,
            );
          }
          events.add('open');
          return answer(true);
        case 'chat_inbox_schedule':
          events.add('schedule');
          return answer({'next_at': null});
        case 'chat_inbox_claim':
          events.add('claim');
          return answer([if (pending) row]);
        case 'chat_inbox_begin':
          events.add('begin');
          row['delivery_started'] = true;
          return answer(true);
        case 'chat_inbox_finish':
          final args = jsonDecode(request.body) as Map;
          if (args['p_retry'] == true) {
            events.add('retry');
            return answer(true);
          }
          await atAcknowledgement?.call();
          events.add('finish');
          issue = args['p_issue'] as String?;
          if (loseAcknowledgement) {
            loseAcknowledgement = false;
            return http.Response(
              '{"message":"Lost acknowledgement."}',
              500,
              request: request,
            );
          }
          pending = false;
          return answer(true);
        case 'chat_later' when legacy:
          return answer([]);
        case 'chat_in' when request.method == 'POST':
          final input = jsonDecode(request.body) as Map<String, dynamic>;
          sent.add(input);
          row
            ..clear()
            ..addAll({
              'id': 42 + sent.length,
              if (!legacy) 'delivery_started': false,
              ...input,
            });
          pending = true;
          return http.Response('', 201, request: request);
        case 'chat_in' when request.url.queryParameters['kind'] == 'eq.stop':
          final data = request.url.queryParameters['data'];
          return answer([
            if (startupStop case (
              :final id,
              :final key,
            ) when data == 'eq.startup/$key')
              {'id': id},
          ]);
        case 'chat_in' when legacy && request.method == 'GET':
          return answer([if (pending) row]);
        case 'chat_in' when legacy && request.method == 'DELETE':
          pending = false;
          return http.Response('', 204, request: request);
        case 'chats':
          if (request.method == 'GET' &&
              request.url.queryParameters['state'] == 'eq.new') {
            events.add('scan openings');
            return answer([]);
          }
          if (request.method == 'GET' && chatRow != null) {
            final select = request.url.queryParameters['select'] ?? '';
            chatSelects.add(select);
            if (lacksExcerpt && select.contains('first_message_excerpt')) {
              return http.Response(
                '{"code":"42703","message":"column first_message_excerpt does not exist"}',
                400,
                request: request,
              );
            }
            return answer([chatRow]);
          }
          if (request.method == 'PATCH') {
            final row = jsonDecode(request.body) as Map;
            if (row['note'] case final String note) chatNote = note;
            if (row.containsKey('session') && row['session'] == null) {
              events.add('context cleared');
            }
          }
          return http.Response('', 204, request: request);
        case 'chat_out' when request.method == 'GET':
          return answer([]);
        case 'chat_items':
          if (request.method == 'GET') return answer([]);
          final body = jsonDecode(request.body);
          final rows = body is List ? body : [body];
          for (final item in rows.cast<Map>()) {
            if (item['id'] == 'usend-42') events.add('transcript');
            if (item['id'] == 'inbox:line:send-42') events.add('delivery note');
          }
      }
      return http.Response('', 204, request: request);
    }),
  );
}

class _Remote implements SupabaseRemote {
  _Remote(this.client);

  @override
  final SupabaseClient client;

  @override
  String? get userId => client.auth.currentUser?.id;

  @override
  Future<SupabaseClient> signedIn() async => client;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OpeningTalk extends Talk {
  int starts = 0;
  int closes = 0;
  final openings = <(String?, String)>[];

  _OpeningTalk(super.ask, super.sink, {required super.dir});

  @override
  Future<void> start({
    required String files,
    String? resume,
    bool fork = false,
  }) async => starts++;

  @override
  Future<void> say(
    String text, {
    String? id,
    List<Given> files = const [],
    Map? sender,
    String? before,
    Map<String, Object?>? shownAs,
    bool confirm = false,
  }) async => openings.add((id, text));

  @override
  Future<void> close() async => closes++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LaunchTmux extends Tmux {
  _LaunchTmux({required super.dir});

  int starts = 0;
  int stops = 0;

  @override
  Future<void> start(
    String chat,
    List<String> argv, {
    required String cwd,
    required int cols,
    required int rows,
  }) async => starts++;

  @override
  Future<void> kill(String chat) async => stops++;
}

void main() {
  for (final legacy in [false, true]) {
    test(
      'app and CLI enqueue rows the ${legacy ? 'legacy' : 'durable'} inbox reads',
      () async {
        final server = _InboxServer(legacy: legacy)..pending = false;
        final agents = Agents.instance..clientForTest = server.client;
        addTearDown(() async {
          agents.clientForTest = null;
          await server.client.dispose();
        });
        final desk = SupabaseChatDesk(_Remote(server.client));
        final delivered = <ChatCommand>[];
        final inbox = ChatInbox(
          _worker,
          apply: (command, begin) async {
            await begin();
            delivered.add(command);
          },
          report: (_, _) => fail('The worker can deliver both commands.'),
          log: (_) {},
        );

        await agents.line(_chat, 'From Flutter');
        expect((await inbox.read(server.client, {_chat})).more, isTrue);
        final appKey = server.sent.single['key'];
        expect(
          appKey,
          isA<String>().having((v) => v.isNotEmpty, 'present', isTrue),
        );
        expect(server.sent.single, {
          'chat_id': _chat,
          'kind': 'line',
          'key': appKey,
          'data': 'From Flutter',
        });

        const sender = {'chat': null, 'title': null, 'waits': false};
        const files = [
          {'name': 'note.txt', 'key': 'example'},
        ];
        await desk.send(
          const ChatInput(
            chat: _chat,
            kind: 'line',
            key: 'cli-dedup-key',
            data: 'From MCP',
            sender: sender,
            files: files,
          ),
        );
        expect((await inbox.read(server.client, {_chat})).more, isTrue);
        expect(server.sent.last, {
          'chat_id': _chat,
          'kind': 'line',
          'key': 'cli-dedup-key',
          'data': 'From MCP',
          'sender': sender,
          'files': files,
        });
        expect(delivered, [
          for (final (index, row) in server.sent.indexed)
            {'id': 43 + index, if (!legacy) 'delivery_started': false, ...row},
        ]);
        expect(server.pending, isFalse);
      },
    );
  }

  test('app and CLI lists retry old rows with their own projections', () async {
    final server = _InboxServer()
      ..lacksExcerpt = true
      ..chatRow = {
        'id': _chat,
        'agent': 'codex',
        'state': 'finished',
        'mode': 'chat',
        'prompt': 'Legacy opening',
        'updated_at': '2026-11-25T10:00:00Z',
      };
    addTearDown(server.client.dispose);
    final app = ChatListSource(server.client);
    final cli = SupabaseChatDesk(_Remote(server.client));

    final appRow = (await app.readHead()).recent.single;
    final cliRow = (await cli.chats()).single;
    expect(Chat.fromJson(appRow).prompt, cliRow['prompt']);
    expect(server.chatSelects, hasLength(4));
    expect(server.chatSelects[0], contains('first_message_excerpt'));
    expect(server.chatSelects[2], contains('first_message_excerpt'));
    expect(server.chatSelects[1], contains('chat_pulls'));
    expect(server.chatSelects[3], isNot(contains('chat_pulls')));
    expect(server.chatSelects[1], isNot(contains('first_message_excerpt')));
    expect(server.chatSelects[3], isNot(contains('first_message_excerpt')));
  });

  for (final revokedDuring in ['new', 'waiting']) {
    test(
      'revocation during $revokedDuring scan preserves openings for re-enrollment',
      () async {
        final dir = Directory.systemTemp.createTempSync('caldo_auto_revoked');
        addTearDown(() => dir.deleteSync(recursive: true));
        final tasks = FakeRemote(FakeServer());
        const task = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
        const parent = 'ffffffff-ffff-4fff-8fff-ffffffffffff';
        await tasks.push([
          const ServerRow(
            table: 'tasks',
            uuid: task,
            updatedAt: 1,
            data: {'title': 'Due task', 'parent_uuid': parent},
          ),
          const ServerRow(
            table: 'tasks',
            uuid: parent,
            updatedAt: 1,
            data: {'title': 'Parent task'},
          ),
        ]);
        final revision = (await tasks.pull(
          0,
          1000,
        )).singleWhere((row) => row.uuid == task).seq;
        final states = [
          if (revokedDuring == 'new') ...['new', 'new'],
          'waiting',
          'waiting',
        ];
        final rows = {
          for (final (index, state) in states.indexed)
            'dddddddd-dddd-4ddd-8ddd-ddddddddddd${index + 1}':
                <String, Object?>{
                  'id': 'dddddddd-dddd-4ddd-8ddd-ddddddddddd${index + 1}',
                  'worker_id': _worker,
                  'agent': 'shell',
                  'mode': 'chat',
                  'state': state,
                  'prompt': 'Old prompt.',
                  'preface': 'Open ${index + 1}.',
                  'task_uuid': task,
                },
        };
        final scans = <String>[];
        final claims = <String>[];
        final client = SupabaseClient(
          'http://localhost:54321',
          'test-key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            timeout: const Duration(milliseconds: 100),
            transport: (_, _) => throw StateError('Realtime unavailable'),
          ),
          httpClient: MockClient((request) async {
            final path = request.url.pathSegments.last;
            final query = request.url.queryParameters;
            final id = query['id']?.substring(3);
            final state = query['state']?.substring(3);
            http.Response answer(Object? value) =>
                http.Response(jsonEncode(value), 200, request: request);
            switch (path) {
              case 'chats' when request.method == 'GET':
                if (id != null) return answer([rows[id]!]);
                scans.add(state!);
                return answer([
                  for (final row in rows.values)
                    if (row['state'] == state) row,
                ]);
              case 'chats':
                final row = rows[id]!;
                if (state != null && state != row['state']) return answer(null);
                final change = jsonDecode(request.body) as Map<String, dynamic>;
                if (change['state'] == 'running') claims.add(id!);
                row.addAll(change);
                return answer(row);
              case 'claim_task_chat':
                final claim = jsonDecode(request.body) as Map;
                expect(
                  claim['p_task_revision'],
                  claim['p_from'] == 'waiting' ? revision : null,
                );
                return http.Response(
                  '{"code":"PGRST202","message":"Missing RPC"}',
                  404,
                  request: request,
                );
              case 'agent_allows':
              case 'chat_in':
              case 'chat_items':
                return answer([]);
              case 'chat_inbox_open':
                scans.add('inbox');
                return answer(true);
              case 'chat_inbox_schedule':
                return answer({'next_at': null});
              case 'chat_inbox_claim':
                return answer([]);
              default:
                fail('Unexpected worker request: $path');
            }
          }),
        );
        addTearDown(client.dispose);
        final checks = <String>[];
        final talks = <_OpeningTalk>[];
        final credentials = WorkerCredentialFile(dir.path);
        Worker watcher({required bool revokeOnWake}) {
          credentials.write(
            WorkerCredential(
              server: 'https://worker.example.invalid',
              account: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
              worker: _worker,
              token: (revokeOnWake ? 'c' : 'd') * 64,
            ),
          );
          final access = ScopedWorker(
            credentials.read()!,
            client: MockClient((request) async {
              expect(request.url.pathSegments.last, 'scoped_worker_chat');
              final id = (jsonDecode(request.body) as Map)['p_chat'] as String;
              checks.add(id);
              if (revokeOnWake && checks.length == 2) {
                return http.Response('{"code":"28000"}', 401);
              }
              return http.Response(
                jsonEncode([
                  {
                    'id': id,
                    'mode': rows[id]!['mode'],
                    'state': rows[id]!['state'],
                  },
                ]),
                200,
              );
            }),
          );
          addTearDown(access.close);
          return Worker(
            remote: _Remote(client),
            tasks: RemoteTaskLookup(tasks),
            scoped: access,
            tmux: Tmux(dir: dir.path),
            book: AgentBook(home: dir.path, config: dir.path),
            state: WorkerState(File('${dir.path}/worker.json'))..id = _worker,
            home: dir.path,
            log: (_) {},
            makeTalk: (_, ask, sink, dir, {given, promptFile}) {
              final talk = _OpeningTalk(ask, sink, dir: dir);
              talks.add(talk);
              return talk;
            },
          );
        }

        final revoked = watcher(revokeOnWake: true);
        await revoked.scanForTest();
        expect(revoked.scoped!.revoked, isTrue);
        expect(rows.values.map((row) => row['state']), states);
        expect(rows.values.every((row) => row['note'] == null), isTrue);
        expect(checks, [rows.keys.first, rows.keys.first]);
        expect(claims, isEmpty);
        expect(talks, isEmpty);
        final expectedScans = [
          'new',
          if (revokedDuring == 'waiting') 'waiting',
        ];
        expect(scans, expectedScans);
        await revoked.scanForTest();
        expect(scans, expectedScans);

        final enrolled = watcher(revokeOnWake: false);
        await enrolled.scanForTest();
        await enrolled.scanForTest();
        expect(claims, rows.keys);
        expect(talks.map((talk) => talk.starts), List.filled(rows.length, 1));
        for (final row in rows.values) {
          expect(row['prompt'], contains(row['preface'] as String));
          expect(row['prompt'], contains('Parent task'));
          expect(row['prompt'], contains('Due task'));
        }
        expect(talks.map((talk) => talk.openings.single), [
          for (final row in rows.values) ('uopening', row['prompt']),
        ]);
      },
    );
  }

  for (final olderServer in [false, true]) {
    test(
      'a task mode change prevents a scoped claim on the ${olderServer ? 'older server' : 'RPC'} path',
      () async {
        final dir = Directory.systemTemp.createTempSync('caldo_auto_task_mode');
        addTearDown(() => dir.deleteSync(recursive: true));
        final row = <String, Object?>{
          'id': _chat,
          'worker_id': _worker,
          'task_uuid': 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
          'agent': 'shell',
          'mode': 'chat',
          'state': 'new',
          'prompt': 'Open only after verification.',
        };
        var rpcClaims = 0;
        var fallbackClaims = 0;
        final client = SupabaseClient(
          'http://localhost:54321',
          'test-key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            http.Response answer(Object? value, [int status = 200]) =>
                http.Response(
                  jsonEncode(value),
                  status,
                  request: request,
                  headers: {'content-type': 'application/json'},
                );
            switch (request.url.pathSegments.last) {
              case 'chats' when request.method == 'GET':
                return answer([row]);
              case 'claim_task_chat':
                rpcClaims++;
                final params = jsonDecode(request.body) as Map;
                expect(params['p_mode'], 'chat');
                expect(params['p_from'], 'new');
                expect(row['mode'], 'terminal');
                return olderServer
                    ? answer({
                        'code': 'PGRST202',
                        'message': 'Missing RPC',
                      }, 404)
                    : answer(null);
              case 'chats':
                fallbackClaims++;
                expect(request.url.queryParameters['mode'], 'eq.chat');
                expect(request.url.queryParameters['state'], 'eq.new');
                return answer(null);
              case 'chat_inbox_open':
                return answer(true);
              case 'chat_inbox_schedule':
                return answer({'next_at': null});
              case 'chat_inbox_claim':
                return answer([]);
              default:
                fail('Unexpected worker request: ${request.url}');
            }
          }),
        );
        addTearDown(client.dispose);
        var checks = 0;
        final access = ScopedWorker(
          WorkerCredential(
            server: 'https://worker.example.invalid',
            account: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            worker: _worker,
            token: 'c' * 64,
          ),
          client: MockClient((request) async {
            expect(request.url.pathSegments.last, 'scoped_worker_chat');
            final payload = jsonEncode([
              {'id': _chat, 'mode': row['mode'], 'state': row['state']},
            ]);
            if (++checks == 2) row['mode'] = 'terminal';
            return http.Response(payload, 200);
          }),
        );
        addTearDown(access.close);
        final errors = <String>[];
        final worker = Worker(
          remote: _Remote(client),
          scoped: access,
          tmux: Tmux(dir: dir.path),
          book: AgentBook(home: dir.path, config: dir.path),
          state: WorkerState(File('${dir.path}/worker.json'))..id = _worker,
          home: dir.path,
          log: errors.add,
          makeTalk: (_, _, _, _, {given, promptFile}) =>
              fail('The replacement mode was not verified'),
        );

        await worker.scanForTest();
        expect(checks, 2);
        expect(rpcClaims, 1);
        expect(fallbackClaims, olderServer ? 1 : 0);
        expect(row['state'], 'new');
        expect(row['prompt'], 'Open only after verification.');
        expect(errors, isEmpty);
      },
    );
  }

  for (final (source, wakeFailure) in [
    ('new', 503),
    ('waiting', 503),
    ('new', 403),
  ]) {
    test(
      'automatic scoped start from $source handles HTTP $wakeFailure',
      () async {
        final dir = Directory.systemTemp.createTempSync('caldo_auto_start');
        addTearDown(() => dir.deleteSync(recursive: true));
        final row = <String, Object?>{
          'id': _chat,
          'worker_id': _worker,
          'agent': 'shell',
          'mode': 'chat',
          'state': source,
          'prompt': 'Open this once.',
        };
        final writes = <String>[];
        final client = SupabaseClient(
          'http://localhost:54321',
          'test-key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            final table = request.url.pathSegments.last;
            http.Response answer(Object? value) =>
                http.Response(jsonEncode(value), 200, request: request);
            if (const {
              'chat_items',
              'agent_allows',
              'chat_in',
            }.contains(table)) {
              return answer([]);
            }
            expect(table, 'chats');
            if (request.method == 'GET') return answer([row]);
            final filter = request.url.queryParameters;
            if (filter['state'] case final eligible?
                when eligible != 'eq.${row['state']}') {
              return answer([]);
            }
            final change = jsonDecode(request.body) as Map<String, dynamic>;
            if (change['state'] case final String state) writes.add(state);
            row.addAll(change);
            return filter.containsKey('select')
                ? answer(row)
                : http.Response('', 204, request: request);
          }),
        );
        addTearDown(client.dispose);
        var checks = 0;
        final access = ScopedWorker(
          WorkerCredential(
            server: 'https://worker.example.invalid',
            account: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            worker: _worker,
            token: 'c' * 64,
          ),
          client: MockClient((request) async {
            expect(request.url.pathSegments.last, 'scoped_worker_chat');
            if (++checks == 2) return http.Response('', wakeFailure);
            return http.Response(
              jsonEncode([
                {'id': _chat, 'mode': row['mode'], 'state': row['state']},
              ]),
              200,
            );
          }),
        );
        addTearDown(access.close);
        final talks = <_OpeningTalk>[];
        final worker = Worker(
          remote: _Remote(client),
          scoped: access,
          tmux: Tmux(dir: dir.path),
          book: AgentBook(home: dir.path, config: dir.path),
          state: WorkerState(File('${dir.path}/worker.json'))..id = _worker,
          home: dir.path,
          log: (_) {},
          makeTalk: (_, ask, sink, dir, {given, promptFile}) {
            final talk = _OpeningTalk(ask, sink, dir: dir);
            talks.add(talk);
            return talk;
          },
        );

        await worker.takeAskedForTest(_chat, source);
        expect(checks, 2);
        expect(talks, isEmpty);
        expect(row['prompt'], 'Open this once.');
        if (wakeFailure == 403) {
          expect(row['state'], 'failed');
          expect(row['note'], contains('HTTP 403'));
          expect(writes, ['failed']);
          return;
        }

        expect(row['state'], source);
        expect(writes, isEmpty);
        await worker.takeAskedForTest(_chat, source);
        await worker.takeAskedForTest(_chat, source);
        expect(row['state'], 'running');
        expect(writes, ['running']);
        expect(talks.single.starts, 1);
        expect(talks.single.openings, [('uopening', 'Open this once.')]);
      },
    );
  }

  for (final (code, failsOnWake, description, issue) in [
    (
      503,
      false,
      'a scoped status failure retries before restarting a chat',
      null,
    ),
    (
      503,
      true,
      'a failure rechecking status at wake still precedes handoff',
      null,
    ),
    (
      403,
      false,
      'a scoped status denial is reported before handoff',
      'HTTP 403',
    ),
    (
      200,
      false,
      'a changed chat mode is reported before handoff',
      'changed mode',
    ),
  ]) {
    test(description, () async {
      final dir = Directory.systemTemp.createTempSync('caldo_inbox_scoped');
      addTearDown(() => dir.deleteSync(recursive: true));
      final server = _InboxServer()
        ..row['kind'] = 'start'
        ..chatRow = {
          'id': _chat,
          'worker_id': _worker,
          'agent': 'shell',
          'mode': failsOnWake ? 'chat' : 'terminal',
        };
      addTearDown(server.client.dispose);
      var checks = 0;
      final access = ScopedWorker(
        WorkerCredential(
          server: 'https://worker.example.invalid',
          account: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
          worker: _worker,
          token: 'c' * 64,
        ),
        client: MockClient((request) async {
          expect(request.url.pathSegments.last, 'scoped_worker_chat');
          expect((jsonDecode(request.body) as Map)['p_chat'], _chat);
          final status = failsOnWake && checks++ == 0 ? 200 : code;
          final body = status == 200
              ? jsonEncode([
                  {'id': _chat, 'mode': 'chat', 'state': 'ended'},
                ])
              : '';
          return http.Response(body, status);
        }),
      );
      addTearDown(access.close);
      final worker = Worker(
        remote: _Remote(server.client),
        scoped: access,
        tmux: Tmux(dir: dir.path),
        book: AgentBook(home: dir.path, config: dir.path),
        state: WorkerState(File('${dir.path}/worker.json'))..id = _worker,
        home: dir.path,
        log: (_) {},
      );

      expect(await worker.readInboxForTest(), issue != null);
      if (failsOnWake) expect(checks, 2);
      expect(server.row['delivery_started'], isFalse);
      if (issue == null) {
        expect(server.events, ['open', 'schedule', 'claim', 'retry']);
        expect(server.pending, isTrue);
        expect(server.chatNote, isNull);
        return;
      }

      expect(server.events, ['open', 'schedule', 'claim', 'finish']);
      expect(server.pending, isFalse);
      expect(server.issue, contains(issue));
      expect(server.chatNote, server.issue);
      server.row.addAll({'id': 43, 'kind': 'stop', 'key': 'next'});
      server.pending = true;
      expect(await worker.readInboxForTest(), isTrue);
      expect(server.pending, isFalse);
      expect(server.issue, isNull);
    });
  }

  test(
    'a Stop received before a saved restart prevents process handoff',
    () async {
      final dir = Directory.systemTemp.createTempSync('caldo_stop_start');
      addTearDown(() => dir.deleteSync(recursive: true));
      final server = _InboxServer()
        ..row['kind'] = 'start'
        ..startupStop = (id: 41, key: 'send-42')
        ..chatRow = {
          'id': _chat,
          'worker_id': _worker,
          'agent': 'shell',
          'mode': 'chat',
          'state': 'ended',
        };
      addTearDown(server.client.dispose);
      final worker = Worker(
        remote: _Remote(server.client),
        tmux: Tmux(dir: dir.path),
        book: AgentBook(home: dir.path, config: dir.path),
        state: WorkerState(File('${dir.path}/worker.json'))..id = _worker,
        home: dir.path,
        log: (_) {},
        makeTalk: (_, _, _, _, {given, promptFile}) =>
            fail('A stopped restart must not launch its program'),
      );
      expect(await worker.readInboxForTest(), isTrue);
      expect(server.events, ['open', 'schedule', 'claim', 'finish']);
      expect(server.issue, isNull);
    },
  );

  for (final (mode, stopData) in [
    ('chat', 'startup/restart-b'),
    ('chat', null),
    ('terminal', 'startup/restart-b'),
    ('terminal', null),
  ]) {
    test(
      'a late Stop for restart A leaves restart B running in $mode (Stop B: $stopData)',
      () async {
        final dir = Directory.systemTemp.createTempSync('caldo_stop_restart');
        addTearDown(() => dir.deleteSync(recursive: true));
        final server = _InboxServer()
          ..startupStop = (id: 41, key: 'restart-a')
          ..chatRow = {
            'id': _chat,
            'worker_id': _worker,
            'agent': 'shell',
            'mode': mode,
            'state': 'ended',
            'permission': 'full',
          };
        addTearDown(server.client.dispose);
        final checkpoint = File('${dir.path}/worker.json');
        final talks = <_OpeningTalk>[];
        final tmux = _LaunchTmux(dir: dir.path);
        final worker = Worker(
          remote: _Remote(server.client),
          tmux: tmux,
          book: AgentBook(home: dir.path, config: dir.path),
          state: WorkerState(checkpoint)..id = _worker,
          home: dir.path,
          log: (_) {},
          makeTalk: (_, ask, sink, dir, {given, promptFile}) {
            final talk = _OpeningTalk(ask, sink, dir: dir);
            talks.add(talk);
            return talk;
          },
        );
        Future<void> deliver(
          int id,
          String kind,
          String key, {
          String? data,
        }) async {
          server.row
            ..clear()
            ..addAll({
              'id': id,
              'chat_id': _chat,
              'kind': kind,
              'key': key,
              'data': data,
              'delivery_started': false,
            });
          server.pending = true;
          expect(await worker.readInboxForTest(), isTrue);
          expect(server.pending, isFalse);
          expect(server.issue, isNull);
        }

        await deliver(42, 'start', 'restart-a');
        expect(talks, isEmpty);
        expect(tmux.starts, 0);
        // A's startup marker is still saved when the other device restarts B.
        await deliver(43, 'start', 'restart-b');
        expect(WorkerState(checkpoint).startKeys[_chat], 'restart-b');
        expect(talks.length, mode == 'chat' ? 1 : 0);
        expect(tmux.starts, mode == 'terminal' ? 1 : 0);
        final begins = server.events.where((event) => event == 'begin').length;

        await deliver(44, 'stop', 'stop-a', data: 'startup/restart-a');
        expect(server.events.where((event) => event == 'begin').length, begins);
        expect(talks.firstOrNull?.closes ?? 0, 0);
        expect(tmux.stops, 0);

        await deliver(45, 'stop', 'stop-b', data: stopData);
        expect(
          server.events.where((event) => event == 'begin').length,
          begins + 1,
        );
        expect(talks.firstOrNull?.closes ?? 0, mode == 'chat' ? 1 : 0);
        expect(tmux.stops, mode == 'terminal' ? 1 : 0);
      },
    );
  }

  test('an error before handoff retries the same command', () async {
    final server = _InboxServer();
    addTearDown(server.client.dispose);
    final applied = <Object?>[];
    var fails = true;
    final inbox = ChatInbox(
      _worker,
      apply: (command, begin) async {
        applied.add(command['id']);
        if (fails) throw StateError('The program could not be opened yet.');
        await begin();
      },
      report: (_, _) => fail('A safe retry should need no warning.'),
      log: (_) {},
    );

    expect((await inbox.read(server.client, {_chat})).more, isFalse);
    expect(server.events, ['open', 'schedule', 'claim', 'retry']);
    fails = false;
    expect((await inbox.read(server.client, {_chat})).more, isTrue);
    expect(applied, [42, 42]);
    expect(server.events, [
      'open',
      'schedule',
      'claim',
      'retry',
      'schedule',
      'claim',
      'begin',
      'finish',
    ]);
  });

  test('a lost acknowledgement only repeats the acknowledgement', () async {
    final server = _InboxServer()..loseAcknowledgement = true;
    addTearDown(server.client.dispose);
    var sent = 0;
    final inbox = ChatInbox(
      _worker,
      apply: (_, begin) async {
        await begin();
        sent++;
      },
      report: (_, _) => fail('The worker still knows delivery succeeded.'),
      log: (_) {},
    );
    await expectLater(
      inbox.read(server.client, {_chat}),
      throwsA(isA<PostgrestException>()),
    );
    await inbox.read(server.client, {_chat});
    expect(sent, 1);
    expect(server.events.where((event) => event == 'finish'), hasLength(2));
    expect(server.pending, isFalse);
  });

  test('a restarted worker reports a possibly delivered command', () async {
    final server = _InboxServer(started: true);
    addTearDown(server.client.dispose);
    final reported = <String>[];
    final inbox = ChatInbox(
      _worker,
      apply: (_, _) => fail('The recovered command must not be sent again.'),
      report: (_, issue) async => reported.add(issue),
      log: (_) {},
    );
    await inbox.read(server.client, {_chat});
    expect(reported.single, contains('Delivery could not be confirmed'));
    expect(server.issue, reported.single);
    expect(server.events, ['open', 'schedule', 'claim', 'finish']);
  });

  test(
    'an older server keeps the promoted copy through an interrupted move',
    () async {
      final booking = {
        'id': 14,
        'chat_id': _chat,
        'key': 'booking',
        'data': 'Scheduled',
        'send_at': '2026-01-01T00:00:00Z',
      };
      Map<String, Object?>? copy;
      var booked = true;
      var failDelete = true;
      var copies = 0;
      final client = SupabaseClient(
        'http://localhost:54321',
        'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          final table = request.url.pathSegments.last;
          http.Response response(Object? value, [int code = 200]) =>
              http.Response(
                value == null ? '' : jsonEncode(value),
                code,
                request: request,
              );
          if (table == 'chat_inbox_open') {
            return response({
              'code': 'PGRST202',
              'message': 'Missing function',
            }, 404);
          }
          if (table == 'chat_later') {
            if (request.method == 'GET') return response([if (booked) booking]);
            if (failDelete) {
              failDelete = false;
              return response({'message': 'Booking deletion lost.'}, 500);
            }
            booked = false;
            return response([
              {'id': 14},
            ]);
          }
          if (table == 'chat_in') {
            if (request.method == 'GET') return response([?copy]);
            if (request.method == 'POST') {
              copies++;
              copy = {
                ...(jsonDecode(request.body) as Map).cast<String, Object?>(),
                'id': 42,
              };
              return response({'id': 42}, 201);
            }
            copy = null;
            return response(null, 204);
          }
          return response({'message': 'Unexpected request'}, 500);
        }),
      );
      addTearDown(client.dispose);
      final delivered = <Object?>[];
      ChatInbox reader() => ChatInbox(
        _worker,
        apply: (command, begin) async {
          await begin();
          delivered.add(command['key']);
        },
        report: (_, _) => fail('The worker stopped before handoff.'),
        log: (_) {},
      );

      await expectLater(
        reader().read(client, {_chat}),
        throwsA(isA<PostgrestException>()),
      );
      expect(delivered, isEmpty);
      await reader().read(client, {_chat});
      expect(delivered, ['booking']);
      expect(copies, 1);
      expect(booked, isFalse);
      expect(copy, isNull);
    },
  );

  for (final MapEntry(key: failure, value: description) in {
    'download':
        'a temporary attachment download failure retries before handoff',
    'write': 'a temporary attachment write failure retries before handoff',
    'missing': 'a deleted attachment leaves a visible failure without handoff',
  }.entries) {
    test(description, () async {
      final dir = Directory.systemTemp.createTempSync('caldo_inbox_attachment');
      addTearDown(() => dir.deleteSync(recursive: true));
      final server = _InboxServer();
      addTearDown(server.client.dispose);
      await server.client.auth.recoverSession(
        jsonEncode({
          'access_token': 'token',
          'token_type': 'bearer',
          'user': {'id': 'me'},
        }),
      );
      server.row['files'] = [
        {
          'key': '$_chat/report',
          'name': 'report.txt',
          'mime': 'text/plain',
          'size': 14,
        },
      ];
      var downloads = 0;
      server.download = (request) {
        expect(request.url.path, endsWith('/me/$_chat/report'));
        downloads++;
        if (failure == 'missing') {
          return http.Response(
            '{"message":"Object not found"}',
            400,
            request: request,
          );
        }
        if (failure == 'download' && downloads == 1) {
          return http.Response(
            'Temporarily unavailable',
            503,
            request: request,
          );
        }
        return http.Response('report content', 200, request: request);
      };

      final tmux = Tmux(dir: dir.path);
      final folder = '${tmux.givenOf(_chat)}/report';
      final obstruction = File(folder);
      if (failure == 'write') {
        await obstruction.writeAsString('Blocking the directory');
      }
      final accepted = File('${dir.path}/accepted');
      final attachment = File('$folder/report.txt');
      final worker = Worker(
        remote: _Remote(server.client),
        tmux: tmux,
        book: AgentBook(home: dir.path, config: dir.path),
        state: WorkerState(File('${dir.path}/state')),
        home: dir.path,
        log: (_) {},
      );
      const ask = ChatAsk(id: _chat, title: 'Inbox', agent: 'codex');
      final attached = await worker.attachTalkForTest(
        ask,
        const AgentSpec(id: 'codex', label: 'Codex', command: []),
        (sink) =>
            CodexTalk(ask, sink, dir: dir.path)..env = ['sh', '-c', _oneTurn],
      );
      addTearDown(attached.close);

      if (failure == 'missing') {
        expect(await worker.readInboxForTest(), isTrue);
        expect(server.events, [
          'open',
          'schedule',
          'claim',
          'delivery note',
          'finish',
        ]);
        expect(server.issue, contains('report.txt'));
        expect(server.issue, contains('Message was not sent'));
        expect(await accepted.exists(), isFalse);
        expect(server.pending, isFalse);
        return;
      }

      expect(await worker.readInboxForTest(), isFalse);
      expect(server.events, ['open', 'schedule', 'claim', 'retry']);
      expect(server.pending, isTrue);
      expect(await accepted.exists(), isFalse);

      if (failure == 'write') await obstruction.delete();
      server.atAcknowledgement = () async {
        final input = await accepted.readAsString();
        expect(input, contains(attachment.path));
        expect(input, isNot(contains('could not be fetched')));
        expect(await attachment.readAsString(), 'report content');
      };
      expect(await worker.readInboxForTest(), isTrue);
      expect(downloads, 2);
      expect(server.events.where((event) => event == 'begin'), hasLength(1));
      expect(server.events.where((event) => event == 'finish'), hasLength(1));
      expect(server.pending, isFalse);
    });
  }

  test(
    'incoming messages reach Codex before the worker scans for openings',
    () async {
      final dir = Directory.systemTemp.createTempSync('caldo_inbox_agent');
      addTearDown(() => dir.deleteSync(recursive: true));
      final server = _InboxServer();
      addTearDown(server.client.dispose);
      Worker launch() => Worker(
        remote: _Remote(server.client),
        tmux: Tmux(dir: dir.path),
        book: AgentBook(home: dir.path, config: dir.path),
        state: WorkerState(File('${dir.path}/state')),
        home: dir.path,
      );
      const ask = ChatAsk(id: _chat, title: 'Inbox', agent: 'codex');
      final accepted = File('${dir.path}/accepted');
      server.atAcknowledgement = () async {
        expect(await accepted.readAsString(), contains('Tell me the time.'));
        expect(server.events, contains('transcript'));
      };
      final worker = launch();
      final attached = await worker.attachTalkForTest(
        ask,
        const AgentSpec(id: 'codex', label: 'Codex', command: []),
        (sink) =>
            CodexTalk(ask, sink, dir: dir.path)..env = ['sh', '-c', _oneTurn],
      );
      var closed = false;
      addTearDown(() async {
        if (!closed) await attached.close();
      });
      await worker.scanForTest(inboxFirst: true);
      expect(server.events.where((event) => event == 'begin'), hasLength(1));
      expect(server.pending, isFalse);
      expect(
        server.events,
        containsAllInOrder(['claim', 'finish', 'scan openings']),
      );
      expect(server.events.where((event) => event == 'claim'), hasLength(1));

      server.row.addAll({
        'id': 43,
        'kind': 'clear',
        'key': 'clear-43',
        'delivery_started': false,
      });
      server.pending = true;
      server.atAcknowledgement = null;
      expect(await worker.readInboxForTest(), isTrue);
      expect(worker.state.deferred[_chat], 'clear');
      expect(server.events, isNot(contains('context cleared')));
      await attached.close();
      closed = true;

      final restarted = launch();
      expect(restarted.state.deferred[_chat], 'clear');
      final recovered = await restarted.attachTalkForTest(
        ask,
        const AgentSpec(id: 'codex', label: 'Codex', command: []),
        (sink) => CodexTalk(ask, sink, dir: dir.path)
          ..env = [
            'sh',
            '-c',
            r"""
reply() {
  id=${1#*\"id\":}
  printf '{"id":%s,"result":%s}\n' "${id%%,*}" "$2"
}
IFS= read -r initialize
reply "$initialize" '{}'
IFS= read -r initialized
IFS= read -r thread
reply "$thread" '{"thread":{"id":"recovered-thread"}}'
IFS= read -r unused
""",
          ],
      );
      addTearDown(recovered.close);
      await restarted.readInboxForTest();
      expect(restarted.state.deferred, isEmpty);
      expect(server.events, contains('context cleared'));
    },
  );
}
