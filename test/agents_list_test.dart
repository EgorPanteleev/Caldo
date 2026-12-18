import 'dart:async';
import 'dart:convert';

import 'package:caldo/services/agents.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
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
  setUp(() => SharedPreferences.setMockInitialValues({}));
  late SupabaseClient client;
  final asked = <String>[];
  // How many of the latest chats the server has.
  var latest = 200;
  // Holds the chats back until completed.
  Completer<void>? chatsHeld;
  Completer<void>? historyHeld;
  var withHistory = false;
  var historyFailed = false;
  final removedHistory = <String>{};
  const recentAt = '2026-11-25T10:00:00.123456Z';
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

  setUp(() async {
    asked.clear();
    latest = 200;
    chatsHeld = null;
    historyHeld = null;
    withHistory = false;
    historyFailed = false;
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
        if (path == '/rest/v1/chats') await chatsHeld?.future;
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
            for (final row in history())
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
          rows = [
            if (withHistory)
              for (final row in history())
                if (query['project_id'] == null ||
                    query['project_id'] == "eq.${row['project_id']}")
                  if ((row['updated_at'] as String).compareTo(at) < 0 ||
                      (row['updated_at'] == at &&
                          (row['id'] as String).compareTo(id) > 0))
                    row,
          ].take(int.parse(query['limit']!)).toList();
        } else {
          rows = [
            for (var i = 0; i < latest; i++)
              _chat(
                i == 0 ? 'new' : 'new${i.toString().padLeft(3, '0')}',
                state: 'finished',
                at: recentAt,
              ),
          ];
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
    await client.dispose();
  });

  test('a chat still going is listed however old', () async {
    final agents = Agents.instance;
    await agents.load();
    expect(agents.chats.map((c) => c.id), containsAll(['new', 'old']));
    expect(asked.where((u) => u.contains('state=not.in.')), isNotEmpty);
  });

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
    expect(columns.split(',').map((c) => c.trim()), isNot(contains('project')));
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

  List<Map<String, String>> chatQueries() => [
    for (final url in asked.map(Uri.parse))
      if (url.path == '/rest/v1/chats') url.queryParameters,
  ];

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
}
