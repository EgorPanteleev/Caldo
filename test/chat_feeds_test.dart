import 'dart:async';
import 'dart:convert';

import 'package:caldo/services/talk_feed.dart';
import 'package:caldo/services/terminal_order.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

void main() {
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
