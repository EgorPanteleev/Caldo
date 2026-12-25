import 'package:caldo/l10n/strings.dart';
import 'package:caldo_worker/mcp/subscriptions.dart';
import 'package:caldo/screens/agents_screen.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/services/agents.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final s = S.forCode('en');
  final scrollable = find.byType(Scrollable).first;

  const project = AgentProject(
    id: 'p',
    name: 'Team',
    sources: [
      'https://github.com/team/app.git',
      'git@github.com:team/worker',
      'folder:Notes',
    ],
  );
  Future<void> show(
    WidgetTester tester, {
    Subscription? sub,
    AgentProject? project,
    bool role = false,
  }) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [S.delegate],
        theme: AppTheme.dark(AppAccent.presets.first),
        home: role
            ? const SubscriptionScreen.kept()
            : SubscriptionScreen(chat: 'reviewer', sub: sub, project: project),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('new subscription defaults to the folder and new PRs', (
    tester,
  ) async {
    await show(tester);

    final source = tester.widget<RadioGroup<String>>(
      find.byType(RadioGroup<String>),
    );
    expect(source.groupValue, 'all');
    expect(find.text(s.chatSubRepoHint), findsNothing);
    expect(
      tester
          .widget<CheckboxListTile>(
            find.widgetWithText(CheckboxListTile, s.chatSubOpened),
          )
          .value,
      isTrue,
    );

    await tester.tap(find.text(s.chatSubOtherRepo));
    await tester.pumpAndSettle();
    expect(find.text(s.chatSubRepoHint), findsOneWidget);

    final subscribe = find.widgetWithText(FilledButton, s.chatSubCreate);
    await tester.scrollUntilVisible(subscribe, 150, scrollable: scrollable);
    await tester.tap(subscribe);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text(s.chatSubBadRepo),
      -150,
      scrollable: scrollable,
    );
    expect(find.text(s.chatSubBadRepo), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text(s.chatSubThisRepo),
      -150,
      scrollable: scrollable,
    );
    await tester.tap(find.text(s.chatSubThisRepo));
    await tester.pumpAndSettle();
    expect(find.text(s.chatSubRepoHint), findsNothing);
    expect(find.text(s.chatSubBadRepo), findsNothing);
  });

  testWidgets('project subscriptions offer all and each GitHub repository', (
    tester,
  ) async {
    await show(tester, project: project);
    String? selected() => tester
        .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
        .groupValue;
    expect(selected(), 'all');
    expect(find.text(s.chatSubAllRepos), findsOneWidget);
    expect(find.text('team/app'), findsOneWidget);
    expect(find.text('team/worker'), findsOneWidget);
    expect(find.text('folder:Notes'), findsNothing);
    await tester.tap(find.text('team/worker'));
    await tester.pumpAndSettle();
    expect(selected(), 'team/worker');
    expect(find.text(s.chatSubRepoHint), findsNothing);
    await tester.tap(find.text(s.chatSubAllRepos));
    await tester.pumpAndSettle();
    expect(selected(), 'all');
  });

  testWidgets('an older explicit choice stays selected until changed', (
    tester,
  ) async {
    await show(
      tester,
      project: project,
      sub: Subscription(
        id: 1,
        chat: 'reviewer',
        target: 'Team/App',
        created: DateTime.utc(2026),
      ),
    );
    expect(
      tester
          .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
          .groupValue,
      'team/app',
    );
    expect(find.text(s.chatSubRepoHint), findsNothing);
  });

  testWidgets('a role defaults to the repositories of each chat', (
    tester,
  ) async {
    await show(tester, role: true);
    expect(find.text(s.chatSubAllRepos), findsOneWidget);
    expect(find.text(s.chatSubThisRepo), findsNothing);
    expect(find.text(s.chatSubRepoHint), findsNothing);
  });

  testWidgets('editing keeps the saved repository and selected events', (
    tester,
  ) async {
    await show(
      tester,
      sub: Subscription(
        id: 1,
        chat: 'reviewer',
        target: 'caldo/app',
        events: const ['pushed', 'closed'],
        created: DateTime.utc(2026),
      ),
    );

    expect(find.text('caldo/app'), findsOneWidget);
    expect(
      tester
          .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
          .groupValue,
      'other',
    );
    for (final label in [s.chatSubPushed, s.chatSubClosed]) {
      final tile = find.widgetWithText(CheckboxListTile, label);
      await tester.scrollUntilVisible(tile, 100, scrollable: scrollable);
      expect(tester.widget<CheckboxListTile>(tile).value, isTrue);
      await tester.tap(tile);
      await tester.pumpAndSettle();
    }
    final save = find.widgetWithText(FilledButton, s.save);
    await tester.scrollUntilVisible(save, 150, scrollable: scrollable);
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
  });
}
