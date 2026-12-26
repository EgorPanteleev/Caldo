import 'dart:ui' show ImageByteFormat, ImageFilter, RSTransform, TileMode;

import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effect_tiles.dart' show EffectTiles;
import 'package:caldo/theme/effect_composition.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/look_preset.dart';
import 'package:caldo/widgets/chat_header_glass.dart';
import 'package:caldo/widgets/desk.dart';
import 'package:caldo/widgets/glass.dart';
import 'package:caldo/widgets/islands.dart';
import 'package:caldo/widgets/sliver_surface.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:caldo/widgets/task_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// What the surfaces' effects cost a frame: a solid surface or a card is a
/// plain draw of the colour its effects come to, or of a tile with noise,
/// never a layer off the screen; glass cards read one
/// copy of the screen between them; a glass's noise is folded into its
/// colour where the colour can carry it.
void main() {
  setUpAll(Effects.load);
  tearDown(() => Look.current = Look.defaults);

  final tint = Effect(EffectKind.color, const {
    'colour': 0x30406080,
    'blend': 1,
  });
  final blur = Effect(EffectKind.blur);
  final noise = Effect(EffectKind.noise);

  /// [child] built under [look]: a card's pane reads the look in force
  /// as it is made.
  Future<void> pumpIn(
    WidgetTester tester,
    Look look,
    Widget Function() child,
  ) async {
    Look.current = look;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first, look: look),
        home: Scaffold(body: child()),
      ),
    );
    // The tiles are made apart from the frame, and drawn once in.
    for (var i = 0; i < 50 && EffectTiles.makingTiles; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(EffectTiles.makingTiles, isFalse);
  }

  /// Whether [paint] is a colour, drawn from no picture.
  bool plain(Object? paint) => paint is Paint && paint.shader == null;

  testWidgets('a solid surface with effects is one draw of their colour', (
    tester,
  ) async {
    await pumpIn(
      tester,
      Look.defaults.withEffects(Surface.panel, [tint]),
      () => const SurfaceBox(
        surface: Surface.panel,
        radius: BorderRadius.all(Radius.circular(12)),
        child: SizedBox(width: 200, height: 80),
      ),
    );
    final painted = tester.renderObject(
      find.descendant(
        of: find.byType(SurfaceBox),
        matching: find.byType(CustomPaint),
      ),
    );
    expect(
      painted,
      paints..something((method, args) {
        if (method != #drawRRect) return false;
        expect(plain(args[1]), isTrue);
        return true;
      }),
    );
    expect(painted, paintsExactlyCountTimes(#saveLayer, 0));
  });

  testWidgets('a card\'s pane with the cards\' effects is no layer', (
    tester,
  ) async {
    await pumpIn(
      tester,
      Look.defaults.withEffects(Surface.cards, [tint]),
      () => DecoratedBox(
        decoration: TaskCard.paneOf(const Color(0xFF579DFF)),
        child: const SizedBox(width: 200, height: 60),
      ),
    );
    final pane = tester.renderObject(find.byType(DecoratedBox).last);
    expect(pane, paintsExactlyCountTimes(#saveLayer, 0));
    expect(
      pane,
      paints..something((method, args) {
        if (method != #drawRRect) return false;
        expect(plain(args[1]), isTrue);
        return true;
      }),
    );
  });

  Widget colouredPanes() => Wrap(
    children: [
      for (var i = 0; i < 60; i++)
        DecoratedBox(
          decoration: TaskCard.paneOf(Color.fromARGB(255, i * 4, 90, 200)),
          child: const SizedBox(width: 20, height: 20),
        ),
    ],
  );

  testWidgets('panes of one colour each begin no tile', (tester) async {
    final begun = EffectTiles.tilesBegun;
    await pumpIn(
      tester,
      Look.defaults.withEffects(Surface.cards, [tint]),
      colouredPanes,
    );
    expect(EffectTiles.tilesBegun, begun);
    for (final pane in tester.renderObjectList(find.byType(DecoratedBox))) {
      expect(pane, paintsExactlyCountTimes(#saveLayer, 0));
    }
  });

  // Run with flutter test --enable-impeller to exercise actual noise tiles.
  testWidgets('visible noise tiles outlive the reuse cache', (tester) async {
    final begun = EffectTiles.tilesBegun;
    await pumpIn(
      tester,
      Look.defaults.withEffects(Surface.cards, [tint, noise]),
      colouredPanes,
    );
    expect(EffectTiles.tilesBegun - begun, 60);
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(EffectTiles.makingTiles, isFalse);
    expect(EffectTiles.tilesBegun - begun, 60);
    for (final pane in tester.renderObjectList(find.byType(DecoratedBox))) {
      expect(pane, paintsExactlyCountTimes(#drawAtlas, 1));
      expect(pane, paintsExactlyCountTimes(#saveLayer, 0));
    }
  }, skip: !Effects.shaders);

  for (final (label, effects) in [
    ('solid', [noise]),
    ('blurred', [blur, noise]),
  ]) {
    testWidgets(
      'a long day generates only visible grain sprites when $label',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(400, 480);
        addTearDown(tester.view.reset);
        final scroll = ScrollController(keepScrollOffset: false);
        addTearDown(scroll.dispose);
        final look = Look.defaults
            .withColour(Surface.panel, Brightness.dark, const Color(0xE08C8C8C))
            .withEffects(Surface.panel, effects);

        for (final rows in [30, 10000]) {
          await pumpIn(
            tester,
            look,
            () => CustomScrollView(
              controller: scroll,
              slivers: [
                SliverSurface(
                  surface: Surface.panel,
                  radius: const BorderRadius.all(Radius.circular(14)),
                  sliver: SliverFixedExtentList.builder(
                    itemExtent: 64,
                    itemCount: rows,
                    itemBuilder: (_, _) => const SizedBox.expand(),
                  ),
                ),
              ],
            ),
          );
          final painted = tester.renderObject<RenderCustomPaint>(
            find.descendant(
              of: find.byType(SliverSurface),
              matching: find.byType(CustomPaint),
            ),
          );
          for (final offset in [700.0, 720.0]) {
            scroll.jumpTo(offset);
            await tester.pump();
            // The effect still sees the whole rounded panel.
            expect(painted.size.height, rows * 64);
            expect(
              painted,
              paints..something((method, args) {
                if (method != #drawAtlas) return false;
                final positions = args[1] as List<RSTransform>;
                final sources = args[2] as List<Rect>;
                // 400 points spans two tile columns. Both scroll windows
                // meet three tile rows, even with thousands of tasks below.
                expect(positions, hasLength(6));
                expect(positions.first.ty, offset);
                expect(sources.first.top, EffectTile.pad + offset % 256);
                return true;
              }),
            );
          }
        }
      },
      skip: !Effects.shaders,
    );
  }

  testWidgets('a square tab head paints its multiply tint over the blur', (
    tester,
  ) async {
    final controller = ScrollController(keepScrollOffset: false);
    addTearDown(controller.dispose);
    final boundary = GlobalKey();
    final backdrop = BackdropKey();
    const width = 120.0;
    const headHeight = 60.0;
    final recorded = Effect(EffectKind.color, const {
      'colour': 0x85457bb8,
      'blend': 1,
    });
    for (final (tint, legacyImpellerLimit) in [(tint, 4), (recorded, 8)]) {
      final look = Look.defaults
          .withEffects(Surface.head, [tint, blur])
          .withColour(Surface.head, Brightness.dark, Colors.transparent);
      final blurFilter = Effects.stages(
        [blur],
        ratio: tester.view.devicePixelRatio,
        blurShare: Effects.headApart,
      ).single;
      final tintFilter = Effects.stages([
        tint,
      ], ratio: tester.view.devicePixelRatio).single;

      Future<List<int>> pixels({
        required bool separate,
        bool multiply = true,
      }) async {
        await pumpIn(
          tester,
          look,
          () => Center(
            child: RepaintBoundary(
              key: boundary,
              child: SizedBox(
                width: width,
                height: 100,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [Color(0xFF579DFF), Color(0xFFAC5820)],
                          end: Alignment.bottomRight,
                        ),
                      ),
                    ),
                    if (separate)
                      for (final filter in [
                        blurFilter,
                        if (multiply) tintFilter,
                      ])
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          height: headHeight,
                          child: ClipRect(
                            child: BackdropFilter(
                              filter: filter,
                              backdropGroupKey: filter == blurFilter
                                  ? backdrop
                                  : null,
                              child: const SizedBox.expand(),
                            ),
                          ),
                        )
                    else
                      ShellCopy(
                        copy: backdrop,
                        child: GlassTop(
                          fade: 0,
                          head: const SizedBox(height: headHeight),
                          body: ListView(
                            controller: controller,
                            children: const [SizedBox(height: 200)],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
        if (!separate) {
          controller.jumpTo(64);
          await tester.pump();
        }
        final box =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        return (await tester.runAsync(() async {
          final image = await box.toImage();
          try {
            final data = (await image.toByteData(
              format: ImageByteFormat.rawRgba,
            ))!;
            return data.buffer.asUint8List();
          } finally {
            image.dispose();
          }
        }))!;
      }

      final blurred = await pixels(separate: true, multiply: false);
      final legacy = await pixels(separate: true);
      final after = await pixels(separate: false);
      final filter = tester.widget<BackdropFilter>(find.byType(BackdropFilter));
      expect(filter.backdropGroupKey, backdrop);
      expect(filter.filter, blurFilter);
      expect(after.length, blurred.length);
      expect(legacy.length, blurred.length);

      // Check the optimized draw against the opaque multiply formula on both
      // renderers. Impeller's old advanced blend can darken this fixture more.
      final colour = Color(tint['colour'] as int);
      final scales = [
        1 - colour.a + colour.a * colour.r,
        1 - colour.a + colour.a * colour.g,
        1 - colour.a + colour.a * colour.b,
        1.0,
      ];
      const headerBytes = width * headHeight * 4;
      var formulaDifference = 0;
      var legacyDifference = 0;
      for (var i = 0; i < after.length; i++) {
        final expected = i < headerBytes
            ? (blurred[i] * scales[i % 4]).round()
            : blurred[i];
        final fromFormula = (after[i] - expected).abs();
        if (fromFormula > formulaDifference) formulaDifference = fromFormula;
        final fromLegacy = (after[i] - legacy[i]).abs();
        if (fromLegacy > legacyDifference) legacyDifference = fromLegacy;
      }
      expect(
        formulaDifference,
        lessThanOrEqualTo(2),
        reason: 'Multiply formula',
      );
      expect(
        legacyDifference,
        lessThanOrEqualTo(Effects.shaders ? legacyImpellerLimit : 2),
        reason: 'Legacy multiply filter for ${tint['colour']}',
      );
    }
  });

  testWidgets('a solid head fades out without a mask', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await pumpIn(
      tester,
      Look.defaults.withEffects(Surface.head, [tint]),
      () => GlassTop(
        head: const SizedBox(height: 60),
        body: ListView(
          controller: controller,
          children: const [SizedBox(height: 900)],
        ),
      ),
    );
    controller.jumpTo(64);
    await tester.pump();
    expect(find.byType(ShaderMask), findsNothing);
  });

  testWidgets('the head picks up its preset as rows scroll under it', (
    tester,
  ) async {
    final controller = ScrollController();
    final hasRows = ValueNotifier(true);
    addTearDown(controller.dispose);
    addTearDown(hasRows.dispose);
    await pumpIn(
      tester,
      Look.defaults.withEffects(Surface.head, [blur]),
      () => ValueListenableBuilder<bool>(
        valueListenable: hasRows,
        builder: (context, show, _) => GlassTop(
          fade: 0,
          head: const SizedBox(height: 60),
          body: show
              ? Builder(
                  builder: (context) => ListView(
                    controller: controller,
                    padding: EdgeInsets.only(top: HeadRoom.of(context)),
                    children: const [SizedBox(height: 1200)],
                  ),
                )
              : const SizedBox.expand(),
        ),
      ),
    );
    final filters = find.byType(BackdropFilter);
    expect(filters, findsNothing);

    final sigma = blur.number('radius') * Effects.headApart;
    for (final (offset, strength) in [(32.0, 0.5), (64.0, 1.0)]) {
      controller.jumpTo(offset);
      await tester.pump();
      expect(
        tester.widget<BackdropFilter>(filters).filter,
        ImageFilter.blur(
          sigmaX: sigma * strength,
          sigmaY: sigma * strength,
          tileMode: TileMode.mirror,
        ),
      );
    }

    controller.jumpTo(0);
    await tester.pump();
    expect(filters, findsNothing);

    controller.jumpTo(80);
    await tester.pump();
    expect(filters, findsOneWidget);
    hasRows.value = false;
    await tester.pumpAndSettle();
    expect(filters, findsNothing);
  });

  testWidgets('glass cards read one copy of the screen between them', (
    tester,
  ) async {
    await pumpIn(
      tester,
      Look.defaults.withEffects(Surface.cards, [blur]),
      () => CardsCopy(
        child: Column(
          children: [
            for (var i = 0; i < 3; i++)
              const CardGlass(child: SizedBox(width: 200, height: 40)),
          ],
        ),
      ),
    );
    final keys = tester
        .widgetList<BackdropFilter>(find.byType(BackdropFilter))
        .map((filter) => filter.backdropGroupKey)
        .toSet();
    expect(keys, hasLength(1));
    expect(keys.single, isNotNull);
  });

  testWidgets('only the first stage of a glass reads the shared copy', (
    tester,
  ) async {
    final first = ImageFilter.blur(sigmaX: 4, sigmaY: 4);
    final second = ImageFilter.blur(sigmaX: 2, sigmaY: 2);
    await pumpIn(
      tester,
      Look.defaults,
      () => BackdropGroup(
        child: Staged(
          stages: [first, second],
          child: const SizedBox(width: 100, height: 100),
        ),
      ),
    );
    final filters = tester.widgetList<BackdropFilter>(
      find.byType(BackdropFilter),
    );
    expect(filters.map((f) => f.filter), [first, second]);
    expect(filters.first.backdropGroupKey, isNotNull);
    expect(filters.last.backdropGroupKey, isNull);
  });

  testWidgets('Midnight Glass paints phone and wide tracks over a plain blur', (
    tester,
  ) async {
    final look = LookPreset.builtIn
        .singleWhere((preset) => preset.name == 'Midnight Glass')
        .look;
    final ratio = tester.view.devicePixelRatio;
    final run = look.effectsOf(Surface.islands);
    final plainBlur = run.last.withValue('brightness', 1.0);
    for (final wide in [false, true]) {
      await pumpIn(
        tester,
        look,
        () => Desk(
          wide: wide,
          child: const Center(
            child: Island(onGround: true, child: SizedBox(width: 120)),
          ),
        ),
      );
      final filter = tester.widget<BackdropFilter>(
        find.descendant(
          of: find.byType(Island),
          matching: find.byType(BackdropFilter),
        ),
      );
      expect(
        filter.filter,
        isIn([
          for (var i = 0; i < 8; i++)
            Effects.stages(
              [plainBlur],
              ratio: ratio,
              blurShare: Effects.apart(i),
            ).single,
        ]),
      );
    }
  });

  testWidgets('the header blur fades continuously across sigma two', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(120, 100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final boundary = GlobalKey();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await pumpIn(
      tester,
      Look.defaults
          .withEffects(Surface.head, [
            Effect(EffectKind.blur, const {'radius': 4.0}),
          ])
          .withColour(Surface.head, Brightness.dark, Colors.transparent),
      () => RepaintBoundary(
        key: boundary,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.black),
            const Positioned(
              left: 40,
              top: 0,
              bottom: 0,
              right: 0,
              child: ColoredBox(color: Colors.white),
            ),
            GlassTop(
              fade: 24,
              head: const SizedBox(height: 60),
              body: ListView(
                controller: controller,
                children: const [SizedBox(height: 1200)],
              ),
            ),
          ],
        ),
      ),
    );
    controller.jumpTo(31.9);
    await tester.pump();
    final fade = find.descendant(
      of: find.byType(FadingBlur),
      matching: find.byType(BackdropFilter),
    );
    for (var i = 0; i < 30 && fade.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(fade, findsOneWidget);

    Future<List<int>> samples() async {
      final box =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await box.toImage();
        try {
          final data = (await image.toByteData(
            format: ImageByteFormat.rawRgba,
          ))!;
          return [
            for (final y in [46, 47, 48, 49, 50])
              for (final x in [37, 38, 39, 40, 41, 42])
                data.getUint8((y * image.width + x) * 4),
          ];
        } finally {
          image.dispose();
        }
      }))!;
    }

    final before = await samples();
    expect(before[2], inExclusiveRange(20, 120), reason: 'Visible blur');
    controller.jumpTo(32.1);
    await tester.pump();
    final after = await samples();
    for (var i = 0; i < before.length; i++) {
      expect(after[i], closeTo(before[i], 6), reason: 'Header sample $i');
    }
    expect(fade, findsOneWidget);
  }, skip: !Effects.shaders);

  test('a placed Midnight lens takes the tint after a plain Gaussian', () {
    final look = LookPreset.builtIn
        .singleWhere((p) => p.name == 'Midnight Glass')
        .look;
    final run = look.effectsOf(Surface.chatIslands);
    final lens = run.last;
    final at = (rect: const Rect.fromLTWH(0, 0, 160, 80), radius: 40.0);
    final glass = Effects.glassOf(
      run,
      Colors.transparent,
      ratio: 2,
      at: at,
      opaqueBackdrop: true,
    );
    if (!Effects.shaders) {
      expect(glass.stages, Effects.stages(run, ratio: 2, at: at));
      return;
    }
    final tinted = lens
        .withValue('tint', 1.0)
        .withValue('tintColour', run.first['colour']);
    expect(glass.stages, Effects.stages([tinted], ratio: 2, at: at));
    expect(glass.stages.first, Effects.stages([lens], ratio: 2).single);
    expect(glass.stages, hasLength(2));
    // Keep the original colour filter until the shader is placed, and
    // when it already uses its tint or the backdrop can be translucent.
    for (final (effects, placed, opaque) in [
      (run, null, true),
      (run, at, false),
      ([run.first, tinted], at, true),
      ([tint, lens], at, true),
    ]) {
      expect(
        Effects.glassOf(
          effects,
          Colors.transparent,
          ratio: 2,
          at: placed,
          opaqueBackdrop: opaque,
        ).stages,
        Effects.stages(effects, ratio: 2, at: placed),
      );
    }
  });

  testWidgets(
    'shared chat glass keeps all four lenses and clear gaps',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 112);
      addTearDown(tester.view.reset);
      const pills = [
        Rect.fromLTWH(8, 8, 48, 48),
        Rect.fromLTWH(62, 8, 180, 48),
        Rect.fromLTWH(248, 8, 104, 48),
        Rect.fromLTWH(8, 62, 344, 38),
      ];
      final look = LookPreset.builtIn
          .singleWhere((p) => p.name == 'Midnight Glass')
          .look;
      Future<List<int>> pixels({required bool shared}) async {
        final boundary = GlobalKey();
        final controls = Stack(
          children: [
            for (final rect in pills)
              Positioned.fromRect(
                rect: rect,
                child: const Island.around(
                  onGround: true,
                  child: SizedBox.expand(),
                ),
              ),
          ],
        );
        await pumpIn(
          tester,
          look,
          () => RepaintBoundary(
            key: boundary,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Colors.black),
                for (var x = 0.0; x < 360; x += 24)
                  Positioned(
                    left: x,
                    width: 10,
                    top: 0,
                    bottom: 0,
                    child: const ColoredBox(color: Colors.white),
                  ),
                BackdropGroup(
                  child: shared ? ChatHeaderGlass(child: controls) : controls,
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();
        final box =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        return (await tester.runAsync(() async {
          final image = await box.toImage();
          try {
            final data = (await image.toByteData(
              format: ImageByteFormat.rawRgba,
            ))!;
            return data.buffer.asUint8List();
          } finally {
            image.dispose();
          }
        }))!;
      }

      final before = await pixels(shared: false);
      final after = await pixels(shared: true);
      for (final pill in pills) {
        var delta = 0;
        for (var y = pill.top.toInt(); y < pill.bottom; y++) {
          for (var x = pill.left.toInt(); x < pill.right; x++) {
            final i = (y * 360 + x) * 4;
            for (var c = 0; c < 3; c++) {
              delta += (before[i + c] - after[i + c]).abs();
            }
          }
        }
        // Allow for subpixel differences at the antialiased rim.
        expect(
          delta / (3 * pill.width * pill.height),
          lessThan(3),
          reason: '$pill',
        );
      }
      for (final (x, y) in [(59, 32), (245, 32), (180, 59), (9, 9)]) {
        final i = (y * 360 + x) * 4;
        expect(after.sublist(i, i + 4), before.sublist(i, i + 4));
      }
    },
    skip: !Effects.shaders,
  );

  testWidgets('liquid glass softens a sharp backdrop across the lens', (
    tester,
  ) async {
    const ratio = 2.0;
    tester.view.devicePixelRatio = ratio;
    tester.view.physicalSize = const Size(320, 200);
    addTearDown(tester.view.reset);
    final boundary = GlobalKey();

    Future<List<int>> samples(
      Effect effect, {
      Effect? colour,
      bool opaque = false,
    }) async {
      await pumpIn(
        tester,
        Look.defaults
            .withEffects(Surface.bubble, [?colour, effect])
            .withColour(Surface.bubble, Brightness.dark, Colors.transparent),
        () => RepaintBoundary(
          key: boundary,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: Colors.black),
              const Positioned(
                left: 80,
                top: 0,
                bottom: 0,
                right: 0,
                child: ColoredBox(color: Colors.white),
              ),
              Positioned(
                left: 15,
                top: 15,
                width: 130,
                height: 70,
                child: SurfaceBox(
                  surface: Surface.bubble,
                  opaqueBackdrop: opaque,
                  radius: BorderRadius.circular(12),
                  child: const SizedBox.expand(),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final box =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await box.toImage(pixelRatio: ratio);
        try {
          final data = (await image.toByteData(
            format: ImageByteFormat.rawRgba,
          ))!;
          return [
            for (final (x, y) in [
              (70, 50),
              (79, 50),
              (80, 50),
              (89, 50),
              (79, 5),
              (80, 5),
            ])
              data.getUint8(((y * image.width + x) * ratio).round() * 4),
          ];
        } finally {
          image.dispose();
        }
      }))!;
    }

    final lens = Effect(EffectKind.refraction);
    expect(await samples(lens.withValue('blurRadius', 0.0)), [
      0,
      0,
      255,
      255,
      0,
      255,
    ]);
    final blurred = await samples(lens);
    expect(blurred[0], inExclusiveRange(20, 90));
    expect(blurred[1], inExclusiveRange(90, 130));
    expect(blurred[2], inExclusiveRange(125, 165));
    expect(blurred[3], inExclusiveRange(165, 235));
    expect(blurred.sublist(4), [0, 255]);

    final midnight = LookPreset.builtIn
        .singleWhere((p) => p.name == 'Midnight Glass')
        .look
        .effectsOf(Surface.chatIslands);
    final original = await samples(midnight.last, colour: midnight.first);
    final fused = await samples(
      midnight.last,
      colour: midnight.first,
      opaque: true,
    );
    for (final (i, value) in original.indexed) {
      expect(fused[i], closeTo(value, 3), reason: 'Lens sample $i');
    }
  });

  testWidgets(
    'liquid glass lights its rim and follows a moved surface',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(160, 100);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final boundary = GlobalKey();
      final left = ValueNotifier<double>(20);
      addTearDown(left.dispose);
      final glass = Effect(EffectKind.refraction, const {
        'strength': 0.0,
        'glare': 0.0,
        'border': 0.0,
        'shadow': 0.0,
        'glow': 0.5,
      });
      await pumpIn(
        tester,
        Look.defaults
            .withEffects(Surface.bubble, [glass])
            .withColour(Surface.bubble, Brightness.dark, Colors.transparent),
        () => RepaintBoundary(
          key: boundary,
          child: Stack(
            children: [
              const Positioned.fill(
                child: ColoredBox(color: Color(0xFF202020)),
              ),
              ValueListenableBuilder<double>(
                valueListenable: left,
                builder: (_, x, _) => Positioned(
                  left: x,
                  top: 20,
                  width: 70,
                  height: 60,
                  child: const SurfaceBox(
                    surface: Surface.bubble,
                    radius: BorderRadius.all(Radius.circular(12)),
                    child: Icon(Icons.add, color: Colors.transparent),
                  ),
                ),
              ),
            ],
          ),
        ),
      );

      Future<List<int>> samples() async {
        await tester.pumpAndSettle();
        final box =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        return (await tester.runAsync(() async {
          final image = await box.toImage();
          try {
            final data = (await image.toByteData(
              format: ImageByteFormat.rawRgba,
            ))!;
            return [
              21,
              54,
              81,
            ].map((x) => data.getUint8((50 * image.width + x) * 4)).toList();
          } finally {
            image.dispose();
          }
        }))!;
      }

      final before = await samples();
      expect(before[0], greaterThan(80));
      expect(before[1], closeTo(32, 2));
      expect(tester.getCenter(find.byIcon(Icons.add)), const Offset(55, 50));
      left.value = 80;
      final after = await samples();
      expect(after[0], closeTo(32, 2));
      expect(after[2], closeTo(before[0], 2));
    },
    skip: !Effects.shaders,
  );

  testWidgets('liquid glass filters a narrow rim across the circle', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(100, 100);
    addTearDown(tester.view.reset);
    final boundary = GlobalKey();
    final lens = Effect(EffectKind.refraction, const {
      'blurRadius': 0.0,
      'strength': 0.0,
      'glare': 0.0,
      'border': 0.0,
      'shadow': 0.0,
      'bezel': 1.0,
      'glow': 1.0,
    });

    Future<List<int>> samples(Effect effect, List<(int, int)> points) async {
      await pumpIn(
        tester,
        Look.defaults
            .withEffects(Surface.bar, [effect])
            .withColour(Surface.bar, Brightness.dark, Colors.transparent),
        () => RepaintBoundary(
          key: boundary,
          child: const ColoredBox(
            color: Colors.black,
            child: Center(
              child: SurfaceBox(
                surface: Surface.bar,
                radius: BorderRadius.all(Radius.circular(30)),
                oval: true,
                child: SizedBox.square(dimension: 60),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final box =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await box.toImage();
        try {
          final data = (await image.toByteData(
            format: ImageByteFormat.rawRgba,
          ))!;
          return [
            for (final (x, y) in points)
              data.getUint8((y * image.width + x) * 4),
          ];
        } finally {
          image.dispose();
        }
      }))!;
    }

    final thin = await samples(lens, [(50, 20), (32, 26), (50, 19), (50, 22)]);
    expect(thin[0], inInclusiveRange(25, 50));
    expect(thin[1], closeTo(thin[0], 12));
    expect(thin.sublist(2), [0, 0]);

    final wide = await samples(
      lens
          .withValue('bezel', 120.0)
          .withValue('glow', 0.0)
          .withValue('glare', 1.0)
          .withValue('glareAngle', 90),
      [(50, 48), (50, 51), (50, 78)],
    );
    expect(wide.take(2), everyElement(lessThan(3)));
    expect(wide[2], greaterThan(150));
  }, skip: !Effects.shaders);

  test('a glass\'s noise is folded into a colour that can carry it', () {
    // Nearly opaque: what is under shows at 5%.
    const thick = Color(0xF2111112);
    final strength = EffectComposition.foldedStrength(noise, thick)!;
    // (1 − a) / a of the noise's own.
    expect(strength, closeTo(0.4 * (1 - thick.a) / thick.a, 1e-9));
    // The head as built, the ground at 65%: over a black screen the copy's
    // darkest speckles show not at all, the tile's by 7 steps.
    expect(
      EffectComposition.foldedStrength(noise, const Color(0xA6111112)),
      isNull,
    );
    // Too clear a colour can't carry it at all.
    expect(
      EffectComposition.foldedStrength(noise, const Color(0x0D111112)),
      isNull,
    );
    // At 90% a dark colour carries it; a white one, taken past white as
    // well as what is under, does not.
    expect(
      EffectComposition.foldedStrength(noise, const Color(0xE6111112)),
      isNotNull,
    );
    expect(
      EffectComposition.foldedStrength(noise, const Color(0xE6FFFFFF)),
      isNull,
    );
    // Light noise over a clearer colour can.
    expect(
      EffectComposition.foldedStrength(
        Effect(EffectKind.noise, const {'noise': 0.1}),
        const Color(0xCC111112),
      ),
      isNotNull,
    );
    // Noise at none is no noise.
    expect(
      EffectComposition.foldedStrength(
        Effect(EffectKind.noise, const {'noise': 0.0}),
        thick,
      ),
      isNull,
    );
    expect(EffectComposition.foldedStrength(tint, thick), isNull);
  });

  test('folded noise is within three steps of the copy over any screen', () {
    // A pixel as the noise shader leaves it ([fx_noise.frag]).
    double noised(double c, double noise, double lightness, double r) {
      final s =
          (lightness - 2).clamp(-1.0, 0.0) +
          ((lightness.clamp(0.0, 1.0) - (lightness - 2).clamp(-1.0, 0.0)) * r);
      return (c + s * noise * 0.2).clamp(0.0, 1.0);
    }

    var folded = 0;
    for (final a in [0.3, 0.5, 0.65, 0.8, 0.9, 0.95, 0.98]) {
      for (final c in [0.0, 0.07, 0.5, 0.93, 1.0]) {
        for (final amount in [0.05, 0.1, 0.2, 0.4, 1.0]) {
          for (final lightness in [0.0, 0.5, 1.0, 1.5, 2.0]) {
            final effect = Effect(EffectKind.noise, {
              'noise': amount,
              'lightness': lightness,
            });
            final colour = Color.from(alpha: a, red: c, green: c, blue: c);
            final strength = EffectComposition.foldedStrength(effect, colour);
            if (strength == null) continue;
            folded++;
            // Black, white and between under it; the darkest, the
            // lightest and no speckle.
            for (final under in [0.0, 0.02, 0.5, 0.98, 1.0]) {
              for (final r in [0.0, 0.5, 1.0]) {
                final copy =
                    a * colour.r +
                    (1 - a) * noised(under, amount, lightness, r);
                final tile =
                    a * noised(colour.r, strength, lightness, r) +
                    (1 - a) * under;
                expect(
                  (copy - tile).abs(),
                  lessThanOrEqualTo(3 / 255 + 1e-9),
                  reason:
                      'a $a, c $c, noise $amount, lightness $lightness, '
                      'under $under, r $r',
                );
              }
            }
          }
        }
      }
    }
    // Some are folded at all.
    expect(folded, greaterThan(0));
  });

  testWidgets('consecutive glasses on one copy have distinct filters', (
    tester,
  ) async {
    await pumpIn(
      tester,
      Look.defaults.withEffects(Surface.pills, [blur]),
      () => BackdropGroup(
        child: Column(
          children: [
            for (var i = 0; i < 3; i++)
              const SurfaceBox(
                surface: Surface.pills,
                child: SizedBox(width: 100, height: 40),
              ),
          ],
        ),
      ),
    );
    final filters = tester
        .widgetList<BackdropFilter>(find.byType(BackdropFilter))
        .map((f) => f.filter)
        .toList();
    expect(filters, hasLength(3));
    expect(filters.toSet(), hasLength(3));
    // A hair apart, not to be seen.
    for (var i = 0; i < 100; i++) {
      expect(Effects.apart(i), inInclusiveRange(0.999, 1 - 1e-5));
    }
    expect(Effects.headApart, lessThan(Effects.apart(7)));
  });

  test('the head draws what follows its one blur once, over its bands', () {
    final graded = EffectComposition.gradedBlur([tint, blur, noise])!;
    expect(graded.blur, blur);
    expect(graded.after, [tint, noise]);
    // Noise before the blur is blurred with what is under, band by band.
    expect(EffectComposition.gradedBlur([noise, blur]), isNull);
    expect(EffectComposition.gradedBlur([blur, noise, blur]), isNull);
  });

  test('a glass paints colours in the normal blend over its blur', () {
    const own = Color(0x99202020);
    final over = Effect(EffectKind.color, const {'colour': 0x40FFFFFF});
    final drawn = Effects.glassOf([over, blur], own, ratio: 2);
    expect(drawn.stages, Effects.stages([blur], ratio: 2));
    // Its own colour after the effects', as it was laid over them.
    expect(drawn.over, [const Color(0x40FFFFFF), own]);
    expect(drawn.tile, isNull);
    // The multiply still samples the blurred backdrop, but the surface's
    // own tint is a paint and doesn't need to be part of the image filter.
    final multiplied = Effects.glassOf([tint, blur], own, ratio: 2);
    expect(multiplied.stages, Effects.stages([tint, blur], ratio: 2));
    expect(multiplied.over, [own]);
  });

  test(
    'an opaque backdrop needs only one filter for a tinted, darkened blur',
    () {
      final before = Effect(EffectKind.color, {'colour': 0x404378B4});
      final dimmed = blur.withValue('brightness', 0.9);
      final after = Effect(EffectKind.color, {'colour': 0x27EF9943});
      const own = Color(0x671B2337);
      final glass = Effects.glassOf(
        [before, dimmed, after],
        own,
        ratio: 2,
        opaqueBackdrop: true,
      );
      expect(glass.stages, Effects.stages([blur], ratio: 2));
      for (final backdrop in [
        Colors.black,
        Colors.white,
        const Color(0xFF32EF76),
      ]) {
        final expected = Color.alphaBlend(
          own,
          Effects.fillOf([before, dimmed, after], backdrop)!,
        );
        final drawn = Color.alphaBlend(glass.over.single, backdrop);
        expect(drawn.r, closeTo(expected.r, 1 / 255));
        expect(drawn.g, closeTo(expected.g, 1 / 255));
        expect(drawn.b, closeTo(expected.b, 1 / 255));
      }

      for (final (run, opaque) in [
        ([before, dimmed], false),
        ([before, blur.withValue('brightness', 1.2)], true),
        (
          [before.withValue('blend', blendModes.indexOf('overlay')), dimmed],
          true,
        ),
      ]) {
        final drawn = Effects.glassOf(
          run,
          own,
          ratio: 2,
          opaqueBackdrop: opaque,
        );
        expect(drawn.stages, Effects.stages(run, ratio: 2));
        expect(drawn.over, [own]);
      }
    },
  );

  test('a colour before a blur is laid after it where that is the same', () {
    final over = Effect(EffectKind.color, const {'colour': 0x40FFFFFF});
    final overlay = Effect(EffectKind.color, const {'blend': 3});
    final dimmed = Effect(EffectKind.blur, const {'brightness': 0.5});
    expect(EffectComposition.blurFirst([tint, over, blur, noise]), [
      blur,
      tint,
      over,
      noise,
    ]);
    // Overlay bends at each pixel's own brightness.
    expect(EffectComposition.blurFirst([overlay, blur]), [overlay, blur]);
    // Not past anything but a blur, nor a blur that dims after itself.
    expect(EffectComposition.blurFirst([tint, noise, blur]), [
      tint,
      noise,
      blur,
    ]);
    expect(EffectComposition.blurFirst([tint, dimmed]), [tint, dimmed]);
    expect(EffectComposition.blurFirst([blur, tint]), [blur, tint]);
  });

  testWidgets('what stands on a surface keeps its place as the look turns', (
    tester,
  ) async {
    // Built in another place as the surface turned glass, filled or clear,
    // the day below the calendar went back to its first page, and a whole
    // screen under the ground would.
    final text = TextEditingController();
    addTearDown(text.dispose);
    Widget box() => SurfaceBox(
      surface: Surface.panel,
      child: TextField(controller: text),
    );
    await pumpIn(tester, Look.defaults, box);
    final state = tester.state(find.byType(TextField));
    for (final look in [
      Look.defaults.withEffects(Surface.panel, [blur]),
      Look.defaults.withColour(
        Surface.panel,
        Brightness.dark,
        const Color(0x00000000),
      ),
      Look.defaults.withEffects(Surface.panel, [tint, noise]),
      Look.defaults,
    ]) {
      await pumpIn(tester, look, box);
      expect(tester.state(find.byType(TextField)), same(state));
    }
  });
}
