import 'dart:async';
import 'dart:convert';

import 'package:caldo/services/agents.dart';
import 'package:caldo/services/chat_list_source.dart';
import 'package:caldo/services/chat_unread.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';

Chat _chat(String id, {int? seq, String at = '2026-11-25T10:00:00Z'}) =>
    Chat.fromJson({
      'id': id,
      'read_seq': seq,
      'agent': 'codex',
      'state': 'finished',
      'updated_at': at,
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

Future<void> _signIn(SupabaseClient client, [String user = 'me']) async {
  await client.auth.recoverSession(
    jsonEncode({
      'access_token': 'token',
      'token_type': 'bearer',
      'user': {'id': user},
    }),
  );
}

http.Response _reply(http.Request request, Object value) =>
    http.Response(jsonEncode(value), 200, request: request);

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
    expect((await unread.seen('c0')).seq, 20);
  });

  test(
    'bursts recount only changed rows and keep changes during a count',
    () async {
      final asked = <List<String>>[];
      final began = Completer<void>();
      final release = Completer<void>();
      final client = _client((request) async {
        final ids = _anchors(
          request,
        ).map((a) => a['chat_id'] as String).toList();
        asked.add(ids);
        if (asked.length == 2) {
          began.complete();
          await release.future;
        }
        return http.Response(
          jsonEncode([
            for (final id in ids) {'chat_id': id, 'unread': asked.length},
          ]),
          200,
          request: request,
        );
      });
      addTearDown(client.dispose);
      final unread = ChatUnread();
      final other = _chat('other');
      final a = _chat('a');
      final b = _chat('b');
      await unread.update(client, [other, a, b]);
      final a1 = _chat('a', at: '2026-11-26T10:00:00Z');
      final b1 = _chat('b', at: '2026-11-26T10:00:00Z');
      final first = unread.update(client, [other, a1, b], changed: {'a': a1});
      final second = unread.update(client, [other, a1, b1], changed: {'b': b1});
      await began.future;
      final a2 = _chat('a', at: '2026-11-27T10:00:00Z');
      await unread.update(client, [other, a2, b1], changed: {'a': a2});
      release.complete();
      await Future.wait([first, second]);
      await pumpEventQueue();

      expect(asked, [
        ['other', 'a', 'b'],
        ['a', 'b'],
        ['a'],
      ]);
      expect(unread.of('a'), 3);
      expect(unread.of('b'), 2);
      expect(unread.of('other'), 1);
    },
  );

  test(
    'a second device moves the badge and opening point without activity',
    () async {
      final anchors = <Map<String, dynamic>>[];
      final writes = <List>[];
      final counting = Completer<void>();
      final reply = Completer<void>();
      final client = _client((request) async {
        if (request.url.path.endsWith('/sync_chat_reads')) {
          final body = jsonDecode(request.body) as Map;
          writes.add(body['p_reads'] as List);
          return _reply(request, {'since': body['p_since'], 'reads': {}});
        }
        final anchor = _anchors(request).single;
        anchors.add(anchor);
        if (anchors.length == 1) {
          counting.complete();
          await reply.future;
        }
        return _reply(request, [
          {'chat_id': 'a', 'unread': 12 - (anchor['after_seq'] as int)},
        ]);
      });
      addTearDown(client.dispose);
      await _signIn(client);
      final unread = ChatUnread();
      final pending = unread.update(client, [_chat('a', seq: 4)]);
      await counting.future;
      final next = _chat('a', seq: 10);
      await unread.update(client, [next], changed: {'a': next});
      reply.complete();
      await pending;
      await pumpEventQueue();
      expect(anchors.map((a) => a['after_seq']), [4, 10]);
      expect(unread.of('a'), 2);
      expect(unread.knownSeen('a')?.seq, 10);

      // Closing an older view and receiving an older snapshot cannot rewind.
      await unread.read('a', 8, left: 4);
      await unread.update(client, [_chat('a', seq: 6)]);
      expect(unread.of('a'), 2);
      expect(unread.knownSeen('a')?.seq, 10);
      expect(writes, [isEmpty]);
      expect(anchors, hasLength(2));
    },
  );

  test(
    'import local progress and retry a failed advance after restart',
    () async {
      final writes = <Map>[];
      final client = _client((request) async {
        if (!request.url.path.endsWith('/sync_chat_reads')) {
          return _reply(request, [
            {'chat_id': 'c0', 'unread': 3},
          ]);
        }
        final body = jsonDecode(request.body) as Map;
        writes.add(body);
        if (writes.length == 2) throw http.ClientException('offline');
        return _reply(request, {
          'since': body['p_since'],
          'reads': {'c0': writes.length == 1 ? 17 : 22},
        });
      });
      addTearDown(client.dispose);
      await _signIn(client);
      final unread = ChatUnread();
      await unread.update(client, [_chat('c0', seq: -1)]);
      await pumpEventQueue();
      await unread.read('c0', 20);
      await pumpEventQueue();
      expect(unread.of('c0'), 0);
      final again = ChatUnread();
      await again.update(client, [_chat('c0', seq: 17)]);
      await pumpEventQueue();
      expect(writes.map((w) => w['p_user']), everyElement('me'));
      expect(writes.map((w) => (w['p_reads'] as List).single), [
        {'chat_id': 'c0', 'seq': 17},
        {'chat_id': 'c0', 'seq': 20},
        {'chat_id': 'c0', 'seq': 20},
      ]);
      expect(again.knownSeen('c0')?.seq, 22);
    },
  );

  test(
    'unopened chats use the account start and a late reply stays scoped',
    () async {
      final anchors = <Map<String, dynamic>>[];
      final first = Completer<void>();
      final client = _client((request) async {
        if (request.url.path.endsWith('/sync_chat_reads')) {
          final body = jsonDecode(request.body) as Map;
          if ((body['p_reads'] as List).isNotEmpty) await first.future;
          return _reply(request, {
            'since': '2026-10-12T00:00:00Z',
            'reads': {'a': 70},
          });
        }
        anchors.addAll(_anchors(request));
        return _reply(request, [
          {'chat_id': 'a', 'unread': 2},
        ]);
      });
      addTearDown(client.dispose);
      await _signIn(client);
      final unread = ChatUnread();
      await unread.update(client, [_chat('a', seq: -1)]);
      await pumpEventQueue();
      expect(anchors.last['after_at'], '2026-10-12T00:00:00.000Z');
      expect(unread.knownSeen('a')?.since, DateTime.utc(2026, 10, 12));
      await unread.read('a', 45);
      await _signIn(client, 'other');
      unread.bind(client);
      first.complete();
      await pumpEventQueue();
      expect((await unread.seen('a')).seq, isNull);
      expect(unread.of('a'), 0);
      await _signIn(client);
      unread.bind(client);
      expect((await unread.seen('a')).seq, 45);
    },
  );

  test('a server without read_seq can still list chats', () async {
    final columns = <String>[];
    final client = _client((request) async {
      final select = request.url.queryParameters['select']!;
      columns.add(select);
      if (select.contains('read_seq')) {
        return http.Response(
          '{"code":"42703","message":"column chats.read_seq does not exist"}',
          400,
          request: request,
        );
      }
      return _reply(request, [
        {'id': 'a'},
      ]);
    });
    addTearDown(client.dispose);
    final rows = await ChatListSource(client).readHead();
    expect(rows.recent.single['id'], 'a');
    expect(columns, hasLength(2));
    expect(columns.first, contains('read_seq'));
    expect(columns.last, isNot(contains('read_seq')));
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
