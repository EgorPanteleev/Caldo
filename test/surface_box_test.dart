import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/widgets/background_surface.dart';
import 'package:caldo/widgets/date_time_pickers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A surface set in Settings › Appearance › Surfaces reaches the app, not
/// only the page's example: a sheet opened as the app opens one
/// (`showAppSheet`) is drawn with the popups' colour, as a glass once they
/// are made one, and over the dim as set.
void main() {
  tearDown(() => Look.current = Look.defaults);

  const red = Color(0xFFB03030);

  testWidgets('Liquid Glass lets the backdrop through the stock tint', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first),
        home: Builder(
          builder: (here) {
            context = here;
            return const SizedBox.expand();
          },
        ),
      ),
    );
    SurfaceDrawn panel() =>
        SurfaceBox.drawnOf(context, Surface.panel, colour: red);
    expect(panel().colour, red);
    Look.current = Look.defaults.withEffects(Surface.panel, [
      Effect(EffectKind.refraction),
    ]);
    expect(panel().glass, isTrue);
    expect(panel().colour.a, closeTo(0.45, 0.001));
    Look.current = Look.current.withColour(Surface.panel, Brightness.dark, red);
    expect(panel().colour, red);
  });

  testWidgets('Screens blends the same on a tab and on its own route', (
    tester,
  ) async {
    const colour = Color(0x8017212B);
    const frame = ValueKey('frame');
    final look = Look.defaults.withColour(
      Surface.ground,
      Brightness.dark,
      colour,
    );
    Look.current = look;

    await tester.pumpWidget(
      RepaintBoundary(
        key: frame,
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first, look: look),
          home: AppScaffold(
            body: AppScaffold(
              body: Builder(
                builder: (context) => Center(
                  child: TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (context) => AppScaffold(
                          backgroundColor: AppTheme.of(context).bg,
                          body: const SizedBox.expand(),
                        ),
                      ),
                    ),
                    child: const Text('Open details'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    Future<int> background() async {
      final pixel = await tester.runAsync(() async {
        final image = await captureImage(tester.element(find.byKey(frame)));
        final bytes = await image.toByteData();
        image.dispose();
        return bytes!.getUint32(0);
      });
      return pixel!;
    }

    final tab = await background();
    await tester.tap(find.text('Open details'));
    await tester.pumpAndSettle();
    expect(await background(), tab);
    expect(tab & 0xFF, 0xFF);
    expect(tab, isNot(0x17212BFF), reason: 'Screens opacity still applies');
  });

  testWidgets('Calendar uses custom Screens until it has its own look', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first),
        home: Builder(
          builder: (here) {
            context = here;
            return const SizedBox.expand();
          },
        ),
      ),
    );
    Color calendar() => SurfaceBox.drawnOf(context, Surface.calendar).colour;

    expect(calendar(), AppColors.darkBg);
    Look.current = Look.defaults.withColour(
      Surface.ground,
      Brightness.dark,
      red,
    );
    expect(calendar(), Colors.transparent);
    const calendarColour = Color(0xFF4CAF50);
    Look.current = Look.current.withColour(
      Surface.calendar,
      Brightness.dark,
      calendarColour,
    );
    expect(calendar(), calendarColour);
  });

  Future<void> openSheet(WidgetTester tester, Look look) async {
    Look.current = look;
    // A new app each time, so the last one's sheet is not left open.
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: AppTheme.dark(AppAccent.presets.first, look: look),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showAppSheet<void>(
                  context,
                  child: const SizedBox(height: 120, child: Text('Sheet')),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Sheet'), findsOneWidget);
  }

  Iterable<Color?> fillsIn(WidgetTester tester) => tester
      .widgetList<DecoratedBox>(
        find.descendant(
          of: find.byType(PickerSheet),
          matching: find.byType(DecoratedBox),
        ),
      )
      .map(
        (box) => switch (box.decoration) {
          BoxDecoration(:final color) => color,
          _ => null,
        },
      );

  testWidgets('a sheet is filled with the popups\' colour as set', (
    tester,
  ) async {
    // As built: the ground's black.
    await openSheet(tester, Look.defaults);
    expect(fillsIn(tester), isNot(contains(red)));

    // Set, with no effects, it is a plain fill of that colour.
    await openSheet(
      tester,
      Look.defaults
          .withColour(Surface.popups, Brightness.dark, red)
          .withEffects(Surface.popups, const []),
    );
    expect(fillsIn(tester), contains(red));
    expect(
      find.descendant(
        of: find.byType(PickerSheet),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
  });

  testWidgets('popups with a blur are a glass over what is under', (
    tester,
  ) async {
    await openSheet(
      tester,
      Look.defaults
          .withColour(
            Surface.popups,
            Brightness.dark,
            red.withValues(alpha: 0.5),
          )
          .withEffects(Surface.popups, [Effect(EffectKind.blur)]),
    );
    expect(
      find.descendant(
        of: find.byType(PickerSheet),
        matching: find.byType(BackdropFilter),
      ),
      findsWidgets,
    );
  });

  Color? dimOf(WidgetTester tester) => tester
      .widgetList<ModalBarrier>(find.byType(ModalBarrier))
      .map((barrier) => barrier.color)
      .lastWhere((colour) => colour != null, orElse: () => null);

  testWidgets('the dim behind a sheet is the dim as set', (tester) async {
    // As built: black, at the alpha the sheet was built with.
    await openSheet(tester, Look.defaults);
    expect(dimOf(tester), Colors.black54);

    const blue = Color(0x99102040);
    await openSheet(
      tester,
      Look.defaults.withColour(Surface.dim, Brightness.dark, blue),
    );
    expect(dimOf(tester), blue);

    // With a blur, it frosts the screen behind the sheet.
    await openSheet(
      tester,
      Look.defaults.withEffects(Surface.dim, [Effect(EffectKind.blur)]),
    );
    expect(
      find.descendant(
        of: find.byType(Stack),
        matching: find.byType(BackdropFilter),
      ),
      findsWidgets,
    );
  });
}
