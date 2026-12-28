import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:caldo/db/database.dart';
import 'package:caldo/l10n/strings.dart';
import 'package:caldo/models/chat_quote.dart';
import 'package:caldo/screens/chat_screen.dart';
import 'package:caldo/screens/new_chat_screen.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/services/chat_transfer.dart';
import 'package:caldo/services/attachments.dart';
import 'package:caldo/services/chat_outbox.dart';
import 'package:caldo/services/chat_policy.dart';
import 'package:caldo/services/chat_send_queue.dart';
import 'package:caldo/services/local_connection.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo_worker/caldo_chat.dart' show ChatInput;
import 'package:caldo_worker/models/task.dart' show Attachment;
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
  // Keep SQLite completions on the widget test's microtask queue so a pump
  // drains each write without racing a background isolate against a timer.
  setUpAll(() => initTestDatabase(singleIsolate: true));
  setUpAll(() => initializeDateFormatting());
  setUp(resetTestDatabase);
  final agents = Agents.instance;
  final db = AppDatabase.instance;
  final worker = {
    'id': 'desk',
    'name': 'Computer',
    'seen_at': DateTime.now().toIso8601String(),
    'agents': [
      {
        'id': 'codex',
        'label': 'Codex',
        'talks': true,
        'held': true,
        'rules': true,
        'accounts': true,
      },
    ],
  };
  final chat = {
    'id': 'waiting',
    'worker_id': 'desk',
    'agent': 'codex',
    'mode': 'chat',
    'state': 'waiting',
    'updated_at': worker['seen_at'],
  };
  final ended = {...chat, 'id': 'ended', 'state': 'ended'};
  final finished = {...chat, 'id': 'finished', 'state': 'finished'};
  Completer<void>? catalogs;
  Completer<String>? loginState;
  Completer<void>? openingReply;
  Completer<void>? sendReply;
  Completer<void>? uploadReply;
  final uploads = <String>[];
  Completer<void>? startReply;
  late bool online;
  late bool loseReceipt;
  late List<Map<String, dynamic>> attempts;
  late List<Map<String, dynamic>> openings;
  late Set<String> receipts;
  late List<String> controls;
  late List<SupabaseClient> clients;

  Future<SupabaseClient> signIn({
    String user = 'me',
    String host = 'one',
  }) async {
    final client = SupabaseClient(
      'https://$host.invalid',
      'anon',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      realtimeClientOptions: RealtimeClientOptions(
        transport: (_, _) => throw StateError('Realtime unavailable'),
        disconnectOnEmptyChannelsAfter: Duration.zero,
      ),
      httpClient: MockClient((req) async {
        http.Response reply(Object data) =>
            http.Response(jsonEncode(data), 200, request: req);
        final endpoint = req.url.pathSegments.last;
        if (endpoint.startsWith('agent_')) await catalogs?.future;
        if (endpoint == 'send_chat_line') {
          final input = jsonDecode(req.body) as Map<String, dynamic>;
          attempts.add(input);
          if (sendReply case final reply?) await reply.future;
          if (!online) throw http.ClientException('No internet');
          if (input['p_text'] == 'Refused') {
            return http.Response(
              '{"code":"22023","message":"Unavailable"}',
              400,
              request: req,
            );
          }
          final added = receipts.add(input['p_key'] as String);
          if (loseReceipt) {
            loseReceipt = false;
            throw http.ClientException('Lost reply');
          }
          return reply(added);
        }
        if (req.method == 'PATCH' ||
            endpoint == 'chat_in' && req.method == 'POST') {
          controls.add(req.body);
          if (jsonDecode(req.body)['kind'] == 'start') await startReply?.future;
        }
        final storage = req.url.path.startsWith('/storage/v1/object/');
        if (storage) uploads.add(endpoint);
        if (!online) throw http.ClientException('No internet');
        if (storage) {
          await uploadReply?.future;
          return reply({'Key': 'me/waiting/pick'});
        }
        if (endpoint == 'workers') return reply([worker]);
        if (endpoint == 'agent_accounts') {
          return reply([
            {
              'id': 'extra',
              'worker_id': 'desk',
              'agent': 'codex',
              'state': await loginState?.future ?? 'ready',
            },
          ]);
        }
        if (endpoint == 'agent_roles') {
          return reply([
            {
              'id': 'worker',
              'name': 'Worker',
              'rules': ['intro'],
            },
          ]);
        }
        if (endpoint == 'agent_rules') {
          return reply([
            {'id': 'intro', 'opening': 'Check the tests.'},
          ]);
        }
        if (endpoint == 'chat_list_head') {
          final known = jsonDecode(req.body)['p_known'] as Map;
          return reply({
            'rows': [
              for (final row in [chat, ended, finished, ...openings])
                if (known[row['id']] == jsonEncode(row))
                  row['id']
                else
                  {'tag': jsonEncode(row), 'row': row},
            ],
          });
        }
        if (endpoint == 'chats') {
          if (req.method == 'POST') {
            final row = {
              ...jsonDecode(req.body) as Map<String, dynamic>,
              'updated_at': worker['seen_at'],
            };
            openings.add(row);
            await openingReply?.future;
            return reply(row);
          }
          return reply([chat, ended, finished, ...openings]);
        }
        return reply([]);
      }),
    );
    clients.add(client);
    await client.auth.recoverSession(
      jsonEncode({
        'access_token': 'token',
        'token_type': 'bearer',
        'user': {'id': user},
      }),
    );
    return client;
  }

  Future<void> waitFor(bool Function() check) async {
    for (var i = 0; i < 200 && !check(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(check(), isTrue);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    online = true;
    catalogs = null;
    loginState = null;
    openingReply = null;
    sendReply = null;
    uploadReply = null;
    uploads.clear();
    startReply = null;
    loseReceipt = false;
    attempts = [];
    receipts = {};
    openings = [];
    clients = [];
    controls = [];
    agents.clientForTest = await signIn();
    agents.enableChatOutbox();
    await agents.load();
    // Drain the worker cache write that load starts in the real test zone.
    await (await db.database).rawQuery('SELECT 1');
  });

  tearDown(() async {
    agents.clientForTest = null;
    agents.disableChatOutbox();
    await agents.load();
    for (final client in clients) {
      await client.dispose();
    }
  });

  Future<void> showEnded(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [S.delegate],
        theme: AppTheme.dark(AppAccent.presets.first),
        home: const ChatScreen(chat: 'ended'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('a saved restart remains stoppable after leaving and reopening', (
    tester,
  ) async {
    final s = S.forCode('en');
    await showEnded(tester);
    await tester.tap(find.byTooltip(s.chatStartNow));
    await tester.pump();
    final restart = jsonDecode(controls.single) as Map;
    expect(restart['kind'], 'start');
    await tester.pumpWidget(const SizedBox.shrink());
    await showEnded(tester);
    expect(find.byTooltip(s.chatStartNow), findsNothing);
    expect(find.textContaining('${s.chatRunning} · '), findsOneWidget);
    await tester.tap(find.byTooltip(s.chatStop));
    await tester.pumpAndSettle();
    expect(jsonDecode(controls.last)['data'], 'startup/${restart['key']}');
    expect(agents.pendingStart('ended'), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reopening cannot extend the restart retry delay', (
    tester,
  ) async {
    final s = S.forCode('en');
    await showEnded(tester);
    await tester.tap(find.byTooltip(s.chatStartNow));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 8));
    await showEnded(tester);
    expect(find.byTooltip(s.chatStop), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byTooltip(s.chatStartNow), findsOneWidget);
    expect(controls, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test(
    'a restart waits for worker activity across a rename and a second tap',
    () async {
      await agents.again('ended', key: 'first');
      void update(String state) => agents.heard(
        'chats',
        PostgresChangePayload(
          schema: 'public',
          table: 'chats',
          commitTimestamp: DateTime.now(),
          eventType: PostgresChangeEvent.update,
          newRecord: {
            'id': 'ended',
            'state': state,
            'title': 'Renamed',
            'updated_at': DateTime.now().toIso8601String(),
          },
          oldRecord: const {},
          errors: null,
        ),
      );
      update('ended');
      await agents.again('ended', key: 'second');
      expect(controls, hasLength(1));
      expect(agents.pendingRestartKey('ended'), 'first');
      update('running');
      expect(agents.pendingStart('ended'), isNull);
    },
  );

  testWidgets(
    'Back before the inbox reply still wakes a stopped chat once and Stop targets that restart',
    (tester) async {
      final s = S.forCode('en');
      sendReply = Completer<void>();
      startReply = Completer<void>();
      await showEnded(tester);
      await tester.enterText(find.byType(TextField), 'Resume');
      await tester.pump();
      await tester.tap(find.byTooltip(s.chatSendNow));
      await tester.pump();
      expect(attempts, hasLength(1));
      expect(controls, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      sendReply!.complete();
      await tester.pump();
      final restart = jsonDecode(controls.single) as Map;
      expect(restart['chat_id'], 'ended');
      expect(restart['kind'], 'start');
      expect(agents.pendingStart('ended'), isNotNull);
      await showEnded(tester);
      await tester.tap(find.byTooltip(s.chatStop));
      await tester.pump();
      expect(jsonDecode(controls.last)['data'], 'startup/${restart['key']}');
      startReply!.complete();
      await tester.pumpAndSettle();
      expect(controls.map(jsonDecode).map((row) => row['kind']), [
        'start',
        'stop',
        'stop',
      ]);
      expect(agents.pendingStart('ended'), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('a deferred line in a stopped chat never wakes it on retry', () async {
    online = false;
    await agents.line('ended', 'Later', wakeAfterSend: true);
    expect(controls, isEmpty);
    online = true;
    await agents.load();
    await waitFor(() => agents.canLaunch('ended'));
    expect(receipts, hasLength(1));
    expect(controls, isEmpty);
  });

  test(
    'a late receipt cannot wake the same chat ID on another account',
    () async {
      sendReply = Completer<void>();
      final sent = agents.line('ended', 'Original', wakeAfterSend: true);
      await waitFor(() => attempts.isNotEmpty);
      agents.clientForTest = await signIn(user: 'other');
      await agents.load();
      sendReply!.complete();
      await sent;
      expect(receipts, hasLength(1));
      expect(controls, isEmpty);
      expect(agents.pendingStart('ended'), isNull);
    },
  );

  test(
    'overlapping online sends share a restart and a live finished turn needs none',
    () async {
      await agents.line('finished', 'Next turn', wakeAfterSend: true);
      expect(controls, isEmpty);
      await Future.wait([
        agents.line('ended', 'First', wakeAfterSend: true),
        agents.line('ended', 'Second', wakeAfterSend: true),
      ]);
      await agents.pendingStart('ended');
      expect(receipts, hasLength(3));
      expect(jsonDecode(controls.single)['kind'], 'start');
    },
  );

  test(
    'explicit Stop supersedes the wake while the inbox reply is pending',
    () async {
      sendReply = Completer<void>();
      final sent = agents.line('ended', 'Resume', wakeAfterSend: true);
      await waitFor(() => attempts.isNotEmpty);
      final stopped = agents.stop('ended');
      sendReply!.complete();
      await Future.wait([sent, stopped]);
      expect(jsonDecode(controls.single)['kind'], 'stop');
    },
  );

  Future<String> createChat(WidgetTester tester) async {
    final s = S.forCode('en');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [S.delegate],
        theme: AppTheme.dark(AppAccent.presets.first),
        home: const NewChatScreen(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text(s.chatCreate));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    return tester.widget<ChatScreen>(find.byType(ChatScreen)).chat;
  }

  void rememberLogin() {
    expect(agents.account('extra')?.ready, isTrue);
    SharedPreferences.setMockInitialValues({
      'agents_last': jsonEncode({
        'worker': 'desk',
        'agent': 'codex',
        'account': 'extra',
      }),
    });
  }

  testWidgets(
    'a cached ready login must still pass the account refresh before sending',
    (tester) async {
      final s = S.forCode('en');
      rememberLogin();
      final refresh = loginState = Completer<String>();
      final id = await createChat(tester);
      expect(agents.chat(id)?.account, 'extra');
      expect(agents.chat(id)?.roles, isEmpty);
      await tester.enterText(find.byType(TextField), 'Keep this local');
      await tester.pump();
      await tester.tap(find.byTooltip(s.chatSendNow));
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.textContaining('Keep this local', findRichText: true),
        findsWidgets,
      );
      expect(openings, isEmpty);
      expect(attempts, isEmpty);

      refresh.complete('signed_out');
      await tester.pump();
      expect(agents.chat(id)?.state, ChatState.failed);
      expect(agents.canLaunch(id), isFalse);
      expect(openings, isEmpty);
      expect(attempts, isEmpty);
      expect(controls, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      agents.disableChatOutbox();
      await tester.pump(const Duration(seconds: 15));
    },
  );

  testWidgets('a lost insert reply retries the verified opening unchanged', (
    tester,
  ) async {
    rememberLogin();
    final first = openingReply = Completer<void>();
    final id = await createChat(tester);
    expect(openings.single['account'], 'extra');
    openingReply = null;
    loginState = Completer<String>()..complete('signed_out');
    first.completeError(http.ClientException('Lost reply'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 9));
    expect(agents.canLaunch(id), isTrue);
    expect(openings, hasLength(2));
    expect(openings.last, openings.first);
    expect(controls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    agents.disableChatOutbox();
    await tester.pump(const Duration(seconds: 15));
  });

  testWidgets('Create and Send work before account and role reads finish', (
    tester,
  ) async {
    final s = S.forCode('en');
    SharedPreferences.setMockInitialValues({
      'agents_last': jsonEncode({
        'worker': 'desk',
        'agent': 'codex',
        'account': 'extra',
        'project': 'project',
        'roles': ['worker'],
      }),
    });
    agents
      ..accounts = const []
      ..projects = const [AgentProject(id: 'project', name: 'Caldo')]
      ..roles = const []
      ..rules = const [];
    final stalled = catalogs = Completer<void>();
    online = false;
    final id = await createChat(tester);
    expect(agents.canLaunch(id), isFalse);
    final field = find.byType(TextField);
    for (final text in ['First', 'Second']) {
      await tester.enterText(field, text);
      await tester.pump();
      await tester.tap(find.byTooltip(s.chatSendNow));
      await tester.pump();
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    }
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('Second', findRichText: true), findsWidgets);
    expect(find.text(s.chatSendFailed), findsNothing);
    expect(openings, isEmpty);
    expect(attempts, isEmpty);
    expect(controls, isEmpty);
    online = true;
    stalled.complete();
    await tester.pump();
    expect(receipts, hasLength(2));
    expect(openings.single['state'], 'waiting');
    expect(openings.single['id'], id);
    expect(openings.single['account'], 'extra');
    expect(openings.single['project_id'], 'project');
    expect(openings.single['roles'], ['worker']);
    expect(openings.single['prompt'], 'Check the tests.');
    expect(openings.single, isNot(contains('policy')));
    expect(attempts.map((row) => row['p_text']), ['First', 'Second']);
    expect(controls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    agents.disableChatOutbox();
    await tester.pump(const Duration(seconds: 15));
  });

  test(
    'unresolved choices survive restart ahead of offline messages',
    () async {
      online = false;
      final created = await agents.start(
        worker: 'desk',
        agent: 'codex',
        account: 'extra',
        inChat: true,
        waiting: true,
        pendingPolicy: ChatPolicy(
          roles: {'worker'},
          ruleNames: {},
          allowSets: {},
          takesPrompt: true,
        ),
      );
      await agents.line(created.id, 'Offline message');
      agents.clientForTest = null;
      await agents.load();
      await db.close();
      agents.clientForTest = await signIn();
      final loading = agents.load();
      await waitFor(() => agents.chat(created.id) != null);
      final feed = agents.talk(created.id);
      expect(feed.items.single.text, 'Offline message');
      feed.dispose();
      expect(openings, isEmpty);
      final inserted = openingReply = Completer<void>();
      online = true;
      await loading;
      await agents.load();
      await waitFor(() => openings.isNotEmpty);
      // A lost insert reply must replay the same opening, even if the
      // role's instructions change before the next connection.
      final saved = await (await db.database).query(
        'chat_outbox',
        where: 'chat = ? AND key = ?',
        whereArgs: [created.id, ''],
      );
      expect(
        jsonDecode(saved.single['message'] as String),
        {...openings.single}..remove('updated_at'),
      );
      expect(attempts, isEmpty);
      inserted.complete();
      await waitFor(() => receipts.length == 1);
      expect(openings.single['account'], 'extra');
      expect(openings.single['roles'], ['worker']);
      expect(openings.single['prompt'], 'Check the tests.');
      expect(openings.single['state'], 'waiting');
      expect(controls, isEmpty);
    },
  );

  test(
    'a revoked login never publishes a chat under the default account',
    () async {
      final created = await agents.start(
        worker: 'desk',
        agent: 'codex',
        account: 'revoked',
        inChat: true,
        waiting: true,
        pendingPolicy: ChatPolicy(
          roles: {},
          ruleNames: {},
          allowSets: {},
          takesPrompt: true,
        ),
      );
      await waitFor(() => agents.chat(created.id)?.state == ChatState.failed);
      expect(agents.canLaunch(created.id), isFalse);
      await agents.again(created.id);
      expect(openings, isEmpty);
      expect(controls, isEmpty);
    },
  );

  testWidgets('the regular field sends offline with no setup, retry or Start', (
    tester,
  ) async {
    final s = S.forCode('en');
    Future<void> show(Widget home) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [S.delegate],
          theme: AppTheme.dark(AppAccent.presets.first),
          home: home,
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
    }

    await show(const NewChatScreen());
    expect(find.text(s.offlineTask), findsNothing);
    expect(find.text(s.chatCreate), findsOneWidget);
    online = false;
    await show(const ChatScreen(chat: 'waiting'));
    final field = find.byType(TextField);
    for (final text in ['First', 'Second']) {
      await tester.enterText(field, text);
      await tester.pump();
      await tester.tap(find.byTooltip(s.chatSendNow));
      await tester.pump();
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    }
    expect(agents.canLaunch('waiting'), isFalse);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('First', findRichText: true), findsWidgets);
    expect(find.textContaining('Second', findRichText: true), findsWidgets);
    expect(find.byTooltip(s.chatStartNow), findsNothing);
    expect(find.text(s.chatSendFailed), findsNothing);
    expect(controls, isEmpty);
    online = true;
    await tester.pump(const Duration(seconds: 10));
    expect(agents.canLaunch('waiting'), isTrue);
    expect(receipts, hasLength(2));
    expect(find.byTooltip(s.chatStartNow), findsOneWidget);
    expect(controls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    agents.disableChatOutbox();
    await tester.pump(const Duration(seconds: 15));
  });

  test(
    'normal Send keeps ordered replies offline, with no deferred Start',
    () async {
      online = false;
      final feed = TalkFeed.held('waiting', []);
      addTearDown(feed.dispose);
      final first = agents.line('waiting', 'First', over: feed);
      final second = agents.line(
        'waiting',
        '> First\n\nSecond',
        over: feed,
        replyTo: ReplyTarget.of(feed.items.single),
      );
      expect(feed.items.map((item) => item.text), [
        'First',
        '> First\n\nSecond',
      ]);
      await Future.wait([first, second]);
      expect(agents.canLaunch('waiting'), isFalse);
      expect(await agents.startNow('waiting'), isFalse);
      expect(attempts, hasLength(1));
      expect(feed.items, hasLength(2));
      expect(agents.failedRepliesOf('waiting').value, isEmpty);
      expect((await db.dump()).keys, isNot(contains('chat_outbox')));
      expect(await (await db.database).query('chat_outbox'), hasLength(2));
      final again = agents.talk('waiting');
      expect(
        again.items.map((item) => item.id),
        feed.items.map((item) => item.id),
      );
      again.dispose();
      online = true;
      await agents.load();
      await waitFor(() => agents.canLaunch('waiting'));
      expect(attempts.map((row) => row['p_text']), [
        'First',
        'First',
        '> First\n\nSecond',
      ]);
      expect(attempts.last['p_key'], feed.items.last.id.substring(1));
      expect(receipts, hasLength(2));
      expect(controls, isEmpty);
      expect(await (await db.database).query('chat_outbox'), isEmpty);
    },
  );

  test(
    'a lost reply retries with one key across restart and account changes',
    () async {
      loseReceipt = true;
      await agents.line('waiting', 'Once');
      expect(receipts, hasLength(1));
      await db.close();
      for (final next in [
        await signIn(user: 'other'),
        await signIn(host: 'two'),
      ]) {
        agents.clientForTest = next;
        await agents.load();
        expect(attempts, hasLength(1));
      }
      agents.clientForTest = await signIn();
      await agents.load();
      await waitFor(() => agents.canLaunch('waiting'));
      expect(attempts, hasLength(2));
      expect(attempts.first, attempts.last);
      expect(receipts, hasLength(1));
      expect(controls, isEmpty);
    },
  );

  test(
    'create offline, reopen and publish only a waiting chat and its lines',
    () async {
      online = false;
      final created = await agents.start(
        worker: 'desk',
        agent: 'codex',
        inChat: true,
        waiting: true,
      );
      await agents.line(created.id, 'Offline task');
      expect(agents.chat(created.id)?.state, ChatState.waiting);
      expect(agents.canLaunch(created.id), isFalse);
      expect(attempts, isEmpty);
      agents.clientForTest = null;
      await agents.load();
      await db.close();
      agents.clientForTest = await signIn();
      final loading = agents.load();
      await waitFor(() => agents.chat(created.id) != null);
      expect(agents.worker('desk')?.name, 'Computer');
      final feed = agents.talk(created.id);
      expect(feed.items.single.text, 'Offline task');
      feed.dispose();
      online = true;
      await loading;
      await agents.load();
      await waitFor(() => agents.canLaunch(created.id));
      expect(openings.single['state'], 'waiting');
      expect(openings.single['id'], created.id);
      expect(attempts.single['p_text'], 'Offline task');
      expect(controls, isEmpty);
    },
  );

  test(
    'a direct fallback keeps its place and an uncertain local write never replays',
    () async {
      online = false;
      final box = ChatOutbox(
        agents.clientForTest!,
        () => agents.clientForTest,
        (_) async {},
        () {},
      );
      addTearDown(box.close);
      final queue = ChatSendQueue(
        currentClient: () => agents.clientForTest,
        ready: (_) async {},
        openFeeds: (_) => const [],
        firstTitleChanged: (_) {},
      );
      final socket = Completer<void>();
      Future<void> send(String key, {required bool direct}) => queue.send(
        ChatInput(chat: 'live', kind: 'line', key: key, data: key),
        submission: ChatSubmission(
          box,
          ChatPost('live', key, key, const [], DateTime.now()),
          retry: false,
          direct: direct,
        ),
        deliver: (input, enqueue) async {
          if (input.key == 'uncertain') throw const LocalDeliveryUnconfirmed();
          if (direct) await socket.future;
          await enqueue();
          return false;
        },
      );
      await expectLater(
        send('uncertain', direct: true),
        throwsA(isA<LocalDeliveryUnconfirmed>()),
      );
      expect(box.posts, isEmpty);
      final first = send('first', direct: true);
      final second = send('second', direct: false);
      socket.complete();
      await Future.wait([first, second]);
      expect(box.posts.map((post) => post.key), ['first', 'second']);
      expect(attempts.single['p_text'], 'first');
    },
  );

  test(
    'a permanent refusal restores the draft path and never schedules a replay',
    () async {
      final feed = TalkFeed.held('waiting', []);
      addTearDown(feed.dispose);
      await expectLater(
        agents.line('waiting', 'Refused', over: feed),
        throwsA(isA<PostgrestException>()),
      );
      expect(feed.items, isEmpty);
      await agents.load();
      expect(attempts, hasLength(1));
      expect(await (await db.database).query('chat_outbox'), isEmpty);
    },
  );

  for (final (step, cancel, early) in [
    ('cancel on open', true, true),
    ('cancel during confirmation', true, false),
    ('deliver once saved', false, false),
  ]) {
    test('media starts while the outbox is busy — $step', () async {
      final attachments = Attachments.instance;
      final root = await Directory.systemTemp.createTemp('chat_cancel');
      attachments.dir = root.path;
      addTearDown(() async {
        attachments.dir = null;
        await root.delete(recursive: true);
      });
      const file = Attachment(
        file: 'pick/video.mp4',
        name: 'video.mp4',
        mime: 'video/mp4',
        size: 5,
      );
      final copy = attachments.fileOf(file)!;
      await copy.parent.create();
      await copy.writeAsString('movie');
      final feed = TalkFeed.held('waiting', []);
      addTearDown(feed.dispose);
      final database = await db.database;
      final release = Completer<void>();
      final busy = database.transaction((_) => release.future);
      uploadReply = Completer<void>();
      final send = agents.line(
        'waiting',
        'Caption',
        files: [file],
        releaseFiles: true,
        over: feed,
      );
      final progress = agents.uploadOf('waiting', feed.items.single.id)!;
      if (early) {
        progress.addListener(() {
          final transfer = progress.transfer;
          transfer?.addListener(transfer.cancel);
        });
      }
      final result = cancel
          ? expectLater(send, throwsA(isA<ChatTransferCancelled>()))
          : send;
      try {
        await Future<void>.delayed(Duration.zero);
        expect(progress.value, 0);
        if (!early) {
          expect(progress.transfer!.value, isNotNull);
          await waitFor(() => uploads.isNotEmpty);
          expect(uploads, ['pick']);
          expect(progress.transfer!.value, (bytes: 5, total: 5));
          if (cancel) progress.transfer!.cancel();
        }
        uploadReply!.complete();
        await Future<void>.delayed(Duration.zero);
        expect(attempts, isEmpty);
      } finally {
        if (!uploadReply!.isCompleted) uploadReply!.complete();
        release.complete();
        await busy;
      }
      await result;
      if (early) expect(uploads, isEmpty);
      if (cancel) {
        expect(feed.items, isEmpty);
        expect(await copy.readAsString(), 'movie');
      } else {
        expect(attempts.single['p_text'], 'Caption');
      }
      expect(await database.query('chat_outbox'), isEmpty);
      await agents.load();
      expect(attempts, hasLength(cancel ? 0 : 1));
    });
  }

  test(
    'attachment sweep protects offline picks until their upload is accepted',
    () async {
      final attachments = Attachments.instance;
      final root = await Directory.systemTemp.createTemp('chat_outbox');
      attachments.dir = root.path;
      addTearDown(() async {
        attachments.dir = null;
        await root.delete();
      });
      const file = Attachment(
        file: 'pick/report.txt',
        name: 'report.txt',
        mime: 'text/plain',
      );
      final copy = attachments.fileOf(file)!;
      await copy.parent.create();
      await copy.writeAsString('Hello');
      await copy.setLastModified(DateTime(2020));
      online = false;
      await agents.line('waiting', 'First');
      await agents.line(
        'waiting',
        'Caption',
        files: [file],
        releaseFiles: true,
      );
      await attachments.sweep();
      expect(await copy.readAsString(), 'Hello');
      expect(uploads, isEmpty);
      online = true;
      await agents.load();
      await waitFor(() => agents.canLaunch('waiting'));
      expect(uploads, ['pick']);
      expect(attempts.last['p_text'], 'Caption');
      expect((attempts.last['p_files'] as List).single['key'], 'waiting/pick');
      await attachments.sweep();
      expect(await copy.exists(), isFalse);
    },
  );
}
