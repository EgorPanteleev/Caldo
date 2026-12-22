import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/widgets/islands.dart';
import 'package:caldo/widgets/glass.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:caldo/widgets/surface_places.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Folders across a whole track while they fit, and a track that floats
/// under a head rather than on its glass.
void main() {
  tearDown(() => Look.current = Look.defaults);

  Future<void> pump(WidgetTester tester, Widget child, {Look? look}) async {
    Look.current = look ?? Look.defaults;
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first, look: Look.current),
        home: Scaffold(body: child),
      ),
    );
    await tester.pumpAndSettle();
  }

  Widget track(List<String> names, {String? picked, bool onGround = false}) =>
      Align(
        alignment: Alignment.topCenter,
        child: Island(
          onGround: onGround,
          child: IslandRow(
            children: [
              for (final name in names)
                IslandTab(label: name, selected: name == picked, onTap: () {}),
            ],
          ),
        ),
      );

  double widthOf(WidgetTester tester, String name) => tester
      .getSize(
        find.ancestor(of: find.text(name), matching: find.byType(IslandTab)),
      )
      .width;

  testWidgets('a few folders share the whole track evenly', (tester) async {
    await pump(tester, track(['All', 'Caldo'], picked: 'All'));
    final inside =
        tester.getSize(find.byType(IslandRow)).width - 2 * Island.inset;
    expect(widthOf(tester, 'All'), moreOrLessEquals(inside / 2));
    expect(widthOf(tester, 'Caldo'), moreOrLessEquals(inside / 2));
    // The picked one's pill is as wide as its share.
    final pill = find.byType(PillSurface);
    expect(pill, findsOneWidget);
    expect(tester.getSize(pill).width, moreOrLessEquals(inside / 2));
  });

  for (final reduced in [false, true]) {
    testWidgets('one pill slides with reduced motion set to $reduced', (
      tester,
    ) async {
      var picked = 'All';
      await pump(
        tester,
        Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
            child: Align(
              alignment: Alignment.topCenter,
              child: StatefulBuilder(
                builder: (context, setState) => Island(
                  child: IslandRow(
                    children: [
                      for (final name in ['All', 'Work'])
                        IslandTab(
                          label: name,
                          selected: picked == name,
                          onTap: () => setState(() => picked = name),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final pill = find.byType(PillSurface);
      final start = tester.getCenter(find.text('All')).dx;
      final end = tester.getCenter(find.text('Work')).dx;
      final width = tester.getSize(pill).width;
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Work')),
      );
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.getCenter(pill).dx, start);
      final ink = tester.widget<InkWell>(
        find.ancestor(of: find.text('Work'), matching: find.byType(InkWell)),
      );
      expect(ink.splashFactory, NoSplash.splashFactory);
      expect(ink.highlightColor, Colors.transparent);
      await gesture.up();
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(pill, findsOneWidget);
      expect(tester.getSize(pill).width, width);
      expect(
        tester.getCenter(pill).dx,
        reduced ? end : inExclusiveRange(start, end),
      );
      await tester.pumpAndSettle();
      expect(tester.getCenter(pill).dx, end);

      await tester.tap(find.text('All'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(pill, findsOneWidget);
      expect(
        tester.getCenter(pill).dx,
        reduced ? start : inExclusiveRange(start, end),
      );
      await tester.pumpAndSettle();
      expect(tester.getCenter(pill).dx, start);
    });
  }

  testWidgets('a long name keeps its width, the rest is shared out', (
    tester,
  ) async {
    const long = 'A longer name';
    await pump(tester, track(['All', long]));
    final inside =
        tester.getSize(find.byType(IslandRow)).width - 2 * Island.inset;
    final all = widthOf(tester, 'All');
    final named = widthOf(tester, long);
    expect(all + named, moreOrLessEquals(inside));
    expect(named, greaterThan(all));
  });

  testWidgets('folders past the track scroll at their own widths', (
    tester,
  ) async {
    final names = [for (var i = 0; i < 12; i++) 'Project $i'];
    await pump(tester, track(names));
    final inside =
        tester.getSize(find.byType(IslandRow)).width - 2 * Island.inset;
    final whole = [
      for (final name in names) widthOf(tester, name),
    ].fold(0.0, (a, b) => a + b);
    expect(whole, greaterThan(inside));
    await tester.drag(find.byType(IslandRow), const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Project 0')).dx, lessThan(0));
  });

  testWidgets('the pill scrolls with the selected project', (tester) async {
    final names = [for (var i = 0; i < 12; i++) 'Project $i'];
    await pump(tester, track(names, picked: names[2]));
    final pill = find.byType(PillSurface);
    final label = find.text(names[2]);
    final start = tester.getCenter(pill).dx;
    await tester.drag(find.byType(IslandRow), const Offset(-65, 0));
    await tester.pumpAndSettle();
    expect(tester.getCenter(pill).dx, lessThan(start));
    expect(tester.getCenter(pill).dx, tester.getCenter(label).dx);
  });

  testWidgets('an island tab uses the selected pill in and out of its track', (
    tester,
  ) async {
    const colour = Color(0xFF3355AA);
    await pump(
      tester,
      Column(
        children: [
          track(['All', 'Caldo'], picked: 'All'),
          IslandTab(label: 'Carried group', selected: true, onTap: () {}),
        ],
      ),
      look: Look.defaults
          .withColour(Surface.chips, Brightness.dark, const Color(0xFFFFAA33))
          .withColour(Surface.islandSelection, Brightness.dark, colour),
    );
    final pills = tester.elementList(find.byType(PillSurface)).toList();
    expect(pills, hasLength(2));
    for (final pill in pills) {
      expect((pill.widget as PillSurface).surface, Surface.islandSelection);
      expect(SurfaceBox.drawnOf(pill, Surface.islandSelection).colour, colour);
    }
  });

  /// The folders' surface drawn as the track (the first [SurfaceBox] in it
  /// of [Surface.islands]): what it is drawn with.
  SurfaceDrawn trackOf(WidgetTester tester) {
    final box = find
        .descendant(
          of: find.byType(Island),
          matching: find.byWidgetPredicate(
            (w) => w is SurfaceBox && w.surface == Surface.islands,
          ),
        )
        .first;
    final widget = tester.widget<SurfaceBox>(box);
    return SurfaceBox.drawnOf(
      tester.element(box),
      Surface.islands,
      colour: widget.colour,
      effects: widget.effects,
    );
  }

  testWidgets('the track is drawn as Appearance › Islands sets it', (
    tester,
  ) async {
    // As built: the fields' grey let half through, no effects.
    await pump(tester, track(['All', 'Caldo'], picked: 'All'));
    final built = trackOf(tester);
    expect(built.colour, AppPalette.dark.field.withValues(alpha: 0.45));
    expect(built.effects, isEmpty);

    // A colour and its opacity set on the track, and a tint as an effect:
    // the track takes them all.
    const navy = Color(0xB31E2A44);
    final tint = Effect(EffectKind.color, const {'colour': 0x40203060});
    await pump(
      tester,
      track(['All', 'Caldo'], picked: 'All', onGround: true),
      look: Look.defaults
          .withColour(Surface.islands, Brightness.dark, navy)
          .withEffects(Surface.islands, [tint]),
    );
    final set = trackOf(tester);
    expect(set.colour, navy);
    expect(set.effects, [tint]);
  });

  testWidgets('a track on the ground is laid on the ground as set', (
    tester,
  ) async {
    const navy = Color(0xFF1E2A44);
    final noise = Effect(EffectKind.noise);
    await pump(
      tester,
      track(['All', 'Caldo'], picked: 'All', onGround: true),
      look: Look.defaults
          .withColour(Surface.ground, Brightness.dark, navy)
          .withEffects(Surface.ground, [noise]),
    );
    // Under the track's surface, the ground's own, effects and all, on
    // its colour made whole.
    final ground = find.descendant(
      of: find.byType(Island),
      matching: find.byWidgetPredicate(
        (w) => w is SurfaceBox && w.surface == Surface.ground,
      ),
    );
    expect(ground, findsOneWidget);
    expect(SurfaceBox.drawnOf(tester.element(ground), Surface.ground).effects, [
      noise,
    ]);
    final fills = tester
        .widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(Island),
            matching: find.byType(DecoratedBox),
          ),
        )
        .map((box) => (box.decoration as BoxDecoration?)?.color);
    expect(fills, contains(navy));
  });

  testWidgets('a track over a list frosts it where it is a glass', (
    tester,
  ) async {
    // The same blur set on the track as on the bar: laid on the ground,
    // the track blurred the ground's flat colour alone and showed as
    // nothing beside a frosted bar.
    const navy = Color(0x991E2A44);
    final blur = Effect(EffectKind.blur, const {'radius': 20.0});
    await pump(
      tester,
      track(['All', 'Caldo'], picked: 'All', onGround: true),
      look: Look.defaults
          .withColour(Surface.islands, Brightness.dark, navy)
          .withEffects(Surface.islands, [blur])
          .withColour(Surface.ground, Brightness.dark, const Color(0xFF1E2A44)),
    );
    expect(trackOf(tester).glass, isTrue);
    expect(
      find.descendant(
        of: find.byType(Island),
        matching: find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.ground,
        ),
      ),
      findsNothing,
    );
    // Nothing filled under the track's surface hides what it is to blur.
    expect(
      find.descendant(
        of: find.byType(Island),
        matching: find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is SurfaceBox && w.surface == Surface.islands,
          ),
          matching: find.byType(DecoratedBox),
        ),
      ),
      findsNothing,
    );
  });

  testWidgets('a blur on the fields is a frost over the ground', (
    tester,
  ) async {
    const navy = Color(0x991E2A44);
    const ground = Color(0xFF101820);
    await pump(
      tester,
      const SurfaceBox(surface: Surface.field, child: SizedBox(height: 40)),
      look: Look.defaults
          .withColour(Surface.field, Brightness.dark, navy)
          .withEffects(Surface.field, [
            Effect(EffectKind.blur, const {'radius': 20.0}),
            Effect(EffectKind.refraction),
          ])
          .withColour(Surface.ground, Brightness.dark, ground),
    );
    final drawn = SurfaceBox.drawnOf(
      tester.element(find.byType(SizedBox).last),
      Surface.field,
    );
    // Not a glass: nothing reads the screen, and the liquid glass, which
    // over a fill would only cost a layer, is let go.
    expect(drawn.glass, isFalse);
    expect(drawn.effects.map((e) => e.kind), [EffectKind.blur]);
    // Its colour laid over the ground's, made whole.
    expect(drawn.colour, Color.alphaBlend(navy, ground));
    expect(drawn.colour.a, 1);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('what stands below the head floats off its glass', (
    tester,
  ) async {
    late double room;
    await pump(
      tester,
      GlassTop(
        head: const SizedBox(height: 60),
        below: const SizedBox(key: Key('below'), height: 40),
        body: Builder(
          builder: (context) {
            room = HeadRoom.of(context);
            return ListView(
              padding: EdgeInsets.only(top: room),
              children: const [SizedBox(height: 1000)],
            );
          },
        ),
      ),
    );
    final status = MediaQueryData.fromView(tester.view).padding.top;
    // The body is kept clear of both, the glass covers the head alone.
    expect(room, status + 60 + 40);
    expect(tester.getTopLeft(find.byKey(const Key('below'))).dy, status + 60);
    final glass = find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_Glass',
    );
    expect(glass, findsNothing);
    await tester.drag(find.byType(ListView), const Offset(0, -80));
    await tester.pumpAndSettle();
    expect(tester.getSize(glass).height, status + 60);
  });
}
