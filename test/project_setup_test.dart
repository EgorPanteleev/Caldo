import 'dart:async';
import 'dart:convert';

import 'package:caldo/l10n/strings.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/screens/agent_catalog_screens.dart';
import 'package:caldo/screens/new_chat_screen.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';

const _repo = 'https://github.com/team/app.git';
const _other = 'https://gitlab.com/team/api.git';

/// A task batch must stop before reading even the first task if setup
/// became stale. No SQLite or account is needed to observe that boundary.
class _Tasks extends TaskProvider {
  final reads = <int>[];

  @override
  Future<Task?> fresh(int id) async {
    reads.add(id);
    return null;
  }
}

class _Setup {
  final answer = Completer<void>();
  final inserted = <Map>[];
  final tasks = _Tasks();
  final agents = Agents.instance;
  final s = S.forCode('en');
  final now = DateTime.now().toUtc().toIso8601String();
  String? source = _repo;
  String instructions = 'Original';
  bool hasAccount = true;
  String opening = 'Original policy';
  bool waiting = false;
  String? failNextRead;
  String? workerError;
  int folderRequests = 0;

  Map<String, Object?> get project => {
    'id': 'p',
    'name': 'Product',
    'sources': [source],
    'instructions': instructions,
  };

  late final worker = {
    'id': 'w',
    'name': 'Desktop',
    'seen_at': now,
    'agents': [
      {
        'id': 'claude',
        'label': 'Claude',
        'held': true,
        'accounts': true,
        'rules': true,
      },
    ],
  };

  Future<http.Response> respond(http.Request request) async {
    http.Response reply(Object data) =>
        http.Response(jsonEncode(data), 200, request: request);
    final table = request.url.pathSegments.last;
    if (request.method == 'GET' && table == failNextRead) {
      failNextRead = null;
      return http.Response(
        jsonEncode({'message': 'Catalog unavailable'}),
        400,
        request: request,
      );
    }
    switch (table) {
      case 'workers':
        return reply([worker]);
      case 'chats':
        if (request.method == 'POST') {
          final row = jsonDecode(request.body) as Map;
          inserted.add(row);
          return reply({...row, 'updated_at': now});
        }
      case 'agent_projects':
        return reply([if (source != null) project]);
      case 'agent_accounts':
        return reply([
          if (hasAccount)
            {
              'id': 'a',
              'worker_id': 'w',
              'agent': 'claude',
              'state': 'ready',
              'name': 'Account',
            },
        ]);
      case 'agent_roles':
        return reply([
          {
            'id': 'r',
            'name': 'Review',
            'rules': ['rule'],
          },
        ]);
      case 'agent_rules':
        return reply([
          {'id': 'rule', 'name': 'Policy', 'opening': opening},
        ]);
      case 'agent_context_asks':
        if (request.method == 'POST') {
          folderRequests++;
          return reply({'id': 'ask'});
        }
        if (request.method == 'GET') {
          final original = source;
          waiting = true;
          await answer.future;
          if (workerError != null) {
            return reply([
              {'done_at': now, 'error': workerError},
            ]);
          }
          return reply([
            {
              'done_at': now,
              'files': [
                {
                  'source': original,
                  'path': '~/src/app',
                  'matches': [],
                  'ready': true,
                  if (original == '~/src/app') 'remote': _repo,
                },
              ],
            },
          ]);
        }
    }
    return reply([]);
  }

