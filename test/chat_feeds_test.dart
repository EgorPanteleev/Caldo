import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:caldo/services/chat_cache.dart';
import 'package:caldo/services/talk_feed.dart';
import 'package:caldo/services/terminal_order.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

void main() {
  test(
    'a fresh client opens cached history and then reconciles the server page',
    () async {
      final root = await Directory.systemTemp.createTemp('caldo-history');
      addTearDown(() => root.delete(recursive: true));
      ChatHistoryCache disk() =>
          ChatHistoryCache(root: Future.value(root.path));
      final firstCache = disk();
      Map<String, dynamic> row(String id, int seq, String text) => {
        'id': id,
        'seq': seq,
        'kind': 'text',
        'body': {
          'text': text,
          if (id == 'message')
            'files': [
              {'key': 'viewed/photo', 'mime': 'image/png'},
            ],
        },
        'reaction': '👍',
        'reaction_version': 2,
      };

      Future<TalkFeed> open(
        ChatHistoryCache cache,
        Future<List<Map<String, dynamic>>> Function() history, {
        String server = 'https://cache.invalid',
        String user = 'me',
        bool closeAtTeardown = true,
      }) async {
        final client = SupabaseClient(
          server,
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
          ),
          httpClient: MockClient(
            (request) async => http.Response(
              jsonEncode(
                request.url.path.endsWith('/chat_items') ? await history() : [],
              ),
              200,
              headers: {'content-type': 'application/json'},
              request: request,
            ),
          ),
        );
        await client.auth.recoverSession(
          jsonEncode({
            'access_token': 'token',
            'token_type': 'bearer',
            'user': {'id': user},
          }),
        );
        addTearDown(client.dispose);
        final feed = TalkFeed(
          client,
          'viewed',
          client.channel('chat:viewed'),
          () {},
          photoReady: () async {},
          disk: cache,
        );
        if (closeAtTeardown) addTearDown(feed.dispose);
        return feed;
      }

      final first = await open(
        firstCache,
        () async => [
          row('message', 2, 'Read before restart'),
          row('deleted', 1, 'Removed on another device'),
        ],
        closeAtTeardown: false,
      );
      first.said('Unconfirmed', 'local');
      await first.readBack(pages: 0);
      first.hearItem(row('unsaved', 3, 'Still awaiting its server row'));
      first.dispose();
      // Only the two server rows survive a process restart.
      final owner = chatCacheKey(['https://cache.invalid/storage/v1', 'me']);
      expect(
        (await firstCache.readItems(owner, 'viewed')).map((item) => item.id),
        ['deleted', 'message'],
      );

      final remote = Completer<List<Map<String, dynamic>>>();
      addTearDown(() {
        if (!remote.isCompleted) remote.complete([]);
      });
      final reopenedCache = disk();
      // Flush writes queued by feed disposal before removing the directory.
      addTearDown(() async {
        await reopenedCache.readItems(owner, 'viewed');
      });
      final reopened = await open(reopenedCache, () => remote.future);
      final anotherAccount = await open(
        reopenedCache,
        () => remote.future,
        user: 'other',
      );
      final anotherServer = await open(
        reopenedCache,
        () => remote.future,
        server: 'https://other.invalid',
      );
      await Future.wait([
        reopened.cacheReady,
        anotherAccount.cacheReady,
        anotherServer.cacheReady,
      ]);
      expect(reopened.loaded, isTrue);
      expect(reopened.items.map((item) => item.text), [
        'Removed on another device',
        'Read before restart',
      ]);
      expect(reopened.items.last.reaction, (emoji: '👍', version: 2));
      expect(reopened.loadedShared.single.id, 'message');
      expect(anotherAccount.items, isEmpty);
      expect(anotherServer.items, isEmpty);
      expect(reopened.itemsWhileOpening, isEmpty);

      reopened.hearItem(row('deleted', 1, 'Removed on another device'));
      expect(
        reopened.itemsWhileOpening.single.text,
        'Removed on another device',
      );
      reopened.hearItem(row('live', 3, 'Arrived while refreshing'));
      expect(reopened.itemsWhileOpening.map((item) => item.text), [
        'Removed on another device',
        'Arrived while refreshing',
      ]);
      reopened.said('Sent while opening', 'local');
      remote.complete([
        row('ulocal', 4, 'Sent while opening')..['kind'] = 'user',
        row('message', 2, 'Updated elsewhere'),
      ]);
      await reopened.readBack(pages: 0);
      expect(reopened.items.map((item) => item.text), [
        'Updated elsewhere',
        'Arrived while refreshing',
        'Sent while opening',
      ]);
      expect(reopened.itemsWhileOpening.map((item) => item.text), [
        'Arrived while refreshing',
        'Sent while opening',
      ]);
      expect(TalkFeed.pending(reopened.items.last), isFalse);
    },
  );

  test('terminal fragments fill a gap and leave only the unseen row tail', () {
    final chunks = <String>[];
    final order = TermOrder(chunks.add);
    order.row(8, 'snapshot:', snap: true, snapsToo: true);
    order.piece({'life': 'a', 'seq': 9, 'start': 0, 'at': 2, 'data': 'cd'});
    expect(chunks, ['snapshot:']);

    order.piece({'life': 'a', 'seq': 9, 'start': 0, 'at': 0, 'data': 'ab'});
    order.row(9, 'abcdef');
    order.row(9, 'abcdef');
    order.piece({'life': 'a', 'seq': 9, 'start': 0, 'at': 2, 'data': 'cdef'});

    expect(order.last, 9);
    expect(chunks.join(), 'snapshot:abcdef');
  });

  test('a feed merges deferred history and live text without Agents', () async {
    final requested = Completer<void>();
    final entrance = Completer<void>();
    final client = SupabaseClient(
      'https://example.invalid',
      'anon',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      realtimeClientOptions: RealtimeClientOptions(
        transport: (_, _) => throw StateError('Realtime unavailable'),
      ),
      httpClient: MockClient((request) async {
        final history = request.url.pathSegments.last == 'chat_items';
        if (history && !requested.isCompleted) requested.complete();
        return http.Response(
          jsonEncode(
            history
                ? [
                    {
                      'id': 'reply',
                      'seq': 1,
                      'kind': 'text',
                      'body': {'text': 'Earlier wording'},
                      'reaction': '👍',
                      'reaction_version': 2,
                    },
                    {
                      'id': 'before',
                      'seq': 0,
                      'kind': 'text',
                      'body': {'text': 'From history'},
                    },
                  ]
                : [],
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
          request: request,
        );
      }),
    );
    final line = client.channel('chat:example');
    var releases = 0;
    final feed = TalkFeed(
      client,
      'example',
      line,
      () => releases++,
      photoReady: () async {},
      showHistoryAfter: entrance.future,
    );
    addTearDown(() async {
      feed.dispose();
      await client.dispose();
      expect(releases, 1);
    });

    await requested.future;
    feed.hearItem({
      'id': 'reply',
      'seq': 1,
      'kind': 'text',
      'body': {'text': 'Live wording'},
    });
    expect(feed.items.map((item) => item.text), ['Live wording']);

    entrance.complete();
    await feed.readBack(pages: 0);
    expect(feed.items.map((item) => item.text), [
      'From history',
      'Live wording',
    ]);
    expect(feed.items.last.reaction, (emoji: '👍', version: 2));
    expect(feed.historyComplete, isTrue);
  });
}
