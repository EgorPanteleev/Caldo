import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:caldo/services/chat_cache.dart';
import 'package:caldo/services/chat_unread.dart';
import 'package:caldo/services/talk_feed.dart';
import 'package:caldo/services/terminal_order.dart';
import 'package:caldo/widgets/talk_view.dart';
import 'package:caldo_worker/caldo_chat.dart' show ChatItem;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactory, databaseFactoryFfi, sqfliteFfiInit;
import 'package:supabase/supabase.dart';

import 'support/widget_chat_cache.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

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
    Future<List<Map<String, dynamic>>> Function(Map<String, String> query)
    history, {
    String server = 'https://cache.invalid',
    String user = 'me',
    bool closeAtTeardown = true,
    Future<void>? entrance,
    void Function(SupabaseClient)? onClient,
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
            request.url.path.endsWith('/chat_items')
                ? await history(request.url.queryParameters)
                : [],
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
    onClient?.call(client);
    final feed = TalkFeed(
      client,
      'viewed',
      client.channel('chat:viewed'),
      () {},
      photoReady: () async {},
      disk: cache,
      showHistoryAfter: entrance,
    );
    if (closeAtTeardown) addTearDown(feed.dispose);
    return feed;
  }

  Widget transcript(TalkFeed feed, {ChatUnread? unread, double top = 56}) =>
      MaterialApp(
        home: Scaffold(
          body: TalkView(
            feed: feed,
            unread: unread,
            padding: EdgeInsets.only(top: top),
            working: false,
            onAnswer: (_, _, _) {},
          ),
        ),
      );

  testWidgets(
    'a partially visible answer stays put across chat switches and incoming replies',
    (tester) async {
      final feed = TalkFeed.held('a', [
        for (var i = 0; i < 30; i++)
          ChatItem.fromJson(
            row(
              'm$i',
              i,
              i == 22 ? 'Start\n\n${'More words\n\n' * 40}End' : 'Message $i',
            ),
          ),
      ]);
      final other = TalkFeed.held('b', [
        ChatItem.fromJson(row('m22', 22, 'Other conversation')),
      ]);
      addTearDown(feed.dispose);
      addTearDown(other.dispose);
      await tester.pumpWidget(transcript(feed));
      await tester.pumpAndSettle();
      final scroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent - 900.25);
      await tester.pumpAndSettle();
      final message = find.byKey(const ValueKey('m22')).first;
      final y = tester.getTopLeft(message).dy;
      expect(y, lessThan(0));
      expect(tester.getBottomLeft(message).dy, greaterThan(600));
      await tester.pumpWidget(transcript(other));
      await tester.pumpAndSettle();
      expect(feed.place?.id, 'm22');
      expect(find.text('Other conversation'), findsOneWidget);
      feed.hearItem(row('new', 30, 'Later reply'));
      await tester.pumpWidget(transcript(feed, top: 72));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(message).dy, closeTo(y + 16, 0.01));
      expect(find.text('Later reply'), findsNothing);
      final back = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      back.jumpTo(back.position.maxScrollExtent);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      expect(feed.place, isNull);
    },
  );

  testWidgets('a moved unread divider leaves the visible answer in place', (
    tester,
  ) async {
    final key = ChatUnread.seenKey('viewed');
    SharedPreferences.setMockInitialValues({key: 9});
    final counts = ChatUnread()..set('viewed', 30);
    final feed = TalkFeed.held('viewed', [
      for (var i = 0; i < 40; i++)
        ChatItem.fromJson(row('m$i', i, 'Message $i\n\nline\n\nline\n\nline')),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(transcript(feed, unread: counts));
    await tester.pumpAndSettle();
    final answer = find.textContaining('Message 10');
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    scroll.jumpTo(scroll.offset + 63.25);
    await tester.pumpAndSettle();
    final top = tester.getTopLeft(answer).dy;
    expect(feed.place?.id, 'm10');
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt(key), inInclusiveRange(11, 20));
    await counts.read('viewed', 35, left: 4);
    await tester.pumpWidget(transcript(feed, unread: counts));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(answer).dy, closeTo(top, 0.01));
    expect(find.text('4'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(prefs.getInt(key), 35);
    expect(counts.of('viewed'), 4);
  });

  testWidgets('a deleted anchor falls back to the first unread answer', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({ChatUnread.seenKey('viewed'): 39});
    final counts = ChatUnread()..set('viewed', 20);
    final feed = TalkFeed.held('viewed', [
      for (var i = 0; i < 60; i++)
        ChatItem.fromJson(row('m$i', i, 'Message $i')),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(transcript(feed));
    await tester.pumpAndSettle();
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    scroll.jumpTo(scroll.position.minScrollExtent + 200);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    final saved = feed.place!;
    expect(saved.seq, lessThan(39));
    await feed.applyDeletion([
      feed.items.singleWhere((item) => item.id == saved.id),
    ]);
    await tester.pumpWidget(transcript(feed, unread: counts));
    await tester.pumpAndSettle();
    expect(find.text('20 new since you left').hitTestable(), findsOneWidget);
    expect(find.text('Message 40').hitTestable(), findsOneWidget);
    expect(find.text('Message 59').hitTestable(), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'a distant place survives closing the cache and reopening offline',
    (tester) async {
      late TalkFeed feed;
      late ChatHistoryCache cache;
      final owner = chatCacheKey(['https://cache.invalid/storage/v1', 'me']);
      Map<String, dynamic> message(int i) => row('m$i', i, 'Message $i');
      await tester.runAsync(() async {
        final root = await Directory.systemTemp.createTemp('caldo-position');
        cache = WidgetChatCache(root.path);
        addTearDown(() async {
          await cache.close();
          await root.delete(recursive: true);
        });
        feed = await open(cache, (query) async {
          final before = query['seq'] == null
              ? 401
              : int.parse(query['seq']!.split('.').last);
          final limit = int.parse(query['limit']!);
          return [
            for (var i = before - 1; i >= 0 && i >= before - limit; i--)
              message(i),
          ];
        }, closeAtTeardown: false);
        await feed.readBack(seq: 0);
        await feed.findingPlace;
      });
      await tester.pumpWidget(transcript(feed));
      await tester.pumpAndSettle();
      final scroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      scroll.jumpTo(scroll.position.minScrollExtent + 1940.75);
      await tester.pumpAndSettle();
      final visible = find.textContaining('Message ').hitTestable().first;
      final y = tester.getTopLeft(visible).dy;
      final label = tester.widget<Text>(visible).data!;
      await tester.pumpWidget(const SizedBox());
      expect(feed.place, isNotNull);
      final saved = feed.place!;
      expect(saved.seq, lessThan(100));
      await tester.runAsync(() async {
        feed.dispose();
        await cache.close();
        expect(await cache.readPlace(owner, 'different'), isNull);
        expect(await cache.readPlace('other', 'viewed'), isNull);
        feed = await open(
          cache,
          (_) async => throw const SocketException('offline'),
        );
        await feed.findingPlace;
        await feed.cacheReady;
        expect(feed.items.length, lessThanOrEqualTo(100));
      });
      await tester.pumpWidget(transcript(feed));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text(label)).dy, closeTo(y, 0.01));
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        final gap = feed.gapsBefore.single;
        final after = feed.items[gap - 1].seq;
        await feed.fillGap(after);
        expect(feed.items[gap].seq, after + 1);
        await cache.forget(owner, 'viewed');
        expect(await cache.readPlace(owner, 'viewed'), isNull);
      });
    },
  );

  test('large disk history waits for the slide and keeps live edits', () async {
    final root = await Directory.systemTemp.createTemp('caldo-opening');
    addTearDown(() => root.delete(recursive: true));
    final cache = ChatHistoryCache(root: Future.value(root.path));
    addTearDown(cache.close);
    final owner = chatCacheKey(['https://cache.invalid/storage/v1', 'me']);
    final long = 'long output ' * 10000;
    await cache.rememberItems(owner, 'viewed', [
      ChatItem.fromJson(row('older', 1, long)),
      ChatItem.fromJson(row('latest', 2, 'old')),
    ]);
    final entrance = Completer<void>();
    final feed = await open(
      cache,
      (_) async => throw const SocketException('offline'),
      entrance: entrance.future,
    );
    await cache.readItems(owner, 'viewed');
    expect(feed.items, isEmpty);
    feed.hearItem(row('latest', 2, 'live'));
    expect(feed.items.single.text, 'live');
    entrance.complete();
    await feed.cacheReady;
    expect(feed.items.map((item) => item.text), [long, 'live']);
  });

  Map<String, dynamic> deleted(String id, int seq) => {
    'id': id,
    'seq': seq,
    'kind': 'note',
    'body': {'deleted': true},
  };

  test(
    'deletion wins over delayed pages, stream replay and reopening offline',
    () async {
      final root = await Directory.systemTemp.createTemp('caldo-deleted');
      addTearDown(() => root.delete(recursive: true));
      final cache = ChatHistoryCache(root: Future.value(root.path));
      addTearDown(cache.close);
      final old = row('message', 2, 'Deleted words');
      final remote = Completer<List<Map<String, dynamic>>>();
      final feed = await open(
        cache,
        (_) => remote.future,
        closeAtTeardown: false,
      );
      await feed.cacheReady;
      feed.hear({'id': 'message', 'at': 0, 'text': 'Deleted'});
      feed.hearItem(old);
      feed.hearItem(deleted('message', 2));
      remote.complete([old, row('kept', 1, 'Visible')]);
      await feed.readBack(pages: 0);
      feed.hearItem(old);
      feed.hear({'id': 'message', 'at': 0, 'text': 'Deleted'});
      expect(feed.items.single.text, 'Visible');
      expect(feed.loadedShared, isEmpty);
      expect(feed.pieces.value, isEmpty);
      expect(feed.latestConfirmedSeq, 2);
      feed.dispose();
      await cache.close();

      final offline = await open(
        cache,
        (_) async => throw const SocketException('offline'),
      );
      await offline.cacheReady;
      offline.hearItem(old);
      expect(offline.items.single.text, 'Visible');
      expect(offline.latestConfirmedSeq, 2);
    },
  );

  for (final duplicateOnly in [false, true]) {
    test(
      'a cached deletion replaces replay on reopen (only duplicates $duplicateOnly)',
      () async {
        final root = await Directory.systemTemp.createTemp('caldo-replay');
        addTearDown(() => root.delete(recursive: true));
        final cache = ChatHistoryCache(root: Future.value(root.path));
        addTearDown(cache.close);
        final owner = chatCacheKey(['https://cache.invalid/storage/v1', 'me']);
        await cache.rememberItems(owner, 'viewed', [
          ChatItem.fromJson(deleted('message', 2)),
          ChatItem.fromJson(row('kept', 3, 'Visible')),
        ]);
        late SupabaseClient client;
        final feed = await open(
          cache,
          (_) async => throw const SocketException('offline'),
          onClient: (value) => client = value,
          closeAtTeardown: false,
        );
        final replay = row('message', 2, 'Deleted words');
        feed.hearItem(replay);
        if (duplicateOnly) feed.hearItem(row('kept', 3, 'Live'));
        expect(feed.items.first.text, 'Deleted words');
        var notified = false;
        feed.addListener(() {
          if (feed.items.length == 1) notified = true;
        });
        await feed.cacheReady;
        final expected = duplicateOnly ? 'Live' : 'Visible';
        expect(feed.items.single.text, expected);
        expect(notified, isTrue);
        feed.dispose();

        final reopened = TalkFeed(
          client,
          'viewed',
          client.channel('chat:viewed'),
          () {},
          photoReady: () async {},
          disk: cache,
        );
        addTearDown(reopened.dispose);
        expect(reopened.items.map((item) => item.text), [expected]);
        reopened.hearItem(replay);
        expect(reopened.loadedShared, isEmpty);
      },
    );
  }

  test('cached deletions suppress early streams and later fragments', () async {
    final root = await Directory.systemTemp.createTemp('caldo-deleted-live');
    addTearDown(() => root.delete(recursive: true));
    final cache = ChatHistoryCache(root: Future.value(root.path));
    addTearDown(cache.close);
    final owner = chatCacheKey(['https://cache.invalid/storage/v1', 'me']);
    await cache.rememberItems(owner, 'viewed', [
      ChatItem.fromJson(deleted('message', 2)),
      ChatItem.fromJson(deleted('writing', 3)),
    ]);
    final offline = await open(
      cache,
      (_) async => throw const SocketException('offline'),
    );
    offline.hearItem(row('message', 2, 'Deleted words'));
    offline.hear({'id': 'writing', 'at': 0, 'text': 'Deleted stream'});
    expect(offline.pieces.value, isNotEmpty);
    await offline.cacheReady;
    expect(offline.items, isEmpty);
    expect(offline.pieces.value, isEmpty);
    offline.hear({'id': 'writing', 'at': 0, 'text': 'Deleted stream again'});
    expect(offline.pieces.value, isEmpty);
  });

  test(
    'cached unread search crosses a full page of deleted messages',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'caldo-deleted-unread',
      );
      addTearDown(() => root.delete(recursive: true));
      final cache = ChatHistoryCache(root: Future.value(root.path));
      addTearDown(cache.close);
      final owner = chatCacheKey(['https://cache.invalid/storage/v1', 'me']);
      await cache.rememberItems(owner, 'viewed', [
        ChatItem.fromJson(row('first', 1, 'First unread')),
        for (var seq = 2; seq <= 51; seq++)
          ChatItem.fromJson(deleted('m$seq', seq)),
        for (var seq = 52; seq <= 101; seq++)
          ChatItem.fromJson(row('m$seq', seq, 'Later')),
      ]);
      final offline = await open(
        cache,
        (_) async => throw const SocketException('offline'),
      );
      await offline.cacheReady;
      expect(offline.items.first.seq, 52);
      await offline.readCachedBack(seq: 0);
      expect(offline.items.first.text, 'First unread');
      expect(offline.needsEarlierCache(seq: 0), isFalse);
      expect(offline.gapsBefore, isEmpty);
    },
  );

  test(
    'cached edit notices cover their positions without adding rows',
    () async {
      final root = await Directory.systemTemp.createTemp('caldo-edits');
      addTearDown(() => root.delete(recursive: true));
      final cache = ChatHistoryCache(root: Future.value(root.path));
      addTearDown(cache.close);
      final owner = chatCacheKey(['https://cache.invalid/storage/v1', 'me']);
      await cache.rememberItems(owner, 'viewed', [
        const ChatItem(
          id: 'u1',
          seq: 1,
          kind: 'user',
          body: {'text': 'Corrected', 'edited': true},
        ),
        const ChatItem(
          id: 'u2',
          seq: 2,
          kind: 'user',
          body: {'text': 'See https://old.invalid', 'edit': 'u1'},
        ),
        ChatItem.fromJson(row('reply', 3, 'Reply')),
        ChatItem.fromJson(row('later', 5, 'Later')),
      ]);
      final feed = await open(
        cache,
        (_) async => throw const SocketException('offline'),
      );
      await feed.cacheReady;
      expect(feed.items.map((item) => item.text), [
        'Corrected',
        'Reply',
        'Later',
      ]);
      expect(feed.loadedShared, isEmpty);
      expect(feed.continuousToReply(1), isTrue);
      expect(feed.continuousToReply(3), isFalse);
      expect(feed.gapsBefore, {2});
    },
  );

  test(
    'offline history skips deleted pages without showing false gaps',
    () async {
      final root = await Directory.systemTemp.createTemp('caldo-deleted-pages');
      addTearDown(() => root.delete(recursive: true));
      final cache = ChatHistoryCache(root: Future.value(root.path));
      addTearDown(cache.close);
      final owner = chatCacheKey(['https://cache.invalid/storage/v1', 'me']);
      await cache.rememberItems(owner, 'viewed', [
        ChatItem.fromJson(row('kept1', 1, 'First')),
        ChatItem.fromJson(deleted('second', 2)),
        ChatItem.fromJson(row('kept3', 3, 'Third')),
        for (var seq = 4; seq <= 53; seq++)
          ChatItem.fromJson(deleted('m$seq', seq)),
      ]);
      final offline = await open(
        cache,
        (_) async => throw const SocketException('offline'),
      );
      await offline.cacheReady;
      expect(offline.items.map((item) => item.text), ['First', 'Third']);
      expect(offline.gapsBefore, isEmpty);
    },
  );

  test(
    'search loads one distant range without moving the latest cursor',
    () async {
      final reads = <String?>[];
      final feed = await open(ChatHistoryCache(), (query) async {
        reads.add(query['seq']);
        if (query['seq'] == 'lt.99') return [row('earlier', 98, 'Earlier')];
        if (query['seq'] == 'gte.84') {
          return [
            row('before', 99, 'Before'),
            row('match', 100, 'Right one'),
            row('after', 101, 'After'),
          ];
        }
        return [for (var i = 5015; i >= 5000; i--) row('m$i', i, 'New')];
      });
      final target = ChatItem.fromJson(row('match', 100, 'Preview'));
      expect((await feed.searchResult(target))?.text, 'Right one');
      expect(reads, [null, 'gte.84']);
      expect(feed.gapsBefore, {3});
      expect(feed.reaches(seq: 100), isFalse);
      expect(feed.latestConfirmedSeq, 5015);
      feed.wantAboveViewport();
      await Future<void>.delayed(Duration.zero);
      expect(reads.last, 'lt.99');
      expect(feed.items.first.seq, 98);
      feed.wantAboveViewport();
      expect(reads, [null, 'gte.84', 'lt.99']);
      feed.hearItem(deleted('match', 100));
      expect(await feed.searchResult(target), isNull);
      expect(feed.items.map((item) => item.id), isNot(contains('match')));
    },
  );

  test(
    'reply jumps fetch older pages on demand and stop on a failed read',
    () async {
      var offline = true;
      final feed = await open(ChatHistoryCache(), (query) async {
        if (query['seq'] == 'lt.2') {
          if (offline) throw const SocketException('offline');
          return [row('source', 1, 'Original')];
        }
        return [for (var seq = 17; seq >= 2; seq--) row('m$seq', seq, 'Later')];
      });
      await feed.readBack(pages: 0);
      expect(feed.items.first.seq, 2);
      expect(await feed.loadOlderForReply(), isFalse);
      offline = false;
      expect(await feed.loadOlderForReply(), isTrue);
      expect(feed.items.first.id, 'source');
      expect(await feed.loadOlderForReply(), isFalse);
    },
  );

  test('a page of deleted messages still reaches older history', () async {
    final feed = await open(ChatHistoryCache(), (query) async {
      if (query['seq'] == 'lt.2') return [row('kept', 1, 'Visible')];
      return [for (var seq = 17; seq >= 2; seq--) deleted('m$seq', seq)];
    });
    await feed.readBack(pages: 0);
    expect(feed.historyComplete, isTrue);
    expect(feed.items.single.text, 'Visible');
    expect(feed.latestConfirmedSeq, 17);
  });

  test(
    'a fresh client opens cached history and then reconciles the server page',
    () async {
      final root = await Directory.systemTemp.createTemp('caldo-history');
      addTearDown(() => root.delete(recursive: true));
      ChatHistoryCache disk() =>
          ChatHistoryCache(root: Future.value(root.path));
      final firstCache = disk();
      final first = await open(
        firstCache,
        (_) async => [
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

      await firstCache.close();
      final remote = Completer<List<Map<String, dynamic>>>();
      addTearDown(() {
        if (!remote.isCompleted) remote.complete([]);
      });
      final reopenedCache = disk();
      // Flush writes queued by feed disposal before removing the directory.
      addTearDown(() async {
        await reopenedCache.close();
      });
      final reopened = await open(reopenedCache, (_) => remote.future);
      final anotherAccount = await open(
        reopenedCache,
        (_) => remote.future,
        user: 'other',
      );
      final anotherServer = await open(
        reopenedCache,
        (_) => remote.future,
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

  test('paging offline survives restart, short refresh and deletion', () async {
    final root = await Directory.systemTemp.createTemp('caldo-pages');
    addTearDown(() => root.delete(recursive: true));
    ChatHistoryCache disk() => ChatHistoryCache(root: Future.value(root.path));
    final owner = chatCacheKey(['https://cache.invalid/storage/v1', 'me']);
    var online = true;
    var latest = 123;
    Future<List<Map<String, dynamic>>> page(Map<String, String> query) async {
      if (!online) throw const SocketException('offline');
      final cursor = query['seq'];
      final end = cursor == null ? latest : int.parse(cursor.substring(3)) - 1;
      final limit = int.parse(query['limit']!);
      return [
        for (var seq = end; seq > end - limit && seq > 0; seq--)
          row('m$seq', seq, 'Message $seq'),
      ];
    }

    final firstCache = disk();
    final first = await open(firstCache, page, closeAtTeardown: false);
    await first.readBack(seq: 0);
    expect(first.items, hasLength(123));
    first.dispose();
    await firstCache.close();

    // Refresh only the latest 16 rows before going offline.
    latest++;
    final refreshedCache = disk();
    final refreshed = await open(refreshedCache, page, closeAtTeardown: false);
    await refreshed.readBack(pages: 0);
    expect(refreshed.items.last.seq, 124);
    refreshed.dispose();
    await refreshedCache.close();

    online = false;
    final offlineCache = disk();
    addTearDown(offlineCache.close);
    late SupabaseClient client;
    final cold = await open(
      offlineCache,
      page,
      closeAtTeardown: false,
      onClient: (value) => client = value,
    );
    await cold.cacheReady;
    expect(cold.items, hasLength(50));
    cold.dispose();

    // Reopening now has the first page synchronously, even while offline.
    final offline = TalkFeed(
      client,
      'viewed',
      client.channel('chat:viewed'),
      () {},
      photoReady: () async {},
      disk: offlineCache,
    );
    addTearDown(offline.dispose);
    expect(offline.items, hasLength(50));
    expect(offline.items.last.text, 'Message 124');
    for (final total in [100, 124]) {
      offline.wantOlder();
      await offline.cacheReady;
      expect(offline.items, hasLength(total));
    }
    expect(offline.items.first.text, 'Message 1');
    expect(offline.reaches(seq: 0), isFalse);

    online = true;
    latest = 120;
    await offline.readBack(pages: 0);
    expect(offline.items, hasLength(120));
    expect(offline.items.first.text, 'Message 1');
    expect(offline.items.last.text, 'Message 120');
    expect((await offlineCache.readItems(owner, 'viewed')).last.seq, 120);
    offline.retireCache();
    await offlineCache.forget(owner, 'viewed');
    await offline.readBack(seq: 0);
    expect(await offlineCache.readItems(owner, 'viewed'), isEmpty);
  });

  test(
    'old snapshots upgrade offline and remain after 48 later chats',
    () async {
      final root = await Directory.systemTemp.createTemp('caldo-upgrade');
      addTearDown(() => root.delete(recursive: true));
      final dir = await Directory('${root.path}/chat-history-v1').create();
      final owner = chatCacheKey(['server', 'me']);
      final name = '${dir.path}/${owner}_${chatCacheKey(['old'])}';
      await File('$name.chat').writeAsString(jsonEncode({'id': 'old'}));
      await File(
        '$name.items',
      ).writeAsString(jsonEncode([row('m1', 1, 'Saved')]));
      final cache = ChatHistoryCache(root: Future.value(root.path));
      addTearDown(cache.close);
      for (var i = 0; i < 48; i++) {
        await cache.rememberChat(owner, 'chat$i', {'id': 'chat$i'});
      }
      expect(await cache.readChats(owner), hasLength(49));
      expect((await cache.readItems(owner, 'old')).single.text, 'Saved');
      await cache.forget(owner, 'old');
      await cache.close();
      expect(await cache.readChats(owner), hasLength(48));
      expect(await cache.readItems(owner, 'old'), isEmpty);
    },
  );

  test(
    'disconnected pages stay marked through a delayed fetch and reopen',
    () async {
      final root = await Directory.systemTemp.createTemp('caldo-disconnected');
      addTearDown(() => root.delete(recursive: true));
      final cache = ChatHistoryCache(root: Future.value(root.path));
      addTearDown(cache.close);
      final owner = chatCacheKey(['https://cache.invalid/storage/v1', 'me']);
      await cache.rememberItems(owner, 'viewed', [
        for (var seq = 1; seq <= 123; seq++)
          ChatItem.fromJson(row('m$seq', seq, 'Message $seq')),
      ]);
      final older = Completer<void>();
      final reopen = Completer<void>();
      var reopening = false;
      Future<List<Map<String, dynamic>>> page(Map<String, String> query) async {
        final cursor = query['seq'];
        if (reopening) await reopen.future;
        if (cursor != null) await older.future;
        final end = cursor == null ? 223 : int.parse(cursor.substring(3)) - 1;
        final limit = int.parse(query['limit']!);
        return [
          for (var seq = end; seq > end - limit && seq > 0; seq--)
            row('m$seq', seq, 'Message $seq'),
        ];
      }

      void checkGap(TalkFeed feed, int upper) {
        final i = feed.gapsBefore.single;
        expect(feed.items[i - 1].seq, 123);
        expect(feed.items[i].seq, upper);
        expect(feed.reaches(seq: 123), isFalse);
      }

      late SupabaseClient client;
      final feed = await open(
        cache,
        page,
        closeAtTeardown: false,
        onClient: (value) => client = value,
      );
      await feed.readBack(pages: 0);
      await feed.cacheReady;
      feed.wantOlder();
      await feed.cacheReady;
      checkGap(feed, 208);
      older.complete();
      await feed.readBack(seq: 177);
      checkGap(feed, 178);
      feed.dispose();

      reopening = true;
      final warm = TalkFeed(
        client,
        'viewed',
        client.channel('chat:viewed'),
        () {},
        photoReady: () async {},
        disk: cache,
      );
      checkGap(warm, 178);
      warm.dispose();
      await cache.close();
      final cold = await open(cache, page);
      await cold.cacheReady;
      checkGap(cold, 178);
      reopen.complete();
      await cold.readBack(pages: 0);
      checkGap(cold, 178);
      await cold.readBack(seq: 123);
      // One 200-row backfill joins the pages without reading to the start.
      expect(cold.gapsBefore, isEmpty);
      expect(
        cold.items.map((item) => item.seq),
        List.generate(216, (i) => i + 8),
      );
      await cold.readBack(seq: 0);
      expect(cold.items.first.seq, 1);
    },
  );

  for (final savedTail in [true, false]) {
    testWidgets(
      'opens at the first unread reply after a gap in the ${savedTail ? 'cached' : 'incoming'} page',
      (tester) async {
        tester.view.physicalSize = const Size(390, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final key = ChatUnread.seenKey('viewed');
        SharedPreferences.setMockInitialValues({key: 9});
        final counts = ChatUnread();
        final latest = Completer<void>();
        final older = Completer<void>();
        Map<String, dynamic> message(int seq) =>
            row('m$seq', seq, 'Message $seq\n\nline\n\nline\n\nline')
              ..['kind'] = seq == 10 ? 'user' : 'text';
        late TalkFeed feed;
        await tester.runAsync(() async {
          final root = await Directory.systemTemp.createTemp(
            'caldo-unread-gap',
          );
          final cache = WidgetChatCache(root.path);
          addTearDown(() async {
            if (!latest.isCompleted) latest.complete();
            if (!older.isCompleted) older.complete();
            await cache.close();
            await root.delete(recursive: true);
          });
          final owner = chatCacheKey([
            'https://cache.invalid/storage/v1',
            'me',
          ]);
          await cache.rememberItems(owner, 'viewed', [
            for (var i = 0; i <= 10; i++) ChatItem.fromJson(message(i)),
            if (savedTail)
              for (var i = 30; i <= 39; i++) ChatItem.fromJson(message(i)),
          ]);
          feed = await open(cache, (query) async {
            if (query['seq'] == null) {
              await latest.future;
              return [for (var i = 44; i >= 29; i--) message(i)];
            }
            await older.future;
            return [for (var i = 28; i >= 0; i--) message(i)];
          });
          await feed.cacheReady;
        });
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: TalkView(
                feed: feed,
                unread: counts,
                working: false,
                onAnswer: (_, _, _) {},
              ),
            ),
          ),
        );
        await tester.pump();
        final later = find.textContaining('Message 30').hitTestable();
        expect(later, findsNothing);
        await tester.runAsync(() async {
          latest.complete();
          await feed.readBack(pages: 0);
        });
        await tester.pump();
        expect(feed.reaches(seq: 9), isFalse);
        expect(later, findsNothing);
        older.complete();
        for (var i = 0; i < 50 && !feed.reaches(seq: 9); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(feed.reaches(seq: 9), isTrue);
        expect(find.textContaining('Message 11').hitTestable(), findsOneWidget);
        expect(later, findsNothing);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        final through = (await SharedPreferences.getInstance()).getInt(key)!;
        expect(through, inInclusiveRange(11, 20));
        expect(counts.of('viewed'), 44 - through);
      },
    );
  }

  testWidgets('a cached break can fetch the missing page', (tester) async {
    final head = Completer<void>();
    final backfill = Completer<void>();
    late TalkFeed feed;
    await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('caldo-break');
      final cache = WidgetChatCache(root.path);
      final owner = chatCacheKey(['https://cache.invalid/storage/v1', 'me']);
      await cache.rememberItems(owner, 'viewed', [
        for (final seq in [1, 21])
          ChatItem.fromJson(row('m$seq', seq, 'Message $seq')),
      ]);
      addTearDown(() async {
        if (!head.isCompleted) head.complete();
        if (!backfill.isCompleted) backfill.complete();
        await cache.close();
        await root.delete(recursive: true);
      });
      feed = await open(cache, (query) async {
        if (query['seq'] == null) {
          await head.future;
          return [
            for (var seq = 21; seq >= 6; seq--)
              row('m$seq', seq, 'Message $seq'),
          ];
        }
        await backfill.future;
        return [
          for (var seq = 5; seq >= 1; seq--) row('m$seq', seq, 'Message $seq'),
        ];
      });
      await feed.cacheReady;
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TalkView(feed: feed, working: false, onAnswer: (_, _, _) {}),
        ),
      ),
    );
    final gap = find.text('Load missing messages');
    expect(gap.hitTestable(), findsOneWidget);
    expect(
      tester.getBottomLeft(find.text('Message 1')).dy,
      lessThanOrEqualTo(tester.getTopLeft(gap).dy),
    );
    expect(
      tester.getTopLeft(find.text('Message 21')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(gap).dy),
    );
    await tester.tap(gap);
    await tester.pump();
    await tester.runAsync(() async {
      head.complete();
      await feed.readBack(pages: 0);
      backfill.complete();
    });
    for (var i = 0; i < 50 && !feed.historyComplete; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(feed.items.map((item) => item.seq), List.generate(21, (i) => i + 1));
    expect(gap, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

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
