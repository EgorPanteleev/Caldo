import 'dart:async';
import 'dart:convert';

import 'package:caldo/services/chat_message_search.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, Object> message(int n) => {
    'id': 'm$n',
    'seq': n,
    'kind': n.isEven ? 'user' : 'text',
    'body': {'text': 'A.*%_ $n'},
    'chats': {'id': 'c'},
  };

  test(
    'closing a search cancels typing and drops results already in flight',
    () async {
      final started = Completer<void>();
      final response = Completer<void>();
      final requests = <String?>[];
      final client = SupabaseClient(
        'https://search.invalid',
        'anon',
        httpClient: MockClient((request) async {
          requests.add(request.url.queryParameters['body->>text']);
          started.complete();
          await response.future;
          return http.Response(
            jsonEncode([message(1)]),
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(client.dispose);
      var changes = 0;
      ChatMessageSearch(client, 'a', null, () => changes++).dispose();
      final pending = ChatMessageSearch(client, 'ab', null, () => changes++);
      await started.future;
      pending.dispose();
      response.complete();
      await Future<void>.delayed(Duration.zero);
      expect(requests, ['imatch.***=ab']);
      expect(changes, 0);
      expect(pending.hits, isEmpty);
    },
  );

  test(
    'literal project search retries the same page and deduplicates overlaps',
    () async {
      final reads = <Map<String, String>>[];
      final client = SupabaseClient(
        'https://search.invalid',
        'anon',
        httpClient: MockClient((request) async {
          reads.add(request.url.queryParameters);
          if (reads.length == 2) {
            return http.Response(
              '{"message":"Unavailable"}',
              400,
              request: request,
            );
          }
          return http.Response(
            jsonEncode(
              reads.length == 1
                  ? [for (var i = 0; i <= 30; i++) message(i)]
                  : [
                      message(29),
                      message(30),
                      {...message(31), 'kind': 'tool'},
                    ],
            ),
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(client.dispose);
      var done = Completer<void>();
      late final ChatMessageSearch search;
      search = ChatMessageSearch(client, 'a.*%_', 'work', () {
        if (!search.loading) done.complete();
      });
      addTearDown(search.dispose);
      await done.future;
      expect(reads.single, containsPair('chats.project_id', 'eq.work'));
      expect(reads.single, containsPair('body->>text', 'imatch.***=a.*%_'));
      expect(reads.single, containsPair('body->>edit', 'is.null'));
      expect(reads.single['kind'], contains('user'));
      expect(reads.single['kind'], contains('text'));
      expect(search.hits, hasLength(30));
      expect(search.more, isTrue);
      for (final failure in [true, false]) {
        done = Completer<void>();
        search.loadMore();
        search.loadMore();
        await done.future;
        expect(search.failed, failure);
      }
      expect(reads.map((q) => q['offset']), ['0', '30', '30']);
      expect(search.hits, hasLength(31));
      expect(search.hits.last.item.id, 'm30');
      expect(search.more, isFalse);
    },
  );
}
