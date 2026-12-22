import 'package:caldo/theme/effect_composition.dart';
import 'package:caldo/theme/effect_pixels.dart';
import 'package:caldo/theme/effect_settings.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the pixel plan takes noise availability from its caller', () {
    final run = [
      Effect(EffectKind.blur, const {'brightness': 0.8}),
      Effect(EffectKind.noise, const {'noise': 0}),
      Effect(EffectKind.noise),
    ];

    expect(EffectComposition.pixelSteps(run, noiseAvailable: false), [
      isA<MatrixStep>(),
    ]);
    expect(EffectComposition.pixelSteps(run, noiseAvailable: true), [
      isA<MatrixStep>(),
      isA<NoiseStep>(),
    ]);
  });

  test('the opaque glass plan moves dimming into its ordered tint', () {
    const before = Color(0x404378B4);
    const after = Color(0x27EF9943);
    const own = Color(0x671B2337);
    final blur = Effect(EffectKind.blur, const {'brightness': 0.5});
    final run = [
      Effect(EffectKind.color, {'colour': before.toARGB32()}),
      blur,
      Effect(EffectKind.color, {'colour': after.toARGB32()}),
    ];

    final opaque = EffectComposition.glassLayers(
      run,
      own,
      opaqueBackdrop: true,
    );
    expect(opaque.run, [blur.withValue('brightness', 1.0)]);
    expect(opaque.over, [
      Color.alphaBlend(
        own,
        Color.alphaBlend(
          after,
          Color.alphaBlend(
            const Color.from(alpha: 0.5, red: 0, green: 0, blue: 0),
            before,
          ),
        ),
      ),
    ]);

    final translucent = EffectComposition.glassLayers(
      run,
      own,
      opaqueBackdrop: false,
    );
    expect(translucent.run, run.take(2));
    expect(translucent.over, [after, own]);
  });
}
