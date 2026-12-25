import 'dart:ui' show ImageFilter;

import 'package:caldo/db/database.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/screens/agents_screen.dart';
import 'package:caldo/screens/home_screen.dart';
import 'package:caldo/screens/settings_screen.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/look_preset.dart';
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
  final offscreen = <Layer>[];

  void add(Layer layer) {
    switch (layer) {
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

  Future<SettingsProvider> pumpHome(WidgetTester tester) async {
    // The phone it was measured on, in points.
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.8125;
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
                .add(Duration(days: i % 10, hours: 8 + i % 9))
                .millisecondsSinceEpoch,
            hasTime: i.isEven,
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

  testWidgets('no tab blurs or draws aside as built', (tester) async {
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
    costs['Settings'] = await scrolled(tester);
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
    await pumpHome(tester);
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
    final filters = still.backdrops.map((b) => b.filter);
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
    final [bar, plus] = cost.backdrops;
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

  void seedAgents() {
    final now = DateTime.now();
    final agents = Agents.instance
      ..signedInForTest = true
      ..loaded = true
      ..projects = const [AgentProject(id: 'project', name: 'Caldo')]
      ..talksForTest = ((id) => TalkFeed.held(id, [
        for (var i = 0; i < 30; i++)
          ChatItem(
            id: 'item-$i',
            seq: i + 1,
            kind: 'text',
            body: {'text': 'A message to scroll past. $i'},
            at: now,
          ),
      ]))
      ..workers = [
        AgentWorker(
          id: 'desk',
          name: 'Desk',
          seenAt: now,
          dirs: const [],
          agents: const [AgentKind(id: 'claude', label: 'Claude')],
        ),
      ]
      ..chats = [
        for (var i = 0; i < 20; i++)
          Chat(
            id: 'chat-$i',
            title: 'Chat $i',
            agent: 'claude',
            workerId: 'desk',
            inChat: true,
            state: ChatState.finished,
            updatedAt: now.subtract(Duration(minutes: i)),
          ),
      ];
    addTearDown(() {
      agents
        ..signedInForTest = null
        ..loaded = false
        ..projects = const []
        ..talksForTest = null
        ..workers = const []
        ..chats = const [];
    });
  }

  for (final name in ['Dark', 'Dark Frost', 'Midnight Glass']) {
    testWidgets('$name limits backdrop copies while scrolling Agents', (
      tester,
    ) async {
      Look.current = LookPreset.builtIn.singleWhere((p) => p.name == name).look;
      seedAgents();
      await pumpHome(tester);
      await open(tester, 'Agents');
      await tester.pumpAndSettle();
      expect(find.text('Caldo'), findsWidgets);
      final [moving, still] = await scrolled(tester);
      expect(moving.backdrops, isEmpty);
      if (name == 'Dark') {
        expect(still.backdrops, isEmpty);
      } else {
        expect(still.backdrops, hasLength(4));
        final copies = still.backdrops.map((b) => b.backdropKey).toSet();
        expect(copies, hasLength(1));
        expect(copies.single, isNotNull);
      }
      await tester.tapAt(const Offset(195, 384));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(ChatScreen), findsOneWidget);
      expect(_costOf(tester).backdrops, isEmpty, reason: 'Opening chat');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(_costOf(tester).backdrops, name == 'Dark' ? isEmpty : isNotEmpty);

      final transcript = find.descendant(
        of: find.byType(ChatScreen),
        matching: find.byType(CustomScrollView),
      );
      final before = tester.widget<CustomScrollView>(transcript);
      final gesture = await tester.startGesture(const Offset(195, 155));
      for (var i = 0; i < 12; i++) {
        await gesture.moveBy(const Offset(0, 40));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.byIcon(Icons.keyboard_arrow_down_rounded), findsWidgets);
      expect(tester.widget<CustomScrollView>(transcript), same(before));
      expect(_costOf(tester).backdrops, isEmpty, reason: 'Moving transcript');
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 200));
      expect(_costOf(tester).backdrops, name == 'Dark' ? isEmpty : isNotEmpty);
      await drain(tester);
    });
  }

  testWidgets('the glass tab bar samples both pages during a tab slide', (
    tester,
  ) async {
    Look.current = Look.defaults
        .withEffects(Surface.head, [Effect(EffectKind.blur)])
        .withEffects(Surface.islands, [Effect(EffectKind.blur)])
        .withEffects(Surface.bar, [Effect(EffectKind.blur)]);
    seedAgents();
    await pumpHome(tester);
    final bar = find.byKey(tabBarKey);
    final agentsPage = find.byType(AgentsScreen);
    final settingsPage = find.byType(SettingsScreen);
    Set<BackdropKey> copiesIn(Finder of) => tester
        .widgetList<BackdropFilter>(
          find.descendant(of: of, matching: find.byType(BackdropFilter)),
        )
        .map((filter) => filter.backdropGroupKey)
        .whereType<BackdropKey>()
        .toSet();
    Future<void> scroll(Finder page, double pixels) async {
      final list = find.descendant(of: page, matching: find.byType(Scrollable));
      final positions = tester.stateList<ScrollableState>(list);
      positions
          .singleWhere((s) => s.axisDirection == AxisDirection.down)
          .position
          .jumpTo(pixels);
      await tester.pumpAndSettle();
    }

    await open(tester, 'Settings');
    await scroll(settingsPage, 32);
    await open(tester, 'Agents');
    expect(
      find.byWidgetPredicate(
        (w) => w is SurfaceBox && w.surface == Surface.ground,
      ),
      findsOneWidget,
      reason: 'The phone tab already covers the shell.',
    );
    await scroll(agentsPage, 250);
    final shellCopy = copiesIn(bar).single;
    expect(copiesIn(agentsPage), {shellCopy});

    await tester.tap(find.descendant(of: bar, matching: find.text('Settings')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final agentsCopy = copiesIn(agentsPage).single;
    final settingsCopy = copiesIn(settingsPage).single;
    expect({shellCopy, agentsCopy, settingsCopy}, hasLength(3));
    expect(copiesIn(bar), {shellCopy});
    final paintedCopies = _costOf(tester).backdrops.map((b) => b.backdropKey);
    expect(
      paintedCopies,
      containsAllInOrder([agentsCopy, settingsCopy, shellCopy]),
    );

    await tester.pumpAndSettle();
    expect(copiesIn(settingsPage), {shellCopy});
    expect(copiesIn(bar), {shellCopy});
    await drain(tester);
  });

  testWidgets("the picked tab's glass keeps its copy apart from the bar's", (
    tester,
  ) async {
    Look.current = Look.defaults
        .withEffects(Surface.selection, [Effect(EffectKind.blur)])
        .withEffects(Surface.bar, [Effect(EffectKind.blur)]);
    await pumpHome(tester);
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
    await pumpHome(tester);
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
