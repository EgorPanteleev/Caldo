import 'package:caldo/l10n/strings.dart';
import 'package:caldo/screens/agents_screen.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final s = S.forCode('en');
  final agents = Agents.instance;

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    agents
      ..roles = const []
      ..rules = const []
      ..allowSets = const []
      ..subscriptions = const [];
  });

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    double scale = 1,
  }) async {
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [S.delegate],
        theme: AppTheme.dark(AppAccent.presets.first),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: screen,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  testWidgets('Roles keeps New role direct and labels setup destinations', (
    tester,
  ) async {
    await pump(tester, const RolesScreen());
    expect(find.byIcon(AgentIcons.roles), findsOneWidget);
    expect(find.text(s.manageAgents), findsNothing);
    for (final (label, screen) in [
      (s.agentRules, RulesScreen),
      (s.permissionSets, AllowSetsScreen),
      (s.keptSubscriptions, KeptSubscriptionsScreen),
    ]) {
      expect(find.text(label), findsNothing);
      await tap(tester, find.byIcon(Icons.more_vert_rounded));
      await tap(tester, find.text(label));
      expect(find.byType(screen), findsOneWidget);
      await back(tester);
    }
    await tap(tester, find.byTooltip(s.newRole));
    expect(find.byType(RoleScreen), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Reviewer');
    for (final (label, screen) in [
      (s.newRule, RuleScreen),
      (s.newPermissionSet, AllowSetScreen),
      (s.newKeptSubscription, SubscriptionScreen),
    ]) {
      await tap(tester, find.text(label));
      expect(find.byType(screen), findsOneWidget);
      await back(tester);
      expect(find.text('Reviewer'), findsOneWidget);
    }
  });

  testWidgets('a short role summary opens all its groups', (tester) async {
    agents
      ..rules = const [
        AgentRule(id: 'r', name: 'Check tests', body: 'Run tests'),
      ]
      ..allowSets = const [AllowSet(id: 'a', name: 'Read files')]
      ..subscriptions = const [KeptSubscription(id: 'k', name: 'Pull requests')]
      ..roles = const [
        AgentRole(
          id: 'role',
          name: 'Reviewer',
          rules: ['r'],
          allowSets: ['a'],
          subscriptions: ['k'],
        ),
      ];
    await pump(tester, const RolesScreen());
    expect(
      find.text('Check tests · Read files · ${s.moreCount(1)}'),
      findsOneWidget,
    );
    await tap(tester, find.text('Reviewer'));
    expect(find.text('Check tests'), findsOneWidget);
    expect(find.text('Read files'), findsOneWidget);
    expect(find.text('Pull requests'), findsOneWidget);
  });

  testWidgets(
    'role choices show the selection and keep changes across sheets',
    (tester) async {
      agents
        ..rules = [
          for (var i = 1; i <= 30; i++)
            AgentRule(id: 'r$i', name: 'Rule $i', body: 'Check $i'),
        ]
        ..allowSets = const [AllowSet(id: 'a', name: 'Read files')]
        ..subscriptions = const [
          KeptSubscription(id: 'k', name: 'Pull requests'),
        ];
      const role = AgentRole(id: 'role', name: 'Reviewer', rules: ['r1']);
      await pump(tester, const RoleScreen(role: role));
      expect(find.text('Rule 1'), findsOneWidget);
      expect(find.text('Rule 2'), findsNothing);
      expect(find.text(s.save).hitTestable(), findsOneWidget);

      await tap(tester, find.text(s.agentRules));
      await tap(tester, find.widgetWithText(CheckboxListTile, 'Rule 1'));
      final last = find.widgetWithText(CheckboxListTile, 'Rule 30');
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      await tap(tester, last);
      await back(tester);
      expect(find.text('Rule 1'), findsNothing);
      expect(find.text('Rule 30'), findsOneWidget);

      for (final (label, item, edit, screen) in [
        (s.permissionSets, 'Read files', s.editPermissionSets, AllowSetsScreen),
        (
          s.keptSubscriptions,
          'Pull requests',
          s.editKeptSubscriptions,
          KeptSubscriptionsScreen,
        ),
      ]) {
        expect(find.text(item), findsNothing);
        await tap(tester, find.text(label));
        await tap(tester, find.widgetWithText(CheckboxListTile, item));
        await tap(tester, find.text(edit));
        expect(find.byType(screen), findsOneWidget);
        await back(tester);
        expect(find.text(item), findsOneWidget);
        expect(find.text('Rule 30'), findsOneWidget);
      }
      expect(find.textContaining(s.roleSubscriptionsHint), findsOneWidget);
    },
  );

  testWidgets('Roles keeps both header actions with larger text', (
    tester,
  ) async {
    await pump(tester, const RolesScreen(), scale: 2);
    expect(find.byTooltip(s.newRole).hitTestable(), findsOneWidget);
    await tap(tester, find.byTooltip(s.manageAgents));
    expect(find.text(s.permissionSets), findsOneWidget);
    await back(tester);
  });
}
