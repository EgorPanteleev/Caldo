import 'dart:ui' show ImageFilter;

import 'package:caldo/db/database.dart';
import 'package:caldo/models/task.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/screens/calendar_screen.dart';
import 'package:caldo/screens/home_screen.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/look_preset.dart';
import 'package:caldo/widgets/reorderable_task_list.dart';
import 'package:caldo/widgets/scroll_glass.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_db.dart';

/// What a frame of a tab asks of the GPU beyond drawing it: the blurs,
/// each reading a copy of the screen drawn so far, and the layers drawn
/// aside and laid back — at less than full opacity, masked, filtered. On
/// a phone those, not the drawing, held Schedule to 110 frames a second
/// and the calendar to 50.
class _Cost {
  final backdrops = <BackdropFilterLayer>[];
  final samples = <GlassLayer>[];
  int cachedRows = 0;
  final offscreen = <Layer>[];

  void add(Layer layer) {
    switch (layer) {
      case GlassPixels(image: != null):
        cachedRows++;
      case GlassLayer():
        samples.add(layer);
      case BackdropFilterLayer():
        backdrops.add(layer);
      case OpacityLayer(:final alpha?) when alpha < 255 && alpha > 0:
        offscreen.add(layer);
      case ShaderMaskLayer() || ColorFilterLayer() || ImageFilterLayer():
        offscreen.add(layer);
      case ClipRRectLayer(clipBehavior: Clip.antiAliasWithSaveLayer) ||
          ClipPathLayer(clipBehavior: Clip.antiAliasWithSaveLayer) ||
          ClipRectLayer(clipBehavior: Clip.antiAliasWithSaveLayer):
        offscreen.add(layer);
      default:
    }
    // A layer faded all the way out is not drawn, nor anything in it.
    if (layer is OpacityLayer && layer.alpha == 0) return;
    if (layer is ContainerLayer) {
      for (var c = layer.firstChild; c != null; c = c.nextSibling) {
        add(c);
      }
    }
  }
}

