import 'dart:convert';

import 'package:caldo_worker/mcp/chat_inbox.dart';
import 'package:caldo_worker/mcp/chat_tools.dart';
import 'package:caldo_worker/mcp/remote.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/services/chat_list_source.dart';
import 'package:caldo_worker/caldo_chat.dart' show ChatInput;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

const _chat = 'dddddddd-dddd-4ddd-8ddd-ddddddddddd1';
const _worker = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

class _InboxServer {
  _InboxServer({this.legacy = false});

  final row = <String, Object?>{};
  final bool legacy;
  final sent = <Map<String, dynamic>>[];
  final chatSelects = <String>[];
  bool lacksExcerpt = false;
  bool pending = true;
  Map<String, Object?>? chatRow;

  late final client = SupabaseClient(
    'http://localhost:54321',
    'test-key',
    authOptions: const AuthClientOptions(autoRefreshToken: false),
    realtimeClientOptions: const RealtimeClientOptions(
      timeout: Duration(milliseconds: 100),
    ),
    httpClient: MockClient((request) async {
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
          return answer(true);
        case 'chat_inbox_take':
          return answer({
            'next_at': null,
            'commands': [if (pending) row],
          });
        case 'chat_inbox_schedule':
          return answer({'next_at': null});
        case 'chat_inbox_claim':
          return answer([if (pending) row]);
        case 'chat_inbox_begin':
          row['delivery_started'] = true;
          return answer(true);
        case 'chat_inbox_finish':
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
        case 'chat_in' when legacy && request.method == 'GET':
          return answer([if (pending) row]);
        case 'chat_in' when legacy && request.method == 'DELETE':
          pending = false;
          return http.Response('', 204, request: request);
        case 'chats':
          if (request.method == 'GET' &&
              request.url.queryParameters['state'] == 'eq.new') {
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
          return http.Response('', 204, request: request);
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

void main() {
  for (final outcome in ['cancelled', 'queued', 'legacy', 'lost']) {
    test('compact opening and startup Stop ($outcome)', () async {
      final calls = <String>[];
      const at = '2026-11-25T10:00:00Z';
      final client = SupabaseClient(
        'https://example.invalid',
        'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          final table = request.url.pathSegments.last;
          final call = '${request.method} $table';
          calls.add(call);
          final select = request.url.queryParameters['select'];
          http.Response reply(Object value, [int code = 200]) =>
              http.Response(jsonEncode(value), code, request: request);
          switch (call) {
            case 'POST chats':
              expect(select, 'state,created_at,updated_at');
              return reply({
                'state': 'waiting',
                'created_at': at,
                'updated_at': at,
              });
            case 'PATCH chats':
              if (jsonDecode(request.body)['state'] == 'ended') {
                return reply([]);
              }
              expect(select, 'state,updated_at');
              return reply([
                {'state': 'new', 'updated_at': at},
              ]);
            case 'POST stop_chat_opening':
              expect(jsonDecode(request.body)['p_key'], isNotEmpty);
              return switch (outcome) {
                'cancelled' => reply({'cancelled_at': at}),
                'queued' => reply({'queued': true}),
                'legacy' => reply({
                  'message': 'Missing',
                  'code': 'PGRST202',
                }, 404),
                _ => reply({'message': 'Lost response'}, 500),
              };
            case 'GET chats':
              return reply([
                {'state': 'running'},
              ]);
            case 'POST chat_in':
              expect(jsonDecode(request.body)['data'], 'startup');
              return http.Response('', 201, request: request);
            default:
              fail('Unexpected request $call');
          }
        }),
      );
      final agents = Agents.instance..clientForTest = client;
      addTearDown(() async {
        agents.clientForTest = null;
        await agents.load();
        await client.dispose();
      });
      final chat = await agents.start(
        worker: _worker,
        agent: 'codex',
        project: const AgentProject(id: 'project', name: 'Desk'),
        prompt: 'Check the plan',
        waiting: true,
        inChat: true,
      );
      expect(await agents.startNow(chat.id), isTrue);
      expect(agents.chat(chat.id)?.projectName, 'Desk');
      expect(agents.chat(chat.id)?.prompt, 'Check the plan');
      final stop = agents.stopStarting(chat.id);
      if (outcome == 'lost') {
        await expectLater(stop, throwsA(isA<PostgrestException>()));
      } else {
        expect(await stop, outcome != 'cancelled');
      }
      if (outcome == 'cancelled') {
        expect(agents.chat(chat.id)?.state, ChatState.ended);
        expect(agents.chat(chat.id)?.projectName, 'Desk');
      }
      expect(calls, [
        'POST chats',
        'PATCH chats',
        'POST stop_chat_opening',
        if (outcome == 'legacy') ...[
          'PATCH chats',
          'GET chats',
          'POST chat_in',
        ],
      ]);
    });
  }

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
}
