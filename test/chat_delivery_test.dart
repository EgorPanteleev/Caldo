import 'dart:async';
import 'dart:convert';

import 'package:caldo/models/failed_chat_reply.dart';
import 'package:caldo_worker/models/task.dart' show Attachment;
import 'package:caldo/services/chat_openings.dart';
import 'package:caldo/services/chat_photos.dart';
import 'package:caldo/services/chat_uploads.dart';
import 'package:caldo/services/chat_send_queue.dart';
import 'package:caldo_worker/caldo_chat.dart' show ChatInput;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

class _Uploads extends ChatUploads {
  _Uploads() : super((_) => null, ChatPhotos.instance);

  final cleaning = Completer<void>();
  int uploads = 0;
  SupabaseClient? cleanupClient;

  @override
  Future<List<Map<String, Object?>>> upload(
    SupabaseClient client,
    String chat,
    List<Attachment> files, {
    Future<void>? copies,
  }) async {
    if (++uploads == 1) throw StateError('Upload failed after staging');
    return [
      {'key': '$chat/photo'},
    ];
  }

  @override
  Future<void> remove(SupabaseClient client, String? user, String chat) {
    cleanupClient = client;
    return cleaning.future;
  }
}

void main() {
  test('an opening retry waits for cleanup and keeps its ID', () async {
    final writes = <Map>[];
    final client = SupabaseClient(
      'http://localhost:54321',
      'test',
      httpClient: MockClient((request) async {
        final row = jsonDecode(request.body) as Map;
        writes.add(row);
        return http.Response(jsonEncode(row), 201, request: request);
      }),
    );
    addTearDown(client.dispose);
    final uploads = _Uploads();
    final openings = ChatOpenings(
      currentClient: () => client,
      uploads: uploads,
    );
    final row = openings.stage({'id': 'opening'}, []);
    expect(row['state'], 'new');
    final pending = openings.pending['opening']!;
    await expectLater(openings.publish('opening', pending), throwsStateError);
    expect(uploads.cleanupClient, same(client));

    final retry = openings.publish('opening', pending);
    await Future<void>.delayed(Duration.zero);
    expect(uploads.uploads, 1);
    expect(writes, isEmpty);
    uploads.cleaning.complete();
    expect((await retry)['id'], 'opening');
    expect(writes.single['files'], [
      {'key': 'opening/photo'},
    ]);
  });

  test(
    'the next queued message supplies the chat title if the first upload fails',
    () async {
      final writes = <String>[];
      final client = SupabaseClient(
        'http://localhost:54321',
        'test',
        httpClient: MockClient((request) async {
          writes.add((jsonDecode(request.body) as Map)['key'] as String);
          return http.Response('', 201, request: request);
        }),
      );
      addTearDown(client.dispose);
      final titleChanges = <String>[];
      final queue = ChatSendQueue(
        currentClient: () => client,
        ready: (_) async {},
        openFeeds: (_) => const [],
        firstTitleChanged: titleChanges.add,
      );
      final upload = Completer<List<Map<String, Object?>>>();
      final mark = ('ready', DateTime.utc(2026));
      final failed = queue.send(
        const ChatInput(
          chat: 'chat',
          kind: 'line',
          key: 'first',
          data: 'caption',
        ),
        before: mark,
        firstTitle: 'caption',
        prepare: () => upload.future,
      );
      final failure = expectLater(failed, throwsStateError);
      final next = queue.send(
        const ChatInput(
          chat: 'chat',
          kind: 'line',
          key: 'second',
          data: 'text',
        ),
        before: mark,
        firstTitle: 'text',
      );
      expect(queue.firstTitle('chat'), 'caption');
      expect(queue.status('chat', mark), ChatSendStatus.sending);
      await Future<void>.delayed(Duration.zero);
      expect(writes, isEmpty);
      upload.completeError(StateError('Upload failed'));
      await failure;
      await next;
      expect(writes, ['second']);
      expect(titleChanges, ['chat', 'chat']);
      expect(queue.firstTitle('chat'), 'text');
      expect(queue.status('chat', mark), ChatSendStatus.queued);
      queue.acknowledge('chat', 'second');
      expect(queue.status('chat', mark), isNull);
      expect(queue.firstTitle('chat'), 'text');
      queue.confirmFirstTitle('chat');
      expect(queue.firstTitle('chat'), isNull);
    },
  );

  test(
    'a send queued on a retired client does not prepare or enqueue',
    () async {
      final writes = <String>[];
      final client = SupabaseClient(
        'http://localhost:54321',
        'test',
        httpClient: MockClient((request) async {
          writes.add(request.url.path);
          return http.Response('', 201, request: request);
        }),
      );
      addTearDown(client.dispose);
      SupabaseClient? current = client;
      final ready = Completer<void>();
      final queue = ChatSendQueue(
        currentClient: () => current,
        ready: (_) => ready.future,
        openFeeds: (_) => const [],
        firstTitleChanged: (_) {},
      );
      var prepared = false;
      final sent = queue.send(
        const ChatInput(
          chat: 'chat',
          kind: 'line',
          key: 'pending',
          data: 'text',
        ),
        firstTitle: 'text',
        prepare: () async {
          prepared = true;
          return [];
        },
      );
      final failure = expectLater(sent, throwsStateError);
      expect(queue.firstTitle('chat'), 'text');
      current = null;
      queue.retireOtherAccounts();
      ready.complete();
      await failure;
      current = client;
      expect(queue.firstTitle('chat'), isNull);
      expect(prepared, isFalse);
      expect(writes, isEmpty);
    },
  );

  test('a failed quoted reply stays separate from a newer draft', () {
    const failed = (text: 'first', quote: 'original quote', at: null);
    expect(
      restoreFailedChatReply(
        failed,
        draft: 'newer',
        quote: null,
        busy: false,
        hasFiles: false,
      ),
      isNull,
    );
    expect(
      restoreFailedChatReply(
        failed,
        draft: '',
        quote: null,
        busy: false,
        hasFiles: false,
      ),
      (text: 'first', quote: 'original quote'),
    );
    expect(
      restoreFailedChatReply(
        (text: 'first', quote: null, at: null),
        draft: 'first\nnewer',
        quote: null,
        busy: false,
        hasFiles: false,
      ),
      (text: 'first\nnewer', quote: null),
    );
  });
}
