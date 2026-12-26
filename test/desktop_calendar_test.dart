import 'package:caldo/db/database.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/screens/calendar_screen.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/widgets/day_hours.dart';
import 'package:caldo/widgets/desk.dart';
import 'package:caldo/widgets/islands.dart';
import 'package:caldo/widgets/month_grid.dart';
import 'package:caldo/widgets/quick_add_bar.dart';
import 'package:caldo/widgets/reorderable_task_list.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:caldo/widgets/task_card.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_db.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final linux = TargetPlatformVariant.only(TargetPlatform.linux);

  setUpAll(() async {
    await initTestDatabase();
    await initializeDateFormatting();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await resetTestDatabase();
  });

  tearDown(() {
    TaskPanel.instance.close();
    DeskActions.instance.onCalendar = false;
    KeyboardGap.instance.forget();
  });

  tearDownAll(() => AppDatabase.instance.close());

  Future<void> pumpCalendar(
    WidgetTester tester, {
    Size size = const Size(1004, 780),
    bool reduceMotion = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final provider = (await tester.runAsync(seedProvider))!;
    final navigator = GlobalKey<NavigatorState>();
    DeskActions.instance.onCalendar = true;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => provider),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          navigatorKey: navigator,
          navigatorObservers: [DeskScope.observer],
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(disableAnimations: reduceMotion),
            child: DeskScope(
              navigator: navigator,
              builder: (context, wide) =>
                  DeskKeys(navigator: navigator, wide: wide, child: child!),
            ),
          ),
          home: const CalendarScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  final activeGrid = find.byType(MonthGrid).hitTestable();
  final quickAdd = find.byType(QuickAddBar).hitTestable();

  DateTime selected(WidgetTester tester) =>
      tester.widget<QuickAddBar>(quickAdd).date;

  IslandTab tab(WidgetTester tester, String label) => tester.widget<IslandTab>(
    find.ancestor(of: find.text(label), matching: find.byType(IslandTab)),
  );

  Future<void> drainReads(WidgetTester tester) async {
    await tester.runAsync(allTasks);
    await tester.pumpAndSettle();
  }

  Future<void> switchTo(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
    expect(tab(tester, label).selected, isTrue);
  }

  testWidgets('the side pane uses the wide Schedule row spacing', (
    tester,
  ) async {
    await pumpCalendar(tester);
    final list = tester.getRect(find.byType(ReorderableTaskList));
    final row = find.widgetWithText(TaskCard, 'Ship');
    final panel = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is SurfaceBox && w.surface == Surface.panel,
      ),
    );
    expect(panel.left, list.left + 4);
    expect(panel.right, list.right - 4);
    expect(panel.bottom, tester.getBottomLeft(row).dy + 4);
    expect(tester.getTopLeft(row).dx, list.left + 4);
    expect(tester.getTopRight(row).dx, list.right - 4);
    expect(
      find.descendant(of: row, matching: find.byKey(taskCardTintKey)),
      findsOneWidget,
    );
    await drainReads(tester);
  }, variant: linux);

  testWidgets('the three wide views retain the same day pane and add field', (
    tester,
  ) async {
    await pumpCalendar(tester, size: const Size(Desk.breakpoint, 560));
    final day = selected(tester);
    final field = tester.state(quickAdd);
    final expandedHeight = tester.getSize(activeGrid).height;
    expect(tab(tester, 'Expanded month').selected, isTrue);
    expect(tester.widget<MonthGrid>(activeGrid).expansion, 1);

    await switchTo(tester, 'Compact month');
    final compactHeight = tester.getSize(activeGrid).height;
    expect(compactHeight, lessThan(expandedHeight));
    expect(tester.widget<MonthGrid>(activeGrid).expansion, 0);

    await tester.tap(find.byTooltip('Hours'));
    await tester.pumpAndSettle();
    expect(find.byType(DayHours), findsOneWidget);
    await switchTo(tester, 'Week');
    expect(tester.getSize(activeGrid).height, lessThan(compactHeight));
    expect(tester.widget<MonthGrid>(activeGrid).weekCollapse, 1);
    expect(find.byType(DayHours), findsOneWidget);
    expect(selected(tester), day);
    expect(tester.state(quickAdd), same(field));

    await switchTo(tester, 'Expanded month');
    expect(tester.getSize(activeGrid).height, expandedHeight);
    expect(selected(tester), day);
    expect(tester.state(quickAdd), same(field));
    await drainReads(tester);
  }, variant: linux);

  testWidgets('the focused view switches by key and navigation turns weeks', (
    tester,
  ) async {
    await pumpCalendar(tester, reduceMotion: true);
    final today = selected(tester);
    Focus.of(tester.element(find.text('Week'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(tab(tester, 'Week').selected, isTrue);
    expect(selected(tester), today);

    await tester.tap(find.byTooltip('Next week'));
    await tester.pump();
    expect(selected(tester), addDays(today, 7));

    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await tester.pump();
    expect(selected(tester), today);

    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(activeGrid),
        scrollDelta: const Offset(0, 60),
      ),
    );
    await tester.pumpAndSettle();
    expect(selected(tester), addDays(today, 7));

    await tester.tap(find.byTooltip('Today'));
    await tester.pumpAndSettle();
    expect(selected(tester), today);
    await drainReads(tester);
  }, variant: linux);

  testWidgets(
    'expanded month titles still open and drag after a view switch',
    (tester) async {
      await pumpCalendar(tester);
      final day = selected(tester);
      await switchTo(tester, 'Week');
      await switchTo(tester, 'Expanded month');
      final title = find.descendant(
        of: activeGrid,
        matching: find.text('Ship'),
      );
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(TaskPanel.instance.request?.task?.title, 'Ship');
      TaskPanel.instance.close();

      final destination = addDays(day, day.day == 1 ? 1 : -1);
      final target = find.byKey(ValueKey(destination)).hitTestable();
      final from = tester.getCenter(title);
      final to = tester.getCenter(target);
      final drag = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveTo(Offset.lerp(from, to, 0.5)!);
      await tester.pump();
      await drag.moveTo(to);
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
      expect(
        (await tester.runAsync(() => taskNamed('Ship')))?.dueDay,
        destination,
      );
    },
    variant: linux,
  );

  testWidgets(
    'narrowing restores phone controls and reopening keeps the week',
    (tester) async {
      await pumpCalendar(tester);
      final today = selected(tester);
      final lateInMonth = DateTime(today.year, today.month, 28);
      await tester.tap(find.byKey(ValueKey(lateInMonth)).hitTestable());
      await tester.pumpAndSettle();
      await switchTo(tester, 'Week');
      await tester.tap(find.byTooltip('Next week'));
      await tester.pumpAndSettle();
      final next = addDays(lateInMonth, 7);
      expect(selected(tester), next);

      tester.view.physicalSize = const Size(460, 780);
      await tester.pumpAndSettle();
      expect(find.text('Compact month'), findsNothing);
      expect(find.byKey(calendarHandleKey).hitTestable(), findsOneWidget);

      tester.view.physicalSize = const Size(1004, 780);
      await tester.pumpAndSettle();
      expect(tab(tester, 'Week').selected, isTrue);
      expect(selected(tester), next);
      expect(tester.widget<MonthGrid>(activeGrid).selected, next);
      await drainReads(tester);
    },
    variant: linux,
  );
}
