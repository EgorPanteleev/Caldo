import 'package:caldo/widgets/probe_rows.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart';

void main() {
  testWidgets('a message can change under live blur without any scroll', (
    tester,
  ) async {
    ProbeRows.begin();
    addTearDown(ProbeRows.end);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 400);
    addTearDown(tester.view.reset);
    final capture = GlobalKey();
    final color = ValueNotifier(Colors.red);
    final scroll = ScrollController();
    final firstHeight = ValueNotifier(120.0);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first),
        home: Scaffold(
          body: RepaintBoundary(
            key: capture,
            child: Stack(
              children: [
                ProbeList.builder(
                  controller: scroll,
                  cacheExtent: 720,
                  itemCount: 40,
                  itemBuilder: (context, i) => ValueListenableBuilder<double>(
                    valueListenable: firstHeight,
                    builder: (context, h, child) => SizedBox(
                      height: i == 0
                          ? h
                          : i == 1
                          ? 240 - h
                          : 120,
                      child: child,
                    ),
                    child: RepaintBoundary(
                      child: ValueListenableBuilder(
                        valueListenable: color,
                        builder: (context, c, child) =>
                            ColoredBox(color: i.isEven ? c : Colors.green),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  height: 100,
                  top: 0,
                  child: Builder(
                    builder: (context) =>
                        probeGlass(context, 12, const SizedBox.expand()),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    Future<Color> sample() async {
      await tester.pump();
      final box =
          capture.currentContext!.findRenderObject() as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final img = await box.toImage();
        final data = (await img.toByteData())!;
        final index = (50 * img.width + 154) * 4;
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
    // A small scroll reuses the full-resolution image and its blur.
    ProbeRows.clearStats();
    scroll.jumpTo(5);
    expect((await sample()).r, greaterThan(.8));
    expect(ProbeRows.captures, 0);
    expect(ProbeRows.misses, 0);
    // Swap space inside one image without changing its total height.
    firstHeight.value = 10;
    expect((await sample()).g, greaterThan(.6));
    firstHeight.value = 120;
    expect((await sample()).r, greaterThan(.8));
    color.value = Colors.blue;
    expect((await sample()).b, greaterThan(.8));
    scroll.jumpTo(120);
    expect((await sample()).g, greaterThan(.6));
    // Replace the visible rows, then go back through an evicted strip.
    for (final row in [10, 23, 34, 11]) {
      scroll.jumpTo(row * 120.0);
      final tint = await sample();
      expect(row.isEven ? tint.b : tint.g, greaterThan(.6));
      expect(ProbeRows.tiles.length, lessThanOrEqualTo(12));
    }
    scroll.jumpTo(0);
    expect((await sample()).b, greaterThan(.8));
    await tester.pumpWidget(const SizedBox.shrink());

    firstHeight.dispose();
    color.dispose();
    scroll.dispose();
  });
}
