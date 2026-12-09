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

  setUp(() async {
    asked.clear();
    latest = 200;
    chatsHeld = null;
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
        final rows = switch (path) {
          '/rest/v1/workers' => <Object>[],
          '/rest/v1/agent_accounts' => <Object>[],
          // Two hundred newer ones would leave the old running chat out.
          '/rest/v1/chats' when query.containsKey('limit') => [
            for (var i = 0; i < latest; i++)
              _chat(
                i == 0 ? 'new' : 'new$i',
                state: 'finished',
                at: '2026-11-25T10:00:00Z',
              ),
          ],
          '/rest/v1/chats' => [_chat('old', state: 'running')],
          _ => <Object>[],
        };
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
    expect(asked, isEmpty);
  });
}
