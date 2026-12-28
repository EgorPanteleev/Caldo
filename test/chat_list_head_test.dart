import 'dart:async';
import 'dart:convert';

import 'package:caldo/services/chat_list_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

void main() {
  late SupabaseClient client;
  late ChatListSource source;
  late FutureOr<List<Object>> Function(Map known) reply;

  Future<void> signIn(String id) async {
    await client.auth.recoverSession(
      jsonEncode({
        'access_token': 'token-$id',
        'token_type': 'bearer',
        'user': {'id': id},
      }),
    );
  }

  Map<String, Object> entry(String id, String title) => {
    'tag': 'version-$title',
    'row': {'id': id, 'title': title, 'updated_at': '2026-01-01T00:00:00Z'},
  };

  setUp(() async {
    client = SupabaseClient(
      'https://example.invalid',
      'anon',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        expect(request.url.path, '/rest/v1/rpc/chat_list_head');
        final known = jsonDecode(request.body)['p_known'] as Map;
        final rows = await reply(known);
        return http.Response(jsonEncode({'rows': rows}), 200, request: request);
      }),
    );
    addTearDown(client.dispose);
    await signIn('me');
    source = ChatListSource(client);
  });

  test(
    'a refresh preserves order, changes, deletions and the extra active page',
    () async {
      reply = (known) {
        expect(known, isEmpty);
        return [for (var i = 0; i < 201; i++) entry('c$i', 'title$i')];
      };
      final first = await source.readHead();
      expect(first.recent, hasLength(200));
      expect(first.open.single['id'], 'c200');
      first.recent.first['title'] = 'local edit';
      reply = (known) {
        expect(known, hasLength(201));
        expect(known['c0'], 'version-title0');
        return ['c200', entry('c1', 'updated'), 'c0'];
      };
      final second = await source.readHead();
      expect(second.open, isEmpty);
      expect(second.recent.map((r) => r['title']), [
        'title200',
        'updated',
        'title0',
      ]);
      reply = (known) {
        expect(known, {
          'c0': 'version-title0',
          'c1': 'version-updated',
          'c200': 'version-title200',
        });
        return [];
      };
      expect((await source.readHead()).recent, isEmpty);
    },
  );

  test('overlapping refreshes resolve IDs against their own request', () async {
    reply = (_) => [entry('a', 'original')];
    await source.readHead();
    final pending = Completer<List<Object>>();
    final started = Completer<void>();
    reply = (_) {
      started.complete();
      return pending.future;
    };
    final earlier = source.readHead();
    await started.future;
    reply = (_) => [entry('a', 'newer')];
    await source.readHead();
    pending.complete(['a']);
    expect((await earlier).recent.single['title'], 'original');
    reply = (known) {
      expect(known, {'a': 'version-newer'});
      return ['a'];
    };
    expect((await source.readHead()).recent.single['title'], 'newer');
  });

  test(
    'an answer for a previous account cannot populate the next snapshot',
    () async {
      reply = (_) => [entry('a', 'mine')];
      await source.readHead();
      final pending = Completer<List<Object>>();
      final reading = Completer<void>();
      reply = (_) {
        reading.complete();
        return pending.future;
      };
      final earlier = source.readHead();
      await reading.future;
      await signIn('other');
      reply = (known) {
        expect(known, isEmpty);
        return [entry('b', 'other')];
      };
      expect((await source.readHead()).recent.single['id'], 'b');
      pending.complete(['a']);
      await expectLater(earlier, throwsStateError);
      reply = (known) {
        expect(known, {'b': 'version-other'});
        return ['b'];
      };
      expect((await source.readHead()).recent.single['id'], 'b');
    },
  );
}
