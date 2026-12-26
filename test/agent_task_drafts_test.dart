import 'dart:convert';

import 'package:caldo/db/database.dart';
import 'package:caldo/l10n/strings.dart';
import 'package:caldo/screens/agents_screen.dart';
import 'package:caldo/services/agent_task_drafts.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/widgets/quick_add_bar.dart' show BarFoot, BarRoom;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';

import 'support/test_db.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initTestDatabase);
  setUpAll(() => initializeDateFormatting());
  setUp(resetTestDatabase);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final db = AppDatabase.instance;
  final agents = Agents.instance;

  test(
    'upgrading v24 stores drafts across restarts outside backups and sync',
    () async {
      final old = await db.database;
      await old.execute('DROP TABLE agent_task_drafts');
      await old.execute('PRAGMA user_version = 24');
      await db.close();
      String? owner = 'server-a/me';
      final drafts = AgentTaskDrafts(db, () => owner);
      final original = drafts.create()!;
      await expectLater(drafts.save(original, '   '), throwsArgumentError);
      final saved = await drafts.save(original, 'First\n**task**');
      final second = await drafts.save(drafts.create()!, 'Second');
      expect((await db.dump()).keys, isNot(contains('agent_task_drafts')));
      expect(await db.taskDispatches(owner), isEmpty);
      await db.close();

      final restored = AgentTaskDrafts(db, () => owner);
      await restored.load();
      expect(restored.rows, [second, saved]);
      final edited = await restored.save(saved, 'Changed');
      await restored.remove(saved);
      expect(restored.rows, [edited, second]);
      for (final other in ['server-a/another', 'server-b/me', null]) {
        owner = other;
        expect(restored.rows, isEmpty);
        await restored.load();
        expect(restored.rows, isEmpty);
        await expectLater(restored.save(edited, 'Lost'), throwsStateError);
        await expectLater(restored.remove(edited), throwsStateError);
      }
      expect(restored.create(), isNull);
      owner = 'server-a/me';
      await restored.remove(edited);
      await restored.load();
      expect(restored.rows, [second]);
    },
  );

  Future<void> connect(MockClient transport) async {
    final client = SupabaseClient(
      'https://example.invalid',
      'anon',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      realtimeClientOptions: RealtimeClientOptions(
        transport: (_, _) => throw StateError('Realtime unavailable'),
        disconnectOnEmptyChannelsAfter: Duration.zero,
      ),
      httpClient: transport,
    );
    await client.auth.recoverSession(
      jsonEncode({
        'access_token': 'token',
        'token_type': 'bearer',
        'user': {'id': 'me'},
      }),
    );
    agents
      ..clientForTest = client
      ..workers = const []
      ..chats = const [];
    addTearDown(() async {
      agents
        ..clientForTest = null
        ..workers = const []
        ..chats = const [];
      await agents.taskDrafts.load();
      await client.dispose();
    });
  }

  test(
    'a lost Create reply retries the same held chat without a Start',
    () async {
      final requests = <String>[];
      Map<String, dynamic>? accepted;
      await connect(
        MockClient((request) async {
          requests.add('${request.method} ${request.url.path}');
          http.Response reply(Object data, int status) =>
              http.Response(jsonEncode(data), status, request: request);
          if (request.method == 'GET') return reply(accepted!, 200);
          final row = jsonDecode(request.body) as Map<String, dynamic>;
          if (accepted != null) {
            expect(row['id'], accepted!['id']);
            return reply({'code': '23505', 'message': 'Duplicate'}, 409);
          }
          accepted = {...row, 'updated_at': '2026-12-26T12:00:00Z'};
          throw http.ClientException('Lost reply');
        }),
      );
      final drafts = agents.taskDrafts;
      final draft = await drafts.save(drafts.create()!, 'Write a plan');
      agents.workers = [
        AgentWorker(
          id: 'pc',
          name: 'Desk',
          dirs: const [],
          seenAt: DateTime.now(),
          agents: const [
            AgentKind(id: 'codex', label: 'Codex', held: true, talks: true),
            AgentKind(id: 'shell', label: 'Shell', held: true),
            AgentKind(id: 'legacy', label: 'Legacy'),
          ],
        ),
      ];
      Future<Chat> publish({String agent = 'codex', bool waiting = true}) =>
          agents.start(
            worker: 'pc',
            agent: agent,
            inChat: true,
            waiting: waiting,
            offlineTask: draft,
            prompt: 'Role opening',
          );
      await expectLater(publish(waiting: false), throwsStateError);
      await expectLater(publish(agent: 'shell'), throwsStateError);
      await expectLater(publish(agent: 'legacy'), throwsStateError);
      expect(requests, isEmpty);
      await expectLater(publish(), throwsA(isA<http.ClientException>()));
      await drafts.load();
      expect(drafts.rows, [draft]);
      expect(agents.chats, isEmpty);
      final chat = await publish();
      expect(chat.id, draft.id);
      expect(chat.state, ChatState.waiting);
      expect(chat.taskUuid, isNull);
      expect(chat.prompt, 'Role opening\n\nWrite a plan');
      expect(drafts.rows, isEmpty);
      expect(agents.chats.single.id, draft.id);
      expect(requests, [
        'POST /rest/v1/chats',
        'POST /rest/v1/chats',
        'GET /rest/v1/chats',
      ]);
    },
  );

  testWidgets(
    'Agents plus saves and reopens a task with no worker or internet',
    (tester) async {
      var online = false;
      final writes = <String>[];
      final rows = <Map<String, dynamic>>[];
      final worker = {
        'id': 'desk',
        'name': 'My computer',
        'seen_at': DateTime.now().toUtc().toIso8601String(),
        'agents': [
          {'id': 'shell', 'label': 'Shell', 'held': true},
          {'id': 'legacy', 'label': 'Legacy'},
          {'id': 'codex', 'label': 'Codex', 'talks': true, 'held': true},
        ],
      };
      await tester.runAsync(() async {
        await connect(
          MockClient((request) async {
            if (request.method != 'GET' &&
                request.url.pathSegments.last != 'sync_chat_reads') {
              writes.add(request.url.path);
            }
            if (!online) throw http.ClientException('No internet');
            http.Response reply(Object data) =>
                http.Response(jsonEncode(data), 200, request: request);
            switch (request.url.pathSegments.last) {
              case 'workers':
                return reply([worker]);
              case 'chats':
                if (request.method == 'POST') {
                  rows.add({
                    ...jsonDecode(request.body) as Map<String, dynamic>,
                    'updated_at': worker['seen_at'],
                  });
                  return reply(rows.single);
                }
                return reply(rows);
              default:
                return reply([]);
            }
          }),
        );
        await db.database;
      });
      final s = S.forCode('en');
      final foot = BarFoot();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          localizationsDelegates: const [S.delegate],
          home: BarRoom(
            height: BarRoom.room,
            foot: foot,
            child: const AgentsScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      foot.open!();
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.offlineTask));
      await tester.pumpAndSettle();
      expect(find.byTooltip(s.chatStartNow), findsNothing);
      await tester.enterText(find.byType(TextField), 'Review the report');
      await tester.pump();
      Future<void> tapAndSave(String label, bool Function() saved) async {
        await tester.tap(find.text(label));
        for (var i = 0; i < 100 && !saved(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(saved(), isTrue);
      }

      await tapAndSave(s.save, () => agents.taskDrafts.rows.isNotEmpty);
      expect(agents.taskDrafts.rows.single.message, 'Review the report');
      await tester.tap(find.text('Review the report'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Review the report',
      );
      expect(find.text(s.setupTaskChat), findsOneWidget);
      // Finish the failed catalog requests, then reconnect.
      await tester.pump(const Duration(seconds: 15));
      online = true;
      await agents.load();
      await tester.pumpAndSettle();
      expect(agents.taskDrafts.rows.single.message, 'Review the report');
      expect(writes, isEmpty);
      await tester.enterText(
        find.byType(TextField),
        'Review the edited report',
      );
      await tester.pump();
      await tapAndSave(
        s.setupTaskChat,
        () => find.text(s.chatCreate).evaluate().isNotEmpty,
      );
      expect(find.text('Codex'), findsOneWidget);
      expect(writes, isEmpty);
      await tapAndSave(s.chatCreate, () => agents.taskDrafts.rows.isEmpty);
      expect(rows.single['state'], 'waiting');
      expect(rows.single['prompt'], 'Review the edited report');
      expect(writes, ['/rest/v1/chats']);
      expect(find.byTooltip(s.chatStartNow), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
