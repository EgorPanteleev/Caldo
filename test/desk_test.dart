import 'dart:ui' as ui;

import 'package:caldo/main.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/providers/vault_provider.dart';
import 'package:caldo/screens/board_screen.dart';
import 'package:caldo/screens/calendar_screen.dart';
import 'package:caldo/screens/desk_shell.dart';
import 'package:caldo/screens/home_screen.dart';
import 'package:caldo/screens/search_screen.dart';
import 'package:caldo/screens/task_edit_screen.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/utils/platform.dart';
import 'package:caldo/widgets/navigation_glyphs.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:caldo/widgets/date_time_pickers.dart';
import 'package:caldo/widgets/desk.dart';
import 'package:caldo/widgets/month_grid.dart';
import 'package:caldo/widgets/quick_add_bar.dart';
import 'package:caldo/widgets/selection.dart';
import 'package:caldo/widgets/settings_glyph.dart';
import 'package:caldo/widgets/settings_panel.dart';
import 'package:caldo/widgets/task_card.dart';
import 'package:caldo/widgets/task_views.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_db.dart';

/// The desktop's own layout: what a wide window on Linux draws that a phone
/// does not, and that a phone — and a window the shape of one — still gets
/// what it always did.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initTestDatabase();
    await initializeDateFormatting();
    await Effects.load();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await resetTestDatabase();
  });

  tearDown(() {
    TaskPanel.instance.close();
    KeyboardGap.instance.forget();
  });

  /// Just Linux: the tests are told they are on Android unless they say.
  final linux = TargetPlatformVariant.only(TargetPlatform.linux);

  const wide = Size(1240, 780);

  testWidgets('only a phone column with gutters paints the window ground', (
    tester,
  ) async {
    tester.view.physicalSize = wide;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final content = GlobalKey();
    Future<void> pumpWindow({required bool phone}) => tester.pumpWidget(
      MaterialApp(
        home: PhoneWide(
          on: phone,
          child: SizedBox.expand(key: content),
        ),
      ),
    );

    await pumpWindow(phone: false);
    expect(find.byType(SurfaceBox), findsNothing);
    final mountedContent = content.currentContext;

    tester.view.physicalSize = const Size(800, 780);
    await pumpWindow(phone: true);
    expect(find.byType(SurfaceBox), findsOneWidget);
    expect(content.currentContext, same(mountedContent));

    tester.view.physicalSize = const Size(600, 780);
    await tester.pump();
    expect(find.byType(SurfaceBox), findsNothing);
    expect(content.currentContext, same(mountedContent));
  }, variant: linux);

  testWidgets('the native title bar lifts the resolved window ground', (
    tester,
  ) async {
    const channel = MethodChannel('caldo/window');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    final original = Look.current;
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      Look.current = original;
    });

    const darkTint = Color(0x80335373);
    const lightGround = Color(0xFFE7EFF8);
    var look = Look.defaults
        .withColour(Surface.ground, Brightness.dark, darkTint)
        .withColour(Surface.ground, Brightness.light, lightGround);
    Look.current = look;

    Future<void> pumpGround(ThemeMode mode) => tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(AppAccent.presets.first, look: look),
        darkTheme: AppTheme.dark(AppAccent.presets.first, look: look),
        themeMode: mode,
        themeAnimationDuration: Duration.zero,
        home: const PhoneWide(child: SizedBox.expand()),
      ),
    );

    await pumpGround(ThemeMode.dark);
    expect(calls.single.method, 'setGround');
    expect(calls.single.arguments, {'rgb': 0x283B4F, 'lightControls': true});

    // The background prefers white controls, but the brighter strip prefers
    // black. The control tone follows the color GTK will paint.
    look = look.withColour(
      Surface.ground,
      Brightness.dark,
      const Color(0xFF6D6D6D),
    );
    Look.current = look;
    await pumpGround(ThemeMode.dark);
    expect(calls.last.arguments, {'rgb': 0x767676, 'lightControls': false});

    await pumpGround(ThemeMode.light);
    expect(calls.last.arguments, {'rgb': 0xF5F8FC, 'lightControls': false});

    look = look.withColour(
      Surface.ground,
      Brightness.light,
      const Color(0xFFFEFEFE),
    );
    Look.current = look;
    await pumpGround(ThemeMode.light);
    expect(calls.last.arguments, {'rgb': 0xFFFFFF, 'lightControls': false});
    await pumpGround(ThemeMode.light);
    expect(calls, hasLength(4));
  }, variant: linux);

  /// The shell under what `CaldoApp` puts over it on a desktop, in a window
  /// of [size], over the seeded tasks.
  Future<TaskProvider> pumpApp(
    WidgetTester tester,
    Size size, {
    ThemeData? theme,
    Key? capture,
    bool withVault = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late TaskProvider provider;
    await tester.runAsync(() async => provider = await seedProvider());
    final navigator = GlobalKey<NavigatorState>();
    final vault = withVault ? VaultProvider() : null;
    if (vault != null) {
      addTearDown(vault.dispose);
      await tester.runAsync(vault.start);
    }
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TaskProvider>.value(value: provider),
          if (vault != null) ChangeNotifierProvider.value(value: vault),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: MaterialApp(
          theme: theme ?? AppTheme.dark(AppAccent.presets.first),
          scrollBehavior: onDesktop ? const DesktopScrolling() : null,
          navigatorKey: navigator,
          navigatorObservers: [DeskScope.observer],
          builder: (context, child) => DeskScope(
            navigator: navigator,
            builder: (context, wide) => DeskKeys(
              navigator: navigator,
              wide: wide,
              child: PhoneWide(on: !wide, child: child!),
            ),
          ),
          home: capture == null
              ? const HomeScreen()
              : RepaintBoundary(key: capture, child: const HomeScreen()),
        ),
      ),
    );
    await tester.pump();
    return provider;
  }

  Future<List<Color>?> paintedAt(
    WidgetTester tester,
    Key capture,
    List<Offset> points,
  ) => tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(capture),
    );
    final image = await boundary.toImage();
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return points.map((point) {
        final index = point.dy.floor() * image.width + point.dx.floor();
        final rgba = bytes.getUint32(index * 4);
        return Color((rgba >> 8) | ((rgba & 0xFF) << 24));
      }).toList();
    } finally {
      image.dispose();
    }
  });

  /// Lets the reads a screen started on being shown come back.
  Future<void> drain(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump();
  }

  Finder inSidebar(String text) => find.descendant(
    of: find.byKey(deskSidebarKey),
    matching: find.byTooltip(text),
  );

  Finder inTaskTitles(String text) => find
      .descendant(of: find.byType(ViewTitles), matching: find.text(text))
      .hitTestable();

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byKey(deskMenuKey));
    await tester.pumpAndSettle();
    expect(find.byKey(deskSidebarKey), findsOneWidget);
  }

  Future<void> closeMenu(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(deskSidebarKey), findsNothing);
  }

  Future<void> show(WidgetTester tester, String screen) async {
    if (['Schedule', 'Board', 'Done'].contains(screen)) {
      if (inTaskTitles(screen).evaluate().isEmpty) {
        await openMenu(tester);
        await tester.tap(inSidebar('Tasks'));
        await tester.pumpAndSettle();
      }
      await tester.tap(inTaskTitles(screen));
    } else {
      await openMenu(tester);
      await tester.tap(inSidebar(screen));
    }
    await tester.pumpAndSettle();
    await drain(tester);
  }

  Finder cardOf(String title) =>
      find.ancestor(of: find.text(title), matching: find.byType(TaskCard));

  testWidgets('a wide window has the menu, and a narrow one the tab bar', (
    tester,
  ) async {
    final tasks = await pumpApp(tester, wide);
    expect(find.byKey(deskMenuKey), findsOneWidget);
    expect(find.byKey(tabBarKey), findsNothing);
    expect(find.byKey(deskSidebarKey), findsNothing);
    final work = find.text('Work').hitTestable();
    expect(work, findsOneWidget);
    expect(find.byTooltip('Search').hitTestable(), findsOneWidget);
    await tester.tap(work);
    await tester.pumpAndSettle();
    expect(tasks.group, tasks.lists.singleWhere((g) => g.name == 'Work').id);
    await tester.tap(
      work,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('Edit group').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // Dragged narrow, it is the phone's app — on the screen it was on.
    await show(tester, 'Done');
    await openMenu(tester);
    tester.view.physicalSize = const Size(480, 800);
    await tester.pumpAndSettle();
    expect(find.byKey(deskSidebarKey), findsOneWidget);
    await closeMenu(tester);
    expect(find.byKey(deskMenuKey), findsNothing);
    expect(find.byKey(tabBarKey), findsOneWidget);
    expect(find.byKey(const Key('screen-title')).hitTestable(), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const Key('screen-title')).hitTestable())
          .data,
      'Done',
    );
    await drain(tester);
  }, variant: linux);

  testWidgets('Schedule task panels use a wider centered desktop column', (
    tester,
  ) async {
    const window = Size(1360, 780);
    await pumpApp(tester, window);

    final row = tester.getRect(cardOf('Ship'));
    expect(row.width, 992);
    expect(row.center.dx, window.width / 2);
    await drain(tester);
  }, variant: linux);

  testWidgets('custom selected icons follow navigation across layouts', (
    tester,
  ) async {
    addTearDown(() => Look.current = Look.defaults);
    await pumpApp(tester, wide);
    final settings = tester
        .element(find.byKey(deskMenuKey))
        .read<SettingsProvider>();
    const colour = Color(0xFF64B5F6);
    await tester.runAsync(
      () => settings.update(
        look: Look.defaults
            .copyWith(fillSelectedTabIcons: false)
            .withColour(Surface.selectedTabIcons, Brightness.dark, colour),
      ),
    );
    await tester.pumpAndSettle();

    void expectGlyphs(Key nav, {required bool calendarActive}) {
      final navigation = find.byKey(nav);
      final tasks = find.descendant(
        of: navigation,
        matching: find.byType(TasksGlyph),
      );
      final calendar = find.descendant(
        of: navigation,
        matching: find.byType(CalendarGlyph),
      );
      final idle = AppTheme.of(tester.element(navigation)).muted;
      final taskIcon = tester.widget<TasksGlyph>(tasks);
      final calendarIcon = tester.widget<CalendarGlyph>(calendar);
      expect(taskIcon.selected, isFalse);
      expect(calendarIcon.selected, isFalse);
      expect(taskIcon.color, calendarActive ? idle : colour);
      expect(calendarIcon.color, calendarActive ? colour : idle);
    }

    await openMenu(tester);
    expectGlyphs(deskSidebarKey, calendarActive: false);
    await closeMenu(tester);
    await show(tester, 'Calendar');
    await openMenu(tester);
    expectGlyphs(deskSidebarKey, calendarActive: true);
    await closeMenu(tester);

    tester.view.physicalSize = const Size(480, 800);
    await tester.pumpAndSettle();
    expectGlyphs(tabBarKey, calendarActive: true);
    await tester.tap(
      find.descendant(of: find.byKey(tabBarKey), matching: find.text('Tasks')),
    );
    await tester.pumpAndSettle();
    expectGlyphs(tabBarKey, calendarActive: false);
    await drain(tester);
  }, variant: linux);

  testWidgets('a phone as wide as a desk is still a phone', (tester) async {
    await pumpApp(tester, wide);
    expect(find.byKey(deskSidebarKey), findsNothing);
    expect(find.byKey(tabBarKey), findsOneWidget);
    await drain(tester);
  });

  void expectNavigationIcon(
    WidgetTester tester,
    Key key,
    Finder glyph,
    Color color,
    bool selected,
  ) {
    final palette = AppTheme.of(tester.element(glyph));
    if (key == tabBarKey) {
      expect(tester.getSize(glyph), const Size.square(26));
      expect(color, selected ? const Color(0xFF35A7F6) : palette.muted);
    } else {
      expect(tester.getSize(glyph), const Size.square(24));
      expect(color, selected ? palette.text : palette.muted);
    }
  }

  // Sum coverage across a horizontal stroke, including antialiased edges.
  void expectStrokeWidth(ByteData pixels, int scale, {required int top}) {
    var coverage = 0;
    for (var y = top * scale; y < (top + 3) * scale; y++) {
      final index = y * 22 * scale + 11 * scale;
      coverage += pixels.getUint8(index * 4 + 3);
    }
    expect(coverage / (255 * scale), closeTo(navigationStrokeWidth, 0.08));
  }

  testWidgets('Tasks fills only the top card when selected', (tester) async {
    await pumpApp(tester, wide);

    Finder inNavigation(Key key, Finder matching) =>
        find.descendant(of: find.byKey(key), matching: matching);

    Future<void> expectCards(Key key, {required bool selected}) async {
      final glyph = inNavigation(key, find.byType(TasksGlyph));
      const size = Size.square(22);
      expectNavigationIcon(
        tester,
        key,
        glyph,
        tester.widget<TasksGlyph>(glyph).color,
        selected,
      );
      final painter = tester
          .widget<CustomPaint>(
            find.descendant(of: glyph, matching: find.byType(CustomPaint)),
          )
          .painter!;
      final opacity = await tester.runAsync(() async {
        const ratio = 4;
        const width = 22 * ratio;
        final recorder = ui.PictureRecorder();
        painter.paint(Canvas(recorder)..scale(ratio.toDouble()), size);
        final picture = recorder.endRecording();
        final image = await picture.toImage(width, width);
        picture.dispose();
        final bytes = (await image.toByteData())!;
        image.dispose();

        int alpha(double x, double y) => bytes.getUint8(
          ((y * ratio).round() * width + (x * ratio).round()) * 4 + 3,
        );
        expectStrokeWidth(bytes, ratio, top: 16);
        return (
          outline: alpha(11, 4.5),
          face: alpha(11, 9),
          gap: alpha(11, 16),
          lowerEdge: alpha(11, 17.5),
          pastEnd: alpha(2.5, 13.25),
        );
      });
      expect(opacity, (
        outline: 255,
        face: selected ? 255 : 0,
        gap: 0,
        lowerEdge: 255,
        pastEnd: 0,
      ));
    }

    await openMenu(tester);
    await expectCards(deskSidebarKey, selected: true);
    await closeMenu(tester);
    await show(tester, 'Calendar');
    await openMenu(tester);
    await expectCards(deskSidebarKey, selected: false);
    await closeMenu(tester);

    tester.view.physicalSize = const Size(390, 800);
    await tester.pumpAndSettle();
    await expectCards(tabBarKey, selected: false);
    await tester.tap(inNavigation(tabBarKey, find.text('Tasks')));
    await tester.pumpAndSettle();
    await expectCards(tabBarKey, selected: true);
    await drain(tester);
  }, variant: linux);

  testWidgets('Calendar fills its page around two lines when selected', (
    tester,
  ) async {
    await pumpApp(tester, wide);

    Finder inNavigation(Key key, Finder matching) =>
        find.descendant(of: find.byKey(key), matching: matching);

    Future<void> expectCalendar(Key key, {required bool selected}) async {
      final glyph = inNavigation(key, find.byType(CalendarGlyph));
      const size = Size.square(22);
      expectNavigationIcon(
        tester,
        key,
        glyph,
        tester.widget<CalendarGlyph>(glyph).color,
        selected,
      );
      final painter = tester
          .widget<CustomPaint>(
            find.descendant(of: glyph, matching: find.byType(CustomPaint)),
          )
          .painter!;
      await tester.runAsync(() async {
        const ratio = 4;
        const width = 22 * ratio;
        final recorder = ui.PictureRecorder();
        painter.paint(Canvas(recorder)..scale(ratio.toDouble()), size);
        final picture = recorder.endRecording();
        final image = await picture.toImage(width, width);
        picture.dispose();
        final bytes = (await image.toByteData())!;
        image.dispose();

        int alpha(int x, int y) =>
            bytes.getUint8(((y * ratio) * width + x * ratio) * 4 + 3);

        if (!selected) expectStrokeWidth(bytes, ratio, top: 3);
        expect(alpha(6, 3), 255);
        expect(alpha(11, 6), 0);
        final page = selected ? 255 : 0;
        final line = selected ? 0 : 255;
        expect(alpha(9, 12), line);
        expect(alpha(14, 12), line);
        expect(alpha(9, 14), page);
        expect(alpha(9, 15), line);
        expect(alpha(14, 15), page);
      });
    }

    await openMenu(tester);
    await expectCalendar(deskSidebarKey, selected: false);
    await closeMenu(tester);
    await show(tester, 'Calendar');
    await openMenu(tester);
    await expectCalendar(deskSidebarKey, selected: true);
    await closeMenu(tester);

    tester.view.physicalSize = const Size(390, 800);
    await tester.pumpAndSettle();
    await expectCalendar(tabBarKey, selected: true);
    await tester.tap(inNavigation(tabBarKey, find.text('Tasks')));
    await tester.pumpAndSettle();
    await expectCalendar(tabBarKey, selected: false);
    await drain(tester);
  }, variant: linux);

  testWidgets('Vault fills the padlock around its keyhole when selected', (
    tester,
  ) async {
    await pumpApp(tester, wide, withVault: true);

    Finder inNavigation(Key key, Finder matching) =>
        find.descendant(of: find.byKey(key), matching: matching);

    Future<void> expectPadlock(Key key, {required bool selected}) async {
      final glyph = inNavigation(key, find.byType(VaultGlyph));
      expectNavigationIcon(
        tester,
        key,
        glyph,
        tester.widget<VaultGlyph>(glyph).color,
        selected,
      );
      final painter = tester
          .widget<CustomPaint>(
            find.descendant(of: glyph, matching: find.byType(CustomPaint)),
          )
          .painter!;
      final opacity = await tester.runAsync(() async {
        const ratio = 4;
        const size = 22 * ratio;
        final recorder = ui.PictureRecorder();
        painter.paint(
          Canvas(recorder)..scale(ratio.toDouble()),
          const Size.square(22),
        );
        final picture = recorder.endRecording();
        final image = await picture.toImage(size, size);
        picture.dispose();
        final bytes = (await image.toByteData())!;
        image.dispose();
        int alpha(double x, double y) => bytes.getUint8(
          ((y * ratio).round() * size + (x * ratio).round()) * 4 + 3,
        );
        expectStrokeWidth(bytes, ratio, top: 1);
        // The crest extends beyond the old dome, but the shoulder curves in.
        expect(alpha(9, 2.5), 255);
        expect(alpha(7, 3), 0);
        return (
          shackle: alpha(11, 3),
          gap: alpha(11, 6),
          body: alpha(7, 14),
          keyhole: alpha(11, 13),
          stem: alpha(11, 16),
        );
      });
      expect(
        opacity,
        selected
            ? (shackle: 255, gap: 0, body: 255, keyhole: 0, stem: 0)
            : (shackle: 255, gap: 0, body: 0, keyhole: 255, stem: 255),
      );
    }

    await openMenu(tester);
    await expectPadlock(deskSidebarKey, selected: false);
    await closeMenu(tester);
    await show(tester, 'Vault');
    await openMenu(tester);
    await expectPadlock(deskSidebarKey, selected: true);
    await closeMenu(tester);

    tester.view.physicalSize = const Size(390, 800);
    await tester.pumpAndSettle();
    await expectPadlock(tabBarKey, selected: true);
    await tester.tap(inNavigation(tabBarKey, find.text('Tasks')));
    await tester.pumpAndSettle();
    await expectPadlock(tabBarKey, selected: false);
    await drain(tester);
  }, variant: linux);

  testWidgets('Settings fills the gear when selected in both layouts', (
    tester,
  ) async {
    await pumpApp(tester, wide);

    Finder inNavigation(Key key, Finder matching) =>
        find.descendant(of: find.byKey(key), matching: matching);

    Future<void> expectGear(Key key, {required bool selected}) async {
      final gear = inNavigation(key, find.byType(SettingsGlyph));
      expect(gear, findsOneWidget);
      const size = Size.square(22);
      expectNavigationIcon(
        tester,
        key,
        gear,
        tester.widget<SettingsGlyph>(gear).color,
        selected,
      );
      final paint = tester.widget<CustomPaint>(
        find.descendant(of: gear, matching: find.byType(CustomPaint)),
      );
      await tester.runAsync(() async {
        const scale = 4;
        const width = 22 * scale;
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder)..scale(scale.toDouble());
        paint.painter!.paint(canvas, size);
        final picture = recorder.endRecording();
        final image = await picture.toImage(width, width);
        picture.dispose();
        final pixels = (await image.toByteData())!;
        image.dispose();

        int alphaAt(double x, double y) {
          final index = (y * scale).floor() * width + (x * scale).floor();
          return pixels.getUint8(index * 4 + 3);
        }

        if (!selected) expectStrokeWidth(pixels, scale, top: 1);
        expect(alphaAt(11, 6), selected ? 255 : 0);
        expect(alphaAt(11, 11), 0);
        // The cutout follows the middle of the unselected ring's stroke.
        expect(alphaAt(13.75, 11), selected ? 0 : 255);
        expect(alphaAt(14.5, 11), 255);
      });
    }

    await openMenu(tester);
    await expectGear(deskSidebarKey, selected: false);
    await closeMenu(tester);
    await show(tester, 'Settings');
    await openMenu(tester);
    await expectGear(deskSidebarKey, selected: true);
    await closeMenu(tester);

    tester.view.physicalSize = const Size(390, 800);
    await tester.pumpAndSettle();
    await expectGear(tabBarKey, selected: true);
    await tester.tap(inNavigation(tabBarKey, find.text('Tasks')));
    await tester.pumpAndSettle();
    await expectGear(tabBarKey, selected: false);
    await drain(tester);
  }, variant: linux);

  testWidgets('Tasks returns to the last visible task view', (tester) async {
    await pumpApp(tester, wide);
    bool selected(Finder label) => tester
        .widgetList<Semantics>(
          find.ancestor(of: label, matching: find.byType(Semantics)),
        )
        .any((widget) => widget.properties.selected == true);

    await openMenu(tester);
    expect(inSidebar('Board'), findsNothing);
    expect(selected(inSidebar('Tasks')), isTrue);
    await closeMenu(tester);
    expect(selected(inTaskTitles('Schedule')), isTrue);

    // Ctrl+3 still opens Board while the rail stays on Tasks.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(selected(inTaskTitles('Board')), isTrue);
    expect(selected(inTaskTitles('Schedule')), isFalse);

    await show(tester, 'Calendar');
    await openMenu(tester);
    expect(selected(inSidebar('Calendar')), isTrue);
    expect(selected(inSidebar('Tasks')), isFalse);
    await closeMenu(tester);
    await show(tester, 'Tasks');
    await openMenu(tester);
    expect(selected(inSidebar('Tasks')), isTrue);
    await closeMenu(tester);
    expect(selected(inTaskTitles('Board')), isTrue);

    await show(tester, 'Calendar');
    final settings = tester
        .element(find.byKey(deskMenuKey))
        .read<SettingsProvider>();
    await tester.runAsync(
      () => settings.update(hiddenScreens: {AppScreen.board}),
    );
    await tester.pumpAndSettle();
    await show(tester, 'Tasks');
    expect(inTaskTitles('Board'), findsNothing);
    expect(selected(inTaskTitles('Schedule')), isTrue);

    await show(tester, 'Calendar');
    await tester.runAsync(
      () => settings.update(
        hiddenScreens: {AppScreen.schedule, AppScreen.board, AppScreen.done},
      ),
    );
    await tester.pumpAndSettle();
    await openMenu(tester);
    expect(inSidebar('Tasks'), findsNothing);
    await closeMenu(tester);
    expect(find.text('Work').hitTestable(), findsOneWidget);
    await drain(tester);
  }, variant: linux);

  testWidgets(
    'Ctrl+6 opens Settings and the retired seventh shortcut is inert',
    (tester) async {
      await pumpApp(tester, wide);
      for (final digit in [
        LogicalKeyboardKey.digit6,
        LogicalKeyboardKey.digit7,
      ]) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(digit);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.text('Appearance').hitTestable(), findsOneWidget);
      }
      await drain(tester);
    },
    variant: linux,
  );

  testWidgets('the keyboard opens the menu and selects Calendar', (
    tester,
  ) async {
    await pumpApp(tester, wide);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(deskSidebarKey), findsOneWidget);
    // Close, Tasks, Calendar.
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(deskSidebarKey), findsNothing);
    expect(find.byKey(monthTitleKey).hitTestable(), findsOneWidget);
    await drain(tester);
  }, variant: linux);

  testWidgets('the menu closes as the selected page slides in', (tester) async {
    await pumpApp(tester, wide);
    await openMenu(tester);
    final sidebar = find.byKey(deskSidebarKey);
    final sidebarStart = tester.getRect(sidebar);
    final calendar = find.byKey(monthTitleKey);
    await tester.tap(inSidebar('Calendar'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final titleDuringSlide = tester.getTopLeft(calendar).dx;
    expect(tester.getRect(sidebar).left, lessThan(sidebarStart.left));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(calendar).dx, lessThan(titleDuringSlide));
    expect(sidebar, findsNothing);
    await drain(tester);
  }, variant: linux);

  testWidgets('a Settings page slides in without tinting its category row', (
    tester,
  ) async {
    const capture = Key('settings capture');
    await pumpApp(tester, wide, capture: capture);
    await show(tester, 'Settings');
    final appearance = find.text('Appearance');
    final category = tester.getRect(appearance);
    final categoryRow = find.widgetWithText(SettingsRow, 'Appearance');
    final row = tester.getRect(categoryRow);
    final point = Offset(row.left + 4, row.center.dy);
    final unselected = await paintedAt(tester, capture, [point]);
    await tester.tap(appearance);
    await tester.pump();
    final heading = appearance.last;
    final start = tester.getTopLeft(heading).dx;
    await tester.pump(const Duration(milliseconds: 60));
    final moving = tester.getTopLeft(heading).dx;
    await tester.pumpAndSettle();
    expect(moving, inExclusiveRange(tester.getTopLeft(heading).dx, start));
    expect(tester.getRect(appearance.first), category);
    expect(await paintedAt(tester, capture, [point]), unselected);
    expect(
      find.ancestor(
        of: categoryRow,
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.selected == true,
        ),
      ),
      findsOneWidget,
    );
    await drain(tester);
  }, variant: linux);

  testWidgets('every screen fits in the narrowest wide window', (tester) async {
    // Overflows fail the run, as on the phones the other screens are
    // pumped at.
    await pumpApp(tester, const Size(Desk.breakpoint, 560), withVault: true);
    expect(find.byKey(deskMenuKey), findsOneWidget);
    for (final screen in ['Calendar', 'Board', 'Done', 'Vault', 'Settings']) {
      await show(tester, screen);
      expect(find.byKey(deskMenuKey).hitTestable(), findsOneWidget);
      expect(find.byKey(deskSidebarKey), findsNothing);
    }
    // And with a form open over each.
    await show(tester, 'Schedule');
    await tester.tap(find.byTooltip('New task').hitTestable());
    await tester.pumpAndSettle();
    expect(find.byKey(deskFormKey), findsOneWidget);
    await openMenu(tester);
    await closeMenu(tester);
    expect(find.byKey(deskFormKey), findsOneWidget);
    await show(tester, 'Calendar');
    // At the breakpoint the form covers parts of the content. The
    // task-view shortcuts still work while the form is open.
    for (final (key, title) in [
      (LogicalKeyboardKey.digit3, 'Board'),
      (LogicalKeyboardKey.digit4, 'Done'),
    ]) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      final heading = tester.widget<Text>(
        find.byKey(const Key('screen-title')),
      );
      expect(heading.data, title);
      expect(find.byKey(deskFormKey), findsOneWidget);
    }
    await show(tester, 'Settings');
    await drain(tester);
  }, variant: linux);

  testWidgets('a task opens in a panel, beside the list it came from', (
    tester,
  ) async {
    await pumpApp(tester, wide);
    final before = tester.getRect(cardOf('Ship'));
    await tester.tap(find.text('Ship'));
    await tester.pumpAndSettle();

    final form = tester.getRect(find.byKey(deskFormKey));
    expect(form.right, wide.width);
    expect(form.width, Desk.side);
    expect(form.height, wide.height);
    // No page was pushed: the list is still there, moved over for it.
    expect(find.byType(TaskEditScreen), findsOneWidget);
    final beside = tester.getRect(cardOf('Ship'));
    expect(beside.right, lessThanOrEqualTo(form.left));
    expect(beside.width, lessThan(before.width));

    // Another task clicked takes the panel over.
    await tester.tap(find.text('Water'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TaskEditScreen>(find.byType(TaskEditScreen)).task?.title,
      'Water',
    );

    // Escape closes it, and the list has its room back.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(deskFormKey), findsNothing);
    expect(tester.getRect(cardOf('Ship')), before);
    await drain(tester);
  }, variant: linux);

  testWidgets('a form with changes in it does not give way', (tester) async {
    await pumpApp(tester, wide);
    await tester.tap(find.text('Ship'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byKey(deskFormKey),
        matching: find.byType(TextFormField).first,
      ),
      'Ship it',
    );
    await tester.pump();
    expect(TaskPanel.instance.dirty, isTrue);

    await tester.tap(find.text('Water'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TaskEditScreen>(find.byType(TaskEditScreen)).task?.title,
      'Ship',
    );
    expect(find.text('Ship it'), findsOneWidget);

    // Escape with the caret in a field only leaves the field; again, and
    // the form goes, as Cancel would have it.
    await tester.tap(find.text('Ship it'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(deskFormKey), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(deskFormKey), findsNothing);
    await drain(tester);
  }, variant: linux);

  testWidgets('the layout is kept while a form is open', (tester) async {
    await pumpApp(tester, wide);
    await tester.tap(find.text('Ship'));
    await tester.pumpAndSettle();

    tester.view.physicalSize = const Size(600, 780);
    await tester.pumpAndSettle();
    expect(find.byKey(deskMenuKey), findsOneWidget);
    expect(find.byKey(deskFormKey), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(deskSidebarKey), findsNothing);
    expect(find.byKey(tabBarKey), findsOneWidget);
    await drain(tester);
  }, variant: linux);

  testWidgets('the month is opened out, with its day down the side', (
    tester,
  ) async {
    await pumpApp(tester, wide);
    await show(tester, 'Calendar');

    final grid = tester.getRect(find.byType(MonthGrid).first);
    final field = tester.getRect(find.byType(QuickAddBar).hitTestable());
    expect(field.left, greaterThanOrEqualTo(grid.right));
    expect(field.width, closeTo(Desk.side, 1));
    // Today's task is written in the month as well as listed beside it.
    expect(find.text('Ship'), findsNWidgets(2));
    // A title clicked in the month opens its task.
    await tester.tap(
      find.descendant(
        of: find.byType(MonthGrid).first,
        matching: find.text('Ship'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<TaskEditScreen>(find.byType(TaskEditScreen)).task?.title,
      'Ship',
    );
    // The form is as wide as the day, and covers it and nothing else.
    expect(tester.getRect(find.byKey(deskFormKey)).left, grid.right);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // The keys move the day, and the month with it.
    final title = find.byKey(const Key('month-title'));
    final month = tester.widget<Text>(title).data;
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(title).data, isNot(month));
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(title).data, month);
    await drain(tester);
  }, variant: linux);

  testWidgets('the board has its three lanes on show', (tester) async {
    await pumpApp(tester, wide);
    await show(tester, 'Board');
    final lanes = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byKey(boardLanesKey),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(lanes.position.maxScrollExtent, 0);
    await drain(tester);
  }, variant: linux);

  testWidgets('what is a sheet on a phone is a dialog here', (tester) async {
    await pumpApp(tester, wide);
    await tester.tap(find.text('Ship'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Due date'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(PickerSheet), findsNothing);
    expect(find.text('Next week'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Next week'), findsNothing);
    // The panel under it is untouched by the Escape that closed the dialog.
    expect(find.byKey(deskFormKey), findsOneWidget);
    await drain(tester);
  }, variant: linux);

  testWidgets('the keys open a new task and search', (tester) async {
    await pumpApp(tester, wide);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    final form = tester.widget<TaskEditScreen>(find.byType(TaskEditScreen));
    expect(form.task, isNull);
    expect(form.initialDate, dayOf(DateTime.now()));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(deskFormKey), findsNothing);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byKey(searchFieldKey), findsOneWidget);
    // Over the screen, not in place of it.
    expect(find.byKey(deskMenuKey), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(searchFieldKey), findsNothing);
    await drain(tester);
  }, variant: linux);

  testWidgets('Ctrl and a click picks a card out, and a right click offers', (
    tester,
  ) async {
    await pumpApp(tester, wide);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(find.text('Ship'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byKey(deskFormKey), findsNothing);
    expect(find.byKey(selectionBarKey).hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(selectionBarKey).hitTestable(), findsNothing);

    await tester.tap(find.text('Ship'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Edit task'), findsOneWidget);
    expect(find.text('Pick day'), findsOneWidget);
    await tester.tap(find.text('Edit task'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TaskEditScreen>(find.byType(TaskEditScreen)).task?.title,
      'Ship',
    );
    await drain(tester);
  }, variant: linux);

  test('a time is read as it is typed', () {
    TimeOfDay at(int h, int m) => TimeOfDay(hour: h, minute: m);
    expect(parseClock('9'), at(9, 0));
    expect(parseClock('930'), at(9, 30));
    expect(parseClock('9:30'), at(9, 30));
    expect(parseClock('21.15'), at(21, 15));
    expect(parseClock('1530'), at(15, 30));
    expect(parseClock('9:30 pm'), at(21, 30));
    expect(parseClock('12am'), at(0, 0));
    expect(parseClock('12 PM'), at(12, 0));
    expect(parseClock('9p'), at(21, 0));
    expect(parseClock('25'), isNull);
    expect(parseClock('9:75'), isNull);
    expect(parseClock('13pm'), isNull);
    expect(parseClock('soon'), isNull);
    expect(parseClock(''), isNull);
  });
}
