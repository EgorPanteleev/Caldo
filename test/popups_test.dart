import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/widgets/popups.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Dialogs, menus, snack bars and the dim behind them are drawn on the
/// popups', the menus' and the dim's surfaces: as built until those are set,
/// and through them once they are.
void main() {
  tearDown(() => Look.current = Look.defaults);

  Future<BuildContext> pump(WidgetTester tester) async {
    late BuildContext inside;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first),
        builder: (context, child) => AppMessenger(child: child!),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              inside = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    return inside;
  }

  SurfaceBox boxOf(WidgetTester tester, Surface surface) => tester
      .widgetList<SurfaceBox>(find.byType(SurfaceBox))
      .singleWhere((box) => box.surface == surface);

  Future<void> openDialog(WidgetTester tester) async {
    final context = await pump(tester);
    showAppDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete?'),
        content: const Text('It goes for good.'),
        actions: [TextButton(onPressed: () {}, child: const Text('Delete'))],
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a dialog is drawn on the popups, in the panel as built', (
    tester,
  ) async {
    await openDialog(tester);
    expect(find.text('Delete?'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    final box = boxOf(tester, Surface.popups);
    final drawn = SurfaceBox.drawnOf(
      tester.element(find.byWidget(box)),
      Surface.popups,
      colour: box.colour,
      glass: box.glass,
      effects: box.effects,
    );
    // As built: the panel's grey, plain, and the dialog's own fill clear.
    expect(drawn.colour, AppPalette.dark.panel);
    expect(drawn.glass, isFalse);
    expect(drawn.effects, isEmpty);
    final material = tester.widget<Material>(
      find
          .ancestor(of: find.byWidget(box), matching: find.byType(Material))
          .first,
    );
    expect(material.color, Colors.transparent);
  });

  testWidgets('a dialog takes the popups as set: glass, with a blur', (
    tester,
  ) async {
    Look.current = Look.defaults.withGlass(Surface.popups, true).withEffects(
      Surface.popups,
      [
        Effect(EffectKind.blur, const {'radius': 20.0}),
      ],
    );
    await openDialog(tester);
    expect(find.byType(BackdropFilter), findsWidgets);
  });

  testWidgets('the dim is plain black as built, a blur once set', (
    tester,
  ) async {
    await openDialog(tester);
    // As built, the route's own colour and no blur.
    expect(find.byType(BackdropFilter), findsNothing);
    Navigator.of(tester.element(find.text('Delete?'))).pop();
    await tester.pumpAndSettle();

    Look.current = Look.defaults.withGlass(Surface.dim, true).withEffects(
      Surface.dim,
      [
        Effect(EffectKind.blur, const {'radius': 12.0}),
      ],
    );
    await openDialog(tester);
    expect(boxOf(tester, Surface.dim), isNotNull);
    expect(find.byType(BackdropFilter), findsOneWidget);
    // The screen behind still takes a tap that closes the dialog.
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('Delete?'), findsNothing);
  });

  testWidgets('a menu is drawn on the menus, its items still chosen', (
    tester,
  ) async {
    final context = await pump(tester);
    final chosen = showAppMenu<int>(
      context: context,
      position: const RelativeRect.fromLTRB(20, 20, 20, 20),
      items: const [
        PopupMenuItem(value: 1, child: Text('One')),
        PopupMenuItem(value: 2, child: Text('Two')),
      ],
    );
    await tester.pumpAndSettle();
    expect(boxOf(tester, Surface.menus).colour, AppPalette.dark.panelHi);
    await tester.tap(find.text('Two'));
    await tester.pumpAndSettle();
    expect(await chosen, 2);
  });

  testWidgets('a snack bar is drawn on the menus', (tester) async {
    final context = await pump(tester);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Saved')));
    await tester.pumpAndSettle();
    expect(find.text('Saved'), findsOneWidget);
    expect(boxOf(tester, Surface.menus), isNotNull);
    final bar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(bar.backgroundColor, Colors.transparent);
  });

  testWidgets('a snack bar with an action is left as it is', (tester) async {
    final context = await pump(tester);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Gone'),
        action: SnackBarAction(label: 'Undo', onPressed: () {}),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SurfaceBox), findsNothing);
  });
}
