import 'dart:async';
import 'dart:convert';

import 'package:caldo/models/chat_quote.dart';
import 'package:caldo/models/failed_chat_reply.dart';
import 'package:caldo_worker/models/task.dart' show Attachment;
import 'package:caldo/services/agents.dart' show LaterLine;
import 'package:caldo/services/chat_openings.dart';
import 'package:caldo/services/chat_photos.dart';
import 'package:caldo/services/chat_uploads.dart';
import 'package:caldo/services/chat_transfer.dart';
import 'package:caldo/services/chat_send_queue.dart';
import 'package:caldo/services/talk_feed.dart';
import 'package:caldo_worker/caldo_chat.dart' show ChatInput, ChatItem;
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
    ChatUpload? progress,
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
  test('sending a scheduled reply now keeps its target with a fresh key', () {
    final line = LaterLine.fromJson({
      'id': 42,
      'data': '> Original\n\nReply',
      'send_at': '2026-12-25T00:00:00Z',
      'key': const ReplyTarget('m20', 20).key('0123456789ab'),
    });
    final next = ReplyTarget.fromId('u${line.replyTo!.key('abcdefghijkl')}');
    expect(next?.id, 'm20');
    expect(next?.seq, 20);
  });

  test(
    'a reply chain keeps a bounded key and follows a queued source through confirmation',
    () {
      const source = ReplyTarget('agent:устал? / 42', 17);
      final queued = ChatItem(
        id: 'u${source.key('0123456789ab')}',
        seq: 0x80000001,
        kind: 'user',
        body: const {'text': 'First reply'},
      );
      expect(ReplyTarget.fromId(queued.id)?.id, source.id);
      final next = ReplyTarget.of(queued);
      final key = next.key('bb1234567890');
      final restored = ReplyTarget.fromId('u$key')!;
      expect(restored.seq, isNull);
      expect(restored.id, 'u0123456789ab');
      expect(
        restored.matches(
          ChatItem(
            id: queued.id,
            seq: 20,
            kind: 'user',
            body: const {'text': 'Edited reply'},
          ),
        ),
        isTrue,
      );
      expect(ReplyTarget.fromId('u0123456789ab'), isNull);
      expect(ReplyTarget.fromId('u0123456789ab.r42.a'), isNull);
    },
  );

  test(
    'keys send immediately and only adjacent unsent bytes combine',
    () async {
      final writes = <Map>[];
      final casts = <Map>[];
      final first = Completer<void>();
      final client = SupabaseClient(
        'http://localhost:54321',
        'test',
        httpClient: MockClient((request) async {
          writes.add(jsonDecode(request.body) as Map);
          if (writes.length == 1) await first.future;
          return http.Response('', 201, request: request);
        }),
      );
      addTearDown(client.dispose);
      final queue = ChatSendQueue(
        currentClient: () => client,
        ready: (_) async {},
        openFeeds: (_) => const [],
        firstTitleChanged: (_) {},
      );
      Future<void> send(String key, String data, {String kind = 'keys'}) =>
          queue.send(
            ChatInput(chat: 'term', kind: kind, key: key, data: data),
            broadcast: casts.add,
          );

      final initial = send('1', 'a');
      await Future<void>.delayed(Duration.zero);
      expect(writes.single['data'], 'a');
      final burst = send('2', 'λ');
      expect(send('3', '\x1b[A'), same(burst));
      final line = send('4', 'ls', kind: 'line');
      final after = send('5', 'x');
      expect(send('6', 'y'), same(after));
      final large = send('7', 'z' * 2048);
      final end = send('8', '\r');
      expect(casts, isEmpty);
      first.complete();
      await Future.wait([initial, burst, line, after, large, end]);
      expect(writes.map((row) => row['key']), ['1', '2', '4', '5', '7', '8']);
      expect(writes.map((row) => row['data']), [
        'a',
        'λ\x1b[A',
        'ls',
        'xy',
        'z' * 2048,
        '\r',
      ]);
      expect(casts, [
        for (final row in writes) {...row}..remove('chat_id'),
      ]);
    },
  );

  test('a change of account closes an unsent run of keys', () async {
    final writes = <String>[];
    SupabaseClient client() => SupabaseClient(
      'http://localhost:54321',
      'test',
      httpClient: MockClient((request) async {
        writes.add((jsonDecode(request.body) as Map)['data'] as String);
        return http.Response('', 201, request: request);
      }),
    );
    var current = client();
    addTearDown(current.dispose);
    final queue = ChatSendQueue(
      currentClient: () => current,
      ready: (_) async {},
      openFeeds: (_) => const [],
      firstTitleChanged: (_) {},
    );
    final old = queue.send(
      const ChatInput(chat: 'term', kind: 'keys', key: '1', data: 'old'),
    );
    final failed = expectLater(old, throwsStateError);
    current = client();
    addTearDown(current.dispose);
    await queue.send(
      const ChatInput(chat: 'term', kind: 'keys', key: '2', data: 'new'),
    );
    await failed;
    expect(writes, ['new']);
  });

  test(
    'withdrawal waits for upload and prevents replay or late reads',
    () async {
      final uploaded = Completer<List<Map<String, Object?>>>();
      final deleting = Completer<void>();
      final finish = Completer<void>();
      final client = SupabaseClient(
        'https://example.invalid',
        'anon',
        httpClient: MockClient((request) async {
          if (request.url.path.endsWith('/chat_in')) {
            return http.Response('', 201, request: request);
          }
          expect(request.url.pathSegments.last, 'delete_queued_messages');
          deleting.complete();
          await finish.future;
          return http.Response(
            '{"first_message_excerpt":null}',
            200,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }),
      );
      addTearDown(client.dispose);
      final feed = TalkFeed.held('chat', const []);
      final other = TalkFeed.held('chat', const []);
      addTearDown(feed.dispose);
      addTearDown(other.dispose);
      final queue = ChatSendQueue(
        currentClient: () => client,
        ready: (_) async {},
        openFeeds: (_) => [other],
        firstTitleChanged: (_) {},
      );
      const files = [
        {'name': 'picture.png', 'key': 'chat/photo'},
      ];
      final sent = queue.send(
        const ChatInput(chat: 'chat', kind: 'line', key: 'a', files: files),
        prepare: (_) => uploaded.future,
        over: feed,
      );
      final removed = queue.deleteQueued(
        'chat',
        feed.items,
        over: feed,
        prompt: '',
        preface: null,
        onSaved: (_) {},
      );
      var canStart = false;
      final start = queue.pending('chat')!.then((_) => canStart = true);
      await Future<void>.delayed(Duration.zero);
      expect(deleting.isCompleted, isFalse);
      uploaded.complete(files);
      await sent;
      await deleting.future;
      expect(canStart, isFalse);
      expect(other.items.single.id, 'ua');
      finish.complete();
      await removed;
      await start;
      expect(other.items, isEmpty);
      feed.said('late', 'a', editVersion: 1);
      expect(feed.items, isEmpty);
      final reopened = TalkFeed.held('chat', const []);
      addTearDown(reopened.dispose);
      queue.replay('chat', reopened);
      expect(reopened.items, isEmpty);
    },
  );

  test(
    'a queued edit waits for insert, holds Start and survives replay',
    () async {
      final inserted = Completer<void>();
      final editing = Completer<void>();
      final finish = Completer<void>();
      final client = SupabaseClient(
        'https://example.invalid',
        'anon',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          if (request.url.path.endsWith('/chat_in')) {
            await inserted.future;
            return http.Response('', 201, request: request);
          }
          expect(request.url.pathSegments.last, 'edit_queued_message');
          editing.complete();
          await finish.future;
          return http.Response(
            '{"edit_version":1,"excerpt":"Revised"}',
            200,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }),
      );
      addTearDown(client.dispose);
      final feed = TalkFeed.held('chat', const []);
      addTearDown(feed.dispose);
      final queue = ChatSendQueue(
        currentClient: () => client,
        ready: (_) async {},
        openFeeds: (_) => [feed],
        firstTitleChanged: (_) {},
      );
      const files = [
        {'name': 'picture.png', 'key': 'chat/photo'},
      ];
      final sent = queue.send(
        const ChatInput(
          chat: 'chat',
          kind: 'line',
          key: 'first',
          data: 'Go',
          files: files,
        ),
        over: feed,
      );
      final original = feed.items.single;
      final titles = <String>[];
      final saved = queue.editQueued(
        'chat',
        original,
        'Revised',
        onExcerpt: titles.add,
      );
      var canStart = false;
      final pending = queue.pending('chat')!.then((_) => canStart = true);
      await Future<void>.delayed(Duration.zero);
      expect(editing.isCompleted, isFalse);
      inserted.complete();
      await sent;
      await editing.future;
      expect(canStart, isFalse);
      finish.complete();
      expect(await saved, isTrue);
      await pending;
      expect(titles, ['Revised']);
      final reopened = TalkFeed.held('chat', const []);
      addTearDown(reopened.dispose);
      queue.replay('chat', reopened);
      for (final talk in [feed, reopened]) {
        final revised = talk.items.single;
        expect(revised.id, original.id);
        expect(revised.at, original.at);
        expect(revised.text, 'Revised');
        expect(revised.body['files'], files);
        expect(TalkFeed.pending(revised), isTrue);
        talk.said('Latest', 'first', editVersion: 2);
        talk.said('Delayed', 'first', editVersion: 1);
        expect(talk.items.single.text, 'Latest');
        talk.hearItem({
          'id': original.id,
          'seq': 2,
          'kind': 'user',
          'body': {'text': 'Confirmed'},
        });
        talk.said('Late inbox event', 'first', editVersion: 3);
        expect(talk.items.single.text, 'Confirmed');
      }
    },
  );

  test(
    'an echoed message keeps the chat Working until the row advances',
    () async {
      final client = SupabaseClient(
        'https://example.invalid',
        'anon',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient(
          (request) async => http.Response('', 201, request: request),
        ),
      );
      addTearDown(client.dispose);
      final queue = ChatSendQueue(
        currentClient: () => client,
        ready: (_) async {},
        openFeeds: (_) => const [],
        firstTitleChanged: (_) {},
      );
      final now = DateTime.utc(2026, 12, 24);
      final ready = (state: 'idle', updatedAt: now, title: '', note: null);
      final renamed = (
        state: ready.state,
        updatedAt: now.add(const Duration(seconds: 1)),
        title: 'First message',
        note: ready.note,
      );
      final complete = (
        state: 'finished',
        updatedAt: now.add(const Duration(seconds: 2)),
        title: renamed.title,
        note: ready.note,
      );

      await queue.send(
        const ChatInput(chat: 'chat', kind: 'line', key: 'first', data: 'Go'),
        before: ready,
      );
      queue.acknowledge('chat', 'first');
      expect(queue.status('chat', ready), ChatSendStatus.queued);

      final reopened = TalkFeed.held('chat', const []);
      addTearDown(reopened.dispose);
      queue.replay('chat', reopened);
      expect(reopened.items, isEmpty);

      queue.observe('chat', renamed);
      expect(queue.status('chat', renamed), ChatSendStatus.queued);
      queue.observe('chat', complete);
      expect(queue.status('chat', complete), isNull);
      expect(queue.status('chat', ready), isNull);

      await queue.send(
        const ChatInput(
          chat: 'chat',
          kind: 'line',
          key: 'second',
          data: 'Again',
        ),
        before: complete,
      );
      expect(queue.status('chat', complete), ChatSendStatus.queued);
      queue.deliveryFailed('chat', 'second');
      expect(queue.status('chat', complete), isNull);
      queue.replay('chat', reopened);
      expect(reopened.items, isEmpty);
    },
  );

  test(
    'an unavailable attachment fails the batch instead of being omitted',
    () async {
      final client = SupabaseClient('https://example.invalid', 'anon');
      addTearDown(client.dispose);
      final uploads = ChatUploads((_) => null, ChatPhotos.instance);
      const files = [
        Attachment(file: 'picked/a.mp4', name: 'a.mp4', mime: 'video/mp4'),
      ];
      expect(uploads.references('chat', files).single['name'], 'a.mp4');
      await expectLater(
        uploads.upload(client, 'chat', files),
        throwsA(
          isA<ChatUploadFailure>().having(
            (e) => e.unreadable,
            'unreadable',
            isTrue,
          ),
        ),
      );
    },
  );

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

  test('pending Start is shared per account and clears for retry', () async {
    final first = SupabaseClient('https://example.invalid', 'anon');
    final other = SupabaseClient('https://other.invalid', 'anon');
    addTearDown(first.dispose);
    addTearDown(other.dispose);
    var client = first;
    final queue = ChatSendQueue(
      currentClient: () => client,
      ready: (_) async {},
      openFeeds: (_) => const [],
      firstTitleChanged: (_) {},
    );
    final result = Completer<bool>();
    final write = queue.start('chat', () => result.future);
    expect(queue.pendingStart('chat'), same(write));
    expect(queue.start('chat', () => fail('duplicate Start')), same(write));
    expect(queue.pendingStart('sibling'), isNull);
    client = other;
    expect(queue.pendingStart('chat'), isNull);
    client = first;
    result.completeError(StateError('offline'));
    await expectLater(write, throwsStateError);
    expect(queue.pendingStart('chat'), isNull);
    expect(await queue.start('chat', () async => true), isTrue);
    expect(queue.pendingStart('chat'), isNull);
  });

  test(
    'only the active upload reports progress and earlier turns stay visible',
    () async {
      final client = SupabaseClient(
        'https://example.invalid',
        'anon',
        httpClient: MockClient(
          (request) async => http.Response('', 201, request: request),
        ),
      );
      addTearDown(client.dispose);
      final queue = ChatSendQueue(
        currentClient: () => client,
        ready: (_) async {},
        openFeeds: (_) => const [],
        firstTitleChanged: (_) {},
      );
      final mark = (
        state: 'idle',
        updatedAt: DateTime.utc(2026),
        title: '',
        note: null,
      );
      final first = Completer<void>();
      final second = Completer<void>();
      Future<void> attach(String key, Completer<void> gate) {
        final files = [
          {'key': 'chat/$key'},
        ];
        return queue.send(
          ChatInput(chat: 'chat', kind: 'line', key: key, files: files),
          before: mark,
          prepare: (uploaded) async {
            uploaded.value = 0;
            await gate.future;
            uploaded.value = 1;
            return files;
          },
        );
      }

      final a = attach('a', first);
      final b = attach('b', second);
      final left = queue.uploadOf('chat', 'ua')!;
      final right = queue.uploadOf('chat', 'ub')!;
      await Future<void>.delayed(Duration.zero);
      expect(left.value, 0);
      expect(right.value, isNull);
      expect(queue.status('chat', mark), isNull);
      first.complete();
      await a;
      await Future<void>.delayed(Duration.zero);
      expect(left.value, isNull);
      expect(right.value, 0);
      expect(queue.status('chat', mark), ChatSendStatus.queued);
      second.complete();
      await b;
      expect(right.value, isNull);
    },
  );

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
      final mark = (
        state: 'idle',
        updatedAt: DateTime.utc(2026),
        title: '',
        note: null,
      );
      final failed = queue.send(
        const ChatInput(
          chat: 'chat',
          kind: 'line',
          key: 'first',
          data: 'caption',
        ),
        before: mark,
        firstTitle: 'caption',
        prepare: (_) => upload.future,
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
      expect(queue.firstTitle('chat', savedOnly: true), isNull);
      expect(queue.status('chat', mark), ChatSendStatus.sending);
      await Future<void>.delayed(Duration.zero);
      expect(writes, isEmpty);
      upload.completeError(StateError('Upload failed'));
      await failure;
      await next;
      expect(writes, ['second']);
      expect(titleChanges, ['chat', 'chat']);
      expect(queue.firstTitle('chat', savedOnly: true), 'text');
      expect(queue.firstTitle('chat'), 'text');
      expect(queue.status('chat', mark), ChatSendStatus.queued);
      queue.acknowledge('chat', 'second');
      expect(queue.status('chat', mark), ChatSendStatus.queued);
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
          files: [
            {'key': 'chat/photo'},
          ],
        ),
        firstTitle: 'text',
        prepare: (_) async {
          prepared = true;
          return [];
        },
      );
      final failure = expectLater(sent, throwsStateError);
      expect(queue.firstTitle('chat'), 'text');
      expect(queue.uploadOf('chat', 'upending'), isNotNull);
      current = null;
      queue.retireOtherAccounts();
      current = client;
      expect(queue.uploadOf('chat', 'upending'), isNull);
      final reopened = TalkFeed.held('chat', const []);
      addTearDown(reopened.dispose);
      queue.replay('chat', reopened);
      expect(reopened.items, isEmpty);
      current = null;
      ready.complete();
      await failure;
      current = client;
      expect(queue.firstTitle('chat'), isNull);
      expect(prepared, isFalse);
      expect(writes, isEmpty);
    },
  );

  test('a failed quoted reply stays separate from a newer draft', () {
    const quote = (text: 'original quote', target: ReplyTarget('message', 2));
    const failed = (
      text: 'first',
      quote: quote,
      at: null,
      files: <Attachment>[],
    );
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
      (text: 'first', quote: quote),
    );
    expect(
      restoreFailedChatReply(
        (text: 'first', quote: null, at: null, files: const <Attachment>[]),
        draft: 'first\nnewer',
        quote: null,
        busy: false,
        hasFiles: false,
      ),
      (text: 'first\nnewer', quote: null),
    );
  });
}
