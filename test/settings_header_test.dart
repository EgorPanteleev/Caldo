import 'dart:ui' show ImageFilter;

import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/screens/settings_screen.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/look_preset.dart';
import 'package:caldo/widgets/glass.dart';
import 'package:caldo/widgets/screen_header.dart';
import 'package:caldo/widgets/settings_blur.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(SettingsBlur.load);
  testWidgets('Settings stays centered while the first row fades behind it', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1080, 2745);
    tester.view.devicePixelRatio = 2.75;
    tester.view.padding = const FakeViewPadding(top: 96);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => SettingsProvider(),
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final title = find.byKey(screenTitleKey);
    final row = find.text('Screens');
    final center = tester.getCenter(title);
    final start = tester.getCenter(row);
    expect(center.dx, tester.getCenter(find.byType(SettingsScreen)).dx);
    expect(center.dy, greaterThan(96 / 2.75));
    double radius() => ImageFilter.isShaderFilterSupported
        ? tester.widget<SettingsBlur>(find.byType(SettingsBlur)).radius
        : tester.widget<GradedBlur>(find.byType(GradedBlur)).most;
    final restingRadius = radius();
    expect(restingRadius, greaterThan(0));

    final list = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    expect(list.maxScrollExtent, greaterThanOrEqualTo(64));
    Future<void> scroll(double offset) async {
      list.jumpTo(offset);
      await tester.pumpAndSettle();
      expect(tester.getCenter(title), center);
      expect(tester.getCenter(row).dy, closeTo(start.dy - offset, 0.01));
      expect(radius(), restingRadius);
    }

    await scroll(32);
    await scroll(64);
    expect(
      tester.getRect(find.byType(BackdropFilter).first).top,
      lessThan(center.dy),
    );
    expect(row.hitTestable(), findsNothing);
    await scroll(0);
    expect(row.hitTestable(), findsOneWidget);
  });

  testWidgets(
    'Midnight Glass stays steady on short drags and fades without seams',
    (tester) async {
      const ratio = 3.0;
      tester.view.physicalSize = const Size(300, 240) * ratio;
      tester.view.devicePixelRatio = ratio;
      tester.view.padding = const FakeViewPadding(top: 96);
      addTearDown(tester.view.reset);
      addTearDown(() => Look.current = Look.defaults);
      final preset = LookPreset.builtIn.firstWhere(
        (p) => p.name == 'Midnight Glass',
      );
      Look.current = preset.look;
      final key = GlobalKey();
      final list = ScrollController();
      addTearDown(list.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(preset.accent, look: preset.look),
          home: RepaintBoundary(
            key: key,
            child: GlassTop.tall(
              frosted: true,
              head: const SizedBox.shrink(),
              body: ListView(
                controller: list,
                padding: EdgeInsets.zero,
                children: const [
                  SizedBox(
                    height: 600,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: ColoredBox(color: Colors.black)),
                        Expanded(child: ColoredBox(color: Colors.white)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      List<int>? resting;
      for (final offset in [0.0, 16.0, 37.0, 24.0, 64.0]) {
        list.jumpTo(offset);
        await tester.pumpAndSettle();
        expect(find.byType(BackdropFilter), findsOneWidget);
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: ratio);
          try {
            final data = (await image.toByteData())!;
            // Scrolling parallel to the edge leaves the backdrop unchanged.
            // Neither its blur width nor its tint should vary with the offset.
            final status = [
              for (var x = 0; x < image.width; x++)
                data.getUint32(4 * (60 * image.width + x)),
            ];
            resting ??= status;
            expect(status, resting, reason: 'Scroll offset $offset');

            // On a flat dark background, rounding whole rows of the tint
            // to one colour leaves stripes even with a smooth blur radius.
            double blue(int y) {
              var sum = 0;
              for (var x = 60; x < 300; x++) {
                sum += data.getUint8(4 * (y * image.width + x) + 2);
              }
              return sum / 240;
            }

            for (var y = 110; y < 270; y++) {
              expect(
                (blue(y + 1) - blue(y)).abs(),
                lessThan(0.5),
                reason: 'Dark gradient band at y=$y',
              );
            }

            int red(int x, int y) => data.getUint8(4 * (y * image.width + x));
            // A step edge reveals both changes in blur width near the edge
            // and changes in brightness on the flat white side.
            final middle = image.width ~/ 2;
            for (final dx in [5, 12, 180]) {
              final x = middle + dx;
              final values = [for (var y = 98; y <= 280; y++) red(x, y)];
              expect(values.last, greaterThan(250));
              for (var i = 1; i < values.length; i++) {
                expect(
                  (values[i] - values[i - 1]).abs(),
                  lessThanOrEqualTo(8),
                  reason: 'Visible step at x=$x, y=${98 + i}',
                );
              }
            }
            expect(red(middle + 5, 110), lessThan(red(middle + 180, 110) - 30));
          } finally {
            image.dispose();
          }
        });
      }
    },
    skip: !ImageFilter.isShaderFilterSupported,
  );
}
