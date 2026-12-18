import 'dart:async';
import 'dart:convert';

import 'package:caldo/services/agents.dart';
import 'package:caldo/services/chat_unread.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';

Chat _chat(String id) => Chat.fromJson({
  'id': id,
  'agent': 'codex',
  'state': 'finished',
  'updated_at': '2026-11-25T10:00:00Z',
});

SupabaseClient _client(Future<http.Response> Function(http.Request) reply) =>
    SupabaseClient(
      'https://example.invalid',
      'anon',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient(reply),
    );

List<Map<String, dynamic>> _anchors(http.Request request) =>
    ((jsonDecode(request.body) as Map)['p_anchors'] as List)
        .cast<Map<String, dynamic>>();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'chatSeenSince': '2026-11-20T08:30:00Z',
      ChatUnread.seenKey('c0'): 17,
      ChatUnread.seenKey('c100'): 2,
    });
  });

  test(
    'unread request budget is three batches for 205 device cursors',
    () async {
      final batches = <List<Map<String, dynamic>>>[];
      final client = _client((request) async {
        expect(request.url.path, '/rest/v1/rpc/chat_unread_counts');
        final batch = _anchors(request);
        batches.add(batch);
        return http.Response(
          jsonEncode([
            for (final anchor in batch)
              {
                'chat_id': anchor['chat_id'],
                'unread': anchor['after_seq'] == null ? 0 : 6,
              },
          ]),
          200,
          request: request,
        );
      });
      addTearDown(client.dispose);
      final unread = ChatUnread(() {});
      final chats = [for (var i = 0; i < 205; i++) _chat('c$i')];

      await unread.update(client, chats);

      expect(batches.map((batch) => batch.length), [100, 100, 5]);
      expect(batches.first.first, {'chat_id': 'c0', 'after_seq': 17});
      expect(batches[1].first, {'chat_id': 'c100', 'after_seq': 2});
      expect(batches.last.last, {
        'chat_id': 'c204',
        'after_at': '2026-11-20T08:30:00.000Z',
      });
      expect(unread.of('c0'), 6);
      expect(unread.of('c100'), 6);
      expect(unread.of('c204'), 0);
      unread.opened('c0');
      expect(unread.of('c0'), 0);
      expect(unread.unreadOf('c0'), 6);
      unread.closed('c0');
      expect(unread.of('c0'), 6);

      await unread.update(client, chats);
      expect(
        batches,
        hasLength(3),
        reason: 'unchanged rows are already counted',
      );
    },
  );

  test('reading a chat wins over a batch response already in flight', () async {
    final started = Completer<http.Request>();
    final reply = Completer<http.Response>();
    final client = _client((request) async {
      started.complete(request);
      return reply.future;
    });
    addTearDown(client.dispose);
    final unread = ChatUnread(() {});
    final pending = unread.update(client, [_chat('c0'), _chat('c1')]);
    final request = await started.future;

    await unread.read('c0', 20, left: 1);
    reply.complete(
      http.Response(
        '[{"chat_id":"c0","unread":8},{"chat_id":"c1","unread":3}]',
        200,
        request: request,
      ),
    );
    await pending;

    expect(unread.of('c0'), 1);
    expect(unread.of('c1'), 3);
    expect((await ChatUnread.seenOf('c0')).seq, 20);
  });

  test('an old server falls back to the same per-chat anchors', () async {
    final asked = <Uri>[];
    final client = _client((request) async {
      asked.add(request.url);
      if (request.url.path.endsWith('/chat_unread_counts')) {
        return http.Response(
          '{"code":"PGRST202","message":"Missing RPC"}',
          404,
          request: request,
        );
      }
      return http.Response(
        '[]',
        200,
        headers: {'content-range': '*/4'},
        request: request,
      );
    });
    addTearDown(client.dispose);
    final unread = ChatUnread(() {});
    await unread.update(client, [_chat('c0'), _chat('c1')]);

    expect(asked, hasLength(3));
    final legacy = {
      for (final uri in asked.skip(1))
        uri.queryParameters['chat_id']: uri.queryParameters,
    };
    expect(legacy['eq.c0']?['seq'], 'gt.17');
    expect(legacy['eq.c1']?['at'], 'gt.2026-11-20T08:30:00.000Z');
    expect(legacy['eq.c1']?['kind'], 'in.("text","ask")');
    expect(unread.of('c0'), 4);
    expect(unread.of('c1'), 4);
  });
}
