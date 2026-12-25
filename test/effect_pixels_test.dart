import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:caldo/theme/effect_pixels.dart';
import 'package:caldo/theme/effect_composition.dart';
import 'package:caldo/theme/effects.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

/// A tile's pixels are worked out in Dart ([effectPixels]), and the colour
/// a fill without noise comes to ([Effects.fillOf]): they must come out as
/// the renderer's own filters draw them. A tile is drawn from rows spared
/// above and below it ([paddedTile], [EffectTile]): on a phone the first
/// block of a picture's memory showed stale, as a corner of blocks at
/// every tile's.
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
    EffectComposition.pixelSteps(effects, noiseAvailable: false),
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
              EffectComposition.luminosity(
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
    expect(
      EffectComposition.pixelSteps([
        Effect(EffectKind.blur),
      ], noiseAvailable: false),
      isEmpty,
    );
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

  test('a full grain tile matches the ordered steps byte for byte', () {
    const fill = [0.01, 0.55, 0.99, 0.81];
    for (final steps in const <List<PixelStep>>[
      [NoiseStep(0.4, 0.25)],
      [
        BlendStep([0.3, 0.6, 0.9, 0.1], PixelBlend.srcOver),
        NoiseStep(0.8, 1.5),
      ],
      [NoiseStep(0.4, 1), NoiseStep(0.1, 0)],
    ]) {
      final tile = effectPixels(fill, steps, noiseTileSize);
      final pixel = Float64List(4);
      final base = effectFill(fill, steps);
      final noise = steps.whereType<NoiseStep>().toList();
      for (var i = 0; i < tile.length; i += 4) {
        final x = (i ~/ 4) % noiseTileSize, y = i ~/ (4 * noiseTileSize);
        pixel.setAll(0, base);
        for (final step in noise) {
          step.apply(pixel, x, y);
        }
        for (var c = 0; c < 4; c++) {
          final value = c == 3 ? pixel[3] : pixel[c] * pixel[3];
          if (tile[i + c] != (value * 255).round()) {
            fail('Wrong channel $c at ($x, $y) for $steps');
          }
        }
      }
    }
  });

  test('a fill without noise is one colour all over', () {
    final pixels = effectPixels(const [1, 0, 0, 0.5], const [], 4);
    for (var i = 0; i < pixels.length; i += 4) {
      // Premultiplied.
      expect(pixels.sublist(i, i + 4), [128, 0, 0, 128]);
    }
  });

  test('a fill without noise is drawn as the colour its pixels are', () {
    final multiply = Effect(EffectKind.color, const {
      'colour': 0x30406080,
      'blend': 1,
    });
    final luminosity = Effect(EffectKind.luminosity, const {'shift': 0.1});
    for (final fill in fills) {
      final colour = Effects.fillOf([multiply, luminosity], fill)!;
      final a = colour.a;
      expect([
        for (final c in [colour.r, colour.g, colour.b]) (c * a * 255).round(),
        (a * 255).round(),
      ], worked(fill, [multiply, luminosity]));
    }
    // A picture or the liquid glass are no one colour.
    expect(Effects.fillOf([Effect(EffectKind.image)], fills.first), isNull);
  });

  test('a tile is padded with the rows it lies beside', () {
    const size = 8, pad = 3;
    // Each row its own number.
    final tile = Uint8List.fromList([
      for (var y = 0; y < size; y++)
        for (var x = 0; x < size * 4; x++) y,
    ]);
    final padded = paddedTile(tile, size, pad);
    expect(padded.length, size * 4 * (size + 2 * pad));
    final rows = [
      for (var y = 0; y < size + 2 * pad; y++) padded[y * size * 4],
    ];
    expect(rows, [5, 6, 7, 0, 1, 2, 3, 4, 5, 6, 7, 0, 1, 2]);
  });

  test('a tile is laid from below its padding, edge to edge', () {
    const ratio = 2.0, size = 256, pad = EffectTile.pad;
    // 300 × 200 points from (10, 20), laid from (0, 0): 600 × 400 pixels
    // from (20, 40), across tiles of 256.
    final sprites = EffectTile.spritesOf(
      const Rect.fromLTWH(10, 20, 300, 200),
      Offset.zero,
      ratio,
      size,
      pad,
    );
    // Tiles 0–2 across, 0–1 down.
    expect(sprites, hasLength(6));
    var covered = 0.0;
    for (final s in sprites) {
      // A pixel of the picture to a pixel of the screen, never above the
      // tile's own rows nor below them.
      expect(s.at.scos, 1 / ratio);
      expect(s.at.ssin, 0);
      expect(s.from.top, greaterThanOrEqualTo(pad));
      expect(s.from.bottom, lessThanOrEqualTo(pad + size));
      expect(s.from.left, greaterThanOrEqualTo(0));
      expect(s.from.right, lessThanOrEqualTo(size));
      // Where it goes is where that part of the tile lies.
      expect((s.at.tx * ratio - s.from.left) % size, closeTo(0, 1e-9));
      expect((s.at.ty * ratio - (s.from.top - pad)) % size, closeTo(0, 1e-9));
      covered += s.from.width * s.from.height;
    }
    expect(covered, closeTo(600 * 400, 1e-6));
    expect(sprites.first.at.tx, 10);
    expect(sprites.first.at.ty, 20);
    expect(
      sprites.first.from,
      const Rect.fromLTRB(20, pad + 40.0, 256, pad + 256.0),
    );

    // Laid from the shape's own corner, on a tile's edges: whole tiles.
    final whole = EffectTile.spritesOf(
      const Rect.fromLTWH(5, 5, 128, 128),
      const Offset(5, 5),
      ratio,
      size,
      pad,
    );
    expect(whole, hasLength(1));
    expect(
      whole.single.from,
      const Rect.fromLTRB(0, pad + 0.0, 256, pad + 256.0),
    );
    expect(
      EffectTile.spritesOf(Rect.zero, Offset.zero, ratio, size, pad),
      isEmpty,
    );
  });
}
