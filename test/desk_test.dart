import 'dart:ui' as ui;

import 'package:caldo/main.dart';
import 'package:caldo_worker/models/task.dart' show Attachment;
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/providers/vault_provider.dart';
import 'package:caldo/screens/agent_chat_widgets.dart'
    show ChatFamilyStrip, ChatListRow;
import 'package:caldo/screens/agents_screen.dart'
    show
        ChatProfileScreen,
        ChatScreen,
        NewChatScreen,
        ProjectsScreen,
        agentsDividerKey;
import 'package:caldo/screens/board_screen.dart';
import 'package:caldo/screens/calendar_screen.dart';
import 'package:caldo/screens/desk_shell.dart';
import 'package:caldo/screens/home_screen.dart';
import 'package:caldo/screens/search_screen.dart';
import 'package:caldo/screens/task_edit_screen.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/utils/platform.dart';
import 'package:caldo/widgets/chat_bubbles.dart';
import 'package:caldo/widgets/chat_composer.dart';
import 'package:caldo/widgets/chat_send_surface.dart';
import 'package:caldo/widgets/chat_usage.dart';
import 'package:caldo/widgets/islands.dart';
import 'package:caldo/widgets/navigation_glyphs.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:caldo/widgets/talk_view.dart';
import 'package:caldo/widgets/date_time_pickers.dart';
import 'package:caldo/widgets/desk.dart';
import 'package:caldo/widgets/month_grid.dart';
import 'package:caldo/widgets/quick_add_bar.dart';
import 'package:caldo/widgets/selection.dart';
import 'package:caldo/widgets/settings_glyph.dart';
import 'package:caldo/widgets/settings_panel.dart';
import 'package:caldo/widgets/task_card.dart';
import 'package:caldo/widgets/task_views.dart';
import 'package:caldo_worker/caldo_chat.dart' show ChatUsage;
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

  void expectChatDialog(WidgetTester tester, Finder form) {
    final window = Offset.zero & tester.view.physicalSize;
    final bounds = tester.getRect(form);
    expect(bounds.center, window.center);
    expect(bounds.width, lessThanOrEqualTo(420));
    expect(bounds.height, lessThan(window.height));
    expect(
      find
          .descendant(of: form, matching: find.byType(CloseButton))
          .hitTestable(),
      findsOneWidget,
    );
    expect(find.byKey(deskMenuKey).hitTestable(), findsNothing);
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
        // The crest extends beyond the old dome, but the shoulder curves in.
        expect(alpha(9, 2.25), 255);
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

  testWidgets('Agents fills the terminal around its prompt when selected', (
    tester,
  ) async {
    await pumpApp(tester, wide);

    Finder inNavigation(Key key, Finder matching) =>
        find.descendant(of: find.byKey(key), matching: matching);

    Future<void> expectTerminal(Key key, {required bool selected}) async {
      final glyph = inNavigation(key, find.byType(AgentsGlyph));
      expectNavigationIcon(
        tester,
        key,
        glyph,
        tester.widget<AgentsGlyph>(glyph).color,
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
        return (
          frame: alpha(11, 4.5),
          screen: alpha(13.5, 8),
          cursor: alpha(13.5, 13.4),
        );
      });
      expect(
        opacity,
        selected
            ? (frame: 255, screen: 255, cursor: 0)
            : (frame: 255, screen: 0, cursor: 255),
      );
    }

    await openMenu(tester);
    await expectTerminal(deskSidebarKey, selected: false);
    await closeMenu(tester);
    await show(tester, 'Agents');
    await openMenu(tester);
    await expectTerminal(deskSidebarKey, selected: true);
    await closeMenu(tester);

    tester.view.physicalSize = const Size(390, 800);
    await tester.pumpAndSettle();
    await expectTerminal(tabBarKey, selected: true);
    await tester.tap(inNavigation(tabBarKey, find.text('Tasks')));
    await tester.pumpAndSettle();
    await expectTerminal(tabBarKey, selected: false);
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
    'wide Agents overlays tabs without moving the chat list or open chat',
    (tester) async {
      final now = DateTime.now();
      final agents = Agents.instance
        ..signedInForTest = true
        ..loaded = true
        ..talksForTest = ((id) => TalkFeed.held(id, [
          ChatItem(
            id: 'reply',
            seq: 1,
            kind: 'text',
            body: {'text': 'Reply from $id'},
            at: now,
          ),
          if (id == 'first') ...[
            ChatItem(
              id: 'long',
              seq: 2,
              kind: 'user',
              body: {'text': 'These words reflow as the divider moves.'},
              at: now,
            ),
            ChatItem(
              id: 'photo',
              seq: 3,
              kind: 'user',
              body: {
                'files': [
                  {
                    'key': '$id/split-photo',
                    'name': 'split-photo.png',
                    'mime': 'image/png',
                    'width': 40,
                    'height': 20,
                  },
                ],
              },
              at: now,
            ),
          ],
        ]))
        ..workers = [
          AgentWorker(
            id: 'desk',
            name: 'Desk',
            seenAt: now,
            dirs: const [],
            agents: const [
              AgentKind(
                id: 'codex',
                label: 'Codex',
                files: true,
                subchats: true,
              ),
            ],
          ),
        ]
        ..chats = [
          Chat(
            id: 'first',
            title: 'First chat',
            usage: const ChatUsage(turns: 2),
            agent: 'codex',
            workerId: 'desk',
            state: ChatState.ended,
            inChat: true,
            updatedAt: now,
          ),
          Chat(
            id: 'second',
            title: 'Second chat',
            agent: 'codex',
            workerId: 'desk',
            state: ChatState.ended,
            inChat: true,
            updatedAt: now,
          ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..loaded = false
          ..talksForTest = null
          ..workers = const []
          ..chats = const [];
      });

      const capture = Key('split chat capture');
      const highlight = Color(0xFF365E78);
      addTearDown(() => Look.current = Look.defaults);
      await pumpApp(tester, const Size(Desk.breakpoint, 560), capture: capture);
      await show(tester, 'Agents');
      final sidebar = find.byKey(deskSidebarKey);
      final settings = tester
          .element(find.byKey(deskMenuKey))
          .read<SettingsProvider>();
      await tester.runAsync(
        () => settings.update(
          look: settings.look.withColour(
            Surface.chatSelection,
            Brightness.dark,
            highlight,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final button = tester.getRect(find.byKey(deskMenuKey));
      final all = tester.getRect(find.byTooltip('All projects'));
      expect(button.center.dx, all.center.dx);
      expect(button.bottom, lessThan(all.top));
      await openMenu(tester);
      expect(tester.getRect(sidebar).height, 560);
      expect(
        find.descendant(of: sidebar, matching: find.byType(Text)),
        findsNothing,
      );
      expect(tester.getSize(sidebar).width, 72);
      final selection = find.descendant(
        of: sidebar,
        matching: find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.islandSelection,
        ),
      );
      final tile = tester.getRect(selection);
      expect(tile, tester.getRect(inSidebar('Agents')));
      expect(tile.left, all.left);
      expect(tile.right, all.right);
      expect(tile.size, const Size.square(62));
      expect(
        tester.widget<SurfaceBox>(selection).radius,
        BorderRadius.circular(16),
      );
      for (final tab in ['Tasks', 'Calendar', 'Vault', 'Agents', 'Settings']) {
        expect(inSidebar(tab).hitTestable(), findsOneWidget);
      }
      for (final label in ['Caldo', 'Search', 'Schedule', 'Board', 'Done']) {
        expect(inSidebar(label), findsNothing);
      }

      final close = find.descendant(
        of: sidebar,
        matching: find.byType(CloseButton),
      );
      expect(tester.getCenter(close), button.center);
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(sidebar, findsNothing);

      Finder row(String id) =>
          find.byWidgetPredicate((w) => w is ChatListRow && w.chat.id == id);
      final detail = find.byType(ChatScreen);
      final divider = find.byKey(agentsDividerKey);
      final header = find.byKey(const Key('split-chat-header'));
      final composer = find.byKey(const Key('split-chat-composer'));
      Finder inChat(Finder matching) =>
          find.descendant(of: detail, matching: matching);

      void expectSelected(String id) {
        expect(tester.widget<ChatScreen>(detail).chat, id);
        final route = ModalRoute.of(tester.element(detail))!;
        expect(route.transitionDuration, Duration.zero);
        expect(route.animation?.status, AnimationStatus.completed);
        expect(tester.getRect(detail).left, tester.getRect(divider).right);
      }

      void expectFlushChrome() {
        final pane = tester.getRect(detail);
        final top = tester.getRect(header);
        final bottom = tester.getRect(composer);
        final transcript = tester.getRect(find.byType(TalkView));
        expect(top.topLeft, pane.topLeft);
        expect(bottom.bottomRight, pane.bottomRight);
        expect(top.width, pane.width);
        expect(bottom.width, pane.width);
        expect(transcript.top, top.bottom);
        expect(transcript.bottom, bottom.top);
        expect(inChat(find.byType(Island)), findsNothing);
        expect(inChat(find.byTooltip('Back')), findsNothing);
        expect(tester.widget<TalkOverlap>(find.byType(TalkOverlap)).height, 0);
        expect(inChat(find.byType(ChatComposer)), findsOneWidget);
      }

      expect(detail, findsNothing);
      // Until the first drag the list grows with the window, then stops
      // at a comfortable reading width.
      final compact = tester.getSize(row('first'));
      expect(compact.width, 348);
      expect(compact.height, tester.getSize(row('second')).height);
      tester.view.physicalSize = const Size(1240, 560);
      await tester.pumpAndSettle();
      expect(
        tester.getSize(row('first')).width,
        closeTo((1240 - Desk.sidebar) * 0.38, 1),
      );
      tester.view.physicalSize = const Size(1600, 560);
      await tester.pumpAndSettle();
      expect(tester.getSize(row('first')).width, 544);
      tester.view.physicalSize = const Size(Desk.breakpoint, 560);
      await tester.pumpAndSettle();
      expect(tester.getSize(row('first')), compact);

      await tester.tap(row('first'));
      await tester.pump();
      expectSelected('first');
      expectFlushChrome();
      expect(find.text('Reply from first', findRichText: true), findsOneWidget);
      expect(inChat(find.byType(ChatUsageStrip)), findsOneWidget);
      expect(inChat(find.byTooltip('New subchat')), findsNothing);
      expect(inChat(find.byTooltip('Attach')), findsOneWidget);
      expect(tester.getSize(divider).width, 8);
      expect(
        find.descendant(of: divider, matching: find.byType(VerticalDivider)),
        findsNothing,
      );
      final resizeRegion = find
          .ancestor(of: divider, matching: find.byType(MouseRegion))
          .first;
      expect(
        tester.widget<MouseRegion>(resizeRegion).cursor,
        SystemMouseCursors.resizeColumn,
      );
      await tester.tap(inChat(find.byTooltip('More')));
      await tester.pumpAndSettle();
      expect(find.text('Rename chat'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(inChat(find.byTooltip('Settings')), findsOneWidget);
      await tester.tap(inChat(find.text('First chat')));
      await tester.pumpAndSettle();
      expectChatDialog(tester, find.byType(ChatProfileScreen));
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expectSelected('first');
      expect(find.text('Reply from first', findRichText: true), findsOneWidget);
      expect(tester.widget<ChatListRow>(row('first')).open, isTrue);
      expect(find.byKey(deskMenuKey).hitTestable(), findsOneWidget);
      expect(row('second').hitTestable(), findsOneWidget);
      final projects = find.ancestor(
        of: find.byTooltip('All projects'),
        matching: find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.sidebar,
        ),
      );
      expect(tester.getRect(projects).left, 0);
      final left = tester.getRect(projects).right;
      final right = tester.getRect(detail).left;
      final open = tester.getRect(row('first'));
      expect(open.left, left);
      expect(open.right, right);
      // Sample inside the two gutters the previous layout left unpainted.
      final y = open.bottom - 2;
      expect(
        await paintedAt(tester, capture, [
          Offset(left - 2, y),
          Offset(left + 1, y),
          Offset(right - 1, y),
          Offset(right + 1, y),
        ]),
        [isNot(highlight), highlight, highlight, isNot(highlight)],
      );
      final rail = tester.getRect(projects);
      final conversation = tester.getRect(detail);
      await openMenu(tester);
      expect(tester.getRect(sidebar), rail);
      expect(tester.getRect(detail), conversation);
      expect(tester.getRect(row('first')), open);
      await tester.tapAt(conversation.center);
      await tester.pumpAndSettle();
      expect(sidebar, findsNothing);
      expectSelected('first');
      final initialListWidth = tester.getSize(row('first')).width;
      Finder outgoingSurface(Type widget) => find.descendant(
        of: find.byType(widget),
        matching: find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.bubble,
        ),
      );

      final textBubble = outgoingSurface(OutgoingChatBubble);
      final photoBubble = outgoingSurface(ChatAttachments);
      ({double text, double photo}) messageWidths() {
        final pane = tester.getRect(find.byType(TalkView));
        for (final message in [textBubble, photoBubble]) {
          final bounds = tester.getRect(message);
          expect(bounds.left, closeTo(pane.left + 16, 0.1));
          expect(
            bounds.right,
            lessThanOrEqualTo(pane.left + pane.width / 2 - 16 + 0.1),
          );
        }
        expect(tester.getSize(photoBubble).aspectRatio, closeTo(1.91, 0.001));
        return (
          text: tester.getSize(textBubble).width,
          photo: tester.getSize(photoBubble).width,
        );
      }

      final initialWidths = messageWidths();
      final initialDetailWidth = tester.getSize(detail).width;
      await tester.drag(
        divider,
        const Offset(-140, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(
        tester.getSize(row('first')).width,
        closeTo(240 + Desk.sidebarGap + 8, 1),
      );
      expect(tester.getSize(detail).width, greaterThan(initialDetailWidth));
      final largerWidths = messageWidths();
      expect(largerWidths.text, greaterThan(initialWidths.text));
      expect(largerWidths.photo, greaterThan(initialWidths.photo));
      await tester.drag(
        divider,
        const Offset(210, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(row('first')).width, greaterThan(initialListWidth));
      expect(tester.getSize(detail).width, closeTo(380, 1));
      expectFlushChrome();
      final smallerWidths = messageWidths();
      expect(smallerWidths.text, lessThan(largerWidths.text));
      expect(smallerWidths.photo, closeTo(158, 0.1));
      expect(tester.getRect(projects), rail);
      final listBounds = tester.getRect(row('first'));

      await tester.tap(row('second'));
      await tester.pump();
      expectSelected('second');
      expectFlushChrome();
      expect(
        find.text('Reply from second', findRichText: true),
        findsOneWidget,
      );
      expect(tester.widget<ChatListRow>(row('first')).open, isFalse);
      expect(tester.getRect(row('first')), listBounds);

      await show(tester, 'Calendar');
      expect(detail, findsNothing);
      await show(tester, 'Agents');
      expect(tester.widget<ChatScreen>(detail).chat, 'second');
      expect(tester.getRect(row('first')), listBounds);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Search chats and messages'),
        'First',
      );
      await tester.pumpAndSettle();
      expect(row('first'), findsOneWidget);
      expect(row('second'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(row('second'), findsOneWidget);
      expect(tester.widget<ChatScreen>(detail).chat, 'second');

      await tester.longPress(row('first'));
      await tester.pumpAndSettle();
      expect(tester.widget<ChatListRow>(row('first')).picked, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(tester.widget<ChatListRow>(row('first')).picked, isFalse);
      expect(tester.widget<ChatScreen>(detail).chat, 'second');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(detail, findsNothing);
      expect(row('first').hitTestable(), findsOneWidget);

      await tester.tap(find.byTooltip('New chat'));
      await tester.pumpAndSettle();
      expect(find.byType(NewChatScreen), findsOneWidget);
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      final created = tester.widget<ChatScreen>(detail).chat;
      expect(tester.widget<ChatListRow>(row(created)).open, isTrue);
      expect(row('first').hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(detail, findsNothing);

      tester.view.physicalSize = const Size(1700, 560);
      await tester.pumpAndSettle();
      await tester.drag(
        divider,
        const Offset(530, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(row('first')).width, greaterThan(Desk.column));
      await tester.tap(row('first'));
      await tester.pumpAndSettle();
      expectSelected('first');
      Finder rowMaterial(String id) =>
          find.descendant(of: row(id), matching: find.byType(Material)).first;
      final active = tester.getRect(rowMaterial('first'));
      expect(active.left, tester.getRect(projects).right);
      expect(active.right, tester.getRect(detail).left);
      expect(tester.widget<Material>(rowMaterial('first')).color, highlight);
      expect(
        tester.widget<Material>(rowMaterial('second')).color,
        Colors.transparent,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      tester.view.physicalSize = const Size(740, 560);
      await tester.pumpAndSettle();
      expect(sidebar, findsNothing);
      expect(divider, findsNothing);
      expect(find.byKey(tabBarKey).hitTestable(), findsOneWidget);
      await tester.tap(row('first'));
      await tester.pumpAndSettle();
      expect(tester.widget<ChatScreen>(detail).chat, 'first');
      expect(row('second').hitTestable(), findsNothing);
      expect(header, findsNothing);
      expect(composer, findsNothing);
      expect(
        find.byKey(const Key('split-chat-transcript-ground')),
        findsNothing,
      );
      expect(inChat(find.byTooltip('Back')), findsOneWidget);
      expect(inChat(find.byType(Island)), findsWidgets);
      await drain(tester);
    },
    variant: linux,
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'wide chat bars match the list on custom ${brightness.name} Screens',
      (tester) async {
        final now = DateTime.now();
        final agents = Agents.instance
          ..signedInForTest = true
          ..loaded = true
          ..workers = [
            AgentWorker(
              id: 'desk',
              name: 'Desk',
              seenAt: now,
              dirs: const [],
              agents: const [
                AgentKind(id: 'codex', label: 'Codex', files: true),
              ],
            ),
          ]
          ..chats = [
            Chat(
              id: 'working-chat-${brightness.name}',
              title: 'Working chat',
              agent: 'codex',
              workerId: 'desk',
              state: ChatState.idle,
              inChat: true,
              updatedAt: now,
              usage: const ChatUsage(context: 20000, window: 100000),
            ),
          ]
          ..talksForTest = ((id) => TalkFeed.held(id, const [
            ChatItem(
              id: 'm1',
              seq: 1,
              kind: 'text',
              body: {'text': 'Sample reply'},
            ),
          ]));
        addTearDown(() {
          agents
            ..signedInForTest = null
            ..loaded = false
            ..workers = const []
            ..chats = const []
            ..talksForTest = null;
        });

        final original = Look.current;
        addTearDown(() => Look.current = original);
        final capture = UniqueKey();
        final look = Look.defaults
            .withEffects(Surface.ground, [Effect(EffectKind.noise)])
            .withColour(
              Surface.ground,
              brightness,
              brightness == Brightness.dark
                  ? const Color(0x80335373)
                  : const Color(0x80AFD9F0),
            )
            .withColour(Surface.chatIslands, brightness, Colors.orange)
            .withColour(Surface.messageBar, brightness, Colors.purple);
        Look.current = look;
        final accent = AppAccent.presets.first;
        await pumpApp(
          tester,
          // Put the split on a whole pixel for the grain comparison.
          Size(Desk.sidebar + 1200, wide.height),
          capture: capture,
          theme: brightness == Brightness.dark
              ? AppTheme.dark(accent, look: look)
              : AppTheme.light(accent, look: look),
        );
        await show(tester, 'Agents');
        final row = find.widgetWithText(ChatListRow, 'Working chat');
        await tester.tap(row);
        await tester.pumpAndSettle();

        final ground = find.byKey(const Key('split-chat-transcript-ground'));
        expect(tester.getRect(ground), tester.getRect(find.byType(TalkView)));
        final listGround = SurfaceBox.groundColourOf(tester.element(row));
        final conversationGround = Color.alphaBlend(
          tester.widget<ColoredBox>(ground).color,
          SurfaceBox.groundColourOf(tester.element(ground)),
        );
        expect(
          conversationGround.computeLuminance(),
          lessThan(listGround.computeLuminance()),
        );

        final header = find.byKey(const Key('split-chat-header'));
        final composer = find.byKey(const Key('split-chat-composer'));
        // Compare bare strips at the same local coordinates in each pane.
        // A flat cover matches the base colour but loses the grain.
        for (final bar in [header, composer]) {
          final top = tester.getTopLeft(bar);
          final pixels = (await paintedAt(tester, capture, [
            for (final x in [tester.getTopLeft(row).dx, top.dx])
              for (var y = 2; y < 34; y++) Offset(x + 3, top.dy + y),
          ]))!;
          final list = pixels.take(32);
          if (Effects.shaders) expect(list.toSet().length, greaterThan(1));
          expect(pixels.skip(32), orderedEquals(list));
        }
        void expectFlushEdges() {
          expect(tester.getRect(header).bottom, tester.getRect(ground).top);
          expect(tester.getRect(ground).bottom, tester.getRect(composer).top);
        }

        expectFlushEdges();
        final identity = find.ancestor(
          of: find.descendant(of: header, matching: find.text('Working chat')),
          matching: find.byType(InkWell),
        );
        final usage = find.descendant(
          of: find.byType(ChatUsageStrip),
          matching: find.byType(InkWell),
        );
        for (final row in [identity, usage]) {
          expect(tester.widget<InkWell>(row).hoverColor, Colors.transparent);
        }
        await tester.tap(usage);
        await tester.pumpAndSettle();
        expect(find.text('Usage'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        Finder inComposer(Finder child) =>
            find.descendant(of: composer, matching: child);
        final attach = inComposer(find.byTooltip('Attach'));
        final send = inComposer(find.byTooltip('Send now'));
        final sendIcon = inComposer(find.byType(ChatSendGlyph));
        final field = inComposer(find.byType(TextField));
        expect(tester.widget<TextField>(field).style!.fontSize, 14);
        final toolbar = tester.getRect(composer);
        expect(toolbar.height, 48);
        expect(tester.getRect(attach).left, toolbar.left);
        expect(tester.getRect(attach).right, tester.getRect(field).left);
        expect(tester.getRect(send).left, tester.getRect(field).right);
        expect(tester.getRect(send).right, toolbar.right);
        expect(tester.getSize(attach), const Size.square(48));
        expect(tester.getSize(send), const Size.square(48));
        expect(
          inComposer(
            find.byWidgetPredicate(
              (w) => w is SurfaceBox && w.surface == Surface.sendButton,
            ),
          ),
          findsNothing,
        );
        final sendContext = tester.element(sendIcon);
        expect(IconTheme.of(sendContext).color, AppTheme.of(sendContext).muted);

        await tester.enterText(field, 'One line');
        await tester.pumpAndSettle();
        expect(tester.getSize(composer).height, toolbar.height);
        expect(
          IconTheme.of(sendContext).color,
          Theme.of(sendContext).colorScheme.primary,
        );

        await tester.enterText(field, 'One\nTwo\nThree');
        await tester.pumpAndSettle();
        expect(tester.getSize(composer).height, greaterThan(toolbar.height));
        expect(
          inComposer(find.byTooltip('Expand message editor')),
          findsOneWidget,
        );

        final draft = agents.attachmentDraftOf(
          'working-chat-${brightness.name}',
        );
        addTearDown(() => draft.value = const []);
        draft.value = const [
          Attachment(
            file: 'sample/example.txt',
            name: 'example.txt',
            mime: 'text/plain',
          ),
        ];
        await tester.pumpAndSettle();
        expect(
          inComposer(find.widgetWithText(ChatAttachmentChip, 'example.txt')),
          findsOneWidget,
        );
        expectFlushEdges();
        await drain(tester);
      },
      variant: linux,
    );
  }

  testWidgets('the project column filters, scrolls and opens Edit', (
    tester,
  ) async {
    final agents = Agents.instance
      ..signedInForTest = true
      ..loaded = true
      ..projects = [
        const AgentProject(id: '1', name: 'Caldo', colour: '#A894FF'),
        for (var i = 2; i <= 15; i++)
          AgentProject(id: '$i', name: 'Project $i'),
      ]
      ..chats = [
        for (final id in ['1', '2'])
          Chat(
            id: id,
            title: 'Chat $id',
            projectId: id,
            agent: 'codex',
            state: ChatState.ended,
            updatedAt: DateTime.now(),
          ),
      ];
    addTearDown(() {
      agents
        ..signedInForTest = null
        ..loaded = false
        ..projects = const []
        ..chats = const [];
    });
    await pumpApp(tester, const Size(Desk.breakpoint, 560));
    await show(tester, 'Agents');
    expect(find.byType(IslandTab).hitTestable(), findsNothing);
    final selection = find.byWidgetPredicate(
      (w) => w is SurfaceBox && w.surface == Surface.islandSelection,
    );
    void expectSelected(Finder item) {
      final tile = tester.getRect(selection);
      expect(tile, tester.getRect(item));
      expect(tile.left, 5);
      expect(tile.width, 62);
      expect(
        tester.widget<SurfaceBox>(selection).radius,
        BorderRadius.circular(16),
      );
    }

    expectSelected(find.byTooltip('All projects'));
    final project = find.byTooltip('Caldo');
    await tester.tap(project);
    await tester.pumpAndSettle();
    expectSelected(project);
    expect(
      tester
          .widget<Icon>(
            find.descendant(of: project, matching: find.byType(Icon)),
          )
          .color,
      const Color(0xFFA894FF),
    );
    expect(find.widgetWithText(ChatListRow, 'Chat 1'), findsOneWidget);
    expect(find.widgetWithText(ChatListRow, 'Chat 2'), findsNothing);
    final button = tester.getRect(find.byKey(deskMenuKey));
    await tester.drag(project, const Offset(0, -1800));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(deskMenuKey)), button);
    await tester.tap(find.byTooltip('Edit projects…'));
    await tester.pumpAndSettle();
    expect(find.byType(ProjectsScreen), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    tester.view.physicalSize = const Size(480, 800);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Edit projects…'), findsNothing);
    expect(find.widgetWithText(ChatListRow, 'Chat 2'), findsNothing);
    await tester.tap(find.widgetWithText(IslandTab, 'All projects'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ChatListRow, 'Chat 2'), findsOneWidget);
    await drain(tester);
  }, variant: linux);

  testWidgets(
    'the wide Agents scrollbar shows during list interaction and drag',
    (tester) async {
      final now = DateTime.now();
      const project = AgentProject(id: 'single', name: 'Single project');
      final agents = Agents.instance
        ..signedInForTest = true
        ..loaded = true
        ..projects = const [project]
        ..workers = [
          AgentWorker(
            id: 'desk',
            name: 'Desk',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'codex', label: 'Codex')],
          ),
        ]
        ..talksForTest = ((id) => TalkFeed.held(id, [
          for (var i = 0; i < 30; i++)
            ChatItem(
              id: 'm$i',
              seq: i,
              kind: 'text',
              body: {'text': 'Sample reply $i from $id'},
              at: now,
            ),
        ]))
        ..chats = [
          for (var i = 0; i < 48; i++)
            Chat(
              id: 'chat-$i',
              title: 'Chat $i',
              agent: 'codex',
              workerId: 'desk',
              projectId: i == 0 ? project.id : null,
              state: i == 0 ? ChatState.idle : ChatState.ended,
              inChat: true,
              updatedAt: now.subtract(Duration(minutes: i)),
            ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..loaded = false
          ..projects = const []
          ..workers = const []
          ..talksForTest = null
          ..chats = const [];
      });

      await pumpApp(tester, wide);
      await show(tester, 'Agents');
      final scrollbar = find.byType(Scrollbar);
      final list = find.descendant(
        of: scrollbar,
        matching: find.byWidgetPredicate((w) => w is ListView),
      );
      final paint = find.descendant(
        of: scrollbar,
        matching: find.byWidgetPredicate(
          (w) => w is CustomPaint && w.foregroundPainter is ScrollbarPainter,
        ),
      );
      final divider = find.byKey(agentsDividerKey);
      final controller = tester.widget<Scrollbar>(scrollbar).controller!;
      expect(tester.widget<ListView>(list).controller, same(controller));
      expect(controller.positions, hasLength(1));
      expect(controller.position.maxScrollExtent, greaterThan(0));
      expect(tester.getRect(paint).right, tester.getRect(divider).right);
      await tester.tap(find.widgetWithText(ChatListRow, 'Chat 0'));
      await tester.pumpAndSettle();

      final field = find.byType(TextField);
      await tester.tap(field);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(field));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);

      ScrollbarPainter painter() =>
          tester.widget<CustomPaint>(paint).foregroundPainter!
              as ScrollbarPainter;
      Offset thumbTip() => Offset(
        tester.getSize(paint).width -
            painter().crossAxisMargin -
            painter().thickness / 2,
        painter().mainAxisMargin + painter().minLength / 2,
      );
      Future<int?> thumbAlpha() => tester.runAsync(() async {
        final size = tester.getSize(paint);
        final point = thumbTip();
        final recorder = ui.PictureRecorder();
        painter().paint(Canvas(recorder), size);
        final picture = recorder.endRecording();
        final image = await picture.toImage(
          size.width.ceil(),
          size.height.ceil(),
        );
        picture.dispose();
        final bytes = (await image.toByteData())!;
        final stride = image.width;
        image.dispose();
        return bytes.getUint8(
          (point.dy.floor() * stride + point.dx.floor()) * 4 + 3,
        );
      });
      expect(painter().thickness, 4);
      expect(await thumbAlpha(), 0);
      expect(painter().ignorePointer, isTrue);
      await tester.pump(const Duration(seconds: 3));
      expect(await thumbAlpha(), 0);

      await mouse.moveTo(tester.getCenter(list));
      await tester.pumpAndSettle();
      expect(painter().thickness, 4);
      expect(await thumbAlpha(), greaterThanOrEqualTo(150));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(await thumbAlpha(), 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(await thumbAlpha(), greaterThanOrEqualTo(150));

      final rowTitle = find.descendant(
        of: find.widgetWithText(ChatListRow, 'Chat 0'),
        matching: find.text('Chat 0'),
      );
      Focus.of(tester.element(rowTitle)).requestFocus();
      await mouse.moveTo(tester.getCenter(field));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse);
      expect(await thumbAlpha(), greaterThanOrEqualTo(150));
      await tester.tap(field);
      await tester.pumpAndSettle();
      expect(await thumbAlpha(), 0);
      await mouse.moveTo(tester.getCenter(list));
      await tester.pumpAndSettle();

      final conversation = find.descendant(
        of: find.byType(TalkView),
        matching: find.byType(CustomScrollView),
      );
      final transcript = tester
          .widget<CustomScrollView>(conversation)
          .controller!;
      final transcriptOffset = transcript.offset;
      for (final kind in [
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
      ]) {
        final before = controller.offset;
        await tester.sendEventToBinding(
          PointerScrollEvent(
            kind: kind,
            position: tester.getCenter(list),
            scrollDelta: const Offset(0, 100),
          ),
        );
        await tester.pumpAndSettle();
        expect(controller.offset, greaterThan(before));
      }
      expect(transcript.offset, transcriptOffset);
      controller.jumpTo(0);
      await tester.pumpAndSettle();

      expect(painter().thickness, 4);
      expect(painter().radius, const Radius.circular(3));
      expect(
        painter().hitTestOnlyThumbInteractive(
          thumbTip(),
          PointerDeviceKind.mouse,
        ),
        isTrue,
      );

      // Enter just beside the idle thumb. Its slightly wider hovered
      // state reaches the mouse before a drag starts.
      final nearThumb = thumbTip().translate(-3, 0);
      final dragStart = tester.getTopLeft(paint) + nearThumb;
      await mouse.moveTo(dragStart);
      await tester.pumpAndSettle();
      expect(painter().thickness, 6);
      expect(
        painter().hitTestOnlyThumbInteractive(
          nearThumb,
          PointerDeviceKind.mouse,
        ),
        isTrue,
      );
      final split = tester.getRect(divider);
      await mouse.down(dragStart);
      await mouse.moveBy(const Offset(0, 150));
      await mouse.moveBy(const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(painter().thickness, 6);
      expect(painter().color.a, greaterThan(0));
      expect(painter().ignorePointer, isFalse);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(painter().thickness, 4);
      expect(painter().color.a, 0);
      expect(painter().ignorePointer, isTrue);
      expect(controller.offset, greaterThan(400));
      expect(tester.getRect(divider), split);
      expect(transcript.offset, transcriptOffset);

      final listOffset = controller.offset;
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(conversation),
          scrollDelta: const Offset(0, -100),
        ),
      );
      await tester.pumpAndSettle();
      expect(transcript.offset, lessThan(transcriptOffset));
      expect(controller.offset, listOffset);

      final next = find.byType(ChatListRow).hitTestable().first;
      final id = tester.widget<ChatListRow>(next).chat.id;
      expect(id, isNot('chat-0'));
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(tester.widget<ChatScreen>(find.byType(ChatScreen)).chat, id);
      expect(controller.offset, listOffset);

      await tester.drag(
        divider,
        const Offset(64, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(divider).left, greaterThan(split.left));
      expect(tester.getRect(paint).right, tester.getRect(divider).right);

      await tester.tap(find.byTooltip(project.name));
      await mouse.moveTo(tester.getCenter(list));
      await tester.pumpAndSettle();
      expect(controller.position.maxScrollExtent, 0);
      expect(painter().ignorePointer, isFalse);
      expect(await thumbAlpha(), 0);
      expect(
        painter().hitTestOnlyThumbInteractive(
          thumbTip(),
          PointerDeviceKind.mouse,
        ),
        isFalse,
      );

      await tester.tap(find.byTooltip('All projects'));
      await tester.pumpAndSettle();
      expect(controller.position.maxScrollExtent, greaterThan(0));
      expect(
        painter().hitTestOnlyThumbInteractive(
          thumbTip(),
          PointerDeviceKind.mouse,
        ),
        isTrue,
      );
      await mouse.removePointer();

      tester.view.physicalSize = const Size(740, 560);
      await tester.pumpAndSettle();
      expect(scrollbar, findsNothing);
      expect(find.byType(ChatListRow), findsWidgets);
      await drain(tester);
    },
    variant: linux,
  );

  testWidgets('new chat keeps its chosen model across a Linux resize', (
    tester,
  ) async {
    final agents = Agents.instance
      ..signedInForTest = true
      ..loaded = true
      ..workers = [
        AgentWorker(
          id: 'desk',
          name: 'Desk',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: [
            AgentKind.fromJson({
              'id': 'codex',
              'label': 'Codex',
              'models': ['codex-fast', 'codex-deep'],
              'default_model': 'codex-fast',
              'model_labels': {
                'codex-fast': 'Fast model',
                'codex-deep': 'Deep model',
              },
            }),
          ],
        ),
      ];
    addTearDown(() {
      agents
        ..signedInForTest = null
        ..loaded = false
        ..workers = const [];
    });

    await pumpApp(tester, const Size(Desk.breakpoint, 560));
    await show(tester, 'Agents');
    await tester.tap(find.byTooltip('New chat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Model'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Deep model'));
    await tester.pumpAndSettle();

    final setup = find.byType(NewChatScreen);
    expectChatDialog(tester, setup);
    final model = find.descendant(of: setup, matching: find.text('Deep model'));
    expect(model, findsOneWidget);
    tester.view.physicalSize = const Size(740, 560);
    await tester.pumpAndSettle();
    expect(setup, findsOneWidget);
    expect(model, findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(setup, findsNothing);
    expect(find.byKey(deskSidebarKey), findsNothing);
    expect(find.byKey(tabBarKey).hitTestable(), findsOneWidget);
    await drain(tester);
  }, variant: linux);

  for (final fromProfile in [false, true]) {
    final source = fromProfile ? 'the profile' : 'the chat list menu';
    testWidgets('new subchat from $source keeps its model across a resize', (
      tester,
    ) async {
      final now = DateTime.now();
      final agents = Agents.instance
        ..signedInForTest = true
        ..loaded = true
        ..talksForTest = ((id) => TalkFeed.held(id, const []))
        ..workers = [
          AgentWorker(
            id: 'desk',
            name: 'Desk',
            seenAt: now,
            dirs: const [],
            agents: const [
              AgentKind(
                id: 'codex',
                label: 'Codex',
                models: ['fast', 'deep'],
                modelLabels: {'fast': 'Fast model', 'deep': 'Deep model'},
                defaultModel: 'fast',
                talks: true,
                subchats: true,
              ),
            ],
          ),
        ]
        ..chats = [
          Chat(
            id: 'parent',
            title: 'Parent chat',
            agent: 'codex',
            workerId: 'desk',
            model: 'fast',
            state: ChatState.ended,
            inChat: true,
            updatedAt: now,
          ),
          Chat(
            id: 'child',
            title: 'Child chat',
            parentId: 'parent',
            agent: 'codex',
            workerId: 'desk',
            model: 'fast',
            state: ChatState.ended,
            inChat: true,
            updatedAt: now,
          ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..loaded = false
          ..talksForTest = null
          ..workers = const []
          ..chats = const [];
      });

      await pumpApp(tester, const Size(Desk.breakpoint, 560));
      await show(tester, 'Agents');
      final parentRow = find.widgetWithText(ChatListRow, 'Parent chat');
      final childRow = find.widgetWithText(ChatListRow, 'Child chat');
      final detail = find.byType(ChatScreen);
      await tester.tap(parentRow);
      await tester.pumpAndSettle();
      if (fromProfile) {
        final chatSettings = find.descendant(
          of: detail,
          matching: find.byTooltip('Settings'),
        );
        await tester.tap(chatSettings);
        await tester.pumpAndSettle();
        final profile = find.byType(ChatProfileScreen);
        final child = find.descendant(of: profile, matching: childRow);
        await tester.scrollUntilVisible(
          child,
          300,
          scrollable: find
              .descendant(of: profile, matching: find.byType(Scrollable))
              .first,
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(child);
        await tester.pumpAndSettle();
        await tester.tap(child);
        await tester.pumpAndSettle();
        expect(profile, findsNothing);
        expect(tester.widget<ChatScreen>(detail).chat, 'child');
        expect(parentRow.hitTestable(), findsOneWidget);
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(tester.widget<ChatScreen>(detail).chat, 'parent');

        await tester.tap(chatSettings);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Subchat'));
      } else {
        expect(childRow.hitTestable(), findsOneWidget);
        expect(find.byType(ChatFamilyStrip), findsNothing);
        expect(find.byTooltip('New subchat'), findsNothing);
        await tester.tap(childRow);
        await tester.pumpAndSettle();
        expect(tester.widget<ChatScreen>(detail).chat, 'child');
        expect(find.byType(ChatFamilyStrip), findsNothing);

        await tester.longPress(parentRow, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(tester.widget<ChatListRow>(parentRow).picked, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        await tester.tap(
          parentRow,
          buttons: kSecondaryMouseButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(tester.widget<ChatListRow>(parentRow).picking, isFalse);
        expect(tester.widget<ChatScreen>(detail).chat, 'child');
        await tester.tap(find.text('New subchat'));
      }
      await tester.pumpAndSettle();

      final setup = find.byType(NewChatScreen);
      expectChatDialog(tester, setup);
      expect(tester.widget<NewChatScreen>(setup).parent, 'parent');
      await tester.tap(find.text('Model'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deep model'));
      await tester.pumpAndSettle();
      final model = find.descendant(
        of: setup,
        matching: find.text('Deep model'),
      );
      expect(model, findsOneWidget);

      tester.view.physicalSize = const Size(740, 560);
      await tester.pumpAndSettle();
      expect(setup, findsOneWidget);
      expect(model, findsOneWidget);

      if (!fromProfile) {
        tester.view.physicalSize = const Size(Desk.breakpoint, 560);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(setup, findsNothing);
      final created = agents.chat(tester.widget<ChatScreen>(detail).chat);
      expect(created?.parentId, 'parent');
      expect(created?.model, 'deep');

      final back = find.descendant(
        of: detail,
        matching: find.byTooltip('Back'),
      );
      expect(back, fromProfile ? findsOneWidget : findsNothing);
      expect(
        find.byType(ChatFamilyStrip),
        fromProfile ? findsOneWidget : findsNothing,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(detail, findsNothing);
      if (fromProfile) {
        expect(find.byKey(tabBarKey).hitTestable(), findsOneWidget);
      } else {
        expect(find.byKey(deskMenuKey).hitTestable(), findsOneWidget);
        expect(parentRow.hitTestable(), findsOneWidget);
      }
      await drain(tester);
    }, variant: linux);
  }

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
    for (final screen in [
      'Calendar',
      'Board',
      'Done',
      'Vault',
      'Agents',
      'Settings',
    ]) {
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
