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
    expect(find.byType(BackdropFilter), findsNothing);

    final list = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    expect(list.maxScrollExtent, greaterThanOrEqualTo(64));
    Future<void> scroll(double offset) async {
      list.jumpTo(offset);
      await tester.pumpAndSettle();
      expect(tester.getCenter(title), center);
      expect(tester.getCenter(row).dy, closeTo(start.dy - offset, 0.01));
    }

    await scroll(32);
    double radius() => ImageFilter.isShaderFilterSupported
        ? tester.widget<SettingsBlur>(find.byType(SettingsBlur)).radius
        : tester.widget<GradedBlur>(find.byType(GradedBlur)).most;
    final partial = radius();
    expect(partial, greaterThan(0));
    await scroll(64);
    expect(radius(), greaterThan(partial));
    expect(
      tester.getRect(find.byType(BackdropFilter).first).top,
      lessThan(center.dy),
    );
    expect(row.hitTestable(), findsNothing);
    await scroll(0);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(row.hitTestable(), findsOneWidget);
  });

  testWidgets(
    'Midnight Glass fades contrast and tint without horizontal seams',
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
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [Colors.black, Colors.white],
                          stops: [0.5, 0.5],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      list.jumpTo(64);
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsOneWidget);
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: ratio);
        try {
          final data = (await image.toByteData())!;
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
    },
    skip: !ImageFilter.isShaderFilterSupported,
  );
}
