import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:caldo/services/agents.dart';
import 'package:caldo/services/chat_cache.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactory, databaseFactoryFfi, sqfliteFfiInit;
import 'package:supabase/supabase.dart';

Map<String, dynamic> _chat(String id, {String state = 'idle', String? at}) => {
  'id': id,
  'worker_id': 'pc',
  'agent': 'claude',
  'state': state,
  'title': id,
  'context': 'Long words $id',
  'updated_at': at ?? '2026-11-20T10:00:00Z',
};

PostgresChangePayload _change(
  PostgresChangeEvent type, {
  Map<String, dynamic> row = const {},
  Map<String, dynamic> old = const {},
}) => PostgresChangePayload(
  schema: 'public',
  table: 'chats',
  commitTimestamp: DateTime(2026),
  eventType: type,
  newRecord: row,
  oldRecord: old,
  errors: null,
);

void main() {
  // The list counts each chat's unread items, kept in prefs.
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));
  late SupabaseClient client;
  final asked = <String>[];
  // How many of the latest chats the server has.
  var latest = 200;
  var newer = 0;
  // Holds the chats back until completed.
  Completer<void>? chatsHeld;
  Completer<void>? historyHeld;
  Completer<void>? insertHeld;
  Completer<void>? startHeld;
  var waiting = false;
  String? startReadback;
  Completer<bool>? deleteHeld;
  final deletes = <String>[];
  Completer<void>? accountsHeld;
  var withHistory = false;
  var historyFailed = false;
  var chatsFailed = false;
  final removedHistory = <String>{};
  const recentAt = '2026-11-25T10:00:00.123456Z';
  const reconnectAt = '2026-11-26T10:00:00.654321Z';
  const olderAt = '2026-11-23T10:00:00.456789Z';

  List<Map<String, dynamic>> history() => [
    _chat('zzz-tie', state: 'ended', at: recentAt),
    for (var i = 0; i < 104; i++)
      {
        ..._chat(
          'past${i.toString().padLeft(3, '0')}',
          state: 'ended',
          at: olderAt,
        ),
        if (i.isOdd) 'project_id': 'work',
        if (i == 9)
          'chat_pulls': [
            {'chat_id': 'past009'},
          ],
      },
  ];

  List<Map<String, dynamic>> recent() => [
    for (var i = 0; i < newer; i++)
      {
        ..._chat(
          'incoming${i.toString().padLeft(3, '0')}',
          state: 'ended',
          at: reconnectAt,
        ),
        if (i.isOdd) 'project_id': 'work',
      },
    for (var i = 0; i < latest; i++)
      _chat(
        i == 0 ? 'new' : 'new${i.toString().padLeft(3, '0')}',
        state: waiting && i == 0 ? 'waiting' : 'finished',
        at: recentAt,
      ),
  ];

  setUp(() async {
    asked.clear();
    latest = 200;
    newer = 0;
    chatsHeld = null;
    historyHeld = null;
    insertHeld = null;
    startHeld = null;
    waiting = false;
    startReadback = null;
    deleteHeld = null;
    deletes.clear();
    accountsHeld = null;
    withHistory = false;
    historyFailed = false;
    chatsFailed = false;
    removedHistory.clear();
    client = SupabaseClient(
      'https://example.invalid',
      'anon',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      realtimeClientOptions: RealtimeClientOptions(
        transport: (_, _) => throw StateError('Realtime unavailable'),
      ),
      httpClient: MockClient((request) async {
        asked.add(request.url.toString());
        final path = request.url.path;
        final query = request.url.queryParameters;
        if (path == '/rest/v1/chats') {
          if (request.method == 'PATCH') {
            expect(query['state'], 'eq.waiting');
            expect(jsonDecode(request.body)['state'], 'new');
            await startHeld?.future;
            if (startReadback == 'running') {
              throw http.ClientException('Lost reply');
            }
            return http.Response(
              jsonEncode([
                if (startReadback == null)
                  {'state': 'new', 'updated_at': reconnectAt},
              ]),
              200,
              request: request,
            );
          }
          if (query['id'] == 'eq.new' && startReadback != null) {
            return http.Response(
              jsonEncode([
                {'state': startReadback, 'updated_at': reconnectAt},
              ]),
              200,
              request: request,
            );
          }
          if (request.method == 'DELETE') {
            deletes.add(query['id']!);
            if (await deleteHeld?.future == false) {
              return http.Response(
                '{"message":"Refused"}',
                400,
                request: request,
              );
            }
            return http.Response('', 204, request: request);
          }
          if (request.method == 'POST') {
            final row = jsonDecode(request.body) as Map;
            await insertHeld?.future;
            return http.Response(
              jsonEncode(_chat(row['id'], state: 'new')),
              201,
              request: request,
            );
          }
          await chatsHeld?.future;
          if (chatsFailed || historyFailed && query.containsKey('id')) {
            return http.Response(
              '{"message":"Could not read chats"}',
              400,
              request: request,
            );
          }
        }
        if (path == '/rest/v1/agent_accounts') await accountsHeld?.future;
        if (path == '/rest/v1/workers') {
          return http.Response(
            jsonEncode([
              {
                'id': 'pc',
                'name': 'Desk',
                'seen_at': DateTime.now()
                    .subtract(const Duration(minutes: 5))
                    .toUtc()
                    .toIso8601String(),
              },
            ]),
            200,
            request: request,
          );
        }
        if (path == '/rest/v1/rpc/chat_list_head') {
          return http.Response(
            '{"code":"PGRST202","message":"Missing RPC"}',
            404,
            request: request,
          );
        }
        if (path == '/rest/v1/rpc/chat_unread_counts') {
          final anchors =
              (jsonDecode(request.body) as Map)['p_anchors'] as List;
          return http.Response(
            jsonEncode([
              for (final anchor in anchors)
                {'chat_id': (anchor as Map)['chat_id'], 'unread': 0},
            ]),
            200,
            request: request,
          );
        }
        final List<Object> rows;
        if (path != '/rest/v1/chats') {
          rows = [];
        } else if (query.containsKey('state')) {
          // Two hundred newer ones would leave the old running chat out.
          rows = [_chat('old', state: 'running')];
        } else if (query['id'] case final keys?) {
          rows = [
            for (final row in [...recent(), if (withHistory) ...history()])
              if (keys.contains('"${row['id']}"') &&
                  !removedHistory.contains(row['id']))
                row,
          ];
        } else if (query['or'] case final after?) {
          await historyHeld?.future;
          if (historyFailed) {
            return http.Response(
              '{"message":"Could not read history"}',
              400,
              request: request,
            );
          }
          final boundary = RegExp(
            r'updated_at\.lt\.([^,]+),and\(updated_at\.eq\.[^,]+,id\.gt\.([^\)]+)\)',
          ).firstMatch(after)!;
          final at = boundary[1]!;
          final id = boundary[2]!;
          final stop = RegExp(
            r'updated_at\.gt\.([^,]+),and\(updated_at\.eq\.[^,]+,id\.lt\.([^\)]+)\)',
          ).firstMatch(after);
          int compare(Map<String, dynamic> row, String at, String id) {
            final time = at.compareTo(row['updated_at'] as String);
            return time != 0 ? time : (row['id'] as String).compareTo(id);
          }

          rows = [
            for (final row in [...recent(), if (withHistory) ...history()])
              if (query['project_id'] == null ||
                  query['project_id'] == "eq.${row['project_id']}")
                if (compare(row, at, id) > 0 &&
                    (stop == null || compare(row, stop[1]!, stop[2]!) < 0))
                  row,
          ].take(int.parse(query['limit']!)).toList();
        } else {
          rows = recent().take(int.parse(query['limit']!)).toList();
        }
        return http.Response(jsonEncode(rows), 200, request: request);
      }),
    );
    await client.auth.recoverSession(
      jsonEncode({
        'access_token': 'token',
        'token_type': 'bearer',
        'user': {'id': 'me'},
      }),
    );
    Agents.instance.clientForTest = client;
  });

  tearDown(() async {
    Agents.instance.clientForTest = null;
    await Agents.instance.load();
    await client.dispose();
  });

  test(
    'a remote project change replaces the list snapshot even on removal',
    () async {
      latest = 1;
      final agents = Agents.instance;
      await agents.load();
      void update(Map<String, dynamic> fields) => agents.heard(
        'chats',
        _change(PostgresChangeEvent.update, row: {'id': 'new', ...fields}),
      );
      update({
        'project_id': 'old',
        'project_name': 'Before',
        'project_colour': 'blue',
      });
      update({
        'project_id': 'work',
        'project': {'name': 'Work', 'colour': null},
      });
      expect(agents.chat('new')!.projectName, 'Work');
      expect(agents.chat('new')!.projectColour, isNull);
      update({'project_id': null, 'project': null});
      expect(agents.chat('new')!.projectName, isNull);
      expect(agents.chat('new')!.projectColour, isNull);
    },
  );

  test('deleting a starting chat hides it before the insert settles', () async {
    latest = 1;
    final agents = Agents.instance;
    await agents.load();
    insertHeld = Completer<void>();
    final chat = await agents.start(worker: 'pc', agent: 'codex');
    expect(agents.listedChats, contains(chat));
    final removal = agents.remove(chat.id);
    expect(agents.listedChats.single.id, 'new');
    await Future<void>.delayed(Duration.zero);
    expect(deletes, isEmpty);
    insertHeld!.complete();
    await removal;
    expect(deletes, ['in.("${chat.id}")']);
    expect(agents.chat(chat.id), isNull);
  });

  test(
    'a delete waiting for creation stays with the original account',
    () async {
      latest = 1;
      final agents = Agents.instance;
      await agents.load();
      insertHeld = Completer<void>();
      final chat = await agents.start(worker: 'pc', agent: 'codex');
      final removal = agents.remove(chat.id);
      await Future<void>.delayed(Duration.zero);
      await client.auth.recoverSession(
        jsonEncode({
          'access_token': 'other-token',
          'token_type': 'bearer',
          'user': {'id': 'other'},
        }),
      );
      insertHeld!.complete();
      await expectLater(removal, throwsStateError);
      expect(deletes, isEmpty);
    },
  );

  test('a refused delete reveals live updates and keeps the draft', () async {
    latest = 2;
    final agents = Agents.instance;
    await agents.load();
    agents.heard(
      'chats',
      _change(
        PostgresChangeEvent.insert,
        row: {..._chat('child'), 'parent_id': 'new'},
      ),
    );
    final draft = agents.draftOf('child')..value = 'still writing';
    deleteHeld = Completer<bool>();
    final removal = agents.remove('new');
    expect(agents.listedChats.single.id, 'new001');
    expect(agents.listedChats, same(agents.listedChats));
    expect(agents.childrenOf('new'), isEmpty);
    await agents.remove('child');
    agents.heard(
      'chats',
      _change(
        PostgresChangeEvent.update,
        row: {'id': 'new', 'state': 'running'},
      ),
    );
    expect(agents.listedChats.single.id, 'new001');
    deleteHeld!.complete(false);
    await expectLater(removal, throwsA(isA<PostgrestException>()));
    expect(deletes, ['in.("new","child")']);
    expect(agents.listedChats, hasLength(3));
    expect(agents.chat('new')?.state, ChatState.running);
    expect(agents.childrenOf('new').single.id, 'child');
    expect(agents.draftOf('child'), same(draft));
    expect(draft.value, 'still writing');
    draft.value = '';
  });

  test('a stale launch refresh cannot bring back a deleted chat', () async {
    latest = 2;
    final agents = Agents.instance;
    await agents.load();
    chatsHeld = Completer<void>();
    final refresh = agents.load();
    await agents.remove('new');
    chatsHeld!.complete();
    await refresh;
    expect(agents.listedChats.single.id, 'new001');
    expect(agents.chat('new'), isNull);
  });

  test(
    'opening a message visits its older chat without paging the list',
    () async {
      withHistory = true;
      final agents = Agents.instance;
      await agents.load();
      final search = agents.searchMessages('words', 'work', () {})!;
      addTearDown(search.dispose);
      expect(agents.chat('past009'), isNull);
      final found = await agents.chatForMessage(search, 'past009');
      expect(found?.id, 'past009');
      expect(agents.chat('past009'), found);
      expect(agents.chat('past010'), isNull);
      await agents.load();
      expect(agents.chat('past009'), isNotNull);
      search.dispose();
      expect(await agents.chatForMessage(search, 'past011'), isNull);
    },
  );

  test(
    'the list prepares two live shells and shares their private channels',
    () async {
      latest = 2;
      final agents = Agents.instance;
      await agents.load();
      addTearDown(() => agents.prepareShells(const []));
      for (final id in ['ended', 'one', 'two', 'three']) {
        agents.heard(
          'chats',
          _change(
            PostgresChangeEvent.insert,
            row: {
              ..._chat(id, state: id == 'ended' ? 'ended' : 'running'),
              'agent': 'shell',
              'mode': 'terminal',
            },
          ),
        );
      }
      final listed = [
        for (final id in ['new', 'ended', 'one', 'two', 'three'])
          agents.chat(id)!,
      ];
      agents.prepareShells(listed);
      expect(agents.lineJoined('one'), isNull, reason: 'worker offline');
      agents.heard(
        'workers',
        _change(
          PostgresChangeEvent.update,
          row: {
            'id': 'pc',
            'seen_at': DateTime.now().toUtc().toIso8601String(),
          },
        ),
      );
      agents.prepareShells([agents.chat('one')!]);
      final channel = client.getChannels().single;
      agents.prepareShells(listed);
      expect(agents.lineJoined('new'), isNull);
      expect(agents.lineJoined('ended'), isNull);
      expect(agents.lineJoined('one'), isTrue);
      expect(agents.lineJoined('two'), isTrue);
      expect(agents.lineJoined('three'), isNull);
      expect(asked.where((u) => u.contains('/chat_out')), isEmpty);
      final first = <String>[], second = <String>[];
      final feed = agents.feed('one', first.add);
      feed.close();
      agents.prepareShells(listed);
      final reopened = agents.feed('one', second.add);
      expect(client.getChannels(), contains(channel));
      agents.prepareShells([listed.last]);
      expect(agents.lineJoined('two'), isNull);
      expect(agents.lineJoined('three'), isTrue);
      expect(agents.lineJoined('one'), isTrue, reason: 'still open');
      channel.trigger('broadcast', {
        'event': 'out',
        'payload': {'life': 1, 'seq': 0, 'at': 0, 'start': 0, 'data': 'ready'},
      });
      expect(first, isEmpty);
      expect(second, ['ready']);
      reopened.close();
      expect(agents.lineJoined('one'), isNull);
      agents.prepareShells(const []);
      expect(agents.lineJoined('three'), isNull);
      await pumpEventQueue();
    },
  );

  test('a chat still going is listed however old', () async {
    final agents = Agents.instance;
    await agents.load();
    expect(agents.chats.map((c) => c.id), containsAll(['new', 'old']));
    expect(asked.where((u) => u.contains('state=not.in.')), isNotEmpty);
  });

  Future<ChatHistoryCache> openChatCache() async {
    final root = await Directory.systemTemp.createTemp('caldo-chat-list');
    const channel = MethodChannel('caldo/backup');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => root.path);
    ChatHistoryCache.enable();
    final cache = ChatHistoryCache.instance;
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await cache.close();
      await root.delete(recursive: true);
      ChatHistoryCache.enable();
    });

    return cache;
  }

  test(
    'a first send keeps its title offline before the worker starts',
    () async {
      final cache = await openChatCache();
      final agents = Agents.instance;
      await agents.load();
      const id = 'queued-title';
      agents.heard(
        'chats',
        _change(
          PostgresChangeEvent.insert,
          row: {
            ..._chat(id, state: 'waiting'),
            'mode': 'chat',
            'title': '',
          },
        ),
      );
      final owner = chatCacheOwner(client)!;
      final sent = agents.line(id, 'Use the first six words here only');
      expect(agents.chat(id)!.name, 'Use the first six words here');
      await sent;
      await agents.line(id, 'Leave the first title alone');
      final saved = Chat.fromJson((await cache.readChats(owner)).single);
      expect(saved.name, 'Use the first six words here');
      expect(saved.title, isEmpty);
      expect(saved.state, ChatState.waiting);

      // The server can confirm the first line from another device after
      // this conversation has closed.
      agents.heard(
        'chats',
        _change(
          PostgresChangeEvent.update,
          row: {'id': id, 'first_message_excerpt': 'First on the server'},
        ),
      );
      final confirmed = Chat.fromJson((await cache.readChats(owner)).single);
      expect(confirmed.name, 'First on the server');
    },
  );

  List<Map<String, String>> chatQueries() => [
    for (final url in asked.map(Uri.parse))
      if (url.path == '/rest/v1/chats') url.queryParameters,
  ];

  Future<void> waitForList(bool Function() ready) async {
    for (var i = 0; i < 200 && !ready(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ready(), isTrue);
  }

  test(
    'Start after leaving a chat survives a delayed list and Realtime',
    () async {
      latest = 1;
      waiting = true;
      final agents = Agents.instance;
      await agents.load();
      final feed = agents.talk('new');
      startHeld = Completer<void>();
      final start = agents.startNow('new');
      feed.dispose();
      asked.clear();
      chatsHeld = Completer<void>();
      final refresh = agents.load();
      await waitForList(() => chatQueries().any((q) => q.containsKey('limit')));
      startHeld!.complete();
      expect(await start, isTrue);
      expect(agents.chat('new')?.state, ChatState.asked);
      chatsHeld!.complete();
      await refresh;
      expect(agents.chat('new')?.state, ChatState.asked);

      agents.heard(
        'chats',
        _change(PostgresChangeEvent.update, row: recent().single),
      );
      expect(agents.chat('new')?.state, ChatState.asked);
      agents.heard(
        'chats',
        _change(
          PostgresChangeEvent.update,
          row: {'id': 'new', 'state': 'running', 'session': 'claimed'},
        ),
      );
      expect(agents.chat('new')?.state, ChatState.running);
    },
  );

  test('Start updates the saved chat even when its feed has closed', () async {
    latest = 1;
    waiting = true;
    final cache = await openChatCache();
    final owner = chatCacheOwner(client)!;
    final agents = Agents.instance;
    await agents.load();
    final feed = agents.talk('new');
    final start = agents.startNow('new');
    feed.dispose();
    expect(await start, isTrue);
    expect(
      Chat.fromJson((await cache.readChats(owner)).single).state,
      ChatState.asked,
    );
  });

  test(
    'a restarted chat ignores an old exit but accepts worker recovery',
    () async {
      latest = 1;
      final agents = Agents.instance;
      await agents.load();
      void update(String state, String time) => agents.heard(
        'chats',
        _change(
          PostgresChangeEvent.update,
          row: _chat('new', state: state, at: time),
        ),
      );
      update('running', reconnectAt);
      update('ended', recentAt);
      expect(agents.chat('new')?.state, ChatState.running);
      update('ended', reconnectAt);
      expect(agents.chat('new')?.state, ChatState.ended);
    },
  );

  for (final state in [ChatState.running, ChatState.waiting]) {
    test(
      'an unconfirmed Start checks for ${state.name} without sending twice',
      () async {
        latest = 1;
        waiting = true;
        final agents = Agents.instance;
        await agents.load();
        asked.clear();
        startReadback = state.name;
        expect(await agents.startNow('new'), state == ChatState.running);
        expect(agents.chat('new')?.state, state);
        expect(agents.pendingStart('new'), isNull);
        expect(chatQueries().map((q) => q['state']), ['eq.waiting', null]);
      },
    );
  }

  test(
    'a refresh started before a chat opens keeps its live feed usable',
    () async {
      latest = 2;
      final agents = Agents.instance;
      await agents.load();
      asked.clear();
      chatsHeld = Completer<void>();
      final loading = agents.load();
      await waitForList(() => chatQueries().isNotEmpty);
      const id = 'past009';
      agents.heard(
        'chats',
        _change(
          PostgresChangeEvent.insert,
          row: {..._chat(id), 'mode': 'chat'},
        ),
      );
      final feed = agents.talk(id);
      addTearDown(feed.dispose);
      chatsHeld!.complete();
      await loading;
      expect(agents.chat(id)?.inChat, isTrue);

      // The next refresh can verify the row outside the recent page.
      withHistory = true;
      historyFailed = true;
      await agents.load();
      expect(agents.chat(id)?.inChat, isTrue);
      historyFailed = false;
      await agents.load();
      expect(agents.chat(id)?.state, ChatState.ended);
      removedHistory.add(id);
      await agents.load();
      expect(agents.chat(id), isNull);
    },
  );

  test('live changes win over delayed list and chat reads', () async {
    latest = 2;
    withHistory = true;
    final agents = Agents.instance;
    await agents.load();
    final feed = agents.talk('new');
    addTearDown(feed.dispose);
    final terminal = agents.feed('new001', (_) {});
    addTearDown(terminal.close);
    asked.clear();
    chatsHeld = Completer<void>();
    final loading = agents.load();
    final lookup = agents.readChat('past009');
    await waitForList(() => chatQueries().length == 3);
    agents.heard(
      'chats',
      _change(
        PostgresChangeEvent.update,
        row: {'id': 'new', 'title': 'Changed while loading'},
      ),
    );
    for (final id in ['new001', 'past009']) {
      agents.heard(
        'chats',
        _change(PostgresChangeEvent.delete, old: {'id': id}),
      );
    }
    chatsHeld!.complete();
    expect(await lookup, isNull);
    await loading;
    expect(agents.chat('new')?.name, 'Changed while loading');
    expect(agents.chat('new001'), isNull);
    expect(agents.chat('past009'), isNull);
  });

  test('opening Agents during startup shows the server list first', () async {
    final cache = await openChatCache();
    final owner = chatCacheOwner(client)!;
    await cache.rememberChat(owner, 'new', _chat('new', state: 'running'));
    await cache.rememberChat(owner, 'deleted', _chat('deleted'));
    latest = 2;
    final agents = Agents.instance;
    chatsHeld = Completer<void>();
    final states = <ChatState?>[];
    void changed() {
      if (agents.loaded) states.add(agents.chat('new')?.state);
    }

    agents.addListener(changed);
    addTearDown(() => agents.removeListener(changed));
    final reading = agents.load();
    try {
      await waitForList(() => chatQueries().any((q) => q.containsKey('id')));
      expect(agents.chat('deleted'), isNull);
      expect(agents.chat('new'), isNull);
      expect(agents.loaded, isFalse);
    } finally {
      chatsHeld!.complete();
      await reading;
    }
    expect(states, isNotEmpty);
    expect(states, everyElement(ChatState.finished));
    expect(agents.chat('new001'), isNotNull);
    expect(agents.chat('deleted'), isNull);
    expect((await cache.readChats(owner)).single['id'], 'new');
  });

  test(
    'entering Agents shares the pending read on launch and resume',
    () async {
      latest = 2;
      final agents = Agents.instance;
      for (final resumed in [false, true]) {
        asked.clear();
        if (resumed) newer++;
        chatsHeld = Completer<void>();
        agents.readAhead(resumed: resumed);
        await waitForList(() => chatQueries().isNotEmpty);
        agents.readAhead();
        agents.watch();
        try {
          expect(agents.loaded, isFalse);
          chatsHeld!.complete();
          await waitForList(() => agents.loaded);
          expect(chatQueries(), hasLength(1));
          expect(agents.chats, hasLength(resumed ? 3 : 2));
        } finally {
          agents.unwatch();
        }
      }
    },
  );

  test('unverified saved rows stay out of a successful list', () async {
    final cache = await openChatCache();
    final owner = chatCacheOwner(client)!;
    await cache.rememberChat(owner, 'unknown', _chat('unknown'));
    await cache.rememberChat(owner, 'new', _chat('new', state: 'running'));
    final agents = Agents.instance;
    historyFailed = true;
    await agents.load();
    expect(agents.chat('new')?.state, ChatState.finished);
    expect(agents.chat('unknown'), isNull);
    chatsFailed = true;
    await agents.load();
    expect(agents.chat('new')?.state, ChatState.finished);
    expect(agents.chat('unknown'), isNotNull);
  });

  test('a failed list read makes saved chats available offline', () async {
    final cache = await openChatCache();
    final owner = chatCacheOwner(client)!;
    await cache.rememberChat(owner, 'offline', _chat('offline'));
    chatsFailed = true;
    final agents = Agents.instance;
    await agents.load();
    expect(agents.loaded, isTrue);
    expect(agents.error, isNotNull);
    expect(agents.chat('offline')?.name, 'offline');
    chatsFailed = false;
    await agents.load();
    expect(agents.chat('offline'), isNull);
    expect(agents.chat('new'), isNotNull);
  });

  test(
    'a stalled server still lets saved chats open before it answers',
    () async {
      final cache = await openChatCache();
      final owner = chatCacheOwner(client)!;
      const id = 'viewed-and-deleted';
      await cache.rememberChat(owner, id, {..._chat(id), 'mode': 'chat'});
      chatsHeld = Completer<void>();
      final agents = Agents.instance;
      final restored = Completer<void>();
      void changed() {
        if (agents.chat(id) != null && !restored.isCompleted) {
          restored.complete();
        }
      }

      agents.addListener(changed);
      final reading = agents.load();
      try {
        await restored.future.timeout(const Duration(seconds: 5));
        expect(agents.loaded, isTrue);
        expect(agents.chat(id)?.name, id);
      } finally {
        agents.removeListener(changed);
        chatsHeld!.complete();
        await reading;
        // Wait for the deletion queued by the server reconciliation.
        expect(await cache.readChats(owner), isEmpty);
      }
      expect(agents.chat(id), isNull);
    },
  );

  test('fewer than two hundred are read at once, without projects', () async {
    latest = 3;
    final agents = Agents.instance;
    await agents.load();
    final chats = asked.where((u) => u.contains('/rest/v1/chats')).toList();
    // Every chat is among the latest: no second read for those still going.
    expect(chats, hasLength(1));
    final columns = Uri.parse(chats.single).queryParameters['select']!;
    // The project's copy of its info and instructions is left out, but
    // not its name and colour.
    expect(columns, isNot(contains('*')));
    expect(columns, contains('project_name:project->>name'));
    expect(columns, contains('read_seq'));
    expect(columns.split(',').map((c) => c.trim()), isNot(contains('project')));
  });

  test('a read-only Realtime change reaches the unread marker', () async {
    latest = 3;
    final agents = Agents.instance;
    await agents.load();
    await pumpEventQueue();
    final order = agents.chats.map((c) => c.id).toList();
    final activity = agents.chat('new')!.updatedAt;
    agents.heard(
      'chats',
      _change(PostgresChangeEvent.update, row: {'id': 'new', 'read_seq': 42}),
    );
    await pumpEventQueue();
    expect(agents.unread.knownSeen('new')?.seq, 42);
    expect(agents.chat('new')!.updatedAt, activity);
    expect(agents.chats.map((c) => c.id), order);
  });

  test('whether workers are there is known before the chats are', () async {
    final agents = Agents.instance;
    await agents.load();
    final chat = agents.chats.firstWhere((c) => c.id == 'old');
    chatsHeld = Completer();
    final reading = agents.load(recheckWorkers: true);
    expect(agents.checkingWorker(chat), isTrue);
    // The workers come back while the chats are still on their way.
    for (var i = 0; i < 20 && agents.checkingWorker(chat); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(agents.checkingWorker(chat), isFalse);
    chatsHeld!.complete();
    await reading;
  });

  test('chat rows appear while account details are still loading', () async {
    final agents = Agents.instance;
    accountsHeld = Completer<void>();
    final reading = agents.load();
    try {
      for (var i = 0; i < 10 && agents.chat('new') == null; i++) {
        await pumpEventQueue();
      }
      expect(agents.chat('new'), isNotNull);
      expect(agents.loaded, isTrue);
    } finally {
      accountsHeld!.complete();
      await reading;
    }
  });

  test(
    'heartbeats keep chat identity and do not request unread counts',
    () async {
      final agents = Agents.instance;
      await agents.load();
      await pumpEventQueue();
      asked.clear();
      final before = agents.chats;
      final at = DateTime.now();
      agents.heard(
        'workers',
        _change(
          PostgresChangeEvent.update,
          row: {'id': 'pc', 'seen_at': at.toUtc().toIso8601String()},
        ),
      );
      expect(agents.worker('pc')!.online, isTrue);
      expect(agents.chats, same(before));
      await pumpEventQueue();
      expect(asked, isEmpty);
    },
  );

  test("a project's name is read from its own column", () {
    final chat = Chat.fromJson({
      ..._chat('c'),
      'project_name': 'Caldo',
      'project_colour': '#336699',
    });
    expect(chat.projectName, 'Caldo');
    expect(chat.projectColour, '#336699');
  });

  test('a change heard is put in place without reading the list', () async {
    final agents = Agents.instance;
    await agents.load();
    asked.clear();
    final unrelated = agents.chat('new199');

    // An update that leaves the large context out keeps what was read.
    agents.heard(
      'chats',
      _change(
        PostgresChangeEvent.update,
        row: {
          'id': 'old',
          'agent': 'claude',
          'state': 'finished',
          'title': 'Renamed',
          'updated_at': '2026-11-26T10:00:00Z',
        },
      ),
    );
    final old = agents.chats.firstWhere((c) => c.id == 'old');
    expect(old.title, 'Renamed');
    expect(old.state, ChatState.finished);
    expect(old.context, 'Long words old');
    // Newest first.
    expect(agents.chats.first.id, 'old');
    expect(agents.chat('new199'), same(unrelated));

    agents.heard(
      'chats',
      _change(PostgresChangeEvent.insert, row: _chat('made')),
    );
    expect(agents.chats.map((c) => c.id), contains('made'));
    agents.heard(
      'chats',
      _change(PostgresChangeEvent.delete, old: {'id': 'made'}),
    );
    expect(agents.chats.map((c) => c.id), isNot(contains('made')));
    expect(asked.where((u) => u.contains('/rest/v1/chats')), isEmpty);
  });

  test(
    'history reads one bounded page with precise timestamp and ID ties',
    () async {
      withHistory = true;
      final agents = Agents.instance;
      await agents.load();
      expect(chatQueries().map((q) => q['limit']), ['200', '200']);
      expect(chatQueries().last['or'], contains('id.gt.new199'));
      expect(agents.hasOlderChats(), isTrue);
      expect(agents.chats.map((chat) => chat.id), isNot(contains('zzz-tie')));

      await agents.loadOlderChats();
      expect(chatQueries(), hasLength(3));
      final first = chatQueries().last;
      expect(first['limit'], '101');
      expect(first['offset'], isNull);
      expect(first['order'], 'updated_at.desc.nullslast,id.asc.nullslast');
      expect(first['chat_pulls.limit'], '1');
      expect(first['or'], contains('updated_at.eq.$recentAt,id.gt.new199'));
      expect(
        first['select']!.split(',').map((c) => c.trim()),
        isNot(contains('project')),
      );
      expect(
        agents.chats.map((chat) => chat.id),
        containsAll(['zzz-tie', 'past098', 'old']),
      );
      expect(agents.chats.map((chat) => chat.id), isNot(contains('past099')));
      expect(agents.openedPull('past009'), isTrue);

      await agents.loadOlderChats();
      expect(chatQueries(), hasLength(4));
      expect(
        chatQueries().last['or'],
        contains('updated_at.eq.$olderAt,id.gt.past098'),
      );
      expect(agents.chats.map((chat) => chat.id).toSet().length, 306);
      expect(agents.hasOlderChats(), isFalse);
      await agents.loadOlderChats();
      expect(
        chatQueries(),
        hasLength(4),
        reason: 'no requests after the last page',
      );

      removedHistory.add('past009');
      await agents.load();
      expect(chatQueries(), hasLength(7), reason: 'one extra history check');
      final checked = chatQueries().singleWhere((q) => q.containsKey('id'));
      expect(RegExp(r'"[^"]+"').allMatches(checked['id']!), hasLength(100));
      expect(agents.chats, hasLength(305), reason: 'refresh keeps other pages');
      expect(agents.openedPull('past009'), isFalse);
      expect(agents.chats.map((chat) => chat.id), isNot(contains('past009')));
    },
  );

  test(
    'projects have independent history and realtime deletion wins over a page',
    () async {
      withHistory = true;
      final agents = Agents.instance;
      await agents.load();
      historyHeld = Completer<void>();
      final loading = agents.loadOlderChats(project: 'work');
      expect(agents.loadingOlderChats, isTrue);
      // A second click while the page is in flight does not start another read.
      await agents.loadOlderChats(project: 'work');
      agents.heard(
        'chats',
        _change(PostgresChangeEvent.delete, old: {'id': 'past009'}),
      );
      historyHeld!.complete();
      await loading;

      expect(chatQueries(), hasLength(3));
      expect(chatQueries().last['project_id'], 'eq.work');
      expect(agents.chats.map((chat) => chat.id), contains('past011'));
      expect(agents.chats.map((chat) => chat.id), isNot(contains('past009')));
      expect(agents.hasOlderChats(project: 'work'), isFalse);
      expect(agents.hasOlderChats(), isTrue);
    },
  );

  test('a failed older page is retried with the same cursor', () async {
    withHistory = true;
    final agents = Agents.instance;
    await agents.load();
    historyFailed = true;
    await expectLater(
      agents.loadOlderChats(),
      throwsA(isA<PostgrestException>()),
    );
    final failed = chatQueries().last;
    expect(agents.loadingOlderChats, isFalse);
    expect(agents.hasOlderChats(), isTrue);

    historyFailed = false;
    await agents.loadOlderChats();
    expect(chatQueries(), hasLength(4));
    expect(chatQueries().last['or'], failed['or']);
    expect(agents.chats.map((chat) => chat.id), contains('zzz-tie'));
  });

  test(
    'a reconnect bridges more than 200 newer chats in bounded pages',
    () async {
      withHistory = true;
      final agents = Agents.instance;
      await agents.load();
      await agents.loadOlderChats();
      expect(agents.chats.map((chat) => chat.id), contains('past098'));
      expect(agents.chats.map((chat) => chat.id), isNot(contains('past099')));

      newer = 451;
      await agents.load(recheckWorkers: true);
      expect(agents.chats.map((chat) => chat.id), contains('incoming199'));
      expect(
        agents.chats.map((chat) => chat.id),
        isNot(contains('incoming200')),
      );
      asked.clear();

      for (var i = 0; i < 3; i++) {
        await agents.loadOlderChats();
      }
      final gapReads = chatQueries();
      expect(gapReads.map((q) => q['limit']), ['101', '101', '101']);
      expect(gapReads.first['or'], contains('id.gt.incoming199'));
      expect(gapReads.last['or'], contains('id.gt.incoming399'));
      expect(gapReads.every((q) => q['or']!.contains('id.lt.new')), isTrue);
      final loaded = agents.chats.map((chat) => chat.id).toList();
      expect(loaded.where((id) => id.startsWith('incoming')), hasLength(451));
      expect(loaded, hasLength(loaded.toSet().length));
      expect(loaded.indexOf('incoming450'), lessThan(loaded.indexOf('new')));
      expect(
        loaded,
        isNot(contains('past099')),
        reason: 'older cursor is kept',
      );

      await agents.loadOlderChats();
      expect(chatQueries().last['or'], contains('id.gt.past098'));
      expect(agents.chats.map((chat) => chat.id), contains('past103'));
      expect(agents.hasOlderChats(), isFalse);
    },
  );

  test(
    'a reconnect gap is offered even after a project was exhausted',
    () async {
      withHistory = true;
      final agents = Agents.instance;
      await agents.load();
      await agents.loadOlderChats(project: 'work');
      expect(agents.hasOlderChats(project: 'work'), isFalse);

      newer = 405;
      await agents.load(recheckWorkers: true);
      expect(agents.hasOlderChats(project: 'work'), isTrue);
      asked.clear();

      await agents.loadOlderChats(project: 'work');
      await agents.loadOlderChats(project: 'work');
      final reads = chatQueries();
      expect(reads.map((q) => q['project_id']), ['eq.work', 'eq.work']);
      expect(reads.map((q) => q['limit']), ['101', '101']);
      final loaded = agents.chats.map((chat) => chat.id);
      expect(loaded, containsAll(['incoming201', 'incoming403', 'past103']));
      expect(loaded, isNot(contains('incoming200')));
      expect(agents.hasOlderChats(project: 'work'), isFalse);
      expect(agents.hasOlderChats(), isTrue);

      await agents.loadOlderChats();
      expect(chatQueries().last['project_id'], isNull);
      expect(agents.chats.map((chat) => chat.id), contains('incoming200'));
      expect(
        agents.chats.map((chat) => chat.id).toSet().length,
        agents.chats.length,
      );
    },
  );
}
