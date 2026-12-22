import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/page_slide.dart';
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

  Future<void> checkChatPopupOpening(
    WidgetTester tester,
    Finder content, {
    required int closingMilliseconds,
  }) async {
    await tester.pump();
    final route = ModalRoute.of(tester.element(content))!;
    expect(route.transitionDuration, const Duration(milliseconds: 280));
    expect(
      route.reverseTransitionDuration,
      Duration(milliseconds: closingMilliseconds),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(route.animation!.status, AnimationStatus.forward);
    await tester.pump(const Duration(milliseconds: 100));
    expect(route.animation!.isCompleted, isTrue);
  }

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
    Look.current = Look.defaults.withEffects(Surface.popups, [
      Effect(EffectKind.blur, const {'radius': 20.0}),
    ]);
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

    Look.current = Look.defaults.withEffects(Surface.dim, [
      Effect(EffectKind.blur, const {'radius': 12.0}),
    ]);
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

  testWidgets('message menu opens beside the bubble and fits above the foot', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final context = await pump(tester);
    final menu = find.byWidgetPredicate(
      (widget) => widget is SurfaceBox && widget.surface == Surface.menus,
    );
    late Future<int?> chosen;
    Future<void> openAt(double top) async {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: Stack(
              children: [
                Positioned(
                  top: top,
                  right: 12,
                  child: const SizedBox(
                    key: ValueKey('bubble'),
                    width: 100,
                    height: 40,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      chosen = showMessageMenu<int>(
        bubble: tester.element(find.byKey(const ValueKey('bubble'))),
        items: const [PopupMenuItem(value: 1, child: Text('Copy'))],
      );
      await checkChatPopupOpening(tester, menu, closingMilliseconds: 160);
    }

    await openAt(580);
    expect(boxOf(tester, Surface.menus).radius, BorderRadius.circular(28));
    expect(tester.getRect(menu).bottom, lessThan(580));
    expect(tester.getRect(menu).right, 348);
    await tester.tapAt(const Offset(20, 100));
    await tester.pumpAndSettle();
    expect(await chosen, isNull);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();

    await openAt(80);
    expect(tester.getRect(menu).top, greaterThan(120));
    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();
    expect(await chosen, 1);
  });

  testWidgets('the chat header menu grows into a rounded menu', (tester) async {
    final context = await pump(tester);
    const anchor = Rect.fromLTWH(700, 24, 64, 36);
    final chosen = showCornerMenu<int>(
      context: context,
      anchor: anchor,
      items: const [PopupMenuItem(value: 1, child: Text('Rename'))],
    );
    final card = find.byWidgetPredicate(
      (widget) => widget is Material && widget.type == MaterialType.card,
    );
    await tester.pump();
    final openingShape = tester.widget<Material>(card).shape!;
    expect(openingShape.getOuterPath(tester.getRect(card)).getBounds(), anchor);

    final item = find.text('Rename');
    await checkChatPopupOpening(tester, item, closingMilliseconds: 160);
    final shape = tester.widget<Material>(card).shape as RoundedRectangleBorder;
    expect(shape.borderRadius, BorderRadius.circular(28));
    expect(tester.getTopRight(card), anchor.topRight);
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(await chosen, 1);
  });

  testWidgets('the chat header menu snaps open with reduced motion', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final context = await pump(tester);
    showCornerMenu<int>(
      context: context,
      anchor: const Rect.fromLTWH(700, 24, 64, 36),
      items: const [PopupMenuItem(value: 1, child: Text('Rename'))],
    );
    await tester.pump();
    final route = ModalRoute.of(tester.element(find.text('Rename')))!;
    expect(route.transitionDuration, Duration.zero);
    expect(route.reverseTransitionDuration, Duration.zero);
    expect(route.animation!.isCompleted, isTrue);
  });

  testWidgets('an island popup stays usable as the window shrinks', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 700);
    tester.view.viewPadding = const FakeViewPadding(left: 14, right: 20);
    addTearDown(tester.view.reset);
    final context = await pump(tester);
    final chosen = showIslandPopup<bool>(
      context: context,
      anchor: const Rect.fromLTWH(650, 64, 440, 36),
      child: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Done'),
        ),
      ),
    );
    final popup = find.byType(SurfaceBox);
    await checkChatPopupOpening(tester, popup, closingMilliseconds: 150);
    final reveal = tester.widget<ClipRRect>(
      find.byWidgetPredicate(
        (widget) => widget is ClipRRect && widget.clipper is IslandReveal,
      ),
    );
    expect(reveal.clipper!.getClip(tester.getSize(popup)).tlRadiusX, 28);
    expect(tester.getTopLeft(popup).dx, 650);
    expect(tester.getSize(popup).width, 440);

    tester.view.physicalSize = const Size(800, 700);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(popup).dx, 332);
    expect(tester.getSize(popup).width, 440);

    tester.view.physicalSize = const Size(360, 700);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(popup), const Offset(22, 64));
    expect(tester.getSize(popup).width, 310);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(await chosen, isTrue);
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

  testWidgets('pages, sheets and menus come and go quickly, only moved', (
    tester,
  ) async {
    final context = await pump(tester);
    ModalRoute<void>? routeOf(Finder finder) =>
        ModalRoute.of(tester.element(finder));

    // A page slides in within a fifth of a second and a bit, and is never
    // faded: nothing it is drawn through is drawn aside.
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const Text('Page')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final page = routeOf(find.text('Page'))!;
    expect(page.transitionDuration, const Duration(milliseconds: 220));
    expect(page.reverseTransitionDuration, const Duration(milliseconds: 180));
    expect(
      find.ancestor(
        of: find.text('Page'),
        matching: find.byType(FadeTransition),
      ),
      findsNothing,
    );
    expect(
      find.ancestor(
        of: find.text('Page'),
        matching: find.byType(SlideTransition),
      ),
      findsWidgets,
    );
    await tester.pump(const Duration(milliseconds: 130));
    expect(page.animation!.isCompleted, isTrue);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();

    showDimmedSheet<void>(
      context: context,
      builder: (_) => const Text('Sheet'),
    );
    await tester.pump();
    final sheet = routeOf(find.text('Sheet'))!;
    expect(sheet.transitionDuration, const Duration(milliseconds: 200));
    expect(sheet.reverseTransitionDuration, const Duration(milliseconds: 150));
    Navigator.of(context).pop();
    await tester.pumpAndSettle();

    showAppMenu<int>(
      context: context,
      position: RelativeRect.fill,
      items: const [PopupMenuItem(value: 1, child: Text('One'))],
    );
    await tester.pump();
    final menu = routeOf(find.text('One'))!;
    expect(menu.transitionDuration, const Duration(milliseconds: 160));
    expect(menu.reverseTransitionDuration, const Duration(milliseconds: 160));
    await tester.pumpAndSettle();
    Navigator.of(context).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('One'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('One'), findsNothing);
  });

  testWidgets("a page's slide lets go of the route's animations", (
    tester,
  ) async {
    final coming = _Counted(tester);
    final covered = _Counted(tester);
    Widget slide(int n) => Directionality(
      textDirection: TextDirection.ltr,
      child: Builder(
        builder: (context) => const PageSlide().buildTransitions(
          MaterialPageRoute<void>(builder: (_) => const SizedBox()),
          context,
          coming,
          covered,
          Text('$n'),
        ),
      ),
    );
    await tester.pumpWidget(slide(0));
    final listening = (coming.heard, covered.heard);
    // Built again, as the home page's route is, it takes no more.
    for (var i = 1; i < 6; i++) {
      await tester.pumpWidget(slide(i));
    }
    expect((coming.heard, covered.heard), listening);
    // Gone, it lets go of every one.
    await tester.pumpWidget(const SizedBox());
    expect(coming.heard, 0);
    expect(covered.heard, 0);
    coming.dispose();
    covered.dispose();
  });
}

/// An animation that counts who listens to its status.
class _Counted extends AnimationController {
  int heard = 0;

  _Counted(TickerProvider vsync) : super(vsync: vsync, value: 1);

  @override
  void addStatusListener(AnimationStatusListener listener) {
    heard++;
    super.addStatusListener(listener);
  }

  @override
  void removeStatusListener(AnimationStatusListener listener) {
    heard--;
    super.removeStatusListener(listener);
  }
}
