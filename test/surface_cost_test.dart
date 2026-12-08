import 'dart:ui' show ImageFilter;

import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/widgets/glass.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:caldo/widgets/task_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// What the surfaces' effects cost a frame: a solid surface or a card is a
/// plain draw of a tile, never a layer off the screen; glass cards read one
/// copy of the screen between them; a glass's noise is folded into its
/// colour where the colour can carry it.
void main() {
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
  }

  /// Whether [paint] is laid from a tile.
  bool tiled(Object? paint) => paint is Paint && paint.shader is ImageShader;

  testWidgets('a solid surface with effects is one draw of a tile', (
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
        expect(tiled(args[1]), isTrue);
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
        expect(tiled(args[1]), isTrue);
        return true;
      }),
    );
  });

  testWidgets('a solid head fades out without a mask', (tester) async {
    await pumpIn(
      tester,
      Look.defaults.withEffects(Surface.head, [tint]),
      () => GlassTop(
        head: const SizedBox(height: 60),
        body: ListView(children: const [SizedBox(height: 900)]),
      ),
    );
    expect(find.byType(ShaderMask), findsNothing);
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

  test('a glass\'s noise is folded into a colour that can carry it', () {
    // The head as built: the ground at 65%.
    const ground = Color(0xA6111112);
    final strength = Effects.foldedStrength(noise, ground)!;
    // (1 − a) / a of the noise's own.
    expect(strength, closeTo(0.4 * (1 - ground.a) / ground.a, 1e-9));
    // Too clear a colour can't darken what is under it by enough.
    expect(Effects.foldedStrength(noise, const Color(0x0D111112)), isNull);
    // Nor a white one lighten it.
    expect(Effects.foldedStrength(noise, const Color(0xA6FFFFFF)), isNull);
    // Only lighter, a black one can.
    expect(
      Effects.foldedStrength(
        Effect(EffectKind.noise, const {'lightness': 2.0}),
        ground,
      ),
      isNotNull,
    );
    // Noise at none is no noise.
    expect(
      Effects.foldedStrength(
        Effect(EffectKind.noise, const {'noise': 0.0}),
        ground,
      ),
      isNull,
    );
    expect(Effects.foldedStrength(tint, ground), isNull);
  });

  test('the head draws what follows its one blur once, over its bands', () {
    final graded = Effects.gradedBlur([tint, blur, noise])!;
    expect(graded.blur, blur);
    expect(graded.after, [tint, noise]);
    // Noise before the blur is blurred with what is under, band by band.
    expect(Effects.gradedBlur([noise, blur]), isNull);
    expect(Effects.gradedBlur([blur, noise, blur]), isNull);
  });

  test('a glass paints colours in the normal blend over its blur', () {
    const own = Color(0x99202020);
    final over = Effect(EffectKind.color, const {'colour': 0x40FFFFFF});
    final drawn = Effects.glassOf([over, blur], own, ratio: 2);
    expect(drawn.stages, Effects.stages([blur], ratio: 2));
    // Its own colour after the effects', as it was laid over them.
    expect(drawn.over, [const Color(0x40FFFFFF), own]);
    expect(drawn.tile, isNull);
    // Multiplied, the colour is run with the blur, as before.
    final multiplied = Effects.glassOf([tint, blur], own, ratio: 2);
    expect(
      multiplied.stages,
      Effects.stages([tint, blur], ratio: 2, colour: own),
    );
    expect(multiplied.over, isEmpty);
  });

  test('a colour before a blur is laid after it where that is the same', () {
    final over = Effect(EffectKind.color, const {'colour': 0x40FFFFFF});
    final overlay = Effect(EffectKind.color, const {'blend': 3});
    final dimmed = Effect(EffectKind.blur, const {'brightness': 0.5});
    expect(Effects.blurFirst([tint, over, blur, noise]), [
      blur,
      tint,
      over,
      noise,
    ]);
    // Overlay bends at each pixel's own brightness.
    expect(Effects.blurFirst([overlay, blur]), [overlay, blur]);
    // Not past anything but a blur, nor a blur that dims after itself.
    expect(Effects.blurFirst([tint, noise, blur]), [tint, noise, blur]);
    expect(Effects.blurFirst([tint, dimmed]), [tint, dimmed]);
    expect(Effects.blurFirst([blur, tint]), [blur, tint]);
  });
}
