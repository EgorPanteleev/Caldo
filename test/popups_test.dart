import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/page_slide.dart';
import 'package:caldo/widgets/chat_bubble_frame.dart';
import 'package:caldo/widgets/notice_bar.dart';
import 'package:caldo/widgets/popups.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ClipRRectLayer;
import 'package:flutter_test/flutter_test.dart';

/// Dialogs, menus, snack bars and the dim behind them are drawn on the
/// corresponding surfaces, as built until those are set,
/// and through them once they are.
void main() {
  tearDown(() => Look.current = Look.defaults);

  Future<BuildContext> pump(
    WidgetTester tester, {
    Widget child = const SizedBox.expand(),
  }) async {
    late BuildContext inside;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first),
        builder: (context, child) => AppMessenger(child: child!),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              inside = context;
              return child;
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
    expect(route.transitionDuration, const Duration(milliseconds: 200));
    expect(
      route.reverseTransitionDuration,
      Duration(milliseconds: closingMilliseconds),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(route.animation!.status, AnimationStatus.forward);
    await tester.pump(const Duration(milliseconds: 110));
    expect(route.animation!.isCompleted, isTrue);
  }

  Future<void> checkEarlyFade(WidgetTester tester, Finder content) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    // Material fades the menu and its entries separately.
    final fades = tester.widgetList<FadeTransition>(
      find.ancestor(of: content, matching: find.byType(FadeTransition)),
    );
    final opacity = fades.fold(1.0, (a, fade) => a * fade.opacity.value);
    expect(opacity, greaterThan(0.5));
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

  testWidgets('opening chat popups paints without rebuilding the panels', (
    tester,
  ) async {
    final context = await pump(tester);
    const anchor = Rect.fromLTWH(700, 24, 64, 36);
    const items = [PopupMenuItem(value: 1, child: Text('Copy'))];
    final builds = <Widget>[];
    for (final open in [
      () => showCornerMenu(context: context, anchor: anchor, items: items),
      () => showIslandPopup(
        context: context,
        anchor: anchor,
        child: const Text('Copy'),
      ),
      () => showMessageMenu(bubble: context, items: items),
    ]) {
      open();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      // Count only the popup itself. Navigator also listens to the route.
      final panel = <Element>{};
      final item = tester.element(find.text('Copy'));
      final page = ModalRoute.of(item)!.subtreeContext!;
      item.visitAncestorElements((element) {
        if (element == page) return false;
        panel.add(element);
        return true;
      });
      final previous = debugOnRebuildDirtyWidget;
      try {
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          if (panel.contains(element)) {
            builds.add(element.widget);
          }
        };
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 8));
        }
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
    }
    expect(builds, isEmpty);
  });

  testWidgets('popups leave the keyboard open and fit above it', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);
    final context = await pump(tester, child: const TextField());
    await tester.enterText(find.byType(TextField), 'Draft');
    final field = FocusManager.instance.primaryFocus!;
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    tester.testTextInput.log.clear();

    Future<void> check(Finder popup) async {
      await tester.pumpAndSettle();
      expect(field.hasPrimaryFocus, isTrue);
      expect(tester.getBottomLeft(popup).dy, lessThanOrEqualTo(320));
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
      expect(popup, findsNothing);
      expect(field.hasPrimaryFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(
        tester.testTextInput.log.map((call) => call.method),
        isNot(contains('TextInput.clearClient')),
      );
    }

    const anchor = Rect.fromLTWH(200, 36, 140, 44);
    showIslandPopup<void>(
      context: context,
      anchor: anchor,
      child: const SizedBox(height: 500),
    );
    await check(find.byType(SurfaceBox));

    showCornerMenu<int>(
      context: context,
      anchor: anchor,
      items: [
        for (var i = 0; i < 10; i++)
          PopupMenuItem(value: i, child: Text('Item $i')),
      ],
    );
    await check(find.byType(SingleChildScrollView));

    showAppMenu<int>(
      context: context,
      position: const RelativeRect.fromLTRB(20, 300, 340, 340),
      items: const [PopupMenuItem(value: 1, child: Text('Copy'))],
    );
    await check(find.text('Copy'));

    showMessageMenu<int>(
      bubble: tester.element(find.byType(TextField)),
      position: const Offset(310, 40),
      reactions: const PopupMenuItem(value: -1, child: Text('React')),
      items: [
        for (var i = 0; i < 10; i++)
          PopupMenuItem(value: i, child: Text('Item $i')),
      ],
    );
    await tester.pumpAndSettle();
    final actions = find.ancestor(
      of: find.text('Item 9'),
      matching: find.byType(SingleChildScrollView),
    );
    expect(tester.getBottomLeft(actions).dy, 312);
    expect(tester.getTopLeft(actions).dx, 62);
    await tester.drag(actions, const Offset(0, -350));
    await tester.pumpAndSettle();
    expect(find.text('Item 9').hitTestable(), findsOneWidget);
    expect(find.text('React').hitTestable(), findsOneWidget);
    await check(actions);

    showAppDialog<void>(
      context: context,
      builder: (_) => const AlertDialog(title: Text('Discard?')),
    );
    await check(find.text('Discard?'));

    showDimmedSheet<void>(
      context: context,
      constraints: const BoxConstraints(maxHeight: 200),
      isScrollControlled: true,
      builder: (context) => Padding(
        padding: MediaQuery.viewInsetsOf(context),
        child: const SizedBox(height: 200, child: Text('Choices')),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(find.text('Choices')).height, 200);
    await check(find.text('Choices'));
  });

  testWidgets('a dialog can still focus its own field', (tester) async {
    final context = await pump(tester, child: const TextField());
    await tester.enterText(find.byType(TextField), 'Draft');
    tester.view.viewInsets = const FakeViewPadding(bottom: 400);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    showAppDialog<void>(
      context: context,
      builder: (_) => const AlertDialog(content: TextField(autofocus: true)),
    );
    await tester.pumpAndSettle();
    tester.testTextInput.enterText('New name');
    await tester.pump();
    expect(find.text('Draft'), findsOneWidget);
    expect(find.text('New name'), findsOneWidget);
  });

  testWidgets('dialog and menu contents are over half visible by 48ms', (
    tester,
  ) async {
    final context = await pump(tester);
    showAppDialog<void>(
      context: context,
      builder: (_) => const AlertDialog(title: Text('Discard?')),
    );
    await checkEarlyFade(tester, find.text('Discard?'));
    Navigator.of(context).pop();
    await tester.pumpAndSettle();

    showAppMenu<int>(
      context: context,
      position: RelativeRect.fill,
      items: const [PopupMenuItem(value: 1, child: Text('Copy'))],
    );
    await checkEarlyFade(tester, find.text('Copy'));
    await tester.pumpAndSettle();
  });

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
    expect(tester.getRect(menu).center.dy, 600);
    expect(tester.getRect(menu).right, 240);
    await tester.tapAt(const Offset(20, 100));
    await tester.pumpAndSettle();
    expect(await chosen, isNull);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();

    await openAt(80);
    expect(tester.getRect(menu).center.dy, 100);
    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();
    expect(await chosen, 1);
  });

  testWidgets('messages without actions never open an empty panel', (
    tester,
  ) async {
    final context = await pump(tester);
    final menu = find.byWidgetPredicate(
      (widget) => widget is SurfaceBox && widget.surface == Surface.menus,
    );
    final empty = showMessageMenu<int>(bubble: context, items: const []);
    await tester.pumpAndSettle();
    expect(menu, findsNothing);
    expect(await empty, isNull);

    final choice = showMessageMenu<int>(
      bubble: context,
      reactions: const PopupMenuItem(value: 2, child: Text('React')),
      items: const [],
    );
    await tester.pumpAndSettle();
    expect(menu, findsOneWidget);
    await tester.tap(find.text('React'));
    await tester.pumpAndSettle();
    expect(await choice, 2);
  });

  testWidgets('message panels stack beside the undimmed bubble', (
    tester,
  ) async {
    final context = await pump(tester);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(
          body: Center(
            child: ChatBubbleFrame(
              right: false,
              child: SizedBox(width: 80, height: 40, key: ValueKey('bubble')),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final bubble = find.byKey(const ValueKey('bubble'));
    final anchor = tester.getRect(bubble);
    final choice = showMessageMenu<int>(
      bubble: tester.element(bubble),
      alignRight: false,
      reactions: const PopupMenuItem(value: 2, child: Text('React')),
      items: const [PopupMenuItem(value: 1, child: Text('Reply'))],
    );
    await tester.pump();
    final actions = find
        .ancestor(of: find.text('Reply'), matching: find.byType(SurfaceBox))
        .first;
    final start = tester.getRect(actions);
    await tester.pumpAndSettle();
    expect(tester.getRect(actions).width, greaterThan(start.width));
    expect(tester.getRect(actions).center.dy, anchor.center.dy);
    expect(tester.getRect(actions).left, anchor.right + 8);
    final strip = find
        .ancestor(of: find.text('React'), matching: find.byType(SurfaceBox))
        .first;
    expect(tester.getRect(strip).bottom, tester.getRect(actions).top - 8);
    expect(tester.getRect(strip).right, tester.getRect(actions).right);
    expect(
      tester.getRect(strip).width,
      greaterThan(tester.getRect(actions).width),
    );
    final clip = tester.widget<ClipPath>(
      find
          .byWidgetPredicate(
            (w) =>
                w is ClipPath &&
                w.clipper != null &&
                !w.clipper!
                    .getClip(const Size(800, 600))
                    .contains(anchor.center) &&
                w.clipper!
                    .getClip(const Size(800, 600))
                    .contains(const Offset(20, 20)),
          )
          .first,
    );
    final dim = clip.clipper!.getClip(const Size(800, 600));
    expect(dim.contains(anchor.bottomLeft + const Offset(3, -1)), isFalse);
    expect(dim.contains(anchor.bottomLeft + const Offset(3, -10)), isTrue);
    await tester.tapAt(anchor.center);
    await tester.pumpAndSettle();
    expect(await choice, isNull);
  });

  testWidgets('the chat header menu grows into a rounded menu', (tester) async {
    final context = await pump(tester);
    const anchor = Rect.fromLTWH(700, 24, 64, 36);
    final chosen = showCornerMenu<int>(
      context: context,
      anchor: anchor,
      items: const [PopupMenuItem(value: 1, child: Text('Rename'))],
    );
    final item = find.text('Rename');
    final card = find
        .ancestor(of: item, matching: find.byType(ClipRRect))
        .first;
    RRect outline() => (tester.renderObject(card).debugLayer! as ClipRRectLayer)
        .clipRRect!
        .shift(tester.getTopLeft(card));
    await tester.pump();
    expect(outline().outerRect, anchor);
    await checkChatPopupOpening(tester, item, closingMilliseconds: 160);
    expect(outline().tlRadiusX, 28);
    expect(tester.getTopRight(card), anchor.topRight);
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(await chosen, 1);
  });

  testWidgets('taps follow a corner menu shifted to fit the screen', (
    tester,
  ) async {
    final context = await pump(tester);
    const anchor = Rect.fromLTWH(12, 550, 44, 36);
    final chosen = showCornerMenu<int>(
      context: context,
      anchor: anchor,
      items: const [
        PopupMenuItem(value: 1, child: Text('Copy')),
        PopupMenuItem(value: 2, child: Text('Delete')),
      ],
    );
    final menu = find.byType(SingleChildScrollView);
    await tester.pump();
    expect(tester.getTopRight(menu), anchor.topRight);
    await tester.pump(const Duration(milliseconds: 100));
    final halfway = tester.getRect(menu);
    expect(halfway.right, greaterThan(anchor.right));
    expect(halfway.top, lessThan(anchor.top));
    await tester.pumpAndSettle();
    final placed = tester.getRect(menu);
    expect(placed.left, 8);
    expect(placed.bottom, 592);
    expect(placed.size, halfway.size);
    await tester.tapAt(placed.topCenter + const Offset(0, 32));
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

  Future<void> enterNotice(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  testWidgets(
    'link and plain notices share the Undo pill and swipe directions',
    (tester) async {
      final messenger = ScaffoldMessenger.of(await pump(tester));
      for (final offset in const [
        Offset(-280, 0),
        Offset(280, 0),
        Offset(0, 100),
      ]) {
        final link = offset.dx < 0;
        final notice = messenger.showSnackBar(
          link
              ? Notice('Link copied', icon: Icons.link_rounded)
              : const SnackBar(content: Text('Saved')),
        );
        await enterNotice(tester);
        final pill = find.byType(NoticeBar);
        expect(tester.getSize(pill).height, 52);
        expect(
          boxOf(tester, Surface.actionBars).radius,
          BorderRadius.circular(26),
        );
        if (link) expect(find.byIcon(Icons.link_rounded), findsOneWidget);
        await tester.drag(pill, offset);
        await tester.pumpAndSettle();
        expect(find.byType(NoticeBar), findsNothing);
        expect(await notice.closed, SnackBarClosedReason.swipe);
      }
    },
  );

  testWidgets('a held notice pauses its own timeout and the queue', (
    tester,
  ) async {
    final messenger = ScaffoldMessenger.of(await pump(tester));
    final first = messenger.showSnackBar(
      const SnackBar(duration: Duration(seconds: 2), content: Text('First')),
    );
    final second = messenger.showSnackBar(
      const SnackBar(content: Text('Second')),
    );
    await enterNotice(tester);
    final hold = await tester.startGesture(
      tester.getCenter(find.text('First')),
    );
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('First'), findsOneWidget);
    expect(find.text('Second'), findsNothing);
    await hold.up();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('First'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 350));
    await enterNotice(tester);
    expect(find.text('Second'), findsOneWidget);
    expect(await first.closed, SnackBarClosedReason.timeout);
    await tester.pumpAndSettle();
    expect(await second.closed, SnackBarClosedReason.timeout);
  });

  testWidgets('long messages wrap beyond the single-line height', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = ScaffoldMessenger.of(await pump(tester));
    const message = 'Some of the selected files were too large to attach.';
    messenger.showSnackBar(const SnackBar(content: Text(message)));
    await enterNotice(tester);
    expect(tester.getSize(find.byType(NoticeBar)).height, greaterThan(52));
    expect(tester.getSize(find.text(message)).height, greaterThan(32));
    await tester.pumpAndSettle();
  });

  testWidgets('an action stays available until answered', (tester) async {
    final context = await pump(tester);
    var pressed = 0;
    final bar = ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Failed'),
        action: SnackBarAction(label: 'Retry', onPressed: () => pressed++),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
    expect(boxOf(tester, Surface.actionBars), isNotNull);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(pressed, 1);
    expect(await bar.closed, SnackBarClosedReason.action);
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
