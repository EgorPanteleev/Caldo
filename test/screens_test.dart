import 'dart:async';

import 'package:caldo/db/database.dart';
import 'package:caldo/l10n/strings.dart';
import 'package:caldo/models/special_day.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/models/task_list.dart';
import 'package:caldo/models/task_move.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/providers/vault_provider.dart';
import 'package:caldo/screens/board_screen.dart';
import 'package:caldo/screens/agents_screen.dart';
import 'package:caldo/screens/tasks_screen.dart';
import 'package:caldo/screens/calendar_screen.dart';
import 'package:caldo/screens/home_screen.dart';
import 'package:caldo/screens/search_screen.dart';
import 'package:caldo/screens/settings_screen.dart';
import 'package:caldo/screens/task_edit_screen.dart';
import 'package:caldo/screens/vault_screen.dart';
import 'package:caldo/services/account.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/services/sealing.dart';
import 'package:caldo/services/sync.dart';
import 'package:caldo/settings/settings_preferences.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/look_preset.dart';
import 'package:caldo/theme/pipeline.dart';
import 'package:caldo/theme/tweaks.dart';
import 'package:caldo/utils/dates.dart';
import 'package:caldo/widgets/navigation_glyphs.dart';
import 'package:caldo/widgets/colour_selector.dart';
import 'package:caldo/widgets/day_sheet.dart';
import 'package:caldo/widgets/date_time_pickers.dart';
import 'package:caldo/widgets/form_actions.dart';
import 'package:caldo/widgets/day_hours.dart';
import 'package:caldo/widgets/control_motion.dart';
import 'package:caldo/widgets/gallery_placeholder.dart';
import 'package:caldo/widgets/glass.dart';
import 'package:caldo/widgets/islands.dart';
import 'package:caldo/widgets/put_off.dart';
import 'package:caldo/widgets/quick_add_bar.dart';
import 'package:caldo/widgets/reorderable_task_list.dart';
import 'package:caldo/widgets/task_card.dart';
import 'package:caldo/widgets/notice_bar.dart';
import 'package:caldo/widgets/tick_off.dart';
import 'package:caldo/widgets/month_grid.dart';
import 'package:caldo/widgets/screen_header.dart';
import 'package:caldo/widgets/settings_panel.dart';
import 'package:caldo/widgets/sliver_surface.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/fake_server.dart';
import 'support/test_db.dart';

/// The head and the bar each a blur, as built until 2.66.
const _glassLook =
    '{"v":5,"effects":{"head":[{"kind":"blur"}],"bar":[{"kind":"blur"}]}}';