  Future<void> start(
    WidgetTester tester, {
    bool batch = false,
    bool edit = false,
    bool policy = false,
  }) async {
    SharedPreferences.setMockInitialValues({
      if (policy)
        'agents_last': jsonEncode({
          'worker': 'w',
          'agent': 'claude',
          'account': 'a',
          'roles': ['r'],
        }),
    });
    final client = (await tester.runAsync(
      () async => SupabaseClient(
        'https://example.invalid',
        'anon',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        realtimeClientOptions: RealtimeClientOptions(
          transport: (_, _) => throw StateError('Realtime unavailable'),
          disconnectOnEmptyChannelsAfter: Duration.zero,
        ),
        httpClient: MockClient(respond),
      ),
    ))!;
    if (edit) source = '~/src/app';
    final selected = AgentProject.fromJson(project);
    agents
      ..clientForTest = client
      ..workers = [AgentWorker.fromJson(worker)]
      ..projects = [selected];
    addTearDown(() async {
      if (!answer.isCompleted) answer.complete();
      agents
        ..clientForTest = null
        ..workers = const []
        ..projects = const []
        ..accounts = const []
        ..rules = const []
        ..roles = const []
        ..chats = const [];
      tasks.dispose();
      await client.dispose();
    });
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first),
        localizationsDelegates: const [S.delegate],
        home: ChangeNotifierProvider<TaskProvider>.value(
          value: tasks,
          child: edit
              ? ProjectScreen(project: selected)
              : NewChatScreen(
                  project: 'p',
                  showCreatedChat: (_, _) => true,
                  tasks: batch
                      ? const [
                          Task(id: 1, listId: 1, title: 'First', createdAt: 0),
                          Task(id: 2, listId: 1, title: 'Second', createdAt: 0),
                        ]
                      : const [],
                ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final action = find.text(
      edit
          ? 'Desktop'
          : batch
          ? s.chatStartEach(2)
          : s.chatCreate,
    );
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    await tester.tap(action);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(waiting, isTrue);
    expect(inserted, isEmpty);
    expect(tasks.reads, isEmpty);
  }

  Future<void> finish(WidgetTester tester) async {
    answer.complete();
    await tester.pumpAndSettle();
  }

  Future<void> retryAfterHeartbeat(
    WidgetTester tester, {
    required bool batch,
  }) async {
    await finish(tester);
    expect(failNextRead, isNull);
    expect(
      find.textContaining(workerError ?? s.chatSendFailed),
      findsOneWidget,
    );
    expect(inserted, isEmpty);
    expect(tasks.reads, isEmpty);
    expect(agents.account('a')?.ready, isTrue);
    expect(agents.project('p')?.sources, [_repo]);

    final at = DateTime.now().toUtc();
    agents.heard(
      'workers',
      PostgresChangePayload(
        schema: 'public',
        table: 'workers',
        commitTimestamp: at,
        eventType: PostgresChangeEvent.update,
        newRecord: {
          'id': 'w',
          'seen_at': at.toIso8601String(),
          'resources': {
            'sampled_at': at.toIso8601String(),
            'project_sources': {
              'p': [_repo],
            },
          },
        },
        oldRecord: const {},
        errors: null,
      ),
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(agents.worker('w')!.configured(agents.project('p')!), isTrue);
    await tester.tap(find.text(batch ? s.chatStartEach(2) : s.chatCreate));
    await tester.pumpAndSettle();
    expect(folderRequests, 1);
  }
}

void main() {
  testWidgets('long project sources stay on their own lines on a phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const url =
        'https://github.com/team/a-long-repository-name-that-exceeds-the-screen-width.git';
    const sources = 'Notes\n$url';
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first),
        localizationsDelegates: const [S.delegate],
        home: const ProjectScreen(
          project: AgentProject(
            id: 'p',
            name: 'Product',
            sources: ['folder:Notes', url],
          ),
        ),
      ),
    );
    final field = find.widgetWithText(TextField, sources);
    await tester.scrollUntilVisible(
      field,
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final editor = tester
        .state<EditableTextState>(
          find.descendant(of: field, matching: find.byType(EditableText)),
        )
        .renderEditable;
    Offset caret(int offset) => editor.localToGlobal(
      editor.getLocalRectForCaret(TextPosition(offset: offset)).topLeft,
    );

    final start = sources.indexOf(url);
    expect(caret(start).dy, greaterThan(caret(0).dy));
    expect(caret(sources.length).dy, caret(start).dy);
    expect(caret(sources.length).dx, greaterThan(360));
    await tester.dragFrom(
      caret(start) + const Offset(180, 8),
      const Offset(-1200, 0),
    );
    await tester.pumpAndSettle();
    expect(caret(sources.length).dx, inInclusiveRange(20, 340));
    expect(field, findsOneWidget);

    const edited = '$sources\nBooks';
    await tester.enterText(field, edited);
    await tester.pumpAndSettle();
    expect(caret(edited.length).dx, inInclusiveRange(20, 340));
    expect(caret(edited.length).dy, greaterThan(caret(sources.length).dy));
  });

  for (final batch in [false, true]) {
    testWidgets(
      '${batch ? "Task Start" : "Create"} rechecks a revoked account after a worker error and configured heartbeat',
      (tester) async {
        final setup = _Setup();
        await setup.start(tester, batch: batch, policy: true);
        setup.hasAccount = false;
        setup.workerError = 'Could not verify the checkout';
        await setup.retryAfterHeartbeat(tester, batch: batch);
        expect(setup.inserted, isEmpty);
        expect(setup.tasks.reads, isEmpty);
        expect(setup.agents.account('a'), isNull);
        expect(find.text(setup.s.launchChanged), findsOneWidget);
      },
    );

    for (final account in [true, false]) {
      testWidgets(
        '${batch ? "Task Start" : "Create"} retries the failed ${account ? "account" : "project"} read after a configured heartbeat',
        (tester) async {
          final setup = _Setup();
          await setup.start(tester, batch: batch, policy: true);
          if (account) {
            setup.hasAccount = false;
            setup.failNextRead = 'agent_accounts';
          } else {
            setup.source = _other;
            setup.failNextRead = 'agent_projects';
          }
          await setup.retryAfterHeartbeat(tester, batch: batch);
          expect(setup.inserted, isEmpty);
          expect(setup.tasks.reads, isEmpty);
          expect(find.text(setup.s.launchChanged), findsOneWidget);
          if (account) {
            expect(setup.agents.account('a'), isNull);
          } else {
            expect(setup.agents.project('p')?.sources, [_other]);
          }
        },
      );
    }

    testWidgets(
      '${batch ? "Task Start" : "Create"} stops when sources change under the same ID during setup',
      (tester) async {
        final setup = _Setup();
        await setup.start(tester, batch: batch);
        setup.source = _other;
        await setup.finish(tester);
        expect(setup.agents.project('p')?.sources, [_other]);
        expect(find.text(setup.s.launchChanged), findsOneWidget);
        expect(setup.inserted, isEmpty);
        expect(setup.tasks.reads, isEmpty);
      },
    );
  }

  testWidgets(
    'a successful retry uses the refreshed project without repeating folder setup',
    (tester) async {
      final setup = _Setup();
      await setup.start(tester, policy: true);
      setup.instructions = 'Latest instructions';
      setup.failNextRead = 'agent_projects';
      await setup.retryAfterHeartbeat(tester, batch: false);
      expect(setup.inserted.single.containsKey('project'), isFalse);
      expect(setup.inserted.single['project_id'], 'p');
      expect(setup.agents.project('p')!.instructions, 'Latest instructions');
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('a local source edit is kept even before the server sees it', (
    tester,
  ) async {
    final setup = _Setup();
    await setup.start(tester);
    setup.agents.projects = const [
      AgentProject(id: 'p', name: 'Updated', sources: [_other]),
    ];
    await setup.finish(tester);
    expect(setup.agents.project('p')?.sources, [_other]);
    expect(find.text(setup.s.launchChanged), findsOneWidget);
    expect(setup.inserted, isEmpty);
  });

  testWidgets('a deleted project never launches as an unassigned chat', (
    tester,
  ) async {
    final setup = _Setup();
    await setup.start(tester);
    setup.source = null;
    await setup.finish(tester);
    expect(setup.agents.project('p'), isNull);
    expect(find.text(setup.s.launchChanged), findsOneWidget);
    expect(setup.inserted, isEmpty);
  });

  testWidgets('Create uses current instructions and role opening after setup', (
    tester,
  ) async {
    final setup = _Setup();
    await setup.start(tester, policy: true);
    setup.instructions = 'Updated instructions';
    setup.opening = 'Updated policy';
    await setup.finish(tester);
    final chat = setup.inserted.single;
    expect(chat.containsKey('project'), isFalse);
    expect(chat['project_id'], 'p');
    expect(setup.agents.project('p')!.instructions, 'Updated instructions');
    expect(chat['prompt'], 'Updated policy');
    expect(chat['account'], 'a');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a revoked account stops launch after setup', (tester) async {
    final setup = _Setup();
    await setup.start(tester, policy: true);
    setup.hasAccount = false;
    await setup.finish(tester);
    expect(find.text(setup.s.launchChanged), findsOneWidget);
    expect(setup.inserted, isEmpty);
  });

  testWidgets(
    'Use URL preserves an invalid draft typed during folder discovery',
    (tester) async {
      final setup = _Setup();
      await setup.start(tester, edit: true);
      const draft = '~/src/app\nhttps://';
      await tester.enterText(
        find.widgetWithText(TextField, '~/src/app'),
        draft,
      );
      await tester.pump();
      await setup.finish(tester);
      await tester.tap(find.textContaining(setup.s.useRemote));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, draft), findsOneWidget);
      expect(find.text(setup.s.invalidSource), findsOneWidget);
    },
  );
}