_Cost _costOf(WidgetTester tester) {
  final cost = _Cost();
  for (final view in tester.binding.renderViews) {
    cost.add(view.debugLayer!);
  }
  return cost;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initTestDatabase);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await resetTestDatabase();
  });

  tearDown(() => Look.current = Look.defaults);

  Future<void> drain(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }
  }

  Future<SettingsProvider> pumpHome(
    WidgetTester tester, {
    double density = 2.8125,
    bool busyDay = false,
  }) async {
    // The phone it was measured on, in points.
    tester.view.physicalSize = const Size(384, 832) * density;
    tester.view.devicePixelRatio = density;
    addTearDown(tester.view.reset);
    late TaskProvider provider;
    await tester.runAsync(() async {
      provider = await seedProvider();
      final today = dayOf(DateTime.now());
      for (var i = 0; i < 40; i++) {
        await AppDatabase.instance.insert(
          Task(
            listId: provider.lists.first.id!,
            title: 'Task $i',
            dueAt: today
                .add(Duration(days: busyDay ? 0 : i % 10, hours: 8 + i % 9))
                .millisecondsSinceEpoch,
            hasTime: !busyDay && i.isEven,
            createdAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
      }
      await provider.loadTasks();
    });
    final settings = SettingsProvider();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TaskProvider>.value(value: provider),
          ChangeNotifierProvider.value(value: settings),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: const HomeScreen(),
        ),
      ),
    );
    // The first reads in, and what they bring in brought in.
    await drain(tester);
    await tester.pump(const Duration(seconds: 1));
    return settings;
  }

  /// The tab's cost mid-scroll and once it has come to rest.
  Future<List<_Cost>> scrolled(WidgetTester tester) async {
    final gesture = await tester.startGesture(const Offset(190, 600));
    for (var i = 0; i < 5; i++) {
      await gesture.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    final moving = _costOf(tester);
    await gesture.up();
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    return [moving, _costOf(tester)];
  }

  Future<void> open(
    WidgetTester tester,
    String label, {
    bool tab = true,
  }) async {
    await tester.tap(tab ? find.text(label).last : find.text(label).first);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('only the Settings header blurs by default', (tester) async {
    await pumpHome(tester);
    final costs = <String, List<_Cost>>{};
    costs['Schedule'] = await scrolled(tester);
    await open(tester, 'Calendar');
    costs['Calendar'] = await scrolled(tester);
    await open(tester, 'Tasks');
    await open(tester, 'Board', tab: false);
    costs['Board'] = await scrolled(tester);
    await open(tester, 'Done', tab: false);
    costs['Done'] = await scrolled(tester);
    await open(tester, 'Vault');
    costs['Vault'] = await scrolled(tester);
    await open(tester, 'Settings');
    final list = Scrollable.of(tester.element(find.text('Screens'))).position;
    final resting = _costOf(tester);
    final settings = await scrolled(tester);
    list.jumpTo(list.minScrollExtent);
    await tester.pumpAndSettle();
    final returned = _costOf(tester);
    // The pinned gradient shares a single backdrop, even on the fallback.
    for (final frame in [resting, ...settings, returned]) {
      expect(frame.backdrops, hasLength(inInclusiveRange(1, 6)));
      final keys = {for (final layer in frame.backdrops) layer.backdropKey};
      expect(keys, hasLength(1));
      expect(keys.single, isNotNull);
    }
    expect(settings.last.offscreen, isEmpty);
    expect(resting.offscreen, isEmpty);
    expect(returned.offscreen, isEmpty);

    for (final MapEntry(key: tab, value: [moving, still]) in costs.entries) {
      expect(moving.backdrops, isEmpty, reason: tab);
      expect(still.backdrops, isEmpty, reason: tab);
      expect(still.offscreen, isEmpty, reason: tab);
    }
    await drain(tester);
  });

  testWidgets('every glass in the shell reads one copy of the screen', (
    tester,
  ) async {
    // Set before the shell is built, as a look read at start is.
    Look.current = Look.defaults
        .withEffects(Surface.head, [Effect(EffectKind.blur)])
        .withEffects(Surface.bar, [Effect(EffectKind.blur)]);
    // A lower density uses the shared native backdrop.
    await pumpHome(tester, density: 1.5);
    final [_, still] = await scrolled(tester);
    // The head's and the bar's and the plus's.
    expect(still.backdrops.length, greaterThanOrEqualTo(3));
    final keys = {for (final b in still.backdrops) b.backdropKey};
    expect(keys, hasLength(1));
    expect(keys.single, isNotNull);
    // Never all the same filter, which Impeller runs over the whole copy
    // once for them all ([Effects.apart]).
    final filters = {for (final b in still.backdrops) b.filter};
    expect(filters.length, still.backdrops.length);
    await drain(tester);
  });

  testWidgets('glass days share one backdrop apart from the shell', (
    tester,
  ) async {
    final blur = Effect(EffectKind.blur);
    Look.current = Look.defaults
        .withEffects(Surface.panel, [blur])
        .withColour(Surface.panel, Brightness.dark, const Color(0x80202020))
        .withEffects(Surface.bar, [blur]);
    await pumpHome(tester);
    final bar = tester
        .widget<BackdropFilter>(
          find.descendant(
            of: find.byKey(tabBarKey),
            matching: find.byType(BackdropFilter),
          ),
        )
        .backdropGroupKey;
    expect(bar, isNotNull);
    for (final frame in await scrolled(tester)) {
      final days = frame.backdrops.where((b) => b.backdropKey != bar);
      expect(days.length, greaterThan(1));
      expect(days.first.backdropKey, isNotNull);
      expect(days.map((b) => b.backdropKey).toSet(), hasLength(1));
    }
    await drain(tester);
  });

  testWidgets('Midnight Glass scrolls under plain shell blurs', (tester) async {
    final look = Look.current = LookPreset.builtIn
        .singleWhere((preset) => preset.name == 'Midnight Glass')
        .look;
    await pumpHome(tester);
    final ratio = tester.view.devicePixelRatio;
    final head = look.effectsOf(Surface.head).last.withValue('brightness', 1.0);
    final bar = look.effectsOf(Surface.bar).last.withValue('brightness', 1.0);
    final [_, still] = await scrolled(tester);
    expect(still.backdrops, isEmpty);
    expect(still.samples.length, greaterThanOrEqualTo(3));
    expect(still.samples.every((layer) => layer.sampled), isTrue);
    final filters = still.samples.expand((layer) => layer.fallback);
    ImageFilter gaussian(Effect blur, double share) =>
        Effects.stages([blur], ratio: ratio, blurShare: share).single;
    expect(filters, contains(gaussian(head, Effects.headApart)));
    expect(filters, contains(gaussian(bar, Effects.plusApart)));
    final tabs = {for (var i = 0; i < 8; i++) gaussian(bar, Effects.apart(i))};
    expect(filters.any(tabs.contains), isTrue);
    await drain(tester);
  });

  testWidgets('the glass tab bar paints before the fading plus', (
    tester,
  ) async {
    Look.current = Look.defaults.withEffects(Surface.bar, [
      Effect(EffectKind.blur),
    ]);
    await pumpHome(tester);
    final tab = find.descendant(
      of: find.byKey(tabBarKey),
      matching: find.text('Settings'),
    );
    await tester.tap(tab);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final cost = _costOf(tester);
    final [...head, bar, plus] = cost.backdrops;
    expect(head, hasLength(inInclusiveRange(1, 6)));
    final keys = {for (final layer in head) layer.backdropKey};
    expect(keys, hasLength(1));
    expect(keys.single, isNotNull);
    expect(keys.single, isNot(bar.backdropKey));
    expect(bar.backdropKey, isNotNull);
    expect(plus.backdropKey, bar.backdropKey);
    bool insideFade(Layer layer) {
      for (
        Layer? ancestor = layer.parent;
        ancestor != null;
        ancestor = ancestor.parent
      ) {
        if (cost.offscreen.contains(ancestor)) return true;
      }
      return false;
    }

    expect(insideFade(bar), isFalse);
    expect(insideFade(plus), isTrue);
    await tester.pump(const Duration(seconds: 1));
    await drain(tester);
  });

  Future<void> checkEdge(
    WidgetTester tester,
    Finder list,
    GlassProfile profile,
    double dy,
  ) async {
    final position = tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
        )
        .position;
    final edge = dy > 0 ? position.minScrollExtent : position.maxScrollExtent;
    final gesture = await tester.startGesture(const Offset(190, 400));
    await gesture.moveBy(Offset(0, dy));
    await tester.pump();
    for (final indicator in [
      GlowingOverscrollIndicator,
      StretchingOverscrollIndicator,
    ]) {
      expect(
        find.descendant(of: list, matching: find.byType(indicator)),
        findsNothing,
      );
    }
    final count = profile.strips;
    for (var i = 0; i < 4; i++) {
      await gesture.moveBy(Offset(0, dy));
      await tester.pump(const Duration(milliseconds: 16));
      expect(position.pixels, edge);
      expect(profile.strips, count);
    }
    await gesture.up();
    await tester.pumpAndSettle();
  }

  for (final LookPreset(:name, :look) in [
    LookPreset.darkFrost,
    LookPreset.builtIn.singleWhere((p) => p.name == 'Midnight Glass'),
  ]) {
    testWidgets('$name reuses the scrolling day under Schedule and Calendar', (
      tester,
    ) async {
      final profile = GlassProfile();
      GlassProfile.current = profile;
      addTearDown(() => GlassProfile.current = null);
      Look.current = look;
      await pumpHome(tester, busyDay: true);
      Future<void> checkDay(Finder list, {required bool calendar}) async {
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(of: list, matching: find.byType(Scrollable))
                  .first,
            )
            .position;
        // Stay inside the same rows and strips for five frames.
        const start = 332.0;
        position.jumpTo(start);
        await tester.pumpAndSettle();
        final before = profile.strips;
        final pictures = profile.pictures;
        final panel = tester.layers.whereType<GlassPanelLayer>().single;
        final top = panel.offset.dy;
        for (var i = 1; i <= 5; i++) {
          position.jumpTo(start + i);
          await tester.pump();
          final cost = _costOf(tester);
          // Calendar's group strip still reads the month behind it.
          expect(cost.backdrops, hasLength(calendar ? 1 : 0));
          expect(cost.samples, hasLength(calendar ? 2 : 4));
          expect(cost.samples.every((s) => s.sampled), isTrue);
          expect(
            tester.layers.whereType<GlassPanelLayer>().single,
            same(panel),
          );
          expect(panel.offset.dy, closeTo(top - i, .01));
        }
        expect(pictures, greaterThan(0));
        expect(profile.pictures, pictures);
        expect(profile.captures, 0);
        expect(before, greaterThan(0));
        expect(profile.strips, before);
      }

      final schedule = find
          .descendant(
            of: find.byType(GlassBody),
            matching: find.byType(CustomScrollView),
          )
          .first;
      await checkEdge(tester, schedule, profile, 32);
      await checkDay(schedule, calendar: false);
      await open(tester, 'Calendar');
      await tester.pumpAndSettle();
      await tester.drag(find.byKey(calendarHandleKey), const Offset(0, -320));
      await tester.pumpAndSettle();
      await checkDay(find.byType(ReorderableTaskList), calendar: true);
      // A neighbouring day can have different content or no list at all.
      final drag = await tester.startGesture(
        tester.getCenter(find.byTooltip('Hours')) - const Offset(130, 0),
      );
      await drag.moveBy(const Offset(-24, 0));
      await tester.pump();
      await drag.moveBy(const Offset(-90, 0));
      await tester.pump();
      final swiping = _costOf(tester).samples;
      expect(swiping, hasLength(2));
      expect(swiping.every((layer) => !layer.sampled), isTrue);
      await drag.cancel();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Hours'));
      await tester.pumpAndSettle();
      final hours = _costOf(tester).samples;
      expect(hours, hasLength(2));
      expect(hours.every((layer) => layer.sampled), isTrue);
      expect(profile.captures, 0);
      // Open the month from Week through Compact. The bottom controls
      // now stand over the grid and must release the day behind it.
      for (var i = 0; i < 2; i++) {
        await tester.drag(find.byKey(calendarHandleKey), const Offset(0, 320));
        await tester.pumpAndSettle();
      }
      final expanded = _costOf(tester).samples;
      expect(expanded, hasLength(2));
      expect(expanded.every((layer) => !layer.sampled), isTrue);
      await drain(tester);
    });
  }

  testWidgets("the picked tab's glass keeps its copy apart from the bar's", (
    tester,
  ) async {
    Look.current = Look.defaults
        .withEffects(Surface.selection, [Effect(EffectKind.blur)])
        .withEffects(Surface.bar, [Effect(EffectKind.blur)]);
    // A lower density uses the shared native backdrop.
    await pumpHome(tester, density: 1.5);
    BackdropKey? keyIn(Finder of) => tester
        .widgetList<BackdropFilter>(
          find.descendant(of: of, matching: find.byType(BackdropFilter)),
        )
        .first
        .backdropGroupKey;
    final pill = find.byWidgetPredicate(
      (w) => w is SurfaceBox && w.surface == Surface.selection,
    );
    expect(pill, findsOneWidget);
    // It lies over the bar: on the bar's copy, Flutter would draw only
    // one of the two blurs.
    final bar = keyIn(find.byKey(tabBarKey));
    expect(bar, isNotNull);
    expect(keyIn(pill), isNotNull);
    expect(keyIn(pill), isNot(bar));
    await drain(tester);
  });

  testWidgets("the calendar's own glass keeps its copy apart from the bar's", (
    tester,
  ) async {
    Look.current = Look.defaults
        .withEffects(Surface.calendar, [Effect(EffectKind.blur)])
        .withEffects(Surface.bar, [Effect(EffectKind.blur)]);
    // A lower density uses the shared native backdrop.
    await pumpHome(tester, density: 1.5);
    await open(tester, 'Calendar');
    final [_, still] = await scrolled(tester);
    expect(still.backdrops, isNotEmpty);
    BackdropKey? keyIn(Finder blurs) =>
        tester.widgetList<BackdropFilter>(blurs).first.backdropGroupKey;
    final bar = keyIn(
      find.descendant(
        of: find.byKey(tabBarKey),
        matching: find.byType(BackdropFilter),
      ),
    );
    final calendar = keyIn(
      find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.calendar,
        ),
        matching: find.byType(BackdropFilter),
      ),
    );
    // The calendar runs on behind the bar: on one copy, Flutter would
    // draw only one of the two blurs where they overlap.
    expect(bar, isNotNull);
    expect(calendar, isNot(bar));
    await drain(tester);
  });
}