/// Renders the real screens on a phone-sized surface against a database that
/// has been seeded for real, which also catches layout overflows.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initTestDatabase);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await resetTestDatabase();
  });

  /// Seeds outside the test's fake-async zone — real database I/O cannot
  /// complete inside it — then pumps [screen] with that provider.
  Future<TaskProvider> pumpScreen(
    WidgetTester tester,
    Widget screen, {
    Size size = const Size(1080, 2280),
    ThemeData? theme,
    VaultProvider? vault,
    bool reduceMotion = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    late TaskProvider provider;
    await tester.runAsync(() async => provider = await seedProvider());

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TaskProvider>.value(value: provider),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
          if (vault != null) ChangeNotifierProvider.value(value: vault),
        ],
        child: MaterialApp(
          theme: theme ?? AppTheme.dark(AppAccent.presets.first),
          builder: reduceMotion
              ? (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(disableAnimations: true),
                  child: child!,
                )
              : null,
          home: screen,
        ),
      ),
    );
    await tester.pump();
    return provider;
  }

  /// A small phone — the width where rows and headers are most likely to
  /// overflow.
  const narrow = Size(960, 1920);

  /// Opens the task editor on a small phone, either empty or on the seeded
  /// "Ship" task.
  Future<void> pumpEditor(WidgetTester tester, {bool existing = false}) async {
    late TaskProvider provider;
    Task? ship;
    await tester.runAsync(() async {
      provider = await seedProvider();
      if (existing) ship = await taskNamed('Ship');
    });

    tester.view.physicalSize = narrow;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TaskProvider>.value(value: provider),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: TaskEditScreen(
            task: ship,
            listId: provider.lists.firstWhere((l) => l.name == 'Work').id,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// Lets the database reads a screen started (a month change, say) finish
  /// before the test ends and the next case closes the database.
  Future<void> drainDatabase(WidgetTester tester) => tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 80)),
  );

  testWidgets('sync asks before binding a legacy owner to the current server', (
    tester,
  ) async {
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    final account = Account.instance;
    final sync = Sync.instance;
    final server = FakeServer();
    addTearDown(() async {
      account.email.value = null;
      await sync.drain();
    });
    await tester.runAsync(() async {
      final db = await AppDatabase.instance.database;
      await db.update('sync_state', {'account': 'me', 'cursor': 83});
      account.email.value = 'me@caldo.invalid';
      sync.bind(server);
      await sync.run();
    });
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Sync'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sync'));
    await tester.pumpAndSettle();
    expect(find.text('Confirm sync account'), findsOneWidget);

    await tester.tap(find.text('Sync now'));
    await tester.pumpAndSettle();
    final destination = find.textContaining(server.address);
    expect(destination, findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(destination, findsNothing);
    expect(await tester.runAsync(() => sync.store.state()), ('me', 83));
    expect(await server.pull(0, 500), isEmpty);
  });

  testWidgets('the tasks screen separates overdue from what is due today', (
    tester,
  ) async {
    await pumpScreen(tester, const TasksScreen());

    // The day headings are written as dates now, not shouted section labels.
    expect(find.text('Overdue'), findsOneWidget);
    expect(find.text('Water'), findsOneWidget);
    expect(find.text('Ship'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
    // Undated tasks come last, under their own heading.
    expect(find.text('No date'), findsOneWidget);
    expect(find.text('Someday idea'), findsOneWidget);
    // Today wears the word on a badge and the date beside it: the word on its
    // own used to replace the date, leaving the one day most likely to be
    // looked up as the one day not written down.
    expect(find.text(Dates.dayDate(dayOf(DateTime.now()))), findsOneWidget);
  });

  testWidgets('Schedule shares one neutral panel across groups on a day', (
    tester,
  ) async {
    final provider = await pumpScreen(
      tester,
      const TasksScreen(),
      size: narrow,
    );
    await tester.runAsync(() async {
      final ship = await taskNamed('Ship');
      await provider.add(
        Task(
          title: 'Pack boxes',
          listId: provider.lists
              .firstWhere((list) => list.id != ship.listId)
              .id!,
          dueAt: dayOf(DateTime.now()).millisecondsSinceEpoch,
          createdAt: 0,
        ),
      );
    });
    await tester.pumpAndSettle();

    Finder ofTask(String title) =>
        find.ancestor(of: find.text(title), matching: find.byType(TaskCard));
    Finder panelOf(Finder row) =>
        find.ancestor(of: row, matching: find.byType(SliverSurface));
    Finder inRow(Finder row, Key key) =>
        find.descendant(of: row, matching: find.byKey(key));

    final ship = ofTask('Ship');
    final pack = ofTask('Pack boxes');
    final panel = tester.widget<SliverSurface>(panelOf(ship));
    expect(tester.widget<SliverSurface>(panelOf(pack)), same(panel));
    expect(
      tester.widget<SliverSurface>(panelOf(ofTask('Water'))),
      isNot(same(panel)),
    );
    expect(panel.surface, Surface.panel);
    expect(panel.colour, AppColors.darkPanel);
    expect(find.byType(CardGlass), findsNothing);
    expect(find.text('All day'), findsNothing);
    final clock = find.textContaining(RegExp(r'(3|15):00'));
    expect(clock, findsOneWidget);
    expect(tester.getTopRight(clock).dx, tester.getTopRight(ship).dx - 14);
    expect(tester.getCenter(clock).dy, tester.getCenter(ship).dy);

    for (final row in [ship, pack]) {
      expect(inRow(row, taskCardTintKey), findsNothing);
      final tick = tester.getRect(inRow(row, taskCardTickKey));
      expect(tick.size, const Size.square(44));
      final title = tester.getRect(
        find.text(tester.widget<TaskCard>(row).task.title),
      );
      expect(title.left, tick.right + 4);
      if (row == ship) {
        expect(title.right, lessThan(tester.getTopLeft(clock).dx));
      }
    }

    // At 450 dpi the phone panel leaves 34 physical pixels on each side.
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 450 / 160;
    await tester.pumpAndSettle();
    final bounds = tester.getRect(ship);
    final scale = tester.view.devicePixelRatio;
    expect((bounds.left * scale).round(), 34);
    expect((bounds.right * scale).round(), 1080 - 34);
    await drainDatabase(tester);
  });

  testWidgets(
    'Schedule draws special days and tasks as rows on the same wide panel',
    (tester) async {
      await initializeDateFormatting();
      final provider = await pumpScreen(
        tester,
        const TasksScreen(),
        size: narrow,
      );
      final today = DateTime.now();
      await tester.runAsync(
        () => provider.addSpecialDay(
          SpecialDay(
            name: 'Anna’s birthday',
            month: today.month,
            day: today.day,
            createdAt: 0,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final holidayTitle = find.text('Anna’s birthday');
      final taskTitle = find.text('Ship');
      final holiday = find.ancestor(
        of: holidayTitle,
        matching: find.byType(HolidayCard),
      );
      final taskRow = find.ancestor(
        of: taskTitle,
        matching: find.byType(TaskCard),
      );
      SliverSurface panelOf(Finder row) => tester.widget(
        find.ancestor(of: row, matching: find.byType(SliverSurface)),
      );
      final holidayRect = tester.getRect(holiday);
      final taskRect = tester.getRect(taskRow);
      expect(panelOf(holiday), same(panelOf(taskRow)));
      expect(find.byType(CardGlass), findsNothing);
      expect(holidayRect.left, 12);
      expect(holidayRect.right, narrow.width / 3 - 12);
      expect(holidayRect.left, taskRect.left);
      expect(holidayRect.right, taskRect.right);
      expect(holidayRect.bottom, taskRect.top);
      expect(
        tester.getTopLeft(holidayTitle).dx,
        tester.getTopLeft(taskTitle).dx,
      );
      expect(
        find.descendant(
          of: holiday,
          matching: find.byIcon(Icons.cake_outlined),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: holiday, matching: find.byKey(taskCardTickKey)),
        findsNothing,
      );
      Finder tintOf(Finder row) =>
          find.descendant(of: row, matching: find.byKey(taskCardTintKey));
      final tint = tintOf(holiday);
      final fade = tester.getRect(tint);
      expect(tintOf(taskRow), findsNothing);
      final tick = find.descendant(
        of: taskRow,
        matching: find.byKey(taskCardTickKey),
      );
      expect(fade.left, tester.getTopLeft(tick).dx);
      expect(
        fade.contains(tester.getCenter(find.byIcon(Icons.cake_outlined))),
        isTrue,
      );
      expect(fade.contains(tester.getCenter(holidayTitle)), isTrue);
      final box =
          tester.widget<AnimatedContainer>(tint).decoration as BoxDecoration;
      expect(
        (box.gradient as RadialGradient).colors.first,
        tester
            .widget<HolidayCard>(holiday)
            .holiday
            .color
            .withValues(alpha: 0.10),
      );
      await tester.tap(holidayTitle);
      await tester.pumpAndSettle();
      expect(find.text('Edit special day'), findsOneWidget);
      await drainDatabase(tester);
    },
  );

  testWidgets('Schedule draws a day panel for a special day by itself', (
    tester,
  ) async {
    final provider = await pumpScreen(tester, const TasksScreen());
    final tomorrow = addDays(dayOf(DateTime.now()), 1);
    await tester.runAsync(
      () => provider.addSpecialDay(
        SpecialDay(
          name: 'Team anniversary',
          month: tomorrow.month,
          day: tomorrow.day,
          createdAt: 0,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final panel = find.ancestor(
      of: find.text('Team anniversary'),
      matching: find.byType(SliverSurface),
    );
    expect(tester.widget<SliverSurface>(panel).surface, Surface.panel);
    expect(
      find.descendant(of: panel, matching: find.byType(TaskCard)),
      findsNothing,
    );
    await drainDatabase(tester);
  });

  testWidgets(
    'Schedule paints Panels with the configured opacity and effects',
    (tester) async {
      final previousLook = Look.current;
      addTearDown(() => Look.current = previousLook);
      const tint = Color(0x80F07020);
      final look = Look.current = Look.defaults
          .withColour(Surface.panel, Brightness.dark, tint)
          .withEffects(Surface.panel, [
            Effect(EffectKind.luminosity, {'saturation': 0.0}),
          ]);
      final theme = AppTheme.dark(AppAccent.presets.first, look: look);
      final palette = theme.extension<AppPalette>()!;
      const sample = Key('panel-surface-sample');
      const frame = Key('panel-surface-frame');
      await pumpScreen(
        tester,
        Stack(
          key: frame,
          children: [
            const TasksScreen(),
            Positioned(
              top: 0,
              left: 0,
              width: 20,
              height: 20,
              child: ColoredBox(
                color: palette.bg,
                child: Consumer<SettingsProvider>(
                  builder: (_, _, _) => SurfaceBox(
                    key: sample,
                    surface: Surface.panel,
                    colour: palette.panel,
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ],
        ),
        size: narrow,
        theme: theme,
      );

      final row = find.ancestor(
        of: find.text('Ship'),
        matching: find.byType(TaskCard),
      );
      final rect = tester.getRect(row);
      // Sample the panel in the padding above the trailing time.
      final at = Offset(rect.right - 20, rect.top + 4);
      final reference = tester.getCenter(find.byKey(sample));
      Future<List<int>> pixels() async => (await tester.runAsync(() async {
        final image = await captureImage(tester.element(find.byKey(frame)));
        final bytes = (await image.toByteData())!;
        final width = image.width;
        image.dispose();
        return [
          for (final point in [at, reference])
            bytes.getUint32((point.dy.round() * width + point.dx.round()) * 4),
        ];
      }))!;
      final before = await pixels();
      expect(before.first, before.last);
      expect(before.first, isNot(0xF07020FF));
      expect(before.first, isNot(0x111112FF));

      final settings = tester.element(row).read<SettingsProvider>();
      await tester.runAsync(
        () => settings.update(
          look: look.withColour(
            Surface.panel,
            Brightness.dark,
            tint.withAlpha(48),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final after = await pixels();
      expect(after.first, after.last);
      expect(after.first, isNot(before.first));
      await drainDatabase(tester);
    },
  );

  testWidgets('an opaque day panel hides its blur completely', (tester) async {
    final previousLook = Look.current;
    addTearDown(() => Look.current = previousLook);
    Look.current = Look.defaults
        .withColour(Surface.panel, Brightness.dark, const Color(0xFF202020))
        .withEffects(Surface.panel, [Effect(EffectKind.blur)]);
    await pumpScreen(tester, const TasksScreen(), size: narrow);
    expect(find.text('Ship'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SliverSurface),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
    await drainDatabase(tester);
  });

  testWidgets('Schedule uses one configured blur behind a day of tasks', (
    tester,
  ) async {
    final previousLook = Look.current;
    addTearDown(() => Look.current = previousLook);
    Look.current = Look.defaults
        .withColour(Surface.panel, Brightness.dark, const Color(0x80202020))
        .withEffects(Surface.panel, [Effect(EffectKind.blur)]);
    await pumpScreen(tester, const TasksScreen(), size: narrow);

    final panel = find.ancestor(
      of: find.text('Ship'),
      matching: find.byType(SliverSurface),
    );
    expect(
      find.descendant(of: panel, matching: find.byType(BackdropFilter)),
      findsOneWidget,
    );
    await drainDatabase(tester);
  });

  testWidgets('the Schedule group island floats below the header background', (
    tester,
  ) async {
    const headColour = Color(0xFF194E64);
    final previousLook = Look.current;
    Look.current = Look.defaults.withColour(
      Surface.head,
      Brightness.dark,
      headColour,
    );
    addTearDown(() => Look.current = previousLook);
    await pumpScreen(tester, const TasksScreen(), size: const Size(1080, 900));

    final island = find.byType(Island);
    final islandBounds = tester.getRect(island);
    expect(tester.widget<Island>(island).onGround, isTrue);
    expect(
      tester.getTopLeft(find.text('Overdue')).dy,
      greaterThan(islandBounds.bottom),
    );

    final scroll = Scrollable.of(tester.element(find.text('Overdue')));
    scroll.position.jumpTo(64);
    await tester.pumpAndSettle();

    final background = find.byWidgetPredicate(
      (widget) =>
          widget is DecoratedBox &&
          widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).gradient?.colors.first ==
              headColour,
    );
    expect(background, findsOneWidget);
    expect(tester.getRect(island), islandBounds);
    final headerBounds = tester.getRect(background);
    expect(
      headerBounds.contains(tester.getCenter(find.byKey(screenTitleKey))),
      isTrue,
    );
    expect(headerBounds.bottom, lessThan(islandBounds.top));
    await drainDatabase(tester);
  });

  testWidgets('Schedule closes the gap after a single task is deleted', (
    tester,
  ) async {
    final provider = await pumpScreen(tester, const TasksScreen());
    final ship = find.text('Ship');
    final start = tester.getTopLeft(ship).dy;
    await tester.runAsync(() async {
      final water = await taskNamed('Water');
      await provider.remove(water.id!);
    });
    await tester.pump();
    expect(find.text('Water'), findsNothing);
    expect(tester.getTopLeft(ship).dy, start);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final moving = tester.getTopLeft(ship).dy;
    await tester.pumpAndSettle();
    expect(moving, inExclusiveRange(tester.getTopLeft(ship).dy, start));
    await drainDatabase(tester);
  });

  testWidgets('Schedule makes room when an all-day task is added', (
    tester,
  ) async {
    final provider = await pumpScreen(tester, const TasksScreen());
    final ship = find.text('Ship');
    final start = tester.getTopLeft(ship).dy;
    await tester.runAsync(
      () => provider.add(
        Task(
          title: 'Pack boxes',
          listId: provider.lists.first.id!,
          dueAt: dayOf(DateTime.now()).millisecondsSinceEpoch,
          priority: Priority.high,
          createdAt: DateTime.now().millisecondsSinceEpoch,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Pack boxes'), findsOneWidget);
    expect(tester.getTopLeft(ship).dy, start);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final moving = tester.getTopLeft(ship).dy;
    await tester.pumpAndSettle();
    expect(moving, inExclusiveRange(start, tester.getTopLeft(ship).dy));
    await drainDatabase(tester);
  });

  testWidgets('the calendar lists the selected day below the month grid', (
    tester,
  ) async {
    await pumpScreen(tester, const CalendarScreen());

    // One-letter weekday heads, weekend last.
    expect(find.text('M'), findsOneWidget);
    expect(find.text('W'), findsOneWidget);
    expect(find.text('S'), findsNWidgets(2));
    // Today is selected on open, so its timed task shows under the grid,
    // under a bar naming the day and nothing else.
    expect(find.text('Ship'), findsOneWidget);
    final today = dayOf(DateTime.now());
    expect(find.text(Dates.weekdayShort(today)), findsOneWidget);
    expect(find.textContaining('open'), findsNothing);
  });

  testWidgets('the screens hold up on a narrow phone in light mode', (
    tester,
  ) async {
    final light = AppTheme.light(AppAccent.presets.first);
    await pumpScreen(
      tester,
      const CalendarScreen(),
      size: narrow,
      theme: light,
    );
    expect(find.text('Ship'), findsOneWidget);

    await pumpScreen(tester, const TasksScreen(), size: narrow, theme: light);
    expect(find.text('Overdue'), findsOneWidget);
  });

  testWidgets('Settings lets users retry a failed update check', (
    tester,
  ) async {
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    final check = find.text('Check for updates');
    await tester.drag(find.byType(ListView), const Offset(0, -350));
    await tester.pumpAndSettle();
    expect(check.hitTestable(), findsOneWidget);
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(
      find.text('Couldn’t check for updates. Tap to try again.'),
      findsOne,
    );
    expect(find.text('Caldo is up to date'), findsNothing);
    expect(check.hitTestable(), findsOneWidget);
  });

  testWidgets('settings is a list of pages, and each one opens', (
    tester,
  ) async {
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    expect(find.byType(Divider), findsNothing);

    // Each kind of setting opens a page of its own — on a small phone, so
    // an overflow on any of them fails here — and its arrow comes back.
    for (final (page, row) in [
      ('Screens', 'Screen the app opens on'),
      ('General', 'Times are written'),
      ('Appearance', 'Accent colour'),
      ('Calendar', 'Start week on Monday'),
      ('Tasks', 'Clear completed tasks'),
      ('Reminders', 'Timed tasks'),
      ('Backup', 'Save a backup'),
    ]) {
      expect(find.text(row), findsNothing, reason: 'not on the list');
      // Scrolled into reach, but not up under the title the rows pass
      // under, where `ensureVisible` would put it.
      while (find.text(page).hitTestable().evaluate().isEmpty) {
        await tester.drag(find.byType(ListView), const Offset(0, -100));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text(page));
      await tester.pumpAndSettle();
      expect(find.text(row), findsOneWidget, reason: '$page has $row');
      expect(find.byType(Divider), findsNothing, reason: page);
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
    }
    await tester.scrollUntilVisible(find.text('ABOUT'), 100);
    expect(find.text('ABOUT'), findsOneWidget);
    expect(find.text('Never saved'), findsOneWidget);
  });

  testWidgets('Debug is on the list for an admin only, and opens', (
    tester,
  ) async {
    addTearDown(() {
      Account.instance.admin.value = false;
      Tweaks.instance.clear();
    });
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    expect(find.text('Debug'), findsNothing);

    Account.instance.admin.value = true;
    await tester.pump();
    await tester.scrollUntilVisible(find.text('Debug'), 100);
    await tester.tap(find.text('Debug'));
    await tester.pumpAndSettle();

    // Off, the colours are out of the way; on, every one of them is there,
    // on a small phone so an overflow fails.
    expect(find.text('Ground'), findsNothing);
    await tester.runAsync(() => Tweaks.instance.setOn(true));
    await tester.pumpAndSettle();
    expect(find.text('Ground'), findsNWidgets(2));
    await tester.scrollUntilVisible(find.text('Reset everything'), 200);
    expect(find.text('Day chips, opened month'), findsOneWidget);
  });

  testWidgets('surfaces are set on sliders, shown as they move', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    // The head and the bar as glass, as they were built until 2.66.
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    await tester.runAsync(
      () => Provider.of<SettingsProvider>(
        tester.element(find.byType(SettingsScreen)),
        listen: false,
      ).update(look: Look.fromStorage(_glassLook)),
    );
    await tester.pump();
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Surfaces'));
    await tester.pumpAndSettle();
    final sample = find.text('Water the plants');
    final overviewPosition = tester.getTopLeft(sample);
    final settings = Provider.of<SettingsProvider>(
      tester.element(find.byType(SettingsScreen, skipOffstage: false)),
      listen: false,
    );

    // Each surface has its colour and its effects on a page of its own:
    // each glass a blur with its colour over, as built, and no grain
    // anywhere. There is no Background any more.
    expect(find.text('Background'), findsNothing);
    expect(find.text('Screens'), findsOneWidget);
    expect(find.text('Top of screens'), findsOneWidget);
    expect(find.text('Tab bar and plus'), findsOneWidget);
    expect(find.textContaining('· Blur'), findsNWidgets(2));
    expect(find.textContaining('Grain'), findsNothing);
    await tester.ensureVisible(find.text('Top of screens'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Top of screens'));
    await tester.pumpAndSettle();
    expect(find.text('Colour'), findsOneWidget);
    final surfacePosition = tester.getTopLeft(sample);

    // Its colour's opacity, tried on the page alone and kept when let go.
    await tester.drag(find.byType(Slider).first, const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(settings.tried.value, isNull);
    expect(settings.look.colourOf(Surface.head, Brightness.dark)!.a, 0);

    // Opened, its radius dragged to none while the finger is down, and
    // kept once let go: drawn again between the steps, as on a phone,
    // the tile is kept and the drag with it.
    await tester.scrollUntilVisible(
      find.text('1. Blur'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('2. Tint'), findsNothing);
    await tester.ensureVisible(find.text('1. Blur'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1. Blur'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final effect = find.byType(ControlReveal);
    final openingHeight = tester.getSize(effect).height;
    await tester.pumpAndSettle();
    expect(openingHeight, inExclusiveRange(0, tester.getSize(effect).height));
    expect(find.byType(Divider), findsNothing);
    expect(find.text('17'), findsOneWidget);
    final radius = await tester.startGesture(
      tester.getCenter(
        find.byWidgetPredicate((w) => w is Slider && w.value == 17),
      ),
    );
    await radius.moveBy(const Offset(-40, 0));
    await tester.pump();
    expect(settings.tried.value, isNotNull);
    expect(tester.getTopLeft(sample), surfacePosition);
    await radius.moveBy(const Offset(-600, 0));
    await tester.pump();
    await radius.up();
    await tester.pumpAndSettle();
    expect(Look.current.effectsOf(Surface.head).first.number('radius'), 0);
    expect(settings.look.effectsOf(Surface.head).first.number('radius'), 0);

    // Luminosity added after it, from the list of every effect.
    await tester.scrollUntilVisible(
      find.text('Add effect'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Add effect'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add effect'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.textContaining('Luminosity —'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Luminosity —'));
    await tester.pumpAndSettle();
    expect(settings.look.effectsOf(Surface.head).map((e) => e.kind), [
      EffectKind.blur,
      EffectKind.luminosity,
    ]);
    expect(settings.look.effectsOf(Surface.bar), [Effect(EffectKind.blur)]);

    // Used on every glass, then the head put back as built.
    await tester.scrollUntilVisible(
      find.text('Use on every glass'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Use on every glass'));
    await tester.pumpAndSettle();
    expect(
      settings.look.effectsOf(Surface.bar),
      settings.look.effectsOf(Surface.head),
    );
    // The effects' way back, under the colour's.
    await tester.tap(find.text('Back to default').last);
    await tester.pumpAndSettle();
    expect(settings.look.effectsOf(Surface.head), isEmpty);
    tester.state<NavigatorState>(find.byType(Navigator).last).pop();
    await tester.pumpAndSettle();
    expect(find.textContaining('· Blur → Luminosity'), findsOneWidget);

    // The cards have no effects as built, and no switch to make them a
    // glass: a blur does that.
    await tester.scrollUntilVisible(
      find.text('Cards').hitTestable(),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Cards'));
    await tester.pumpAndSettle();
    expect(find.text('1. Grain'), findsNothing);
    expect(find.text('Glass'), findsNothing);
    expect(settings.look.effectsOf(Surface.cards), isEmpty);
    expect(find.text('Use on every glass'), findsNothing);
    tester.state<NavigatorState>(find.byType(Navigator).last).pop();
    await tester.pumpAndSettle();

    // On a small phone, so an overflow on any row fails.
    await tester.scrollUntilVisible(find.text('Back to default'), 200);
    expect(find.text('Corners'), findsOneWidget);
    expect(tester.getTopLeft(sample), overviewPosition);
    await tester.ensureVisible(find.text('Back to default'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back to default'));
    await tester.pumpAndSettle();
    expect(Look.current, Look.defaults);
  });

  testWidgets('a surface is saved as a pipeline, and others put on it', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    // The head and the bar as glass, as they were built until 2.66.
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    await tester.runAsync(
      () => Provider.of<SettingsProvider>(
        tester.element(find.byType(SettingsScreen)),
        listen: false,
      ).update(look: Look.fromStorage(_glassLook)),
    );
    await tester.pump();
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Surfaces'));
    await tester.pumpAndSettle();
    final settings = Provider.of<SettingsProvider>(
      tester.element(find.byType(SettingsScreen, skipOffstage: false)),
      listen: false,
    );
    Future<void> open(String row) async {
      await tester.scrollUntilVisible(
        find.text(row),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text(row));
      await tester.pumpAndSettle();
      await tester.tap(find.text(row));
      await tester.pumpAndSettle();
    }

    Future<void> back() async {
      tester.state<NavigatorState>(find.byType(Navigator).last).pop();
      await tester.pumpAndSettle();
    }

    // The head's colour and blur kept as Frost, the head on it.
    await open('Top of screens');
    await tester.tap(find.text('Save as a pipeline'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(presetNameFieldKey), 'Frost');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final frost = settings.look.pipelines.single;
    expect(settings.look.pipelineOf(Surface.head), frost);
    expect(find.text('Save as a pipeline'), findsNothing);
    expect(find.textContaining("are the pipeline's"), findsOneWidget);
    await back();

    // The tab bar picks it.
    await open('Tab bar and plus');
    await tester.tap(find.text('No pipeline'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Frost').last);
    await tester.pumpAndSettle();
    expect(settings.look.pipelineOf(Surface.bar)?.id, frost.id);
    expect(find.textContaining('Also on it: Top of screens'), findsOneWidget);
    await back();

    // On its own page, noise added reaches both, and the panels put on it.
    await open('Frost');
    final sample = find.text('Water the plants');
    final previewPosition = tester.getTopLeft(sample);
    await tester.scrollUntilVisible(
      find.text('Add effect'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Add effect'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add effect'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.textContaining('Noise —'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Noise —'));
    await tester.pumpAndSettle();
    for (final surface in [Surface.head, Surface.bar]) {
      expect(settings.look.effectsOf(surface).map((e) => e.kind), [
        EffectKind.blur,
        EffectKind.noise,
      ]);
    }
    Finder effectHeader(String title) =>
        find.widgetWithText(ReorderableDelayedDragStartListener, title);
    final noise = effectHeader('2. Noise');
    final blur = effectHeader('1. Blur');
    await tester.ensureVisible(blur);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Semantics>(
            find.descendant(
              of: noise,
              matching: find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.expanded != null,
              ),
            ),
          )
          .properties
          .expanded,
      isTrue,
    );

    // Drag from the title while its settings are open.
    final source = tester.getCenter(find.text('2. Noise'));
    final distance =
        tester.getTopLeft(blur).dy - tester.getTopLeft(noise).dy + 8;
    final drag = await tester.startGesture(source);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await drag.moveBy(Offset(0, distance));
    await tester.pumpAndSettle();
    await drag.up();
    await tester.pumpAndSettle();
    for (final surface in [Surface.head, Surface.bar]) {
      expect(settings.look.effectsOf(surface).map((e) => e.kind), [
        EffectKind.noise,
        EffectKind.blur,
      ]);
    }

    final reorderedNoise = effectHeader('1. Noise');
    await tester.ensureVisible(reorderedNoise);
    await tester.pumpAndSettle();
    expect(find.text('Lightness'), findsOneWidget);
    await tester.tap(find.text('1. Noise'));
    await tester.pumpAndSettle();
    expect(find.text('Lightness'), findsNothing);

    // Open a row at the bottom of the viewport. The first slider should
    // come into view so it can be adjusted immediately.
    await Scrollable.ensureVisible(
      tester.element(reorderedNoise),
      alignment: 1,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('1. Noise'));
    await tester.pumpAndSettle();
    expect(find.text('Lightness'), findsOneWidget);
    final noiseSlider = find.byWidgetPredicate(
      (w) => w is Slider && w.value == Effect(EffectKind.noise).number('noise'),
    );
    expect(noiseSlider.hitTestable(), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('Panels'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Panels'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Panels'));
    await tester.pumpAndSettle();
    expect(settings.look.usersOf(settings.look.pipelines.single), [
      Surface.head,
      Surface.bar,
      Surface.panel,
    ]);

    // Its opacity, saved from the head at 65%, is the panel's too.
    Color panel() =>
        settings.look.colourIn(Surface.panel, AppPalette.dark, Brightness.dark);
    expect(settings.look.pipelines.single.opacity, 0.65);
    expect(panel().a, closeTo(0.65, 0.001));
    final opacity = find.byWidgetPredicate(
      (w) => w is Slider && w.value == 0.65,
    );
    await tester.scrollUntilVisible(
      opacity,
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(opacity);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Back to default'), findsNothing);
    tester.widget<Slider>(opacity).onChangeEnd!(1);
    await tester.pumpAndSettle();
    expect(settings.look.pipelines.single.opacity, 1);
    expect(panel().a, 1);

    // Deleted, each goes back to its own.
    await tester.scrollUntilVisible(
      find.text('Delete pipeline'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Delete pipeline'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(sample), previewPosition);
    await tester.tap(find.text('Delete pipeline'));
    await tester.pumpAndSettle();
    expect(settings.look.pipelines, isEmpty);
    expect(settings.look.effectsOf(Surface.panel), Surface.panel.stock);
    expect(find.text('New pipeline'), findsOneWidget);
  });

  testWidgets('pipeline controls restore the selected preset at each scope', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    final settings = tester
        .element(find.byType(SettingsScreen))
        .read<SettingsProvider>();
    final pipeline = Pipeline(
      id: 1,
      name: 'Frost',
      colours: {'dark': 0x224466, 'light': 0xAACCEE},
      opacity: .46,
      effects: [
        Effect(EffectKind.blur, {'radius': 24.0}),
      ],
    );
    final saved = Look.defaults
        .withPipeline(pipeline)
        .using(Surface.head, pipeline);
    final edited = saved
        .withPipeline(
          pipeline.copyWith(
            name: 'Edited frost',
            colours: {'dark': 0x993311, 'light': 0xBB7733},
            opacity: () => .8,
            effects: [
              Effect(EffectKind.blur, {'radius': 12.0}),
              Effect(EffectKind.noise),
            ],
          ),
        )
        .using(Surface.head, null)
        .using(Surface.bar, pipeline)
        .copyWith(corners: 8);
    await tester.runAsync(() async {
      await settings.update(look: saved);
      await settings.savePreset('Studio');
      await settings.addPresets([
        LookPreset(
          name: 'Different preset',
          themeMode: settings.themeMode,
          accent: settings.accent,
          look: edited,
        ),
      ]);
      await settings.update(look: edited);
    });
    expect(settings.basePreset?.name, 'Studio');
    expect(settings.presetInForce, isNull);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Surfaces'));
    await tester.pumpAndSettle();

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    final editedRow = find.text('Edited frost');
    await tester.scrollUntilVisible(editedRow, 200);
    await tap(editedRow);
    Finder back(String? value) => find.byWidgetPredicate(
      (w) =>
          w is SettingsRow && w.title == 'Back to Studio' && w.value == value,
    );
    Finder sliderReset(String label) => find.descendant(
      of: find.ancestor(of: find.text(label), matching: find.byType(Row)).first,
      matching: find.byTooltip('Back to Studio'),
    );
    Pipeline current() => settings.look.pipelines.single;

    final baseColour = ListStyle.idOf(pipeline.baseOf(Brightness.dark)!);
    await tap(back(baseColour));
    expect(current().baseOf(Brightness.dark), pipeline.baseOf(Brightness.dark));
    expect(current().baseOf(Brightness.light), const Color(0xFFBB7733));
    expect(current().opacity, .8);
    await tap(sliderReset('Opacity'));
    expect(current().opacity, .46);
    expect(settings.look.usersOf(current()), [Surface.bar]);

    final controls = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('1. Blur'),
      160,
      scrollable: controls,
    );
    await tap(find.text('1. Blur'));
    await tap(sliderReset('Radius'));
    expect(current().effects.first.number('radius'), 24);
    expect(current().effects, hasLength(2));
    expect(find.byTooltip('Back to default'), findsNothing);

    await tester.scrollUntilVisible(back('Blur'), 160, scrollable: controls);
    await tap(back('Blur'));
    expect(current().effects, pipeline.effects);
    expect(current().name, 'Edited frost');

    await tester.scrollUntilVisible(back(null), -200, scrollable: controls);
    await tap(back(null));
    expect(settings.look, saved.copyWith(corners: 8));

    final haze = Pipeline(id: pipeline.id, name: 'Haze');
    await tester.runAsync(
      () => settings.update(
        look: settings.look.withPipeline(haze).using(Surface.bar, haze),
      ),
    );
    tester.state<NavigatorState>(find.byType(Navigator).last).pop();
    await tester.pumpAndSettle();
    final head = find.text('Top of screens');
    await tester.scrollUntilVisible(head, -200);
    await tap(head);
    expect(find.text('Haze'), findsOneWidget);
    await tap(back('Frost'));
    expect(settings.look.pipelineOf(Surface.head), pipeline);
    expect(settings.look.pipelineOf(Surface.bar), haze.copyWith(id: 2));

    final prefs = (await tester.runAsync(SharedPreferences.getInstance))!;
    expect(SettingsPreferences.appearance(prefs).look, settings.look);
  });

  testWidgets('Surfaces builds only nearby pipeline rows while scrolling', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    final settings = tester
        .element(find.byType(SettingsScreen))
        .read<SettingsProvider>();
    final look = Look(
      pipelines: [
        for (var i = 1; i <= 100; i++) Pipeline(id: i, name: 'Saved effect $i'),
      ],
    );
    await tester.runAsync(() => settings.update(look: look));
    await tester.pump();
    for (final title in ['Appearance', 'Surfaces']) {
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
    }
    final first = find.text('Saved effect 1');
    await tester.scrollUntilVisible(first, 250);
    await tester.pumpAndSettle();
    final rows = find.textContaining('Saved effect ');
    expect(rows.evaluate().length, lessThan(25));
    final last = find.text('Saved effect 100');
    await tester.scrollUntilVisible(last, 300);
    await tester.pumpAndSettle();
    expect(first, findsNothing);
    expect(rows.evaluate().length, lessThan(25));
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(find.text('Rename pipeline'), findsOneWidget);
  });

  testWidgets('a pipeline can be duplicated and edited independently', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    final settings = tester
        .element(find.byType(SettingsScreen))
        .read<SettingsProvider>();
    final source = Pipeline(
      id: 4,
      name: 'Frost',
      colours: {'dark': 0x234567, 'light': 0xABCDEF},
      opacity: 0.4,
      effects: [
        Effect(EffectKind.blur, {'radius': 12.0}),
        Effect(EffectKind.color, {'colour': 0xFF194E64}),
      ],
    );
    final original = Look.defaults
        .withPipeline(source)
        .using(Surface.head, source)
        .using(Surface.bar, source);
    await tester.runAsync(() => settings.update(look: original));
    await tester.pump();
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Surfaces'));
    await tester.pumpAndSettle();
    final row = find.text('Frost');
    await tester.scrollUntilVisible(row, 200);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();

    final duplicate = find.text('Duplicate pipeline');
    await tester.ensureVisible(duplicate);
    await tester.pumpAndSettle();
    await tester.tap(duplicate);
    await tester.pumpAndSettle();
    final name = find.byKey(presetNameFieldKey);
    expect(tester.widget<TextField>(name).controller!.text, 'Frost (copy)');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(settings.look, original);

    await tester.tap(duplicate);
    await tester.pumpAndSettle();
    await tester.enterText(name, 'Morning frost');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final copy = settings.look.pipelines.last;
    expect(settings.look.pipelines, hasLength(2));
    expect(copy.toJson()..remove('restoreKey'), {
      ...source.toJson(),
      'id': 5,
      'name': 'Morning frost',
    });
    expect(settings.look.usersOf(source), [Surface.head, Surface.bar]);
    expect(settings.look.usersOf(copy), isEmpty);
    expect(find.text('Morning frost'), findsWidgets);

    await tester.tap(find.text('Rename pipeline'));
    await tester.pumpAndSettle();
    await tester.enterText(name, 'Evening frost');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(settings.look.pipelines, [
      source,
      copy.copyWith(name: 'Evening frost'),
    ]);
    final prefs = (await tester.runAsync(SharedPreferences.getInstance))!;
    expect(SettingsPreferences.appearance(prefs).look, settings.look);
  });

  testWidgets('an unused pipeline previews its last slider while dragging', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    final settings = tester
        .element(find.byType(SettingsScreen))
        .read<SettingsProvider>();
    final pipeline = Pipeline(
      id: 1,
      name: 'Frost',
      effects: [Effect(EffectKind.refraction)],
    );
    await tester.runAsync(
      () => settings.update(look: Look.defaults.withPipeline(pipeline)),
    );
    await tester.pump();
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Surfaces'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Frost'), 200);
    await tester.ensureVisible(find.text('Frost'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Frost'));
    await tester.pumpAndSettle();

    final sample = find
        .byWidgetPredicate(
          (w) =>
              w is SurfaceBox &&
              w.surface == Surface.bar &&
              w.previewLook != null,
        )
        .first;
    final preview = find.ancestor(of: sample, matching: find.byType(ClipRRect));
    final backdrop = tester.widget<DecoratedBox>(
      find.descendant(
        of: preview.last,
        matching: find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).gradient is LinearGradient,
        ),
      ),
    );
    final gradient =
        (backdrop.decoration as BoxDecoration).gradient! as LinearGradient;
    final stops = gradient.stops!;
    // The sample's own colours meet in transitions, without a hard seam.
    for (var i = 1; i < stops.length; i++) {
      expect(stops[i] - stops[i - 1], greaterThan(0.04));
    }
    final position = tester.getTopLeft(sample);
    double tintInSample() => tester
        .widget<SurfaceBox>(sample)
        .previewLook!
        .effectsOf(Surface.bar)
        .single
        .number('tint');
    expect(tintInSample(), 0);

    final effect = find.text('1. Liquid glass');
    final controls = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(effect, 200, scrollable: controls);
    await tester.ensureVisible(effect);
    await tester.pumpAndSettle();
    await tester.tap(effect);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Tint colour'),
      200,
      scrollable: controls,
    );
    await tester.pumpAndSettle();
    final tint = find.byWidgetPredicate(
      (w) => w is Slider && w.value == 0 && w.max == 1,
    );
    await tester.ensureVisible(tint);
    await tester.pumpAndSettle();
    expect(tint.hitTestable(), findsOneWidget);
    final drag = await tester.startGesture(tester.getCenter(tint));
    await drag.moveBy(const Offset(45, 0));
    await tester.pump();
    expect(tintInSample(), greaterThan(0));
    expect(settings.look.pipelines.single, pipeline);
    expect(tester.getTopLeft(sample), position);
    await drag.up();
    await tester.pumpAndSettle();
    expect(
      settings.look.pipelines.single.effects.single.number('tint'),
      tintInSample(),
    );
    expect(settings.look.usersOf(pipeline), isEmpty);
  });

  testWidgets('an appearance is saved as a preset and put back with a tap', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    final settings = Provider.of<SettingsProvider>(
      tester.element(find.byType(SettingsScreen, skipOffstage: false)),
      listen: false,
    );
    final round = Look.defaults.copyWith(corners: 24);
    await tester.runAsync(
      () => settings.update(accent: AppAccent.byId('teal'), look: round),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Presets'));
    await tester.pumpAndSettle();
    expect(find.textContaining('A preset keeps'), findsOneWidget);

    await tester.tap(find.text('Save current appearance'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(presetNameFieldKey), 'Round');
    await tester.pumpAndSettle();
    expect(find.text('Replaces the preset of this name'), findsNothing);
    await tester.runAsync(() async {
      await tester.tap(find.text('Save'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(settings.presets.single.name, 'Round');
    expect(settings.presetInForce?.name, 'Round');
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);

    // Changed since, it is no longer ticked; a tap puts it all back.
    await tester.runAsync(
      () =>
          settings.update(accent: AppAccent.presets.first, look: Look.defaults),
    );
    await tester.pumpAndSettle();
    expect(settings.presetInForce, isNull);
    expect(find.byIcon(Icons.check_rounded), findsNothing);
    await tester.runAsync(() async {
      await tester.tap(find.text('Round'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(settings.look, round);
    expect(settings.accent.id, 'teal');
    expect(Look.current, round);

    // Renamed, then deleted, from its own menu.
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(presetNameFieldKey), 'Soft');
    await tester.runAsync(() async {
      await tester.tap(find.text('Save'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(find.text('Soft'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Delete'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(settings.presets, isEmpty);
  });

  testWidgets('presets are copied as text and pasted back', (tester) async {
    addTearDown(() => Look.current = Look.defaults);
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        } else if (call.method == 'Clipboard.getData') {
          return clipboard == null ? null : {'text': clipboard};
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    final settings = Provider.of<SettingsProvider>(
      tester.element(find.byType(SettingsScreen, skipOffstage: false)),
      listen: false,
    );
    final round = Look.defaults.copyWith(corners: 24);
    await tester.runAsync(() async {
      await settings.update(accent: AppAccent.byId('teal'), look: round);
      await settings.savePreset('Round');
    });
    await tester.tap(find.text('Presets'));
    await tester.pumpAndSettle();

    // Nothing to paste yet.
    await tester.runAsync(() async {
      await tester.tap(find.text('Paste preset'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(find.text('No preset on the clipboard'), findsOneWidget);

    // Copied from its menu, as text an agent can read.
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Copy').last);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(clipboard, contains('"name": "Round"'));

    // Pasted back under another name, it is kept beside the first.
    clipboard = clipboard!.replaceFirst('"Round"', '"Round too"');
    await tester.runAsync(() async {
      await tester.tap(find.text('Paste preset'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(settings.presets.map((p) => p.name), ['Round', 'Round too']);
    expect(settings.presets.last.look, round);
    expect(settings.presets.last.accent.id, 'teal');
    expect(find.text('Copy all presets'), findsOneWidget);
  });

  testWidgets('a built-in preset is put in force with a tap and gone back to', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    final settings = Provider.of<SettingsProvider>(
      tester.element(find.byType(SettingsScreen, skipOffstage: false)),
      listen: false,
    );
    await tester.tap(find.text('Presets'));
    await tester.pumpAndSettle();
    expect(find.text('BUILT IN'), findsOneWidget);
    expect(find.text('Indigo'), findsNothing);
    // Not renamed or deleted: no menu of its own.
    expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);

    await tester.runAsync(() async {
      await tester.tap(find.text('Midnight Glass'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    final midnight = LookPreset.builtIn.singleWhere(
      (preset) => preset.name == 'Midnight Glass',
    );
    expect(settings.look, midnight.look);
    expect(settings.accent.id, 'blue');
    expect(settings.themeMode, ThemeMode.dark);
    expect(settings.presetInForce, midnight);
    expect(settings.presets, isEmpty);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);

    // Changed since, a way back still goes back to it.
    await tester.runAsync(
      () => settings.update(look: midnight.look.copyWith(corners: 6)),
    );
    expect(settings.presetInForce, isNull);
    expect(settings.basePreset, midnight);
    expect(settings.baseLook, midnight.look);
  });

  testWidgets('phone Presets shows the new built-ins by name and applies one', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Presets'));
    await tester.pumpAndSettle();

    expect(find.text('Indigo'), findsNothing);
    expect(find.text('Midnight Glass'), findsOneWidget);
    expect(find.text('Daylight Glass'), findsOneWidget);
    final rose = find.text('Rose Paper');
    await tester.ensureVisible(rose);
    await tester.pumpAndSettle();
    expect(rose.hitTestable(), findsOneWidget);
    await tester.tap(rose);
    await tester.pumpAndSettle();

    final settings = Provider.of<SettingsProvider>(
      tester.element(rose),
      listen: false,
    );
    expect(settings.presetInForce?.name, 'Rose Paper');
    expect(settings.themeMode, ThemeMode.light);
    expect(settings.accent.id, 'pink');
    expect(settings.presets, isEmpty);
    expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);
  });

  testWidgets('a way back in Appearance goes back to the preset in force', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    final settings = Provider.of<SettingsProvider>(
      tester.element(find.byType(SettingsScreen, skipOffstage: false)),
      listen: false,
    );
    final round = Look.defaults
        .copyWith(corners: 24)
        .withColour(Surface.panel, Brightness.dark, const Color(0xFF3366CC));
    await tester.runAsync(() async {
      await settings.update(look: round);
      await settings.savePreset('Round');
      // Changed since, the preset is no longer in force but still the one
      // to go back to.
      await settings.update(
        look: round
            .copyWith(corners: 6)
            .withColour(
              Surface.panel,
              Brightness.dark,
              const Color(0xFFCC3333),
            ),
      );
    });
    await tester.pumpAndSettle();
    expect(settings.presetInForce, isNull);
    expect(settings.basePreset?.name, 'Round');

    await tester.tap(find.text('Surfaces'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Back to Round'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Back to Round'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back to Round'));
    await tester.pumpAndSettle();
    expect(settings.look, round);
    expect(Look.current, round);

    // Renamed, the way back follows it; deleted, it goes back to as built.
    await tester.runAsync(
      () => settings.renamePreset(settings.presets.single, 'Soft'),
    );
    await tester.runAsync(
      () => settings.update(look: round.copyWith(corners: 6)),
    );
    expect(settings.basePreset?.name, 'Soft');
    await tester.runAsync(() => settings.deletePreset(settings.presets.single));
    expect(settings.basePreset, isNull);
    expect(settings.baseLook, Look.defaults);
  });

  testWidgets('Appearance saves and resets a custom subchat connector colour', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    final settings = tester
        .element(find.byType(SettingsScreen))
        .read<SettingsProvider>();
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Surfaces'));
    await tester.pumpAndSettle();
    final connectors = find.text('Subchat connectors');
    await tester.scrollUntilVisible(
      connectors,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(connectors);
    await tester.pumpAndSettle();
    await tester.tap(connectors);
    await tester.pumpAndSettle();
    expect(find.text('Project colour'), findsNWidgets(2));

    await tester.tap(find.text('Colour'));
    await tester.pumpAndSettle();
    final shade = find.byKey(shadeSquareKey);
    await tester.tapAt(tester.getBottomLeft(shade) + const Offset(5, -5));
    await tester.pumpAndSettle();
    expect(find.text('#000000'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('#000000'), findsOneWidget);

    final saved = (await tester.runAsync(SettingsProvider.exported))!;
    final reloaded = Look.fromStorage(saved['app_look']);
    expect(
      reloaded.colourOf(Surface.subchatLines, Brightness.dark),
      const Color(0xFF000000),
    );
    expect(reloaded.colourOf(Surface.subchatLines, Brightness.light), isNull);

    await tester.tap(find.text('Back to default'));
    await tester.pumpAndSettle();
    expect(
      settings.look.colourOf(Surface.subchatLines, Brightness.dark),
      isNull,
    );
    expect(find.text('Project colour'), findsNWidgets(2));
  });

  testWidgets('Reply icon and circle preview, save and reset independently', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    Future<void> pick(String hex) async {
      await tap('Colour');
      await tester.enterText(find.byType(TextField), hex);
      await tester.pumpAndSettle();
      await tap('Save');
    }

    await tap('Appearance');
    await tap('Surfaces');
    await tester.scrollUntilVisible(
      find.text('Reply icon'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Reply icon'));
    await tester.pumpAndSettle();
    await tap('Reply icon');
    Color? arrow() =>
        tester.widget<Icon>(find.byIcon(Icons.reply_rounded)).color;
    expect(arrow(), Colors.white);
    await tap('Reply circle');
    await pick('#FFFFFF');
    expect(arrow(), ListStyle.markOn(Colors.white));
    tester.state<NavigatorState>(find.byType(Navigator).last).pop();
    await tester.pumpAndSettle();
    await pick('#173E75');
    const ink = Color(0xFF173E75);
    expect(arrow(), ink);
    final saved = (await tester.runAsync(SettingsProvider.exported))!;
    final look = Look.fromStorage(saved['app_look']);
    expect(look.colourOf(Surface.replyIcon, Brightness.dark), ink);
    expect(look.colourOf(Surface.replyCircle, Brightness.dark), Colors.white);
    expect(look.colourOf(Surface.replyIcon, Brightness.light), isNull);
    expect(look.colourOf(Surface.replyCircle, Brightness.light), isNull);

    await tap('Reply circle');
    await tap('Back to default');
    expect(arrow(), ink);
    expect(Look.current.colourOf(Surface.replyCircle, Brightness.dark), isNull);
    tester.state<NavigatorState>(find.byType(Navigator).last).pop();
    await tester.pumpAndSettle();
    await tap('Back to default');
    expect(arrow(), Colors.white);
    expect(Look.current.colourOf(Surface.replyIcon, Brightness.dark), isNull);
  });

  testWidgets('Appearance previews, saves and resets Gallery placeholders', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    final settings = tester
        .element(find.byType(SettingsScreen))
        .read<SettingsProvider>();
    for (final name in ['Appearance', 'Surfaces']) {
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }
    final row = find.text('Gallery placeholders');
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    final sample = find.byType(GalleryPlaceholder);
    final built = tester.widget<GalleryPlaceholder>(sample).colour;

    await tester.tap(find.text('Colour'));
    await tester.pumpAndSettle();
    final shade = find.byKey(shadeSquareKey);
    await tester.tapAt(tester.getBottomLeft(shade) + const Offset(5, -5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(tester.widget<GalleryPlaceholder>(sample).colour, isNot(built));

    final opacity = find.byType(Slider);
    await tester.tapAt(tester.getCenter(opacity));
    await tester.pumpAndSettle();
    final saved = (await tester.runAsync(SettingsProvider.exported))!;
    final reloaded = Look.fromStorage(saved['app_look']);
    const surface = Surface.galleryPlaceholders;
    final colour = reloaded.colourOf(surface, Brightness.dark)!;
    expect(ListStyle.idOf(colour), '#000000');
    expect(colour.a, closeTo(0.5, 0.05));
    expect(reloaded.colourOf(surface, Brightness.light), isNull);

    await tester.tap(find.text('Back to default'));
    await tester.pumpAndSettle();
    expect(settings.look.colourOf(surface, Brightness.dark), isNull);
    expect(tester.widget<GalleryPlaceholder>(sample).colour, built);
  });

  testWidgets('Appearance previews, saves and resets selected tab icons', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    for (final name in ['Appearance', 'Surfaces']) {
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }
    final selectedIcons = find.text('Selected tab icons');
    await tester.ensureVisible(selectedIcons);
    await tester.pumpAndSettle();
    await tester.tap(selectedIcons);
    await tester.pumpAndSettle();

    TasksGlyph sample() => tester.widget<TasksGlyph>(find.byType(TasksGlyph));
    expect(sample().selected, isTrue);
    final calendar = find.byType(CalendarGlyph);
    expect(
      tester.widget<CalendarGlyph>(calendar).color,
      AppTheme.of(tester.element(calendar)).muted,
    );
    await tester.tap(find.text('Icon style'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Outline'));
    await tester.pumpAndSettle();
    expect(sample().selected, isFalse);

    await tester.tap(find.text('Colour'));
    await tester.pumpAndSettle();
    final shade = find.byKey(shadeSquareKey);
    await tester.tapAt(tester.getBottomLeft(shade) + const Offset(5, -5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(sample().color, const Color(0xFF000000));

    final saved = (await tester.runAsync(SettingsProvider.exported))!;
    final reloaded = Look.fromStorage(saved['app_look']);
    expect(reloaded.fillSelectedTabIcons, isFalse);
    expect(
      reloaded.colourOf(Surface.selectedTabIcons, Brightness.dark),
      const Color(0xFF000000),
    );
    expect(
      reloaded.colourOf(Surface.selectedTabIcons, Brightness.light),
      isNull,
    );

    await tester.tap(find.byTooltip('Back to default'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back to default'));
    await tester.pumpAndSettle();
    expect(sample().selected, isTrue);
    expect(sample().color, const Color(0xFF35A7F6));
  });

  for (final (surface, sampleCount) in [
    (Surface.buttons, 2),
    (Surface.islands, 1),
    (Surface.islandSelection, 1),
    (Surface.dayViewSelection, 2),
    (Surface.chatIslands, 3),
  ]) {
    testWidgets('Appearance previews, saves and resets ${surface.name}', (
      tester,
    ) async {
      addTearDown(() => Look.current = Look.defaults);
      await pumpScreen(tester, const SettingsScreen(), size: narrow);
      final settings = tester
          .element(find.byType(SettingsScreen))
          .read<SettingsProvider>();
      for (final name in ['Appearance', 'Surfaces']) {
        await tester.tap(find.text(name));
        await tester.pumpAndSettle();
      }
      final buttons = surface == Surface.buttons;
      final selection = surface == Surface.islandSelection;
      final dayView = surface == Surface.dayViewSelection;
      final islands = !buttons && !dayView;
      final s = S.forCode('en');
      final row = find.text(
        islands ? 'Islands' : (dayView ? Surface.pills : surface).label(s),
      );
      await tester.scrollUntilVisible(
        row,
        160,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      if (islands) {
        expect(
          tester
              .widgetList<SettingsRow>(find.byType(SettingsRow))
              .map((r) => r.title),
          ['Common islands', 'In-chat islands'],
        );
        await tester.tap(
          find.text((selection ? Surface.islands : surface).label(s)),
        );
        await tester.pumpAndSettle();
      }
      if (dayView) {
        expect(find.byIcon(Icons.view_agenda_outlined), findsWidgets);
        expect(find.byTooltip('Hours'), findsOneWidget);
      }
      if (selection || dayView) {
        await tester.tap(find.text(surface.label(s)));
        await tester.pumpAndSettle();
      }
      final samples = find.byWidgetPredicate(
        (w) => w is SurfaceBox && w.surface == surface,
      );
      if (buttons) {
        expect(find.byType(FilledButton), findsOneWidget);
        expect(find.byType(OutlinedButton), findsOneWidget);
        expect(samples, findsNothing);
      } else {
        expect(samples, findsNWidgets(sampleCount));
      }

      await tester.tap(find.text('Colour'));
      await tester.pumpAndSettle();
      final shade = find.byKey(shadeSquareKey);
      await tester.tapAt(tester.getBottomLeft(shade) + const Offset(5, -5));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save').hitTestable());
      await tester.pumpAndSettle();
      expect(samples, findsNWidgets(sampleCount));
      final savedColour = settings.look.colourOf(surface, Brightness.dark)!;
      expect(savedColour.withValues(alpha: 1), const Color(0xFF000000));
      for (final element in tester.elementList(samples)) {
        expect(SurfaceBox.drawnOf(element, surface).colour, savedColour);
      }
      if (buttons) {
        final theme = Theme.of(tester.element(find.text('Save')));
        expect(
          theme.filledButtonTheme.style!.foregroundColor!.resolve({}),
          Colors.white,
        );
      }

      final opacity = find.byType(Slider);
      final centre = tester.getCenter(opacity);
      final gesture = await tester.startGesture(
        Offset(tester.getTopRight(opacity).dx - 20, centre.dy),
      );
      await gesture.moveTo(centre);
      await tester.pump();
      expect(settings.look.colourOf(surface, Brightness.dark), savedColour);
      final sample = tester.element(samples.first);
      expect(SurfaceBox.drawnOf(sample, surface).colour.a, closeTo(0.5, 0.05));
      await gesture.up();
      await tester.pumpAndSettle();
      final saved = (await tester.runAsync(SettingsProvider.exported))!;
      final reloaded = Look.fromStorage(saved['app_look']);
      final colour = reloaded.colourOf(surface, Brightness.dark)!;
      expect(ListStyle.idOf(colour), '#000000');
      expect(colour.a, closeTo(0.5, 0.05));
      expect(reloaded.colourOf(surface, Brightness.light), isNull);
      for (final other in [
        Surface.pills,
        Surface.dayViewSelection,
        Surface.chips,
        Surface.islands,
        Surface.islandSelection,
        Surface.chatIslands,
      ]) {
        if (other != surface) {
          expect(reloaded.colourOf(other, Brightness.dark), isNull);
        }
      }
      await tester.tap(find.text('Back to default'));
      await tester.pumpAndSettle();
      expect(settings.look.colourOf(surface, Brightness.dark), isNull);
    });
  }

  testWidgets('outline opacity can be set to zero from Appearance', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    final settings = Provider.of<SettingsProvider>(
      tester.element(find.byType(SettingsScreen)),
      listen: false,
    );
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Surfaces'));
    await tester.pumpAndSettle();
    final outlines = find.text('Outlines');
    await tester.scrollUntilVisible(
      outlines,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(outlines);
    await tester.pumpAndSettle();
    await tester.tap(outlines);
    await tester.pumpAndSettle();

    final slider = find.byType(Slider);
    expect(slider, findsOneWidget);
    await tester.drag(slider, const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(settings.look.colourOf(Surface.outlines, Brightness.dark)?.a, 0);
  });

  testWidgets('each surface is shown on its own page, in its own place', (
    tester,
  ) async {
    await pumpScreen(tester, const SettingsScreen(), size: narrow);
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Surfaces'));
    await tester.pumpAndSettle();
    // Apart by where they are.
    for (final label in [
      'EVERYWHERE',
      'POP-UPS',
      'CONTROLS',
      'CONTENT',
      'CHAT',
      'COLOURS ONLY',
    ]) {
      await tester.scrollUntilVisible(
        find.text(label),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Common islands'), findsNothing);
      expect(find.text('In-chat islands'), findsNothing);
      expect(find.text('Chat list islands'), findsNothing);
    }
    final s = S.forCode('en');
    // What each page draws besides its own, on a small phone so an
    // overflow in any of them fails.
    final shows = {
      Surface.bar: s.lookSampleTask,
      Surface.sidebar: s.agents,
      Surface.popups: s.save,
      Surface.dim: s.cancel,
      Surface.menus: s.moveToDay,
      Surface.field: s.addTask,
      Surface.islands: s.allGroups,
      Surface.chips: 'plants.jpg',
      Surface.buttons: s.save,
      Surface.pills: s.today,
      Surface.actionBars: s.lookSampleDone,
      Surface.messageBar: s.chatMessage,
      Surface.sendButton: s.chatMessage,
      Surface.replyIcon: s.lookSampleTask,
      Surface.usageLimit: s.chatLimitTitle,
      Surface.panel: s.agents,
      Surface.calendar: '18',
      Surface.bubble: 'lib/main.dart',
      Surface.chatCards: 'lib/main.dart',
      Surface.faint: s.searchHint,
      Surface.signals: s.overdue,
    };
    await tester.fling(
      find.byType(Scrollable).first,
      const Offset(0, 3000),
      3000,
    );
    await tester.pumpAndSettle();
    // In the order they are listed, so each is found scrolling down.
    for (final surface in Surface.values.where(
      (s) =>
          s != Surface.islandSelection &&
          s != Surface.dayViewSelection &&
          s != Surface.replyCircle &&
          s != Surface.chatIslands,
    )) {
      final islands = surface == Surface.islands;
      final row = find.text(islands ? 'Islands' : surface.label(s));
      await tester.scrollUntilVisible(
        row,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(row);
      await tester.pumpAndSettle();
      if (islands) {
        await tester.tap(find.text('Common islands'));
        await tester.pumpAndSettle();
      }
      if (shows[surface] case final words?) {
        expect(find.text(words), findsWidgets, reason: surface.name);
      }
      if (surface == Surface.panel) {
        expect(find.byType(Divider), findsNothing);
      }
      if (surface.group == SurfaceGroup.chat ||
          surface == Surface.buttons ||
          surface == Surface.pills) {
        expect(find.text('Colour').hitTestable(), findsOneWidget);
      }
      tester.state<NavigatorState>(find.byType(Navigator).last).pop();
      await tester.pumpAndSettle();
      if (islands) {
        tester.state<NavigatorState>(find.byType(Navigator).last).pop();
        await tester.pumpAndSettle();
      }
    }
  });

  testWidgets('a screen switched off in settings leaves the tab bar', (
    tester,
  ) async {
    await pumpScreen(tester, const HomeScreen());
    final settings = Provider.of<SettingsProvider>(
      tester.element(find.byType(HomeScreen)),
      listen: false,
    );
    expect(find.text('Board'), findsOneWidget);

    await tester.runAsync(
      () => settings.update(hiddenScreens: {AppScreen.board}),
    );
    await tester.pump();
    expect(find.text('Board'), findsNothing);
    expect(find.text('Done'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget, reason: 'always there');
    await drainDatabase(tester);
  });

  test('the app opens on a screen that is in the menu', () async {
    final settings = SettingsProvider();
    await settings.update(startScreen: AppScreen.done);
    expect(await SettingsProvider.storedStartScreen(), AppScreen.done);

    // Taken out of the menu, the start falls to the first screen left in it
    // — and comes back when the screen is put back, since the choice is
    // kept.
    await settings.update(hiddenScreens: {AppScreen.schedule, AppScreen.done});
    expect(settings.startScreen, AppScreen.calendar);
    expect(await SettingsProvider.storedStartScreen(), AppScreen.calendar);
    await settings.update(hiddenScreens: {});
    expect(settings.startScreen, AppScreen.done);

    // A menu of Settings alone is refused.
    await settings.update(hiddenScreens: {...AppScreen.values});
    expect(settings.shownScreens, isNotEmpty);
  });

  testWidgets('the editor pre-fills an existing task', (tester) async {
    await pumpEditor(tester, existing: true);

    expect(find.text('Edit task'), findsOneWidget);
    expect(find.text('Ship'), findsOneWidget);
    expect(find.text('tag it first'), findsOneWidget);
    // Further down the form than a phone shows at once.
    await tester.scrollUntilVisible(
      find.text('High'),
      100,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('High'), findsOneWidget);

    // Untouched, the form leaves the way back in place and has nothing to
    // save. (The arrow itself only appears when there is a route under this
    // one, which the test harness does not give it — so the flag is what is
    // checked.)
    bool leadingAllowed() =>
        tester.widget<AppBar>(find.byType(AppBar)).automaticallyImplyLeading;
    expect(leadingAllowed(), isTrue);
    expect(find.text('Save'), findsNothing);

    // Changing anything takes the way back away and puts two words at the
    // foot instead, so there is no exit that quietly drops the edit. (Back
    // up to the title first: the list builds only what is near the screen.)
    await tester.drag(find.byType(ListView), const Offset(0, 1200));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'Shipped');
    await tester.pumpAndSettle();
    expect(leadingAllowed(), isFalse);
    await tester.drag(find.byType(ListView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.text('Save'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
  });

  testWidgets('the month name is centred and never clipped', (tester) async {
    await pumpScreen(tester, const CalendarScreen(), size: narrow);

    // A year's worth, so both the bare month and the form carrying a year
    // are covered whatever today's date is.
    for (var i = 0; i < 12; i++) {
      final finder = find.byKey(monthTitleKey);
      final text = tester.widget<Text>(finder);
      final painter = TextPainter(
        text: TextSpan(text: text.data, style: text.style),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      expect(
        tester.getSize(finder).width,
        greaterThanOrEqualTo(painter.width - 0.5),
        reason: '"${text.data}" is clipped',
      );
      final screen = tester.getSize(find.byType(MaterialApp)).width;
      expect(
        (tester.getCenter(finder).dx - screen / 2).abs(),
        lessThan(2),
        reason: '"${text.data}" should sit in the middle of the header',
      );
      // The chevrons are gone; the month is changed by swiping the grid.
      await tester.drag(find.byType(MonthGrid).first, const Offset(-400, 0));
      await tester.pumpAndSettle();
    }
    await drainDatabase(tester);
  });

  testWidgets('the day below slides past the days between, or alone', (
    tester,
  ) async {
    await pumpScreen(tester, const CalendarScreen());

    final panels = find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_DayPanel',
    );
    List<DateTime> shown() => [
      for (final w in tester.widgetList(panels)) (w as dynamic).date,
    ];

    /// Every day drawn on the way, until it all comes to rest.
    Future<Set<DateTime>> passed() async {
      final seen = <DateTime>{};
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        seen.addAll(shown());
      }
      await tester.pumpAndSettle();
      return seen;
    }

    final today = dayOf(DateTime.now());
    expect(shown(), [today]);

    // A turned month: its first is within a grid's span, so every day
    // between slides past, not just the two ends.
    await tester.drag(find.byType(MonthGrid).first, const Offset(-400, 0));
    final next = DateTime(today.year, today.month + 1);
    final between = (await passed()).where(
      (d) => d.isAfter(today) && d.isBefore(next),
    );
    // (On a month's last day there is nothing between.)
    if (next.difference(today).inHours > 36) {
      expect(between, isNotEmpty, reason: 'it came in as the next page');
    }
    expect(shown(), [next]);

    // Today from months away comes in alone, as the next page over.
    for (var i = 0; i < 3; i++) {
      await tester.drag(find.byType(MonthGrid).first, const Offset(-400, 0));
      await tester.pumpAndSettle();
    }
    final far = shown().single;
    await tester.tap(find.byType(TodayButton));
    final seen = await passed();
    expect(seen.difference({far, today}), isEmpty);
    expect(seen, containsAll([far, today]));
    expect(shown(), [today]);

    // And back from there: the page it came from is the day after today.
    await tester.drag(find.byType(PageView).last, const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(shown(), [today.add(const Duration(days: 1))]);
    await drainDatabase(tester);
  });

  testWidgets('the month name carries the year only when it is not this one', (
    tester,
  ) async {
    final thisYear = DateTime(DateTime.now().year, 6);
    final nextYear = DateTime(DateTime.now().year + 1, 6);
    expect(Dates.monthTitle(thisYear), 'Jun');
    expect(Dates.monthTitle(nextYear), 'Jun ${nextYear.year}');
  });

  testWidgets('the due date comes from the app calendar sheet', (tester) async {
    await pumpEditor(tester);

    await tester.tap(find.text('Due date'));
    await tester.pumpAndSettle();
    // The app's own calendar, not the Material dialog.
    expect(find.byType(MonthGrid), findsWidgets);
    expect(find.text('Next week'), findsOneWidget);

    await tester.tap(find.text('Tomorrow'));
    await tester.pumpAndSettle();

    final tomorrow = dayOf(DateTime.now()).add(const Duration(days: 1));
    expect(find.text(Dates.longDay(tomorrow)), findsOneWidget);
  });

  testWidgets('the time comes from the wheel sheet', (tester) async {
    await pumpEditor(tester);
    expect(find.text('All day'), findsOneWidget);

    await tester.tap(find.text('Time'));
    await tester.pumpAndSettle();
    // Two plain words at the foot, and an AM/PM wheel beside the numbers.
    // (The form's own pair is pinned under the sheet, hence the scoping.)
    final sheet = find.byType(BottomSheet);
    expect(
      find.descendant(of: sheet, matching: find.text('Save')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('Cancel')),
      findsOneWidget,
    );
    expect(find.text('PM'), findsWidgets);

    await tester.tap(find.text('6:00 PM').last);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: sheet, matching: find.text('Save')));
    await tester.pumpAndSettle();

    // Written on the same clock it was picked on. The form used to write
    // what the 12-hour picker had set as 18:00.
    expect(find.text('All day'), findsNothing);
    expect(find.text('6:00 PM'), findsOneWidget);
  });

  testWidgets('on a 24-hour clock the wheel and the form both say 18:00', (
    tester,
  ) async {
    tester.platformDispatcher.alwaysUse24HourFormatTestValue = true;
    addTearDown(tester.platformDispatcher.clearAlwaysUse24HourTestValue);
    await pumpEditor(tester);

    await tester.tap(find.text('Time'));
    await tester.pumpAndSettle();
    // Hours run round the whole day, with no AM/PM wheel beside them.
    expect(find.text('PM'), findsNothing);
    expect(find.text('AM'), findsNothing);

    await tester.tap(find.text('18:00').last);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('Save'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('18:00'), findsOneWidget);
  });

  testWidgets('a wheel is tinted while it is touched, not while it spins', (
    tester,
  ) async {
    await pumpEditor(tester);
    await tester.tap(find.text('Time'));
    await tester.pumpAndSettle();

    final accent = AppAccent.presets.first.color;
    // The hour wheel alone: each wheel marks its own landed value, so turning
    // one is not supposed to take the accent off the other two.
    bool tinted() => tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(ListWheelScrollView).first,
            matching: find.byType(Text),
          ),
        )
        .any((t) => t.style?.color == accent);

    expect(tinted(), isFalse, reason: 'at rest the numbers are plain');

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('9').first),
    );
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump();
    expect(tinted(), isTrue, reason: 'the wheel under the finger is tinted');

    // The colour goes with the touch, not with the movement: one frame after
    // letting go it is plain again, while the wheel is still coming to rest.
    await gesture.up();
    await tester.pump();
    expect(tinted(), isFalse, reason: 'plain the moment the finger lifts');

    await tester.pumpAndSettle();
    expect(tinted(), isFalse, reason: 'and still plain once it settles');
  });

  testWidgets('the calendar opens up to spell out each day', (tester) async {
    await pumpScreen(tester, const CalendarScreen());

    // Compact: the day's tasks are listed below the grid, and the grid marks
    // them with bars rather than words.
    expect(find.text('Ship'), findsOneWidget);

    await tester.drag(find.byKey(calendarHandleKey), const Offset(0, 320));
    await tester.pumpAndSettle();

    // Opened: the title is now written inside its day as well.
    expect(find.text('Ship'), findsNWidgets(2));

    await tester.tap(find.byKey(calendarHandleKey));
    await tester.pumpAndSettle();
    expect(find.text('Ship'), findsOneWidget);
    await drainDatabase(tester);
  });

  testWidgets('the calendar is one surface from the status bar down', (
    tester,
  ) async {
    // Each part on a box of its own, a colour or effects set for the
    // calendar left the status bar on the ground and ended at every box's
    // edge: the strip under the tab bar read as a band of another colour.
    tester.view.padding = const FakeViewPadding(top: 72);
    addTearDown(tester.view.resetPadding);
    await pumpScreen(tester, const CalendarScreen());
    final screen = tester.getRect(find.byType(CalendarScreen));
    Iterable<Rect> calendars() => find
        .byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.calendar,
        )
        .evaluate()
        .map((e) => tester.getRect(find.byWidget(e.widget)));
    expect(calendars(), [screen]);

    // The week pager shares the same backdrop as the rest of the screen.
    final handle = find.byKey(calendarHandleKey);
    await tester.drag(handle, const Offset(0, -320));
    await tester.pumpAndSettle();
    expect(calendars(), [screen]);
    expect(find.byType(MonthGrid).hitTestable(), findsOneWidget);
    await tester.drag(handle, const Offset(0, 320));
    await tester.pumpAndSettle();

    // The opened month runs on to the foot of the same backdrop.
    await tester.drag(handle, const Offset(0, 320));
    await tester.pumpAndSettle();
    expect(calendars(), [screen]);
    await drainDatabase(tester);
  });

  testWidgets('the day panel shows the ground, never the month through it', (
    tester,
  ) async {
    // The calendar's surface runs behind the whole screen. Under a
    // see-through panel the month's colour read through it, and the day
    // read as one field with the month, where it had stood on the ground.
    addTearDown(() => Look.current = Look.defaults);
    final panel = find.byWidgetPredicate(
      (w) => w is SurfaceBox && w.surface == Surface.panel,
    );

    /// The screen's pixels at [points], drawn with the calendar in
    /// [calendar] over a see-through ground, under a see-through panel.
    Future<List<int>> pixels(Color calendar, List<Offset> Function() at) async {
      final look = Look.defaults
          .withColour(Surface.ground, Brightness.dark, const Color(0x80204060))
          .withColour(Surface.calendar, Brightness.dark, calendar)
          .withColour(Surface.panel, Brightness.dark, const Color(0x40808080));
      Look.current = look;
      await tester.pumpWidget(const SizedBox());
      await pumpScreen(
        tester,
        const CalendarScreen(),
        theme: AppTheme.dark(AppAccent.presets.first, look: look),
      );
      final points = at();
      final bytes = await tester.runAsync(() async {
        final image = await captureImage(
          tester.element(find.byType(Scaffold).first),
        );
        final data = await image.toByteData();
        final width = image.width;
        image.dispose();
        return [
          for (final point in points)
            data!.getUint32(
              // Taken a pixel to a point.
              (point.dy.round() * width + point.dx.round()) * 4,
            ),
        ];
      });
      return bytes!;
    }

    // Sample the panel's top inset, the gutter beside it and the month.
    List<Offset> at() {
      final day = tester.getRect(panel);
      return [
        Offset(day.center.dx, day.top + 2),
        Offset(2, day.top + 2),
        const Offset(2, 2),
      ];
    }

    final red = await pixels(const Color(0xFFFF0000), at);
    final green = await pixels(const Color(0xFF00FF00), at);
    expect(red[0], green[0], reason: 'the panel shows no calendar');
    expect(red[1], green[1], reason: 'the gutter shows no calendar');
    expect(red[0], isNot(red[1]), reason: 'the panel stands out on Screens');
    expect(red[2], isNot(green[2]), reason: 'the head is the calendar');
    await drainDatabase(tester);
  });

  testWidgets('a look changed live keeps the day picked below the month', (
    tester,
  ) async {
    // The panel's ground was put in or taken out as the panel turned
    // see-through or glass, and the day pager under it was built anew on
    // its first page.
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const CalendarScreen());
    final today = dayOf(DateTime.now());
    final tomorrow = today.add(const Duration(days: 1));
    await tester.drag(
      find.text(Dates.weekdayShort(today)),
      const Offset(-400, 0),
    );
    await tester.pumpAndSettle();
    final pager = find.ancestor(
      of: find.text(Dates.weekdayShort(tomorrow)),
      matching: find.byType(PageView),
    );
    final state = tester.state(pager);
    final settings = Provider.of<SettingsProvider>(
      tester.element(find.byType(CalendarScreen)),
      listen: false,
    );

    for (final look in [
      Look.defaults.withColour(
        Surface.panel,
        Brightness.dark,
        const Color(0x40336699),
      ),
      Look.defaults.withEffects(Surface.panel, [Effect(EffectKind.blur)]),
      Look.defaults,
    ]) {
      await tester.runAsync(() => settings.update(look: look));
      await tester.pumpAndSettle();
      expect(find.text(Dates.weekdayShort(tomorrow)), findsOneWidget);
      expect(tester.state(pager), same(state));
    }
    await drainDatabase(tester);
  });

  testWidgets('the day is laid out once while the grid goes to the week', (
    tester,
  ) async {
    // Laid out at the height it showed, the day's list was laid out again
    // on every frame of the drag.
    await pumpScreen(tester, const CalendarScreen());
    final settings = tester
        .element(find.byType(CalendarScreen))
        .read<SettingsProvider>();
    await tester.runAsync(() => settings.update(showHolidays: false));
    await tester.pump();
    final list = find.ancestor(
      of: find.text('Ship'),
      matching: find.byType(ReorderableTaskList),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(calendarHandleKey)),
    );
    // Past the slop, then on down.
    await gesture.moveBy(const Offset(0, -20));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -10));
    await tester.pump();
    final first = tester.getSize(list);
    await gesture.moveBy(const Offset(0, -20));
    await tester.pump();
    expect(tester.getSize(list), first);
    await gesture.moveBy(const Offset(0, -200));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getSize(list), first, reason: 'the week\'s height');

    // An empty day's words stay centred in what shows of it.
    // The fixture only schedules tasks for today and yesterday.
    final today = dayOf(DateTime.now());
    final edge = today.weekday <= DateTime.thursday
        ? DateTime.sunday
        : DateTime.monday;
    final emptyDay = DateTime(
      today.year,
      today.month,
      today.day + edge - today.weekday,
    );
    final tile = find
        .descendant(
          of: find.byType(MonthGrid).hitTestable(),
          matching: find.text('${emptyDay.day}'),
        )
        .hitTestable();
    await tester.tap(tile.first);
    await tester.pumpAndSettle();
    final empty = find.byType(EmptyState);
    final foot = tester.getRect(empty).bottom;
    final back = await tester.startGesture(
      tester.getCenter(find.byKey(calendarHandleKey)),
    );
    await back.moveBy(const Offset(0, 30));
    await tester.pump();
    await back.moveBy(const Offset(0, 30));
    await tester.pump();
    expect(tester.getRect(empty).bottom, moreOrLessEquals(foot));
    await back.up();
    await tester.pumpAndSettle();
    await drainDatabase(tester);
  });

  testWidgets('a swipe on the week turns a week, not a month', (tester) async {
    await pumpScreen(tester, const CalendarScreen());
    final today = dayOf(DateTime.now());
    MonthGrid shown() =>
        tester.widget<MonthGrid>(find.byType(MonthGrid).hitTestable().first);

    // Down to the week.
    await tester.drag(find.byKey(calendarHandleKey), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(shown().selected, today);

    // A swipe towards the start goes on a week, keeping to the weekday.
    await tester.fling(
      find.byType(MonthGrid).hitTestable().first,
      const Offset(-300, 0),
      1000,
    );
    await tester.pumpAndSettle();
    final next = DateTime(today.year, today.month, today.day + 7);
    expect(shown().selected, next);
    expect(shown().month, DateTime(next.year, next.month));

    // And back again.
    await tester.fling(
      find.byType(MonthGrid).hitTestable().first,
      const Offset(300, 0),
      1000,
    );
    await tester.pumpAndSettle();
    expect(shown().selected, today);

    // Opened from the week, the month is the one the week was in.
    await tester.fling(
      find.byType(MonthGrid).hitTestable().first,
      const Offset(-300, 0),
      1000,
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byKey(calendarHandleKey), const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(shown().selected, next);
    expect(shown().month, DateTime(next.year, next.month));
    await drainDatabase(tester);
  });

  testWidgets('the day below stays the picked one as the month opens', (
    tester,
  ) async {
    // Opening past the compact month put a spacer in ahead of the day, which
    // took its place in the column: the day pager was built anew on its
    // first page, and the list showed today's day under the one picked.
    await pumpScreen(tester, const CalendarScreen());
    final days = find.byType(PageView).last;
    PageController controller() => tester.widget<PageView>(days).controller!;
    final first = controller().page!;
    // On a day: the next one along, swiped to.
    await tester.fling(days, const Offset(-300, 0), 1000);
    await tester.pumpAndSettle();
    final picked = controller().page!;
    expect(picked, first + 1);
    final pager = tester.state(days);
    for (final dy in [200.0, -200.0, -200.0, 200.0]) {
      await tester.drag(find.byKey(calendarHandleKey), Offset(0, dy));
      await tester.pumpAndSettle();
      expect(
        tester.state(days),
        same(pager),
        reason: 'the day pager is kept, not built anew',
      );
      expect(controller().page, picked);
    }
    await drainDatabase(tester);
  });

  testWidgets('the day bar switches the day to hours and back', (tester) async {
    await pumpScreen(tester, const CalendarScreen());
    expect(find.byType(DayHours), findsNothing);
    final hours = find.byTooltip('Hours').hitTestable().first;
    final list = find.byTooltip('List').hitTestable().first;
    final track = find.ancestor(of: hours, matching: find.byType(Stack)).first;
    final indicator = find.descendant(
      of: track,
      matching: find.byWidgetPredicate(
        (w) => w is SurfaceBox && w.surface == Surface.dayViewSelection,
      ),
    );
    double pillX() => tester.getCenter(indicator).dx;
    final context = tester.element(indicator);
    final colour = SurfaceBox.drawnOf(context, Surface.dayViewSelection).colour;
    expect(colour, AppTheme.of(context).text.withValues(alpha: 0.16));
    final start = tester.getCenter(list).dx;
    final end = tester.getCenter(hours).dx;
    expect(pillX(), start);
    await tester.tap(hours);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(pillX(), inExclusiveRange(start, end));
    await tester.pumpAndSettle();
    expect(pillX(), end);
    expect(find.byType(DayHours), findsWidgets);
    // Ship is timed, so it is a block on the hours rather than a card.
    expect(find.text('Ship'), findsOneWidget);
    await tester.tap(find.byTooltip('List').first);
    await tester.pumpAndSettle();
    expect(find.byType(DayHours), findsNothing);
    await drainDatabase(tester);
  });

  testWidgets('a light List/Hours highlight keeps the selected icon visible', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    Look.current = Look.defaults
        .withColour(Surface.pills, Brightness.dark, const Color(0xFF2E4355))
        .withColour(Surface.dayViewSelection, Brightness.dark, Colors.white);
    await pumpScreen(tester, const CalendarScreen(), reduceMotion: true);
    final list = find.byTooltip('List').hitTestable().first;
    final hours = find.byTooltip('Hours').hitTestable().first;
    Color? icon(Finder tab) => tester
        .widget<Icon>(find.descendant(of: tab, matching: find.byType(Icon)))
        .color;
    expect(icon(list), Colors.black);
    final idle = icon(hours);
    await tester.tap(hours);
    await tester.pump();
    expect(icon(hours), Colors.black);
    expect(icon(list), idle);
    await drainDatabase(tester);
  });

  testWidgets('the fade over the day goes as the month opens out', (
    tester,
  ) async {
    await pumpScreen(tester, const CalendarScreen());

    double fade() =>
        tester.widget<GroundFade>(find.byType(GroundFade)).strength;

    // Compact: the day's tasks scroll under the field, so the fade is there
    // to carry the last card into it.
    expect(fade(), 1);

    await tester.drag(find.byKey(calendarHandleKey), const Offset(0, 320));
    await tester.pumpAndSettle();

    // Opened: what sits above the field is the grid, which ends above it and
    // has nothing to soften — faded, it only dimmed the last week.
    expect(fade(), 0);
    await drainDatabase(tester);
  });

  testWidgets('the keyboard lifts the fade onto the composited month', (
    tester,
  ) async {
    const screens = Color(0x8017212B);
    final look = Look.defaults.withColour(
      Surface.ground,
      Brightness.dark,
      screens,
    );
    Look.current = look;
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(
      tester,
      const CalendarScreen(),
      theme: AppTheme.dark(AppAccent.presets.first, look: look),
    );

    await tester.drag(find.byKey(calendarHandleKey), const Offset(0, 320));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 720);
    await tester.pumpAndSettle();

    final fade = find.byType(GroundFade);
    expect(
      tester
          .getRect(fade)
          .overlaps(tester.getRect(find.byType(MonthGrid).first)),
      isTrue,
    );
    final lifted = tester.widget<GroundFade>(fade);
    expect(lifted.strength, 1);
    expect(lifted.ground, Color.alphaBlend(screens, AppColors.darkBg));

    final strip = find
        .ancestor(
          of: find.byType(QuickAddBar),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is SurfaceBox && widget.surface == Surface.ground,
          ),
        )
        .last;
    final box = tester.widget<SurfaceBox>(strip);
    final drawn = SurfaceBox.drawnOf(
      tester.element(strip),
      box.surface,
      colour: box.colour,
    );
    expect(drawn.colour, screens);
    await drainDatabase(tester);
  });

  testWidgets('the calendar squeezes down to a single week', (tester) async {
    await pumpScreen(tester, const CalendarScreen());
    final month = tester.getSize(find.byType(MonthGrid).first).height;

    // Pushing the grip up collapses the month to the selected day's week.
    await tester.drag(find.byKey(calendarHandleKey), const Offset(0, -300));
    await tester.pumpAndSettle();
    final week = tester.getSize(find.byType(MonthGrid).first).height;
    expect(
      week,
      lessThan(month / 3),
      reason: 'a week should be a fraction of the month',
    );
    // The day's tasks keep their place, with more room than before.
    expect(find.text('Ship'), findsOneWidget);

    // And a tap brings the month back.
    await tester.tap(find.byKey(calendarHandleKey));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(MonthGrid).first).height,
      closeTo(month, 1),
    );
    await drainDatabase(tester);
  });

  testWidgets('tapping the grip walks through the three states', (
    tester,
  ) async {
    await pumpScreen(tester, const CalendarScreen());
    double height() => tester.getSize(find.byType(MonthGrid).first).height;
    final month = height();

    // Open, back to the month, on down to the week: a tap is a step, not a
    // toggle between two states.
    await tester.tap(find.byKey(calendarHandleKey));
    await tester.pumpAndSettle();
    expect(height(), greaterThan(month));

    await tester.tap(find.byKey(calendarHandleKey));
    await tester.pumpAndSettle();
    expect(height(), closeTo(month, 1));

    await tester.tap(find.byKey(calendarHandleKey));
    await tester.pumpAndSettle();
    expect(height(), lessThan(month / 3));
    await drainDatabase(tester);
  });

  testWidgets('a short drag is enough to change state', (tester) async {
    await pumpScreen(tester, const CalendarScreen());
    final month = tester.getSize(find.byType(MonthGrid).first).height;

    // Well short of the distance between the two states, but clearly meant.
    await tester.drag(find.byKey(calendarHandleKey), const Offset(0, 90));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(MonthGrid).first).height,
      greaterThan(month * 1.3),
    );
    await drainDatabase(tester);
  });

  testWidgets('one drag goes one state along and no further', (tester) async {
    await pumpScreen(tester, const CalendarScreen());
    double height() => tester.getSize(find.byType(MonthGrid).first).height;
    final month = height();
    await tester.drag(find.byKey(calendarHandleKey), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(height(), lessThan(month / 3));

    // From the week, a pull long enough to open the month out stops at it.
    await tester.drag(find.byKey(calendarHandleKey), const Offset(0, 900));
    await tester.pumpAndSettle();
    expect(height(), closeTo(month, 1));
    await drainDatabase(tester);
  });

  testWidgets('the day\'s list scrolls only once the grid is a week', (
    tester,
  ) async {
    final provider = await pumpScreen(tester, const CalendarScreen());
    final today = dayOf(DateTime.now());
    await tester.runAsync(() async {
      final listId = provider.lists.first.id!;
      for (var i = 0; i < 16; i++) {
        await provider.add(
          Task(
            listId: listId,
            title: 'Chore $i',
            dueAt: today.millisecondsSinceEpoch,
            createdAt: DateTime.now().millisecondsSinceEpoch + i,
          ),
        );
      }
      await provider.loadTasks();
      await provider.loadMonth(today);
    });
    await tester.pumpAndSettle();

    double height() => tester.getSize(find.byType(MonthGrid).first).height;
    double scrolled() => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(ReorderableTaskList),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position
        .pixels;
    final month = height();
    // Whichever card is on screen at the top of the day's list.
    Finder card() => find.byType(TaskCard).hitTestable().first;

    // In the month the list is held: a push up on it squeezes the grid to
    // its week rather than scrolling the tasks.
    await tester.drag(card(), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(height(), lessThan(month / 3));
    expect(scrolled(), 0);

    // In the week it scrolls, and the grid stays where it is.
    await tester.drag(card(), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(scrolled(), greaterThan(100));
    final week = height();

    // A pull down runs the list back to its top, and a drag that scrolled
    // it there stays a scroll however far it goes on, or however hard it
    // is flicked as it arrives.
    await tester.drag(card(), const Offset(0, 60));
    await tester.pumpAndSettle();
    expect(scrolled(), greaterThan(0));
    expect(height(), closeTo(week, 1));
    await tester.drag(card(), const Offset(0, 500));
    await tester.pumpAndSettle();
    expect(scrolled(), 0);
    expect(height(), closeTo(week, 1));
    await tester.drag(card(), const Offset(0, -200));
    await tester.pumpAndSettle();
    await tester.fling(card(), const Offset(0, 400), 2000);
    await tester.pumpAndSettle();
    expect(scrolled(), 0);
    expect(height(), closeTo(week, 1));

    // A fresh drag from the top opens it.
    await tester.drag(card(), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(height(), closeTo(month, 1));

    // Opened another way from a scrolled list, the list goes back to its
    // top, since it cannot be scrolled there.
    await tester.drag(find.byKey(calendarHandleKey), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(height(), lessThan(month / 3));
    await tester.drag(card(), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(scrolled(), greaterThan(100));
    await tester.tap(find.byKey(calendarHandleKey));
    await tester.pumpAndSettle();
    expect(height(), closeTo(month, 1));
    expect(scrolled(), 0);
    await drainDatabase(tester);
  });

  testWidgets('an empty day can be pulled on anywhere to move the month', (
    tester,
  ) async {
    await pumpScreen(tester, const CalendarScreen());
    var day = dayOf(DateTime.now());
    // The seeded data leaves the days after today free, but a holiday may
    // fall on one (Thanksgiving was tomorrow once): turn on to an empty one.
    for (var i = 0; i < 7; i++) {
      await tester.drag(
        find.text(Dates.weekdayShort(day)),
        const Offset(-400, 0),
      );
      await tester.pumpAndSettle();
      day = DateTime(day.year, day.month, day.day + 1);
      if (find.text('Nothing on this day').evaluate().isNotEmpty) break;
    }
    expect(find.text('Nothing on this day'), findsOneWidget);

    final month = tester.getSize(find.byType(MonthGrid).first).height;
    // Up, from the panel's edge rather than the placeholder's words — most
    // of an empty panel is space around them, and it used to take no drag.
    final words = tester.getCenter(find.text('Nothing on this day'));
    await tester.dragFrom(Offset(24, words.dy), const Offset(0, -90));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(MonthGrid).first).height,
      lessThan(month * 0.5),
      reason: 'squeezed to the week',
    );

    // And back down, from on the words themselves.
    await tester.drag(find.text('Nothing on this day'), const Offset(0, 90));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(MonthGrid).first).height,
      closeTo(month, 1),
    );
    await drainDatabase(tester);
  });

  testWidgets('the days below the grid are a row that can be swiped', (
    tester,
  ) async {
    await pumpScreen(tester, const CalendarScreen());
    final today = dayOf(DateTime.now());
    final tomorrow = today.add(const Duration(days: 1));
    expect(find.text(Dates.weekdayShort(today)), findsOneWidget);

    // Swiping the day sideways brings the next one in from the edge.
    await tester.drag(
      find.text(Dates.weekdayShort(today)),
      const Offset(-400, 0),
    );
    await tester.pumpAndSettle();

    expect(find.text(Dates.weekdayShort(tomorrow)), findsOneWidget);
    expect(find.text(Dates.weekdayShort(today)), findsNothing);
    // And the rest of the screen follows the day that is now in view.
    expect(
      find.text('Add task on ${Dates.shortDay(tomorrow)}'),
      findsOneWidget,
    );
    await drainDatabase(tester);
  });

  testWidgets('picking a day in the grid slides the day across', (
    tester,
  ) async {
    await pumpScreen(tester, const CalendarScreen());
    final today = dayOf(DateTime.now());
    // Pick a different date in the displayed month, even near its edges.
    final other = addDays(today, today.day > 15 ? -2 : 2);

    await tester.tap(find.byKey(ValueKey(other)).hitTestable());
    await tester.pumpAndSettle();

    expect(find.text(Dates.weekdayShort(other)), findsOneWidget);
    expect(find.text('Add task on ${Dates.shortDay(other)}'), findsOneWidget);
    await drainDatabase(tester);
  });

  void expectScheduleRow(WidgetTester tester, Finder parent) {
    final row = find.descendant(
      of: parent,
      matching: find.widgetWithText(TaskCard, 'Ship'),
    );
    Finder inside(Finder child) => find.descendant(of: row, matching: child);
    expect(inside(find.byType(CardGlass)), findsNothing);
    final bounds = tester.getRect(row);
    final area = tester.getRect(parent);
    final panel = find.ancestor(of: row, matching: find.byType(SliverSurface));
    final surface = tester.widget<SliverSurface>(panel);
    expect(surface.surface, Surface.panel);
    expect(surface.radius, BorderRadius.circular(TaskCard.radius));
    final background = find.descendant(
      of: parent,
      matching: find.byWidgetPredicate(
        (w) => w is SurfaceBox && w.surface == Surface.panel,
      ),
    );
    final box = tester.getRect(background);
    expect(box.left, area.left + 12);
    expect(box.right, area.right - 12);
    expect(bounds.left, box.left);
    expect(bounds.right, box.right);
    expect(box.bottom, bounds.bottom + 4);
    expect(
      find.ancestor(
        of: row,
        matching: find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.panel,
        ),
      ),
      findsNothing,
    );
    final clock = inside(find.textContaining(RegExp(r'(3|15):00')));
    expect(tester.getCenter(clock).dy, bounds.center.dy);
    expect(tester.getTopRight(clock).dx, bounds.right - 14);
    final tick = tester.getRect(inside(find.byKey(taskCardTickKey)));
    expect(tick.size, const Size.square(44));
    expect(inside(find.byKey(taskCardTintKey)), findsNothing);
    expect(tick.right, lessThan(tester.getTopLeft(clock).dx));
  }

  testWidgets('picking a day in the opened month opens it on top', (
    tester,
  ) async {
    await pumpScreen(tester, const CalendarScreen());
    await tester.tap(find.byKey(calendarHandleKey));
    await tester.pumpAndSettle();
    expect(find.byKey(daySheetKey), findsNothing);
    expect(find.text('Ship'), findsNWidgets(2));

    final today = dayOf(DateTime.now());
    await tester.tap(find.byKey(ValueKey(today)).hitTestable());
    await tester.pumpAndSettle();

    // The day comes forward as a card, with the month still behind it.
    expect(find.byKey(daySheetKey), findsOneWidget);
    expectScheduleRow(tester, find.byKey(daySheetKey));
    expect(find.text(Dates.weekdayLong(today)), findsOneWidget);
    expect(find.text('Add task on ${Dates.shortDay(today)}'), findsWidgets);

    final sheetRow = find.descendant(
      of: find.byKey(daySheetKey),
      matching: find.widgetWithText(TaskCard, 'Ship'),
    );
    await tester.drag(sheetRow, const Offset(-120, 0));
    await tester.pumpAndSettle();
    expect(find.text('Pick day'), findsOneWidget);

    // Dismissed, the month is as it was.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byKey(daySheetKey), findsNothing);
    expect(find.text('Ship'), findsNWidgets(2));
    await drainDatabase(tester);
  });

  testWidgets('the quick-add field schedules on the day in view', (
    tester,
  ) async {
    // A provider that captures instead of writing: a tap inside the widget
    // tree cannot await real database work, but the task it hands over can
    // still be checked.
    late _CapturingProvider provider;
    await tester.runAsync(() async {
      provider = _CapturingProvider();
      await provider.loadLists();
    });
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TaskProvider>.value(value: provider),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: const CalendarScreen(),
        ),
      ),
    );
    await tester.pump();

    final today = dayOf(DateTime.now());
    expect(find.text('Add task on ${Dates.shortDay(today)}'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Buy milk');
    await tester.tap(find.byKey(quickAddButtonKey));
    await tester.pump();

    final added = provider.added;
    expect(added, isNotNull);
    expect(added!.title, 'Buy milk');
    expect(added.dueAt, today.millisecondsSinceEpoch);
    expect(added.hasTime, isFalse);
    expect(added.listId, provider.lists.first.id);
    // The field empties as soon as the task is handed over.
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, isEmpty);
  });

  testWidgets('ticking a task off offers to take it back', (tester) async {
    late _CapturingProvider provider;
    await tester.runAsync(() async {
      // Seeded for real first: the capturing provider's own add writes
      // nothing.
      await seedProvider();
      provider = _CapturingProvider();
      await provider.loadLists();
      await provider.loadTasks();
    });
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TaskProvider>.value(value: provider),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: const TasksScreen(),
        ),
      ),
    );
    await tester.pump();

    final ship = find.ancestor(
      of: find.text('Ship'),
      matching: find.byType(TaskCard),
    );
    final tick = find.descendant(
      of: ship,
      matching: find.byKey(taskCardTickKey),
    );
    // Not settled: the bar counts its four seconds down on screen, and
    // settling would wait them out.
    Future<void> tickShip() async {
      await tester.tap(tick);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    await tickShip();
    expect(provider.toggled?.title, 'Ship');
    expect(find.byType(UndoGlyph), findsOneWidget);
    // The offer takes the quick-add row's place, and the title has to fit
    // in what is left of it beside Undo.
    final onBar = find.descendant(
      of: find.byType(UndoSlot),
      matching: find.text('Ship'),
    );
    expect(
      tester.renderObject<RenderParagraph>(onBar).didExceedMaxLines,
      isFalse,
    );
    final field = find.descendant(
      of: find.byType(UndoSlot),
      matching: find.byType(TextField),
    );
    expect(tester.getRect(onBar).top, lessThan(tester.getRect(field).bottom));
    expect(
      tester.getRect(onBar).bottom,
      greaterThan(tester.getRect(field).top),
    );

    // The offer does not stand for ever. Tapping Undo dismisses it too, so
    // this is checked before the tap rather than after it.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byType(UndoGlyph), findsNothing);

    // A finger resting on the bar holds the offer open past its time, and
    // letting go starts it running again.
    await tickShip();
    final hold = await tester.startGesture(tester.getCenter(onBar));
    await tester.pump(const Duration(seconds: 6));
    expect(find.byType(UndoGlyph), findsOneWidget);
    await hold.up();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(UndoGlyph), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byType(UndoGlyph), findsNothing);

    // It can be brushed off sideways, and that takes nothing back.
    provider.restored = null;
    await tickShip();
    await tester.fling(find.byType(UndoGlyph), const Offset(-200, 0), 1500);
    await tester.pumpAndSettle();
    expect(find.byType(UndoGlyph), findsNothing);
    expect(provider.restored, isNull);

    // The field comes back under it as it is pulled away: hidden while the
    // bar is at rest, whole by the point where letting go throws it.
    double fieldShown() => tester
        .widget<Opacity>(
          find.ancestor(of: field, matching: find.byType(Opacity)).first,
        )
        .opacity;
    await tickShip();
    expect(fieldShown(), lessThan(0.05));
    final pull = await tester.startGesture(tester.getCenter(onBar));
    for (var i = 0; i < 6; i++) {
      await pull.moveBy(const Offset(20, 0));
      await tester.pump();
    }
    expect(fieldShown(), greaterThan(0.99));
    await pull.up();
    await tester.pumpAndSettle();
    expect(find.byType(UndoGlyph), findsNothing);
    expect(fieldShown(), 1);

    // A short pull settles back into place instead.
    await tickShip();
    await tester.drag(find.byType(UndoGlyph), const Offset(30, 0));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(UndoGlyph), findsOneWidget);

    // What is written back is the task as it was before the tap.
    await tester.tap(find.byType(UndoGlyph));
    await tester.pump();
    expect(provider.restored?.title, 'Ship');
    expect(provider.restored?.done, isFalse);
    await tester.pumpAndSettle();

    // It stands where the field was, so a tap on it anywhere but Undo puts
    // it away and opens the field.
    provider.restored = null;
    await tickShip();
    await tester.tap(onBar);
    await tester.pumpAndSettle();
    expect(find.byType(UndoGlyph), findsNothing);
    expect(provider.restored, isNull);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
  });

  testWidgets('a task chooses its own reminder on the form', (tester) async {
    late _CapturingProvider provider;
    Task? ship;
    await tester.runAsync(() async {
      await seedProvider();
      provider = _CapturingProvider();
      await provider.loadLists();
      ship = await taskNamed('Ship');
    });
    tester.view.physicalSize = narrow;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TaskProvider>.value(value: provider),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: TaskEditScreen(task: ship),
        ),
      ),
    );
    await tester.pump();

    // Ship has a time, so it follows the lead for timed tasks until told
    // otherwise, and is offered minutes ahead rather than the day before.
    final field = find.byKey(reminderFieldKey);
    await tester.scrollUntilVisible(
      field,
      100,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('Remind at the time'), findsOneWidget);
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(find.text('Remind 15 min before'), findsWidgets);
    expect(find.text('Remind 1 day before'), findsWidgets);
    expect(find.text('Remind 3 days before'), findsWidgets);
    expect(find.text('Remind 2 weeks before'), findsWidgets);
    expect(find.text('Remind the day before'), findsNothing);
    // The sheet is long enough to scroll on a small phone.
    await tester.ensureVisible(find.text('No reminder').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('No reminder').last);
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Save'),
      100,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    // The foot of the form, which a scroll can leave half off the screen.
    await tester.ensureVisible(find.text('Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(provider.updated?.remindBefore, Task.silent);
  });

  testWidgets('saving writes only what the form changed', (tester) async {
    late _CapturingProvider provider;
    Task? ship;
    await tester.runAsync(() async {
      await seedProvider();
      provider = _CapturingProvider();
      await provider.loadLists();
      ship = await taskNamed('Ship');
    });
    // An agent answered while the form was open: the notes and its state
    // changed under it.
    provider.stored = ship!.copyWith(
      notes: 'The answer',
      agentState: AgentState.review,
    );
    tester.view.physicalSize = narrow;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TaskProvider>.value(value: provider),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: TaskEditScreen(task: ship),
        ),
      ),
    );
    await tester.pump();

    await tester.enterText(find.byType(TextField).first, 'Ship it');
    await tester.pump();
    final form = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(find.text('Save'), 100, scrollable: form);
    await tester.ensureVisible(find.text('Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pump();

    final saved = provider.updated!;
    expect(saved.title, 'Ship it');
    expect(saved.notes, 'The answer');
    expect(saved.agentState, AgentState.review);
    expect(saved.dueAt, ship!.dueAt);
  });

  testWidgets('a failed timed edit can retry against the latest task', (
    tester,
  ) async {
    late _CapturingProvider provider;
    Task? ship;
    await tester.runAsync(() async {
      await seedProvider();
      provider = _CapturingProvider();
      await provider.loadLists();
      ship = await taskNamed('Ship');
    });
    final day = ship!.dueDay!;
    final shown = ship!.copyWith(hasTime: false, dueDate: CivilDate.of(day));
    provider.stored = shown;
    provider.failUpdate = true;
    tester.view.physicalSize = narrow;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TaskProvider>.value(value: provider),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: TaskEditScreen(task: shown),
        ),
      ),
    );
    await tester.pump();

    await tester.enterText(find.byType(TextField).first, 'Ship it');
    await tester.pump();
    final form = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(find.text('Time'), 100, scrollable: form);
    await tester.ensureVisible(find.text('Time'));
    await tester.tap(find.text('Time'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(QuickChip).at(2));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SheetAction, 'Save'));
    await tester.pumpAndSettle();

    final save =
        tester.widget<FormActions>(find.byType(FormActions)).onSave!
            as Future<void> Function();
    await expectLater(save(), throwsStateError);
    expect(find.byType(TaskEditScreen), findsOneWidget);
    provider.failUpdate = false;
    provider.stored = shown.copyWith(
      notes: 'The answer',
      agentState: AgentState.review,
    );
    await tester.scrollUntilVisible(find.text('Save'), 100, scrollable: form);
    await tester.ensureVisible(find.text('Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pump();

    final saved = provider.updated!;
    expect(saved.title, 'Ship it');
    expect(saved.notes, 'The answer');
    expect(saved.agentState, AgentState.review);
    expect(saved.hasTime, isTrue);
    expect(saved.dueDate, isNull);
    expect(saved.due, DateTime(day.year, day.month, day.day, 15));
  });

  testWidgets('a repeat is built in its sheet and saved with the task', (
    tester,
  ) async {
    late _CapturingProvider provider;
    Task? ship;
    await tester.runAsync(() async {
      await seedProvider();
      provider = _CapturingProvider();
      await provider.loadLists();
      ship = await taskNamed('Ship');
    });
    tester.view.physicalSize = narrow;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TaskProvider>.value(value: provider),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: TaskEditScreen(task: ship),
        ),
      ),
    );
    await tester.pump();
    final form = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;

    await tester.scrollUntilVisible(find.text('Repeat'), 100, scrollable: form);
    await tester.tap(find.text('Repeat'));
    await tester.pumpAndSettle();

    // Weekly on Mondays and Thursdays, every other week, five times.
    await tester.tap(find.text('Every week').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.add).last);
    await tester.pumpAndSettle();
    final today = DateTime.now().weekday;
    for (final day in {1, 4}.difference({today})) {
      await tester.tap(find.text(S.current.weekdayShort(day)));
      await tester.pumpAndSettle();
    }
    if (today != 1 && today != 4) {
      await tester.tap(find.text(S.current.weekdayShort(today)));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(find.text('After 5 times'));
    await tester.tap(find.text('After 5 times'));
    await tester.pumpAndSettle();
    const rule = Repeat(
      unit: RepeatUnit.week,
      every: 2,
      weekdays: {1, 4},
      left: 5,
    );
    expect(find.text('Every 2 weeks · Mon, Thu · 5 times left'), findsWidgets);
    await tester.ensureVisible(find.text('Save').last);
    await tester.tap(find.text('Save').last);
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.text('Save'), 100, scrollable: form);
    await tester.ensureVisible(find.text('Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(provider.updated?.repeat, rule);
  });

  /// Pumps [screen] over a provider that records a move rather than making
  /// it, seeded for real first.
  Future<_CapturingProvider> pumpCapturing(
    WidgetTester tester,
    Widget screen,
  ) async {
    late _CapturingProvider provider;
    await tester.runAsync(() async {
      await seedProvider();
      provider = _CapturingProvider();
      await provider.loadLists();
      await provider.loadMonth(DateTime.now());
      await provider.loadTasks();
    });
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TaskProvider>.value(value: provider),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: screen,
        ),
      ),
    );
    await tester.pump();
    return provider;
  }

  testWidgets('a card swiped left on Schedule is put off to tomorrow', (
    tester,
  ) async {
    final provider = await pumpCapturing(tester, const TasksScreen());
    final today = dayOf(DateTime.now());
    final ship = find.text('Ship');

    // A short pull opens on the two actions and moves nothing.
    await tester.drag(ship, const Offset(-120, 0));
    await tester.pumpAndSettle();
    expect(find.text('Tomorrow'), findsWidgets);
    expect(find.text('Pick day'), findsOneWidget);
    expect(provider.moved, isNull);
    // A tap on the card then closes it rather than opening the task.
    // Its title has slid off the left edge, so on what is left of it.
    await tester.tapAt(Offset(60, tester.getCenter(ship).dy));
    await tester.pumpAndSettle();
    expect(find.text('Pick day'), findsNothing);
    expect(find.byType(TaskEditScreen), findsNothing);

    // Pulled most of the way across, it goes to tomorrow, and is offered
    // back in the add row.
    final committing = provider.putOffCommit = Completer<void>();
    await tester.drag(ship, const Offset(-700, 0));
    // Not settled: that would run out the four seconds of the offer.
    await tester.pump(const Duration(milliseconds: 500));
    expect(provider.moved?.title, 'Ship');
    expect(provider.movedTo, today.add(const Duration(days: 1)));
    expect(find.byType(UndoGlyph), findsNothing);
    committing.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byType(UndoGlyph));
    await tester.pump();
    expect(provider.putBackTask?.title, 'Ship');
    await tester.pumpAndSettle();
  });

  test('putting off goes to tomorrow, or a day past a later date', () {
    final now = DateTime(2026, 11, 8, 10);
    Task due(DateTime? day) => Task(
      listId: 1,
      title: 't',
      dueAt: day?.millisecondsSinceEpoch,
      createdAt: 0,
    );
    expect(
      PutOff.nextDay(due(DateTime(2026, 11, 2)), now),
      DateTime(2026, 11, 9),
    );
    expect(
      PutOff.nextDay(due(DateTime(2026, 11, 8)), now),
      DateTime(2026, 11, 9),
    );
    expect(PutOff.nextDay(due(null), now), DateTime(2026, 11, 9));
    expect(
      PutOff.nextDay(due(DateTime(2026, 11, 20)), now),
      DateTime(2026, 11, 21),
    );
  });

  /// Picks a card up the way a finger does — held, then moved — and lets it
  /// go at [to].
  Future<void> carry(WidgetTester tester, Offset from, Offset to) async {
    final finger = await tester.startGesture(from);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    for (var i = 1; i <= 10; i++) {
      await finger.moveTo(Offset.lerp(from, to, i / 10)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await finger.up();
    await tester.pump();
  }

  testWidgets('a card carried into another run moves to its day', (
    tester,
  ) async {
    final provider = await pumpCapturing(tester, const TasksScreen());

    // Today's timed task, let go over the undated one.
    await carry(
      tester,
      tester.getCenter(find.text('Ship')),
      tester.getCenter(find.text('Someday idea')) + const Offset(0, 20),
    );
    await tester.pumpAndSettle();

    expect(provider.moved?.title, 'Ship');
    expect(provider.movedTo, isNull, reason: 'No date has no date');
    // Below the middle of the card it was let go on, so after it.
    expect(
      [for (final t in provider.movedAmong!) t.title],
      ['Someday idea', 'Ship'],
    );
  });

  testWidgets('a card let go inside its own run is only reordered', (
    tester,
  ) async {
    final provider = await pumpCapturing(tester, const TasksScreen());
    final ship = tester.getCenter(find.text('Ship'));
    await carry(tester, ship, ship + const Offset(0, 30));
    await tester.pumpAndSettle();
    expect(provider.moved, isNull);
  });

  testWidgets('Calendar uses Schedule rows and offers Undo on its own day', (
    tester,
  ) async {
    final provider = await pumpCapturing(tester, const CalendarScreen());
    final list = find.ancestor(
      of: find.text('Ship'),
      matching: find.byType(ReorderableTaskList),
    );
    expectScheduleRow(tester, list);
    await tester.tap(
      find.descendant(of: list, matching: find.byKey(taskCardTickKey)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(provider.toggled?.title, 'Ship');
    await tester.tap(find.byType(UndoGlyph));
    await tester.pumpAndSettle();
    expect(provider.restored, provider.toggled);
    await drainDatabase(tester);
  });

  testWidgets('a card held over the month shrinks to the size of a day', (
    tester,
  ) async {
    await pumpCapturing(tester, const CalendarScreen());
    final today = dayOf(DateTime.now());
    final other = today.day > 1
        ? today.subtract(const Duration(days: 1))
        : today.add(const Duration(days: 1));
    final grid = tester.getRect(find.byType(MonthGrid));
    final cell = MonthLayout(
      month: DateTime(today.year, today.month),
      mondayFirst: true,
      selected: today,
      weekCollapse: 0,
      size: grid.size,
    ).rectOf(other)!.shift(grid.topLeft);

    final from = tester.getCenter(find.text('Ship'));
    final finger = await tester.startGesture(from);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    for (var i = 1; i <= 10; i++) {
      await finger.moveTo(Offset.lerp(from, cell.center, i / 10)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 300));

    // The title is written in a tile the size of a day, under the finger —
    // not on a card the width of the screen.
    final inside = find.text('Ship').evaluate().where((e) {
      final box = e.renderObject! as RenderBox;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      return cell.contains(rect.center) && rect.width < cell.width;
    });
    expect(inside, isNotEmpty);

    await finger.up();
    await tester.pumpAndSettle();
  });

  testWidgets('a card held at the side of the month turns it', (tester) async {
    final provider = await pumpCapturing(tester, const CalendarScreen());
    final today = dayOf(DateTime.now());
    final next = DateTime(today.year, today.month + 1);
    final grid = tester.getRect(find.byType(MonthGrid));

    // The hints at the sides that say the month can be turned are there
    // only while a task is carried over it.
    double hints() => tester
        .widget<AnimatedOpacity>(
          find
              .ancestor(
                of: find.byIcon(Icons.chevron_right_rounded),
                matching: find.byType(AnimatedOpacity),
              )
              .first,
        )
        .opacity;
    expect(hints(), 0);

    final from = tester.getCenter(find.text('Ship'));
    final side = Offset(grid.right - 4, grid.center.dy);
    final finger = await tester.startGesture(from);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    for (var i = 1; i <= 10; i++) {
      await finger.moveTo(Offset.lerp(from, side, i / 10)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(hints(), 1);
    // Passing through the outer column does nothing; holding there turns.
    expect(
      tester.widget<Text>(find.byKey(monthTitleKey)).data,
      Dates.monthTitle(DateTime(today.year, today.month)),
    );
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      tester.widget<Text>(find.byKey(monthTitleKey)).data,
      Dates.monthTitle(next),
    );

    // Let go on a day of the month it turned to.
    final layout = MonthLayout(
      month: next,
      mondayFirst: true,
      selected: today,
      weekCollapse: 0,
      size: grid.size,
    );
    final target = DateTime(next.year, next.month, 15);
    await finger.moveTo(layout.rectOf(target)!.shift(grid.topLeft).center);
    await tester.pump(const Duration(milliseconds: 16));
    await finger.up();
    await tester.pumpAndSettle();
    expect(provider.moved?.title, 'Ship');
    expect(provider.movedTo, target);
    // And the day below the grid is the one it went to.
    expect(find.text('Add task on ${Dates.shortDay(target)}'), findsOneWidget);
    await drainDatabase(tester);
  });

  testWidgets('a card carried up onto the month moves to that day', (
    tester,
  ) async {
    final provider = await pumpCapturing(tester, const CalendarScreen());
    final today = dayOf(DateTime.now());
    // A day in the same month as today, so it is on the grid on show.
    final other = today.day > 1
        ? today.subtract(const Duration(days: 1))
        : today.add(const Duration(days: 1));

    final grid = tester.getRect(find.byType(MonthGrid));
    final layout = MonthLayout(
      month: DateTime(today.year, today.month),
      mondayFirst: true,
      selected: today,
      weekCollapse: 0,
      size: grid.size,
    );
    final cell = layout.rectOf(other)!.shift(grid.topLeft);

    await carry(tester, tester.getCenter(find.text('Ship')), cell.center);
    await tester.pumpAndSettle();

    expect(provider.moved?.title, 'Ship');
    expect(provider.movedTo, other);
  });

  testWidgets('search spans groups and refreshes title and note matches', (
    tester,
  ) async {
    final provider = await pumpScreen(tester, const SearchScreen());
    final ship = (await tester.runAsync(() => taskNamed('Ship')))!;
    await tester.runAsync(() async {
      await provider.update(
        ship.copyWith(title: 'Купить хлеб', notes: 'Завтра утром'),
      );
      final other = await taskNamed('Someday idea');
      await provider.update(
        other.copyWith(listId: provider.defaultGroup, notes: 'Завтра вечером'),
      );
      provider.showGroup(ship.listId);
    });
    await drainDatabase(tester);
    await tester.pumpAndSettle();

    expect(find.text('Search your tasks'), findsOneWidget);

    final field = find.byKey(searchFieldKey);
    final bread = find.widgetWithText(TaskCard, 'Купить хлеб');
    final someday = find.widgetWithText(TaskCard, 'Someday idea');
    await tester.enterText(field, '  ХЛЕБ  ');
    await tester.pumpAndSettle();
    expect(bread, findsOneWidget);
    expect(someday, findsNothing);

    await tester.enterText(field, 'хлебзавтра');
    await tester.pumpAndSettle();
    expect(find.text('Nothing found'), findsOneWidget);

    await tester.enterText(field, 'ЗАВТРА');
    await tester.pumpAndSettle();
    expect(bread, findsOneWidget);
    expect(someday, findsOneWidget);

    await tester.runAsync(() async {
      final task = await taskNamed('Купить хлеб');
      await provider.update(task.copyWith(notes: 'На следующей неделе'));
    });
    await drainDatabase(tester);
    await tester.pumpAndSettle();
    expect(bread, findsNothing);
    expect(someday, findsOneWidget);
  });

  testWidgets('search lays out what it finds as Schedule lays out days', (
    tester,
  ) async {
    final provider = await pumpScreen(tester, const SearchScreen());
    final today = dayOf(DateTime.now());
    await tester.runAsync(() async {
      final listId = provider.lists.first.id!;
      Future<void> add(String title, DateTime? day, {bool done = false}) =>
          provider.add(
            Task(
              listId: listId,
              title: title,
              dueAt: day?.millisecondsSinceEpoch,
              done: done,
              createdAt: DateTime.now().millisecondsSinceEpoch,
            ),
          );
      await add('Find undated', null);
      await add(
        'Find finished',
        today.subtract(const Duration(days: 9)),
        done: true,
      );
      await add('Find later', today.add(const Duration(days: 5)));
      await add('Find late', today.subtract(const Duration(days: 3)));
    });

    await tester.enterText(find.byKey(searchFieldKey), 'Find');
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    // The first of each: an undated card says "No date" under its title too.
    double top(String text) => tester.getTopLeft(find.text(text).first).dy;
    // Still to do first: the backlog, the days ahead, the undated; what
    // was finished long ago after all of them.
    final order = [
      'Overdue',
      'Find late',
      'Find later',
      'No date',
      'Find undated',
      'Find finished',
    ].map(top).toList();
    for (var i = 1; i < order.length; i++) {
      expect(order[i], greaterThan(order[i - 1]));
    }
    expect(find.byType(TaskCard), findsNWidgets(4));
    final card = tester.getRect(find.byType(CardGlass).first);
    final screen = tester.getRect(find.byType(SearchScreen));
    expect(card.left, screen.left + 12);
    expect(card.right, screen.right - 12);
    await drainDatabase(tester);
  });

  testWidgets('Schedule draws a line between a day\'s open and done tasks', (
    tester,
  ) async {
    final provider = await pumpScreen(tester, const TasksScreen());
    final today = dayOf(DateTime.now());
    final tomorrow = today.add(const Duration(days: 1));
    await tester.runAsync(() async {
      final listId = provider.lists.first.id!;
      Future<void> add(String title, DateTime day, {bool done = false}) =>
          provider.add(
            Task(
              listId: listId,
              title: title,
              dueAt: day.millisecondsSinceEpoch,
              done: done,
              completedAt: done ? DateTime.now().millisecondsSinceEpoch : null,
              createdAt: DateTime.now().millisecondsSinceEpoch,
            ),
          );
      await add('Still to do', today);
      await add('Ticked one', today, done: true);
      await add('Ticked two', today, done: true);
      // Nothing open to tell these from: no line.
      await add('All done', tomorrow, done: true);
    });
    await tester.pumpAndSettle();

    final line = find.byType(DoneDivider);
    expect(line, findsOneWidget);
    expect(tester.widget<DoneDivider>(line).count, 2);
    double top(Finder f) => tester.getTopLeft(f).dy;
    expect(top(line), greaterThan(top(find.text('Still to do'))));
    expect(top(line), lessThan(top(find.text('Ticked one'))));
    await drainDatabase(tester);
  });

  testWidgets('the calendar offers a way back to today and a way to search', (
    tester,
  ) async {
    await pumpScreen(tester, const CalendarScreen());

    expect(find.byTooltip('Today'), findsOneWidget);
    expect(find.byTooltip('Search'), findsOneWidget);
    // The month chevrons are gone; swiping the grid moves the month now.
    expect(find.byTooltip('Next month'), findsNothing);
    expect(find.byTooltip('Previous month'), findsNothing);

    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    expect(find.byKey(searchFieldKey), findsOneWidget);
    await drainDatabase(tester);
  });

  testWidgets('Today brings the grid back with the selection', (tester) async {
    await pumpScreen(tester, const CalendarScreen());
    final today = dayOf(DateTime.now());
    final thisMonth = Dates.monthTitle(DateTime(today.year, today.month));
    final next = Dates.monthTitle(DateTime(today.year, today.month + 1));

    await tester.drag(find.byType(MonthGrid).first, const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(monthTitleKey)).data, next);

    await tester.tap(find.byTooltip('Today'));
    await tester.pumpAndSettle();

    // Both have to come back: the pagers report the pages their animations
    // pass through, and those used to be taken for picks and send the grid
    // straight back to the month it had just left.
    expect(tester.widget<Text>(find.byKey(monthTitleKey)).data, thisMonth);
    expect(find.text('Add task on ${Dates.shortDay(today)}'), findsOneWidget);
    await drainDatabase(tester);
  });

  testWidgets('a quick-added task goes into the group on show', (tester) async {
    late _CapturingProvider provider;
    late TaskList uni;
    await tester.runAsync(() async {
      provider = _CapturingProvider();
      await provider.loadLists();
      uni = await provider.addList(
        TaskList(name: 'University', styleId: 'cyan', createdAt: 1),
      );
    });

    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TaskProvider>.value(value: provider),
          ChangeNotifierProvider<SettingsProvider>(
            create: (_) => SettingsProvider(),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: const CalendarScreen(),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('University'));
    await tester.pump();
    expect(provider.group, uni.id);

    await tester.enterText(find.byType(TextField), '  Essay  ');
    await tester.tap(find.byKey(quickAddButtonKey));
    await tester.pump();

    // In the group, and in the group's colour rather than one of its own,
    // or it would vanish from the screen it was added on.
    expect(provider.added?.title, 'Essay');
    expect(provider.added?.hasTime, isFalse);
    expect(provider.added?.listId, uni.id);
    expect(provider.added?.styleId, isNull);
  });

  testWidgets('the plus beside an empty field opens the full form', (
    tester,
  ) async {
    await pumpScreen(tester, const TasksScreen());

    // Nothing typed, so the button is a plus — and a plus has to lead
    // somewhere, which is what it failed to do.
    await tester.tap(find.byKey(quickAddButtonKey));
    await tester.pumpAndSettle();

    expect(find.text('New task'), findsOneWidget);
    await drainDatabase(tester);
  });

  testWidgets('a tick on an empty field keeps hold of it, as cancel does', (
    tester,
  ) async {
    await pumpScreen(tester, const TasksScreen());

    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);

    // Nothing typed, nothing to file. Letting go of the field here closed its
    // connection to the keyboard, and the next opening — a keyboard brought
    // up from scratch — was the one that rode a strip above the keys on a
    // phone. Cancelling never let go, and never did that.
    await tester.tap(find.byKey(quickAddButtonKey));
    await tester.pump();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode!.hasFocus, isTrue);
    expect(find.text('New task'), findsNothing, reason: 'not the full form');
    await drainDatabase(tester);
  });

  testWidgets('the app opens on the screen settings names', (tester) async {
    await pumpScreen(tester, const HomeScreen());
    // Out of the box: Schedule, the screen that answers "what now".
    expect(find.text('Schedule'), findsWidgets);
    expect(find.byKey(monthTitleKey), findsNothing);
    await drainDatabase(tester);

    // Torn down in between: the shell reads the setting as it is built and
    // not again, so a second pump of the same widget would keep the screen
    // the first one opened on.
    await tester.pumpWidget(const SizedBox());
    await pumpScreen(tester, const HomeScreen(start: AppScreen.calendar));
    // The other two screens are still in the stack, so this says which one
    // is actually on top rather than which ones exist.
    expect(find.byKey(monthTitleKey), findsOneWidget);
    expect(find.byKey(screenTitleKey), findsNothing);
    // Each read of the agenda's goes on only at a frame.
    await drainDatabase(tester);
    await tester.pump();
    await drainDatabase(tester);
  });

  testWidgets('a built-in preset draws the phone tab bar without an outline', (
    tester,
  ) async {
    final dark = LookPreset.builtIn.singleWhere((p) => p.name == 'Dark');
    Look.current = dark.look;
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(
      tester,
      const HomeScreen(),
      theme: AppTheme.dark(dark.accent, look: dark.look),
    );
    final tabSurface = tester.widget<SurfaceBox>(
      find.descendant(
        of: find.byKey(tabBarKey),
        matching: find.byWidgetPredicate(
          (widget) => widget is SurfaceBox && widget.surface == Surface.bar,
        ),
      ),
    );
    expect(tabSurface.rim, isNull);
    await drainDatabase(tester);
  });

  testWidgets('phone selection stays inset in each visible tab', (
    tester,
  ) async {
    await pumpScreen(tester, const HomeScreen(), size: narrow);
    await tester.pumpAndSettle();
    final bar = find.byKey(tabBarKey);
    final selection = find.descendant(
      of: bar,
      matching: find.byWidgetPredicate(
        (w) => w is SurfaceBox && w.surface == Surface.selection,
      ),
    );
    final phone = tester.getRect(find.byType(HomeScreen));
    final pill = tester.getRect(bar);
    expect(pill.width, closeTo(phone.width * 0.856, 0.01));
    expect(pill.center.dx, closeTo(phone.center.dx, 0.01));
    expect(
      tester.getRect(find.byKey(barAddKey)).right,
      closeTo(pill.right, 0.01),
    );

    void expectTab(int index, int count) {
      final width = pill.width / count;
      final tab = Rect.fromLTWH(pill.left + width * index, pill.top, width, 60);
      expect(tester.getRect(selection), rectMoreOrLessEquals(tab.deflate(4.5)));
    }

    expectTab(0, 5);
    final settings = tester.element(bar).read<SettingsProvider>();
    await tester.runAsync(
      () => settings.update(hiddenScreens: {AppScreen.vault}),
    );
    await tester.pumpAndSettle();
    expectTab(0, 4);
    // The part of the last tab beyond its highlight still takes taps.
    await tester.tapAt(pill.centerRight - const Offset(2, 0));
    await tester.pumpAndSettle();
    expectTab(3, 4);
    expect(find.byType(SettingsScreen), findsOneWidget);
    await drainDatabase(tester);
  });

  testWidgets('the tab bar swaps screens, and back returns to the first', (
    tester,
  ) async {
    await pumpScreen(tester, const HomeScreen());
    expect(find.byKey(monthTitleKey), findsNothing);
    // The screens and nothing else.
    expect(find.text('Calendar'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Lists'), findsNothing);

    await tester.tap(find.text('Calendar'));
    await tester.pumpAndSettle();
    expect(find.byKey(monthTitleKey), findsOneWidget);

    // Back goes to the screen the app opened on before it leaves the app.
    // Run for real, since going back to Schedule reads its days again.
    final handled = await tester.runAsync(() async {
      final handled = await tester.binding.handlePopRoute();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      return handled;
    });
    await tester.pumpAndSettle();
    expect(handled, isTrue);
    expect(find.byKey(monthTitleKey), findsNothing);
    expect(find.byKey(screenTitleKey), findsOneWidget);
    await drainDatabase(tester);
  });

  testWidgets('tabs slide in bar order and keep their state on reversal', (
    tester,
  ) async {
    await pumpScreen(tester, const HomeScreen(start: AppScreen.board));
    final bar = find.byKey(tabBarKey);
    final board = find.byType(BoardScreen);
    final calendar = find.byType(CalendarScreen);
    final boardState = tester.state(board);
    final barStart = tester.getRect(bar);
    final width = tester.getSize(board).width;
    double left(Finder page) => tester.getTopLeft(page).dx;
    Finder tab(String label) =>
        find.descendant(of: bar, matching: find.text(label));

    await tester.tap(tab('Calendar'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    // Board belongs to Tasks, which is left of Calendar on the phone.
    final boardLeft = left(board);
    final calendarLeft = left(calendar);
    expect(boardLeft, inExclusiveRange(-width, 0));
    expect(calendarLeft, inExclusiveRange(0, width));
    expect(calendarLeft - boardLeft, closeTo(width, 0.01));
    expect(board.hitTestable(at: const Alignment(-0.9, 0)), findsNothing);
    expect(tester.getRect(bar), barStart);

    await tester.tap(tab('Tasks'));
    await tester.pump();
    expect(left(board), closeTo(boardLeft, 0.01));
    expect(left(calendar), closeTo(calendarLeft, 0.01));
    await tester.pump(const Duration(milliseconds: 60));
    expect(left(board), greaterThan(boardLeft));
    expect(left(calendar), greaterThan(calendarLeft));
    await tester.pumpAndSettle();
    expect(left(board), 0);
    expect(tester.state(board), same(boardState));
    expect(calendar, findsNothing);
    await drainDatabase(tester);
  });

  testWidgets('tab icons fill inward and reverse from their current fill', (
    tester,
  ) async {
    await pumpScreen(tester, const HomeScreen());
    final bar = find.byKey(tabBarKey);
    Finder inBar(Finder matching) =>
        find.descendant(of: bar, matching: matching);
    final calendar = inBar(find.byType(CalendarGlyph));
    final tasks = inBar(find.byType(TasksGlyph));

    Path clipOf(Finder glyph, {required bool filled}) {
      final clip = inBar(
        find.ancestor(
          of: glyph.at(filled ? 1 : 0),
          matching: find.byWidgetPredicate(
            (widget) => widget is ClipPath && widget.clipper != null,
          ),
        ),
      );
      return tester
          .widget<ClipPath>(clip)
          .clipper!
          .getClip(tester.getSize(clip));
    }

    Rect openingOf(Finder glyph) => clipOf(glyph, filled: false).getBounds();

    expect(tester.widget<CalendarGlyph>(calendar).selected, isFalse);
    expect(tester.widget<TasksGlyph>(tasks).selected, isTrue);
    await tester.tap(inBar(find.text('Calendar')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    final calendarFill = clipOf(calendar, filled: true);
    final calendarOutline = clipOf(calendar, filled: false);
    final calendarOpening = calendarOutline.getBounds();
    final tasksOpening = openingOf(tasks);
    final icon = calendarFill.getBounds();
    for (final edge in [
      icon.topCenter.translate(0, 1),
      icon.bottomCenter.translate(0, -1),
      icon.centerLeft.translate(1, 0),
      icon.centerRight.translate(-1, 0),
    ]) {
      expect(calendarFill.contains(edge), isTrue);
      expect(calendarOutline.contains(edge), isFalse);
    }
    expect(calendarFill.contains(icon.center), isFalse);
    expect((calendarOpening.center - icon.center).distance, lessThan(0.001));
    expect(tester.widget<CalendarGlyph>(calendar.at(1)).selected, isTrue);

    await tester.pump(const Duration(milliseconds: 60));
    final smallerCalendar = openingOf(calendar);
    final largerTasks = openingOf(tasks);
    expect(smallerCalendar.width, lessThan(calendarOpening.width));
    expect(largerTasks.width, greaterThan(tasksOpening.width));

    await tester.tap(inBar(find.text('Tasks')));
    await tester.pump();
    expect(openingOf(calendar), smallerCalendar);
    expect(openingOf(tasks), largerTasks);
    await tester.pump(const Duration(milliseconds: 60));
    expect(openingOf(calendar).width, greaterThan(smallerCalendar.width));
    expect(openingOf(tasks).width, lessThan(largerTasks.width));
    await tester.pump(const Duration(milliseconds: 60));
    expect(calendar, findsNWidgets(2));
    expect(tasks, findsNWidgets(2));
    await tester.pump(const Duration(milliseconds: 30));
    expect(tester.widget<CalendarGlyph>(calendar).selected, isFalse);
    expect(tester.widget<TasksGlyph>(tasks).selected, isTrue);
    await tester.pumpAndSettle();
    await drainDatabase(tester);
  });

  testWidgets('large phone tab labels fit below the icons', (tester) async {
    await pumpScreen(
      tester,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(2)),
          child: const HomeScreen(),
        ),
      ),
      size: const Size(1800, 2700),
    );
    final bar = find.byKey(tabBarKey);
    final label = find.descendant(of: bar, matching: find.text('Tasks'));
    final icon = find.descendant(of: bar, matching: find.byType(TasksGlyph));
    expect(
      tester.getTopLeft(label).dy,
      greaterThan(tester.getBottomLeft(icon).dy),
    );
    expect(
      tester.getBottomLeft(label).dy,
      lessThan(tester.getBottomLeft(bar).dy),
    );
    await drainDatabase(tester);
  });

  testWidgets('phone tabs mute only the icon when unselected', (tester) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpScreen(tester, const HomeScreen());
    final bar = find.byKey(tabBarKey);
    final context = tester.element(bar);
    final settings = context.read<SettingsProvider>();
    final palette = AppTheme.of(context);
    Finder inBar(Finder matching) =>
        find.descendant(of: bar, matching: matching);
    final tasks = inBar(find.byType(TasksGlyph));
    final calendar = inBar(find.byType(CalendarGlyph));
    final tasksLabel = inBar(find.text('Tasks'));
    final calendarLabel = inBar(find.text('Calendar'));
    Color? labelColour(Finder label) => tester.widget<Text>(label).style?.color;

    expect(labelColour(tasksLabel), const Color(0xFF35A7F6));
    expect(labelColour(calendarLabel), palette.text);
    expect(tester.widget<CalendarGlyph>(calendar).color, palette.muted);

    const colour = Color(0xFF64B5F6);
    await tester.runAsync(
      () => settings.update(
        look: Look.defaults.withColour(
          Surface.selectedTabIcons,
          Brightness.dark,
          colour,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(labelColour(tasksLabel), colour);
    expect(tester.widget<TasksGlyph>(tasks).color, colour);

    await tester.tap(calendarLabel);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final progress = Curves.easeOutCubic.transform(60 / 150);
    expect(
      labelColour(tasksLabel),
      Color.lerp(palette.text, colour, 1 - progress),
    );
    expect(
      labelColour(calendarLabel),
      Color.lerp(palette.text, colour, progress),
    );
    expect(
      tester.widget<TasksGlyph>(tasks.first).color,
      Color.lerp(palette.muted, colour, 1 - progress),
    );
    expect(
      tester.widget<CalendarGlyph>(calendar.first).color,
      Color.lerp(palette.muted, colour, progress),
    );

    await tester.pumpAndSettle();
    expect(labelColour(tasksLabel), palette.text);
    expect(tester.widget<TasksGlyph>(tasks).color, palette.muted);
    expect(labelColour(calendarLabel), colour);
    expect(tester.widget<CalendarGlyph>(calendar).color, colour);
    await drainDatabase(tester);
  });

  testWidgets('reduced motion switches tabs immediately', (tester) async {
    await pumpScreen(tester, const HomeScreen(), reduceMotion: true);
    await tester.tap(find.text('Calendar'));
    await tester.pump();
    expect(find.byType(TasksScreen), findsNothing);
    expect(tester.getTopLeft(find.byType(CalendarScreen)).dx, 0);
    final bar = find.byKey(tabBarKey);
    expect(
      tester
          .widget<CalendarGlyph>(
            find.descendant(of: bar, matching: find.byType(CalendarGlyph)),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<TasksGlyph>(
            find.descendant(of: bar, matching: find.byType(TasksGlyph)),
          )
          .selected,
      isFalse,
    );
    await drainDatabase(tester);
  });

  testWidgets('quick add opens with the field in place during a slide', (
    tester,
  ) async {
    await pumpScreen(tester, const HomeScreen());
    await tester.tap(find.text('Calendar'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final calendar = find.byType(CalendarScreen);
    expect(tester.getTopLeft(calendar).dx, greaterThan(0));
    await tester.tap(find.byKey(barAddKey));
    await tester.pump();
    expect(tester.getTopLeft(calendar).dx, 0);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode!.hasFocus, isTrue);
    field.focusNode!.unfocus();
    await tester.pump();
    await drainDatabase(tester);
  });

  testWidgets('the open Vault stays protected while it slides out', (
    tester,
  ) async {
    const channel = MethodChannel('caldo/vault');
    final messenger = tester.binding.defaultBinaryMessenger;
    final secure = <bool>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'secure') secure.add(call.arguments['on'] as bool);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final vault = VaultProvider(kdf: Kdf.quick);
    addTearDown(vault.dispose);
    await tester.runAsync(() async {
      await vault.start();
      await vault.create('master pass');
    });
    await pumpScreen(
      tester,
      const HomeScreen(start: AppScreen.vault),
      vault: vault,
    );
    expect(secure, [true]);

    await tester.tap(find.text('Calendar'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(VaultScreen), findsOneWidget);
    expect(secure, [true]);
    await tester.pumpAndSettle();
    expect(find.byType(VaultScreen), findsNothing);
    expect(secure, [true, false]);
    await drainDatabase(tester);
  });

  testWidgets('Schedule edits wait to update the hidden Calendar grid', (
    tester,
  ) async {
    final tasks = await pumpScreen(tester, const HomeScreen());
    await drainDatabase(tester);
    await tester.pumpAndSettle();
    final grids = find.byType(MonthGrid, skipOffstage: false);
    bool showsNewTask() => tester
        .widgetList<MonthGrid>(grids)
        .any(
          (grid) => grid.tasksByDay.values
              .expand((day) => day)
              .any((task) => task.title == 'Added from Schedule'),
        );
    expect(grids, findsWidgets);

    await tester.runAsync(
      () => tasks.add(
        Task(
          title: 'Added from Schedule',
          listId: tasks.lists.first.id!,
          createdAt: DateTime.now().millisecondsSinceEpoch,
          dueDate: CivilDate.of(DateTime.now()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(showsNewTask(), isFalse);

    await tester.tap(find.text('Calendar'));
    await drainDatabase(tester);
    await tester.pumpAndSettle();
    expect(showsNewTask(), isTrue);
  });

  testWidgets('Schedule, the board and Done share the Tasks tab', (
    tester,
  ) async {
    await pumpScreen(tester, const HomeScreen());
    String title() => tester.widget<Text>(find.byKey(screenTitleKey)).data!;
    // The board reads its tasks as it comes on show, for real.
    Future<void> settle() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pumpAndSettle();
    }

    // Four tabs; the board and Done are named beside Schedule's title, not
    // in the bar.
    for (final tab in ['Tasks', 'Calendar', 'Vault', 'Settings']) {
      expect(find.text(tab), findsOneWidget, reason: tab);
    }
    expect(title(), 'Schedule');

    await tester.tap(find.text('Board'));
    await settle();
    expect(title(), 'Board');

    // Away and back by the tab: the view last on show, not Schedule.
    await tester.tap(find.text('Calendar'));
    await tester.pumpAndSettle();
    expect(find.byKey(monthTitleKey), findsOneWidget);
    await tester.tap(find.text('Tasks'));
    await settle();
    expect(title(), 'Board');

    // One view left and its header is a plain title again.
    final settings = Provider.of<SettingsProvider>(
      tester.element(find.byType(HomeScreen)),
      listen: false,
    );
    await tester.runAsync(
      () =>
          settings.update(hiddenScreens: {AppScreen.schedule, AppScreen.done}),
    );
    await tester.pump();
    expect(title(), 'Board');
    expect(find.text('Schedule'), findsNothing);
    expect(find.text('Done'), findsNothing);
    await drainDatabase(tester);
  });

  testWidgets('the tab bar fade reaches the bottom of the gesture area', (
    tester,
  ) async {
    tester.view.viewPadding = const FakeViewPadding(bottom: 72);
    tester.view.padding = const FakeViewPadding(bottom: 72);
    const barBase = Color(0x33111112);
    const barEffect = Color(0xFF194E64);
    final pipeline = Pipeline(
      id: 1,
      name: 'Bar',
      opacity: barBase.a,
      effects: [
        Effect(EffectKind.blur, const {'radius': 12.0}),
        Effect(EffectKind.color, {'colour': barEffect.toARGB32()}),
      ],
    ).withBase(Brightness.dark, barBase);
    final previousLook = Look.current;
    Look.current = Look.defaults
        .withPipeline(pipeline)
        .using(Surface.bar, pipeline);
    addTearDown(() => Look.current = previousLook);
    await pumpScreen(tester, const HomeScreen());

    final fade = find.byKey(tabBarFadeKey);
    final bar = tester.getRect(find.byKey(tabBarKey));
    final bounds = tester.getRect(fade);
    expect(bounds.top, lessThan(bar.top));
    expect(bounds.bottom, tester.getRect(find.byType(HomeScreen)).bottom);
    expect(fade.hitTestable(), findsNothing);

    final paint = find.descendant(
      of: fade,
      matching: find.byType(DecoratedBox),
    );
    final box = tester.widget<DecoratedBox>(paint).decoration as BoxDecoration;
    final gradient = box.gradient! as LinearGradient;
    expect(gradient.begin, Alignment.topCenter);
    expect(gradient.end, Alignment.bottomCenter);
    final barColour = Color.alphaBlend(barBase, barEffect);
    expect(gradient.colors, [
      barColour.withValues(alpha: 0),
      barColour.withValues(alpha: 0.8),
    ]);
    await drainDatabase(tester);
  });

  testWidgets('the Agents list runs behind the Android gesture bar', (
    tester,
  ) async {
    tester.view.viewPadding = const FakeViewPadding(bottom: 72);
    tester.view.padding = const FakeViewPadding(bottom: 72);
    final agents = Agents.instance
      ..signedInForTest = true
      ..workers = [
        AgentWorker(
          id: 'gesture-bar-worker',
          name: 'Desk',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: const [],
        ),
      ]
      ..chats = [
        Chat(
          id: 'gesture-bar-chat',
          workerId: 'gesture-bar-worker',
          title: 'Gesture bar chat',
          agent: 'claude',
          state: ChatState.finished,
          updatedAt: DateTime.now(),
        ),
      ];
    addTearDown(() {
      agents
        ..signedInForTest = null
        ..workers = const []
        ..chats = const [];
    });
    await pumpScreen(tester, const HomeScreen(start: AppScreen.agents));
    final list = find.descendant(
      of: find.byType(AgentsScreen),
      matching: find.byWidgetPredicate((w) => w is ListView),
    );
    final bottom = tester.getRect(find.byType(HomeScreen)).bottom;
    expect(tester.getRect(list).bottom, bottom);
    expect(
      tester.widget<ListView>(list).padding,
      isA<EdgeInsets>().having(
        (padding) => padding.bottom,
        'bottom',
        BarRoom.room + 24 + 16,
      ),
    );
    expect(tester.getRect(find.byKey(tabBarKey)).bottom, lessThan(bottom - 24));
    await drainDatabase(tester);
  });

  testWidgets('a dismissed keyboard gives the Agents tabs and plus back', (
    tester,
  ) async {
    final agents = Agents.instance
      ..signedInForTest = true
      ..workers = [
        AgentWorker(
          id: 'keyboard-worker',
          name: 'Desk',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: const [AgentKind(id: 'codex', label: 'Codex')],
        ),
      ];
    addTearDown(() {
      KeyboardGap.instance.forget();
      agents
        ..signedInForTest = null
        ..workers = const [];
    });
    await pumpScreen(tester, const HomeScreen(start: AppScreen.agents));
    await tester.pump(const Duration(milliseconds: 250));
    final tabs = find.byKey(tabBarKey).hitTestable();
    final plus = find.byKey(barAddKey).hitTestable();
    expect(tabs, findsOneWidget);
    expect(plus, findsOneWidget);

    tester.view.viewInsets = const FakeViewPadding(bottom: 720);
    await tester.pump();
    expect(tabs, findsNothing);
    expect(plus, findsNothing);

    KeyboardGap.instance.take({
      'visible': false,
      'sliding': false,
      'reach': 0,
      'ime': 0,
      'below': 0,
      'nav': 24,
    });
    await tester.pump();
    expect(tabs, findsOneWidget);
    expect(plus, findsOneWidget);
    await drainDatabase(tester);
  });

  for (final screen in [
    ...AppScreen.values.where((screen) => screen != AppScreen.agents),
    null, // Settings is always shown and cannot be the start screen.
  ]) {
    testWidgets('${screen?.name ?? 'settings'} extends into the gesture area', (
      tester,
    ) async {
      tester.view.viewPadding = const FakeViewPadding(bottom: 72);
      tester.view.padding = const FakeViewPadding(bottom: 72);
      final home = HomeScreen(start: screen ?? AppScreen.schedule);
      final vault = screen == AppScreen.vault ? VaultProvider() : null;
      if (vault != null) {
        addTearDown(vault.dispose);
        await tester.runAsync(vault.start);
      }
      await pumpScreen(
        tester,
        vault == null
            ? home
            : ChangeNotifierProvider.value(value: vault, child: home),
      );
      if (screen == null) {
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
      }

      const inset = 24.0;
      final bottom = tester.getRect(find.byType(HomeScreen)).bottom;
      final page = find.byType(BarRoom);
      final bar = tester.getRect(find.byKey(tabBarKey));
      expect(tester.getRect(page).bottom, bottom);
      expect(tester.widget<BarRoom>(page).height, BarRoom.room + inset);
      expect(bar.bottom, bottom - inset - BarRoom.below);
      if (screen == AppScreen.vault || screen == null) {
        final scroll = find.descendant(
          of: page,
          matching: find.byType(
            screen == AppScreen.vault ? SingleChildScrollView : ListView,
          ),
        );
        expect(tester.getRect(scroll).bottom, bottom);
      }
      if (screen == AppScreen.schedule || screen == AppScreen.calendar) {
        expect(tester.getRect(find.byType(QuickAddBar)).bottom, bottom - inset);
      }
      await drainDatabase(tester);
    });
  }

  testWidgets('with the tab bar, its plus brings up the field in its place', (
    tester,
  ) async {
    await pumpScreen(tester, const HomeScreen());
    await tester.pumpAndSettle();
    // The field rests in the bar's room, out of sight and out of reach.
    expect(find.byType(TextField).hitTestable(), findsNothing);
    final field = tester.getRect(find.byType(QuickAddBar));
    final bar = tester.getRect(find.byKey(tabBarKey));
    expect(field.top, lessThanOrEqualTo(bar.top), reason: 'in the room');
    expect(field.bottom, greaterThanOrEqualTo(bar.bottom));
    // The plus is above the bar, not in its row.
    final plus = tester.getRect(find.byKey(barAddKey));
    expect(bar.height, 60);
    expect(plus.size, const Size.square(56));
    expect(bar.top - plus.bottom, 14);

    await tester.tap(find.byKey(barAddKey));
    await tester.pump();
    final text = tester.widget<TextField>(find.byType(TextField));
    expect(text.focusNode!.hasFocus, isTrue);
    expect(find.byType(TaskEditScreen), findsNothing, reason: 'not the form');
    text.focusNode!.unfocus();
    await tester.pump();

    // Held, it is the full form.
    await tester.longPress(find.byKey(barAddKey));
    await tester.pumpAndSettle();
    expect(find.byType(TaskEditScreen), findsOneWidget);
    Navigator.of(tester.element(find.byType(TaskEditScreen))).pop();
    await tester.pumpAndSettle();

    await drainDatabase(tester);
  });

  testWidgets('Calendar quick add fades like the tab bar with blue Fields', (
    tester,
  ) async {
    final midnight = LookPreset.builtIn.singleWhere(
      (preset) => preset.name == 'Midnight Glass',
    );
    final look = midnight.look.withColour(
      Surface.field,
      Brightness.dark,
      const Color(0x403B76EF),
    );
    final previousLook = Look.current;
    Look.current = look;
    addTearDown(() => Look.current = previousLook);
    await pumpScreen(
      tester,
      const HomeScreen(start: AppScreen.calendar),
      theme: AppTheme.dark(midnight.accent, look: look),
    );

    final fieldFade = find.descendant(
      of: find.byType(FieldInBarRoom),
      matching: find.byType(EdgeFade),
    );
    Gradient? gradient(Finder fade) {
      final paint = tester.widget<DecoratedBox>(
        find.descendant(of: fade, matching: find.byType(DecoratedBox)),
      );
      return (paint.decoration as BoxDecoration).gradient;
    }

    expect(fieldFade, findsNothing);
    final tabFade = gradient(find.byKey(tabBarFadeKey));
    await tester.tap(find.byKey(barAddKey));
    const keyboard = 300.0;
    tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
    await tester.pump();

    expect(gradient(fieldFade), tabFade);
    expect(
      tester.getBottomLeft(fieldFade).dy,
      tester.getBottomLeft(find.byType(HomeScreen)).dy -
          keyboard / tester.view.devicePixelRatio,
    );
    expect(fieldFade.hitTestable(), findsNothing);
    await drainDatabase(tester);
  });

  testWidgets('the lifted quick-add field covers the cards behind it', (
    tester,
  ) async {
    final look = Look.defaults
        .withColour(Surface.ground, Brightness.dark, const Color(0x80204060))
        .withColour(Surface.field, Brightness.dark, const Color(0x40708090));
    final previousLook = Look.current;
    Look.current = look;
    addTearDown(() => Look.current = previousLook);
    const home = HomeScreen(start: AppScreen.schedule);
    await pumpScreen(
      tester,
      home,
      theme: AppTheme.dark(AppAccent.presets.first, look: look),
    );
    final card = find.ancestor(
      of: find.text('Water'),
      matching: find.byType(TaskCard),
    );
    final field = find.descendant(
      of: find.byType(QuickAddBar),
      matching: find.byWidgetPredicate(
        (w) => w is SurfaceBox && w.surface == Surface.field,
      ),
    );

    await tester.tap(find.byKey(barAddKey));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    final lift = tester.getCenter(field).dy - tester.getCenter(card).dy;
    tester.view.viewInsets = FakeViewPadding(bottom: 300 + 3 * lift);
    await tester.pump();
    final point = tester.getCenter(field) + const Offset(50, 0);
    expect(tester.getRect(card).contains(point), isTrue);

    final fieldContext = tester.element(field);
    final fill = SurfaceBox.drawnOf(fieldContext, Surface.field).colour;
    final ground = SurfaceBox.groundColourOf(fieldContext);
    final expected = Color.alphaBlend(fill, ground).toARGB32();
    final homeContext = tester.element(find.byType(HomeScreen));
    final pixel = (await tester.runAsync(() async {
      final image = await captureImage(homeContext);
      final bytes = await image.toByteData();
      final i = (point.dy.round() * image.width + point.dx.round()) * 4;
      image.dispose();
      return bytes!.getUint32(i);
    }))!;
    // The chosen field tint blends with Screens even over a blue card.
    for (final (rgbaShift, argbShift) in [(24, 16), (16, 8), (8, 0)]) {
      expect(
        (pixel >> rgbaShift) & 0xFF,
        closeTo((expected >> argbShift) & 0xFF, 2),
      );
    }
    await drainDatabase(tester);
  });

  testWidgets('the plus is only on the screens with a field', (tester) async {
    await pumpScreen(tester, const HomeScreen());
    expect(find.byKey(barAddKey).hitTestable(), findsOneWidget);
    for (final name in ['Board', 'Done', 'Settings']) {
      await tester.tap(find.text(name).last);
      await tester.pumpAndSettle();
      expect(find.byKey(barAddKey).hitTestable(), findsNothing, reason: name);
    }
    await tester.tap(find.text('Calendar').last);
    await tester.pumpAndSettle();
    expect(find.byKey(barAddKey).hitTestable(), findsOneWidget);
    await drainDatabase(tester);
  });

  testWidgets('with the tab bar, a tick off is offered in its place', (
    tester,
  ) async {
    late _CapturingProvider provider;
    await tester.runAsync(() async {
      await seedProvider();
      provider = _CapturingProvider();
      await provider.loadLists();
      await provider.loadTasks();
    });
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TaskProvider>.value(value: provider),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: const HomeScreen(),
        ),
      ),
    );
    await tester.pump();
    final bar = tester.getRect(find.byKey(tabBarKey));

    // The offer stands in the bar's place; the plus above it stays.
    final tick = find.descendant(
      of: find.ancestor(of: find.text('Ship'), matching: find.byType(TaskCard)),
      matching: find.byKey(taskCardTickKey),
    );
    await tester.tap(tick);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(provider.toggled?.title, 'Ship');
    final undo = tester.getRect(find.byType(UndoGlyph));
    expect(undo.center.dy, closeTo(bar.center.dy, 1));
    expect(tester.getSize(find.byType(NoticeBar)).height, 52);
    expect(find.text('Undo'), findsNothing);
    expect(find.bySemanticsLabel('Undo'), findsOneWidget);
    final button = find.ancestor(
      of: find.byType(UndoGlyph),
      matching: find.byType(IconButton),
    );
    expect(tester.getSize(button), const Size.square(52));
    expect(find.text('Calendar').hitTestable(), findsNothing);
    expect(find.byKey(barAddKey).hitTestable(), findsOneWidget);

    // A tap on it puts it away for the tabs under it, and opens nothing.
    await tester.tap(
      find.descendant(of: find.byType(UndoSlot), matching: find.text('Ship')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(UndoGlyph), findsNothing);
    expect(find.text('Calendar').hitTestable(), findsOneWidget);
    final text = tester.widget<TextField>(find.byType(TextField));
    expect(text.focusNode!.hasFocus, isFalse);
    await drainDatabase(tester);
  });
}

/// Records what the UI asks to create instead of writing it.
class _CapturingProvider extends TaskProvider {
  Task? added;
  Task? updated;
  Task? toggled;
  Task? restored;

  /// The task as the database holds it when a form saves; none reads it
  /// as the form was opened on.
  Task? stored;

  @override
  Future<Task?> fresh(int id) async => stored;

  @override
  Future<void> add(Task task) async => added = task;

  @override
  Future<void> update(Task task) async {
    if (failUpdate) throw StateError('Test write failure');
    updated = task;
  }

  bool failUpdate = false;

  @override
  Future<void> toggleDone(Task task) async => toggled = task;

  @override
  Future<void> restore(Task original) async => restored = original;

  Task? putBackTask;
  Completer<void>? putOffCommit;

  @override
  Future<void> putBack(TaskDayMove move) async => putBackTask = move.before;

  @override
  Future<TaskDayMove?> putOff(Task shown, DateTime day) async {
    await moveAllToDay([shown], day);
    await putOffCommit?.future;
    return TaskDayMove('test', shown, taskOnDay(shown, CivilDate.of(day)));
  }

  Task? moved;
  List<Task>? movedAll;
  DateTime? movedTo;
  List<Task>? movedAmong;

  @override
  Future<void> moveAllToDay(
    List<Task> tasks,
    DateTime? day, {
    List<Task>? among,
  }) async {
    moved = tasks.first;
    movedAll = tasks;
    movedTo = day;
    movedAmong = among;
  }
}
