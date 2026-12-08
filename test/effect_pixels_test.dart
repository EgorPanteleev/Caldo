import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:caldo/theme/effect_pixels.dart';
import 'package:caldo/theme/effects.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

/// A tile's pixels are worked out in Dart ([effectPixels]), no longer drawn
/// by the GPU off the screen, which left blocks of garbage at each tile's
/// corner on some phones: they must come out as the renderer's own
/// filters draw them.
void main() {
  /// [fill] drawn through [filter] by the renderer, premultiplied RGBA.
  Future<List<int>> drawn(Color fill, ColorFilter filter) async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
      const Rect.fromLTWH(0, 0, 1, 1),
      Paint()
        ..color = fill
        ..colorFilter = filter,
    );
    final image = await recorder.endRecording().toImage(1, 1);
    final bytes = await image.toByteData();
    image.dispose();
    return bytes!.buffer.asUint8List().toList();
  }

  List<int> worked(Color fill, List<Effect> effects) => effectPixels(
    [fill.r, fill.g, fill.b, fill.a],
    Effects.pixelSteps(effects),
    1,
  ).toList();

  const fills = [
    Color(0xFF111112),
    Color(0xFF2B2D31),
    Color(0xFFE8E8EA),
    Color(0xA6579DFF),
    Color(0x4DFF7A59),
  ];
  const colours = [
    Color(0x30406080),
    Color(0xFFFF7A59),
    Color(0x99A6F0C6),
    Color(0x14FFFFFF),
  ];

  testWidgets('a colour is worked out as the renderer blends it', (
    tester,
  ) async {
    await tester.runAsync(() async {
      for (var blend = 0; blend < blendModes.length; blend++) {
        for (final fill in fills) {
          for (final colour in colours) {
            final effect = Effect(EffectKind.color, {
              'colour': colour.toARGB32(),
              'blend': blend,
            });
            final want = await drawn(fill, Effects.colourFilter(colour, blend));
            final got = worked(fill, [effect]);
            for (var i = 0; i < 4; i++) {
              expect(
                (got[i] - want[i]).abs(),
                lessThanOrEqualTo(2),
                reason:
                    '${blendModes[blend]} of $colour over $fill: '
                    'worked out $got, drawn $want',
              );
            }
          }
        }
      }
    });
  });

  testWidgets('the luminosity and a blur\'s brightness are worked out so', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final luminosity = Effect(EffectKind.luminosity, const {
        'shift': 0.1,
        'multiplier': 1.2,
        'contrast': 0.8,
        'centre': 0.4,
        'saturation': 0.5,
      });
      final dimmed = Effect(EffectKind.blur, const {'brightness': 0.6});
      for (final fill in fills) {
        for (final (effect, filter) in [
          (
            luminosity,
            ColorFilter.matrix(
              Effects.luminosity(
                shift: 0.1,
                multiplier: 1.2,
                contrast: 0.8,
                centre: 0.4,
                saturation: 0.5,
              ),
            ),
          ),
          (
            dimmed,
            const ColorFilter.matrix([
              0.6, 0, 0, 0, 0, //
              0, 0.6, 0, 0, 0,
              0, 0, 0.6, 0, 0,
              0, 0, 0, 1, 0,
            ]),
          ),
        ]) {
          final want = await drawn(fill, filter);
          final got = worked(fill, [effect]);
          for (var i = 0; i < 4; i++) {
            expect(
              (got[i] - want[i]).abs(),
              lessThanOrEqualTo(2),
              reason: '${effect.kind} over $fill: worked out $got, drawn $want',
            );
          }
        }
      }
    });
  });

  test('a plain blur of one colour all over is that colour', () {
    expect(Effects.pixelSteps([Effect(EffectKind.blur)]), isEmpty);
  });

  test('the noise moves each pixel as the shader does', () {
    const grey = [0.5, 0.5, 0.5, 1.0];
    Uint8List noised(double lightness) =>
        effectPixels(grey, [NoiseStep(0.4, lightness)], 64);

    // The shader's hash, spread over 0–1, the same for a pixel each time.
    final hashes = [
      for (var y = 0; y < 64; y++)
        for (var x = 0; x < 64; x++) NoiseStep.hash(x, y),
    ];
    expect(hashes.every((h) => h >= 0 && h < 1), isTrue);
    expect(hashes.toSet().length, greaterThan(4000));
    expect(NoiseStep.hash(17, 3), NoiseStep.hash(17, 3));

    // At most 0.4 · 0.2 of the way each side: about 20 steps of 255.
    int lowest(Uint8List p) => [
      for (var i = 0; i < p.length; i += 4) p[i],
    ].reduce((a, b) => a < b ? a : b);
    int highest(Uint8List p) => [
      for (var i = 0; i < p.length; i += 4) p[i],
    ].reduce((a, b) => a > b ? a : b);
    final both = noised(1);
    expect(lowest(both), inInclusiveRange(107, 110));
    expect(highest(both), inInclusiveRange(145, 148));
    // Only darker at 0, only lighter at 2.
    expect(highest(noised(0)), lessThanOrEqualTo(128));
    expect(lowest(noised(2)), greaterThanOrEqualTo(127));
    // Opaque still.
    expect(both[3], 255);
  });

  test('a fill without noise is one colour all over', () {
    final pixels = effectPixels(const [1, 0, 0, 0.5], const [], 4);
    for (var i = 0; i < pixels.length; i += 4) {
      // Premultiplied.
      expect(pixels.sublist(i, i + 4), [128, 0, 0, 128]);
    }
  });
}
