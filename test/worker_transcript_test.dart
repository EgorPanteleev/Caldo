import 'dart:convert';

import 'package:caldo/mcp/scoped_worker.dart';
import 'package:caldo/mcp/transcript_writer.dart';
import 'package:caldo/mcp/worker_transcript.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

const _chat = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

SupabaseClient _database(Future<http.Response> Function(http.Request) send) {
  final client = SupabaseClient(
    'http://localhost:54321',
    'test-key',
    authOptions: const AuthClientOptions(autoRefreshToken: false),
    httpClient: MockClient((request) async {
      final response = await send(request);
      return http.Response.bytes(
        response.bodyBytes,
        response.statusCode,
        request: request,
        headers: response.headers,
      );
    }),
  );
  addTearDown(client.dispose);
  return client;
}

void main() {
  test(
    'replay keeps positions even across a duplicate sequence boundary',
    () async {
      final history = <String, int>{'a': 14, 'b': 9, 'c': 9};
      final cursors = <String?>[];
      final db = _database((request) async {
        final query = request.url.queryParameters;
        if (request.method == 'POST') {
          for (final row in jsonDecode(request.body) as List) {
            history[(row as Map)['id'] as String] = row['seq'] as int;
          }
          return http.Response('', 204);
        }
        expect(query['chat_id'], 'eq.$_chat');
        expect(query['order'], 'id.asc.nullslast');
        final after = query['id'];
        cursors.add(after);
        // The server can cap the page below the requested limit.
        return _json(
          [
            for (final entry in history.entries)
              if (after == null || entry.key.compareTo(after.substring(3)) > 0)
                {'id': entry.key, 'seq': entry.value},
          ].take(2).toList(),
        );
      });

      Future<WorkerTranscript> reopen() async => WorkerTranscript(
        chat: _chat,
        positions: await WorkerTranscript.readPositions(db, _chat),
        connect: () async => db,
        scoped: null,
        publish: (_) => fail('The worker handles live account broadcasts'),
        log: fail,
      );

      final transcript = await reopen();
      expect(cursors, [null, 'gt.b', 'gt.c']);
      expect(transcript.row('b', 'text', {'text': 'Earlier'})['seq'], 9);
      expect(transcript.row('c', 'text', {'text': 'Replay'})['seq'], 9);
      final fresh = transcript.row('d', 'text', {'text': 'Fresh'});
      expect(fresh['seq'], 15);
      await transcript.enqueue(fresh);

      final restarted = await reopen();
      expect(restarted.row('d', 'text', {'text': 'Replayed'})['seq'], 15);
      expect(restarted.row('e', 'text', {'text': 'Next'})['seq'], 16);
    },
  );

  test(
    'a scoped retry keeps the item ID and publishes the confirmed position',
    () async {
      final accountWrites = <String>[];
      final db = _database((request) async {
        final rows = (jsonDecode(request.body) as List).cast<Map>();
        accountWrites.addAll(rows.map((row) => row['id'] as String));
        return _json([
          for (final row in rows) {'id': row['id'], 'seq': row['seq']},
        ]);
      });
      final attempts = <Map>[];
      final scoped = ScopedWorker(
        WorkerCredential(
          server: 'https://worker.example.invalid',
          account: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
          worker: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
          token: 'c' * 64,
        ),
        client: MockClient((request) async {
          expect(request.url.pathSegments.last, 'scoped_worker_save_reply');
          attempts.add((jsonDecode(request.body) as Map)..remove('p_token'));
          return attempts.length == 1 ? http.Response('', 503) : _json(42);
        }),
      );
      addTearDown(scoped.close);

      final published = <TranscriptRow>[];
      final log = <String>[];
      final transcript = WorkerTranscript(
        chat: _chat,
        positions: const {},
        connect: () async => db,
        scoped: scoped,
        publish: published.add,
        log: (message) {
          log.add(message);
          if (log.length > 1) fail('Unexpected retry: $message');
        },
        retryDelay: Duration.zero,
      );
      final reply = transcript.row('reply', 'text', {'text': 'Ready'});
      final note = transcript.row('note', 'note', {
        'text': 'Stored separately',
      });
      await Future.wait([transcript.enqueue(reply), transcript.enqueue(note)]);

      expect(
        attempts,
        List.filled(2, {'p_chat': _chat, 'p_item': 'reply', 'p_text': 'Ready'}),
      );
      expect(accountWrites, ['note']);
      expect(log.single, startsWith('items not sent:'));
      expect(published, [
        {...reply, 'seq': 42},
        note,
      ]);
      expect(transcript.row('reply', 'text', {'text': 'Replayed'})['seq'], 42);
      expect(transcript.row('next', 'text', {'text': 'Next'})['seq'], 43);
    },
  );

  test(
    'a required write reports failure before an inbox can acknowledge',
    () async {
      final writes = <Object?>[];
      final db = _database((request) async {
        writes.add(jsonDecode(request.body));
        expect(
          request.headers['prefer'],
          contains('resolution=ignore-duplicates'),
        );
        return writes.length == 1
            ? http.Response('{"message":"Rejected","code":"23514"}', 400)
            : http.Response('', 204);
      });
      final transcript = WorkerTranscript(
        chat: _chat,
        positions: const {},
        connect: () async => db,
        scoped: null,
        publish: (_) => fail('A required write does not broadcast'),
        log: fail,
        retryDelay: Duration.zero,
      );

      await expectLater(
        transcript.saveRequired('user', 'user', {'text': 'Input'}),
        throwsA(isA<PostgrestException>()),
      );
      expect(writes, hasLength(1));
      await transcript.saveRequired('user', 'user', {'text': 'Input'});
      expect(writes, [writes.first, writes.first]);
    },
  );
}
