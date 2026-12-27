import 'package:caldo/l10n/strings.dart';
import 'package:caldo/screens/agents_screen.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/widgets/screen_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('hide and restore default and added logins only in Accounts', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final agents = Agents.instance;
    final now = DateTime.now();
    agents
      ..workers = [
        AgentWorker.fromJson({
          'id': 'desk',
          'name': 'Desk',
          'seen_at': now.toIso8601String(),
        }),
      ]
      ..accounts = [
        for (final main in [true, false])
          AgentAccount(
            id: main ? 'main' : 'added',
            workerId: 'desk',
            agent: 'codex',
            name: main ? 'Default login' : 'Extra login',
            main: main,
            state: AccountState.ready,
            created: now,
          ),
      ];
    addTearDown(() {
      agents
        ..workers = const []
        ..accounts = const [];
    });

    final s = S.forCode('en');
    Future<void> open() async {
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          locale: const Locale('en'),
          localizationsDelegates: const [S.delegate],
          theme: AppTheme.dark(AppAccent.presets.first),
          home: const WorkersScreen(),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await open();
    await tap(find.byIcon(Icons.more_vert).first);
    expect(find.text(s.delete), findsNothing);
    await tap(find.text(s.accountHide));
    expect(find.text('Default login'), findsNothing);
    expect(find.text('Extra login'), findsOneWidget);
    await tap(find.byIcon(Icons.more_vert));
    expect(find.text(s.delete), findsOneWidget);
    await tap(find.text(s.accountHide));
    expect(agents.accountsOf('desk', 'codex').map((a) => a.id), [
      'main',
      'added',
    ]);

    await open();
    expect(find.byIcon(Icons.more_vert), findsNothing);
    expect(find.text('Desk'), findsOneWidget);
    expect(find.text(s.accountsReinstall), findsNothing);
    await tap(find.text(s.hiddenAccounts));
    await tap(find.byTooltip(s.restore).last);

    await open();
    expect(find.text('Extra login'), findsOneWidget);
    expect(find.text('Default login'), findsNothing);
    await tap(find.text(s.hiddenAccounts));
    await tap(find.byTooltip(s.restore));
    expect(find.text(s.hiddenAccounts), findsNothing);
    expect(find.byIcon(Icons.more_vert), findsNWidgets(2));
  });

  testWidgets('Accounts and Workers separate logins from machine readings', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final now = DateTime.now().toUtc();
    final old = now.subtract(const Duration(minutes: 3));
    AgentWorker worker(String name, DateTime seenAt, DateTime? sampledAt) =>
        AgentWorker.fromJson({
          'id': name,
          'name': name,
          'seen_at': seenAt.toIso8601String(),
          if (name == 'Desk')
            'agents': [
              {'id': 'codex', 'accounts': true},
            ],
          if (sampledAt != null)
            'resources': {
              'sampled_at': sampledAt.toIso8601String(),
              'cpu_percent': 25,
              'ram_used_bytes': 4 << 30,
              'ram_total_bytes': 16 << 30,
            },
        });

    final agents = Agents.instance;
    agents
      ..signedInForTest = true
      ..workers = [
        worker('Desk', now, now),
        worker('Away', old, old),
        worker('Upgraded server', now, null),
        worker('Previous worker build', now, old),
      ]
      ..accounts = [
        AgentAccount(
          id: 'work',
          workerId: 'Desk',
          agent: 'codex',
          name: 'Work login',
          state: AccountState.ready,
          created: now,
        ),
        AgentAccount(
          id: 'personal',
          workerId: 'Away',
          agent: 'claude',
          name: 'Personal login',
          state: AccountState.ready,
          created: now,
        ),
      ];
    addTearDown(() {
      agents
        ..workers = const []
        ..accounts = const []
        ..signedInForTest = null;
    });

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [S.delegate],
        theme: AppTheme.dark(AppAccent.presets.first),
        home: const AgentsScreen(),
      ),
    );
    final s = S.forCode('en');
    final title = find.byKey(screenTitleKey);
    expect(find.byIcon(AgentIcons.projects), findsNothing);
    expect(find.byIcon(AgentIcons.accounts), findsNothing);
    expect(find.byIcon(AgentIcons.roles), findsNothing);
    await tester.tap(find.byTooltip(s.manageAgents));
    await tester.pumpAndSettle();
    expect(find.byIcon(AgentIcons.projects), findsOneWidget);
    expect(find.byIcon(AgentIcons.accounts), findsOneWidget);
    expect(find.byIcon(AgentIcons.roles), findsOneWidget);
    await tester.tap(find.text(s.agentAccounts));
    await tester.pumpAndSettle();

    expect(tester.widget<Text>(title).data, 'Accounts');
    expect(find.text('Desk'), findsOneWidget);
    expect(find.text('Away · offline'), findsOneWidget);
    double top(String label) => tester.getTopLeft(find.text(label)).dy;
    expect(top('Desk'), lessThan(top('Work login')));
    expect(top('Work login'), lessThan(top('Away · offline')));
    expect(top('Away · offline'), lessThan(top('Personal login')));
    expect(find.text('Upgraded server'), findsNothing);
    expect(find.text('GPU'), findsNothing);
    Rect cardRect(String label, Type type) => tester.getRect(
      find.ancestor(of: find.text(label), matching: find.byType(type)).first,
    );
    final accountCard = cardRect('Work login', Material);
    await tester.tap(find.byIcon(AgentIcons.workers));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(title).data, s.agentWorkers);
    expect(find.byTooltip(s.addAccount), findsNothing);
    expect(find.text('Work login'), findsNothing);
    expect(find.text('Personal login'), findsNothing);
    expect(find.text('Away · offline'), findsOneWidget);
    expect(find.text('Upgraded server'), findsOneWidget);
    expect(find.text('25%'), findsOneWidget);
    expect(find.text('4.0 / 16.0 GiB'), findsOneWidget);
    expect(find.text('GPU'), findsNWidgets(4));
    expect(find.text('—'), findsNWidgets(10));
    final workerCard = cardRect('Desk', DecoratedBox);
    expect(accountCard.left, workerCard.left);
    expect(accountCard.right, workerCard.right);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byIcon(AgentIcons.accounts));
    await tester.pumpAndSettle();
    expect(find.text('Work login'), findsOneWidget);
    await tester.tap(find.byTooltip(s.addAccount));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(title).data, s.addAccount);
    expect(find.text(s.accountAddHint('Desk')), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(title).data, 'Accounts');

    tester.view.physicalSize = const Size(340, 275);
    await tester.pump();
    final personalLogin = find.text('Personal login').hitTestable();
    expect(personalLogin, findsNothing);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => const WorkersScreen(accountId: 'personal'),
      ),
    );
    await tester.pumpAndSettle();
    expect(personalLogin, findsOneWidget);
    navigator.pop();
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(AgentIcons.workers));
    await tester.pumpAndSettle();
    agents.workers = [worker('Desk', now, null)];
    await agents.load();
    await tester.pump();
    expect(find.text('25%'), findsNothing);
    expect(find.text('GPU'), findsOneWidget);
    await tester.tap(find.byIcon(AgentIcons.accounts));
    await tester.pumpAndSettle();
    expect(find.text('Work login'), findsOneWidget);
    expect(find.text('Personal login'), findsNothing);
  });

  testWidgets('checking workers keeps an unfinished sign-in', (tester) async {
    final agents = Agents.instance;
    final now = DateTime.now();
    agents
      ..workers = [
        AgentWorker.fromJson({
          'id': 'desk',
          'name': 'Desk',
          'seen_at': now.toIso8601String(),
        }),
      ]
      ..accounts = [
        AgentAccount(
          id: 'login',
          workerId: 'desk',
          agent: 'claude',
          state: AccountState.signingIn,
          loginUrl: 'https://example.com/login',
          created: now,
        ),
      ];
    addTearDown(() {
      agents
        ..workers = const []
        ..accounts = const [];
    });
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [S.delegate],
        theme: AppTheme.dark(AppAccent.presets.first),
        home: const WorkersScreen(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'abc');
    await tester.tap(find.byIcon(AgentIcons.workers));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.byIcon(AgentIcons.accounts));
    await tester.pumpAndSettle();
    expect(find.text('abc'), findsOneWidget);
  });
}
