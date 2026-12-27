import 'dart:ui' show ImageFilter;
import 'package:caldo/widgets/probe_rows.dart';
import 'package:caldo/widgets/sliver_surface.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/widgets/scroll_glass.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart';

void main() {
  for (final reverse in [false, true]) {
    testWidgets(
      'live glass moves the shared layer and preserves taps, reverse $reverse',
      (tester) async {
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize = const Size(640, 1200);
        addTearDown(tester.view.reset);
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        int? tapped;
        Widget page(bool enabled) => MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: ScrollGlass(
            enabled: enabled,
            child: GlassBody(
              child: CustomScrollView(
                controller: scroll,
                anchor: reverse ? 1 : 0,
                center: reverse ? const ValueKey('end') : null,
                slivers: [
                  GlassSliver.builder(
                    itemCount: 40,
                    itemBuilder: (_, i) => GlassRow(
                      replay: true,
                      child: GestureDetector(
                        onTap: () => tapped = i,
                        child: SizedBox(
                          height: 100,
                          child: ColoredBox(
                            color: i.isEven ? Colors.blue : Colors.green,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (reverse) const SliverToBoxAdapter(key: ValueKey('end')),
                ],
              ),
            ),
          ),
        );
        await tester.pumpWidget(page(true));
        final sliver = tester.renderObject<RenderSliverList>(
          find.byType(GlassSliver),
        );
        final shift = sliver.debugLayer! as OffsetLayer;
        final row = shift.firstChild! as OffsetLayer;
        final origin = shift.offset;
        final at = row.offset;
        final engine = row.engineLayer;
        expect(engine, isNotNull);
        final point = Offset(160, reverse ? 480 : 120);
        await tester.tapAt(point);
        expect(tapped, 1);
        final delta = reverse ? -90.0 : 90.0;
        scroll.jumpTo(delta);
        await tester.pump();
        expect(sliver.debugLayer, same(shift));
        expect(shift.offset.dy, closeTo(origin.dy - delta, .01));
        expect(shift.firstChild, same(row));
        expect(row.offset, at);
        expect(row.engineLayer, same(engine));
        await tester.tapAt(point);
        expect(tapped, 2);

        // Dark keeps the same scroll position without the extra layer.
        await tester.pumpWidget(page(false));
        expect(sliver.debugLayer, isNull);
        expect(scroll.offset, delta);
        tapped = null;
        await tester.tapAt(point);
        expect(tapped, 2);
        await tester.pumpWidget(page(true));
        expect(sliver.debugLayer, isA<OffsetLayer>());
        expect(scroll.offset, delta);
      },
    );
  }

  for (final mode in [
    'Picture',
    'Cached',
    'Reverse',
    'Composite',
    'Group',
    'Day',
  ]) {
    final grouped = mode == 'Group';
    final day = mode == 'Day';
    final reverse = mode == 'Reverse';
    testWidgets(
      '$mode keeps the blur live when content changes without scrolling',
      (tester) async {
        final profile = GlassProfile();
        GlassProfile.current = profile;
        addTearDown(() => GlassProfile.current = null);
        if (grouped) ProbeRows.begin();
        addTearDown(ProbeRows.end);
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize = const Size(640, 1200);
        addTearDown(tester.view.reset);
        final capture = GlobalKey();
        final color = ValueNotifier(Colors.red);
        final scroll = ScrollController();
        void jump(double offset) => scroll.jumpTo(reverse ? -offset : offset);
        final firstHeight = ValueNotifier(120.0);
        Widget row(BuildContext context, int i) {
          final fill = ValueListenableBuilder(
            valueListenable: color,
            builder: (context, c, child) => ColoredBox(
              color: i.isOdd
                  ? Colors.green
                  : day
                  ? const Color(0x03000000)
                  : c,
            ),
          );
          return ValueListenableBuilder<double>(
            valueListenable: firstHeight,
            builder: (context, h, child) => SizedBox(
              height: i == 0
                  ? h
                  : i == 1
                  ? 240 - h
                  : 120,
              child: child,
            ),
            child: mode == 'Composite' || grouped
                ? RepaintBoundary(child: fill)
                : fill,
          );
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(AppAccent.presets.first),
            home: ScrollGlass(
              enabled: !grouped,
              child: Scaffold(
                body: RepaintBoundary(
                  key: capture,
                  child: Stack(
                    children: [
                      if (grouped)
                        ProbeList.builder(
                          controller: scroll,
                          cacheExtent: 720,
                          itemCount: 40,
                          itemBuilder: row,
                        )
                      else if (day)
                        GlassBody(
                          child: CustomScrollView(
                            controller: scroll,
                            slivers: [
                              SliverPadding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                sliver: ValueListenableBuilder(
                                  valueListenable: color,
                                  builder: (context, colour, child) =>
                                      SliverSurface(
                                        surface: Surface.panel,
                                        colour: colour,
                                        radius: BorderRadius.circular(14),
                                        sliver: child!,
                                      ),
                                  child: SliverList.builder(
                                    itemCount: 40,
                                    itemBuilder: (context, i) => GlassRow(
                                      replay: true,
                                      child: row(context, i),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      else if (reverse)
                        GlassBody(
                          child: CustomScrollView(
                            controller: scroll,
                            anchor: 1,
                            center: const ValueKey('end'),
                            slivers: [
                              GlassSliver.builder(
                                itemCount: 40,
                                itemBuilder: (context, i) =>
                                    GlassRow(child: row(context, i)),
                              ),
                              const SliverToBoxAdapter(key: ValueKey('end')),
                            ],
                          ),
                        )
                      else
                        GlassBody(
                          child: GlassList.builder(
                            controller: scroll,
                            itemCount: 40,
                            itemBuilder: (context, i) => GlassRow(
                              replay: mode == 'Picture',
                              child: row(context, i),
                            ),
                          ),
                        ),
                      Positioned(
                        left: 0,
                        right: 0,
                        height: 100,
                        top: reverse ? 500 : 0,
                        child: Builder(
                          builder: (context) => grouped
                              ? probeGlass(context, 12, const SizedBox.expand())
                              : GlassSample(
                                  source: ScrollGlass.of(context)!,
                                  sigma: 12,
                                  filter: ImageFilter.blur(
                                    sigmaX: 12,
                                    sigmaY: 12,
                                  ),
                                  child: const SizedBox.expand(),
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        Future<Color> sample() async {
          await tester.pump();
          if (!grouped) {
            expect(
              tester.layers.whereType<GlassLayer>().single.sampled,
              isTrue,
            );
          }
          final box =
              capture.currentContext!.findRenderObject()
                  as RenderRepaintBoundary;
          return (await tester.runAsync(() async {
            final img = await box.toImage();
            final data = (await img.toByteData())!;
            final index = ((reverse ? 550 : 50) * img.width + 154) * 4;
            final c = Color.fromARGB(
              255,
              data.getUint8(index),
              data.getUint8(index + 1),
              data.getUint8(index + 2),
            );
            img.dispose();
            return c;
          }))!;
        }

        expect((await sample()).r, greaterThan(.8));
        if (mode == 'Picture' || day) {
          expect(profile.pictures, greaterThan(0));
          expect(profile.captures, 0);
        } else if (!grouped) {
          expect(profile.captures, greaterThan(0));
          expect(profile.pixels, greaterThan(0));
        }
        if (!grouped) {
          // Repainting the edge effect or another ancestor should not
          // invalidate the row pixels or their blur at a fixed offset.
          final strips = profile.strips;
          expect(strips, greaterThan(0));
          tester.renderObject(find.byType(GlassBody)).markNeedsPaint();
          expect((await sample()).r, greaterThan(.8));
          expect(profile.strips, strips);
        }
        // A small scroll reuses the previous blur.
        ProbeRows.clearStats();
        final captures = profile.captures;
        jump(5);
        expect((await sample()).r, greaterThan(.8));
        if (mode == 'Cached') {
          expect(profile.captures - captures, lessThanOrEqualTo(1));
        }
        if (grouped) {
          expect(ProbeRows.captures, 0);
          expect(ProbeRows.strips.misses, 0);
        }
        if (mode == 'Picture') {
          // Crossing a row boundary within a strip reuses the already
          // painted neighbour, including when reversing direction.
          final strips = profile.strips;
          jump(125);
          expect((await sample()).g, greaterThan(.6));
          jump(5);
          expect((await sample()).r, greaterThan(.8));
          expect(profile.strips, strips);
        }
        // At the boundary the glass must mix both rows, even in motion.
        jump(70);
        final mixed = await sample();
        expect(mixed.r, greaterThan(.25));
        expect(mixed.g, greaterThan(.25));
        jump(5);
        // Swap space inside one image without changing its total height.
        firstHeight.value = 10;
        expect((await sample()).g, greaterThan(.6));
        firstHeight.value = 120;
        expect((await sample()).r, greaterThan(.8));
        color.value = Colors.blue;
        expect((await sample()).b, greaterThan(.8));
        jump(120);
        expect((await sample()).g, greaterThan(.6));
        // Replace the visible rows, then go back through an evicted strip.
        for (final row in [10, 23, 34, 11]) {
          jump(row * 120.0);
          final tint = await sample();
          expect(row.isEven ? tint.b : tint.g, greaterThan(.6));
          if (grouped) expect(ProbeRows.tiles.length, lessThanOrEqualTo(12));
        }
        jump(0);
        expect((await sample()).b, greaterThan(.8));
        if (mode == 'Picture') {
          expect(profile.captures, 0);
          expect(profile.pixels, 0);
          expect(profile.activations, 1);
        }
        await tester.pumpWidget(const SizedBox.shrink());

        firstHeight.dispose();
        color.dispose();
        scroll.dispose();
      },
    );
  }

  Future<void> checkGlass(WidgetTester tester, {required bool replay}) async {
    final profile = GlassProfile();
    GlassProfile.current = profile;
    addTearDown(() => GlassProfile.current = null);
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(960, 1800);
    addTearDown(tester.view.reset);
    final capture = GlobalKey();
    final footer = ValueNotifier(0.0);
    addTearDown(footer.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first),
        home: ScrollGlass(
          enabled: true,
          child: RepaintBoundary(
            key: capture,
            child: Stack(
              fit: StackFit.expand,
              children: [
                GlassBody(
                  child: GlassList.builder(
                    itemCount: 2,
                    itemBuilder: (_, i) => i == 0
                        ? GlassRow(
                            replay: replay,
                            child: CustomPaint(
                              size: const Size(320, 600),
                              painter: _FineLines(),
                            ),
                          )
                        : ValueListenableBuilder(
                            valueListenable: footer,
                            builder: (_, height, _) => SizedBox(height: height),
                          ),
                  ),
                ),
                Builder(
                  builder: (context) => GlassSample(
                    source: ScrollGlass.of(context)!,
                    sigma: 16,
                    filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                    child: const SizedBox.expand(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    Future<int Function(int, int)> readPixels() async {
      final box = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(capture),
      );
      return (await tester.runAsync(() async {
        final image = await box.toImage();
        try {
          final data = (await image.toByteData())!;
          final width = image.width;
          return (int x, int y) => data.getUint8((y * width + x) * 4);
        } finally {
          image.dispose();
        }
      }))!;
    }

    expect(tester.layers.whereType<GlassLayer>().single.sampled, isTrue);
    expect(replay ? profile.pictures : profile.captures, greaterThan(0));
    final sample = await readPixels();
    expect(sample(0, 0), greaterThan(245));
    expect(sample(319, 599), greaterThan(245));
    expect(sample(160, 288), closeTo(128, 12));
    // Ink 12 points above or below the join must blur into both strips.
    for (final x in [48, 272]) {
      expect(sample(x, 288), greaterThan(30));
      expect(sample(x, 288), closeTo(sample(x, 287), 10));
    }
    expect(sample(160, 420), closeTo(128, 16));

    // The row did not change, but its foot now blends into the ground.
    footer.value = 100;
    await tester.pump();
    final updated = await readPixels();
    expect(updated(160, 599), closeTo(140, 16));
  }

  testWidgets(
    'glass mirrors the list edges and averages thin strokes',
    (tester) => checkGlass(tester, replay: false),
  );
  testWidgets(
    'replayed strokes blur continuously across strip joins',
    (tester) => checkGlass(tester, replay: true),
  );

  testWidgets(
    'moving pages have independent samples and an oversized row falls back locally',
    (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(720, 1240);
      addTearDown(tester.view.reset);
      Widget page(double height) => Expanded(
        child: ScrollGlass(
          enabled: true,
          child: Stack(
            children: [
              GlassBody(
                child: ListView(
                  children: [
                    GlassRow(
                      child: SizedBox(
                        height: height,
                        child: const ColoredBox(color: Colors.blue),
                      ),
                    ),
                  ],
                ),
              ),
              Builder(
                builder: (context) => GlassSample(
                  source: ScrollGlass.of(context)!,
                  sigma: 10,
                  filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                  child: const SizedBox(height: 40, width: 120),
                ),
              ),
            ],
          ),
        ),
      );
      Future<void> check(double height, bool first) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(AppAccent.presets.first),
            home: Row(children: [page(height), page(120)]),
          ),
        );
        final samples = tester.layers.whereType<GlassLayer>().toList();
        expect(samples, hasLength(2));
        expect(samples.first.source, isNot(same(samples.last.source)));
        expect(samples.map((e) => e.sampled), [first, true]);
      }

      await check(120, true);
      await check(3000, false);
      await check(120, true);
    },
  );
}

class _FineLines extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()..color = Colors.white;
    canvas.drawColor(Colors.black, BlendMode.src);
    // A black/white edge at the join and one on either side of it.
    canvas.drawRect(const Rect.fromLTWH(0, 0, 96, 276), ink);
    canvas.drawRect(const Rect.fromLTWH(96, 0, 128, 288), ink);
    canvas.drawRect(const Rect.fromLTWH(224, 300, 96, 50), ink);
    // Equal black and white strokes aligned so a single sample per two
    // points sees only white.
    for (var x = 0.5; x < size.width; x += 2) {
      canvas.drawRect(Rect.fromLTWH(x, 350, 1, 150), ink);
    }
    canvas.drawRect(const Rect.fromLTWH(0, 500, 320, 100), ink);
  }

  @override
  bool shouldRepaint(_FineLines oldDelegate) => false;
}
